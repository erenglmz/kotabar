"""Turns read from Codex's and Hermes's own databases (temp folders, made-up data)."""
import fcntl
import json
import os
import sqlite3
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))
sys.path.insert(0, HERE)

import agents  # noqa: E402
import test_agents  # noqa: E402
import turns  # noqa: E402

NOW = test_agents.NOW


class DatabaseTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.open = []

    def tearDown(self):
        for f in self.open:
            f.close()
        self.tmp.cleanup()

    def db(self, name, *statements):
        con = sqlite3.connect(os.path.join(self.dir, name))
        con.execute("PRAGMA journal_mode = WAL")
        for s in statements:
            con.execute(*s) if isinstance(s, tuple) else con.execute(s)
        con.commit()
        self.open.append(con)
        return con

    def codex(self):
        os.makedirs(os.path.join(self.dir, "thread-writer-locks"))
        open(os.path.join(self.dir, "thread-writer-locks", ".coordination.lock"), "w").close()
        self.db("thread_history_1.sqlite", "CREATE TABLE thread_turns (thread_id, turn_id, rollout_ordinal, status, started_at, completed_at)")
        self.db("state_4.sqlite", "CREATE TABLE threads (id)")       # an older format's file is not used
        self.db("state_5.sqlite", "CREATE TABLE threads (id, name, title, model, reasoning_effort, source, rollout_path)")

    def thread(self, tid, source="cli", held=True, turns_=((1, "inProgress", 100, None),), name="A task"):
        lock = open(os.path.join(self.dir, "thread-writer-locks", tid + ".lock"), "w")
        if held:
            fcntl.flock(lock, fcntl.LOCK_EX)
        self.open.append(lock)
        for n, status, start, end in turns_:
            self.open_db("thread_history_1").execute("INSERT INTO thread_turns VALUES (?,?,?,?,?,?)", (tid, f"{tid}-{n}", n, status, start, end))
        self.open_db("state_5").execute("INSERT INTO threads VALUES (?,?,?,?,?,?,?)", (tid, name, "first message", "gpt-6.3-astra", "high", source, None))
        for c in self.open:
            if isinstance(c, sqlite3.Connection):
                c.commit()

    def open_db(self, stem):
        return next(c for c in self.open if isinstance(c, sqlite3.Connection)
                    and stem in c.execute("PRAGMA database_list").fetchone()[2])

    def read(self):
        return turns.codex_turns([("codex", self.dir)])

    def test_the_newest_turn_of_each_open_conversation(self):
        self.codex()
        self.thread("term", turns_=((1, "completed", 10, 20), (2, "inProgress", 100, None)))
        self.thread("app", source="vscode", turns_=((1, "completed", 30, 40),), name=None)
        found = {t["thread"]: t for t in self.read()}
        self.assertEqual(sorted(found), ["app", "term"])
        self.assertEqual((found["term"]["turn"], found["term"]["running"], found["term"]["started"], found["term"]["pid"]),
                         ("term-2", True, 100, os.getpid()))
        self.assertEqual((found["app"]["running"], found["app"]["ended"], found["app"]["name"]), (False, 40, "first message"))

    def test_a_crashed_programs_lock_exec_runs_and_codexs_own_helpers_are_left_out(self):
        self.codex()
        self.thread("crashed", held=False)
        self.thread("worker", source="exec")
        self.thread("review", source=json.dumps({"subagent": {"other": "guardian"}}))
        self.assertEqual(self.read(), [])

    def test_a_subagent_names_its_parent_and_itself(self):
        self.codex()
        self.thread("kid", source=json.dumps({"subagent": {"thread_spawn": {"parent_thread_id": "term", "agent_path": "/root/tests"}}}))
        self.assertEqual([(t["name"], t["parent_thread"]) for t in self.read()], [("tests", "term")])

    def test_nothing_is_opened_or_created_when_codex_is_not_running(self):
        self.codex()
        self.thread("idle", held=False)
        for f in self.open:
            f.close()
        before = sorted(os.listdir(self.dir))
        self.assertFalse([n for n in before if n.endswith(("-wal", "-shm"))])
        self.assertEqual(self.read(), [])
        self.assertEqual(turns.hermes_turns(0, home=self.dir), [])
        self.assertEqual(sorted(os.listdir(self.dir)), before)

    def test_an_unknown_format_is_no_answer_instead_of_an_empty_one(self):
        self.codex()
        self.thread("term")
        self.open_db("thread_history_1").execute("ALTER TABLE thread_turns RENAME COLUMN status TO state")
        self.open_db("thread_history_1").commit()
        self.assertIsNone(self.read())

    def test_hermes_turns(self):
        self.db("state.db", "CREATE TABLE session_turn_leases (conversation_id, holder, acquired_at, expires_at)",
                "CREATE TABLE sessions (id, title, model, parent_session_id, input_tokens, output_tokens, cache_write_tokens, started_at)",
                "INSERT INTO sessions VALUES ('s1', NULL, 'gpt-6.3-astra', NULL, 90, 10, NULL, 99), ('s2', 'Old', 'm', 's1', 5, 5, 0, 1)",
                "INSERT INTO session_turn_leases VALUES ('s1', 'pid=7:pidns=1:turn=x', 100, 400), ('s2', 'pid=8:turn=y', 100, 400),"
                " ('s1', 'pid=7:turn=expired', 1, 50), ('s2', 'no pid', 100, 400)")
        found = turns.hermes_turns(200, home=self.dir, alive=lambda pid: pid == 7)
        self.assertEqual([(t["session"], t["pid"], t["tokens"], t["fresh"], t["name"]) for t in found], [("s1", 7, 100, True, None)])
        found = turns.hermes_turns(200, home=self.dir, alive=lambda pid: True)
        self.assertEqual([(t["session"], t["parent_session"], t["fresh"]) for t in found], [("s1", None, True), ("s2", "s1", False)])


class TreeTests(test_agents.World):
    """The turns in the agent tree, with the fake world of test_agents."""

    def codex(self, thread="T", running=True, **kw):
        return {"account": "codex", "thread": thread, "pid": 50, "turn": "t-" + thread, "running": running, "started": NOW - 60,
                "ended": None if running else NOW - 5, "name": "Fix it", "model": "gpt-6.3-astra", "effort": "high",
                "source": "cli", "parent_thread": None, "rollout": None, **kw}

    def hermes(self, **kw):
        return {"session": "h", "pid": 60, "started": NOW - 60, "name": None, "model": "gpt-6.3-astra", "parent_session": None,
                "tokens": 500, "fresh": True, **kw}

    def view(self):
        agents.collect(self.store, self.f.deps())
        return agents.view(self.store, self.f.t)

    def test_a_terminal_or_app_conversation_shows_while_its_turn_runs_and_then_as_finished(self):
        self.store = {}
        self.f.codex_turns = [self.codex()]
        v = self.view()
        self.assertEqual([(n["kind"], n["name"], n["account"], n["status"]) for n in v["tree"]], [("codex", "Fix it", "codex", "running")])
        self.f.codex_turns = [self.codex(running=False)]
        v = self.view()
        self.assertEqual((v["tree"], v["running_count"]), ([], 0))
        self.assertEqual([(n["name"], n["duration_seconds"]) for n in v["fresh_done"]], [("Fix it", 55)])
        self.assertEqual(len(self.view()["fresh_done"]), 1)      # told once

    def test_only_the_turns_own_tokens_count(self):
        self.store = {}
        def count(n):
            return {"type": "event_msg", "payload": {"type": "token_count", "info": {"total_token_usage": {
                "input_tokens": n, "cached_input_tokens": 0, "output_tokens": 0}}}}
        started = {"type": "event_msg", "payload": {"type": "task_started"}}
        path = self.file("rollout-T.jsonl", test_agents.jl(started, count(1000), started, count(1300)))
        self.f.codex_turns = [self.codex(rollout=path)]
        self.assertEqual(self.view()["tree"][0]["tokens"], 300)
        self.f.codex_turns = []       # closed: the finished row keeps the turn's number, not the conversation's
        self.assertEqual(self.view()["fresh_done"][0]["tokens"], 300)

    def test_a_conversation_inside_an_exec_worker_is_not_a_second_agent(self):
        self.store = {}
        self.f.workers = [{"pid": 50, "ppid": 1, "start_ticks": 9, "args": ["exec", "x"]}]
        self.f.codex_turns = [self.codex(), self.codex("U", pid=51)]
        self.f.parents[51] = [50, 1]
        self.assertEqual([n["id"] for n in self.view()["tree"]], ["codex:50@9"])

    def test_subagents_and_what_an_agent_starts_hang_under_it(self):
        self.store = {}
        self.f.codex_turns = [self.codex(), self.codex("kid", parent_thread="T", name="tests", pid=52)]
        self.f.hermes_turns = [self.hermes()]
        self.f.workers = [{"pid": 70, "ppid": 60, "start_ticks": 1, "args": ["exec", "x"]}]
        self.f.parents[70] = [60, 1]
        tree = {n["kind"]: [c["id"] for c in n["children"]] for n in self.view()["tree"]}
        self.assertEqual(tree, {"codex": ["codex-turn:t-kid"], "hermes": ["codex:70@1"]})

    def test_an_unreadable_database_keeps_the_last_round(self):
        self.store = {}
        self.f.codex_turns, self.f.hermes_turns = [self.codex()], [self.hermes()]
        self.view()
        self.f.codex_turns = self.f.hermes_turns = None
        self.assertEqual(self.view()["running_count"], 2)
        self.f.codex_turns, self.f.hermes_turns = [], []
        v = self.view()
        self.assertEqual((v["running_count"], sorted(n["kind"] for n in v["fresh_done"])), (0, ["codex", "hermes"]))

    def test_hermes_tokens_are_the_turns_own_or_unknown(self):
        for first, later, expected in ((dict(fresh=True), 900, 900),
                                       (dict(fresh=False, started=NOW - 1), 900, 400),
                                       (dict(fresh=False), 900, None)):
            self.store = {}
            self.f.hermes_turns = [self.hermes(**first)]
            self.view()
            self.f.hermes_turns = [self.hermes(**{**first, "tokens": later})]
            self.assertEqual(self.view()["tree"][0]["tokens"], expected, first)


if __name__ == "__main__":
    unittest.main()
