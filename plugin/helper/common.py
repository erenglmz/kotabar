"""Shared helpers: paths, time, atomic JSON writes, HTTP."""
import http.client
import json
import os
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone


def plugin_version():
    """The plugin's version from plugin.json, so requests always name the version actually running."""
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "plugin.json")
    try:
        with open(path) as fh:
            v = json.load(fh).get("version")
    except (OSError, ValueError, AttributeError):
        return "unknown"
    return v if isinstance(v, str) and v else "unknown"


USER_AGENT = f"kotabar/{plugin_version()} (Dux Shell plugin)"


def state_dir():
    base = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    return os.path.join(base, "kotabar")


def cache_dir():
    base = os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
    return os.path.join(base, "kotabar")


def iso(ts):
    if not isinstance(ts, (int, float)):
        return None
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="seconds")


def parse_iso(value):
    """ISO 8601 text → epoch seconds; None if it cannot be parsed."""
    if not isinstance(value, str) or not value:
        return None
    try:
        dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.timestamp()


def num(value):
    """Finite number → float; bool, NaN, text etc. → None."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    if value != value or value in (float("inf"), float("-inf")):
        return None
    return float(value)


def read_json(path, default=None):
    try:
        with open(path) as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return default


def write_json(path, obj):
    """Atomic write: a reader never sees a half-written file. The file is readable by the user only
    (600): it contains session titles and agent descriptions (Claude Code keeps its own logs at 600 too)."""
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump(obj, fh, ensure_ascii=False, indent=1)
    os.replace(tmp, path)


def tighten_state_dir():
    """Restrict state files that older versions left world-readable (644) to the user."""
    d = state_dir()
    try:
        os.chmod(d, 0o700)
        for name in os.listdir(d):
            p = os.path.join(d, name)
            if os.path.isfile(p):
                os.chmod(p, 0o600)
    except OSError:
        pass


def http_get_json(url, headers, timeout=15):
    """→ (status code | None, headers dict, body | None). Network error: (None, {}, None).

    Error status codes do not raise; the provider decides.
    """
    headers = dict(headers)
    headers.setdefault("User-Agent", USER_AGENT)
    headers.setdefault("Accept", "application/json")
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            status, hdrs = resp.status, dict(resp.headers)
    except urllib.error.HTTPError as e:
        raw, status, hdrs = e.read(), e.code, dict(e.headers or {})
    except (urllib.error.URLError, OSError, TimeoutError):
        return None, {}, None
    except (ValueError, http.client.HTTPException):
        # Invalid header value (e.g. a trailing newline in the token): the exception text contains
        # the token and must not leak.
        return None, {}, None
    try:
        body = json.loads(raw) if raw else None
    except ValueError:
        body = None
    return status, hdrs, body


BACKOFF_BASE = 60
BACKOFF_CAP = 900


def apply_backoff(store, headers, now):
    """Wait after a 429: 60 s × 2^n (at most 15 min); Retry-After only extends it and may exceed the cap.
    The wait is written to `store`, so it survives a restart."""
    n = store.get("backoff_n", 0)
    wait = min(BACKOFF_BASE * 2 ** min(n, 16), BACKOFF_CAP)
    ra = retry_after_seconds(headers, now)
    if ra is not None:
        wait = max(wait, ra)
    store["backoff_n"] = n + 1
    store["backoff_until"] = now + wait


def clear_backoff(store):
    store["backoff_n"] = 0
    store["backoff_until"] = 0


def retry_after_seconds(headers, now=None):
    """Retry-After header (seconds or an HTTP date) → seconds; None if absent."""
    value = None
    for k, v in (headers or {}).items():
        if k.lower() == "retry-after":
            value = str(v).strip()
            break
    if not value:
        return None
    if value.isdigit():
        return int(value)
    try:
        from email.utils import parsedate_to_datetime
        dt = parsedate_to_datetime(value)
        return max(0, int(dt.timestamp() - (now if now is not None else time.time())))
    except (TypeError, ValueError):
        return None
