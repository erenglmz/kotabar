"""Turns that agents record in their own databases: every Codex conversation and Hermes Agent.

`codex exec` workers and Claude sessions are found by their processes and logs (agents.py). A Codex
terminal session, the Codex app and Hermes are not: many conversations can share one process, and an open
one is idle most of the time. Each writes its turns to a local SQLite database, wherever it was started.

- Codex: `<CODEX_HOME>/thread-writer-locks/<thread>.lock` is held (flock) by the process that has the
  conversation open; `thread_history_<n>.sqlite` has its turns (`status`, `started_at`, `completed_at`),
  `state_<n>.sqlite` its name, model and source. Verified live 2026-12-23 (0.179.0-alpha).
- Hermes: `~/.hermes/state.db`; `session_turn_leases` has a row for each turn that is running, with the
  process in its `holder` (`pid=<n>:...`). Verified live 2026-12-23 (1.0.7).

Read-only. Even a reading SQLite connection creates the `-wal` and `-shm` files when nobody has the
database open, so a database is opened only while both are there. A crashed program's lock or lease does not
count: its process has to be alive."""
import glob
import json
import os
import re
import sqlite3
from contextlib import closing

NAME_LEN = 80
_DB_NO = re.compile(r"_(\d+)\.sqlite$")
_HOLDER_PID = re.compile(r"(?:^|:)pid=(\d+)(?::|$)")


def _open(path):
    """A read-only connection, or None when no program has the database open."""
    if not (os.path.exists(path + "-wal") and os.path.exists(path + "-shm")):
        return None
    con = sqlite3.connect(f"file:{path.replace('%', '%25').replace('?', '%3f').replace('#', '%23')}?mode=ro",
                          uri=True, timeout=0.2)
    con.execute("PRAGMA query_only = 1")
    return con


def _newest(folder, stem):
    """`<stem>_<n>.sqlite` with the highest n: Codex starts a new file when the format changes."""
    found = [(int(m.group(1)), p) for p in glob.glob(os.path.join(glob.escape(folder), stem + "_*.sqlite"))
             if (m := _DB_NO.search(p))]
    return max(found)[1] if found else None


def _short(text):
    text = " ".join(text.split()) if isinstance(text, str) else ""
    return (text[:NAME_LEN - 1].rstrip() + "…" if len(text) > NAME_LEN else text) or None


def _lock_holders(path="/proc/locks"):
    """{inode: pid} of every lock held on this computer."""
    out = {}
    try:
        with open(path, encoding="ascii", errors="replace") as fh:
            for line in fh:
                parts = line.split()
                if len(parts) >= 6 and parts[1] != "->" and parts[4].isdigit():
                    out[int(parts[5].rsplit(":", 1)[-1])] = int(parts[4])
    except (OSError, ValueError):
        pass
    return out


def _source(raw):
    """→ (source, parent thread, name) of a thread's `source`: "cli", "vscode", "exec", or a JSON
    object for a thread another one started."""
    if not isinstance(raw, str) or not raw.startswith("{"):
        return raw, None, None
    try:
        sub = json.loads(raw).get("subagent")
    except (ValueError, AttributeError):
        return "other", None, None
    spawn = sub.get("thread_spawn") if isinstance(sub, dict) else None
    if not isinstance(spawn, dict):
        return "internal", None, None      # Codex's own helpers, e.g. its approval reviewer
    path = spawn.get("agent_path")
    name = path.rstrip("/").rsplit("/", 1)[-1] if isinstance(path, str) else spawn.get("agent_nickname")
    return "subagent", spawn.get("parent_thread_id"), name


def codex_turns(folders, holders=None):
    """The newest turn of every open Codex conversation, `codex exec` left out → [{account, thread, pid,
    turn, running, started, ended, name, model, effort, source, parent_thread, rollout}]; None when a
    database could not be read this time."""
    out = []
    for account, folder in folders:
        locks = [p for p in glob.glob(os.path.join(glob.escape(folder), "thread-writer-locks", "*.lock"))
                 if not os.path.basename(p).startswith(".")]
        if not locks:
            continue
        holders = _lock_holders() if holders is None else holders
        history, state = _newest(folder, "thread_history"), _newest(folder, "state")
        if not history or not state:
            continue
        try:
            turns_db, state_db = _open(history), _open(state)
            if turns_db is None or state_db is None:
                for db in (turns_db, state_db):
                    if db is not None:
                        db.close()
                continue
            with closing(turns_db), closing(state_db):
                for lock in locks:
                    try:
                        pid = holders.get(os.stat(lock).st_ino)
                    except OSError:
                        continue
                    if pid is None:
                        continue     # left behind by a program that crashed
                    thread = os.path.basename(lock)[:-len(".lock")]
                    turn = turns_db.execute(
                        "SELECT turn_id, status, started_at, completed_at FROM thread_turns WHERE thread_id = ?"
                        " ORDER BY rollout_ordinal DESC LIMIT 1", (thread,)).fetchone()
                    row = state_db.execute(
                        "SELECT name, title, model, reasoning_effort, source, rollout_path FROM threads"
                        " WHERE id = ?", (thread,)).fetchone()
                    if not turn or not row or not isinstance(turn[2], (int, float)):
                        continue
                    source, parent, own_name = _source(row[4])
                    if source in ("exec", "internal"):
                        continue
                    out.append({"account": account, "thread": thread, "pid": pid, "turn": turn[0],
                                "running": turn[1] == "inProgress" and turn[3] is None,
                                "started": turn[2], "ended": turn[3],
                                "name": own_name or _short(row[0]) or _short(row[1]),
                                "model": row[2], "effort": row[3], "source": source,
                                "parent_thread": parent, "rollout": row[5]})
        except sqlite3.Error:
            return None      # busy or a format this version does not know
    return out


def hermes_home():
    return os.environ.get("HERMES_HOME") or os.path.expanduser("~/.hermes")


def _alive(pid):
    return os.path.exists(f"/proc/{pid}")


def hermes_turns(now, home=None, alive=_alive):
    """Hermes's running turns → [{session, pid, started, name, model, parent_session, tokens, fresh}]; None
    when its database could not be read this time. `tokens` is the session's total; `fresh`: the session
    began with this turn, so the total is the turn's own."""
    path = os.path.join(home or hermes_home(), "state.db")
    try:
        db = _open(path)
        if db is None:
            return []
        with closing(db):
            rows = db.execute(
                "SELECT l.conversation_id, l.holder, l.acquired_at, s.title, s.model, s.parent_session_id,"
                " s.input_tokens, s.output_tokens, s.cache_write_tokens, s.started_at"
                " FROM session_turn_leases l JOIN sessions s ON s.id = l.conversation_id"
                " WHERE l.expires_at > ?", (now,)).fetchall()
    except sqlite3.Error:
        return None
    out = []
    for sid, holder, started, title, model, parent, inp, outp, cache_w, session_start in rows:
        m = _HOLDER_PID.search(holder or "")
        if not m or not alive(int(m.group(1))) or not isinstance(started, (int, float)):
            continue
        out.append({"session": sid, "pid": int(m.group(1)), "started": started, "name": _short(title),
                    "model": model, "parent_session": parent,
                    "tokens": sum(int(v or 0) for v in (inp, outp, cache_w)),
                    "fresh": isinstance(session_start, (int, float)) and started - session_start < 5})
    return out


def signature(codex_folders, home=None):
    """What changes when a turn starts: the open conversations and the databases' write-ahead logs."""
    sig = []
    paths = [os.path.join(home or hermes_home(), "state.db-wal")]
    for _, folder in codex_folders:
        locks = os.path.join(folder, "thread-writer-locks")
        paths.append(locks)
        history = _newest(folder, "thread_history")
        if history:
            paths.append(history + "-wal")
    for p in paths:
        try:
            st = os.stat(p)
            sig.append((p, st.st_mtime_ns, st.st_size))
        except OSError:
            pass
    return sig
