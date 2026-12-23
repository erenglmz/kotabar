"""Claude provider.

Source: `GET api.anthropic.com/api/oauth/usage`, using Claude Code's own login
(`<CLAUDE_CONFIG_DIR | ~/.claude>/.credentials.json`, read-only).

Rules:
- An expired (or nearly expired) token is never sent: the endpoint answers it with
  429 + Retry-After≈3600 instead of 401, and we would look locked out for an hour.
- Only the Claude CLI refreshes the token: `claude -p` with empty stdin (verified, 2026-11-17).
  Success is measured by `expiresAt` moving forward, not by the exit code.
- 401 → reread the credentials file and retry once if the token changed.
- 429 → 60 s × 2^n (at most 15 min), Retry-After only extends it; the wait is persisted.
- No percentage is made up on failure: the last reading stays with its measurement time and shows as stale.
- The token is never stored or printed.
"""
import json
import os
import shutil
import subprocess
import time

from common import (FUTURE_SLACK, apply_backoff, cache_dir, cap_backoff, clear_backoff, epoch,
                    http_get_json, iso, num, parse_iso)

USAGE_URL = "https://api.anthropic.com/api/oauth/usage"

EXPIRY_SAFETY = 30          # with this many seconds left the token is no longer sent
RENEW_MARGIN = 240          # Claude Code only refreshes with ≤300 s left; 4 min is safe
RENEW_COOLDOWN = 600        # between attempts
RENEW_RETRY_CAP = 3600      # longest wait after repeated failures for the same token
RENEW_TIMEOUT = 30
# The usage endpoint returned 429 on every second request at ~1 min intervals (observed live
# 2026-12-16). Previous readings already arrived ~121 s apart.
MIN_FETCH = 120             # min gap between requests in normal polling
MIN_FETCH_FORCED = 30       # minimum in a forced round (startup, wake, window reset)
NETWORK_RETRY = 20          # retry after a network error (e.g. at startup before Wi-Fi is up)
STALE_AFTER = 15 * 60       # a reading older than this counts as "stale"
OFFLINE_GRACE = 60          # a status line value this close before a failed request is still shown (see view)

RENEW_ARGS = ["-p", "--no-session-persistence", "--strict-mcp-config",
              "--setting-sources", "user", "--settings", '{"disableAllHooks":true}']

FIVE_HOURS = 5 * 3600
SEVEN_DAYS = 7 * 86400

ERRORS = {
    "needs_auth": "Claude login is invalid. Run `claude` in a terminal and log in once.",
    "token_expired": "Claude login expired and could not be refreshed. Open `claude` in a terminal once.",
    "no_cli": "Claude login expired; the `claude` command needed to refresh it was not found.",
    "rate_limited": "The Claude usage server is rate limiting requests; waiting.",
    "forbidden": "The Claude usage server denied access (403).",
    "network": "Could not reach the Claude usage server.",
    "bad_response": "Could not parse the Claude usage response.",
}


# ---------------------------------------------------------------- outside world

def config_dir(folder=None):
    """The account's Claude Code folder; None is the default account."""
    return folder or os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")


def read_credentials(folder=None):
    """→ None (no login) | {"token": str|None, "expires_at": float|None}."""
    path = os.path.join(config_dir(folder), ".credentials.json")
    try:
        with open(path) as fh:
            data = json.load(fh)
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        return {"token": None, "expires_at": None}
    oauth = data.get("claudeAiOauth") if isinstance(data, dict) else None
    if not isinstance(oauth, dict):
        return None
    token = oauth.get("accessToken")
    exp = num(oauth.get("expiresAt"))
    return {"token": token if isinstance(token, str) and token else None,
            "expires_at": exp / 1000 if exp is not None else None}


def find_cli():
    return shutil.which("claude")


def run_renewal(cli, folder=None):
    """`claude -p` with empty stdin: refreshes an old token on startup and, having no input,
    exits without calling a model. Output is discarded (in case the token is echoed).
    For an added account (`folder`) Claude Code is pointed at that account's folder."""
    probe = os.path.join(cache_dir(), "claude-probe")
    os.makedirs(probe, exist_ok=True)
    # When run from inside a Claude Code session, the child process uses the parent session's id
    # and never touches the file. CLAUDE_CONFIG_DIR is not added: when set for the default account
    # Claude Code looks for its settings file in the wrong place (happened on 2026-11-17).
    env = {k: v for k, v in os.environ.items()
           if k != "CLAUDECODE" and not k.startswith("CLAUDE_CODE_")}
    if folder:
        env["CLAUDE_CONFIG_DIR"] = folder
    env["PWD"] = probe
    try:
        subprocess.run([cli, *RENEW_ARGS], cwd=probe, env=env,
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=RENEW_TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        pass


def observation_path(account_id=None):
    """Status line observation file. Schema (shared with the limit skill):
    {"epoch": s, "five": %, "seven": %, "five_reset": s?, "seven_reset": s?}
    Each added account has its own file (`claude-usage.<id>.json`): two accounts' percentages
    must never land in the same file."""
    custom = os.environ.get("KOTABAR_CLAUDE_OBSERVATION")
    base = custom or os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/tmp", "claude-usage.json")
    if not account_id:
        return base
    root, ext = os.path.splitext(base)
    return f"{root}.{account_id}{ext}"


def read_observation(path=None):
    """→ None | {"measured_at": s, "session": (%, reset|None), "weekly": (%, reset|None)}.
    Two zero values count as "not measured" (some writers write 0 during a 429)."""
    try:
        with open(path or observation_path()) as fh:
            d = json.load(fh)
    except (OSError, ValueError):
        return None
    if not isinstance(d, dict):
        return None
    t = epoch(d.get("epoch"))
    if t is None:
        return None              # missing, or not epoch seconds (e.g. milliseconds from another writer)
    out = {"measured_at": t}
    for key, wid in (("five", "session"), ("seven", "weekly")):
        pct = num(d.get(key))
        if pct is not None and 0 <= pct <= 100:
            out[wid] = (pct, epoch(d.get(f"{key}_reset")))   # an implausible reset time counts as unknown
    if len(out) == 1 or (len(out) == 3 and out["session"][0] == out["weekly"][0] == 0):
        return None
    return out


class Deps:
    """Gates to the outside world, for testability."""

    def __init__(self, now=time.time, http=http_get_json, read_creds=read_credentials,
                 cli=find_cli, renew=run_renewal, observation=read_observation):
        self.now, self.http, self.read_creds = now, http, read_creds
        self.cli, self.renew, self.observation = cli, renew, observation

    @classmethod
    def for_account(cls, folder=None, account_id=None):
        """The real outside world of one account (None, None: the default account)."""
        return cls(read_creds=lambda: read_credentials(folder), renew=lambda cli: run_renewal(cli, folder),
                   observation=lambda: read_observation(observation_path(account_id)))


# ---------------------------------------------------------------- response parsing

def parse_usage(body):
    """Endpoint response → window list. `limits[]` is the main format, the old fields a fallback."""
    if not isinstance(body, dict):
        return []
    windows = []
    limits = body.get("limits")
    for item in limits if isinstance(limits, list) else []:
        if not isinstance(item, dict):
            continue
        pct = num(item.get("percent"))
        kind = item.get("kind")
        if pct is None:
            continue
        if kind == "session":
            wid, label, dur = "session", "5h", FIVE_HOURS
        elif kind == "weekly_all":
            wid, label, dur = "weekly", "7d", SEVEN_DAYS
        elif kind == "weekly_scoped":
            scope = item.get("scope")
            model = scope.get("model") if isinstance(scope, dict) else None
            name = model.get("display_name") if isinstance(model, dict) else None
            if not isinstance(name, str) or not name:
                continue
            wid, label, dur = f"weekly:{name}", name, SEVEN_DAYS
        else:
            continue  # unknown kind: skip instead of making something up
        windows.append({"id": wid, "label": label, "percent": pct,
                        "resets_at": parse_iso(item.get("resets_at")), "window_seconds": dur})
    have = {w["id"] for w in windows}
    for key, wid, label, dur in (("five_hour", "session", "5h", FIVE_HOURS),
                                 ("seven_day", "weekly", "7d", SEVEN_DAYS)):
        block = body.get(key)
        if wid in have or not isinstance(block, dict):
            continue
        pct = num(block.get("utilization"))
        if pct is None:
            continue
        windows.append({"id": wid, "label": label, "percent": pct,
                        "resets_at": parse_iso(block.get("resets_at")), "window_seconds": dur})
    if windows and not any(w["id"] == "session" for w in windows):
        # An empty session slot still describes a five-hour window. Prefer a measured
        # value from either response format over the empty slot in the other format.
        # A response with no measured window at all stays a bad response, so it never
        # replaces a good reading.
        empty = [item for item in (limits if isinstance(limits, list) else [])
                 if isinstance(item, dict) and item.get("kind") == "session" and item.get("percent") is None]
        block = body.get("five_hour")
        if isinstance(block, dict) and block.get("utilization") is None:
            empty.append(block)
        elif "five_hour" in body and block is None:
            empty.append({})
        if empty:
            reset = next((item["resets_at"] for item in empty if item.get("resets_at") is not None), None)
            window = {"id": "session", "label": "5h", "percent": 0 if reset is None else None,
                      "resets_at": parse_iso(reset), "window_seconds": FIVE_HOURS}
            if reset is None:
                window["not_started"] = True
            windows.append(window)
    order = {"session": 0, "weekly": 1}
    windows.sort(key=lambda w: (order.get(w["id"], 2), w["id"]))
    return windows


# ---------------------------------------------------------------- collection

def should_renew(renew, expires_at, now):
    last = renew.get("last_attempt")
    if last is None:
        return True
    if renew.get("attempted_for") == expires_at:
        wait = min(RENEW_COOLDOWN * 2 ** min(renew.get("failures", 0), 16), RENEW_RETRY_CAP)
    else:
        wait = RENEW_COOLDOWN
    return now - last >= wait


def _set_error(store, code, now, detail=None):
    store["error"] = {"code": code, "message": ERRORS.get(code, code), "at": now}
    if detail:
        store["error"]["detail"] = detail


def _try_renew(store, deps, creds, now):
    renew = store.setdefault("renew", {})
    exp = creds["expires_at"]
    if not should_renew(renew, exp, now):
        return creds
    cli = deps.cli()
    if not cli:
        _set_error(store, "no_cli", now)
        return creds
    renew.update(attempted_for=exp, last_attempt=now)
    deps.renew(cli)
    after = deps.read_creds()
    if after and after.get("expires_at") is not None and after["expires_at"] > exp:
        renew["failures"] = 0
        renew["renewed_at"] = now
        return after
    renew["failures"] = renew.get("failures", 0) + 1
    return after or creds


def _headers(token):
    return {"Authorization": f"Bearer {token}", "anthropic-beta": "oauth-2025-04-20"}


def _api_round(store, deps, creds, now, force):
    exp = creds.get("expires_at")
    if exp is not None and exp - now < RENEW_MARGIN:
        creds = _try_renew(store, deps, creds, now)
        exp = creds.get("expires_at")
    store["token_expires_at"] = exp

    if not creds.get("token"):
        _set_error(store, "needs_auth", now)
        return
    if exp is not None and exp - now <= EXPIRY_SAFETY:
        if (store.get("error") or {}).get("code") != "no_cli":
            _set_error(store, "token_expired", now)
        return
    if (store.get("error") or {}).get("code") in ("token_expired", "no_cli", "needs_auth"):
        store["error"] = None  # token valid again; the old login error no longer holds

    if now < store.get("backoff_until", 0):
        return
    if now - store.get("last_fetch", 0) < _floor(store, force):
        return

    store["last_fetch"] = now
    status, headers, body = deps.http(USAGE_URL, _headers(creds["token"]))
    if status == 401:
        fresh = deps.read_creds()
        fexp = (fresh or {}).get("expires_at")
        if (fresh and fresh.get("token") and fresh["token"] != creds["token"]
                and (fexp is None or fexp - now > EXPIRY_SAFETY)):
            status, headers, body = deps.http(USAGE_URL, _headers(fresh["token"]))

    if status == 200:
        windows = parse_usage(body)
        if not windows:
            _set_error(store, "bad_response", now)
            return
        store["reading"] = {"windows": _monotonic_api(store.get("reading"), windows, now),
                            "measured_at": now, "source": "api"}
        clear_backoff(store)
        store["error"] = None
    elif status == 429:
        apply_backoff(store, headers, now)
        _set_error(store, "rate_limited", now)
    elif status == 401:
        _set_error(store, "needs_auth", now)
    elif status == 403:
        _set_error(store, "forbidden", now)
    elif status is None:
        _set_error(store, "network", now)
    else:
        _set_error(store, "bad_response", now, detail=f"HTTP {status}")


def mark_offline(store, now):
    """The watcher saw the network go away: the values are withheld now, not at the next request."""
    if store.get("present"):
        _set_error(store, "network", now)


def mark_online(store, now):
    """The default route came back. Normally the forced round's request settles the network error;
    during a 429 wait no request is sent, so the outage error would stay (withholding the values)
    until the wait ends, up to hours. The wait's own error is put back instead."""
    if (store.get("error") or {}).get("code") == "network" and now < store.get("backoff_until", 0):
        _set_error(store, "rate_limited", now)


def _floor(store, force):
    """Minimum time between two API requests. Retry often without network (e.g. at startup before Wi-Fi)."""
    if (store.get("error") or {}).get("code") == "network":
        return NETWORK_RETRY
    return MIN_FETCH_FORCED if force else MIN_FETCH


RESET_MATCH = 120   # same window for two readings (API: fractional seconds, status line: whole)


def _verdict(old, new_pct, new_reset, *, observation_now=None):
    """A new value against the old window value: "newer" (new window or not comparable), "same_up"
    (same window, ≥), "stale" (lower in the same window, an older window, or an early rollover).

    When observation_now is given, a later reset needs API confirmation until the old window expires.

    Usage never goes down within a window. Without a new reset, a known old reset still guards
    against lower percentages. Every Claude Code session left open but idle reruns the status line
    every 5 s with its own last (old) quota
    and writes it to the file with the current time (seen live 2026-12-01: 3 sessions, value 44 ↔ 39)."""
    if not old or old.get("percent") is None:
        return "newer"
    # An implausible stored reset (e.g. kept from a ms epoch) is not comparable; otherwise every
    # later value would count as "an older window" and the bad one would stick.
    o_r = epoch(old.get("resets_at"))
    if o_r is None:
        return "newer"
    if new_reset is None or abs(o_r - new_reset) <= RESET_MATCH:
        return "same_up" if new_pct is not None and new_pct >= old["percent"] else "stale"
    if new_reset > o_r and (observation_now is None or observation_now >= o_r):
        return "newer"
    return "stale"


def _monotonic_api(old_reading, windows, now):
    """Keep the highest measured percentage within a window and the newer window across resets.
    A kept value retains its own source and measurement time."""
    old_reading = old_reading or {}
    old = {w["id"]: w for w in old_reading.get("windows") or []}
    for w in windows:
        previous = old.get(w["id"])
        reset = w["resets_at"]
        previous_reset = epoch(previous.get("resets_at")) if previous else None
        unused = w["id"] == "session" and w["percent"] == 0 and reset is None
        if unused and previous_reset is not None:
            # The server can leave the reset empty until the next window starts. A
            # known active window still takes precedence until its own reset passes.
            verdict = "newer" if previous_reset <= now else "stale"
        else:
            verdict = _verdict(previous, w["percent"], reset)
        if verdict != "stale":
            if reset is None and previous_reset is not None and previous_reset > now:
                w["resets_at"] = previous_reset     # left out this time, but still known
            w["source"], w["measured_at"] = "api", now
            continue
        if reset is None or previous["resets_at"] - reset > RESET_MATCH:
            w.pop("not_started", None)
            w.update(previous)
        w["percent"] = previous["percent"]
        w["source"] = previous.get("source", old_reading.get("source"))
        w["measured_at"] = previous.get("measured_at", old_reading.get("measured_at"))
    # A partial response can omit a previously known session entirely. Keep its original
    # measurement so the interface can distinguish that case from a weekly-only account.
    if "session" in old and not any(w["id"] == "session" for w in windows):
        session = dict(old["session"])
        session.setdefault("source", old_reading.get("source"))
        session.setdefault("measured_at", old_reading.get("measured_at"))
        windows.insert(0, session)
    return windows


def merge_observation(store, obs, now=None):
    """If the status line observation is newer than the API reading, it updates the 5 h / 7 d windows.
    Windows the observation does not give (e.g. a model-specific weekly) stay from the API, with their own times.
    A lower value in the same window or an early rollover is ignored (`_verdict`).
    An observation measured more than FUTURE_SLACK ahead of `now` is ignored: it would never turn stale
    and would override every later reading."""
    reading = store.get("reading") or {}
    base_t = reading.get("measured_at") or 0
    if not obs:
        return
    measured_at = obs["measured_at"]
    if measured_at < base_t or (measured_at == base_t and reading.get("source") != "statusline"):
        return
    if now is not None and measured_at > now + FUTURE_SLACK:
        return
    now = time.time() if now is None else now
    windows = {}
    for w in reading.get("windows") or []:
        w = dict(w)
        w.setdefault("source", reading.get("source"))
        w.setdefault("measured_at", base_t)
        windows[w["id"]] = w
    # A window cannot roll over before its old reset; an observation that claims one was measured
    # for another account (its status line ran with this account's settings). Such an observation
    # is dropped whole: its other window would look like this account's and leak in.
    for wid in ("session", "weekly"):
        old = windows.get(wid)
        o_r = epoch(old.get("resets_at")) if old and old.get("percent") is not None else None
        reset = obs[wid][1] if wid in obs else None
        if o_r is not None and reset is not None and reset > o_r + RESET_MATCH and measured_at < o_r:
            return
    taken = False
    for wid, label, dur in (("session", "5h", FIVE_HOURS), ("weekly", "7d", SEVEN_DAYS)):
        if wid in obs:
            pct, reset = obs[wid]
            old = windows.get(wid)
            # A replay can fill a previously skipped window after its reset.
            if old and measured_at <= (old.get("measured_at") or 0):
                continue
            if _verdict(old, pct, reset, observation_now=measured_at) == "stale":
                continue
            known_reset = epoch(old.get("resets_at")) if old and reset is None else None
            if known_reset is not None and known_reset > measured_at:
                reset = known_reset     # left out this time, but still known
            taken = True
            windows[wid] = {"id": wid, "label": label, "percent": pct, "resets_at": reset,
                            "window_seconds": dur, "source": "statusline", "measured_at": measured_at}
    if not taken:
        return
    order = {"session": 0, "weekly": 1}
    store["reading"] = {"windows": sorted(windows.values(), key=lambda w: (order.get(w["id"], 2), w["id"])),
                        "measured_at": measured_at, "source": "statusline"}


def collect(store, deps=None, force=False):
    """One collection round. `store` is the provider's persisted internal state (no token); updated in place."""
    deps = deps or Deps()
    now = deps.now()
    creds = deps.read_creds()
    if creds is None:
        store.clear()
        store["present"] = False
        return store
    store["present"] = True
    cap_backoff(store, now)
    _api_round(store, deps, creds, now, force)
    merge_observation(store, deps.observation(), now)
    return store


def due(store, now):
    """For the watcher: is collection needed this round even if no file changed? → (needed, forced)."""
    if not store.get("present", True):
        return False, False
    exp = store.get("token_expires_at")
    if exp is not None and exp - now < RENEW_MARGIN and should_renew(store.get("renew") or {}, exp, now):
        return True, False
    if now < store.get("backoff_until", 0):
        return False, False
    last = store.get("last_fetch", 0)
    # If a window in the reading has reset, ask for the new value right away (with the forced floor).
    for w in (store.get("reading") or {}).get("windows") or []:
        r = w.get("resets_at")
        if r is not None and last < r <= now:
            return now - last >= MIN_FETCH_FORCED, True
    return now - last >= _floor(store, False), False


def signature(folder=None, account_id=None):
    """Signature of the watched local files; a change triggers collection."""
    sig = []
    for p in (observation_path(account_id), os.path.join(config_dir(folder), ".credentials.json")):
        try:
            st = os.stat(p)
            sig.append((st.st_mtime_ns, st.st_size))
        except OSError:
            sig.append(None)
    return sig


# ---------------------------------------------------------------- public view

def view(store, now=None):
    """Internal state → the shape the interface reads. None without a login (the provider is not shown)."""
    if not store.get("present"):
        return None
    now = time.time() if now is None else now
    reading = store.get("reading") or {}
    measured = reading.get("measured_at")
    stale = measured is None or now - measured > STALE_AFTER
    err = store.get("error")
    # No network (a request failed, or the default route went away): a value measured before that is
    # not shown (the percentage is withheld, the reset time stays). Claude Code's own status line
    # reached the server itself, so one written just before (or after) the failure is still shown.
    lost = err.get("at", 0) if err and err.get("code") == "network" else None
    windows = []
    for w in reading.get("windows") or []:
        out = dict(w)
        wt = w.get("measured_at", measured)
        grace = OFFLINE_GRACE if w.get("source", reading.get("source")) == "statusline" else 0
        out["offline"] = lost is not None and (wt is None or wt <= lost - grace)
        if out["offline"]:
            out["percent"] = None
        reset = w.get("resets_at")
        if reset is not None and reset <= now:
            # The window reset after this reading: the old percentage is wrong now and the new one unknown.
            out["percent"] = None
            out["reset_passed"] = True
        out["resets_at"] = iso(reset)
        out.update(source=w.get("source", reading.get("source")), measured_at=iso(wt),
                   stale=wt is None or now - wt > STALE_AFTER)
        windows.append(out)
    return {
        "id": "claude",
        "name": "Claude",
        # The label follows the reading's age; the last attempt's error is kept separately in `error`.
        "status": ("stale" if stale else "ok") if windows else "error",
        "measured_at": iso(measured),
        "stale": stale,
        "offline": any(w["offline"] for w in windows),
        "windows": windows,
        "error": {"code": err["code"], "message": err["message"]} if err else None,
        "token_expires_at": iso(store.get("token_expires_at")),
        "retry_after": iso(store["backoff_until"]) if store.get("backoff_until", 0) > now else None,
    }
