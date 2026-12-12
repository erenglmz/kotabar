"""Measurement log: each account's window percentages over time, for the Limit chart.

Only real measurements are kept, each with the time it was measured and its source. Nothing is
interpolated or carried over: a stale window, a missing percent or a period kotaBar was not running
simply adds no point, and the chart shows that time as empty.

One file per account, `history/<account id>.json`:
    {"version": 1, "windows": {"session": [[t, percent, resets_at, source], ...], "weekly": [...]}}
`t` and `resets_at` are epoch seconds (resets_at may be null), `source` is the measurement's source
("api", "statusline", ...). Points are in time order.

Within one window (same resets_at) usage only grows, so a run of equal readings means the value
held for that whole time: the run is kept as its first and last point instead of every reading.
The log is bounded by age (RETAIN_DAYS) and by size (MAX_POINTS per window)."""

import os
import re

from common import num, parse_iso, read_json, state_dir, write_json

VERSION = 1
RETAIN_DAYS = 35            # the longest view is one month
MAX_POINTS = 12000          # per window; a busy day changes the 5-hour value a few hundred times
WRITE_EVERY = 60.0
SAME_RESET = 300            # reset times this close (s) belong to the same window          # a run that only gets longer is written at most this often (s)
_ID = re.compile(r"^[a-z0-9][a-z0-9-]{0,40}$")


def history_dir():
    return os.path.join(state_dir(), "history")


def path_for(account_id):
    if not isinstance(account_id, str) or not _ID.match(account_id):
        raise ValueError("bad account id")
    return os.path.join(history_dir(), f"{account_id}.json")


def _clean_points(points):
    out = []
    for p in points if isinstance(points, list) else []:
        if not isinstance(p, list) or len(p) != 4:
            continue
        t, pct = num(p[0]), num(p[1])
        reset = num(p[2]) if p[2] is not None else None
        if t is None or pct is None or (p[2] is not None and reset is None) or not isinstance(p[3], str):
            continue
        if out and t < out[-1][0]:
            continue
        out.append([int(t), pct, int(reset) if reset is not None else None, p[3]])
    return out


def load(account_id):
    """An account's log; empty if missing or unreadable (a broken file must not stop recording)."""
    data = read_json(path_for(account_id), {})
    wins = data.get("windows") if isinstance(data, dict) else None
    if not isinstance(wins, dict):
        return {}
    return {w: _clean_points(pts) for w, pts in wins.items() if isinstance(w, str)}


def forget(account_id):
    try:
        os.remove(path_for(account_id))
    except (FileNotFoundError, ValueError):
        pass


def add_point(points, t, pct, reset, source):
    """Append one reading. Returns "new" (a point was added), "extended" (the current run got
    longer), or None (not newer than the last point, so nothing changed)."""
    if points and t <= points[-1][0]:
        return None
    if points and reset is not None and points[-1][2] is not None and abs(reset - points[-1][2]) <= SAME_RESET:
        reset = points[-1][2]        # one window: sources round its reset time differently
    same = lambda p: p[1] == pct and p[2] == reset
    if len(points) >= 2 and same(points[-1]) and same(points[-2]):
        points[-1] = [t, pct, reset, source]
        return "extended"
    points.append([t, pct, reset, source])
    return "new"


def trim(points, now):
    cutoff = now - RETAIN_DAYS * 86400
    start = 0
    while start < len(points) and points[start][0] < cutoff:
        start += 1
    start = max(start, len(points) - MAX_POINTS)
    if start:
        del points[:start]


def readings(view):
    """(window id, t, percent, resets_at, source) for the fresh, measured windows of a provider view."""
    out = []
    for w in view.get("windows") or []:
        if not isinstance(w, dict) or w.get("stale"):
            continue
        pct, t = num(w.get("percent")), parse_iso(w.get("measured_at"))
        if pct is None or t is None or not isinstance(w.get("id"), str):
            continue
        reset = parse_iso(w.get("resets_at"))
        out.append((w["id"], int(t), pct, int(reset) if reset is not None else None,
                    str(w.get("source") or "")))
    return out


class Recorder:
    """Kept by the watcher: adds each round's new readings and writes the files that changed."""

    def __init__(self):
        self.logs = {}       # account id → {window id: points}
        self.dirty = {}      # account id → "new" | "extended"
        self.written = {}    # account id → time of the last write

    def _log(self, account_id):
        if account_id not in self.logs:
            self.logs[account_id] = load(account_id)
        return self.logs[account_id]

    def record(self, state, now):
        for view in state.get("providers") or []:
            acc = (view.get("account") or {}).get("id")
            if not isinstance(acc, str) or not _ID.match(acc):
                continue
            for wid, t, pct, reset, source in readings(view):
                if t > now + 300:
                    continue         # a clock far ahead must not block later readings
                log = self._log(acc)
                change = add_point(log.setdefault(wid, []), t, pct, reset, source)
                if change == "new" or (change and acc not in self.dirty):
                    self.dirty[acc] = change

    def flush(self, now, keep=None, force=False):
        """Write changed logs: at once for a new point, at most every WRITE_EVERY for a longer run.
        `keep`: the account ids that still exist; a removed account's log is not written back."""
        if keep is not None:
            for acc in [a for a in self.logs if a not in keep]:
                self.dirty.pop(acc, None)        # removed: its log in memory must not come back
                self.logs.pop(acc, None)
                self.written.pop(acc, None)
        for acc, change in list(self.dirty.items()):
            if not force and change != "new" and now - self.written.get(acc, 0) < WRITE_EVERY:
                continue
            log = self.logs[acc]
            for pts in log.values():
                trim(pts, now)
            os.makedirs(history_dir(), mode=0o700, exist_ok=True)
            write_json(path_for(acc), {"version": VERSION, "windows": log})
            self.written[acc] = now
            self.dirty.pop(acc)


def export(account_ids, since=None):
    """{account id: {window id: points}} for the chart; `since` in epoch seconds keeps later points."""
    out = {}
    for acc in account_ids:
        try:
            log = load(acc)
        except ValueError:
            continue
        if since is not None:
            log = {w: [p for p in pts if p[0] >= since] for w, pts in log.items()}
        out[acc] = log
    return out
