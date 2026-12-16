"""Many accounts (5 Codex + 3 Claude, fixtures/accounts/many.json): no value crosses accounts and one
account never holds up another. Run: python3 -m unittest discover -s tests

Fake home folder; no request can go out (expired Claude tokens, no claude/codex on PATH, closed proxy).
"""
import json
import os
import shutil
import subprocess
import sys
import threading
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import accounts  # noqa: E402
import activity  # noqa: E402
import agents  # noqa: E402
import kotabar  # noqa: E402
from test_accounts import HELPER, Home, claude_login, codex_login, write  # noqa: E402

with open(os.path.join(HERE, "fixtures", "accounts", "many.json")) as fh:
    MANY = json.load(fh)["accounts"]
CLAUDE = [a["id"] for a in MANY if a["provider"] == "claude"]
CODEX = [a["id"] for a in MANY if a["provider"] == "codex"]


class Many(Home):
    """The fixture's eight accounts, logged in, in a fake home; the in-process helper sees it too."""

    def setUp(self):
        super().setUp()
        patcher = mock.patch.dict(os.environ, self.env, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)
        for reset in (agents.reset, activity.reset, accounts._last_good.clear):
            reset()
            self.addCleanup(reset)

    def folder(self, aid):
        return os.path.join(self.root, "." + aid)

    def follow(self, items=MANY):
        write(os.path.join(self.state, "kotabar", "config.json"), {"accounts": items})

    def log_in(self):
        for i, aid in enumerate(CLAUDE):
            claude_login(self.folder(aid), uid=f"u-{i}", email=f"claude{i}@example.com",
                         profile=os.path.join(self.root, ".claude.json") if aid == "claude" else None)
        for i, aid in enumerate(CODEX):
            codex_login(self.folder(aid), email=f"codex{i}@example.com")

    def observation(self, aid=None):
        return os.path.join(self.root, f"claude-usage.{aid}.json" if aid else "claude-usage.json")

    def statusline(self, five, config_dir=None):
        now = int(time.time())
        payload = json.dumps({"rate_limits": {
            "five_hour": {"used_percentage": five, "resets_at": now + 7200},
            "seven_day": {"used_percentage": 3, "resets_at": now + 400000}}})
        env = dict(self.env, CLAUDE_CONFIG_DIR=config_dir) if config_dir else self.env
        r = self.run_cmd("statusline", env=env, stdin=payload)
        self.assertEqual(r.returncode, 0, r.stderr)

    def watch_once(self, env=None):
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch"], env=env or self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            self.assertTrue(p.stdout.readline())
        finally:
            p.terminate()
            p.communicate(timeout=5)

    def observations(self):
        return sorted(f for f in os.listdir(self.root) if f.startswith("claude-usage"))


class ValuesTest(Many):
    def test_every_account_shows_its_own_value(self):
        self.follow()
        self.log_in()
        self.watch_once()
        for i, aid in enumerate(CLAUDE):
            self.statusline(10 + i, None if aid == "claude" else self.folder(aid))
        now = time.time()
        for i, aid in enumerate(CODEX):
            write(os.path.join(self.folder(aid), "sessions", "2026", "11", "17", "rollout-x.jsonl"), json.dumps({
                "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 30)), "type": "event_msg",
                "payload": {"type": "token_count", "rate_limits": {
                    "limit_id": "codex", "plan_type": "plus",
                    "primary": {"used_percent": 50 + i, "window_minutes": 300, "resets_at": int(now + 3600)}}}}) + "\n")
        self.assertEqual(self.run_cmd("refresh").returncode, 0)
        st = json.loads(self.run_cmd("json").stdout)
        got = {p["account"]["id"]: p["windows"][0]["percent"] for p in st["providers"]}
        want = {aid: 10.0 + i for i, aid in enumerate(CLAUDE)}
        want.update({aid: 50.0 + i for i, aid in enumerate(CODEX)})
        self.assertEqual(got, want)


class StatuslineTest(Many):
    def test_unknown_folder_writes_to_no_account(self):
        self.follow()
        self.watch_once()
        self.statusline(90, os.path.join(self.root, ".claude-unfollowed"))
        self.assertEqual(self.observations(), [])

    def test_removed_accounts_status_line_does_not_reach_the_default_account(self):
        self.follow([a for a in MANY if a["id"] != "claude-b"])
        self.watch_once()
        self.statusline(12)
        self.statusline(90, self.folder("claude-b"))
        with open(self.observation()) as fh:
            self.assertEqual(json.load(fh)["five"], 12.0)
        self.assertEqual(self.observations(), ["claude-usage.json"])

    def test_default_folder_named_explicitly_and_added_account(self):
        self.follow()
        self.watch_once()
        self.statusline(21, self.folder("claude") + "/")
        self.statusline(22, self.folder("claude-c"))
        self.assertEqual(self.observations(), ["claude-usage.claude-c.json", "claude-usage.json"])

    def test_default_folder_is_the_watchers_not_the_status_lines(self):
        work = os.path.join(self.root, "work")
        self.follow()
        self.watch_once(env=dict(self.env, CLAUDE_CONFIG_DIR=work))
        self.statusline(33)                      # ~/.claude: not the default account's folder here
        self.assertEqual(self.observations(), [])
        self.statusline(34, work)
        self.assertEqual(self.observations(), ["claude-usage.json"])


class FakeSource:
    def __init__(self, provider, block=None):
        self.acc = {"provider": provider}
        self.phase = 0.0
        self.block = block
        self.collected = threading.Event()

    def signature(self):
        return None

    def due(self, store, now):
        return False, False

    def collect(self, store, force=False):
        if self.block is not None:
            self.block.wait(10)
        self.collected.set()


class FakeStop:
    """A stop event that records the waits and ends the loop after `rounds` interval waits."""

    def __init__(self, log, rounds=1):
        self.log, self.left = log, rounds

    def is_set(self):
        return self.left <= 0

    def wait(self, seconds):
        self.log.append(("wait", seconds))
        if seconds == 6.0:
            self.left -= 1
        return False


class NetworkThreadTest(Many):
    def test_a_hanging_account_holds_up_no_other(self):
        release, stop = threading.Event(), threading.Event()
        sources = {"codex": FakeSource("codex", block=release)}
        sources.update({f"claude-{n}": FakeSource("claude") for n in "ab"})
        with mock.patch.object(kotabar, "STAGGER", 0.0):
            kotabar._start_network(sources, stop, 0.05, 30.0)
        try:
            for name in ("claude-a", "claude-b"):
                self.assertTrue(sources[name].collected.wait(3), name)
            self.assertFalse(sources["codex"].collected.is_set())   # still hanging
        finally:
            stop.set()
            release.set()
            self.assertTrue(sources["codex"].collected.wait(3))
            for t in threading.enumerate():
                if t.name.startswith("kotabar-net-"):
                    t.join(3)

    def test_accounts_of_one_provider_are_spread_out(self):
        self.follow()
        sources = kotabar.enabled_providers()
        with mock.patch.object(kotabar.threading, "Thread"):
            kotabar._start_network(sources, threading.Event(), 2.0, 30.0)
        self.assertEqual([sources[a].phase for a in CLAUDE], [0.0, 2.0, 4.0])
        self.assertEqual([sources[a].phase for a in CODEX], [0.0, 2.0, 4.0, 6.0, 8.0])

    def test_forced_round_waits_for_the_accounts_turn(self):
        log = []
        src = FakeSource("codex")
        src.phase = 4.0
        src.collect = lambda store, force=False: log.append(("collect", force))
        kotabar._loop({"codex-c": src}, FakeStop(log, rounds=2), 6.0, 30.0)
        # Only the forced round at startup is delayed
        self.assertEqual(log, [("wait", 4.0), ("collect", True), ("wait", 6.0), ("wait", 6.0)])

    def test_renaming_does_not_restart_the_watcher(self):
        self.follow()
        key = kotabar._accounts_key()
        self.follow([dict(a, name="x", color="red") for a in MANY])
        self.assertEqual(kotabar._accounts_key(), key)
        for change in ({"enabled": False}, {"dir": "~/elsewhere"}):
            self.follow([dict(MANY[0], **change), *MANY[1:]])
            self.assertNotEqual(kotabar._accounts_key(), key, change)
        self.follow(MANY[:-1])
        self.assertNotEqual(kotabar._accounts_key(), key)


class AddTest(Many):
    def add(self, *args):
        r = self.run_cmd("accounts", "add", *args)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_eight_accounts_get_eight_colors(self):
        self.log_in()
        for aid in CLAUDE[1:] + CODEX[1:]:
            self.add("auto", self.folder(aid))
        colors = [a["color"] for a in self.listing()["accounts"]]
        self.assertEqual(len(colors), 8)
        self.assertEqual(sorted(colors), sorted(accounts.ACCENTS))

    def test_folder_names_that_collide_get_a_number(self):
        folders = [os.path.join(self.root, sub, ".codex-work") for sub in ("x", "y", "z")]
        for folder in folders:
            codex_login(folder)
        ids = [self.add("codex", folder) for folder in folders]
        by = {a["id"]: a["name"] for a in self.listing()["accounts"]}
        self.assertEqual([by[i] for i in ids], ["work", "work 2", "work 3"])

    def test_names_stay_within_the_limit_and_colors_repeat_evenly(self):
        long = "n" * accounts.NAME_MAX
        self.assertEqual(accounts.unique_name(long, [long.upper()]), "n" * (accounts.NAME_MAX - 2) + " 2")
        every = list(accounts.ACCENTS)
        self.assertEqual(accounts.free_color("codex", every), "teal")
        self.assertEqual(accounts.free_color("codex", every + ["teal"]), "blue")


class AgentTest(Many):
    def test_a_sessions_logs_are_looked_up_in_its_own_folder(self):
        self.follow()
        write(os.path.join(self.folder("claude-c"), "sessions", "1.json"),
              {"pid": os.getpid(), "sessionId": "s-c", "status": "busy", "cwd": self.root})
        log = os.path.join(self.folder("claude-c"), "projects", "p", "s-c.jsonl")
        write(log, "")
        meta = os.path.join(self.folder("claude-c"), "projects", "p", "s-c", "subagents", "agent-a1.meta.json")
        write(meta, {"finished": False})
        self.assertEqual([s["account"] for s in agents.claude_sessions()], ["claude-c"])
        real, patterns = agents.glob.glob, []
        with mock.patch.object(agents.glob, "glob", lambda p, **kw: patterns.append(p) or real(p, **kw)):
            self.assertEqual(agents.find_claude_transcript("s-c"), log)
            self.assertEqual([s[0] for s in agents.claude_subagents("s-c")], ["a1"])
        self.assertEqual(len(patterns), 2)
        self.assertTrue(all(p.startswith(self.folder("claude-c") + os.sep) for p in patterns), patterns)

    def test_codex_worker_without_codex_home_is_the_default_folders(self):
        self.follow()
        deps = agents.Deps(env_codex_home=lambda pid: None)
        self.assertEqual(agents._codex_account(None, 1, deps), "codex")
        self.follow([a for a in MANY if a["id"] != "codex"])      # ~/.codex not followed: no guess
        self.assertIsNone(agents._codex_account(None, 1, deps))


class BillingDayTest(Many):
    def test_another_accounts_resubscription_day_is_not_kept(self):
        self.follow()
        lines = [{"type": "assistant", "timestamp": "2026-11-24T14:02:00Z", "isApiErrorMessage": True,
                  "message": {"id": "x", "model": "<synthetic>", "content": [
                      {"type": "text", "text": "your payment is past due"}], "usage": {}}},
                 {"type": "assistant", "timestamp": "2026-11-30T12:00:00Z",
                  "message": {"id": "m", "model": "claude-opus-5-5", "usage": {"output_tokens": 5}}}]
        write(os.path.join(self.folder("claude"), "projects", "p", "a.jsonl"),
              "".join(json.dumps(x) + "\n" for x in lines))
        store = {}
        activity.collect(store, force=True)
        self.assertEqual(store["resubscribed"], "2026-11-30")
        self.follow([dict(a, enabled=a["id"] != "claude") for a in MANY])     # claude-b is primary now
        activity.collect(store)
        self.assertNotIn("resubscribed", store)
        self.follow()                                                          # and back
        activity.collect(store)
        self.assertEqual(store["resubscribed"], "2026-11-30")

    def test_day_recorded_before_it_was_per_account_goes_to_its_primary(self):
        self.follow()
        store = {"accounts": {"claude": {"days": {}}}, "combined": CLAUDE, "resubscribed": "2026-11-30"}
        activity.collect(store, force=True)
        self.assertEqual(store["accounts"]["claude"]["resubscribed"], "2026-11-30")
        self.assertEqual(store["resubscribed"], "2026-11-30")
        self.follow(MANY[1:])                                                  # that account removed
        activity.collect(store)
        self.assertNotIn("resubscribed", store)


if __name__ == "__main__":
    unittest.main()
