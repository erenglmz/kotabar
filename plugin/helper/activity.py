"""Daily Claude Code activity: the source of the usage grid.

Source: Claude Code's own session logs (read-only), for every followed Claude account
    <account folder>/projects/**/*.jsonl   (sessions and subagents)
Every reply line has a timestamp, a message id and `usage`. Web and mobile usage are not here.
Not converted into a quota percentage; Anthropic does not publish a ratio.

Measure (same definition as agents.py):
- tokens = new input + cache writes + output (cache reads excluded: they recount the whole
  context on every call and measure context length, not intensity).
- reply = a single model reply (message id). Claude splits one reply over several lines and
  writes the same `usage` on each; deduplicated by id, taking the largest value per id.
- Day = the local day of the reply's timestamp. `<synthetic>` (local error message) is not counted.
- Per model (`by_model`): each day also keeps model id (`message.model`) → tokens. A reply without a
  model id counts in the day's total but in no model, so the split never names a model that was not read.

Subscription gap: when an account without a subscription writes to Claude Code, Claude Code logs a
local error reply (`<synthetic>`, `isApiErrorMessage`, "can't use your Claude subscription, usually because
a payment is past due"; seen in real logs on 2026-11-24/26). For each day the time of the last such
error and of the last successful reply are kept; `subscription()` derives the days without a
subscription and the last resubscription day from them. Evidence only exists when it was tried: if
Claude Code was never opened without a subscription, those days stay "not used" (not wrong). If the
error text changes the gap is not visible; the data is not corrupted.

History: daily totals persist in the internal state (`activity.json`). Claude Code deletes old logs
(a session file ~30 days after its last write); the totals of a deleted day stay with us. Merging is
"the larger one wins" per day: a scanned value can only grow the stored one.

Coverage (`since`): a message cannot be older than the last modification of the file it is in; the
last modification of deleted files is also older than that of the oldest remaining file. So every
message AFTER the last modification of the oldest remaining file is here: days from the day after
it are complete. Older days may be incomplete; the grid draws them as "no record", not "0".
Coverage is persisted (a day scanned completely once stays complete).

Several accounts: each account's daily totals are kept on their own (`accounts.<id>`, merged as
above) and the grid draws their sum (`days`; a day used by more than one account also carries
`by_account`). The primary account (the one in the default folder, else the first followed one)
defines the billing period, the subscription gap and the coverage: an account added later adds the
days it has logs for, and its older days, if any were deleted, are not in the sum.

Scanning is incremental: the position in each file is kept in memory and only appended bytes are
read. A forced round (watcher startup, wake from sleep, `refresh`) reads everything pending (213 MB
of logs in 0.6 s today; lines are filtered by a cheap byte search before JSON decoding). A normal
round reads at most `ROUND_BUDGET` bytes and leaves the rest for the next one; agent tracking never waits.
"""
import datetime as dt
import glob
import json
import os
import time

import accounts
from agents import _read_lines
from common import num, parse_iso

VERSION = 1
KEEP_DAYS = 400              # days kept (the grid only draws the current period)
ROUND_BUDGET = 8 << 20       # max bytes read across all files in one round
RESCAN_EVERY = 20            # with no new bytes, the file list is checked this often (seconds)
TOKEN_KEYS = ("input_tokens", "cache_creation_input_tokens", "output_tokens")

# In-memory scan state (not persisted; if the watcher restarts, logs are reread from the start
# and merged with the persisted totals as "the larger one wins").
_files = {}                  # path → {"offset", "ino", ...} (_read_lines cache)
_entries = {}                # account id → {message id → [day, tokens, time, model]}
_errors = {}                 # account id → {subscription error time → day}
_state = {"pending": True, "last_scan": 0.0}


def reset():
    """For tests: reset the in-memory scan state."""
    _files.clear()
    _entries.clear()
    _errors.clear()
    _state.update(pending=True, last_scan=0.0)


def projects_dir(folder=None):
    return os.path.join(folder or accounts.default_dir("claude"), "projects")


def local_day(ts):
    return time.strftime("%Y-%m-%d", time.localtime(ts))


def transcripts(folder=None):
    return glob.glob(os.path.join(projects_dir(folder), "**", "*.jsonl"), recursive=True)


def claude_accounts():
    """[(account id, folder)] of the followed Claude accounts, the primary one first."""
    items = accounts.folders("claude")
    home = os.path.realpath(accounts.default_dir("claude"))
    return sorted(items, key=lambda it: os.path.realpath(it[1]) != home)


def _line(raw):
    """A log line → ("ok", id, day, tokens, time, model) | ("err", day, time) | None."""
    if b'"assistant"' not in raw or (b'"usage"' not in raw and b"isApiErrorMessage" not in raw):
        return None  # cheap prefilter: skip without decoding JSON
    try:
        x = json.loads(raw)
    except (ValueError, TypeError):
        return None
    if not isinstance(x, dict) or x.get("type") != "assistant":
        return None
    msg = x.get("message")
    if not isinstance(msg, dict):
        return None
    ts = parse_iso(x.get("timestamp"))
    if ts is None:
        return None
    model = msg.get("model")
    if isinstance(model, str) and model.startswith("<"):
        # <synthetic>: not a model call but a local Claude Code message. Only the subscription error matters.
        if x.get("isApiErrorMessage") is True and (
                b"past due" in raw or b"use your Claude subscription" in raw):
            return "err", local_day(ts), ts
        return None
    mid, usage = msg.get("id"), msg.get("usage")
    if not isinstance(mid, str) or not mid or not isinstance(usage, dict):
        return None
    tokens = sum(int(num(usage.get(k)) or 0) for k in TOKEN_KEYS)
    return "ok", mid, local_day(ts), tokens, ts, (model if isinstance(model, str) and model else None)


def _scan(paths, budget, aid):
    """Read one account's files from where they left off. → (changed, bytes still to read, budget left)."""
    changed, left = False, budget
    entries, errors = _entries.setdefault(aid, {}), _errors.setdefault(aid, {})
    for path in paths:
        try:
            st = os.stat(path)
        except OSError:
            continue
        cache = _files.setdefault(path, {})
        if cache.get("ino") not in (None, st.st_ino):
            cache.clear()            # new file with the same name
        cache["ino"] = st.st_ino
        if st.st_size == cache.get("offset", 0):
            continue
        if left <= 0:
            return changed, True, left
        start = cache.get("offset", 0)
        for raw in _read_lines(path, cache, budget=left):
            hit = _line(raw)
            if hit is None:
                continue
            if hit[0] == "err":
                if hit[2] not in errors:
                    errors[hit[2]] = hit[1]
                    changed = True
                continue
            _, mid, day, tokens, ts, model = hit
            prev = entries.get(mid)
            if prev is None or tokens > prev[1]:
                entries[mid] = [prev[0], tokens, prev[2], prev[3] or model] if prev else [day, tokens, ts, model]
                changed = True
        left -= cache.get("offset", 0) - start
        if left <= 0 and cache.get("offset", 0) < st.st_size:
            return changed, True, left   # budget used up; the rest waits for the next round
        # Bytes left while budget remains = an unfinished half line (Claude Code is writing it now):
        # not pending work; it is read in the next round once the line is complete.
    for path in list(_files):
        if path not in paths and not os.path.exists(path):
            del _files[path]         # deleted log: its totals stay in _entries and the persisted state
    return changed, False, left


def coverage_since(paths):
    """The first day known to be complete (coverage rule above), or None (no logs at all)."""
    oldest = None
    for p in paths:
        try:
            m = os.stat(p).st_mtime
        except OSError:
            continue
        oldest = m if oldest is None else min(oldest, m)
    if oldest is None:
        return None
    return (dt.date.fromtimestamp(oldest) + dt.timedelta(days=1)).isoformat()


def fresh_days(aid):
    out = {}
    for day, tokens, ts, model in _entries.get(aid, {}).values():
        d = out.setdefault(day, {"tokens": 0, "responses": 0})
        d["tokens"] += tokens
        d["responses"] += 1
        if model:
            by_model = d.setdefault("by_model", {})
            by_model[model] = by_model.get(model, 0) + tokens
        d["last_ok"] = max(d.get("last_ok", ts), ts)
    for ts, day in _errors.get(aid, {}).items():
        d = out.setdefault(day, {"tokens": 0, "responses": 0})
        d["last_err"] = max(d.get("last_err", ts), ts)
    return out


def merge(store, fresh, since):
    """Merge with the persisted totals: the larger daily total wins with its per-model split.

    Matching token and reply counts can fill in a missing split. Keep the latest times
    and extend coverage only backwards.
    """
    days = store.setdefault("days", {})
    for day, rec in fresh.items():
        old = days.get(day) or {}
        new = dict(old)
        if not old or rec["tokens"] > old.get("tokens", 0) or (
                rec["tokens"] == old.get("tokens", 0) and rec["responses"] > old.get("responses", 0)):
            new["tokens"], new["responses"] = rec["tokens"], rec["responses"]
            if rec.get("by_model"):
                new["by_model"] = dict(rec["by_model"])
            else:
                new.pop("by_model", None)    # the old split belonged to the old total
        elif ("by_model" not in old and "by_model" in rec
              and rec["tokens"] == old.get("tokens") and rec["responses"] == old.get("responses")):
            new["by_model"] = dict(rec["by_model"])
        for k in ("last_ok", "last_err"):
            if rec.get(k) is not None:
                new[k] = max(old.get(k, rec[k]), rec[k])
        days[day] = new
    pruned = sorted(days)[:-KEEP_DAYS]
    for k in pruned:
        del days[k]
    if since is not None and (store.get("since") is None or since < store["since"]):
        store["since"] = since
    if pruned and days and store.get("since") and store["since"] <= pruned[-1]:
        # A pruned day is no longer known: the coverage moves to the oldest remaining day, otherwise the
        # grid would draw pruned days as "not used" (0) instead of "no record".
        store["since"] = min(days)


def subscription(days, today):
    """Subscription status from the day records → (set of days without a subscription, last resubscription day).

    Walks forward day by day. If the day's last subscription error comes after its last successful
    reply, there is no subscription after that day; it comes back with the first successful reply
    (that day is the "resubscription" day; an error fixed within the same day does not count). A day
    never used without a subscription is a no-subscription day; a used day shows as usage.
    `today`: ISO day; nothing after it is known.
    """
    if not days:
        return set(), None
    nosub, resub, lapsed = set(), None, False
    d, end = dt.date.fromisoformat(min(days)), dt.date.fromisoformat(today)
    while d <= end:
        key = d.isoformat()
        rec = days.get(key) or {}
        ok, err = rec.get("last_ok"), rec.get("last_err")
        used = rec.get("tokens", 0) > 0
        if (lapsed or err is not None) and not used:
            nosub.add(key)
        if lapsed and ok is not None:
            resub = key
        if err is not None and (ok is None or err > ok):
            lapsed = True
        elif ok is not None:
            lapsed = False
        d += dt.timedelta(days=1)
    return nosub, resub


def _default_id():
    for a in accounts.configured():
        if a["provider"] == "claude" and accounts.is_default(a):
            return a["id"]
    return "claude"


def _migrate(store, items):
    """Before accounts, `days`/`since` were the default folder's own record: they become that account's
    (or, if the default folder is not in the list, the primary account's), so days whose logs Claude
    Code has deleted keep their totals."""
    if isinstance(store.get("accounts"), dict):
        return
    store["accounts"] = {}
    if store.get("days"):
        owner = _default_id()
        if owner not in {a["id"] for a in accounts.configured()} and items:
            owner = items[0][0]
        store["accounts"][owner] = {"days": store["days"], "since": store.get("since")}


def combine(store, ids):
    """`days` (what the grid draws) = the followed accounts' sum; times and coverage from the primary."""
    by = store["accounts"]
    days = {}
    for aid in ids:
        for day, rec in (by.get(aid) or {}).get("days", {}).items():
            d = days.setdefault(day, {"tokens": 0, "responses": 0})
            d["tokens"] += rec.get("tokens", 0)
            d["responses"] += rec.get("responses", 0)
            for model, tokens in (rec.get("by_model") or {}).items():
                by_model = d.setdefault("by_model", {})
                by_model[model] = by_model.get(model, 0) + tokens
            if len(ids) > 1 and rec.get("tokens", 0) > 0:
                d.setdefault("by_account", {})[aid] = rec["tokens"]
            if aid == ids[0]:
                for k in ("last_ok", "last_err"):
                    if rec.get(k) is not None:
                        d[k] = rec[k]
    store["days"] = days
    store["since"] = (by.get(ids[0]) or {}).get("since")
    store["combined"] = list(ids)


def collect(store, deps=None, force=False):
    if accounts.read_config() is None:
        # config.json is unreadable and this process has no good copy of it: the account list is
        # unknown, so this round is skipped; guessing could delete a followed account's totals below.
        return store
    store.setdefault("version", VERSION)
    items = claude_accounts()
    _migrate(store, items)
    if not items:                        # every Claude account turned off: keep what is known
        _state.update(pending=False, last_scan=time.time())
        return store
    by, ids = store["accounts"], [aid for aid, _ in items]
    if "resubscribed_by" not in store:
        # A day recorded before it was kept per account belongs to the primary account of that time
        owner = (store.get("combined") or ids)[0]
        if store.get("resubscribed"):
            by.setdefault(owner, {})["resubscribed"] = store["resubscribed"]
        store["resubscribed_by"] = owner
    left, pending_any, dirty = ROUND_BUDGET, False, False
    for aid, folder in items:
        paths = transcripts(folder)
        changed, pending, left = _scan(paths, left, aid)
        while force and pending:
            more, pending, _ = _scan(paths, ROUND_BUDGET, aid)
            changed = changed or more
        pending_any = pending_any or pending
        rec = by.setdefault(aid, {})
        since = coverage_since(paths)
        if rec.get("since") is None and since is None and not paths:
            since = local_day(time.time())   # no logs: activity is known from today on
        if changed or (since and since != rec.get("since")):
            merge(rec, fresh_days(aid), since)
            dirty = True
    known = {a["id"] for a in accounts.configured()} | set(ids)   # ids: also the no-list fallback
    for aid in [a for a in by if a not in known]:
        del by[aid]                      # a removed account no longer counts
    if dirty or store.get("combined") != ids:
        combine(store, ids)
        today = local_day(time.time())
        for aid in ids:
            rec = by.get(aid) or {}
            _, resub = subscription(rec.get("days") or {}, today)
            if resub and resub > (rec.get("resubscribed") or ""):
                rec["resubscribed"] = resub   # persisted: known even after that day's log is pruned
        # The billing period is the primary account's: another account's day must not stay behind
        store["resubscribed_by"] = ids[0]
        resub = (by.get(ids[0]) or {}).get("resubscribed")
        if resub:
            store["resubscribed"] = resub
        else:
            store.pop("resubscribed", None)
    _state.update(pending=pending_any, last_scan=time.time())
    store["complete"] = not pending_any  # totals may be incomplete until the first scan finishes
    return store


def due(store, now):
    if _state["pending"]:
        return True, False
    return now - _state["last_scan"] >= RESCAN_EVERY, False


def signature():
    return None
