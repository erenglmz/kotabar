"""Watcher pacing and state building tests. Run: python3 -m unittest discover -s tests"""
import json
import os
import shutil
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import grid  # noqa: E402
import kotabar  # noqa: E402


class IntervalTests(unittest.TestCase):
    def test_short_rounds_only_while_an_agent_runs(self):
        self.assertEqual(kotabar.round_interval({"agents": {"running_count": 2}}), kotabar.BUSY_INTERVAL)
        self.assertEqual(kotabar.round_interval({"agents": {"running_count": 0}}), kotabar.IDLE_INTERVAL)
        self.assertEqual(kotabar.round_interval(None), kotabar.IDLE_INTERVAL)
        self.assertLess(kotabar.BUSY_INTERVAL, kotabar.IDLE_INTERVAL)

    def test_a_closed_panel_slows_every_round(self):
        for count in (0, 2):
            self.assertEqual(kotabar.round_interval({"agents": {"running_count": count}}, False), kotabar.CLOSED_INTERVAL)
        self.assertGreater(kotabar.CLOSED_INTERVAL, kotabar.IDLE_INTERVAL)


class PanelTests(unittest.TestCase):
    def test_the_shell_says_when_a_panel_opens_and_closes(self):
        panel = kotabar.Panel()
        self.assertFalse(panel.open)
        r, w = os.pipe()
        try:
            for part in (b"op", b"en\n", b"noise\nclosed\n", b"closed\nopen\n"):
                os.write(w, part)
            os.close(w)
            panel.listen(r)          # lines may arrive in pieces; ends with the other side
            self.assertTrue(panel.open)
        finally:
            os.close(r)
        panel.feed(b"closed")
        self.assertFalse(panel.open)

    def test_opening_the_panel_ends_every_loops_wait(self):
        panel, stop = kotabar.Panel(), threading.Event()
        loops = [kotabar._PanelStop(stop, panel) for _ in range(2)]
        panel.feed(b"open")
        for loop in loops:
            t0 = time.monotonic()
            self.assertFalse(loop.wait(5))
            self.assertLess(time.monotonic() - t0, 1)
        panel.feed(b"open")          # already open: nothing to hurry for
        t0 = time.monotonic()
        loops[0].wait(0.1)
        self.assertGreaterEqual(time.monotonic() - t0, 0.09)
        panel.feed(b"closed")
        panel.feed(b"look")          # a round now, although the panel stays closed
        t0 = time.monotonic()
        loops[1].wait(5)
        self.assertLess(time.monotonic() - t0, 1)
        self.assertFalse(panel.open)

    def test_token_counts_alone_are_told_apart_from_other_changes(self):
        def state(tokens, status="running"):
            kid = {"id": "s1", "tokens": tokens, "status": status, "children": []}
            return {"providers": [], "usage_grid": None, "agents": {"running_count": 2, "fresh_done": [],
                    "tree": [{"id": "a", "tokens": 5, "status": "running", "children": [kid]}]}}
        quiet = kotabar._without_tokens
        self.assertEqual(quiet(state(10)), quiet(state(900)))
        self.assertNotEqual(quiet(state(10)), quiet(state(10, "waiting")))
        self.assertEqual(quiet({"agents": None}), quiet({"agents": {}}))


class GridCacheTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="kotabar-watch-")
        self.env = {k: os.environ.get(k) for k in ("XDG_STATE_HOME", "CLAUDE_CONFIG_DIR")}
        os.environ["XDG_STATE_HOME"] = os.path.join(self.root, "state")
        os.environ["CLAUDE_CONFIG_DIR"] = os.path.join(self.root, "claude")
        kotabar._grid_cache.update(key=None, grid=None)
        self.calls = 0
        self.real_build = grid.build

        def counting_build(activity, now, **kw):
            self.calls += 1
            return self.real_build(activity, now, profile_day=lambda: None)
        grid.build = counting_build

    def tearDown(self):
        grid.build = self.real_build
        kotabar._grid_cache.update(key=None, grid=None)
        for k, v in self.env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        shutil.rmtree(self.root, ignore_errors=True)

    def write_activity(self, tokens, mtime):
        path = kotabar.store_path("activity")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            json.dump({"days": {"2026-12-01": {"tokens": tokens, "responses": 1}}, "since": "2026-11-20"}, fh)
        os.utime(path, (mtime, mtime))

    def test_grid_hidden_when_every_claude_account_is_off(self):
        now = time.time()
        self.write_activity(100, now - 60)
        kotabar.save_accounts([dict(a, enabled=a["provider"] != "claude") for a in kotabar.account_list()])
        self.assertIsNone(kotabar._usage_grid(now))

    def test_grid_rebuilt_only_when_activity_changes(self):
        now = time.time()
        self.write_activity(100, now - 60)
        first = kotabar._usage_grid(now)
        self.assertIsNotNone(first)
        kotabar._usage_grid(now + 2)
        kotabar._usage_grid(now + 4)
        self.assertEqual(self.calls, 1)
        self.write_activity(200, now)
        kotabar._usage_grid(now + 6)
        self.assertEqual(self.calls, 2)


if __name__ == "__main__":
    unittest.main()


class NetworkChangeTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def write_routes(self, v4, v6=""):
        head = "Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n"
        with open(os.path.join(self.dir, "route"), "w") as fh:
            fh.write(head + v4)
        with open(os.path.join(self.dir, "ipv6_route"), "w") as fh:
            fh.write(v6)

    def test_default_route(self):
        import common
        default = "wlan0\t00000000\t0100A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n"
        local = "docker0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n"
        self.write_routes(local + default)
        self.assertTrue(common.default_route(self.dir))
        self.write_routes(local, "fe800000000000000000000000000000 40 " + "0" * 32 + " 00 " + "0" * 32
                          + " 00000100 00000001 00000000 00000001 wlan0\n")
        self.assertFalse(common.default_route(self.dir))
        self.write_routes(local, "0" * 32 + " 00 " + "0" * 32 + " 00 fe800000000000000000000000000001"
                          + " 00000400 00000001 00000000 00000003 wlan0\n")
        self.assertTrue(common.default_route(self.dir))       # IPv6-only network
        self.assertIsNone(common.default_route(os.path.join(self.dir, "missing")))

    def test_route_loss_withholds_values_at_once_and_return_forces_a_round(self):
        import claude

        class Mod:
            def __init__(self):
                self.marked = []

            def mark_offline(self, store, now):
                claude.mark_offline(store, now)
                self.marked.append(now)

        now = 1797294400.0
        store = {"present": True, "error": None, "reading": {
            "windows": [{"id": "session", "label": "5h", "percent": 40.0, "resets_at": now + 3600}],
            "measured_at": now - 20, "source": "api"}}
        mod = Mod()
        os.environ["XDG_STATE_HOME"] = self.dir
        self.addCleanup(os.environ.pop, "XDG_STATE_HOME")
        net, forced = kotabar._network_change({"claude": mod}, {"claude": store}, True, now, route=lambda: False)
        self.assertEqual((net, forced, mod.marked), (False, set(), [now]))
        w = claude.view(store, now + 1)["windows"][0]
        self.assertEqual((w["offline"], w["percent"]), (True, None))   # 20 s old, hidden at once
        net, forced = kotabar._network_change({"claude": mod}, {"claude": store}, False, now + 30, route=lambda: True)
        self.assertEqual((net, forced), (True, {"claude"}))
        # Unknown route state, or no change: nothing happens
        self.assertEqual(kotabar._network_change({"claude": mod}, {"claude": store}, True, now, route=lambda: None),
                         (True, set()))
        self.assertEqual(len(mod.marked), 1)

    def test_route_return_during_a_429_wait_shows_the_values_again(self):
        # No request is sent while a 429 wait runs, so nothing else would clear the outage error:
        # the values stayed withheld until the wait ended (Retry-After can be an hour).
        import claude
        import codex
        os.environ["XDG_STATE_HOME"] = self.dir
        self.addCleanup(os.environ.pop, "XDG_STATE_HOME")
        now = 1797294400.0
        for mod in (claude, codex):
            store = {"present": True, "backoff_until": now + 3600, "backoff_n": 1,
                     "error": {"code": "rate_limited", "message": "", "at": now - 60},
                     "reading": {"windows": [{"id": "session", "label": "5h", "percent": 40.0,
                                              "resets_at": now + 3600, "window_seconds": 18000}],
                                 "measured_at": now - 120, "source": "api"}}
            name = mod.__name__
            kotabar._network_change({name: mod}, {name: store}, True, now, route=lambda: False)
            self.assertIsNone(mod.view(store, now + 1)["windows"][0]["percent"])
            net, forced = kotabar._network_change({name: mod}, {name: store}, False, now + 30, route=lambda: True)
            self.assertEqual((net, forced), (True, {name}))
            v = mod.view(store, now + 31)
            self.assertEqual((v["windows"][0]["percent"], v["offline"], v["error"]["code"]),
                             (40.0, False, "rate_limited"), name)
            # Without a wait the error stays for the forced round's request to settle
            store["backoff_until"] = 0
            kotabar._network_change({name: mod}, {name: store}, True, now + 40, route=lambda: False)
            kotabar._network_change({name: mod}, {name: store}, False, now + 50, route=lambda: True)
            self.assertEqual(store["error"]["code"], "network", name)

    def test_route_loss_skips_local_collectors_quietly(self):
        # The local loop (agents, activity) watches the route too; those have nothing to withhold
        # and no mark_offline: losing the network must not log an error for them.
        import agents
        os.environ["XDG_STATE_HOME"] = self.dir
        self.addCleanup(os.environ.pop, "XDG_STATE_HOME")
        with mock.patch.object(kotabar, "_log") as log:
            net, forced = kotabar._network_change({"agents": agents}, {"agents": {}}, True, 1797294400.0,
                                                  route=lambda: False)
        self.assertEqual((net, forced), (False, set()))
        log.assert_not_called()
