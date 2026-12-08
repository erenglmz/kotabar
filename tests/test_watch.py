"""Watcher pacing and state building tests. Run: python3 -m unittest discover -s tests"""
import json
import os
import shutil
import sys
import tempfile
import time
import unittest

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
