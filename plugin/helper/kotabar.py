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
    python3 -I kotabar.py accounts [--json]   followed accounts and logged-in folders not yet added
    python3 -I kotabar.py accounts add claude|codex|auto FOLDER [--name N] [--color C]
    python3 -I kotabar.py accounts set ID [--name N] [--color C] [--enabled true|false]
    python3 -I kotabar.py accounts remove ID
    python3 -I kotabar.py history [--account ID] [--since SECONDS]
                                              recorded window percentages as JSON (history.py)
    python3 -I kotabar.py statusline [-- COMMAND...]
                                              Claude Code status line wrapper (optional): writes the
                                              quota from its input to the observation file, then runs
                                              the user's own status line command, if any, with the
                                              same input and passes its output through unchanged.

Every 10 s (with the panel open 6 s, and 2 s while an agent runs) the watcher checks the signatures of local files (the Claude status line observation,
the Claude/Codex login files, Codex session logs). When one changes it collects that provider at
once; it only calls the API when the rate limit allows. It forces a round at startup and after
waking from sleep. The state file is rewritten only when its content changes and is printed to
stdout as a single JSON line at the same time (the plugin reads that; no file watching needed).
Exits when the parent process (the shell) dies.

State: $XDG_STATE_HOME/kotabar/ (default ~/.local/state/kotabar/)
  state.json     the single file the interface reads
  config.json    disabled providers (from the plugin settings; the watcher writes it at startup)
                 and the followed accounts (accounts.py; changed with `accounts`)
  activity.json  daily Claude Code activity (activity.py; the source of the usage grid)
  claude.json    provider internal state (backoff, refresh attempts, last reading; no tokens);
                 one file per account, named after its id (claude.json, codex.json, claude-alt.json...)
  history/       each account's measured window percentages over time (history.py; the watcher writes it)
  claude_home.json  the folder the default Claude account means, as the watcher sees it (for `statusline`)

Standard Python only. A lock guarantees a single collector; a `watch` started while the lock is
held becomes a follower: it does not collect, it only forwards the state file to stdout as it changes.
"""
import contextlib
import fcntl
import json
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

import accounts as accts  # noqa: E402
import agents  # noqa: E402
import claude  # noqa: E402
import grid  # noqa: E402
import history  # noqa: E402
import activity  # noqa: E402
from common import default_route, epoch, iso, num, read_json, state_dir, tighten_state_dir, write_json  # noqa: E402
from providers import REGISTRY  # noqa: E402

PROVIDERS = {name: spec.collector for name, spec in REGISTRY.items()}
LOCAL = {"agents": agents, "activity": activity}   # local collectors that never touch the network
COLLECTORS = {**PROVIDERS, **LOCAL}   # everything the watcher collects
STATE_VERSION = 1


def store_path(name):
    return os.path.join(state_dir(), f"{name}.json")


def config_path():
    return accts.config_path()


def read_config():
    """For readers: the config, the last good one while config.json is unreadable, else empty."""
    cfg = accts.read_config()
    return cfg if cfg is not None else {}


def disabled_providers():
    return set(read_config().get("disabled", ()))


@contextlib.contextmanager
def _config_lock():
    """Held from reading config.json to writing it: of two changes at the same moment the second
    would otherwise write the first one's old value back (e.g. an account just turned off)."""
    os.makedirs(state_dir(), mode=0o700, exist_ok=True)
    with open(os.path.join(state_dir(), "config.lock"), "w", opener=lambda p, f: os.open(p, f, 0o600)) as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        yield


def set_config(disabled=None):
    with _config_lock():
        _set_config(disabled)


def _set_config(disabled):
    """The plugin setting is written at watcher startup; a field given as None stays as it is.
    Raises accts.ConfigUnreadable (nothing written) when config.json exists but cannot be read."""
    cfg = accts.load_config()
    new = dict(cfg)
    new.pop("renewal_day", None)     # old manual renewal day setting (the period is automatic now)
    if disabled is not None:
        wanted = sorted(accts.clean_disabled(disabled))
        # The plugin no longer has per-provider switches and starts the watcher with an empty list.
        # A provider an older version turned off is carried over as its accounts turned off, so the
        # user's "never query it" choice survives and can be undone per account in Settings.
        dropped = set(accts.clean_disabled(cfg.get("disabled", ()))) - set(wanted)
        if dropped:
            new["accounts"] = [dict(a, enabled=False) if a["provider"] in dropped else a
                               for a in accts.from_config(cfg)]
        new["disabled"] = wanted
    if new != cfg or not os.path.exists(config_path()):
        write_json(config_path(), new)


def set_disabled(names):
    set_config(disabled=names)


def account_list():
    return accts.from_config(read_config())


def save_accounts(items):
    """Raises accts.ConfigUnreadable (nothing written) when config.json exists but cannot be read:
    writing only "accounts" over it would lose the user's other settings."""
    cfg = accts.load_config()
    cfg["accounts"] = items
    write_json(config_path(), cfg)


class Source:
    """One account of a networked provider, shaped like a collector module for the watcher."""

    def __init__(self, acc):
        self.acc = acc
        self.spec = REGISTRY[acc["provider"]]
        self.mod = self.spec.collector
        self.folder = None if accts.is_default(acc) else accts.resolve_dir(acc)
        self.obs_id = None if accts.is_default(acc) else acc["id"]
        self.phase = 0.0         # delay of this account's forced rounds (see _start_network)

    def deps(self):
        return self.spec.deps(self.folder, self.obs_id)

    def signature(self):
        return self.spec.signature(self.folder, self.obs_id)

    def due(self, store, now):
        return self.mod.due(store, now)

    def collect(self, store, force=False):
        return self.mod.collect(store, deps=self.deps(), force=force)

    def mark_offline(self, store, now):
        self.mod.mark_offline(store, now)

    def mark_online(self, store, now):
        self.mod.mark_online(store, now)

    def view(self, store, now):
        v = self.mod.view(store, now)
        if v is not None:
            a = self.acc
            v["account"] = {"id": a["id"], "name": a["name"], "color": a["color"], "default": accts.is_default(a)}
        return v


def enabled_providers(disabled=None):
    """Followed accounts of the providers that are not disabled → {account id: Source}.
    `disabled` overrides the config's list (watcher start with an unreadable config.json)."""
    off = disabled_providers() if disabled is None else disabled
    return {a["id"]: Source(a) for a in account_list() if a["enabled"] and a["provider"] not in off}


def load_store(name):
    """A provider's internal state; empty if unreadable or not a dict (a broken file must not cause a loop)."""
    st = read_json(store_path(name), {})
    if not isinstance(st, dict):
        return {}
    if name in LOCAL:
        return st

    _clean_timing(st, ("last_fetch", "backoff_until", "token_expires_at", "app_server_off_until"),
                  "backoff_n")
    renew = st.get("renew")
    if isinstance(renew, dict):
        _clean_timing(renew, ("last_attempt", "attempted_for", "renewed_at"), "failures")
    else:
        st.pop("renew", None)
    reading = st.get("reading") or {}
    if isinstance(reading, dict) and isinstance(reading.get("windows") or [], list):
        if reading.get("windows"):
            reading["windows"] = [w for w in reading["windows"] if isinstance(w, dict) and isinstance(w.get("id"), str)
                                  and (w.get("percent") is None or num(w["percent"]) == w["percent"])]
        for window in reading.get("windows") or []:
            _clean_timing(window, ("resets_at",))
    else:
        st.pop("reading", None)     # damaged: every round would fail on it before measuring anew
    return st


def _clean_timing(record, timestamps, counter=None):
    for key in timestamps:
        value = record.get(key, 0)
        if type(value) not in (int, float) or not 0 <= value <= sys.float_info.max:
            record.pop(key, None)
    if counter in record and (type(record[counter]) is not int or record[counter] < 0):
        record.pop(counter)


def _log(name, e):
    # Error type only: the exception text may contain a header value (the token) (e.g. ValueError).
    print(f"kotabar: {name}: {type(e).__name__}", file=sys.stderr, flush=True)


EMPTY_AGENTS = {"running_count": 0, "tree": [], "fresh_done": []}
STATE_WRITE_EVERY = 15   # if only the agents section changed, state.json is written at most this often (s)
BUSY_INTERVAL = 2.0      # watcher round while an agent runs and the panel is open (its tokens move)
IDLE_INTERVAL = 6.0      # watcher round with the panel open and nothing running
CLOSED_INTERVAL = 10.0   # watcher round with the panel closed: the bar needs only percentages and a lit logo
STAGGER = 2.0            # gap between the forced requests of one provider's accounts (s)
STAGGER_MAX = 12.0       # longest such delay; well under the wake detection gap

_grid_cache = {"key": None, "grid": None}


PANEL_ENV = "KOTABAR_PANEL_OPEN"     # carries the panel's state over the watcher's own restart


class Panel:
    """Whether a panel is on screen. The shell writes "open" or "closed" lines to the watcher's stdin;
    closed until it says otherwise. "look" asks for a round now (the account list was changed)."""

    def __init__(self, is_open=False):
        self.open = is_open
        self.waiting = []       # one event per loop, set when it opens: the next round must not wait

    def feed(self, line):
        word = line.strip()
        if word == b"open" and not self.open:
            self.open = True
            self.wake_all()
        elif word == b"look":
            self.wake_all()
        elif word == b"closed":
            self.open = False

    def wake_all(self):
        for event in self.waiting:
            event.set()

    def listen(self, fd=0):
        """Read the lines until the other end closes (os.read: a buffered stdin would hold up the exit)."""
        rest = b""
        try:
            while chunk := os.read(fd, 4096):
                *lines, rest = (rest + chunk).split(b"\n")
                for line in lines:
                    self.feed(line)
                rest = rest[-64:]
        except OSError:
            pass


class _PanelStop:
    """A loop's stop event: its wait also ends when the panel opens, or when `wake` is set."""

    def __init__(self, stop, panel):
        self.is_set = stop.is_set
        self.wake = threading.Event()
        panel.waiting.append(self.wake)

    def wait(self, seconds):
        self.wake.wait(seconds)
        self.wake.clear()
        return self.is_set()


def round_interval(state, panel_open=True):
    """Seconds until the next watcher round: short only while an open panel shows a running agent."""
    if not panel_open:
        return CLOSED_INTERVAL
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
    or every Claude account is turned off; None if it cannot be computed (the rest of the state is unaffected)."""
    off = disabled_providers()
    if "claude" in off or not any(a["enabled"] and a["provider"] == "claude" for a in account_list()):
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
    for name, src in enabled_providers().items():
        try:
            v = src.view(load_store(name), now)
        except Exception as e:  # broken internal state: that provider is hidden this round
            _log(name, e)
            v = None
        if v is not None:
            providers.append(v)
    order = list(REGISTRY)
    providers.sort(key=lambda v: order.index(v["id"]))   # a provider's accounts side by side, in list order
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


def _without_tokens(comp):
    """The comparable state without the agents' token counts, which only an open panel shows."""
    def strip(nodes):
        return [{**n, "tokens": None, "children": strip(n.get("children") or [])} for n in nodes or []]
    ag = comp.get("agents") or {}
    return {**comp, "agents": {**ag, "tree": strip(ag.get("tree")), "fresh_done": strip(ag.get("fresh_done"))}}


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
    unsaved = sigs.setdefault("unsaved", set())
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
                    unsaved.add(name)
            if name in unsaved:
                write_json(store_path(name), store)     # a failed write (full disk) is tried again next round
                unsaved.discard(name)
        except Exception as e:  # one provider's error must not bring the watcher down
            _log(name, e)


def _network_change(collectors, stores, was, now, route=default_route, unsaved=None):
    """→ (route now, forced names). When the default route goes away every account is marked offline
    at once (its old values are withheld without waiting for the next request); when it comes back
    every account is asked again (one still waiting after a 429 gets its wait's error back). Unknown
    (no /proc) changes nothing."""
    up = route()
    if up is None or was is None or up == was:
        return (was if up is None else up), set()
    mark = "mark_online" if up else "mark_offline"
    unsaved = set() if unsaved is None else unsaved      # written by _collect_round when it fails here
    for name, mod in collectors.items():
        if not hasattr(mod, mark):
            continue     # a local collector (agents, activity): nothing measured over the network
        try:
            before = json.dumps(stores[name], sort_keys=True)
            getattr(mod, mark)(stores[name], now)
            if json.dumps(stores[name], sort_keys=True) != before:
                unsaved.add(name)
                write_json(store_path(name), stores[name])
                unsaved.discard(name)
        except Exception as e:
            _log(name, e)
    return up, (set(collectors) if up else set())


def _loop(collectors, stop, interval, wake_gap, after_round=None):
    """Collector loop. A forced round at startup, after waking from sleep (a gap longer than `wake_gap`)
    and when the network comes back; a collector with a `phase` starts that round that much later."""
    phase = max((getattr(mod, "phase", 0.0) for mod in collectors.values()), default=0.0)
    stores = {name: load_store(name) for name in collectors}
    sigs, forced, last_tick = {}, set(collectors), time.time()
    net = default_route()
    while not stop.is_set():
        now = time.time()
        if now - last_tick > wake_gap:
            forced = set(collectors)  # wake from sleep or a clock jump
        net, back = _network_change(collectors, stores, net, now, unsaved=sigs.setdefault("unsaved", set()))
        forced |= back
        if forced and phase:
            if stop.wait(phase):
                break
            now = time.time()
        last_tick = now
        _collect_round(collectors, stores, sigs, forced, now)
        forced.clear()
        if after_round is not None and after_round() is False:
            break
        stop.wait(interval() if callable(interval) else interval)


def _start_network(sources, stop, interval, wake_gap, panel=None, publish_soon=None):
    """One collector thread per account: a request or a token refresh that hangs holds up only its own
    account. Each account's store is written by its own thread alone. The accounts of one provider
    are spread STAGGER apart, so their requests do not all leave in the same second.
    `publish_soon` is called after a round that changed an account's store."""
    def told(name):
        last = [_stat_key(store_path(name))]

        def after_round():
            key = _stat_key(store_path(name))
            if key != last[0]:
                last[0] = key
                publish_soon()
        return after_round

    count = {}
    for name, src in sources.items():
        provider = src.acc["provider"]
        src.phase = min(count.get(provider, 0) * STAGGER, STAGGER_MAX)
        count[provider] = count.get(provider, 0) + 1
        threading.Thread(target=_loop, args=({name: src}, _PanelStop(stop, panel) if panel else stop, interval, wake_gap,
                                             told(name) if publish_soon else None),
                         name=f"kotabar-net-{name}", daemon=True).start()


def claude_home_path():
    # "_" never appears in an account id, so this cannot be an account's store
    return os.path.join(state_dir(), "claude_home.json")


def remember_claude_home():
    """The default Claude account is the folder in the watcher's CLAUDE_CONFIG_DIR, else ~/.claude.
    A status line runs with its own Claude Code session's environment and cannot know which folder
    that is, so the watcher writes it down."""
    record = {"dir": os.path.realpath(accts.default_dir("claude"))}
    try:
        if read_json(claude_home_path()) != record:
            write_json(claude_home_path(), record)
    except OSError as e:
        _log("claude_home", e)


def watch(wake_gap=30.0, disabled=None):
    """Networked providers (Claude, Codex) are collected on separate threads, one per account; a slow
    network or a token refresh never holds up local agent tracking. The sides only meet through the
    internal state files on disk (atomic writes); the state is rebuilt from disk on every local round.

    All loops wake every round_interval(); and as soon as the panel opens."""
    parent = os.getppid()
    if disabled is not None:
        try:
            set_config(disabled)     # plugin setting; applied on restart
        except accts.ConfigUnreadable as e:   # not overwritten; the watcher runs with what it can read
            _log("config", e)
    lock_fh = _lock()
    if lock_fh is None:
        try:
            lock_fh = _follow(parent)
        except BrokenPipeError:      # the reader is gone, as in the collector loop below
            return 0
        if lock_fh is None:
            return 0
    tighten_state_dir()
    remember_claude_home()
    stop = threading.Event()
    initial = build_state(time.time())
    try:
        _emit(initial)               # let the bar show the last known value without waiting for the first round
    except BrokenPipeError:
        lock_fh.close()
        return 0
    last = [_comparable(initial)]    # what the shell knows
    panel = Panel(os.environ.pop(PANEL_ENV, "") == "1")
    if not os.isatty(0):             # run by hand in a terminal: the keyboard is not the shell
        threading.Thread(target=panel.listen, name="kotabar-panel", daemon=True).start()
    written = [None, 0.0]            # the (comparable) state last written to state.json, and when
    current = [initial]

    def interval():
        return round_interval(current[0], panel.open)

    accounts_sig = [_accounts_key()]
    recorder = history.Recorder()
    write_failing = [False]          # state.json could not be written last time (logged once per streak)

    def record(state, now, force=False):
        try:
            # While config.json is unreadable and no good copy is known, no account counts as removed.
            keep = {a["id"] for a in account_list()} if accts.read_config() is not None else None
            recorder.record(state, now)
            recorder.flush(now, keep=keep, force=force)
        except Exception as e:      # the log must never bring the watcher down
            _log("history", e)

    def publish():
        if os.getppid() != parent:
            return False             # the shell died; do not become an orphan
        key = _accounts_key()
        if key is not None and key != accounts_sig[0]:
            restart[0] = True        # the account list changed: start over with the new collectors
            return False
        now = time.time()
        state = build_state(now)
        record(state, now)
        current[0] = state
        comp = _comparable(state)
        # The shell gets every change at once (from memory, not disk). Token counts alone wait for the
        # panel to open, and the grid, over half of the state, is sent only when it changed.
        if comp != last[0] and (panel.open or _without_tokens(comp) != _without_tokens(last[0])):
            same_grid = comp.get("usage_grid") == last[0].get("usage_grid")
            _emit({k: v for k, v in state.items() if not (same_grid and k == "usage_grid")})
            last[0] = comp
        if comp != written[0]:
            # state.json is only for the follower watcher and debugging: written at once when quota/grid
            # change, at most every STATE_WRITE_EVERY when only the agents section changed (tokens grow on every reply).
            slow_changed = written[0] is None or any(
                comp.get(k) != written[0].get(k) for k in comp if k != "agents")
            if slow_changed or now - written[1] >= STATE_WRITE_EVERY:
                try:
                    write_json(os.path.join(state_dir(), "state.json"), state)
                except OSError as e:
                    # Disk full, read-only or no permission: the panel still gets every change on
                    # stdout; `written` stays as it was, so the next round tries again.
                    if not write_failing[0]:
                        _log("state", e)
                    write_failing[0] = True
                else:
                    written[0], written[1] = comp, now
                    write_failing[0] = False
        return True

    restart = [False]
    # config.json unreadable at startup with no good copy in memory: the --disable argument is all we
    # know, so a disabled provider is not queried. A readable config keeps deciding as before.
    fallback = None
    if disabled is not None and accts.read_config() is None:
        fallback = accts.clean_disabled(disabled)
    local_stop = _PanelStop(stop, panel)
    # A new reading is shown at once, not at the local loop's next round
    _start_network(enabled_providers(fallback), stop, interval, wake_gap, panel, local_stop.wake.set)
    try:
        _loop(LOCAL, local_stop, interval, wake_gap, after_round=publish)
    except (KeyboardInterrupt, BrokenPipeError):
        pass
    finally:
        stop.set()
        record({}, time.time(), force=True)   # a run that only got longer since the last write
        lock_fh.close()
    if restart[0]:
        sys.stdout.flush()
        os.environ[PANEL_ENV] = "1" if panel.open else ""
        # Same process and stdout pipe, so the shell keeps reading without noticing.
        os.execv(sys.executable, [sys.executable, "-I", os.path.realpath(__file__), *sys.argv[1:]])
    return 0


def _accounts_key():
    """What the collectors are built from; None while config.json is unreadable and no good copy is
    known (the watcher does not restart on a guess). Names and colors are not part of it: the state
    reads them fresh every round, and a restart would query every account again."""
    if accts.read_config() is None:
        return None
    built_from = [[a[k] for k in ("id", "provider", "dir", "enabled")] for a in account_list()]
    return json.dumps(built_from) + json.dumps(sorted(disabled_providers()))


def refresh(force=False):
    lock_fh = _lock()
    if lock_fh is None:
        return 0  # the watcher is already collecting; the result is in the state file
    try:
        for name, mod in {**enabled_providers(), **LOCAL}.items():  # Source or module, same shape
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
        flag = "OFFLINE" if p.get("offline") else {"ok": "fresh", "stale": "STALE", "error": "ERROR"}[p["status"]]
        src = p["windows"][0]["source"] if p["windows"] else None
        plan = f" ({p['plan']})" if p.get("plan") else ""
        from common import parse_iso
        t = parse_iso(p.get("measured_at"))
        age = now - t if t is not None else None
        print(f"{(p.get('account') or p)['name']}{plan}  [{flag}]  measured: {_ago(age)}" + (f", source: {src}" if src else ""))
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
        err = p.get("error") or p.get("last_error")
        if err:
            print(f"  ! {err['message']}")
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
        obs = {}
        for field, key in (("five_hour", "five"), ("seven_day", "seven")):
            block = rl.get(field)
            if not isinstance(block, dict):
                continue
            pct = num(block.get("used_percentage"))
            if pct is not None and 0 <= pct <= 100:
                obs[key] = pct
                obs[f"{key}_reset"] = epoch(block.get("resets_at"))
        if obs and not (obs.get("five") == obs.get("seven") == 0):
            path = _statusline_observation()
            old = read_json(path, {}) if path else {}
            if not isinstance(old, dict):
                old = {}
            old.pop("epoch", None)
            # An idle session's old quota must not overwrite what the running session wrote
            older = any(
                claude._verdict({"percent": num(old.get(k)), "resets_at": old.get(f"{k}_reset")},
                                obs[k], obs[f"{k}_reset"]) == "stale"
                for k in ("five", "seven") if k in obs)
            for k in ("five", "seven"):
                known = epoch(old.get(f"{k}_reset"))
                if k in obs and obs[f"{k}_reset"] is None and known and known > time.time():
                    obs[f"{k}_reset"] = known     # left out this time, but still known
            if path and not older and old != obs:  # only on change: epoch = real measurement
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


def _statusline_observation():
    """The observation file of the account whose folder the Claude Code running this status line uses
    (its CLAUDE_CONFIG_DIR, else ~/.claude), or None: a folder no account means must not put its
    quota on any account."""
    folder = os.path.realpath(os.path.expanduser(os.environ.get("CLAUDE_CONFIG_DIR") or "~/.claude"))
    for a in account_list():
        if a["provider"] == "claude" and not accts.is_default(a) and accts.resolve_dir(a) == folder:
            return claude.observation_path(a["id"])
    record = read_json(claude_home_path())
    home = record.get("dir") if isinstance(record, dict) else None
    # No record: no watcher has run here yet, so this environment's folder is all "default" can mean.
    return claude.observation_path() if home is None or folder == home else None


def _opt(args, name):
    if name in args:
        i = args.index(name)
        return args[i + 1] if i + 1 < len(args) else ""
    return None


def accounts_cmd(args):
    if args and args[0] in ("add", "set", "remove"):
        with _config_lock():
            return _accounts_cmd(args)
    return _accounts_cmd(args)


def _accounts_cmd(args):
    """`accounts` subcommands. Only kotabar's own list changes; login folders are never written.
    Errors go to stderr as `error: CODE: message`; the settings page translates the code."""
    sub = args[0] if args else "list"
    # A change starts from the file as it is or not at all: written from the default accounts of an
    # unreadable moment it would delete the others
    items = accts.from_config(accts.load_config()) if sub in ("add", "set", "remove") else account_list()
    if sub in ("list", "--json"):
        data = accts.listing(items)
        if "--json" in args:
            print(json.dumps(data, ensure_ascii=False))
            return 0
        for a in data["accounts"]:
            state = "on " if a["enabled"] else "off"
            who = a["email"] or ("logged in" if a["logged_in"] else "NOT LOGGED IN")
            dup = f"  (same login as {a['duplicate_of']})" if a["duplicate_of"] else ""
            print(f"[{state}] {a['id']:<16} {a['name']:<12} {a['color']:<7} {a['path']}  {who}"
                  + (f" · {a['plan']}" if a["plan"] else "") + dup)
        for f in data["found"]:
            print(f"[new] {f['provider']:<16} {f['path']}  {f['email'] or 'logged in'}"
                  + (f" · {f['plan']}" if f["plan"] else ""))
        return 0
    if sub == "add":
        if len(args) < 3 or args[1] not in (*accts.PROVIDERS, "auto"):
            print("usage: accounts add claude|codex|auto FOLDER [--name N] [--color C]", file=sys.stderr)
            return 2
        folder = os.path.realpath(os.path.expanduser(args[2]))
        provider = args[1]
        if provider == "auto":   # whichever login the folder holds
            provider = next((p for p in accts.PROVIDERS if accts.identity(p, folder)["logged_in"]), "claude")
        if not accts.identity(provider, folder)["logged_in"]:
            print(f"error: no_login: no {provider} login in {folder}", file=sys.stderr)
            return 1
        if any(a["provider"] == provider and os.path.realpath(accts.resolve_dir(a)) == folder for a in items):
            print("error: already_followed: this folder is already followed", file=sys.stderr)
            return 1
        is_def = folder == os.path.realpath(accts.default_dir(provider))
        label = "" if is_def else accts.folder_label(folder, provider)
        # Only accounts with a login are shown anywhere, so only their names and colors are taken
        shown = [a for a in items
                 if accts.identity(a["provider"], accts.resolve_dir(a), accts.is_default(a))["logged_in"]]
        name = (_opt(args, "--name") or "").strip() or accts.unique_name(
            label or accts.DEFAULT_NAME[provider], [a["name"] for a in shown if a["provider"] == provider])
        color = _opt(args, "--color") or accts.free_color(provider, [a["color"] for a in shown])
        if color not in accts.ACCENTS:
            print(f"error: bad_color: color must be one of {', '.join(accts.ACCENTS)}", file=sys.stderr)
            return 2
        taken = {a["id"] for a in items}
        aid = provider if is_def and provider not in taken else accts.new_id(provider, label or name, taken)
        items.append({"id": aid, "provider": provider, "name": name[:accts.NAME_MAX],
                      "dir": "" if is_def else folder, "color": color, "enabled": True})
        save_accounts(items)
        print(aid)
        return 0
    if sub in ("set", "remove"):
        aid = args[1] if len(args) > 1 else ""
        acc = next((a for a in items if a["id"] == aid), None)
        if acc is None:
            print(f"error: no_account: no account {aid!r}", file=sys.stderr)
            return 1
        if sub == "remove":
            items.remove(acc)
            save_accounts(items)
            try:
                os.remove(store_path(aid))   # its last reading must not come back if it is added again
            except OSError:
                pass
            history.forget(aid)
            return 0
        name, color, enabled = _opt(args, "--name"), _opt(args, "--color"), _opt(args, "--enabled")
        if color is not None and color not in accts.ACCENTS:
            print(f"error: bad_color: color must be one of {', '.join(accts.ACCENTS)}", file=sys.stderr)
            return 2
        if enabled is not None and enabled not in ("true", "false"):
            print("error: bad_value: --enabled takes true or false", file=sys.stderr)
            return 2
        if name is not None and name.strip():
            acc["name"] = name.strip()[:accts.NAME_MAX]
        if color is not None:
            acc["color"] = color
        if enabled is not None:
            acc["enabled"] = enabled == "true"
        save_accounts(items)
        return 0
    print(__doc__.strip(), file=sys.stderr)
    return 2


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "status"
    if cmd == "seen":
        agents.mark_seen()  # panel was seen: recently finished agents are removed from the list
        return 0
    if cmd == "statusline":
        return statusline(argv)
    if cmd == "accounts":
        try:
            return accounts_cmd(argv[2:])
        except accts.ConfigUnreadable as e:
            print(f"error: {e.code}: config.json cannot be read; fix or remove it ({config_path()})",
                  file=sys.stderr)
            return 1
    if cmd == "watch":
        disabled = None
        if "--disable" in argv[2:]:
            i = argv.index("--disable")
            disabled = [x for x in (argv[i + 1] if i + 1 < len(argv) else "").split(",") if x]
        return watch(disabled=disabled)
    if cmd == "history":
        aid, since = _opt(argv[2:], "--account"), _opt(argv[2:], "--since")
        ids = [aid] if aid else [a["id"] for a in account_list()]
        try:
            start = time.time() - float(since) if since else None
        except ValueError:
            print("error: bad_value: --since takes a number of seconds", file=sys.stderr)
            return 2
        print(json.dumps({"generated_at": iso(time.time()), "accounts": history.export(ids, start)}))
        return 0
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
