"""Claude Code usage grid.

Builds a ready-made grid from the activity record (activity.py) that the interface only draws.
Set up once, no manual settings.

- One page = one billing period. Each page is 5×7 = 35 days: the first row starts on the first
  day of the period, rows of 7 days; since a period is 28–31 days, the last 4–7 squares are the
  first days of the next period (`in_period: false`, drawn dimmed by the panel). The panel moves
  between pages with arrows and opens on the current period (`current_page`). The first page is
  the period containing the first day with complete logs (`since`); the last page is always the
  next period (still empty).
- The period is automatic: renewal day = the last resubscription day (activity.subscription),
  otherwise the original subscription day from the Claude Code profile, otherwise the 1st of the
  month. If the month has no such day, its last day. Past pages are split by today's renewal day
  too (simple and consistent; may shift a few days from the real old periods). A wrong guess
  never corrupts data; only the page boundary moves.
- Square state (`state`): `used` (has tokens), `idle` (not used; days without a subscription
  land here too), `norecord` (before the coverage: logs may have been deleted, not counted as
  "0"), `future`.
- Color level (`level` 1–4, `used` only): quartiles of your own days as on GitHub (all stored
  days). No absolute threshold: Anthropic gives no token→quota ratio. The busiest day is always 4.
"""
import bisect
import calendar
import datetime as dt
import json
import math
import os
import time


def level(tokens, ranked):
    """`ranked`: sorted token list of days with tokens. → 0 (none) or 1–4 (quartile)."""
    if not tokens or tokens <= 0 or not ranked:
        return 0
    frac = bisect.bisect_right(ranked, tokens) / len(ranked)  # share of days less than or equal to this one
    return max(1, min(4, math.ceil(frac * 4)))                # the busiest day is always 4


def _clamped(year, month, day):
    return dt.date(year, month, min(day, calendar.monthrange(year, month)[1]))


def _add_month(year, month, n):
    m = year * 12 + (month - 1) + n
    return m // 12, m % 12 + 1


def period(renewal_day, today):
    """→ (start, end exclusive): the billing period containing `today`."""
    y, m = today.year, today.month
    start = _clamped(y, m, renewal_day)
    if start > today:
        y, m = _add_month(y, m, -1)
        start = _clamped(y, m, renewal_day)
    ny, nm = _add_month(y, m, 1)
    return start, _clamped(ny, nm, renewal_day)


_profile_cache = {}


def profile_path():
    """Claude Code's profile (~/.claude.json, or .claude.json inside CLAUDE_CONFIG_DIR)."""
    cfg = os.environ.get("CLAUDE_CONFIG_DIR")
    return os.path.join(cfg, ".claude.json") if cfg else os.path.expanduser("~/.claude.json")


def profile_renewal_day(path=None):
    """Fallback (estimate): the original subscription day from the Claude Code profile. It was seen
    not to update on resubscription (2026-12-01), so it is only used when nothing else exists, with "~".
    The file is large (~200 KB) and the state is rebuilt every few seconds: the result is cached
    until the file changes."""
    if path is None:
        path = profile_path()
    try:
        st = os.stat(path)
    except OSError:
        return None
    sig = (path, st.st_mtime_ns, st.st_size)
    if _profile_cache.get("sig") == sig:
        return _profile_cache["day"]
    try:
        with open(path) as fh:
            raw = (json.load(fh).get("oauthAccount") or {}).get("subscriptionCreatedAt")
        day = time.localtime(dt.datetime.fromisoformat(raw.replace("Z", "+00:00")).timestamp()).tm_mday
    except (OSError, ValueError, AttributeError, TypeError):
        day = None
    _profile_cache.update(sig=sig, day=day)
    return day


PAGE_DAYS = 35               # 5×7: fits the longest period (31 days)
MAX_PAGES = 15               # covers the ~400 days kept


def renewal_day(activity, profile_day=profile_renewal_day):
    """→ (day of month, source): resubscription > profile > 1."""
    resub = activity.get("resubscribed")
    if resub:
        return dt.date.fromisoformat(resub).day, "resubscribed"
    day = profile_day() if callable(profile_day) else None
    if day:
        return day, "profile"
    return 1, "default"


def _cell(d, today, days, since, ranked, in_period):
    key = d.isoformat()
    tokens = (days.get(key) or {}).get("tokens", 0)
    if d > today:
        state = "future"
    elif tokens > 0:
        state = "used"                           # usage is real even before the coverage
    elif key < since:
        state = "norecord"
    else:
        state = "idle"
    return {
        "date": key,
        "state": state,
        "tokens": tokens if state == "used" else None,
        "level": level(tokens, ranked) if state == "used" else 0,
        "partial": state == "used" and key < since,   # before the coverage: "at least"
        "by_account": (days.get(key) or {}).get("by_account") if state == "used" else None,
        "responses": (days.get(key) or {}).get("responses") if state == "used" else None,
        "today": d == today,
        "in_period": in_period,
    }


def build(activity, now, profile_day=profile_renewal_day):
    """`activity`: activity.py internal state. → grid dict or None (Claude Code never used)."""
    days = activity.get("days") or {}
    if not days:
        return None
    today = dt.date.fromtimestamp(now)
    rday, rsrc = renewal_day(activity, profile_day)
    cur_start, cur_end = period(rday, today)
    since = activity.get("since") or min(days)
    ranked = sorted(r.get("tokens", 0) for r in days.values() if r.get("tokens", 0) > 0)

    # Periods: from the one containing since up to the next period (at most MAX_PAGES).
    spans = []
    start, end = period(rday, min(dt.date.fromisoformat(since), cur_start))
    while start <= cur_end:
        spans.append((start, end))
        start, end = period(rday, end)
    spans = spans[-MAX_PAGES:]

    pages = []
    for start, end in spans:
        cells = [_cell(start + dt.timedelta(days=i), today, days, since, ranked,
                       start + dt.timedelta(days=i) < end) for i in range(PAGE_DAYS)]
        pages.append({"start": start.isoformat(), "end": end.isoformat(), "cells": cells})
    current = next((i for i, (s, _) in enumerate(spans) if s == cur_start), max(0, len(spans) - 2))
    return {
        "period_start": cur_start.isoformat(),
        "period_end": cur_end.isoformat(),      # exclusive: the first day of the new period
        "renewal_day": rday,
        "renewal_source": rsrc,
        "complete": bool(activity.get("complete")),   # totals may be incomplete before the first scan finishes
        "current_page": current,
        "pages": pages,
    }
