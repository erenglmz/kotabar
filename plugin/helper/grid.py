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
- Color strength (`share` 0–1, `used` only): the day's tokens over the page's busiest day in the
  period (`peak_tokens`), so a square's brightness is proportional to what was used: a 6.7M day is
  clearly brighter than a 1.1M one. (Quartile levels made such days look almost the same.) No
  absolute threshold: Anthropic gives no token→quota ratio.
- Active days (`active_days`, per page): the period's days up to today with tokens > 0.
- Streak (`streak`): runs of consecutive local days with tokens > 0. `current` ends today, or
  yesterday while today has nothing yet; `longest` is the longest run in the kept history. A day
  without a record breaks a run: only usage that was actually read counts.
"""
import calendar
import datetime as dt
import json
import os
import time


def share(tokens, peak):
    """→ the day's tokens as a share of the page's busiest day: 0 (none) … 1 (the busiest day)."""
    if not tokens or tokens <= 0 or not peak or peak <= 0:
        return 0
    return round(min(1.0, tokens / peak), 3)


def _active(days, key):
    return ((days.get(key) or {}).get("tokens") or 0) > 0


def streak(days, today):
    """→ {"current": n, "longest": n}: consecutive local days with tokens > 0, up to `today` (a date)."""
    active = sorted(dt.date.fromisoformat(k) for k in days if _active(days, k) and k <= today.isoformat())
    longest, run, prev = 0, 0, None
    for d in active:
        run = run + 1 if prev is not None and (d - prev).days == 1 else 1
        longest, prev = max(longest, run), d
    current = 0
    d = today if _active(days, today.isoformat()) else today - dt.timedelta(days=1)
    while _active(days, d.isoformat()):
        current += 1
        d -= dt.timedelta(days=1)
    return {"current": current, "longest": longest}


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


def _cell(d, today, days, since, peak, in_period):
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
        "share": share(tokens, peak) if state == "used" else 0,
        "partial": state == "used" and key < since,   # before the coverage: "at least"
        "by_account": (days.get(key) or {}).get("by_account") if state == "used" else None,
        "responses": (days.get(key) or {}).get("responses") if state == "used" else None,
        "by_model": (days.get(key) or {}).get("by_model") if state == "used" else None,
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

    # Periods: from the one containing since up to the next period (at most MAX_PAGES).
    spans = []
    start, end = period(rday, min(dt.date.fromisoformat(since), cur_start))
    while start <= cur_end:
        spans.append((start, end))
        start, end = period(rday, end)
    spans = spans[-MAX_PAGES:]

    pages = []
    for start, end in spans:
        dates = [start + dt.timedelta(days=i) for i in range(PAGE_DAYS)]
        # The peak is taken over the period's own days, not the next period's dimmed tail
        peak = max([(days.get(d.isoformat()) or {}).get("tokens", 0) for d in dates if d < end and d <= today] or [0])
        cells = [_cell(d, today, days, since, peak, d < end) for d in dates]
        active = sum(1 for d in dates if d < end and d <= today and _active(days, d.isoformat()))
        pages.append({"start": start.isoformat(), "end": end.isoformat(), "peak_tokens": peak or None,
                      "active_days": active, "cells": cells})
    current = next((i for i, (s, _) in enumerate(spans) if s == cur_start), max(0, len(spans) - 2))
    return {
        "period_start": cur_start.isoformat(),
        "period_end": cur_end.isoformat(),      # exclusive: the first day of the new period
        "renewal_day": rday,
        "renewal_source": rsrc,
        "complete": bool(activity.get("complete")),   # totals may be incomplete before the first scan finishes
        "current_page": current,
        "streak": streak(days, today),
        "pages": pages,
    }
