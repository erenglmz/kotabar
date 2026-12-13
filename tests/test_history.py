"""Measurement log (history.py): real readings only, bounded, written by the watcher.
Run: python3 -m unittest discover -s tests"""
import json
import os
import select
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))
sys.path.insert(0, HERE)
HELPER = os.path.join(HERE, "..", "plugin", "helper", "kotabar.py")

import history  # noqa: E402
from common import iso  # noqa: E402
from test_accounts import Home, claude_login, write  # noqa: E402

T0 = 1_800_000_000
RESET = T0 + 18000


def view(acc, windows):
    return {"id": "claude", "account": {"id": acc}, "windows": windows}


def window(wid="session", pct=10.0, t=T0, reset=RESET, stale=False, source="api"):
    return {"id": wid, "percent": pct, "measured_at": iso(t), "resets_at": iso(reset) if reset else None,
            "stale": stale, "source": source}


class PointsTest(unittest.TestCase):
    def test_equal_readings_fold_into_one_run(self):
        pts = []
        self.assertEqual(history.add_point(pts, T0, 10.0, RESET, "api"), "new")
        self.assertEqual(history.add_point(pts, T0 + 60, 10.0, RESET, "api"), "new")
        self.assertEqual(history.add_point(pts, T0 + 120, 10.0, RESET, "statusline"), "extended")
        self.assertEqual(pts, [[T0, 10.0, RESET, "api"], [T0 + 120, 10.0, RESET, "statusline"]])
        self.assertEqual(history.add_point(pts, T0 + 180, 12.0, RESET, "api"), "new")
        self.assertEqual(len(pts), 3)

    def test_a_new_window_is_not_folded_into_the_old_one(self):
        pts = []
        for t in (T0, T0 + 60):
            history.add_point(pts, t, 0.0, RESET, "api")
        history.add_point(pts, T0 + 120, 0.0, RESET + 18000, "api")
        self.assertEqual([p[2] for p in pts], [RESET, RESET, RESET + 18000])

    def test_reset_times_a_little_apart_are_one_window(self):
        pts = []
        history.add_point(pts, T0, 10.0, RESET, "api")
        history.add_point(pts, T0 + 60, 10.0, RESET - 1, "statusline")
        history.add_point(pts, T0 + 120, 10.0, RESET + 2, "api")
        self.assertEqual([p[2] for p in pts], [RESET, RESET])

    def test_old_or_repeated_readings_change_nothing(self):
        pts = []
        history.add_point(pts, T0, 10.0, RESET, "api")
        self.assertIsNone(history.add_point(pts, T0, 11.0, RESET, "api"))
        self.assertIsNone(history.add_point(pts, T0 - 5, 11.0, RESET, "api"))
        self.assertEqual(len(pts), 1)

    def test_trim_by_age_and_size(self):
        now = T0 + 40 * 86400
        pts = [[T0, 1.0, None, "api"], [now - 10, 2.0, None, "api"]]
        history.trim(pts, now)
        self.assertEqual(pts, [[now - 10, 2.0, None, "api"]])
        pts = [[now - i, float(i), None, "api"] for i in range(history.MAX_POINTS + 5, 0, -1)]
        history.trim(pts, now)
        self.assertEqual(len(pts), history.MAX_POINTS)
        self.assertEqual(pts[-1][0], now - 1)

    def test_only_fresh_measured_windows_are_readings(self):
        got = history.readings(view("claude", [
            window(pct=5.0),
            window("weekly", pct=None),               # not measured: no made-up value
            window("weekly", pct=40.0, stale=True),   # stale: its reading is already logged (or too old)
            {"id": "x", "percent": 3.0},              # no measurement time
        ]))
        self.assertEqual(got, [("session", T0, 5.0, RESET, "api")])


class RecorderTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        patch = mock.patch.dict(os.environ, {"XDG_STATE_HOME": self.tmp.name})
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(self.tmp.cleanup)

    def state(self, *views):
        return {"providers": list(views)}

    def test_writes_a_new_point_at_once_and_a_longer_run_later(self):
        rec = history.Recorder()
        for i, t in enumerate((T0, T0 + 10)):
            rec.record(self.state(view("claude", [window(t=t)])), t)
            rec.flush(t)
        self.assertEqual(len(history.load("claude")["session"]), 2)
        rec.record(self.state(view("claude", [window(t=T0 + 20)])), T0 + 20)
        rec.flush(T0 + 20)
        self.assertEqual(history.load("claude")["session"][-1][0], T0 + 10)    # extension waits
        rec.flush(T0 + 20 + history.WRITE_EVERY)
        self.assertEqual(history.load("claude")["session"][-1][0], T0 + 20)

    def test_force_writes_everything_and_removed_accounts_stay_removed(self):
        rec = history.Recorder()
        rec.record(self.state(view("claude", [window()]), view("claude-alt", [window(pct=50.0)])), T0)
        rec.flush(T0, keep={"claude"}, force=True)
        self.assertTrue(os.path.exists(history.path_for("claude")))
        self.assertFalse(os.path.exists(history.path_for("claude-alt")))

    def test_a_removed_account_does_not_come_back_from_memory(self):
        rec = history.Recorder()
        rec.record(self.state(view("claude", [window()])), T0)
        rec.flush(T0, keep={"claude"})
        history.forget("claude")                       # `accounts remove` in another process
        rec.flush(T0 + 1, keep=set())                  # the watcher sees the account gone
        rec.record(self.state(view("claude", [window(t=T0 + 5, pct=1.0, reset=RESET + 18000)])), T0 + 5)
        rec.flush(T0 + 5, keep={"claude"})             # added again: starts from an empty log
        self.assertEqual(history.load("claude"), {"session": [[T0 + 5, 1.0, RESET + 18000, "api"]]})

    def test_a_broken_file_does_not_stop_recording(self):
        os.makedirs(history.history_dir())
        write(history.path_for("claude"), "{not json")
        rec = history.Recorder()
        rec.record(self.state(view("claude", [window()])), T0)
        rec.flush(T0)
        self.assertEqual(history.load("claude"), {"session": [[T0, 10.0, RESET, "api"]]})

    def test_bad_points_and_ids_are_rejected(self):
        os.makedirs(history.history_dir())
        write(history.path_for("claude"), {"windows": {"session": [
            [T0, 1.0, None, "api"], [T0 - 1, 2.0, None, "api"], ["x", 1.0, None, "api"], [T0 + 1, 3.0]]}})
        self.assertEqual(history.load("claude"), {"session": [[T0, 1.0, None, "api"]]})
        with self.assertRaises(ValueError):
            history.path_for("../evil")


class WatcherTest(Home):
    def test_watcher_logs_readings_and_remove_forgets_them(self):
        claude_login(self.alt, uid="u-alt")
        added = self.run_cmd("accounts", "add", "claude", self.alt)
        self.assertEqual(added.returncode, 0, added.stderr)
        aid = added.stdout.strip()
        now = time.time()
        write(os.path.join(self.root, f"claude-usage.{aid}.json"),
              {"epoch": int(now - 5), "five": 70.0, "seven": 3.0,
               "five_reset": int(now + 7200), "seven_reset": int(now + 400000)})
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch"], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        log = os.path.join(self.state, "kotabar", "history", f"{aid}.json")
        try:
            deadline = time.time() + 20
            while time.time() < deadline and not os.path.exists(log):
                select.select([p.stdout], [], [], 0.5)
                if select.select([p.stdout], [], [], 0)[0]:
                    p.stdout.readline()
        finally:
            p.terminate()
            p.communicate(timeout=5)
        with open(log) as fh:
            wins = json.load(fh)["windows"]
        self.assertEqual(wins["session"][-1][1], 70.0)
        self.assertEqual(wins["session"][-1][3], "statusline")
        r = self.run_cmd("history", "--account", aid)
        self.assertEqual(json.loads(r.stdout)["accounts"][aid]["weekly"][-1][1], 3.0)
        self.assertEqual(self.run_cmd("accounts", "remove", aid).returncode, 0)
        self.assertFalse(os.path.exists(log))


if __name__ == "__main__":
    unittest.main()
