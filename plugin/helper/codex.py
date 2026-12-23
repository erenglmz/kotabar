"""Codex provider.

Sources:
  1. `GET chatgpt.com/backend-api/wham/usage`, using Codex's own login
     (`<CODEX_HOME | ~/.codex>/auth.json`, read-only; Codex refreshes the token, we never do).
  2. Otherwise `codex app-server` → `account/rateLimits/read` (20 s limit, kill and reap).
     On failure this path is closed for 5 min after an auth error and 30 min otherwise.
     Not tried during a 429 backoff.
  3. Every round the session logs (`sessions/**/rollout-*.jsonl`) are read as well: local and
     cheap. If a line's own timestamp is newer than the API reading it wins, so while Codex
     runs the value updates on every tool call.

Pitfalls (verified, 2026-11-17):
- Log lines with `limit_id != "codex"` (e.g. `premium`, values null) are skipped.
- When the limit is hit the last quota line may say 99%; the real signal is the same turn's
  `task_complete.error.codex_error_info == "usage_limit_exceeded"` event.
- In an unused 5 h window `used_percent=0` and the reset drifts to "now + 5 h" on every query:
  the window counts as not started and no reset time is given.
"""
import glob
import json
import os
import select
import shutil
import subprocess
import time

from common import (FUTURE_SLACK, apply_backoff, cap_backoff, clear_backoff, epoch, http_get_json, iso, num,
                    parse_iso, plugin_version)

USAGE_URL = "https://chatgpt.com/backend-api/wham/usage"

MIN_FETCH = 180
MIN_FETCH_FORCED = 30
NETWORK_RETRY = 20
APP_SERVER_TIMEOUT = 20
APP_SERVER_AUTH_STAND_DOWN = 5 * 60
APP_SERVER_STAND_DOWN = 30 * 60
STALE_AFTER = 15 * 60
OFFLINE_GRACE = 60      # as in claude.py, for Codex's own log
ROLLOUT_FILES = 3            # most recently written files; the active session is always on top
TAIL_BYTES = 256 * 1024
RESET_MATCH = 15             # difference (s) at which two readings count as the same reset time
NOT_STARTED_SLACK = 90       # if the time to reset ≥ window − this, the window has not started
LIMIT_FULL = 95              # the "limit reached" flag holds while a window is above this percentage

ERRORS = {
    "needs_auth": "Codex login is invalid. Run `codex` in a terminal and log in once.",
    "rate_limited": "The Codex usage server is rate limiting requests; waiting.",
    "network": "Could not reach the Codex usage server.",
    "bad_response": "Could not parse the Codex usage response.",
    "auth_unreadable": "Codex login file could not be read.",
}


# ---------------------------------------------------------------- outside world

def codex_home(home=None):
    """The account's Codex folder; None is the default account."""
    return home or os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")


class AuthUnreadable(Exception):
    """auth.json exists but cannot be read now (no permission, half written): not a logout."""
    code = "auth_unreadable"


def read_auth(home=None):
    """→ None (no ChatGPT login) | {"token": str, "account_id": str|None}.
    Raises AuthUnreadable when the file is there but cannot be read or parsed."""
    try:
        with open(os.path.join(codex_home(home), "auth.json")) as fh:
            data = json.load(fh)
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        raise AuthUnreadable() from None
    tokens = data.get("tokens") if isinstance(data, dict) else None
    if not isinstance(tokens, dict):
        return None
    token = tokens.get("access_token")
    if not isinstance(token, str) or not token:
        return None
    acc = tokens.get("account_id")
    return {"token": token, "account_id": acc if isinstance(acc, str) and acc else None}


def find_cli():
    return shutil.which("codex")


def run_app_server(cli, timeout=APP_SERVER_TIMEOUT, home=None):
    """A single read over `codex app-server` stdio JSON-RPC → result dict | None. Calls no model.

    Reading never blocks (`select` + `os.read`, its own line buffer); the time limit is strict on a
    monotonic clock: even if the server writes half a line and hangs, the process is killed at `timeout`."""
    try:
        env = dict(os.environ, CODEX_HOME=home) if home else None
        p = subprocess.Popen([cli, "app-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, env=env)
    except OSError:
        return None
    deadline = time.monotonic() + timeout
    fd = p.stdout.fileno()
    buf = [b""]
    try:
        def send(obj):
            p.stdin.write((json.dumps(obj) + "\n").encode())
            p.stdin.flush()

        def lines():
            while True:
                left = deadline - time.monotonic()
                if left <= 0:
                    return
                ready, _, _ = select.select([fd], [], [], min(1.0, left))
                if not ready:
                    continue
                chunk = os.read(fd, 65536)
                if not chunk:
                    return  # the server exited
                parts = (buf[0] + chunk).split(b"\n")
                buf[0] = parts.pop()
                if len(buf[0]) > 4 << 20:
                    return  # huge output without a line ending: give up
                yield from parts

        def wait_for(msg_id):
            for line in lines():
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if isinstance(msg, dict) and msg.get("id") == msg_id:
                    return msg
            return None

        send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
              "params": {"clientInfo": {"name": "kotabar", "version": plugin_version()}}})
        if not wait_for(1):
            return None
        send({"jsonrpc": "2.0", "method": "initialized"})
        send({"jsonrpc": "2.0", "id": 2, "method": "account/rateLimits/read"})
        msg = wait_for(2)
        return msg.get("result") if msg and isinstance(msg.get("result"), dict) else None
    except (OSError, ValueError):
        return None
    finally:
        p.kill()
        try:
            p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        for fh in (p.stdin, p.stdout):
            try:
                fh.close()
            except OSError:
                pass


FULL_SCAN_EVERY = 60         # the whole session history is globbed at most this often (s)
RECENT_KEEP = 10             # newest files from the last full scan, checked every round

_scan_caches = {}   # Codex folder → {"at": last full scan, "recent": newest files then}


def reset():
    """For tests: forget the session file cache."""
    _scan_caches.clear()


def _newest(paths, limit):
    stamped = []
    for f in set(paths):
        try:
            stamped.append((os.path.getmtime(f), f))
        except OSError:
            pass
    stamped.sort(reverse=True)
    return [f for _, f in stamped[:limit]]


def _recent_day_dirs(now, home=None):
    """Codex files a session under sessions/YYYY/MM/DD of its start day: today and yesterday,
    local and UTC, cover every session started since the last full scan."""
    days = set()
    for t in (now, now - 86400):
        days.add(time.strftime("%Y/%m/%d", time.localtime(t)))
        days.add(time.strftime("%Y/%m/%d", time.gmtime(t)))
    return [os.path.join(codex_home(home), "sessions", d) for d in sorted(days)]


def rollout_paths(limit=ROLLOUT_FILES, now=None, home=None):
    """Newest session logs. The whole history is globbed at most every FULL_SCAN_EVERY seconds;
    in between only the files that were newest then and the recent day folders are checked (a
    resumed old session keeps writing to its old file, so the full scan still runs)."""
    now = time.time() if now is None else now
    cache = _scan_caches.setdefault(codex_home(home), {"at": None, "recent": []})
    if cache["at"] is None or now - cache["at"] >= FULL_SCAN_EVERY:
        files = glob.glob(os.path.join(codex_home(home), "sessions", "*", "*", "*", "rollout-*.jsonl"))
        cache.update(at=now, recent=_newest(files, RECENT_KEEP))
        return cache["recent"][:limit]
    fresh = [f for d in _recent_day_dirs(now, home) for f in glob.glob(os.path.join(d, "rollout-*.jsonl"))]
    return _newest(cache["recent"] + fresh, limit)


def read_tail(path, size=TAIL_BYTES):
    try:
        with open(path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            end = fh.tell()
            fh.seek(max(0, end - size))
            data = fh.read()
    except OSError:
        return ""
    text = data.decode("utf-8", errors="replace")
    if end > size:
        text = text.split("\n", 1)[-1]  # drop the truncated first line
    return text


class Deps:
    def __init__(self, now=time.time, http=http_get_json, read_auth=read_auth, cli=find_cli,
                 app_server=run_app_server, rollouts=None):
        self.now, self.http, self.read_auth = now, http, read_auth
        self.cli, self.app_server = cli, app_server
        self.rollouts = rollouts or (lambda: [read_tail(p) for p in rollout_paths()])

    @classmethod
    def for_account(cls, home=None):
        """The real outside world of one account (None: the default account)."""
        return cls(read_auth=lambda: read_auth(home),
                   app_server=lambda cli: run_app_server(cli, home=home),
                   rollouts=lambda: [read_tail(p) for p in rollout_paths(home=home)])


# ---------------------------------------------------------------- windows

def _window(seconds, pct, resets_at, now, *, empty=False):
    if seconds == 5 * 3600:
        wid, label = "session", "5h"
    elif seconds == 7 * 86400:
        wid, label = "weekly", "7d"
    else:
        hours = round(seconds / 3600)
        wid, label = f"w{int(seconds)}", (f"{hours // 24}d" if hours % 24 == 0 else f"{hours}h")
    w = {"id": wid, "label": label, "percent": pct, "resets_at": resets_at, "window_seconds": seconds}
    if empty:
        w.update(percent=0, not_started=True)
    if pct == 0 and resets_at is not None and resets_at - now >= seconds - NOT_STARTED_SLACK:
        w["resets_at"] = None
        w["not_started"] = True
        w["pending_reset"] = resets_at  # stays fixed once started; collect compares two readings
    return w


def _started(w):
    """Count the window as started (the reset time comes back)."""
    if w.get("not_started"):
        w["resets_at"] = w.get("pending_reset")
        w.pop("not_started", None)
    w.pop("pending_reset", None)


def _settle_not_started(store, reading):
    """In a window that has not started the server always gives the reset as "now + window", so it
    drifts forward on every reading. In a started window it is fixed. If the same reset time is seen
    in two readings (at least 1 min apart), or the log file (a model call) gave that time, the window
    has started; 0% and "time left ≈ window" alone cannot tell (2026-11-18: a freshly started window
    showed as "Not used")."""
    seen = store.setdefault("seen_resets", {})
    t = reading.get("measured_at") or 0
    for w in reading.get("windows") or []:
        reset = w.get("pending_reset") if w.get("not_started") else w.get("resets_at")
        if reset is None:
            continue
        wid = w["id"]
        rollout_key = f"{wid}:rollout"
        if reading.get("source") == "rollout":
            _started(w)                      # a log line = the model was called
            seen[rollout_key] = [reset, t, True]
            continue
        prev = seen.get(wid)
        rollout = seen.get(rollout_key)
        same_remote_reset = prev and abs(prev[0] - reset) <= RESET_MATCH
        same_rollout_reset = rollout and abs(rollout[0] - reset) <= RESET_MATCH
        if same_rollout_reset or (same_remote_reset and (prev[2] or t - prev[1] >= 60)):
            _started(w)
        if not same_remote_reset:
            seen[wid] = [reset, t, not w.get("not_started")]
        elif not w.get("not_started"):
            prev[2] = True
        if not w.get("not_started"):
            w.pop("pending_reset", None)


def _sorted(windows):
    order = {"session": 0, "weekly": 1}
    return sorted(windows, key=lambda w: (order.get(w["id"], 2), w["window_seconds"]))


def _with_empty_primary(windows, primary, now):
    """A weekly secondary window can outlive an empty five-hour primary slot.

    A weekly window in the primary slot itself is a weekly-only plan.
    """
    if ((primary is None or (isinstance(primary, dict) and all(v is None for v in primary.values())))
            and any(w["id"] == "weekly" for w in windows)):
        windows.append(_window(5 * 3600, None, None, now, empty=True))
    return _sorted(windows)


def _keep_unfinished(old_reading, reading, now):
    """A window cannot reset before its reset time. When a new reading calls a window unused
    (an empty or missing slot) while the old reading still had it running, the old window is kept
    with its own source and measurement time, so it ages as the old value it is."""
    if not old_reading:
        return
    old = {w["id"]: w for w in old_reading.get("windows") or []
           if not w.get("not_started") and (w.get("resets_at") or 0) > now}
    for i, w in enumerate(reading.get("windows") or []):
        prev = old.get(w["id"])
        if prev is None or not w.get("not_started"):
            continue
        kept = dict(prev)
        kept.setdefault("source", old_reading.get("source"))
        kept.setdefault("measured_at", old_reading.get("measured_at"))
        reading["windows"][i] = kept


def parse_wham(body, now):
    """wham/usage response → (windows, plan, limit_reached)."""
    if not isinstance(body, dict):
        return [], None, False
    rl = body.get("rate_limit") if isinstance(body.get("rate_limit"), dict) else {}
    windows = []
    for key in ("primary_window", "secondary_window"):
        w = rl.get(key)
        if not isinstance(w, dict):
            continue
        pct, secs = num(w.get("used_percent")), num(w.get("limit_window_seconds"))
        if not secs or secs <= 0:
            continue
        if pct is None and (secs != 5 * 3600 or w.get("used_percent") is not None):
            continue
        reset = epoch(w.get("reset_at"))         # an implausible reset time counts as unknown
        if reset is None and num(w.get("reset_after_seconds")) is not None:
            reset = epoch(now + num(w.get("reset_after_seconds")))
        empty = pct is None and w.get("reset_at") is None and w.get("reset_after_seconds") is None
        windows.append(_window(secs, pct, reset, now, empty=empty))
    plan = body.get("plan_type") if isinstance(body.get("plan_type"), str) else None
    reached = rl.get("limit_reached") is True or bool(body.get("rate_limit_reached_type"))
    return _with_empty_primary(windows, rl.get("primary_window"), now), plan, reached


def reset_credits_wham(body):
    """Number of free full reset credits; None if unknown."""
    rc = body.get("rate_limit_reset_credits") if isinstance(body, dict) else None
    n = num(rc.get("available_count")) if isinstance(rc, dict) else None
    return int(n) if n is not None and n >= 0 else None


def reset_credits_app(result):
    rc = result.get("rateLimitResetCredits") if isinstance(result, dict) else None
    n = num(rc.get("availableCount")) if isinstance(rc, dict) else None
    return int(n) if n is not None and n >= 0 else None


def _parse_rl_block(rl, now, pct_key, mins_key, reset_key):
    windows = []
    for key in ("primary", "secondary"):
        w = rl.get(key)
        if not isinstance(w, dict):
            continue
        pct, mins = num(w.get(pct_key)), num(w.get(mins_key))
        if not mins or mins <= 0:
            continue
        if pct is None and (mins != 300 or w.get(pct_key) is not None):
            continue
        empty = pct is None and w.get(reset_key) is None
        windows.append(_window(mins * 60, pct, epoch(w.get(reset_key)), now, empty=empty))
    return _with_empty_primary(windows, rl.get("primary"), now)


def parse_app_server(result, now):
    """account/rateLimits/read result → (windows, plan, limit_reached). The explicit `codex` bucket takes priority."""
    if not isinstance(result, dict):
        return [], None, False
    by_id = result.get("rateLimitsByLimitId")
    rl = by_id.get("codex") if isinstance(by_id, dict) else None
    if not isinstance(rl, dict):
        rl = result.get("rateLimits")
        if not isinstance(rl, dict) or rl.get("limitId") not in (None, "codex"):
            return [], None, False
    windows = _parse_rl_block(rl, now, "usedPercent", "windowDurationMins", "resetsAt")
    plan = rl.get("planType") if isinstance(rl.get("planType"), str) else None
    return windows, plan, bool(rl.get("rateLimitReachedType"))


def parse_rollout(text, now):
    """Log file tail → {"windows", "measured_at", "plan", "limit_reached_at"} | None.

    Takes the last quota line with `limit_id == "codex"`. If a turn after it ended with
    `usage_limit_exceeded`, the limit counts as reached (even if the last line says 99%)."""
    best = None
    reached_at = None
    for line in text.splitlines():
        if '"rate_limits"' not in line and "usage_limit_exceeded" not in line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            continue  # truncated or broken line; earlier ones stay valid
        ts = parse_iso(msg.get("timestamp")) if isinstance(msg, dict) else None
        payload = msg.get("payload") if isinstance(msg, dict) else None
        if ts is None or not isinstance(payload, dict):
            continue
        if ts > now + FUTURE_SLACK:
            continue  # a line stamped far ahead of the clock would never turn stale and would win every round
        if payload.get("type") == "task_complete":
            err = payload.get("error")
            if isinstance(err, dict) and err.get("codex_error_info") == "usage_limit_exceeded":
                reached_at = ts
            continue
        rl = payload.get("rate_limits")
        if not isinstance(rl, dict) or rl.get("limit_id", "codex") not in (None, "codex"):
            continue
        windows = _parse_rl_block(rl, ts, "used_percent", "window_minutes", "resets_at")
        if not windows:
            continue
        if best is None or ts >= best["measured_at"]:
            plan = rl.get("plan_type") if isinstance(rl.get("plan_type"), str) else None
            best = {"windows": windows, "measured_at": ts, "plan": plan}
    if best is None:
        return None
    # A limit event does not remeasure the percentages: the measurement time stays at the last real
    # reading, otherwise an old percentage would look fresh.
    best["limit_reached_at"] = reached_at if reached_at and reached_at >= best["measured_at"] else None
    return best


# ---------------------------------------------------------------- collection

def _set_error(store, code, now, detail=None):
    store["last_error"] = {"code": code, "at": now, "detail": detail}
    store["error"] = {"code": code, "message": ERRORS.get(code, code), "at": now}
    if detail:
        store["error"]["detail"] = detail


def _newest_rollout(deps, now):
    best = None
    for text in deps.rollouts():
        r = parse_rollout(text, now)
        if r and (best is None or r["measured_at"] > best["measured_at"]):
            best = r
    return best


def _fetch_remote(store, deps, auth, now):
    """wham/usage, otherwise app-server. Returns the reading on success, otherwise None (the error goes to store)."""
    headers = {"Authorization": f"Bearer {auth['token']}"}
    if auth.get("account_id"):
        headers["ChatGPT-Account-Id"] = auth["account_id"]
    status, hdrs, body = deps.http(USAGE_URL, headers)
    if status == 200:
        windows, plan, reached = parse_wham(body, now)
        if windows:
            clear_backoff(store)
            store["reset_credits"] = reset_credits_wham(body)
            return {"windows": windows, "measured_at": now, "source": "api", "plan": plan,
                    "limit_reached_at": now if reached else None}
        _set_error(store, "bad_response", now)
    elif status == 429:
        apply_backoff(store, hdrs, now)
        _set_error(store, "rate_limited", now)
        return None  # app-server is not tried during backoff either
    elif status in (401, 403):
        _set_error(store, "needs_auth", now)
    elif status is None:
        _set_error(store, "network", now)
    else:
        _set_error(store, "bad_response", now, detail=f"HTTP {status}")

    # Fallback: Codex's own client (it can refresh its own login).
    if store["error"]["code"] == "needs_auth":
        # A login problem is retried after 5 min even if an earlier, different error stood the
        # app-server down for 30 min: the stand-down ends at min(current, now + 5 min).
        store["app_server_off_until"] = min(store.get("app_server_off_until", 0),
                                            now + APP_SERVER_AUTH_STAND_DOWN)
    if now < store.get("app_server_off_until", 0):
        return None
    cli = deps.cli()
    if not cli:
        return None
    result = deps.app_server(cli)
    windows, plan, reached = parse_app_server(result, now)
    if not windows:
        stand_down = APP_SERVER_AUTH_STAND_DOWN if store["error"]["code"] == "needs_auth" else APP_SERVER_STAND_DOWN
        store["app_server_off_until"] = now + stand_down
        return None
    store["reset_credits"] = reset_credits_app(result)
    return {"windows": windows, "measured_at": now, "source": "app-server", "plan": plan,
            "limit_reached_at": now if reached else None}


def collect(store, deps=None, force=False):
    deps = deps or Deps()
    now = deps.now()
    try:
        auth = deps.read_auth()
    except AuthUnreadable:
        # The login file is there but unreadable right now (permission, half written): skip the round.
        # The reading, backoff and seen resets stay; the reading ages and shows as stale on its own.
        # Only last_error is written (same shape _set_error uses; "error" is left alone), so the
        # view can say why the numbers are not moving.
        store["last_error"] = {"code": "auth_unreadable", "at": now, "detail": None}
        return store
    if auth is None:
        # No login, no provider; old log files must not show an account that has logged out.
        store.clear()
        store["present"] = False
        return store
    if (store.get("last_error") or {}).get("code") == "auth_unreadable":
        store["last_error"] = None   # the login reads again, so the cause is gone
    cap_backoff(store, now)
    rollout = _newest_rollout(deps, now)
    if rollout:
        rollout["source"] = "rollout"
        _settle_not_started(store, rollout)   # even if it does not win: the model was called at this reset time
    store["present"] = True

    if auth is not None and now >= store.get("backoff_until", 0):
        if now - store.get("last_fetch", 0) >= _floor(store, force):
            store["last_fetch"] = now
            remote = _fetch_remote(store, deps, auth, now)
            if remote:
                _settle_not_started(store, remote)
                _keep_unfinished(store.get("reading"), remote, now)
                store["reading"] = remote
                store["error"] = None
                store["remote_ok_at"] = now

    current = store.get("reading")
    # If the log file gave a newer reading it wins; when the current value also comes from the log,
    # a line with the same timestamp (updated within the same round) is accepted too.
    if rollout and (current is None or rollout["measured_at"] > current["measured_at"]
                    or (current.get("source") == "rollout" and rollout["measured_at"] == current["measured_at"])):
        # As of the log line's own time: read again after the reset, it still says nothing about the new window
        _keep_unfinished(current, rollout, rollout["measured_at"])
        store["reading"] = rollout
    return store


def mark_offline(store, now):
    """As in claude.mark_offline."""
    if store.get("present"):
        _set_error(store, "network", now)


def mark_online(store, now):
    """As in claude.mark_online."""
    if (store.get("error") or {}).get("code") == "network" and now < store.get("backoff_until", 0):
        _set_error(store, "rate_limited", now)


def _floor(store, force):
    if (store.get("error") or {}).get("code") == "network":
        return NETWORK_RETRY
    return MIN_FETCH_FORCED if force else MIN_FETCH


def due(store, now):
    """For the watcher: is collection needed this round even if no file changed? → (needed, forced)."""
    if not store.get("present", True) or now < store.get("backoff_until", 0):
        return False, False
    last = store.get("last_fetch", 0)
    for w in (store.get("reading") or {}).get("windows") or []:
        r = w.get("resets_at")
        if r is not None and last < r <= now:
            return now - last >= MIN_FETCH_FORCED, True
    return now - last >= _floor(store, False), False


def signature(home=None):
    """Signature of the log files and the login file; a change triggers collection."""
    sig = []
    for p in rollout_paths(1, home=home) + [os.path.join(codex_home(home), "auth.json")]:
        try:
            st = os.stat(p)
            sig.append((p, st.st_mtime_ns, st.st_size))
        except OSError:
            sig.append(None)
    return sig


# ---------------------------------------------------------------- public view

def view(store, now=None):
    if not store.get("present"):
        return None
    now = time.time() if now is None else now
    reading = store.get("reading") or {}
    measured = reading.get("measured_at")
    stale = measured is None or now - measured > STALE_AFTER
    # As in claude.view: a value measured before the network went away is withheld; Codex's own
    # log line written just before is still shown. `error` (not `last_error`) is the current one:
    # a successful request clears it.
    cur = store.get("error")
    lost = cur.get("at", 0) if cur and cur.get("code") == "network" else None
    windows, full_window_open = [], False
    for w in reading.get("windows") or []:
        out = dict(w)
        # A window kept from an older reading (_keep_unfinished) carries its own source and measurement.
        w_measured = w.get("measured_at", measured)
        grace = OFFLINE_GRACE if w.get("source", reading.get("source")) == "rollout" else 0
        offline = lost is not None and (w_measured is None or w_measured <= lost - grace)
        out["offline"] = offline
        reset = w.get("resets_at")
        if offline:
            out["percent"] = None
        if reset is not None and reset <= now:
            out["percent"] = None
            out["reset_passed"] = True
        elif (out.get("percent") or 0) >= LIMIT_FULL:
            full_window_open = True
        out["resets_at"] = iso(reset)
        w_stale = stale if w_measured is measured else (w_measured is None or now - w_measured > STALE_AFTER)
        out.update(source=w.get("source", reading.get("source")), measured_at=iso(w_measured), stale=w_stale)
        windows.append(out)
    err = store.get("last_error") or store.get("error")
    error = None
    backoff_until = store.get("backoff_until", 0)
    # A 429 whose wait is still running keeps explaining the wait until it ends, however long
    # Retry-After made it; other errors age out of the view after STALE_AFTER.
    waiting = bool(err) and err["code"] == "rate_limited" and backoff_until > now
    if err and (waiting or now - err["at"] <= STALE_AFTER):
        code, detail = err["code"], err.get("detail")
        message = ERRORS.get(code, code)
        if detail:
            message = f"{message} ({detail})"
        error = {"code": code, "message": message, "at": iso(err["at"]), "detail": detail}
    # The panel shows an error only until a remote read succeeds after it; the last one stays in
    # `last_error` for `status`, where it explains a fallback or an earlier failure.
    shown = error
    if error and not waiting and store.get("remote_ok_at", 0) >= err["at"]:
        shown = None
    return {
        "id": "codex",
        "name": "Codex",
        "plan": reading.get("plan"),
        # The label follows the reading's age; recent errors are shown independently.
        "status": ("stale" if stale else "ok") if windows else "error",
        "measured_at": iso(measured),
        "stale": stale,
        "offline": any(w["offline"] for w in windows),
        "limit_reached": bool(reading.get("limit_reached_at")) and full_window_open,
        "reset_credits": store.get("reset_credits"),
        "windows": windows,
        "error": shown,
        "last_error": error if shown is None else None,
        "retry_after": iso(store["backoff_until"]) if store.get("backoff_until", 0) > now else None,
    }
