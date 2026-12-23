"""Usage grid tests. Run: python3 -m unittest discover -s tests"""
import datetime as dt
import os
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import grid  # noqa: E402

D = dt.date


def at(y, m, d, hh=12):
    return time.mktime((y, m, d, hh, 0, 0, 0, 0, -1))


class TZ(unittest.TestCase):
    def setUp(self):
        self._tz = os.environ.get("TZ")
        os.environ["TZ"] = "Europe/Istanbul"
        time.tzset()

    def tearDown(self):
        if self._tz is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = self._tz
        time.tzset()


class PeriodTest(unittest.TestCase):
    def test_current_period(self):
        self.assertEqual(grid.period(30, D(2026, 12, 1)), (D(2026, 11, 30), D(2026, 12, 30)))
        self.assertEqual(grid.period(30, D(2026, 11, 30)), (D(2026, 11, 30), D(2026, 12, 30)))
        self.assertEqual(grid.period(30, D(2026, 12, 30)), (D(2026, 12, 30), D(2027, 1, 30)))

    def test_short_months_clamp(self):
        self.assertEqual(grid.period(31, D(2027, 2, 10)), (D(2027, 1, 31), D(2027, 2, 28)))
        self.assertEqual(grid.period(31, D(2027, 2, 28)), (D(2027, 2, 28), D(2027, 3, 31)))
        self.assertEqual(grid.period(30, D(2028, 2, 29)), (D(2028, 2, 29), D(2028, 3, 30)))

    def test_length_matches_month(self):
        s, e = grid.period(23, D(2026, 10, 30))
        self.assertEqual((e - s).days, 31)   # 23 October → 23 November


class ShareTest(unittest.TestCase):
    def test_proportional_to_the_busiest_day(self):
        # A 1.1M day next to a 6.7M peak must look clearly weaker (quartile levels hid this)
        self.assertEqual(grid.share(6_700_000, 6_700_000), 1)
        self.assertAlmostEqual(grid.share(1_100_000, 6_700_000), 0.164, places=3)
        self.assertEqual([grid.share(x, 800) for x in (None, 0, -5)], [0, 0, 0])

    def test_no_peak_and_clamp(self):
        self.assertEqual(grid.share(50, 0), 0)
        self.assertEqual(grid.share(50, None), 0)
        self.assertEqual(grid.share(900, 300), 1)               # a tail day above the period's peak


def ts(y, m, d, hh=12, mm=0):
    return time.mktime((y, m, d, hh, mm, 0, 0, 0, -1))


class BuildTest(TZ):
    def act(self, since="2026-11-04", resub="2026-11-30", **days):
        return {"version": 1, "since": since, "complete": True, "resubscribed": resub,
                "days": {k.replace("_", "-")[1:]: v for k, v in days.items()}}

    def cells(self, g):
        return {c["date"]: c for p in g["pages"] for c in p["cells"] if c["in_period"]}

    def test_pages_are_periods(self):
        g = grid.build(self.act(_2026_12_01={"tokens": 5, "responses": 1}), at(2026, 12, 1), profile_day=lambda: 23)
        self.assertEqual((g["period_start"], g["period_end"]), ("2026-11-30", "2026-12-30"))
        self.assertEqual((g["renewal_day"], g["renewal_source"]), (30, "resubscribed"))
        self.assertEqual([(p["start"], p["end"]) for p in g["pages"]],
                         [("2026-10-30", "2026-11-30"), ("2026-11-30", "2026-12-30"),
                          ("2026-12-30", "2027-01-30")])           # the period of since … the next period
        self.assertEqual(g["current_page"], 1)
        for p in g["pages"]:
            self.assertEqual(len(p["cells"]), 35)                     # every page exactly 5×7
            self.assertEqual(p["cells"][0]["date"], p["start"])        # first row = start of the period
        cur = g["pages"][1]["cells"]
        self.assertEqual(sum(c["in_period"] for c in cur), 30)
        self.assertEqual([c["date"] for c in cur if not c["in_period"]],
                         ["2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02", "2027-01-03"])
        self.assertTrue(all(c["state"] == "future" for c in g["pages"][2]["cells"]))   # next period is empty

    def test_states(self):
        a = self.act(_2026_11_03={"tokens": 50, "responses": 1},                       # before coverage, used
                     _2026_11_24={"tokens": 100, "responses": 2},
                     _2026_11_26={"tokens": 0, "responses": 0, "last_err": ts(2026, 11, 26, 8)},
                     _2026_11_30={"tokens": 300, "responses": 3},
                     _2026_12_01={"tokens": 900, "responses": 9})
        c = self.cells(grid.build(a, at(2026, 12, 3)))
        self.assertEqual(c["2026-11-02"]["state"], "norecord")
        self.assertEqual((c["2026-11-03"]["state"], c["2026-11-03"]["partial"]), ("used", True))
        self.assertEqual((c["2026-11-05"]["state"], c["2026-11-05"]["tokens"]), ("idle", None))
        for d in ("2026-11-25", "2026-11-26", "2026-11-29"):
            self.assertEqual(c[d]["state"], "idle", d)                 # no subscription = not used
        self.assertEqual((c["2026-11-30"]["state"], c["2026-11-30"]["partial"]), ("used", False))
        self.assertEqual(c["2026-12-01"]["share"], 1)                   # busiest day
        self.assertAlmostEqual(c["2026-11-30"]["share"], 0.333, places=3)
        self.assertEqual(c["2026-12-02"]["state"], "idle")
        self.assertTrue(c["2026-12-03"]["today"])
        self.assertEqual(c["2026-12-04"]["state"], "future")

    def test_cell_carries_by_model(self):
        a = self.act(_2026_12_01={"tokens": 30, "responses": 2, "by_model": {"m-a": 20, "m-b": 10}},
                     _2026_12_02={"tokens": 5, "responses": 1})                     # old record: no split
        c = self.cells(grid.build(a, at(2026, 12, 3)))
        self.assertEqual(c["2026-12-01"]["by_model"], {"m-a": 20, "m-b": 10})
        self.assertIsNone(c["2026-12-02"]["by_model"])
        self.assertIsNone(c["2026-12-03"]["by_model"])                               # idle

    def test_active_days_per_page(self):
        a = self.act(_2026_11_10={"tokens": 5}, _2026_11_29={"tokens": 1},
                     _2026_11_30={"tokens": 3}, _2026_12_01={"tokens": 0, "last_err": 1.0},
                     _2026_12_02={"tokens": 7}, _2026_12_05={"tokens": 9})         # 5th: after today
        g = grid.build(a, at(2026, 12, 3))
        self.assertEqual([p["active_days"] for p in g["pages"]], [2, 2, 0])

    def test_streak_gap_in_the_middle(self):
        days = {"2026-11-01": {"tokens": 1}, "2026-11-02": {"tokens": 1}, "2026-11-03": {"tokens": 1},
                "2026-11-04": {"tokens": 0}, "2026-11-05": {"tokens": 1}, "2026-11-06": {"tokens": 1}}
        self.assertEqual(grid.streak(days, D(2026, 11, 6)), {"current": 2, "longest": 3})

    def test_streak_ending_yesterday(self):
        days = {"2026-11-04": {"tokens": 1}, "2026-11-05": {"tokens": 2}}
        self.assertEqual(grid.streak(days, D(2026, 11, 6)), {"current": 2, "longest": 2})   # today not yet
        self.assertEqual(grid.streak(days, D(2026, 11, 7)), {"current": 0, "longest": 2})   # broken

    def test_streak_empty_history(self):
        self.assertEqual(grid.streak({}, D(2026, 11, 6)), {"current": 0, "longest": 0})
        g = grid.build(self.act(_2026_12_01={"tokens": 0, "last_err": 1.0}), at(2026, 12, 3))
        self.assertEqual(g["streak"], {"current": 0, "longest": 0})
        self.assertTrue(all(p["active_days"] == 0 for p in g["pages"]))

    def test_streak_single_active_day(self):
        g = grid.build(self.act(_2026_12_03={"tokens": 4}), at(2026, 12, 3))
        self.assertEqual(g["streak"], {"current": 1, "longest": 1})
        self.assertEqual(grid.streak({"2026-12-03": {"tokens": 4}, "2026-12-04": {"tokens": 1}},
                                     D(2026, 12, 3)), {"current": 1, "longest": 1})  # future ignored

    def test_new_period_after_late_renewal(self):
        """Ended on 30 December, resubscribed on 6 January: no manual setting, the period shifts on its own."""
        a = self.act(resub="2027-01-06", _2027_01_06={"tokens": 10, "responses": 1})
        g = grid.build(a, at(2027, 1, 10))
        self.assertEqual((g["period_start"], g["period_end"]), ("2027-01-06", "2027-02-06"))
        cur = g["pages"][g["current_page"]]
        self.assertEqual((cur["start"], g["pages"][-1]["start"]), ("2027-01-06", "2027-02-06"))

    def test_period_lengths_fit_page(self):
        for now, n in ((at(2026, 12, 31), 31), (at(2027, 2, 10), 29), (at(2027, 3, 1), 30)):
            g = grid.build(self.act(_2026_12_01={"tokens": 1}), now)
            cur = g["pages"][g["current_page"]]["cells"]
            self.assertEqual(sum(c["in_period"] for c in cur), n)

    def test_page_limit(self):
        g = grid.build(self.act(since="2025-01-01", _2026_12_01={"tokens": 1}), at(2026, 12, 1))
        self.assertEqual(len(g["pages"]), grid.MAX_PAGES)
        self.assertEqual(g["current_page"], grid.MAX_PAGES - 2)        # last page = next period

    # Four tests, so a runner can work on them at the same time
    def test_renewal_days_1_to_8_are_consistent(self):
        self.check_renewal_days(range(1, 9))

    def test_renewal_days_9_to_16_are_consistent(self):
        self.check_renewal_days(range(9, 17))

    def test_renewal_days_17_to_24_are_consistent(self):
        self.check_renewal_days(range(17, 25))

    def test_renewal_days_25_to_31_are_consistent(self):
        self.check_renewal_days(range(25, 32))

    def check_renewal_days(self, days):
        """These renewal days on every day of two years: pages are contiguous, today is in the
        current period, the last page is the next period."""
        import datetime as dt
        for rday in days:
            a = self.act(since="2025-12-01", resub=f"2026-01-{rday:02d}", _2026_01_01={"tokens": 1})
            d = dt.date(2026, 1, 1)
            while d < dt.date(2028, 1, 1):
                g = grid.build(a, at(d.year, d.month, d.day))
                pages = g["pages"]
                for p, q in zip(pages, pages[1:]):
                    self.assertEqual(p["end"], q["start"])
                cur = pages[g["current_page"]]
                self.assertTrue(cur["start"] <= d.isoformat() < cur["end"], (rday, d))
                self.assertEqual(g["current_page"], len(pages) - 2)
                self.assertTrue(28 <= (dt.date.fromisoformat(cur["end"]) - dt.date.fromisoformat(cur["start"])).days <= 31)
                d += dt.timedelta(days=1)

    def test_renewal_fallbacks(self):
        a = self.act(resub=None, _2026_12_01={"tokens": 1})
        g = grid.build(a, at(2026, 12, 1), profile_day=lambda: 23)
        self.assertEqual((g["renewal_day"], g["renewal_source"], g["period_start"]), (23, "profile", "2026-11-23"))
        g = grid.build(a, at(2026, 12, 1), profile_day=lambda: None)
        self.assertEqual((g["renewal_day"], g["renewal_source"], g["period_start"]), (1, "default", "2026-12-01"))

    def test_no_activity_hides_grid(self):
        self.assertIsNone(grid.build({"days": {}}, at(2026, 12, 1)))

    def test_since_after_period_start(self):
        """Fresh install: logs start mid-period; before that is "no record"."""
        g = grid.build(self.act(since="2026-12-03", _2026_12_03={"tokens": 1}), at(2026, 12, 5))
        self.assertEqual(g["current_page"], 0)
        c = self.cells(g)
        self.assertEqual(c["2026-12-01"]["state"], "norecord")
        self.assertEqual(c["2026-12-04"]["state"], "idle")

    def test_profile_renewal_day_cached_until_file_changes(self):
        import json
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump({"oauthAccount": {"subscriptionCreatedAt": "2026-10-23T14:00:32.5Z"}}, fh)
        try:
            self.assertEqual(grid.profile_renewal_day(fh.name), 23)
            with open(fh.name, "w") as f2:
                json.dump({"oauthAccount": {"subscriptionCreatedAt": "2026-11-05T10:00:00Z"}}, f2)
            os.utime(fh.name, ns=(1, 1))     # mtime changed → reread
            self.assertEqual(grid.profile_renewal_day(fh.name), 5)
        finally:
            os.unlink(fh.name)

    def test_profile_renewal_day(self):
        import json
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump({"oauthAccount": {"subscriptionCreatedAt": "2026-10-23T14:00:32.5Z"}}, fh)
        try:
            self.assertEqual(grid.profile_renewal_day(fh.name), 23)
        finally:
            os.unlink(fh.name)
        self.assertIsNone(grid.profile_renewal_day("/yok/boyle/dosya"))


if __name__ == "__main__":
    unittest.main()
