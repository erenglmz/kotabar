#!/usr/bin/env python3
"""kotabar helper process: collects quota from the providers and writes a single state file.

    python3 -I kotabar.py watch [--disable codex,claude]
                                              watch continuously (the background process the plugin
                                              starts); a disabled provider is neither collected nor
                                              shown (written to config.json; other commands obey it)
    python3 -I kotabar.py refresh [--force]   collect one round and write the state file
    python3 -I kotabar.py status              human-readable summary (for debugging)
    python3 -I kotabar.py json                state JSON (recomputed for the current time)
    python3 -I kotabar.py seen                panel was seen (recently finished agents are cleared)
    python3 -I kotabar.py statusline [-- COMMAND...]
                                              Claude Code status line wrapper (optional): writes the
                                              quota from its input to the observation file, then runs
                                              the user's own status line command, if any, with the
                                              same input and passes its output through unchanged.

Every 2 s while an agent runs (6 s otherwise) the watcher checks the signatures of local files (the Claude status line observation,
the Claude/Codex login files, Codex session logs). When one changes it collects that provider at
once; it only calls the API when the rate limit allows. It forces a round at startup and after
waking from sleep. The state file is rewritten only when its content changes and is printed to
stdout as a single JSON line at the same time (the plugin reads that; no file watching needed).
Exits when the parent process (the shell) dies.

State: $XDG_STATE_HOME/kotabar/ (default ~/.local/state/kotabar/)
  state.json     the single file the interface reads
  config.json    disabled providers (from the plugin settings; the watcher writes it at startup)
  activity.json  daily Claude Code activity (activity.py; the source of the usage grid)
  claude.json    provider internal state (backoff, refresh attempts, last reading; no tokens)

Standard Python only. A lock guarantees a single collector; a `watch` started while the lock is
held becomes a follower: it does not collect, it only forwards the state file to stdout as it changes.
"""
import fcntl
import json
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

import agents  # noqa: E402
import claude  # noqa: E402
import codex  # noqa: E402
import grid  # noqa: E402
import activity  # noqa: E402
from common import iso, num, read_json, state_dir, tighten_state_dir, write_json  # noqa: E402

PROVIDERS = {"claude": claude, "codex": codex}
LOCAL = {"agents": agents, "activity": activity}   # local collectors that never touch the network
COLLECTORS = {**PROVIDERS, **LOCAL}   # everything the watcher collects
STATE_VERSION = 1


def store_path(name):
    return os.path.join(state_dir(), f"{name}.json")


def config_path():
    return os.path.join(state_dir(), "config.json")


def read_config():
    cfg = read_json(config_path(), {})
    return cfg if isinstance(cfg, dict) else {}


def disabled_providers():
    d = read_config().get("disabled")
    return {x for x in d if x in PROVIDERS} if isinstance(d, list) else set()


def set_config(disabled=None):
    """The plugin setting is written at watcher startup; a field given as None stays as it is."""
    cfg = read_config()
    new = dict(cfg)
    new.pop("renewal_day", None)     # old manual renewal day setting (the period is automatic now)
    if disabled is not None:
        new["disabled"] = sorted({n for n in disabled if n in PROVIDERS})
    if new != cfg or not os.path.exists(config_path()):
        write_json(config_path(), new)


def set_disabled(names):
    set_config(disabled=names)


def enabled_providers():
    off = disabled_providers()
    return {n: m for n, m in PROVIDERS.items() if n not in off}


def load_store(name):
    """A provider's internal state; empty if unreadable or not a dict (a broken file must not cause a loop)."""
    st = read_json(store_path(name), {})
    return st if isinstance(st, dict) else {}


def _log(name, e):
    # Error type only: the exception text may contain a header value (the token) (e.g. ValueError).
    print(f"kotabar: {name}: {type(e).__name__}", file=sys.stderr, flush=True)


EMPTY_AGENTS = {"running_count": 0, "tree": [], "fresh_done": []}
STATE_WRITE_EVERY = 15   # if only the agents section changed, state.json is written at most this often (s)
BUSY_INTERVAL = 2.0      # watcher round while an agent runs (durations and tokens move)
IDLE_INTERVAL = 6.0      # watcher round with nothing running

_grid_cache = {"key": None, "grid": None}


def round_interval(state):
    """Seconds until the next watcher round: short while an agent runs, longer when idle."""
    running = ((state or {}).get("agents") or {}).get("running_count", 0)
    return BUSY_INTERVAL if running > 0 else IDLE_INTERVAL


def _stat_key(path):
    try:
        st = os.stat(path)
        return st.st_mtime_ns, st.st_size
    except OSError:
        return None


def _usage_grid(now):
    """Usage grid: Claude Code activity per billing period. Hidden when Claude is disabled
    in the settings; None if it cannot be computed (the rest of the state is unaffected)."""
    if "claude" in disabled_providers():
        return None
    # The grid only changes with the activity record, the day and the Claude Code profile; the state
    # is rebuilt every round, so the grid is rebuilt only when one of them changes.
    key = (_stat_key(store_path("activity")), _stat_key(grid.profile_path()), time.localtime(now)[:3])
    if key == _grid_cache["key"]:
        return _grid_cache["grid"]
    try:
        g = grid.build(load_store("activity"), now)
    except Exception as e:
        _log("grid", e)
        return None
    _grid_cache.update(key=key, grid=g)
    return g


def build_state(now=None):
    now = time.time() if now is None else now
    providers = []
    for name, mod in enabled_providers().items():
        try:
            v = mod.view(load_store(name), now)
        except Exception as e:  # broken internal state: that provider is hidden this round
            _log(name, e)
            v = None
        if v is not None:
            providers.append(v)
    try:
        ag = agents.view(load_store("agents"), now)
    except Exception as e:
        _log("agents", e)
        ag = dict(EMPTY_AGENTS)
    return {"version": STATE_VERSION, "generated_at": iso(now), "providers": providers, "agents": ag,
            "usage_grid": _usage_grid(now)}


def _lock():
    """Single collector lock → file object, or None if another process holds it."""
    os.makedirs(state_dir(), exist_ok=True)
    fh = open(os.path.join(state_dir(), "collector.lock"), "w")
    try:
        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        fh.close()
        return None
    return fh


def _comparable(state):
    return {k: v for k, v in state.items() if k != "generated_at"}


def _emit(state):
    sys.stdout.write(json.dumps(state, ensure_ascii=False, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def _follow(parent, interval=1.0):
    """Someone else holds the lock: forward the state file as it changes (e.g. the plugin was
    reloaded and the old watcher still lives)."""
    path = os.path.join(state_dir(), "state.json")
    last = None
    while os.getppid() == parent:
        try:
            sig = os.stat(path).st_mtime_ns
        except OSError:
            sig = None
        if sig != last:
            last = sig
            st = read_json(path)
            if st:
                _emit(st)
        lock_fh = _lock()
        if lock_fh is not None:
            return lock_fh  # the old watcher is gone; take over collecting
        time.sleep(interval)
    return None


def _collect_round(collectors, stores, sigs, forced, now):
    """One round: run the collectors whose signature changed, whose time has come, or that are forced."""
    for name, mod in collectors.items():
        store = stores[name]
        try:
            sig = mod.signature()
            changed = sig != sigs.get(name)
            sigs[name] = sig
            run, force = mod.due(store, now)
            if changed or run or name in forced:
                before = json.dumps(store, sort_keys=True)
                mod.collect(store, force=force or name in forced)
                if json.dumps(store, sort_keys=True) != before:
                    write_json(store_path(name), store)
        except Exception as e:  # one provider's error must not bring the watcher down
            _log(name, e)


def _loop(collectors, stop, interval, wake_gap, after_round=None):
    """Collector loop. A forced round at startup and after waking from sleep (a gap longer than `wake_gap`)."""
    stores = {name: load_store(name) for name in collectors}
    sigs, forced, last_tick = {}, set(collectors), time.time()
    while not stop.is_set():
        now = time.time()
        if now - last_tick > wake_gap:
            forced = set(collectors)  # wake from sleep or a clock jump
        last_tick = now
        _collect_round(collectors, stores, sigs, forced, now)
        forced.clear()
        if after_round is not None and after_round() is False:
            break
        stop.wait(interval() if callable(interval) else interval)


def watch(wake_gap=30.0, disabled=None):
    """Networked providers (Claude, Codex) are collected on a separate thread; a slow network or a token
    refresh never holds up local agent tracking. The two sides only meet through the internal state
    files on disk (atomic writes); the state is rebuilt from disk on every local round.

    Both loops wake every BUSY_INTERVAL while an agent runs and every IDLE_INTERVAL otherwise."""
    parent = os.getppid()
    if disabled is not None:
        set_config(disabled)         # plugin setting; applied on restart
    lock_fh = _lock()
    if lock_fh is None:
        lock_fh = _follow(parent)
        if lock_fh is None:
            return 0
    tighten_state_dir()
    stop = threading.Event()
    initial = build_state(time.time())
    _emit(initial)                   # let the bar show the last known value without waiting for the first round
    last = [_comparable(initial)]
    written = [None, 0.0]            # the (comparable) state last written to state.json, and when
    pace = [round_interval(initial)]

    def interval():
        return pace[0]

    def publish():
        if os.getppid() != parent:
            return False             # the shell died; do not become an orphan
        now = time.time()
        state = build_state(now)
        pace[0] = round_interval(state)
        comp = _comparable(state)
        if comp != last[0]:
            _emit(state)             # the panel gets every change at once (from memory, not disk)
            last[0] = comp
        if comp != written[0]:
            # state.json is only for the follower watcher and debugging: written at once when quota/grid
            # change, at most every STATE_WRITE_EVERY when only the agents section changed (tokens grow on every reply).
            slow_changed = written[0] is None or any(
                comp.get(k) != written[0].get(k) for k in comp if k != "agents")
            if slow_changed or now - written[1] >= STATE_WRITE_EVERY:
                write_json(os.path.join(state_dir(), "state.json"), state)
                written[0], written[1] = comp, now
        return True

    net = threading.Thread(target=_loop, args=(enabled_providers(), stop, interval, wake_gap),
                           name="kotabar-net", daemon=True)
    net.start()
    try:
        _loop(LOCAL, stop, interval, wake_gap, after_round=publish)
    except (KeyboardInterrupt, BrokenPipeError):
        pass
    finally:
        stop.set()
        lock_fh.close()
    return 0


def refresh(force=False):
    lock_fh = _lock()
    if lock_fh is None:
        return 0  # the watcher is already collecting; the result is in the state file
    try:
        for name, mod in {**enabled_providers(), **LOCAL}.items():
            store = load_store(name)
            mod.collect(store, force=force)
            write_json(store_path(name), store)
        write_json(os.path.join(state_dir(), "state.json"), build_state())
    finally:
        lock_fh.close()
    return 0


def _ago(seconds):
    if seconds is None:
        return "never"
    m = int(seconds // 60)
    if m < 1:
        return "just now"
    if m < 60:
        return f"{m} min ago"
    return f"{m // 60} h {m % 60} min ago"


def _until(iso_text, now):
    from common import parse_iso
    ts = parse_iso(iso_text)
    if ts is None:
        return ""
    left = int(ts - now)
    if left <= 0:
        return "passed"
    m = left // 60
    return f"{m // 1440} d {m % 1440 // 60} h" if m >= 1440 else f"{m // 60} h {m % 60} min"


def status():
    now = time.time()
    st = build_state(now)
    if not st["providers"]:
        off = disabled_providers()
        print("No provider is logged in." + (f" (disabled: {', '.join(sorted(off))})" if off else ""))
        return 0
    for p in st["providers"]:
        flag = {"ok": "fresh", "stale": "STALE", "error": "ERROR"}[p["status"]]
        src = p["windows"][0]["source"] if p["windows"] else None
        plan = f" ({p['plan']})" if p.get("plan") else ""
        from common import parse_iso
        t = parse_iso(p.get("measured_at"))
        age = now - t if t is not None else None
        print(f"{p['name']}{plan}  [{flag}]  measured: {_ago(age)}" + (f", source: {src}" if src else ""))
        if p.get("limit_reached"):
            print("  ! LIMIT REACHED")
        for w in p["windows"]:
            pct = "—" if w["percent"] is None else f"{w['percent']:.0f}%"
            if w.get("reset_passed"):
                extra = "reset, waiting for a new value"
            elif w.get("not_started"):
                extra = "window not started"
            else:
                extra = f"resets in: {_until(w['resets_at'], now)}"
            if w.get("source") != src:
                extra += f"  ({w.get('source')})"
            print(f"  {w['label']:<8} {pct:>5}   {extra}")
        if p.get("error"):
            print(f"  ! {p['error']['message']}")
        if p.get("retry_after"):
            print(f"  ! next attempt in {_until(p['retry_after'], now)}")
        if p.get("token_expires_at"):
            left = _until(p["token_expires_at"], now)
            print("  token: expired" if left == "passed" else f"  token: valid for {left}")
    return 0


def statusline(argv):
    """Claude Code passes JSON to the status line command on every reply; its `rate_limits` are
    written to the observation file (schema: claude.read_observation). If the user has their own
    command (`-- command ...`) it runs with the same input and its output is printed unchanged, so
    the existing status line keeps working. No error ever brings the status line down."""
    import subprocess
    raw = sys.stdin.buffer.read()
    try:
        data = json.loads(raw or b"{}")
        rl = data.get("rate_limits") or {}
        five, week = rl.get("five_hour") or {}, rl.get("seven_day") or {}
        c5, c7 = five.get("used_percentage"), week.get("used_percentage")
        if isinstance(c5, (int, float)) and isinstance(c7, (int, float)) and not (c5 == 0 and c7 == 0):
            obs = {"five": float(c5), "seven": float(c7),
                   "five_reset": five.get("resets_at"), "seven_reset": week.get("resets_at")}
            path = claude.observation_path()
            old = read_json(path, {}) or {}
            if not isinstance(old, dict):
                old = {}
            # An idle session's old quota must not overwrite what the running session wrote
            older = any(
                claude._verdict({"percent": num(old.get(k)), "resets_at": num(old.get(f"{k}_reset"))},
                                obs[k], num(obs.get(f"{k}_reset"))) == "stale"
                for k in ("five", "seven"))
            if not older and any(old.get(k) != v for k, v in obs.items()):  # only on change: epoch = real measurement
                obs["epoch"] = int(time.time())
                write_json(path, obs)
    except Exception:
        pass
    rest = argv[argv.index("--") + 1:] if "--" in argv else []
    if rest:
        try:
            out = subprocess.run(rest, input=raw, capture_output=True, timeout=10).stdout
            sys.stdout.buffer.write(out)
        except Exception:
            pass
    return 0


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "status"
    if cmd == "seen":
        agents.mark_seen()  # panel was seen: recently finished agents are removed from the list
        return 0
    if cmd == "statusline":
        return statusline(argv)
    if cmd == "watch":
        disabled = None
        if "--disable" in argv[2:]:
            i = argv.index("--disable")
            disabled = [x for x in (argv[i + 1] if i + 1 < len(argv) else "").split(",") if x]
        return watch(disabled=disabled)
    if cmd == "refresh":
        return refresh(force="--force" in argv[2:])
    if cmd == "status":
        return status()
    if cmd == "json":
        print(json.dumps(build_state(), ensure_ascii=False))
        return 0
    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
