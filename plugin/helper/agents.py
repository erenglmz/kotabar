"""Agent pool: Claude subagents and `codex exec` workers running in the background, and the
Claude sessions that called them; as a tree.

Sources (read-only):
- Claude session: `~/.claude/sessions/<pid>.json` (status busy/idle/waiting) + log
  `~/.claude/projects/*/<session>.jsonl` (model, effort, tokens).
- Claude subagent: `~/.claude/projects/*/<session>/subagents/agent-*.meta.json` (`finished`,
  `description`) + the `.jsonl` next to it (actual model, tokens).
- Codex worker: a `codex exec` process in `/proc`. The caller comes first from the process tree: the
  nearest agent among the worker's ancestors, a live Claude session or another `codex exec` (Bash tool
  commands run as children of the Claude process; verified live 2026-11-18). Only if the tree is
  broken (a worker orphaned with `nohup` or `( … &)`; seen live the same day) is
  `CLAUDE_CODE_SESSION_ID` read from the worker's environment. The log file comes from the process's
  open files (`/proc/<pid>/fd`) and identifies the account. Without a log, the account is matched
  to the worker's `CODEX_HOME` or its default folder. Each environment scan reads in chunks and
  returns only the requested key's value.
- Codex conversation (terminal, app) and Hermes: the turns they record in their own databases
  (turns.py), wherever they were started. Each running turn is an agent; between turns there is none.
- Claude worker session: a Claude session started by a program (`claude -p`, e.g. an orchestration
  worker) hangs under its nearest agent ancestor (a Claude session or a `codex exec` between them),
  like a Codex worker. A session typed into a terminal is always a root.

Tokens: excluding cache = new input + cache writes + output (Claude), input − cache reads + output
(Codex). Claude splits one reply over several lines and writes the same `usage` on each; it is
deduplicated by message id (2026-11-17: a plain sum was inflated 2.6×).

Visibility: a main Claude session only while it runs or has a running agent under it; its tokens
are for the current turn only (since the last prompt). When a turn ends it becomes "recently
finished", one row per turn. A finished agent stays "recently finished"; once the panel is opened
and closed (`seen.json`) it is removed from the list (no "recently finished" history is kept).
"""
import glob
import json
import os
import re
import time

import accounts
import turns
from common import cache_dir, iso, num, parse_iso, read_json, state_dir

SUBAGENT_STALE = 15 * 60     # unfinished subagent silent this long with its main session idle = stalled
ORPHAN_QUIET = 2 * 60        # unfinished subagent silent this long after the agent that started it ended = stopped
DONE_KEEP = 20               # finished agents kept
FRESH_SHOW = 3               # newest finished agents shown in the panel (so they do not pile up)
MISSING_ROUNDS = 2           # unseen this many rounds in a row = done (a one-round read error is not an end)
CHUNK = 1 << 20              # log read chunk
ROUND_BUDGET = 32 << 20      # max bytes read from one log per round; the rest in the next round
MAX_LINE = 8 << 20           # longer lines (huge tool output) are skipped without loading them into memory
ANCESTOR_DEPTH = 32
TRANSCRIPT_CACHE_V = 6       # logs are reread when the cache format changes (6: tokens per reply)
PROMPT_MARKS = 30            # last prompt markers kept (per-turn token counter)

_CLK = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100
CACHE_IDLE = 10 * 60         # a read cache untouched this long is dropped from memory
IDLE_SCAN = 10               # with nothing running, a full scan this often (a session going busy is caught at once)

# Log read caches live in memory (not persisted) so agents.json is not rewritten on every new
# reply (measured 2026-12-01: ~24 KB/s of disk writes while an agent ran). If the watcher restarts,
# the logs of live sessions are reread from the start (an 11 MB log takes ~0.1 s).
_mem = {"transcripts": {}, "rollouts": {}, "touched": {}}
_last_scan = {"at": 0.0}
_session_dirs = {}   # live session id → the Claude folder it lives in (from the last session scan)


def reset():
    """For tests: clear the in-memory read caches."""
    for v in _mem.values():
        v.clear()
    _session_dirs.clear()
    _last_scan["at"] = 0.0


def _cache(kind, path, now):
    _mem["touched"][path] = now
    return _mem[kind].setdefault(path, {})


# ---------------------------------------------------------------- helpers

def claude_dirs():
    """[(account id, folder)] of every configured Claude account."""
    return accounts.folders("claude", include_disabled=True)


def probe_dir():
    return os.path.join(cache_dir(), "claude-probe")


def model_label(model):
    """claude-opus-5-5 → Opus 5.5, claude-haiku-4-5-20251001 → Haiku 4.5, gpt-6.1-sol → GPT-6.1 Sol."""
    if not isinstance(model, str) or not model:
        return None
    m = model
    if m.startswith("claude-"):
        parts = m[len("claude-"):].split("-")
        name = parts[0].capitalize()
        # A dated snapshot (8-digit date) names the same model: the date is not a version part
        ver = ".".join(p for p in parts[1:] if p.isdigit() and len(p) != 8)
        return f"{name} {ver}".strip()
    if m in ("fable", "opus", "sonnet", "haiku"):
        return m.capitalize()    # a subagent's alias from its meta file, before its log names the model
    if m.startswith("gpt-"):
        parts = m.split("-")
        head = "GPT-" + (parts[1] if len(parts) > 1 else "")
        tail = " ".join(p.capitalize() for p in parts[2:])
        return f"{head} {tail}".strip()
    return m


def _boot_time():
    try:
        with open("/proc/stat") as fh:
            for line in fh:
                if line.startswith("btime "):
                    return int(line.split()[1])
    except OSError:
        pass
    return None


def _proc_stat(pid):
    """→ (ppid, starttime_ticks) | None."""
    try:
        with open(f"/proc/{pid}/stat") as fh:
            rest = fh.read().rsplit(")", 1)[1].split()
        return int(rest[1]), int(rest[19])
    except (OSError, IndexError, ValueError):
        return None


def _ancestors(pid):
    """Ancestors of pid (starting from the parent)."""
    out = []
    for _ in range(ANCESTOR_DEPTH):
        st = _proc_stat(pid)
        if st is None or st[0] <= 1:
            break
        pid = st[0]
        out.append(pid)
    return out


UNREADABLE = object()   # the process environment could not be read (permission, process gone)


def _proc_env(pid, key, unreadable=None):
    """Read a single NUL-delimited environment entry, keeping only the requested value.
    → the value, None when the key is absent, `unreadable` when the file cannot be read."""
    carry = b""
    try:
        with open(f"/proc/{pid}/environ", "rb") as fh:
            while chunk := fh.read(4096):
                if carry is None:
                    _, delimiter, chunk = chunk.partition(b"\0")
                    if not delimiter:
                        continue
                    carry = b""
                parts = (carry + chunk).split(b"\0")
                carry = parts.pop()
                for kv in parts:
                    if kv.startswith(key):
                        return kv[len(key):] or None
                if not (key.startswith(carry) or carry.startswith(key)):
                    carry = None  # Skip the rest of this unrelated entry at the next boundary.
    except OSError:
        return unreadable
    if carry and carry.startswith(key):
        return carry[len(key):] or None
    return None


def _env_session(pid):
    value = _proc_env(pid, b"CLAUDE_CODE_SESSION_ID=")
    return value.decode(errors="replace") if value else None


def _env_codex_home(pid):
    """→ the worker's CODEX_HOME, None when it has none, UNREADABLE when its environment is unreadable."""
    value = _proc_env(pid, b"CODEX_HOME=", UNREADABLE)
    if value is None or value is UNREADABLE:
        return value
    home = os.fsdecode(value)
    # Relative paths are resolved from the worker's working directory.
    return os.path.join(f"/proc/{pid}/cwd", home)


def _proc_rollouts(pid):
    found = []
    try:
        for fd in os.listdir(f"/proc/{pid}/fd"):
            try:
                target = os.readlink(f"/proc/{pid}/fd/{fd}")
            except OSError:
                continue
            if "/rollout-" in target and target.endswith(".jsonl"):
                found.append(target)
    except OSError:
        pass
    return found


# ---------------------------------------------------------------- log reader (incremental)

def _read_lines(path, cache, budget=ROUND_BUDGET):
    """Yield complete lines from `cache["offset"]`. Reads in chunks (at most `budget` bytes per
    round, with one extra byte to distinguish a maximum-length line from an oversized one).
    A half line waits for the next round unless it is already known to be oversized."""
    try:
        size = os.path.getsize(path)
    except OSError:
        return
    if size < cache.get("offset", 0):
        v = cache.get("v")
        cache.clear()  # the file was rewritten
        if v is not None:
            cache["v"] = v
    off = cache.get("offset", 0)
    if size == off:
        return
    try:
        fh = open(path, "rb")
    except OSError:
        return
    with fh:
        fh.seek(off)
        buf, read = b"", 0
        while read < budget or len(buf) == MAX_LINE:
            chunk = fh.read(CHUNK if read < budget else 1)
            if not chunk:
                break
            read += len(chunk)
            parts = (buf + chunk).split(b"\n")
            buf = parts.pop()
            for line in parts:
                off += len(line) + 1
                cache["offset"] = off
                if not cache.pop("skip_line", False) and len(line) <= MAX_LINE:
                    yield line
            if len(buf) > MAX_LINE or cache.get("skip_line"):
                off += len(buf)
                cache["offset"], cache["skip_line"], buf = off, True, b""


def _dict(value):
    return value if isinstance(value, dict) else {}


def _local_command(x):
    """Local command rows, including the older transcripts without rowSource."""
    if x.get("type") == "system":
        return x.get("subtype") == "local_command"
    if x.get("type") != "user" or x.get("turnPosition"):
        return False
    c = _dict(x.get("message")).get("content")
    return isinstance(c, str) and (c.startswith("<local-command-") or
           (x.get("rowSource") == "local" and c.startswith("<command-")) or
           re.match(r"^<command-name>/(?:model|config|effort|rename|clear)</command-name>", c) is not None)


def _is_prompt(x):
    """A model-bound prompt, including explicitly identified scheduled and SDK turns."""
    if x.get("type") != "user":
        return False
    if not x.get("turnPosition") and (x.get("isMeta") is True or
            x.get("rowSource") in ("local", "harness", "hook") or _local_command(x)):
        return False
    c = _dict(x.get("message")).get("content")
    if isinstance(c, str):
        return True
    return isinstance(c, list) and not any(isinstance(p, dict) and p.get("type") == "tool_result" for p in c)


def _claude_line(x, cache):
    ts = parse_iso(x.get("timestamp"))
    if ts is not None:
        cache.setdefault("first_ts", ts)
        cache["last_ts"] = ts
    typ = x.get("type")
    prompt = _is_prompt(x)
    if ts is not None and (prompt or (typ == "api-request" and
            (not cache.get("prompts") or cache.get("turn_open") is False or
             cache.get("local_command_ts") is not None))):
        # Total at prompt time: turn tokens = current total − total at the start of the turn
        marks = cache.setdefault("prompts", [])
        marks.append([ts, cache.get("tokens", 0)])
        del marks[:-PROMPT_MARKS]
        cache["turn_open"] = True
        cache.pop("local_command_ts", None)
    elif ts is not None and typ == "system" and x.get("subtype") == "turn_duration":
        # Claude can report busy/waiting for a local picker without logging anything until it closes.
        # A completed turn cannot still be running while waiting for a new model-bound prompt.
        ends = cache.setdefault("turn_ends", [])
        ends.append([ts, cache.get("tokens", 0)])
        del ends[:-PROMPT_MARKS]
        cache["turn_open"] = False
    elif ts is not None and _local_command(x):
        cache["local_command_ts"] = ts
    # Session title: one set with /rename (custom-title) wins over the automatic one (ai-title)
    if x.get("type") == "custom-title" and isinstance(x.get("customTitle"), str):
        cache["custom_title"] = x["customTitle"]
    elif x.get("type") == "ai-title" and isinstance(x.get("aiTitle"), str):
        cache["ai_title"] = x["aiTitle"]
    msg = x.get("message")
    if x.get("type") == "assistant" and isinstance(msg, dict):
        model = msg.get("model")
        if isinstance(model, str) and model and not model.startswith("<"):
            cache["model"] = model
        u = msg.get("usage")
        if isinstance(u, dict) and not (isinstance(model, str) and model.startswith("<")):
            new = sum(int(num(u.get(k)) or 0) for k in
                      ("input_tokens", "cache_creation_input_tokens", "output_tokens"))
            mid = msg.get("id") if isinstance(msg.get("id"), str) else None
            # A reply is split over several lines, not always next to each other: its largest count is
            # its count, as in activity.py
            replies = cache.setdefault("replies", {})
            counted = replies.get(mid, 0) if mid else 0
            cache["tokens"] = cache.get("tokens", 0) + max(0, new - counted)
            if mid:
                replies[mid] = max(counted, new)
    eff = _dict(_dict(x.get("params")).get("output_config")).get("effort")
    if isinstance(eff, str):
        cache["effort"] = eff


# A background agent's end, as Claude Code tells the agent that started it: a <task-notification> in
# that agent's log with the Agent call's tool-use id and the end (completed, killed, failed)
_TASK_END = re.compile(r"<tool-use-id>\s*([A-Za-z0-9_-]+)\s*</tool-use-id>.*?<status>\s*([a-z_]+)\s*</status>", re.S)
TASK_ENDS_KEPT = 200


def _task_ends(line, cache):
    if "task-notification" not in line:
        return
    # The log stores the notification as JSON text: undo its escaping of < > first
    text = line.replace("\\u003c", "<").replace("\\u003e", ">")
    ends = cache.setdefault("task_ends", {})
    for block in text.split("<task-notification>")[1:]:     # one notification at a time: no cross pairing
        block = block.split("</task-notification>", 1)[0]
        for tid, status in _TASK_END.findall(block):
            if status != "running":
                ends[tid] = status
    while len(ends) > TASK_ENDS_KEPT:
        ends.pop(next(iter(ends)))


def scan_claude_transcript(path, cache):
    """Read from where it left off. cache: offset, tokens, replies, model, effort, first_ts, last_ts,
    prompts and turn_ends ([time, total at that moment]), turn_open, local_command_ts."""
    if cache.get("v") != TRANSCRIPT_CACHE_V:
        cache.clear()
        cache["v"] = TRANSCRIPT_CACHE_V
    for raw in _read_lines(path, cache):
        if not raw:
            continue
        line = raw.decode("utf-8", errors="replace")
        _task_ends(line, cache)
        hot = ('"usage"' in line) or ('"effort"' in line) or ("first_ts" not in cache and '"timestamp"' in line) \
            or (('"type":"user"' in line or '"type": "user"' in line) and '"tool_result"' not in line) \
            or '"aiTitle"' in line or '"customTitle"' in line \
            or '"turn_duration"' in line or '"local_command"' in line or '"api-request"' in line
        if not hot:
            continue
        try:
            x = json.loads(line)
            if isinstance(x, dict):
                _claude_line(x, cache)
        except (ValueError, TypeError, AttributeError, OverflowError):
            continue  # an unexpectedly shaped line only loses itself
    return cache


def _codex_line(x, cache):
    p = x.get("payload")
    if not isinstance(p, dict):
        return
    ts = parse_iso(x.get("timestamp"))
    if ts is not None:
        cache["last_ts"] = ts
    typ = x.get("type")
    if typ == "session_meta":
        cache["start"] = parse_iso(p.get("timestamp")) or ts
        cache["cwd"] = p.get("cwd") if isinstance(p.get("cwd"), str) else None
        # A multi-agent subagent runs in the same process with its own log, which names the thread
        # that started it; the main thread has no parent
        spawn = _dict(_dict(_dict(p.get("source")).get("subagent")).get("thread_spawn"))
        parent = p.get("parent_thread_id") or spawn.get("parent_thread_id")
        cache["thread"] = p.get("id") if isinstance(p.get("id"), str) else None
        cache["parent_thread"] = parent if isinstance(parent, str) else None
        path = p.get("agent_path") or spawn.get("agent_path")
        cache["agent_name"] = path.rstrip("/").rsplit("/", 1)[-1] if isinstance(path, str) and path.strip("/") else (
            p.get("agent_nickname") if isinstance(p.get("agent_nickname"), str) else None)
    elif typ == "turn_context":
        if isinstance(p.get("model"), str):
            cache["model"] = p["model"]
        if isinstance(p.get("effort"), str):
            cache["effort"] = p["effort"]
    elif p.get("type") == "token_count":
        t = _dict(p.get("info")).get("total_token_usage")
        if isinstance(t, dict):
            inp, cached, out = (int(num(t.get(k)) or 0) for k in
                                ("input_tokens", "cached_input_tokens", "output_tokens"))
            cache["tokens"] = max(0, inp - cached) + out
    elif p.get("type") == "task_started":
        cache["life"] = "started"
        cache["turn_base"] = cache.get("tokens") or 0      # what the turns before this one used
    elif p.get("type") == "task_complete":
        cache["life"] = "complete"


def scan_codex_rollout(path, cache):
    """cache: offset, start, cwd, model, effort, tokens, life ('started'|'complete'), last_ts."""
    for raw in _read_lines(path, cache):
        line = raw.decode("utf-8", errors="replace")
        if not any(k in line for k in ('"session_meta"', '"turn_context"', '"token_count"',
                                       '"task_started"', '"task_complete"')):
            continue
        try:
            x = json.loads(line)
            if isinstance(x, dict):
                _codex_line(x, cache)
        except (ValueError, TypeError, AttributeError, OverflowError):
            continue
    return cache


def turn_tokens(cache, since, slack=5, until=None):
    """Tokens spent since the last prompt before `since` (when the turn started); None if no prompt
    was seen (so a session total is never shown as a turn). With `until`, only up to the prompt of
    the next turn starting at that moment (that turn's tokens are not counted)."""
    if since is None:
        return None
    local = cache.get("local_command_ts")
    prompts = cache.get("prompts") or []
    if local is not None and (not prompts or
            (abs(local - since) <= slack and prompts[-1][0] < since - slack)):
        return 0
    ends = cache.get("turn_ends") or []
    # Even a prompt within the clock slack belongs to the next turn if it follows this turn's end.
    limit = next((min(since + slack, ts) for ts, _ in ends if ts >= since), since + slack)
    base = base_ts = top = None
    for ts, cum in prompts:
        if ts <= limit:
            base, base_ts = cum, ts
        if until is not None and ts <= until + slack:
            top = cum
    if base is None:
        return None
    end = top if top is not None else cache.get("tokens", 0)
    for ts, cum in ends:
        if ts >= base_ts:
            if ts < since:
                return 0  # this prompt belonged to an already completed turn
            end = min(end, cum)
            break
    return max(0, end - base)


def _new_turn_prompt(info, start, since, slack=5):
    """Is it a new turn: a prompt written close to the "started working" moment (`since`), after the turn began.
    The prompt line is written ~0.1 s before that moment (measured 2026-12-01); messages typed in
    during a turn happen at other times and do not count as a new turn."""
    if start is None or since is None:
        return False
    return any(start + slack < ts and abs(ts - since) <= slack for ts, _ in info.get("prompts") or [])


def _finish_turn(sid, old, info, finished_at, until=None):
    """Finished turn → finished row; None if no model was called."""
    tokens = turn_tokens(info, old["started_at"], until=until)
    if tokens == 0:
        return None
    ends = info.get("turn_ends") or []
    if finished_at <= old["started_at"]:
        # The session file can still name the busy moment after the transcript logged the end.
        finished_at = next((ts for ts, _ in ends if ts >= old["started_at"]), finished_at)
    for ts, _ in ends:
        if old["started_at"] <= ts <= finished_at:
            finished_at = ts
            break
    fin = {k: v for k, v in old.items() if k not in ("since_raw", "transcript", "pid")}
    # The row keeps the model it showed while running; the transcript's latest model may already
    # be the next turn's.
    fin.update(id=f"claude-turn:{sid}:{int(old['started_at'])}", status="done", finished_at=finished_at,
               tokens=tokens, model=old.get("model") or info.get("model"),
               effort=old.get("effort") or info.get("effort"))
    fin["model_label"] = model_label(fin.get("model"))
    return fin


# ---------------------------------------------------------------- sources

def _alive(pid, proc_start):
    st = _proc_stat(pid)
    if st is None:
        return False
    return proc_start is None or str(st[1]) == str(proc_start)


def claude_sessions():
    """Live Claude sessions (excluding our own token refresh process)."""
    out = []
    probe = probe_dir()
    _session_dirs.clear()
    files = [(aid, d, f) for aid, d in claude_dirs() for f in glob.glob(os.path.join(d, "sessions", "*.json"))]
    for aid, folder, f in files:
        r = read_json(f)
        if not isinstance(r, dict):
            continue
        pid, sid = r.get("pid"), r.get("sessionId")
        if not isinstance(pid, int) or not isinstance(sid, str):
            continue
        if isinstance(r.get("cwd"), str) and r["cwd"].startswith(probe):
            continue
        if not _alive(pid, r.get("procStart")):
            continue
        try:
            with open(f"/proc/{pid}/cmdline", "rb") as fh:
                args = [a.decode(errors="replace") for a in fh.read().split(b"\0") if a]
        except OSError:
            args = []
        _session_dirs[sid] = folder
        out.append({"pid": pid, "sid": sid, "account": aid, "args": args,
                    "status": r.get("status"), "name": r.get("name"),
                    "kind": r.get("kind"), "entrypoint": r.get("entrypoint"), "cwd": r.get("cwd"),
                    "status_since": (num(r.get("statusUpdatedAt")) or 0) / 1000 or None,
                    "started": (num(r.get("startedAt")) or 0) / 1000 or None})
    return out


def find_claude_transcript(sid):
    """The session's own folder first; the other accounts' are searched only if it is not there."""
    own = _session_dirs.get(sid)
    if own:
        hits = glob.glob(os.path.join(own, "projects", "*", f"{sid}.jsonl"))
        if hits:
            return hits[0]
    for _, d in claude_dirs():        # session ids are unique across accounts
        if d == own:
            continue
        hits = glob.glob(os.path.join(d, "projects", "*", f"{sid}.jsonl"))
        if hits:
            _session_dirs[sid] = d    # its subagents are beside this log
            return hits[0]
    return None


def claude_subagents(sid):
    """→ [(agent_id, meta, transcript_path)] the subagents of this session."""
    out = []
    own = _session_dirs.get(sid)
    metas = [m for d in ([own] if own else [d for _, d in claude_dirs()])
             for m in glob.glob(os.path.join(d, "projects", "*", sid, "subagents", "agent-*.meta.json"))]
    for m in metas:
        meta = read_json(m)
        if not isinstance(meta, dict):
            meta = None  # unreadable right now (may be mid-write): keep the previous state
        aid = os.path.basename(m)[len("agent-"):-len(".meta.json")]
        out.append((aid, meta, m[:-len(".meta.json")] + ".jsonl", m))
    return out


def codex_workers():
    """`/proc` scan: running `codex exec` processes (wrapper + native binary count as one)."""
    found = {}
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        try:
            with open(f"/proc/{d}/cmdline", "rb") as fh:
                args = [a.decode(errors="replace") for a in fh.read().split(b"\0") if a]
        except OSError:
            continue
        idx = next((i for i, a in enumerate(args[:3]) if os.path.basename(a) in ("codex", "codex.js")), None)
        if idx is None or idx + 1 >= len(args) or args[idx + 1] not in ("exec", "e"):
            continue
        st = _proc_stat(int(d))
        if st is None:
            continue
        found[int(d)] = {"pid": int(d), "ppid": st[0], "start_ticks": st[1], "args": args[idx + 1:]}
    # Those whose parent is also codex exec are part of the same job
    return [w for w in found.values() if w["ppid"] not in found]


def _arg(args, *flags):
    for f in flags:
        if f in args[:-1]:
            return args[args.index(f) + 1]
    return None


# ---------------------------------------------------------------- collection

class Deps:
    def __init__(self, now=time.time, sessions=claude_sessions, transcript=find_claude_transcript,
                 subagents=claude_subagents, workers=codex_workers, ancestors=_ancestors,
                 env_session=_env_session, rollouts_of=None, mtime=None, env_codex_home=_env_codex_home,
                 codex_turns=None, hermes_turns=None):
        self.now, self.sessions, self.transcript, self.subagents = now, sessions, transcript, subagents
        self.workers, self.ancestors, self.env_session = workers, ancestors, env_session
        children = {}       # one Deps, one round: the process table is read once for all workers
        self.rollouts_of = rollouts_of or (lambda pid: _rollouts_of_tree(pid, children))
        self.mtime = mtime or _mtime
        self.env_codex_home = env_codex_home
        self.codex_turns = codex_turns or (lambda: turns.codex_turns(accounts.folders("codex", include_disabled=True)))
        self.hermes_turns = hermes_turns or (lambda: turns.hermes_turns(self.now()))


def _mtime(path):
    try:
        return os.path.getmtime(path)
    except OSError:
        return None


def _rollouts_of_tree(pid, children):
    """Open log files of the process and its direct children. `children` ({parent pid: [pid]}) is
    filled at the first need."""
    hits = _proc_rollouts(pid)
    if hits:
        return hits
    if not children:
        for d in os.listdir("/proc"):
            st = _proc_stat(int(d)) if d.isdigit() else None
            if st:
                children.setdefault(st[0], []).append(int(d))
    for child in children.get(pid, ()):
        hits += _proc_rollouts(child)
    return hits


def _most_specific_owner(path, folders, exact):
    """The account whose folder is the longest (most specific) match for `path`, or None.
    `exact`: `path` must be the folder itself (a CODEX_HOME); otherwise it must lie inside it
    (a session log). With nested folders (`main` and `main/alt`) both lookups pick `main/alt`,
    whatever order the account list has."""
    real = os.path.realpath(path)
    best, best_len = None, -1
    for aid, folder in folders:
        base = os.path.realpath(folder)
        hit = real == base if exact else real.startswith(base.rstrip(os.sep) + os.sep)
        if hit and len(base) > best_len:
            best, best_len = aid, len(base)
    return best


def _codex_account(path, pid, deps):
    if path:
        return _most_specific_owner(path, accounts.folders("codex", include_disabled=True), exact=False)
    home = deps.env_codex_home(pid)
    if home is UNREADABLE:
        return None  # an unread environment may hold any CODEX_HOME: no account is assumed
    items = [a for a in accounts.configured() if a["provider"] == "codex"]
    # folders() supplies a legacy default when the provider is absent from the account list.
    folders = accounts.folders("codex", items, include_disabled=True) if items else []
    if not home:
        # Read and without CODEX_HOME: Codex uses ~/.codex; only an account of exactly that folder matches.
        home = os.path.expanduser("~/.codex")
    return _most_specific_owner(home, folders, exact=True)


def _node(kind, aid, **kw):
    n = {"id": aid, "kind": kind, "name": None, "model": None, "effort": None, "status": "running",
         "started_at": None, "finished_at": None, "tokens": None, "parent": None}
    n.update(kw)
    n["model_label"] = model_label(n.get("model"))
    return n


def _is_worker(s):
    """A Claude session started by a program (`claude -p`, the Agent SDK), not typed into a terminal.
    The session file's `kind` does not tell them apart: an orchestration worker's file says
    "interactive" too (seen live 2026-12-12: worker `entrypoint` "sdk-cli", terminal session "cli").
    Without an entrypoint (older Claude Code) the kind decides."""
    ep = s.get("entrypoint")
    if isinstance(ep, str) and ep:
        return ep.startswith("sdk")
    return s.get("kind") not in (None, "interactive")


def _nearest_agent(pid, agent_by_pid, deps, own_id):
    """The node id of the nearest agent among the process's ancestors: a live Claude session or a
    `codex exec` worker, whichever comes first walking up (a Claude worker started by a Codex worker
    that a Claude session started hangs under the Codex worker, not under the session)."""
    hit = next((agent_by_pid[a] for a in deps.ancestors(pid) if a in agent_by_pid), None)
    return hit if hit and hit != own_id else None


def _manager_of(s, agent_by_pid, deps):
    """The agent that started this worker session: the nearest one among its process ancestors (the
    manager's Bash tool runs the launcher, which runs `claude -p`). A session typed into a terminal
    stays a root even inside another session's shell."""
    if not _is_worker(s):
        return None
    own = f"claude:{s['sid']}"
    hit = _nearest_agent(s["pid"], agent_by_pid, deps, own)
    if hit is None:
        # The process tree is broken (the launcher exited and the worker was handed to another
        # process): the session id it inherited from its starter still names it, as for Codex workers
        env_sid = deps.env_session(s["pid"])
        if env_sid and f"claude:{env_sid}" != own and f"claude:{env_sid}" in agent_by_pid.values():
            hit = f"claude:{env_sid}"
    return hit


def _pid_of(aid, prev):
    """The process id of a node kept from last round: a Claude node stores it, a Codex node's id
    carries it ("codex:<pid>@<start ticks>")."""
    pid = (prev.get(aid) or {}).get("pid")
    if isinstance(pid, int):
        return pid
    if aid.startswith("codex:"):
        try:
            return int(aid.split(":", 1)[1].split("@", 1)[0])
        except ValueError:
            return None
    return None


def _carry_parent(node, old, read_ids, carried, prev=None, pid=None, agent_by_pid=None, deps=None):
    """Last round's parent is a node that was not read this round (e.g. its session file was
    unreadable for one scan): keep that parent for now instead of the agent found this round.
    - No parent found this round: keep it (as before).
    - A farther agent found (A → B → C with B unread: the walk up from C reaches A): keep B only
      while B is still tracked from last round and B's process still sits between C and the agent
      found, i.e. the process tree did not change, only B's file was missed.
    `_settle` keeps the parent itself visible for `MISSING_ROUNDS`; if it is gone after that,
    `collect` puts the node under the agent found this round (`carried` remembers it), or makes it a root."""
    par = (old or {}).get("parent")
    found = node["parent"]
    if not par or par in read_ids or par == found:
        return
    if found is not None:
        if prev is None or par not in prev or pid is None or deps is None:
            return
        par_pid = _pid_of(par, prev)
        chain = list(deps.ancestors(pid))
        stop = next((i for i, a in enumerate(chain) if a in agent_by_pid), len(chain))
        if par_pid is None or par_pid not in chain[:stop]:
            return
    node["parent"] = par
    carried[node["id"]] = found


def _turn_nodes(prev, workers, deps, now):
    """Running turns of Codex conversations and of Hermes → ({node id: node}, {pid: node id}). A database
    that could not be read this time keeps the turns of the round before."""
    nodes, by_pid = {}, {}
    worker_pids = {w["pid"] for w in workers}

    codex = deps.codex_turns()
    if codex is None:
        nodes.update({k: n for k, n in prev.items() if k.startswith("codex-turn:")})
        codex = []
    ids = {t["thread"]: f"codex-turn:{t['turn']}" for t in codex}
    for t in codex:
        # A conversation inside a `codex exec` process is that worker's, found by its log
        if t["pid"] in worker_pids or (worker_pids and worker_pids.intersection(deps.ancestors(t["pid"]))):
            continue
        ended = None if t["running"] else t["ended"]
        if not t["running"] and ended is None:
            continue
        aid = ids[t["thread"]]
        path = t["rollout"] if isinstance(t["rollout"], str) else None
        info = scan_codex_rollout(path, _cache("rollouts", path, now)) if path else {}
        used = info.get("tokens")
        nodes[aid] = _node("codex", aid, name=t["name"], model=info.get("model") or t["model"],
                           effort=info.get("effort") or t["effort"], status="running" if t["running"] else "done",
                           started_at=t["started"], finished_at=ended,
                           tokens=max(0, used - info["turn_base"]) if used is not None and "turn_base" in info else None,
                           parent=ids.get(t["parent_thread"]), account=t["account"], pid=t["pid"], turn=True)
        if t["running"]:
            by_pid.setdefault(t["pid"], []).append(aid)

    hermes = deps.hermes_turns()
    if hermes is None:
        nodes.update({k: n for k, n in prev.items() if k.startswith("hermes:")})
        hermes = []
    ids = {t["session"]: f"hermes:{t['session']}:{int(t['started'])}" for t in hermes}
    for t in hermes:
        aid = ids[t["session"]]
        old = prev.get(aid) or {}
        # Hermes counts per session. The turn's own use is known when the session began with it, or when it was
        # seen before its first answer was counted; else there is no number.
        base = old["base"] if "base" in old else 0 if t["fresh"] else t["tokens"] if now - t["started"] <= 3 else None
        nodes[aid] = _node("hermes", aid, name=t["name"], model=t["model"], started_at=t["started"], base=base,
                           tokens=max(0, t["tokens"] - base) or None if base is not None else None,
                           parent=ids.get(t["parent_session"]), pid=t["pid"], turn=True)
        by_pid.setdefault(t["pid"], []).append(aid)
    # What a process with several running turns starts cannot be told apart: it hangs under none of them
    return nodes, {pid: found[0] for pid, found in by_pid.items() if len(found) == 1}


def collect(store, deps=None, force=False):
    deps = deps or Deps()
    now = deps.now()
    _last_scan["at"] = now
    store.pop("transcripts", None)   # old format: the caches now live in memory
    store.pop("rollouts", None)
    live = {}
    prev = store.get("running", {})
    turns_done = []

    # Every agent process read this round, so a node's parent is its nearest agent ancestor
    sessions = deps.sessions()
    workers = deps.workers()
    turn_nodes, agent_by_pid = _turn_nodes(prev, workers, deps, now)
    live.update(turn_nodes)
    agent_by_pid.update({s["pid"]: f"claude:{s['sid']}" for s in sessions})
    agent_by_pid.update({w["pid"]: f"codex:{w['pid']}@{w['start_ticks']}" for w in workers})
    read_ids = set(agent_by_pid.values())
    carried = {}    # node id → the parent found this round, used once the carried parent is gone

    # Claude sessions and their subagents
    for s in sessions:
        sid = s["sid"]
        manager = _manager_of(s, agent_by_pid, deps)
        path = deps.transcript(sid)
        info = scan_claude_transcript(path, _cache("transcripts", path, now)) if path else {}
        # "shell": Claude Code is running a tool command (seen 2026-12-12); it is working, not idle
        status = {"busy": "running", "shell": "running", "waiting": "waiting"}.get(s.get("status"), "idle")
        title = info.get("custom_title") or info.get("ai_title")
        name = s.get("name")
        if title and name and title.strip().casefold() == name.strip().casefold():
            title = None    # after /rename Claude Code sets the session name to the title as well
        label = " · ".join(x for x in (name, title) if x) or None  # "kotabar-6f · Hello there"
        since = s.get("status_since")
        old_root = prev.get(f"claude:{sid}")
        local = info.get("local_command_ts")
        # A new interactive session can open a picker before its very first prompt.
        # Keep sessions with a missing transcript, SDK workers and already tracked turns visible.
        unconfirmed = (path is not None and not _is_worker(s) and not info.get("prompts") and "tokens" not in info and
                       (not old_root or old_root.get("status") == "idle"))
        if status in ("running", "waiting") and s.get("status") != "shell" and (
                unconfirmed or info.get("turn_open") is False or
                (local is not None and (since is None or abs(local - since) <= 5 or not info.get("prompts")))):
            status = "idle"
        start = since
        if (status != "idle" and old_root and old_root.get("status") in ("running", "waiting")
                and old_root.get("started_at")):
            # The "started working" time can change during a turn (awaiting approval → running). A turn is
            # counted from when it first started until the session goes idle. A new prompt close to this
            # moment means the idle moment was missed (2 s between rounds): the previous turn ends, a new one starts.
            ends = info.get("turn_ends") or []
            end = ends[-1][0] if ends else None
            if info.get("turn_open") is True and end is not None and old_root["started_at"] <= end:
                # The watcher may miss both the idle moment and the picker before the next real turn.
                # A recorded end takes precedence over the waiting-to-running continuity heuristic.
                start = next((ts for ts, _ in info.get("prompts") or [] if ts > end), since)
                fin = _finish_turn(sid, old_root, info, end, until=start)
                if fin:
                    turns_done.append(fin)
            elif (since == old_root.get("since_raw") or "waiting" in (status, old_root.get("status"))
                    or not _new_turn_prompt(info, old_root["started_at"], since)):
                start = old_root["started_at"]
            else:
                fin = _finish_turn(sid, old_root, info, since or now, until=since)
                if fin:
                    turns_done.append(fin)
        # Until its log names the model, a session started with --model shows that alias ("haiku")
        root = _node("claude", f"claude:{sid}", name=label,
                     model=info.get("model") or _arg(s.get("args") or [], "--model"),
                     effort=info.get("effort"), status=status,
                     started_at=start if status != "idle" else None,
                     # Duration is this turn's; tokens are this turn's only too (not the session total)
                     tokens=turn_tokens(info, start) if status != "idle" else None,
                     pid=s["pid"], since_raw=since, transcript=path, account=s.get("account"),
                     parent=manager)
        if _is_worker(s):
            _carry_parent(root, old_root, read_ids, carried, prev, s["pid"], agent_by_pid, deps)
        live[root["id"]] = root
        # Turn finished (running → idle): the turn moves to finished with its own duration and tokens.
        # Each turn is its own row; the next turn does not merge with it even on the same model.
        if (status == "idle" and old_root and old_root.get("status") in ("running", "waiting")
                and old_root.get("started_at")):
            fin = _finish_turn(sid, old_root, info, since or now)
            if fin:
                turns_done.append(fin)
        subs = deps.subagents(sid)
        by_aid = {aid: (meta, tpath, mpath) for aid, meta, tpath, mpath in subs}
        ended = {}
        # Ends reported to the session and to every subagent (a nested agent is reported to its starter)
        task_ends = dict(info.get("task_ends") or {})
        sub_infos = {}
        for aid, meta, tpath, mpath in subs:
            if meta is not None:
                sub_infos[aid] = scan_claude_transcript(tpath, _cache("transcripts", tpath, now))
                task_ends.update(sub_infos[aid].get("task_ends") or {})

        def sub_ended(aid, seen=()):
            """Has this subagent ended? Its own `finished` mark; a long silence with the main session
            idle; or a silence after the agent that started it (`parentAgentId`) ended. A stopped
            agent never writes `finished`, and stopping one stops the agents it started: without
            the last rule a stopped chain showed as running for good."""
            if aid in ended:
                return ended[aid]
            meta, tpath, mpath = by_aid[aid]
            # Stopped (killed) agents never write `finished`; the agent that started them is told
            if meta.get("finished") is True or meta.get("toolUseId") in task_ends:
                ended[aid] = True
                return True
            mt = deps.mtime(tpath) or deps.mtime(mpath)
            quiet = None if mt is None else now - mt
            # A subagent waiting on a long command writes nothing for minutes; while the main session
            # runs, silence is not an end. Only a long silence with the main session idle means "stalled".
            res = status == "idle" and quiet is not None and quiet > SUBAGENT_STALE
            parent = meta.get("parentAgentId")
            if not res and parent in by_aid and by_aid[parent][0] is not None and parent not in seen \
                    and quiet is not None and quiet > ORPHAN_QUIET:
                res = sub_ended(parent, seen + (aid,))
            ended[aid] = res
            return res

        for aid, meta, tpath, mpath in subs:
            if meta is None:
                old = prev.get(f"claude-sub:{aid}")
                if old is not None:
                    live[old["id"]] = old
                continue
            sinfo = sub_infos[aid]
            finished = sub_ended(aid)
            # Nested agents hang under the agent that started them (meta `parentAgentId`), not all
            # under the session: a chain shows as a chain
            # A starter that has ended is skipped: the node hangs under its nearest running ancestor (a
            # chain whose upper levels handed off and ended stays tied to its session, not loose)
            parent, up, hops = root["id"], meta.get("parentAgentId"), 0
            while up in by_aid and up != aid and by_aid[up][0] is not None and hops < ANCESTOR_DEPTH:
                if not sub_ended(up):
                    parent = f"claude-sub:{up}"
                    break
                up, hops = by_aid[up][0].get("parentAgentId"), hops + 1
            node = _node("claude-sub", f"claude-sub:{aid}", name=meta.get("description"),
                         model=sinfo.get("model") or meta.get("model") or None, effort=sinfo.get("effort"),
                         status="done" if finished else "running",
                         started_at=sinfo.get("first_ts"), tokens=sinfo.get("tokens"),
                         parent=parent, agent_type=meta.get("agentType"), account=root.get("account"))
            if finished:
                node["finished_at"] = deps.mtime(mpath) or now
            live[node["id"]] = node

    # Codex workers
    pids = store.setdefault("codex_pids", {})
    for w in workers:
        key = f"{w['pid']}@{w['start_ticks']}"
        path = pids.get(key)
        hits = deps.rollouts_of(w["pid"])
        infos = {h: scan_codex_rollout(h, _cache("rollouts", h, now)) for h in hits}
        if path and (infos.get(path) or {}).get("parent_thread"):
            # Its first line was not there yet when it was taken: a subagent's log after all
            del pids[key]
            path = None
        if not path:
            # The main thread's log: the one with no parent thread (subagent logs open beside it). While
            # only a subagent's log is open yet, the worker has none: taking it would stick.
            mains = [h for h in hits if not infos[h].get("parent_thread")]
            path = (mains or [None])[0]
            if path:
                pids[key] = path
        info = infos.get(path) or (scan_codex_rollout(path, _cache("rollouts", path, now)) if path else {})
        parent = _nearest_agent(w["pid"], agent_by_pid, deps, f"codex:{key}")
        if parent is None:
            env_sid = deps.env_session(w["pid"])  # tree broken: an orphaned worker
            parent = f"claude:{env_sid}" if env_sid else None
        out_file = _arg(w["args"], "-o", "--output-last-message")
        name = os.path.splitext(os.path.basename(out_file))[0] if out_file else None
        node = _node("codex", f"codex:{key}", name=name,
                     model=info.get("model") or _arg(w["args"], "-m", "--model"),
                     effort=info.get("effort"), status="running",
                     started_at=info.get("start"), tokens=info.get("tokens"),
                     parent=parent, rollout=path, account=_codex_account(path, w["pid"], deps))
        _carry_parent(node, prev.get(node["id"]), read_ids, carried, prev, w["pid"], agent_by_pid, deps)
        live[node["id"]] = node
        # Multi-agent subagents of this worker: each open subagent log is a running child, under the
        # thread that started it (the worker itself or another subagent)
        main_thread = info.get("thread")
        subs = {i["thread"]: dict(i, rollout=h) for h, i in infos.items()
                if h != path and i.get("thread") and i.get("parent_thread")}
        for tid, si in subs.items():
            pt, hops = si["parent_thread"], 0
            # Its log stays open after its task: a finished subagent is done, and what it started
            # hangs under its nearest running ancestor
            while pt in subs and subs[pt].get("life") == "complete" and hops < ANCESTOR_DEPTH:
                pt, hops = subs[pt]["parent_thread"], hops + 1
            # kind "codex" (logo, account, process lifetime); the id marks it as a subagent
            sub = _node("codex", f"codex-sub:{tid}", name=si.get("agent_name"),
                        model=si.get("model") or node.get("model"), effort=si.get("effort"),
                        status="done" if si.get("life") == "complete" else "running",
                        started_at=si.get("start"), tokens=si.get("tokens"),
                        parent=node["id"] if pt == main_thread or pt not in subs else f"codex-sub:{pt}",
                        rollout=si["rollout"], account=node.get("account"))
            if sub["status"] == "done":
                sub["finished_at"] = si.get("last_ts") or now
            live[sub["id"]] = sub

    _settle(store, live, deps, now, turns_done)
    # A parent kept from last round that is not kept any more (gone for good): the node hangs under
    # the agent found this round, or is a root now
    running = store["running"]
    for aid, found in carried.items():
        if aid in running and running[aid].get("parent") not in running:
            running[aid]["parent"] = found if found in running else None
    # Forget process keys no longer seen
    live_keys = {n["id"].split(":", 1)[1] for n in live.values() if n["kind"] == "codex"}
    for k in list(pids):
        if k not in live_keys:
            del pids[k]
    _prune_caches(now)
    return store


def _active_turn_id(n):
    if n["kind"] == "claude" and n["status"] in ("running", "waiting") and n.get("started_at"):
        return f"claude-turn:{n['id'].split(':', 1)[1]}:{int(n['started_at'])}"
    return None


def _settle(store, live, deps, now, turns_done=()):
    """Move those that ran in the previous round but no longer run to finished."""
    prev = store.get("running", {})
    done = store.setdefault("done", [])
    known = {d["id"] for d in done}
    done.extend(t for t in turns_done if t["id"] not in known)
    missing = store.setdefault("missing", {})
    # An agent running again leaves finished (e.g. it was wrongly counted as done)
    done[:] = [d for d in done if not (d["id"] in live and live[d["id"]]["status"] != "done")]
    done_ids = {d["id"] for d in done}
    # Nodes read this round plus last round's nodes not read now (kept below or finishing): a missing
    # session that is still the parent of one of them is kept like a session closed mid-turn, so its
    # workers do not turn into roots for a round when its file is unreadable.
    candidates = list(live.values()) + [n for k, n in prev.items() if k not in live]
    for aid, old in prev.items():
        cur = live.get(aid)
        if old["kind"] == "claude":
            # A main session never "finishes"; only its visibility changes. But if it closes mid-turn
            # (terminal closed, process killed) that turn moves to finished; a one-round read error does not count.
            mid_turn = old.get("status") in ("running", "waiting") and old.get("started_at")
            if cur is None and (mid_turn or any(n.get("parent") == aid for n in candidates)):
                missing[aid] = missing.get(aid, 0) + 1
                if missing[aid] < MISSING_ROUNDS:
                    live[aid] = old
                    continue
                missing.pop(aid, None)
                if not mid_turn:
                    continue
                # What it wrote after the last round (often its last reply) counts too
                path = old.get("transcript") or deps.transcript(aid.split(":", 1)[1])
                info = scan_claude_transcript(path, _cache("transcripts", path, now)) if path else {}
                last = info.get("last_ts")
                end = last if last is not None and old["started_at"] <= last <= now else now
                fin = _finish_turn(aid.split(":", 1)[1], old, info, end)
                if fin and fin["id"] not in done_ids:
                    done.append(fin)
                    done_ids.add(fin["id"])
            continue
        if cur is None and old["kind"] not in ("codex", "hermes"):
            # Was the log unreadable for a round, or is it really gone? Done if unseen several rounds in a row.
            # (A Codex worker is a process: if it is not in /proc it is definitely done. So is a turn whose
            # database was read and does not have it.)
            missing[aid] = missing.get(aid, 0) + 1
            if missing[aid] < MISSING_ROUNDS:
                live[aid] = old
                continue
        missing.pop(aid, None)
        if cur is not None and cur["status"] != "done":
            continue
        final = dict(cur or old)
        if final["kind"] == "codex" and final.get("rollout") and not final.get("turn"):
            info = scan_codex_rollout(final["rollout"], _cache("rollouts", final["rollout"], now))
            final["tokens"] = info.get("tokens", final.get("tokens"))
            if info.get("parent_thread") and info.get("life") == "complete":
                final["finished_at"] = info.get("last_ts") or now
        final["status"] = "done"
        final["finished_at"] = final.get("finished_at") or now
        if aid not in done_ids:
            done.append(final)
    # Subagents seen as "done" for the first time (e.g. finished while the watcher was off, but new)
    for aid, n in live.items():
        if n["status"] == "done" and n["kind"] == "codex" and aid in done_ids:
            # Started and finished again between two rounds: the later end is the one to show
            for d in done:
                if d["id"] == aid and (n.get("finished_at") or 0) > (d.get("finished_at") or 0):
                    d.update(n)
        if n["status"] == "done" and aid not in done_ids and aid not in prev \
                and n.get("finished_at") and now - n["finished_at"] < 6 * 3600:
            if not any(d["id"] == aid for d in done):
                done.append(dict(n))
    for aid in list(missing):
        if aid in live and live[aid] is not prev.get(aid):
            del missing[aid]  # seen again
        elif aid not in prev:
            del missing[aid]
    # A session can reappear after several failed reads, continuing the very turn
    # provisionally marked finished. Remove that row so its real end can be recorded.
    active_turns = {_active_turn_id(n) for n in live.values()}
    done[:] = [d for d in done if d["id"] not in active_turns]
    done.sort(key=lambda d: d.get("finished_at") or 0)
    del done[:-DONE_KEEP]
    store["running"] = {aid: n for aid, n in live.items() if n["status"] != "done"}


def _prune_caches(now):
    """Drop read caches untouched for a while (closed sessions, finished workers).
    A closed session's half turn is recorded within `MISSING_ROUNDS` rounds, so its cache stays until then."""
    touched = _mem["touched"]
    for path in [p for p, t in touched.items() if now - t > CACHE_IDLE]:
        touched.pop(path, None)
        _mem["transcripts"].pop(path, None)
        _mem["rollouts"].pop(path, None)


def _active(store):
    return any(n.get("status") in ("running", "waiting") for n in (store.get("running") or {}).values())


def due(store, now):
    """Every round while something runs; otherwise every IDLE_SCAN seconds. The `/proc` scan for
    `codex exec` workers is most of a round's cost, so an idle machine skips it most rounds."""
    return _active(store) or now - _last_scan["at"] >= IDLE_SCAN, False


def signature():
    """Claude Code rewrites a session file when its status changes: a session going busy, a new
    session or a closed one triggers a scan without waiting for IDLE_SCAN. So does a turn starting in a
    Codex conversation or in Hermes."""
    sig = []
    for p in sorted(f for _, d in claude_dirs() for f in glob.glob(os.path.join(d, "sessions", "*.json"))):
        try:
            st = os.stat(p)
            sig.append((p, st.st_mtime_ns, st.st_size))
        except OSError:
            pass
    return sig + turns.signature(accounts.folders("codex", include_disabled=True))


# ---------------------------------------------------------------- public view

def seen_path():
    return os.path.join(state_dir(), "seen.json")


def mark_seen(now=None):
    from common import write_json
    write_json(seen_path(), {"seen_at": time.time() if now is None else now})


def _public(n, now):
    start, end = n.get("started_at"), n.get("finished_at")
    # A running agent's duration is not written: the panel counts it every second from `started_at`.
    # If it were, the state would change every round and be written to disk and sent to the panel every two seconds.
    dur = int(end - start) if start and end else None
    out = {k: n.get(k) for k in ("id", "kind", "name", "model", "model_label", "effort", "status",
                                  "tokens", "parent", "agent_type", "account")}
    out.update(started_at=iso(start), finished_at=iso(end), duration_seconds=dur,
               active_turn_id=_active_turn_id(n))
    return out


def view(store, now=None):
    now = time.time() if now is None else now
    running = store.get("running", {})
    seen = read_json(seen_path())
    seen_at = (num(seen.get("seen_at")) if isinstance(seen, dict) else None) or 0

    nodes = {aid: _public(n, now) for aid, n in running.items()}
    parent_of = {aid: n["parent"] for aid, n in nodes.items() if n.get("parent") in nodes and n["parent"] != aid}
    # A parent loop (A under B, B under A; e.g. pid reuse) would leave its nodes under no root while
    # they are still counted as running: cut it at the first node met in the loop, which becomes a root.
    checked = set()
    for start in sorted(nodes):
        path, cur = [], start
        while cur in parent_of and cur not in checked:
            if cur in path:
                del parent_of[cur]
                nodes[cur]["parent"] = None
                break
            path.append(cur)
            cur = parent_of[cur]
        checked.update(path)
    kids = {aid: [] for aid in nodes}
    for aid, n in sorted(nodes.items(), key=lambda kv: kv[1].get("started_at") or ""):
        if aid in parent_of:
            kids[parent_of[aid]].append(n)

    # A Claude session (main or a worker under another session) is shown only while it runs or has
    # something running under it; other agents are always shown while they run.
    memo = {}

    def shown(n, path=()):
        aid = n["id"]
        if aid not in memo:
            if n["kind"] != "claude" or n["status"] in ("running", "waiting"):
                memo[aid] = True
            elif aid in path:
                return False     # a parent loop (pid reuse); never expected
            else:
                memo[aid] = any(shown(c, path + (aid,)) for c in kids[aid])
        return memo[aid]

    for aid, n in nodes.items():
        n["children"] = [c for c in kids[aid] if shown(c)]
    tops = [n for aid, n in nodes.items() if aid not in parent_of]
    roots = sorted((n for n in tops if n["kind"] != "claude"), key=lambda n: n.get("started_at") or "")
    roots += [n for n in tops if n["kind"] == "claude" and shown(n)]

    today = time.localtime(now)[:3]
    active_ids = set(running) | {_active_turn_id(n) for n in running.values()}
    done = {}
    for d in sorted(store.get("done", []), key=lambda d: d.get("finished_at") or 0):
        if (d["id"] not in active_ids and d.get("finished_at") and d["finished_at"] > seen_at
                and time.localtime(d["finished_at"])[:3] == today):
            done[d["id"]] = d
    fresh = [_public(d, now) for d in sorted(done.values(), key=lambda d: d["finished_at"])]
    running_count = sum(1 for n in nodes.values() if n["kind"] != "claude" or n["status"] in ("running", "waiting"))
    return {"running_count": running_count, "tree": roots, "fresh_done": list(reversed(fresh))[:FRESH_SHOW]}
