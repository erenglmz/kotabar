"""Agent pool tests. Run: python3 -m unittest discover -s tests"""
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import agents  # noqa: E402

NOW = 1794931200.0  # 2026-11-17 ~16:00 UTC


def jl(*objs):
    return "".join(json.dumps(o) + "\n" for o in objs)


def agents_flatten(nodes):
    """Every node of a view tree, parents before children (as the panel lists them)."""
    out = []
    for n in nodes:
        out.append(n)
        out.extend(agents_flatten(n.get("children") or []))
    return out


def assistant(mid, model, inp, cache_w, out, ts="2026-11-17T15:50:00Z"):
    return {"type": "assistant", "timestamp": ts,
            "message": {"id": mid, "model": model,
                        "usage": {"input_tokens": inp, "cache_creation_input_tokens": cache_w,
                                  "cache_read_input_tokens": 999999, "output_tokens": out}}}


class Tmp(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="kotabar-agents-")

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def file(self, name, text):
        p = os.path.join(self.dir, name)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "a") as fh:
            fh.write(text)
        return p


class LabelTests(unittest.TestCase):
    def test_labels(self):
        self.assertEqual(agents.model_label("claude-opus-5-5"), "Opus 5.5")
        self.assertEqual(agents.model_label("claude-haiku-5-5"), "Haiku 5.5")
        self.assertEqual(agents.model_label("claude-fable-5-2"), "Fable 5.2")
        self.assertEqual(agents.model_label("gpt-6.1-sol"), "GPT-6.1 Sol")
        self.assertEqual(agents.model_label("gpt-6-astra"), "GPT-6 Astra")
        self.assertIsNone(agents.model_label(None))

    def test_dated_snapshot_keeps_the_display_name(self):
        # A dated model id names the same model; the date is not part of its version
        self.assertEqual(agents.model_label("claude-haiku-4-5-20251001"), "Haiku 4.5")
        self.assertEqual(agents.model_label("claude-sonnet-4-20250514"), "Sonnet 4")


class TranscriptTests(Tmp):
    def test_a_split_reply_counts_once_with_others_between(self):
        p = self.file("s.jsonl", jl(*(assistant(m, "claude-opus-5-5", n, 0, 0) for m, n in
                                      (("a", 30), ("b", 10), ("a", 35), ("a", 20)))))
        self.assertEqual(agents.scan_claude_transcript(p, {})["tokens"], 45)

    def test_dedupe_split_message_and_incremental(self):
        # The same reply split over three lines with the same usage on each → must be counted once
        p = self.file("t.jsonl", jl(
            {"type": "user", "timestamp": "2026-11-17T15:49:00Z"},
            assistant("m1", "claude-opus-5-5", 10, 100, 50),
            assistant("m1", "claude-opus-5-5", 10, 100, 50),
            assistant("m1", "claude-opus-5-5", 10, 100, 60),   # output grew on the last line
            {"type": "api-request", "params": {"output_config": {"effort": "high"}}}))
        c = agents.scan_claude_transcript(p, {})
        self.assertEqual(c["tokens"], 10 + 100 + 60)        # cache reads are not counted
        self.assertEqual((c["model"], c["effort"]), ("claude-opus-5-5", "high"))
        self.assertEqual(c["first_ts"], agents.parse_iso("2026-11-17T15:49:00Z"))
        # From where it left off: when a new message is appended only that is read
        self.file("t.jsonl", jl(assistant("m2", "claude-opus-5-5", 5, 0, 5)))
        agents.scan_claude_transcript(p, c)
        self.assertEqual(c["tokens"], 170 + 10)
        # A half line (being written) is skipped and read once complete
        self.file("t.jsonl", json.dumps(assistant("m3", "claude-opus-5-5", 1, 0, 1))[:30])
        agents.scan_claude_transcript(p, c)
        self.assertEqual(c["tokens"], 180)

    def test_synthetic_model_ignored(self):
        p = self.file("s.jsonl", jl(assistant("a", "claude-haiku-5-5", 1, 0, 1),
                                    assistant("b", "<synthetic>", 5, 6, 7)))
        cache = agents.scan_claude_transcript(p, {})
        self.assertEqual((cache["model"], cache["tokens"]), ("claude-haiku-5-5", 2))


class RolloutTests(Tmp):
    def test_codex_rollout(self):
        p = self.file("r.jsonl", jl(
            {"timestamp": "2026-11-17T15:48:58Z", "type": "session_meta",
             "payload": {"timestamp": "2026-11-17T15:48:58Z", "cwd": "/w", "originator": "codex_exec"}},
            {"timestamp": "2026-11-17T15:48:58Z", "type": "turn_context",
             "payload": {"model": "gpt-6.1-sol", "effort": "low"}},
            {"timestamp": "2026-11-17T15:48:59Z", "type": "event_msg", "payload": {"type": "task_started"}},
            {"timestamp": "2026-11-17T15:49:04Z", "type": "event_msg", "payload": {"type": "token_count",
             "info": {"total_token_usage": {"input_tokens": 9000, "cached_input_tokens": 2000,
                                            "output_tokens": 155}}}}))
        c = agents.scan_codex_rollout(p, {})
        self.assertEqual((c["model"], c["effort"], c["life"]), ("gpt-6.1-sol", "low", "started"))
        self.assertEqual(c["tokens"], 7000 + 155)
        self.file("r.jsonl", jl({"timestamp": "2026-11-17T15:49:05Z", "type": "event_msg",
                                 "payload": {"type": "task_complete"}}))
        self.assertEqual(agents.scan_codex_rollout(p, c)["life"], "complete")


class ReaderTests(Tmp):
    def test_bad_output_config_does_not_lose_later_tokens(self):
        p = self.file("t.jsonl", jl({"type": "x", "params": {"output_config": ["effort"]}, "usage": 1},
                                    assistant("m1", "claude-opus-5-5", 10, 0, 5)))
        c = agents.scan_claude_transcript(p, {})
        self.assertEqual(c["tokens"], 15)

    def test_chunked_reading_with_budget_and_partial_line(self):
        lines = [assistant(f"m{i}", "claude-opus-5-5", 1, 0, 1) for i in range(400)]
        body = jl(*lines)
        p = self.file("big.jsonl", body + '{"type": "assistant", "mess')   # last line is half written
        old = (agents.CHUNK, agents.ROUND_BUDGET)
        agents.CHUNK, agents.ROUND_BUDGET = 1000, 5000
        try:
            c = {}
            for _ in range(200):
                agents.scan_claude_transcript(p, c)
            self.assertEqual(c["tokens"], 800)
            self.assertEqual(c["offset"], len(body.encode()))
        finally:
            agents.CHUNK, agents.ROUND_BUDGET = old

    def test_huge_line_is_skipped(self):
        old = (agents.CHUNK, agents.MAX_LINE)
        agents.CHUNK, agents.MAX_LINE = 100, 300
        try:
            huge = '{"type": "user", "usage": "' + "x" * 2000 + '"}'
            p = self.file("h.jsonl", jl({"type": "x"}) + huge + "\n" + jl(assistant("m1", "claude-opus-5-5", 3, 0, 4)))
            c = agents.scan_claude_transcript(p, {})
            self.assertEqual(c["tokens"], 7)
            self.assertNotIn("skip_line", c)
        finally:
            agents.CHUNK, agents.MAX_LINE = old


class Fake:
    """Fake world: sessions, subagents, codex processes."""

    def __init__(self, tmp):
        self.tmp = tmp
        self.t = NOW
        self.sessions = []
        self.subs = {}       # sid → [(aid, meta, tpath, mpath)]
        self.workers = []
        self.parents = {}    # pid → list of ancestor pids
        self.env_sids = {}   # pid → session id in its environment (orphaned worker)
        self.env_codex_homes = {}
        self.rollouts = {}
        self.transcripts = {}
        self.mtimes = {}
        self.codex_turns, self.hermes_turns = [], []

    def deps(self):
        return agents.Deps(now=lambda: self.t, sessions=lambda: list(self.sessions),
                           transcript=lambda sid: self.transcripts.get(sid),
                           subagents=lambda sid: list(self.subs.get(sid, [])),
                           workers=lambda: list(self.workers), ancestors=lambda pid: self.parents.get(pid, []),
                           env_session=lambda pid: self.env_sids.get(pid),
                           rollouts_of=lambda pid: self.rollouts.get(pid, []),
                           mtime=lambda p: self.mtimes.get(p, self.t),
                           env_codex_home=lambda pid: self.env_codex_homes.get(pid),
                           codex_turns=lambda: self.codex_turns, hermes_turns=lambda: self.hermes_turns)


ISOLATED_ENV = ("XDG_STATE_HOME", "XDG_CACHE_HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR", "HOME")


class World(Tmp):
    """A test with the fake world and only temp folders."""
    def setUp(self):
        super().setUp()
        self.state = os.path.join(self.dir, "state")
        # Every folder the helper may look at is a temp one: a Codex worker's account is found by
        # comparing its log path with the Codex folders (accounts.owner), which without CODEX_HOME
        # resolved the real ~/.codex. HOME too, for any default path under "~".
        self.codex_home = os.path.join(self.dir, "codex-home")
        self.old = {k: os.environ.get(k) for k in ISOLATED_ENV}
        os.environ.update({"XDG_STATE_HOME": self.state, "XDG_CACHE_HOME": os.path.join(self.dir, "cache"),
                           "CODEX_HOME": self.codex_home, "CLAUDE_CONFIG_DIR": os.path.join(self.dir, "claude-home"),
                           "HOME": os.path.join(self.dir, "home")})
        agents.reset()
        self.f = Fake(self)
        self.root_t = self.file("root.jsonl", jl(
            {"type": "user", "timestamp": "2026-11-17T15:30:00Z", "message": {"role": "user", "content": "önceki tur"}},
            assistant("r0", "claude-opus-5-5", 5000, 0, 5000, ts="2026-11-17T15:30:10Z"),
            {"type": "ai-title", "aiTitle": "Selam geldim", "sessionId": "S1"},
            {"type": "user", "timestamp": "2026-11-17T15:49:59Z", "message": {"role": "user", "content": "bu tur"}},
            assistant("r1", "claude-opus-5-5", 100, 0, 100),
            {"type": "user", "timestamp": "2026-11-17T15:50:01Z",
             "message": {"role": "user", "content": [{"type": "tool_result", "content": "x"}]}},
            {"type": "user", "timestamp": "2026-11-17T15:55:00Z", "message": {"role": "user", "content": "araya giren mesaj"}},
            assistant("r2", "claude-opus-5-5", 10, 0, 10, ts="2026-11-17T15:55:05Z")))
        self.f.transcripts["S1"] = self.root_t

    def tearDown(self):
        for k, v in self.old.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        super().tearDown()


class CollectTests(World):
    def session(self, status):
        self.f.sessions = [{"pid": 7182, "sid": "S1", "status": status, "name": "kotabar",
                            "kind": "interactive", "cwd": "/p", "status_since": NOW - 600, "started": NOW - 3600}]

    def sub(self, aid, finished):
        t = self.file(f"sub-{aid}.jsonl", "" if os.path.exists(os.path.join(self.dir, f"sub-{aid}.jsonl"))
                      else jl(assistant(f"s-{aid}", "claude-haiku-5-5", 10, 0, 20, ts="2026-11-17T15:59:00Z")))
        meta = {"description": "README özeti", "agentType": "general-purpose", "model": "haiku", "finished": finished}
        self.f.subs.setdefault("S1", [])
        self.f.subs["S1"] = [s for s in self.f.subs["S1"] if s[0] != aid] + [(aid, meta, t, t + ".meta")]

    def chain_sub(self, aid, parent=None, finished=False, quiet=0):
        """A subagent with meta `parentAgentId` (nested Agent calls), its log last written `quiet` s ago."""
        t = self.file(f"sub-{aid}.jsonl", jl(assistant(f"s-{aid}", "claude-sonnet-5-5", 10, 0, 20,
                                                       ts="2026-11-17T15:59:00Z")))
        meta = {"description": f"kat {aid}", "agentType": "general-purpose", "model": "sonnet"}
        if parent:
            meta["parentAgentId"] = parent
        if finished:
            meta["finished"] = True
        self.f.mtimes[t] = self.f.t - quiet
        self.f.subs.setdefault("S1", []).append((aid, meta, t, t + ".meta"))

    def codex(self, pid, parent_sid="S1", folder=""):
        r = self.file(os.path.join(folder, f"rollout-{pid}.jsonl"), jl(
            {"timestamp": "2026-11-17T15:59:30Z", "type": "session_meta",
             "payload": {"timestamp": "2026-11-17T15:59:30Z", "cwd": "/w"}},
            {"timestamp": "2026-11-17T15:59:30Z", "type": "turn_context", "payload": {"model": "gpt-6.1-sol", "effort": "high"}},
            {"timestamp": "2026-11-17T15:59:40Z", "type": "event_msg", "payload": {"type": "token_count",
             "info": {"total_token_usage": {"input_tokens": 500, "cached_input_tokens": 100, "output_tokens": 50}}}}))
        self.f.workers.append({"pid": pid, "ppid": 1, "start_ticks": 42,
                               "args": ["exec", "-m", "gpt-6.1-sol", "-o", "/tmp/rapor-ui.md", "-"]})
        if parent_sid:
            self.f.parents[pid] = [pid - 1, 7182, 6275]   # shell → claude → fish
        self.f.rollouts[pid] = [r]
        return r

    def ephemeral_codex(self, pid, home=None):
        self.f.workers.append({"pid": pid, "ppid": 7182, "start_ticks": 42, "args": ["exec", "--ephemeral"]})
        self.f.parents[pid] = [7182, 6275]
        if home is not None:
            self.f.env_codex_homes[pid] = home

    def view(self):
        return agents.view(self.store, self.f.t)

    def collect(self):
        agents.collect(self.store, self.f.deps())
        return self.view()

    def test_nested_subagents_form_a_chain(self):
        self.store = {}
        self.session("busy")
        self.chain_sub("a1")
        self.chain_sub("a2", parent="a1")
        self.chain_sub("a3", parent="a2")
        agents.collect(self.store, self.f.deps())
        run = self.store["running"]
        self.assertEqual(run["claude-sub:a1"]["parent"], "claude:S1")
        self.assertEqual(run["claude-sub:a2"]["parent"], "claude-sub:a1")
        self.assertEqual(run["claude-sub:a3"]["parent"], "claude-sub:a2")

    def test_stopped_chain_ends_with_its_starter(self):
        """Stopping level 1 stops levels 2 and 3, which never write `finished`: they must not run forever."""
        self.store = {}
        self.session("busy")
        self.chain_sub("a1", finished=True)
        self.chain_sub("a2", parent="a1", quiet=agents.ORPHAN_QUIET + 10)
        self.chain_sub("a3", parent="a2", quiet=agents.ORPHAN_QUIET + 10)
        v = self.collect()
        self.assertNotIn("claude-sub:a2", self.store["running"])
        self.assertNotIn("claude-sub:a3", self.store["running"])
        self.assertEqual(v["running_count"], 1)   # only the busy session itself

    def test_running_agent_skips_ended_starters_up_to_a_running_one(self):
        """Levels 1 and 2 hand off and end; level 3 still runs: it hangs under the session, not loose."""
        self.store = {}
        self.session("busy")
        self.chain_sub("h1", finished=True)
        self.chain_sub("h2", parent="h1", finished=True)
        self.chain_sub("h3", parent="h2")
        self.chain_sub("h4", parent="h3")
        agents.collect(self.store, self.f.deps())
        run = self.store["running"]
        self.assertEqual(run["claude-sub:h3"]["parent"], "claude:S1")
        self.assertEqual(run["claude-sub:h4"]["parent"], "claude-sub:h3")

    def test_killed_subagent_ends_at_once_from_the_session_log(self):
        """A subagent stopped by its session never writes `finished`; the session log gets a
        <task-notification> with its tool-use id and status killed."""
        self.store = {}
        self.session("busy")
        self.chain_sub("k1")
        self.f.subs["S1"][-1][1]["toolUseId"] = "toolu_K1"
        self.chain_sub("k2")
        self.f.subs["S1"][-1][1]["toolUseId"] = "toolu_K2"
        with open(self.root_t, "a") as fh:
            fh.write(json.dumps({"type": "attachment", "timestamp": "2026-11-17T15:59:50Z", "attachment": {
                "content": "<task-notification>\n<task-id>x</task-id>\n<tool-use-id>toolu_K1</tool-use-id>\n"
                           "<status>killed</status>\n</task-notification>"}}) + "\n")
        agents.collect(self.store, self.f.deps())
        self.assertNotIn("claude-sub:k1", self.store["running"])
        self.assertEqual(self.store["running"]["claude-sub:k2"]["status"], "running")

    def test_child_still_writing_keeps_running_after_its_starter_ended(self):
        self.store = {}
        self.session("busy")
        self.chain_sub("a1", finished=True)
        self.chain_sub("a2", parent="a1", quiet=10)
        agents.collect(self.store, self.f.deps())
        self.assertEqual(self.store["running"]["claude-sub:a2"]["status"], "running")

    def test_codex_multi_agent_subagents_hang_under_their_thread(self):
        self.store = {}
        self.session("busy")
        main = self.codex(9100)
        meta = lambda tid, parent, path: {"timestamp": "2026-11-17T15:59:35Z", "type": "session_meta",
                                          "payload": {"id": tid, "timestamp": "2026-11-17T15:59:35Z", "cwd": "/w",
                                                      "parent_thread_id": parent, "agent_path": path,
                                                      "agent_nickname": "Bohr"}}
        with open(main) as fh:
            lines = fh.read().splitlines()
        first = json.loads(lines[0])
        first["payload"]["id"] = "T0"
        with open(main, "w") as fh:
            fh.write("\n".join([json.dumps(first)] + lines[1:]) + "\n")
        c1 = self.file("rollout-c1.jsonl", jl(meta("T1", "T0", "/root/qml")))
        c2 = self.file("rollout-c2.jsonl", jl(meta("T2", "T1", "/root/qml/deep")))
        self.f.rollouts[9100] = [c1, main, c2]          # the main log need not be listed first
        agents.collect(self.store, self.f.deps())
        run = self.store["running"]
        w = next(n for n in run.values() if n["id"].startswith("codex:"))
        self.assertEqual(w["rollout"], main)
        self.assertEqual((run["codex-sub:T1"]["parent"], run["codex-sub:T1"]["name"]), (w["id"], "qml"))
        self.assertEqual(run["codex-sub:T2"]["parent"], "codex-sub:T1")
        self.assertEqual(run["codex-sub:T1"]["kind"], "codex")

    def codex_threads(self):
        meta = lambda tid, parent: {"timestamp": "2026-11-17T15:59:35Z", "type": "session_meta",
                                    "payload": {"id": tid, "timestamp": "2026-11-17T15:59:35Z", "cwd": "/w",
                                                "parent_thread_id": parent}}
        tokens = lambda n: {"timestamp": "2026-11-17T15:59:40Z", "type": "event_msg", "payload": {
            "type": "token_count", "info": {"total_token_usage": {"input_tokens": n, "output_tokens": 0}}}}
        self.store = {}
        self.f.workers = [{"pid": 9200, "ppid": 1, "start_ticks": 7, "args": ["exec", "x"]}]
        return (self.file("rollout-main.jsonl", jl(meta("T0", None), tokens(140))),
                self.file("rollout-child.jsonl", jl(meta("T1", "T0"), tokens(18))),
                self.file("rollout-deep.jsonl", jl(meta("T2", "T1"), tokens(5))))

    def test_a_finished_codex_subagent_is_done_until_it_starts_again(self):
        main, child, deep = self.codex_threads()
        self.f.rollouts[9200] = [main, child, deep]
        event = lambda kind: jl({"timestamp": "2026-11-17T15:59:50Z", "type": "event_msg", "payload": {"type": kind}})
        seen = []
        for kind in ("task_started", "task_complete", "task_started"):
            self.file("rollout-child.jsonl", event(kind))
            agents.collect(self.store, self.f.deps())
            seen.append(sorted(k for k in self.store["running"] if k.startswith("codex-sub:")))
            if kind == "task_complete":
                self.assertIn("codex-sub:T1", [d["id"] for d in self.store["done"]])
                self.assertEqual(self.store["running"]["codex-sub:T2"]["parent"], "codex:9200@7")
        self.assertEqual(seen, [["codex-sub:T1", "codex-sub:T2"], ["codex-sub:T2"], ["codex-sub:T1", "codex-sub:T2"]])
        self.assertNotIn("codex-sub:T1", [d["id"] for d in self.store["done"]])

    def test_a_subagents_log_seen_first_is_not_taken_for_the_workers(self):
        main, child, _ = self.codex_threads()
        self.f.rollouts[9200] = [child]
        agents.collect(self.store, self.f.deps())
        self.f.rollouts[9200] = [child, main]
        agents.collect(self.store, self.f.deps())
        run = self.store["running"]
        self.assertEqual((run["codex:9200@7"]["rollout"], run["codex:9200@7"]["tokens"]), (main, 140))
        self.assertEqual((run["codex-sub:T1"]["parent"], run["codex-sub:T1"]["tokens"]), ("codex:9200@7", 18))

    def test_a_subagents_log_taken_while_still_empty_is_given_back(self):
        main, child, _ = self.codex_threads()
        with open(child) as fh:
            text = fh.read()
        open(child, "w").close()
        self.f.rollouts[9200] = [child]
        agents.collect(self.store, self.f.deps())
        self.file("rollout-child.jsonl", text)
        self.f.rollouts[9200] = [child, main]
        agents.collect(self.store, self.f.deps())
        run = self.store["running"]
        self.assertEqual((run["codex:9200@7"]["rollout"], run["codex:9200@7"]["tokens"]), (main, 140))
        self.assertIn("codex-sub:T1", run)

    def test_a_subagents_last_tokens_and_later_ends_count(self):
        main, child, _ = self.codex_threads()
        self.f.rollouts[9200] = [main, child]
        agents.collect(self.store, self.f.deps())
        end = lambda ts, n: jl({"timestamp": ts, "type": "event_msg", "payload": {"type": "token_count", "info": {
            "total_token_usage": {"input_tokens": n, "output_tokens": 0}}}},
            {"timestamp": ts, "type": "event_msg", "payload": {"type": "task_complete"}})
        done = lambda: next((d["tokens"], d["finished_at"]) for d in self.store["done"] if d["id"] == "codex-sub:T1")
        self.file("rollout-child.jsonl", end("2026-11-17T15:59:50Z", 50))
        self.f.rollouts[9200] = [main]          # closed before the next round
        agents.collect(self.store, self.f.deps())
        self.assertEqual(done(), (50, agents.parse_iso("2026-11-17T15:59:50Z")))
        self.file("rollout-child.jsonl", end("2026-11-17T15:59:55Z", 70))
        self.f.rollouts[9200] = [main, child]
        agents.collect(self.store, self.f.deps())
        self.assertEqual(done(), (70, agents.parse_iso("2026-11-17T15:59:55Z")))

    def test_a_session_closed_before_its_log_was_found_keeps_its_tokens(self):
        self.store = {}
        self.session("busy")
        log = self.f.transcripts.pop("S1")
        agents.collect(self.store, self.f.deps())
        self.f.transcripts["S1"] = log
        self.f.sessions = []
        for _ in range(agents.MISSING_ROUNDS):
            agents.collect(self.store, self.f.deps())
        self.assertEqual(self.store["done"][-1]["tokens"], 220)

    def test_the_last_reply_of_a_closed_session_counts(self):
        self.store = {}
        self.session("busy")
        agents.collect(self.store, self.f.deps())
        self.file("root.jsonl", jl(assistant("r3", "claude-opus-5-5", 40, 0, 30, ts="2026-11-17T15:59:50Z")))
        self.f.sessions = []
        for _ in range(agents.MISSING_ROUNDS):
            agents.collect(self.store, self.f.deps())
        turn = self.store["done"][-1]
        self.assertEqual((turn["tokens"], turn["finished_at"]), (290, agents.parse_iso("2026-11-17T15:59:50Z")))

    def test_workers_share_one_reading_of_the_process_table(self):
        with patch.object(agents.os, "listdir", side_effect=lambda p: ["10", "11", "12"] if p == "/proc" else []) as listing, \
                patch.object(agents, "_proc_stat", side_effect=lambda pid: (pid - 10, 0)) as stat:
            deps = agents.Deps()
            for pid in (0, 1, 2):
                deps.rollouts_of(pid)
        self.assertEqual((stat.call_count, sum(c.args[0] == "/proc" for c in listing.call_args_list)), (3, 1))

    def test_subagent_model_from_meta_before_its_log_names_it(self):
        self.assertEqual(agents.model_label("sonnet"), "Sonnet")

    def test_orphaned_claude_worker_hangs_under_its_starter_by_env(self):
        """The launcher exited and the worker was handed to another process: the session id in its
        environment still ties it to the session that started it, as for Codex workers."""
        self.store = {}
        self.session("busy")
        self.f.sessions.append({"pid": 8800, "sid": "W1", "status": "busy", "name": "w", "kind": "interactive",
                                "entrypoint": "sdk-cli", "cwd": "/p", "status_since": NOW - 60, "started": NOW - 60})
        self.f.transcripts["W1"] = self.root_t
        self.f.parents[8800] = [1]              # handed to init: no agent among its ancestors
        self.f.env_sids[8800] = "S1"
        agents.collect(self.store, self.f.deps())
        self.assertEqual(self.store["running"]["claude:W1"]["parent"], "claude:S1")

    def test_session_shows_its_model_flag_until_the_log_names_one(self):
        self.store = {}
        self.f.sessions = [{"pid": 8801, "sid": "W2", "status": "busy", "name": "w", "kind": "interactive",
                            "entrypoint": "sdk-cli", "args": ["claude", "-p", "x", "--model", "haiku"],
                            "cwd": "/p", "status_since": NOW - 5, "started": NOW - 5}]
        self.f.transcripts["W2"] = self.file("empty.jsonl", "")
        agents.collect(self.store, self.f.deps())
        self.assertEqual(self.store["running"]["claude:W2"]["model"], "haiku")
        self.assertEqual(agents.model_label("haiku"), "Haiku")

    def test_idle_session_alone_is_hidden(self):
        self.store = {}
        self.session("idle")
        v = self.collect()
        self.assertEqual((v["running_count"], v["tree"]), (0, []))

    def test_busy_session_shown_with_model_effort_tokens(self):
        self.store = {}
        self.session("busy")
        v = self.collect()
        root = v["tree"][0]
        # Session total 10,220; the turn started at 15:50 → only this turn's 200 + 20 from the interjection
        self.assertEqual((root["model_label"], root["status"], root["tokens"]), ("Opus 5.5", "running", 220))
        # A running agent's duration is not in the state (the panel counts from the start); start = start of the turn
        self.assertEqual((root["duration_seconds"], root["started_at"]), (None, agents.iso(NOW - 600)))
        self.assertEqual(root["name"], "kotabar · Selam geldim")
        with open(self.root_t, "a") as fh:      # /rename: the given name replaces the automatic title
            fh.write(jl({"type": "custom-title", "customTitle": "Panel işi", "sessionId": "S1"}))
        self.assertEqual(self.collect()["tree"][0]["name"], "kotabar · Panel işi")
        self.f.sessions[0]["name"] = "Panel işi"   # Claude Code renames the session too: shown once
        self.assertEqual(self.collect()["tree"][0]["name"], "Panel işi")

    def test_orchestration_tree_and_finish_flow(self):
        self.store = {}
        self.session("idle")                    # main session idle but with work running under it
        self.sub("A1", None)
        self.codex(9001)
        v = self.collect()
        self.assertEqual(v["running_count"], 2)
        root = v["tree"][0]
        self.assertEqual(root["kind"], "claude")
        kids = {c["kind"]: c for c in root["children"]}
        self.assertEqual(kids["codex"]["model_label"], "GPT-6.1 Sol")
        self.assertEqual(kids["codex"]["effort"], "high")
        self.assertEqual(kids["codex"]["name"], "rapor-ui")
        self.assertEqual(kids["codex"]["tokens"], 450)
        self.assertEqual(kids["claude-sub"]["model_label"], "Haiku 5.5")
        self.assertEqual(kids["claude-sub"]["name"], "README özeti")

        # Codex finished (process gone), subagent finished
        self.f.workers = []
        self.sub("A1", True)
        self.f.t += 5
        v = self.collect()
        self.assertEqual(v["tree"], [])          # main session idle, no running children → hidden
        self.assertEqual({d["kind"] for d in v["fresh_done"]}, {"codex", "claude-sub"})
        done_codex = [d for d in v["fresh_done"] if d["kind"] == "codex"][0]
        self.assertEqual((done_codex["status"], done_codex["tokens"]), ("done", 450))

        # Panel opened and closed → finished ones are removed from the list
        agents.mark_seen(self.f.t + 1)
        self.f.t += 2
        v = self.view()
        self.assertEqual(v["fresh_done"], [])
        self.assertNotIn("recent_done", v)

    def test_invalid_seen_file_keeps_running_and_finished_agents_visible(self):
        running = agents._node("claude", "claude:S1", started_at=NOW - 10)
        finished = agents._node("codex", "codex:9001@42", status="done", finished_at=NOW)
        self.store = {"running": {running["id"]: running}, "done": [finished]}
        agents.mark_seen(NOW)
        for value in ([1], {"seen_at": "invalid"}, {"seen_at": float("nan")}):
            with self.subTest(seen=value):
                with open(agents.seen_path(), "w") as fh:
                    json.dump(value, fh)
                view = self.view()
                self.assertEqual(view["running_count"], 1)
                self.assertEqual([n["id"] for n in view["tree"]], [running["id"]])
                self.assertEqual([n["id"] for n in view["fresh_done"]], [finished["id"]])

    def test_codex_without_claude_parent_is_root(self):
        self.store = {}
        self.codex(9002, parent_sid=None)
        v = self.collect()
        self.assertEqual([n["kind"] for n in v["tree"]], ["codex"])

    def test_stalled_subagent_counts_as_done(self):
        self.store = {}
        self.session("idle")
        self.sub("A2", None)
        t = self.f.subs["S1"][0][2]
        self.f.mtimes[t] = NOW - agents.SUBAGENT_STALE - 5
        v = self.collect()
        self.assertEqual(v["running_count"], 0)

    def test_orphaned_codex_found_via_env_fallback(self):
        self.store = {}
        self.session("busy")
        self.codex(9003, parent_sid=None)
        self.f.parents[9003] = [1]                  # tree broken (via nohup / &)
        self.f.env_sids[9003] = "S1"
        v = self.collect()
        self.assertEqual([c["kind"] for c in v["tree"][0]["children"]], ["codex"])

    def test_env_session_reads_only_its_key(self):
        p = self.file("environ", "")
        with open(p, "wb") as fh:
            fh.write(b"A=1\0SECRET_TOKEN=" + b"x" * 10000 + b"\0CLAUDE_CODE_SESSION_ID=abc\0Z=2\0")
        import builtins
        orig = builtins.open
        builtins.open = lambda path, *a, **k: orig(p if path == "/proc/1234/environ" else path, *a, **k)
        try:
            self.assertEqual(agents._env_session(1234), "abc")
        finally:
            builtins.open = orig

    def test_env_codex_home_reads_only_its_key(self):
        home = os.fsencode(self.codex_home)
        first = b"OTHER=" + b"x" * (4096 - len(b"OTHER="))
        second = b"CODEX_HOME=/inside-other-value\0"
        suffix = b"\0CODEX"
        second += b"A=" + b"x" * (4096 - len(second) - len(b"A=") - len(suffix)) + suffix
        data = first + second + b"_HOME=" + home + b"\0CLAUDE_CODE_SESSION_ID=abc\0"
        with patch("builtins.open", return_value=io.BytesIO(data)) as open_proc:
            self.assertEqual(agents._env_codex_home(1234), self.codex_home)
        open_proc.assert_called_once_with("/proc/1234/environ", "rb")

    def test_silent_subagent_keeps_running_while_session_busy(self):
        # A subagent waiting on a long command writes nothing; not done while the main session runs
        self.store = {}
        self.session("busy")
        self.sub("A3", None)
        self.f.mtimes[self.f.subs["S1"][0][2]] = NOW - agents.SUBAGENT_STALE - 600
        v = self.collect()
        self.assertEqual(v["running_count"], 2)
        self.assertEqual(v["fresh_done"], [])

    def test_unreadable_meta_for_one_round_is_not_finish(self):
        self.store = {}
        self.session("idle")
        self.sub("A4", None)
        self.collect()
        aid, meta, t, m = self.f.subs["S1"][0]
        self.f.subs["S1"] = [(aid, None, t, m)]       # meta is being written at that moment
        self.f.t += 2
        v = self.collect()
        self.assertEqual((v["running_count"], v["fresh_done"]), (1, []))

    def test_session_missing_one_round_then_back(self):
        self.store = {}
        self.session("idle")
        self.sub("A5", None)
        self.collect()
        sessions, self.f.sessions = self.f.sessions, []   # session file unreadable for one round
        self.f.t += 2
        v = self.collect()
        self.assertEqual(v["fresh_done"], [])
        self.f.sessions = sessions
        self.f.t += 2
        v = self.collect()
        self.assertEqual((v["running_count"], v["fresh_done"]), (1, []))
        self.assertEqual(self.store["missing"], {})
        # When it is really gone it ends in two rounds
        self.f.sessions = []
        self.f.t += 2
        self.collect()
        self.f.t += 2
        v = self.collect()
        self.assertEqual([d["id"] for d in v["fresh_done"]], ["claude-sub:A5"])

    def test_reappearing_agent_leaves_done(self):
        self.store = {"done": [{"id": "claude-sub:A6", "kind": "claude-sub", "status": "done",
                                "finished_at": NOW - 10, "started_at": NOW - 100}]}
        self.session("idle")
        self.sub("A6", None)
        v = self.collect()
        self.assertEqual(v["fresh_done"], [])
        self.assertEqual(v["running_count"], 1)

    def test_finished_turn_drops_to_done_and_turns_do_not_merge(self):
        self.store = {}
        self.session("busy")
        self.collect()
        self.session("idle")
        self.f.sessions[0]["status_since"] = NOW + 30
        self.f.t += 32
        v = self.collect()
        self.assertEqual(v["tree"], [])
        turn = v["fresh_done"][0]
        self.assertEqual((turn["kind"], turn["model_label"], turn["tokens"], turn["duration_seconds"]),
                         ("claude", "Opus 5.5", 220, 630))
        # Second turn: new prompt + reply, separate row
        with open(self.root_t, "a") as fh:
            fh.write(jl({"type": "user", "timestamp": "2026-11-17T16:01:00Z", "message": {"role": "user", "content": "yeni"}},
                        assistant("r3", "claude-opus-5-5", 7, 0, 3, ts="2026-11-17T16:01:05Z")))
        self.session("busy")
        self.f.sessions[0]["status_since"] = NOW + 60
        self.f.t = NOW + 62
        self.collect()
        self.session("idle")
        self.f.sessions[0]["status_since"] = NOW + 70
        self.f.t = NOW + 72
        v = self.collect()
        self.assertEqual([d["tokens"] for d in v["fresh_done"]], [10, 220])   # newest on top

    def turn(self, status, since, t):
        self.session(status)
        self.f.sessions[0]["status_since"] = since
        self.f.t = t
        return self.collect()

    def append(self, *objs):
        with open(self.root_t, "a") as fh:
            fh.write(jl(*objs))

    def test_command_turn_without_model_call_is_not_listed(self):
        # Commands like /effort or /model make the session "running" for a few seconds; no model is called
        self.store = {}
        self.turn("idle", NOW - 60, NOW)
        self.append({"type": "user", "timestamp": "2026-11-17T16:00:10Z",
                     "message": {"role": "user", "content": "<command-name>/effort</command-name>"}})
        v = self.turn("busy", NOW + 10, NOW + 11)
        self.assertEqual((v["running_count"], v["tree"]), (0, []))
        v = self.turn("idle", NOW + 14, NOW + 15)
        self.assertEqual(v["fresh_done"], [])

    def test_model_picker_does_not_reuse_previous_turn(self):
        # Real transcript: the picker records its local rows only when it closes.
        with open(os.path.join(HERE, "fixtures", "claude", "model_picker.jsonl")) as fh:
            rows = [json.loads(line) for line in fh]
        self.root_t = self.file("picker.jsonl", jl(*rows[:3]))
        self.f.transcripts["S1"] = self.root_t
        self.store = {}
        start = agents.parse_iso(rows[0]["timestamp"])
        end = agents.parse_iso(rows[3]["timestamp"])
        v = self.turn("busy", start, end)
        self.assertEqual(v["tree"][0]["tokens"], 261)
        self.append(rows[3])
        picker_start = agents.parse_iso("2026-12-20T00:05:35Z")
        v = self.turn("waiting", picker_start, picker_start + 35)
        self.assertEqual((v["running_count"], v["tree"]), (0, []))
        self.assertEqual([(d["tokens"], d["finished_at"]) for d in v["fresh_done"]],
                         [(261, agents.iso(end))])
        # A collector started while the picker is open has the same evidence.
        self.store = {}
        agents.reset()
        v = self.turn("waiting", picker_start, picker_start + 35)
        self.assertEqual((v["running_count"], v["tree"], v["fresh_done"]), (0, [], []))
        # A ghost row left in the persisted store by the old collector must not become a finished turn.
        self.store["running"]["claude:S1"].update(status="waiting", started_at=picker_start, tokens=261)
        v = self.turn("waiting", picker_start, picker_start + 36)
        self.assertEqual((v["running_count"], v["tree"], v["fresh_done"]), (0, [], []))
        self.append(*rows[4:7])
        after_picker = agents.parse_iso(rows[6]["timestamp"])
        v = self.turn("busy", after_picker, after_picker + 1)
        self.assertEqual((v["running_count"], v["tree"]), (0, []))
        info = agents.scan_claude_transcript(self.root_t, {})
        self.assertEqual((len(info["prompts"]), info["tokens"]), (1, 261))
        self.append(rows[7])
        next_start = agents.parse_iso(rows[7]["timestamp"])
        v = self.turn("busy", next_start, next_start + 1)
        self.assertEqual((v["running_count"], v["tree"][0]["tokens"]), (1, 0))
        self.append(*rows[8:11])
        v = self.turn("waiting", next_start + 5, next_start + 6)
        self.assertEqual((v["tree"][0]["model_label"], v["tree"][0]["tokens"]), ("Haiku 4.5", 54955))
        self.append(rows[11])
        v = self.turn("idle", next_start + 7, next_start + 8)
        self.assertEqual([d["tokens"] for d in v["fresh_done"]], [54955])

    def test_scheduled_meta_prompt_starts_real_turn(self):
        self.store = {}
        self.append({"type": "system", "subtype": "turn_duration", "timestamp": "2026-11-17T16:00:00Z"},
                    {"type": "user", "isMeta": True, "rowSource": "recorded",
                     "turnOrigin": "scheduled", "turnPosition": {"promptIndex": 4, "turnIndex": 4},
                     "timestamp": "2026-11-17T16:01:00Z", "message": {"role": "user", "content": "x"}})
        v = self.turn("busy", NOW + 60, NOW + 61)
        self.assertEqual((v["running_count"], v["tree"][0]["tokens"]), (1, 0))

    def test_waiting_after_missed_picker_starts_new_turn(self):
        with open(os.path.join(HERE, "fixtures", "claude", "model_picker.jsonl")) as fh:
            rows = [json.loads(line) for line in fh]
        self.root_t = self.file("picker.jsonl", jl(*rows[:3]))
        self.f.transcripts["S1"] = self.root_t
        self.store = {}
        start = agents.parse_iso(rows[0]["timestamp"])
        self.turn("waiting", start, start + 2)
        self.append(*rows[3:8])
        next_start = agents.parse_iso(rows[7]["timestamp"])
        v = self.turn("busy", next_start, next_start + 1)
        self.assertEqual((v["tree"][0]["tokens"], v["tree"][0]["started_at"]), (0, agents.iso(next_start)))
        self.assertEqual([d["tokens"] for d in v["fresh_done"]], [261])

    def test_missed_idle_keeps_the_finished_turns_own_model(self):
        # The next turn has already named its model when the missed idle is noticed.
        with open(os.path.join(HERE, "fixtures", "claude", "model_picker.jsonl")) as fh:
            rows = [json.loads(line) for line in fh]
        self.root_t = self.file("picker.jsonl", jl(*rows[:3]))
        self.f.transcripts["S1"] = self.root_t
        self.store = {}
        start = agents.parse_iso(rows[0]["timestamp"])
        v = self.turn("waiting", start, start + 2)
        first_model = v["tree"][0]["model_label"]
        self.assertNotEqual(first_model, "Haiku 4.5")
        self.append(*rows[3:11])
        next_start = agents.parse_iso(rows[7]["timestamp"])
        v = self.turn("busy", next_start, next_start + 6)
        self.assertEqual(v["tree"][0]["model_label"], "Haiku 4.5")
        self.assertEqual([(d["tokens"], d["model_label"]) for d in v["fresh_done"]], [(261, first_model)])

    def test_turn_closed_while_session_still_says_busy_keeps_its_duration(self):
        # The transcript logs the turn's end before the session file leaves "busy": the finished row
        # ends at the logged end, not at the busy moment it started from.
        with open(os.path.join(HERE, "fixtures", "claude", "model_picker.jsonl")) as fh:
            rows = [json.loads(line) for line in fh]
        self.root_t = self.file("picker.jsonl", jl(*rows[:3]))
        self.f.transcripts["S1"] = self.root_t
        self.store = {}
        start = agents.parse_iso(rows[0]["timestamp"])
        end = agents.parse_iso(rows[3]["timestamp"])
        self.turn("busy", start, start + 1)
        self.append(rows[3])
        v = self.turn("busy", start, end + 1)
        self.assertEqual([(d["tokens"], d["finished_at"]) for d in v["fresh_done"]], [(261, agents.iso(end))])
        self.assertGreater(v["fresh_done"][0]["duration_seconds"], 0)

    def test_local_system_command_does_not_finish_as_agent(self):
        self.store = {}
        self.root_t = self.file("local.jsonl", "")
        self.f.transcripts["S1"] = self.root_t
        v = self.turn("waiting", NOW, NOW + 1)
        self.assertEqual((v["running_count"], v["tree"], v["fresh_done"]), (0, [], []))
        self.append({"type": "system", "subtype": "local_command", "isMeta": False,
                     "timestamp": "2026-11-17T16:00:02Z", "content": "<local-command-stdout></local-command-stdout>"})
        v = self.turn("waiting", NOW, NOW + 3)
        self.assertEqual((v["running_count"], v["tree"], v["fresh_done"]), (0, [], []))

    def test_waiting_keeps_turn_start(self):
        # Awaiting approval resets the "started working" time; the turn is still counted from when it first started
        self.store = {}
        self.turn("busy", NOW - 600, NOW)
        self.turn("waiting", NOW + 20, NOW + 21)
        v = self.turn("busy", NOW + 40, NOW + 41)
        self.assertEqual(v["tree"][0]["started_at"], agents.iso(NOW - 600))
        self.append(assistant("r9", "claude-opus-5-5", 1, 0, 9, ts="2026-11-17T16:00:45Z"))
        v = self.turn("idle", NOW + 50, NOW + 51)
        self.assertEqual((v["fresh_done"][0]["duration_seconds"], v["fresh_done"][0]["tokens"]), (650, 230))

    def test_missed_idle_between_turns_splits_them(self):
        # If a turn ends and a new one starts within 2 s the idle moment is not seen; the new prompt splits the two turns
        self.store = {}
        self.turn("busy", NOW - 600, NOW)
        self.append({"type": "user", "timestamp": "2026-11-17T16:01:00Z", "message": {"role": "user", "content": "yeni"}},
                    assistant("r8", "claude-opus-5-5", 2, 0, 3, ts="2026-11-17T16:01:05Z"))
        v = self.turn("busy", NOW + 60, NOW + 66)
        self.assertEqual(v["tree"][0]["started_at"], agents.iso(NOW + 60))
        self.assertEqual(v["tree"][0]["tokens"], 5)
        self.assertEqual([(d["duration_seconds"], d["tokens"]) for d in v["fresh_done"]], [(660, 220)])

    def test_interjection_is_not_a_new_turn(self):
        # A message typed during the turn (15:55) and a missed short approval wait: the turn is not split
        self.store = {}
        self.turn("busy", NOW - 600, NOW)
        v = self.turn("busy", NOW + 40, NOW + 41)
        self.assertEqual(v["tree"][0]["started_at"], agents.iso(NOW - 600))
        self.assertEqual(v["fresh_done"], [])

    def test_session_closed_mid_turn_is_recorded(self):
        self.store = {}
        self.turn("busy", NOW - 600, NOW)
        self.f.sessions = []                                  # terminal closed while running
        self.f.t = NOW + 2
        self.assertEqual(self.collect()["fresh_done"], [])    # single round: may be a read error
        self.f.t = NOW + 4
        v = self.collect()
        turn = v["fresh_done"][0]
        # End: the last reply in the log (15:55:05), not now
        self.assertEqual((turn["tokens"], turn["finished_at"]), (220, agents.iso(NOW - 295)))

    def test_reappearing_session_removes_provisional_finished_turn(self):
        self.store = {}
        self.turn("busy", NOW - 600, NOW)
        self.f.sessions = []
        self.f.t = NOW + 2
        self.collect()
        self.f.t = NOW + 4
        provisional = self.collect()["fresh_done"][0]
        v = self.turn("busy", NOW - 600, NOW + 6)
        self.assertEqual(v["tree"][0]["active_turn_id"], provisional["id"])
        self.assertEqual(v["fresh_done"], [])
        self.assertEqual(self.store["done"], [])
        v = self.turn("idle", NOW + 8, NOW + 8)
        self.assertEqual([d["id"] for d in v["fresh_done"]], [provisional["id"]])

    def test_view_filters_duplicate_and_running_finished_records(self):
        running = agents._node("claude", "claude:S1", started_at=NOW - 60)
        turn = agents._node("claude", f"claude-turn:S1:{int(NOW - 60)}",
                            status="done", finished_at=NOW - 10)
        previous = agents._node("claude", f"claude-turn:S1:{int(NOW - 120)}",
                                status="done", finished_at=NOW - 70)
        newer = dict(previous, finished_at=NOW - 65)
        self.store = {"running": {running["id"]: running}, "done": [newer, turn, previous]}
        self.assertEqual([(d["id"], d["finished_at"]) for d in self.view()["fresh_done"]],
                         [(previous["id"], agents.iso(NOW - 65))])

    def test_read_caches_are_not_persisted(self):
        self.store = {"transcripts": {"/eski": {"offset": 1}}, "rollouts": {}}
        self.session("busy")
        self.sub("A7", None)
        self.codex(9004)
        self.collect()
        self.assertFalse({"transcripts", "rollouts"} & set(self.store))
        self.assertLess(len(json.dumps(self.store)), 3000)

    def test_only_newest_three_done_shown(self):
        self.store = {"done": [{"id": f"codex:{i}", "kind": "codex", "status": "done",
                                "finished_at": NOW - 100 + i, "started_at": NOW - 200} for i in range(6)]}
        self.assertEqual([d["id"] for d in self.view()["fresh_done"]], ["codex:5", "codex:4", "codex:3"])

    def test_turn_tokens_unknown_without_prompt_mark(self):
        self.assertIsNone(agents.turn_tokens({"tokens": 999}, NOW))
        self.assertEqual(agents.turn_tokens({"tokens": 999, "prompts": [[NOW - 50, 900], [NOW + 60, 950]]}, NOW), 99)

    def test_old_cache_format_is_rescanned(self):
        c = {"offset": os.path.getsize(self.root_t), "tokens": 1}      # old format, no prompt markers
        agents.scan_claude_transcript(self.root_t, c)
        self.assertEqual((c["v"], c["tokens"], len(c["prompts"])), (agents.TRANSCRIPT_CACHE_V, 10220, 3))

    def test_old_done_from_previous_days_hidden(self):
        self.store = {"done": [{"id": "codex:x", "kind": "codex", "status": "done",
                                "finished_at": NOW - 3 * 86400, "started_at": NOW - 3 * 86400 - 60}]}
        v = self.view()
        self.assertEqual(v["fresh_done"], [])
        self.assertNotIn("recent_done", v)

    def test_idle_scans_rarely_running_scans_every_round(self):
        self.store = {}
        self.session("idle")
        self.collect()
        self.assertEqual(agents.due(self.store, NOW + 2), (False, False))
        self.assertEqual(agents.due(self.store, NOW + agents.IDLE_SCAN), (True, False))
        self.session("busy")
        self.collect()
        self.assertEqual(agents.due(self.store, NOW + 2), (True, False))

    def test_codex_worker_alone_keeps_scanning(self):
        self.store = {}
        self.codex(9001, parent_sid=None)
        self.collect()
        self.assertEqual(agents.due(self.store, NOW + 2), (True, False))

    # ---- Claude worker sessions (e.g. an orchestration worker started with `claude -p`)

    def worker(self, status, entrypoint="sdk-cli", kind="interactive", ancestors=(8099, 7182)):
        """W1 (pid 8100), started by S1's Bash tool: shell 8099 → claude 7182. Its session file looks
        like the one measured live 2026-12-12: kind "interactive", entrypoint "sdk-cli"."""
        rec = {"pid": 8100, "sid": "W1", "status": status, "name": "kotabar-00", "kind": kind,
               "cwd": "/p", "status_since": NOW - 60, "started": NOW - 60, "account": "claude-alt"}
        if entrypoint is not None:
            rec["entrypoint"] = entrypoint
        self.f.sessions = [s for s in self.f.sessions if s["sid"] != "W1"] + [rec]
        self.f.parents[8100] = list(ancestors)
        self.f.transcripts["W1"] = self.file("worker.jsonl", "" if "W1" in self.f.transcripts else jl(
            {"type": "user", "timestamp": "2026-11-17T15:58:00Z", "message": {"role": "user", "content": "brief"}},
            assistant("w1", "claude-sonnet-5-5", 30, 0, 40, ts="2026-11-17T15:59:30Z")))

    def test_claude_worker_hangs_under_manager(self):
        self.store = {}
        self.session("idle")             # the manager waits on the launcher (its Bash tool)
        self.worker("busy")
        v = self.collect()
        self.assertEqual([n["id"] for n in v["tree"]], ["claude:S1"])
        kids = v["tree"][0]["children"]
        self.assertEqual([(c["id"], c["kind"], c["parent"]) for c in kids], [("claude:W1", "claude", "claude:S1")])
        self.assertEqual((kids[0]["model_label"], kids[0]["account"]), ("Sonnet 5.5", "claude-alt"))
        self.assertEqual(v["running_count"], 1)
        self.session("busy")
        self.worker("busy")
        v = self.collect()
        self.assertEqual([n["id"] for n in v["tree"]], ["claude:S1"])     # not a second root
        self.assertEqual(v["running_count"], 2)

    def test_interactive_session_stays_root_even_with_claude_ancestor(self):
        # Claude Code typed into a terminal inside another session's shell: its own root
        self.store = {}
        self.session("busy")
        self.worker("busy", entrypoint="cli")
        v = self.collect()
        self.assertEqual(sorted(n["id"] for n in v["tree"]), ["claude:S1", "claude:W1"])
        self.assertTrue(all(n["parent"] is None and n["children"] == [] for n in v["tree"]))
        # Older session files without an entrypoint: the kind decides
        self.worker("busy", entrypoint=None, kind="interactive")
        v = self.collect()
        self.assertEqual(sorted(n["id"] for n in v["tree"]), ["claude:S1", "claude:W1"])
        self.worker("busy", entrypoint=None, kind="sdk")
        v = self.collect()
        self.assertEqual([n["id"] for n in v["tree"]], ["claude:S1"])

    def test_idle_claude_worker_is_not_listed_under_manager(self):
        self.store = {}
        self.session("busy")
        self.worker("idle")
        v = self.collect()
        self.assertEqual([n["id"] for n in v["tree"]], ["claude:S1"])
        self.assertEqual(v["tree"][0]["children"], [])
        self.assertEqual(v["running_count"], 1)
        self.session("idle")             # an idle worker does not keep an idle manager visible
        self.worker("idle")
        self.assertEqual(self.collect()["tree"], [])

    def test_worker_without_claude_ancestor_is_root(self):
        self.store = {}
        self.session("idle")
        self.worker("busy", ancestors=(1,))
        v = self.collect()
        self.assertEqual([(n["id"], n["parent"]) for n in v["tree"]], [("claude:W1", None)])

    def test_finished_worker_turn_keeps_parent(self):
        self.store = {}
        self.session("idle")
        self.worker("busy")
        self.collect()
        self.session("idle")             # the worker exits: its session file is gone
        self.f.t = NOW + 2
        self.assertEqual(self.collect()["fresh_done"], [])   # one round may be a read error
        self.f.t = NOW + 4
        v = self.collect()
        self.assertEqual(v["tree"], [])
        turn = v["fresh_done"][0]
        self.assertEqual((turn["kind"], turn["parent"], turn["tokens"]), ("claude", "claude:S1", 70))

    # ---- review 2026-12-12 (inceleme2)

    def test_unreadable_manager_keeps_worker_parent_and_finished_turn_parent(self):
        # Finding 1: M → W; M's session file is unreadable for one scan. W stayed a second root and,
        # closing meanwhile, its finished turn got parent None.
        self.store = {}
        self.session("busy")
        self.worker("busy")
        self.collect()
        self.f.sessions = [s for s in self.f.sessions if s["sid"] == "W1"]   # M unreadable
        self.f.t = NOW + 2
        v = self.collect()
        self.assertEqual([n["id"] for n in v["tree"]], ["claude:S1"])        # W is not a root
        self.assertEqual([(c["id"], c["parent"]) for c in v["tree"][0]["children"]], [("claude:W1", "claude:S1")])
        self.f.sessions = []                                                  # W exits, M still unread
        self.f.t = NOW + 4
        self.collect()
        self.f.t = NOW + 6
        v = self.collect()
        turns = {d["id"].split(":")[1]: d for d in v["fresh_done"] if d["kind"] == "claude"}
        self.assertEqual(turns["W1"]["parent"], "claude:S1")

    def test_unreadable_idle_manager_keeps_worker_under_it_then_lets_go(self):
        # An idle manager kept only as context: one unreadable scan does not make its worker a root;
        # gone for good, the worker becomes a root
        self.store = {}
        self.session("idle")
        self.worker("busy")
        self.collect()
        self.f.sessions = [s for s in self.f.sessions if s["sid"] == "W1"]
        self.f.t = NOW + 2
        v = self.collect()
        self.assertEqual([n["id"] for n in v["tree"]], ["claude:S1"])
        self.assertEqual([c["id"] for c in v["tree"][0]["children"]], ["claude:W1"])
        self.assertEqual(v["running_count"], 1)
        self.f.t = NOW + 4
        v = self.collect()
        self.assertEqual([(n["id"], n["parent"]) for n in v["tree"]], [("claude:W1", None)])
        self.assertEqual(self.store["running"]["claude:W1"]["parent"], None)

    def worker2(self):
        """W2 (pid 8200), started by W1's Bash tool: shell 8199 → W1 8100 → shell 8099 → S1 7182."""
        self.f.sessions = [s for s in self.f.sessions if s["sid"] != "W2"] + [
            {"pid": 8200, "sid": "W2", "status": "busy", "name": "kotabar-01", "kind": "interactive",
             "entrypoint": "sdk-cli", "cwd": "/p", "status_since": NOW - 30, "started": NOW - 30}]
        self.f.parents[8200] = [8199, 8100, 8099, 7182]

    def test_unreadable_middle_manager_keeps_worker_under_it(self):
        # Review tum-is-inceleme finding 8: A → B → C; B's session file unreadable for one scan. The
        # walk up from C reached A, so C jumped to A although B was still tracked within the tolerance.
        self.store = {}
        self.session("busy")
        self.worker("busy")
        self.worker2()
        self.collect()
        self.assertEqual(self.store["running"]["claude:W2"]["parent"], "claude:W1")
        self.f.sessions = [s for s in self.f.sessions if s["sid"] != "W1"]     # B unreadable
        self.f.t = NOW + 2
        v = self.collect()
        self.assertEqual(self.store["running"]["claude:W2"]["parent"], "claude:W1")
        b = v["tree"][0]["children"]
        self.assertEqual([(c["id"], c["parent"]) for c in b], [("claude:W1", "claude:S1")])
        self.assertEqual([(c["id"], c["parent"]) for c in b[0]["children"]], [("claude:W2", "claude:W1")])
        # B back the next scan: nothing changes
        self.worker("busy")
        self.f.t = NOW + 4
        self.collect()
        self.assertEqual(self.store["running"]["claude:W2"]["parent"], "claude:W1")

    def test_middle_manager_gone_for_good_hands_worker_to_found_agent(self):
        # B unread past the tolerance: C hangs under the agent found this round (A), not a root
        self.store = {}
        self.session("busy")
        self.worker("busy")
        self.worker2()
        self.collect()
        self.f.sessions = [s for s in self.f.sessions if s["sid"] != "W1"]
        self.f.t = NOW + 2
        self.collect()
        self.f.t = NOW + 4
        v = self.collect()
        self.assertNotIn("claude:W1", self.store["running"])
        self.assertEqual(self.store["running"]["claude:W2"]["parent"], "claude:S1")
        self.assertEqual([c["id"] for c in v["tree"][0]["children"]], ["claude:W2"])

    def test_worker_not_kept_under_old_parent_outside_its_process_chain(self):
        # The old parent is unread, but its process is no longer between the worker and the agent
        # found (the tree changed): the found agent wins at once
        self.store = {}
        self.session("busy")
        self.worker("busy")
        self.worker2()
        self.collect()
        self.f.sessions = [s for s in self.f.sessions if s["sid"] != "W1"]
        self.f.parents[8200] = [8199, 7182]
        self.f.t = NOW + 2
        self.collect()
        self.assertEqual(self.store["running"]["claude:W2"]["parent"], "claude:S1")

    def test_claude_worker_hangs_under_codex_between(self):
        # Finding 5: Claude M → codex exec C → Claude worker W: W is C's child, C is M's
        self.store = {}
        self.session("busy")
        self.codex(9010)                                   # ancestors: shell 9009 → claude 7182
        self.worker("busy", ancestors=(8099, 9010, 9009, 7182))
        v = self.collect()
        self.assertEqual([n["id"] for n in v["tree"]], ["claude:S1"])
        codex = v["tree"][0]["children"]
        self.assertEqual([(c["id"], c["parent"]) for c in codex], [("codex:9010@42", "claude:S1")])
        self.assertEqual([(c["id"], c["parent"]) for c in codex[0]["children"]], [("claude:W1", "codex:9010@42")])
        self.assertEqual(v["running_count"], 3)

    def test_parent_loop_is_cut_and_matches_running_count(self):
        # Finding 6: A under B, B under A gave running_count 2 with an empty tree
        self.store = {"running": {
            "codex:A": agents._node("codex", "codex:A", parent="codex:B", started_at=NOW - 20),
            "codex:B": agents._node("codex", "codex:B", parent="codex:A", started_at=NOW - 10)}}
        v = self.view()
        shown = [n["id"] for n in agents_flatten(v["tree"])]
        self.assertEqual(sorted(shown), ["codex:A", "codex:B"])
        self.assertEqual(v["running_count"], len(shown))
        self.assertEqual([n["parent"] for n in v["tree"]], [None])

    def test_shell_status_counts_as_running(self):
        # Decision 2026-12-12: "shell" (Claude Code running a tool command) is running, not idle
        self.store = {}
        self.session("shell")
        v = self.collect()
        self.assertEqual([(n["id"], n["status"]) for n in v["tree"]], [("claude:S1", "running")])
        self.assertEqual(v["running_count"], 1)
        self.assertEqual(v["tree"][0]["tokens"], 220)

    def test_codex_account_only_from_a_followed_folder(self):
        # Finding 10: the Codex folder is the temp CODEX_HOME, never the real ~/.codex. Finding 3: a log
        # outside every followed folder has no account (the panel must not put it on one).
        self.assertTrue(agents.accounts.default_dir("codex").startswith(self.dir))
        self.store = {}
        self.codex(9020, parent_sid=None)
        self.codex(9021, parent_sid=None, folder=os.path.join("codex-home", "sessions"))
        v = self.collect()
        self.assertEqual({n["id"]: n["account"] for n in v["tree"]},
                         {"codex:9020@42": None, "codex:9021@42": "codex"})

    def test_ephemeral_codex_uses_worker_codex_home_under_manager(self):
        alternate = os.path.join(self.codex_home, "alt")
        self.file("state/kotabar/config.json", json.dumps({"accounts": [
            {"id": "codex", "provider": "codex"},
            {"id": "codex-alt", "provider": "codex", "dir": alternate},
        ]}))
        self.store = {}
        self.session("idle")
        self.ephemeral_codex(9022, alternate)
        self.ephemeral_codex(9023, os.path.join(self.codex_home, "untracked"))
        root, = self.collect()["tree"]
        self.assertEqual(root["id"], "claude:S1")
        children = root["children"]
        self.assertEqual({n["id"]: n["account"] for n in children},
                         {"codex:9022@42": "codex-alt", "codex:9023@42": None})
        self.assertTrue(all(self.store["running"][n["id"]]["rollout"] is None for n in children))

    def test_ephemeral_codex_without_env_uses_only_tracked_default_folder(self):
        self.file("state/kotabar/config.json", json.dumps({"accounts": [
            {"id": "codex-default", "provider": "codex", "dir": os.path.expanduser("~/.codex")},
        ]}))
        self.store = {}
        self.ephemeral_codex(9022)
        worker, = self.collect()["tree"]
        self.assertEqual(worker["account"], "codex-default")

    def test_ephemeral_codex_without_env_does_not_invent_account(self):
        self.file("state/kotabar/config.json", json.dumps({"accounts": [
            {"id": "claude", "provider": "claude"},
        ]}))
        self.store = {}
        self.ephemeral_codex(9022)
        worker, = self.collect()["tree"]
        self.assertIsNone(worker["account"])

    def test_codex_account_nested_folders_pick_most_specific_for_log_and_env(self):
        # The main folder holds the second account's folder and comes first in the list: a log under
        # the inner folder and a worker whose CODEX_HOME is the inner folder both belong to it.
        main = os.path.join(self.dir, "fixture", "main")
        alt = os.path.join(main, "alt")
        self.file("state/kotabar/config.json", json.dumps({"accounts": [
            {"id": "codex-main", "provider": "codex", "dir": main},
            {"id": "codex-alt", "provider": "codex", "dir": alt},
        ]}))
        self.store = {}
        self.codex(9030, parent_sid=None, folder=os.path.join("fixture", "main", "alt", "sessions"))
        self.f.env_codex_homes[9030] = alt
        self.codex(9031, parent_sid=None, folder=os.path.join("fixture", "main", "sessions"))
        self.ephemeral_codex(9032, alt)
        accounts_by_id = {n["id"]: n["account"] for n in agents_flatten(self.collect()["tree"])}
        self.assertEqual(accounts_by_id["codex:9030@42"], "codex-alt")
        self.assertEqual(accounts_by_id["codex:9031@42"], "codex-main")
        self.assertEqual(accounts_by_id["codex:9032@42"], "codex-alt")

    def test_disabled_codex_account_still_owns_workers(self):
        alternate = os.path.join(self.codex_home, "alt")
        self.file("state/kotabar/config.json", json.dumps({"accounts": [
            {"id": "codex", "provider": "codex"},
            {"id": "codex-alt", "provider": "codex", "dir": alternate, "enabled": False},
        ]}))
        self.store = {}
        self.codex(9030, parent_sid=None, folder=os.path.join("codex-home", "alt", "sessions"))
        self.ephemeral_codex(9032, alternate)
        self.assertEqual({n["id"]: n["account"] for n in self.collect()["tree"]},
                         {"codex:9030@42": "codex-alt", "codex:9032@42": "codex-alt"})

    def test_unreadable_worker_environment_assumes_no_account(self):
        self.file("state/kotabar/config.json", json.dumps({"accounts": [
            {"id": "codex-default", "provider": "codex", "dir": os.path.expanduser("~/.codex")},
        ]}))
        self.store = {}
        self.ephemeral_codex(9022)
        self.f.env_codex_homes[9022] = agents.UNREADABLE
        worker, = self.collect()["tree"]
        self.assertIsNone(worker["account"])

    def test_env_codex_home_permission_error_is_unreadable_not_absent(self):
        with patch("builtins.open", side_effect=PermissionError):
            self.assertIs(agents._env_codex_home(1234), agents.UNREADABLE)
        with patch("builtins.open", return_value=io.BytesIO(b"A=1\0B=2\0")):
            self.assertIsNone(agents._env_codex_home(1234))
        with patch("builtins.open", side_effect=PermissionError):
            self.assertIsNone(agents._env_session(1234))

    def test_ephemeral_codex_without_env_does_not_use_watchers_codex_home(self):
        self.store = {}
        self.ephemeral_codex(9022)
        worker, = self.collect()["tree"]
        self.assertIsNone(worker["account"])

    def test_session_file_change_changes_signature(self):
        cfg = os.path.join(self.dir, "claude")
        os.makedirs(os.path.join(cfg, "sessions"))
        old = os.environ.get("CLAUDE_CONFIG_DIR")
        os.environ["CLAUDE_CONFIG_DIR"] = cfg
        try:
            path = os.path.join(cfg, "sessions", "7182.json")
            with open(path, "w") as fh:
                json.dump({"status": "idle"}, fh)
            os.utime(path, (NOW, NOW))
            before = agents.signature()
            with open(path, "w") as fh:
                json.dump({"status": "busy"}, fh)
            os.utime(path, (NOW + 1, NOW + 1))
            self.assertNotEqual(agents.signature(), before)
        finally:
            if old is None:
                os.environ.pop("CLAUDE_CONFIG_DIR", None)
            else:
                os.environ["CLAUDE_CONFIG_DIR"] = old


class SessionRegistryTests(Tmp):
    def test_probe_session_and_dead_pid_excluded(self):
        # The account list comes from config.json in the state folder (accounts.configured()). Without
        # its own XDG_STATE_HOME this test read the user's real list, and a real extra account folder
        # (e.g. ~/.claude-alt) put that account's live sessions into the result. Seen 2026-12-12 with a
        # Claude worker running: ['LIVE', '<a real session id>'] != ['LIVE']. Every folder is a temp one now.
        cfg = os.path.join(self.dir, "claude")
        old = {k: os.environ.get(k) for k in ("CLAUDE_CONFIG_DIR", "XDG_CACHE_HOME", "XDG_STATE_HOME")}
        os.environ["CLAUDE_CONFIG_DIR"] = cfg
        os.environ["XDG_CACHE_HOME"] = os.path.join(self.dir, "cache")
        os.environ["XDG_STATE_HOME"] = os.path.join(self.dir, "state")
        try:
            me = os.getpid()
            with open(f"/proc/{me}/stat") as fh:
                start = fh.read().rsplit(")", 1)[1].split()[19]
            reg = os.path.join(cfg, "sessions")
            os.makedirs(reg)
            for name, rec in (("1", {"pid": me, "sessionId": "LIVE", "procStart": start, "status": "busy", "cwd": "/p"}),
                              ("2", {"pid": me, "sessionId": "PROBE", "procStart": start, "status": "busy",
                                     "cwd": agents.probe_dir()}),
                              ("3", {"pid": me, "sessionId": "REUSED", "procStart": "1", "status": "busy", "cwd": "/p"})):
                with open(os.path.join(reg, name + ".json"), "w") as fh:
                    json.dump(rec, fh)
            self.assertEqual([s["sid"] for s in agents.claude_sessions()], ["LIVE"])
        finally:
            for k, v in old.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v


class FinishedPanelTests(unittest.TestCase):
    def test_finished_rows_are_bottom_anchored(self):
        with open(os.path.join(HERE, "..", "plugin", "KotaWidget.qml"), encoding="utf-8") as fh:
            source = fh.read()
        column = source.split("id: finishedRows", 1)[1].split("id: more", 1)[0]
        self.assertIn("anchors.bottom: agc.hidden > 0 ? more.top : parent.bottom", column)
        self.assertIn("Recently finished", column)
        self.assertIn("model: agc.doneShown", column)
        self.assertIn("root.agFresh[index]", column)

    @unittest.skipUnless(shutil.which("node"), "node is not installed")
    def test_open_panel_retains_only_recent_unique_inactive_rows(self):
        with open(os.path.join(HERE, "..", "plugin", "KotaWidget.qml"), encoding="utf-8") as fh:
            source = fh.read()
        start = source.index("function syncFresh()")
        function = source[start:source.index("\n    }", start) + 6]
        script = function + """
        const freshDay = new Date(2026, 10, 17, 12).toDateString();
        const row = (id, hour, day = 17) =>
            ({id, finished_at: new Date(2026, 10, day, hour).toISOString()});
        const flatten = nodes => nodes.map(node => ({node}));
        let panelShown = true;
        let agTree = [{id: "session", active_turn_id: "resumed"}, {id: "worker"}];
        let agFresh = [row("old", 12, 16), row("resumed", 11), row("worker", 11),
                       row("seen", 8), row("older", 7), row("duplicate", 9), row("duplicate", 9)];
        let agFreshLive = [row("new", 11), row("duplicate", 10)];
        syncFresh();
        const kept = agFresh.map(n => n.id);
        panelShown = false;
        syncFresh();
        console.log(JSON.stringify([kept, agFresh.map(n => n.id)]));
        """
        result = subprocess.run(["node", "-e", script], check=True, capture_output=True, text=True)
        self.assertEqual(json.loads(result.stdout), [["new", "duplicate", "seen"], ["new", "duplicate"]])


if __name__ == "__main__":
    unittest.main()
