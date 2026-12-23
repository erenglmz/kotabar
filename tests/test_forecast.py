"""The "Will it last?" estimate and the desktop notifications (plain JS, run with node)."""
import json
import os
import shutil
import subprocess
import unittest

PLUGIN = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "plugin")


def run_js(name, body):
    with open(os.path.join(PLUGIN, name), encoding="utf-8") as f:
        source = "\n".join(line for line in f.read().splitlines() if not line.startswith(".pragma"))
    out = subprocess.run(["node", "-e", source + "\n" + body], capture_output=True, text=True, timeout=30)
    if out.returncode != 0:
        raise AssertionError(out.stderr)
    return json.loads(out.stdout)


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class ForecastTest(unittest.TestCase):
    HOUR = 3600

    def ask(self, used, left, points, length=5 * 3600, **window):
        """A window measured now, `left` seconds before its reset; points are [seconds ago, percent]."""
        now = 1_800_000_000
        return run_js("KotaForecast.js", """
            const now = %d, iso = t => new Date(t * 1000).toISOString();
            const win = Object.assign({percent: %s, resets_at: iso(now + %d), measured_at: iso(now),
                                       window_seconds: %d, stale: false}, %s);
            const f = forecast(win, null, %s.map(p => [now - p[0], p[1], now + %d, "api"]), now);
            console.log(JSON.stringify([f.state, isNaN(f.at) ? null : Math.round((f.at - now) / 60),
                                        isNaN(f.percent) ? null : Math.round(f.percent)]));
        """ % (now, json.dumps(used), left, length, json.dumps(window), json.dumps(points), left))

    def test_steady_use_past_half_runs_out(self):
        # 60% in three hours, twenty points in the last one: two hours for the other 40, the reset is as far
        self.assertEqual(self.ask(75, 2 * self.HOUR, [[3600, 50], [0, 75]]), ["runsOut", 60, 100])

    def test_a_burst_alone_is_a_close_call_not_an_alarm(self):
        # The last hour would fill it, the window's whole average would not
        self.assertEqual(self.ask(52, 1.5 * self.HOUR, [[3600, 17], [0, 52]])[0], "close")
        # Early in the window half is not used yet
        self.assertEqual(self.ask(40, 4 * self.HOUR, [])[0], "close")

    def test_slow_use_lasts_and_says_where_it_ends(self):
        self.assertEqual(self.ask(30, 2 * self.HOUR, [[3600, 20], [0, 30]]), ["lasts", 120, 50])
        self.assertEqual(self.ask(30, 2 * self.HOUR, [[7200, 30], [0, 30]]), ["lasts", 120, 30])

    def test_a_value_holds_until_the_next_measurement(self):
        # 20% measured two hours ago held until an hour ago: ten points in the last hour, not in two
        self.assertEqual(self.ask(30, 2 * self.HOUR, [[7200, 20], [0, 30]])[2], 50)

    def test_a_full_window_is_full_until_its_reset(self):
        self.assertEqual(self.ask(100, self.HOUR, []), ["full", 60, 100])

    def test_no_answer_without_a_fresh_reading_or_enough_of_them(self):
        for window in ({"stale": True}, {"offline": True}, {"percent": None}, {"reset_passed": True},
                       {"not_started": True}, {"resets_at": None}, {"window_seconds": None}):
            self.assertEqual(self.ask(60, self.HOUR, [[3600, 40]], **window), ["unknown", None, None], window)
        self.assertEqual(self.ask(60, self.HOUR, [[300, 50], [0, 60]])[0], "unknown")     # five minutes tell no speed
        self.assertEqual(self.ask(60, self.HOUR, [])[0], "unknown")
        self.assertEqual(self.ask(3, 4.9 * self.HOUR, [])[0], "unknown")     # just started

    def test_a_week_gives_no_answer_in_its_first_two_days_unless_half_is_used(self):
        day, week = 24 * self.HOUR, 7 * 24 * self.HOUR
        # 13% in the first 18 hours would "fill" the week; a busy first day is not a busy week
        self.assertEqual(self.ask(13, week - 18 * self.HOUR, [], length=week), ["unknown", None, None])
        self.assertEqual(self.ask(13, week - 6 * self.HOUR, [], length=week)[0], "unknown")
        self.assertEqual(self.ask(60, week - 18 * self.HOUR, [], length=week)[0], "runsOut")
        self.assertEqual(self.ask(20, week - 2 * day, [], length=week), ["lasts", 5 * 24 * 60, 70])
        self.assertEqual(self.ask(30, week - 4 * day, [[2 * day, 20], [0, 30]], length=week), ["lasts", 3 * 24 * 60, 45])
        # The 5-hour window answers as before
        self.assertEqual(self.ask(12, 4 * self.HOUR, [])[0], "lasts")

    def test_the_worst_window_comes_first(self):
        result = run_js("KotaForecast.js", """
            const f = (state, at, percent) => ({state, at, percent});
            console.log(JSON.stringify([
                worst([f("lasts", 1, 80), f("runsOut", 9, 100)]).state,
                worst([f("runsOut", 9, 100), f("runsOut", 5, 100)]).at,
                worst([f("lasts", 1, 20), f("lasts", 2, 60)]).percent,
                worst([f("unknown", NaN, NaN), f("lasts", 2, 60)]).state,
                worst([])]));
        """)
        self.assertEqual(result, ["runsOut", 5, 60, "lasts", None])

    def test_the_estimate_is_told_in_tens_but_never_under_what_is_used(self):
        self.assertEqual(run_js("KotaForecast.js", "console.log(JSON.stringify([rounded(47, 30), rounded(62, 61.6), rounded(98, 50)]));"),
                         [50, 61, 100])


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class NotifyTest(unittest.TestCase):
    def play(self, steps):
        """steps: [seconds, state]; → the events of each step as short texts."""
        return run_js("KotaNotify.js", """
            let memory = null;
            console.log(JSON.stringify(%s.map(([t, state]) => {
                const r = step(memory, state, t);
                memory = r.memory;
                return r.events.map(e => e.kind + " " + (e.node ? e.node.id : e.provider.id + "/" + e.win.id));
            })));
        """ % json.dumps(steps))

    @staticmethod
    def agents(*waiting, running=()):
        children = [{"id": i, "status": "waiting", "children": []} for i in waiting]
        return {"agents": {"tree": [{"id": "root", "status": "running", "children": children}]}, "providers": []}

    @staticmethod
    def limit(percent, reset="2026-12-23T10:00:00+00:00", **window):
        win = {"id": "session", "percent": percent, "resets_at": reset, "offline": False, "stale": False, **window}
        return {"agents": None, "providers": [{"id": "claude", "windows": [win]}]}

    T = 1_798_000_000       # before both reset times below

    def test_a_waiting_agent_is_told_once_after_a_few_seconds(self):
        wait, none = self.agents("a"), self.agents()
        self.assertEqual(self.play([[0, none], [1, wait], [5, wait], [10, wait], [60, wait]]),
                         [[], [], [], ["waiting a"], []])
        # Answered at once: nothing; waiting again later is news again
        self.assertEqual(self.play([[0, none], [1, wait], [4, none], [20, wait], [30, wait]]),
                         [[], [], [], [], ["waiting a"]])

    def test_an_agent_already_waiting_at_start_or_across_a_helper_restart_is_not_news(self):
        wait = self.agents("a")
        self.assertEqual(self.play([[0, wait], [30, wait]]), [[], []])
        down = {"agents": None, "providers": []}
        self.assertEqual(self.play([[0, self.agents()], [1, wait], [10, wait], [20, down], [30, wait], [60, wait]]),
                         [[], [], ["waiting a"], [], [], []])

    def test_a_limit_is_told_when_it_passes_ninety_and_when_it_resets(self):
        later = "2026-12-23T15:00:00+00:00"
        t = self.T
        self.assertEqual(self.play([[t, self.limit(80)], [t, self.limit(91)], [t, self.limit(97)],
                                    [t, self.limit(3, later)], [t, self.limit(5, later)]]),
                         [[], ["high claude/session"], [], ["reset claude/session"], []])

    def test_a_limit_that_was_never_high_resets_quietly(self):
        t = self.T
        self.assertEqual(self.play([[t, self.limit(60)], [t, self.limit(0, "2026-12-23T15:00:00+00:00")]]), [[], []])

    def test_a_reset_is_told_once_when_the_new_value_comes_later(self):
        t = self.T
        self.assertEqual(self.play([[t, self.limit(95)], [t, self.limit(None, reset_passed=True)],
                                    [t, self.limit(1, "2026-12-23T15:00:00+00:00")]]),
                         [[], ["reset claude/session"], []])

    def test_stale_and_withheld_values_and_the_first_state_are_not_news(self):
        t = self.T
        self.assertEqual(self.play([[t, self.limit(95)], [t, self.limit(96)]]), [[], []])
        self.assertEqual(self.play([[t, self.limit(50)], [t, self.limit(95, stale=True)], [t, self.limit(None, offline=True)]]),
                         [[], [], []])

    def test_a_name_is_not_read_as_markup(self):
        self.assertEqual(run_js("KotaNotify.js", 'console.log(JSON.stringify([plain("a <b> & c"), plain(null)]));'),
                         ["a &lt;b&gt; &amp; c", ""])

    def test_every_notification_is_off_by_default(self):
        with open(os.path.join(PLUGIN, "KotaDaemon.qml"), encoding="utf-8") as f:
            daemon = f.read()
        with open(os.path.join(PLUGIN, "KotaSettings.qml"), encoding="utf-8") as f:
            settings = f.read()
        self.assertIn("loadPluginData(pluginId, key, false) === true", daemon)
        for key in ("notifyWaiting", "notifyHigh", "notifyReset"):
            self.assertIn(f'!wanted("{key}")', daemon)
            self.assertIn(f'property bool {key}: loadValue("{key}", false) === true', settings)


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class AgentRowsTest(unittest.TestCase):
    def test_the_rest_line_takes_room_only_when_something_is_left_out(self):
        result = run_js("KotaAgents.js", """
            const fit = (room, running, done) => { const f = fitRows(room, 40, 20, 20, running, done); return [f.running, f.done]; };
            console.log(JSON.stringify([fit(160, 4, 0), fit(159, 4, 0), fit(179, 2, 2), fit(180, 2, 2), fit(400, 0, 2), fit(10, 3, 1), fitRows(100, 0, 0, 0, 1, 1).running]));
        """)
        self.assertEqual(result, [[4, 0], [3, 0], [2, 1], [2, 2], [0, 2], [0, 0], 0])

    def test_the_bars_mark_is_the_time_passed_in_the_window(self):
        result = run_js("KotaBar.js", """
            const at = Date.parse("2026-12-23T10:00:00Z"), w = {resets_at: "2026-12-23T12:00:00Z", window_seconds: 18000};
            console.log(JSON.stringify([passedShare(w, at), passedShare(w, at + 9e7), passedShare(w, at - 9e7),
                passedShare(Object.assign({not_started: true}, w), at), passedShare(Object.assign({reset_passed: true}, w), at),
                passedShare({window_seconds: 5}, at), passedShare(null, at)].map(x => Math.round(x * 100) / 100)));
        """)
        self.assertEqual(result, [0.6, 1, 0, -1, -1, -1, -1])


if __name__ == "__main__":
    unittest.main()
