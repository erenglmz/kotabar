"""Layout rules of plugin/KotaCards.js, run with Node when it is installed."""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CARDS = os.path.join(ROOT, "plugin", "KotaCards.js")
TYPES = os.path.join(ROOT, "plugin", "cards", "KotaCardTypes.qml")
USAGE = os.path.join(ROOT, "plugin", "cards", "KotaUsageData.js")
BAR = os.path.join(ROOT, "plugin", "KotaBar.js")


def run_js(body, path=CARDS):
    with open(path, encoding="utf-8") as f:
        source = "\n".join(line for line in f.read().splitlines() if not line.startswith((".pragma", ".import")))
    out = subprocess.run(["node", "-e", source + "\n" + body], capture_output=True, text=True, timeout=30)
    if out.returncode:
        raise AssertionError(out.stderr)
    return json.loads(out.stdout)


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class CardsLayoutTest(unittest.TestCase):
    def test_account_choice_labels_select_their_own_ids(self):
        with open(TYPES, encoding="utf-8") as f:
            source = f.read()
        start = source.index("    function accountOptions(")
        end = source.index("    function buildAccountChoices(", start)
        result = run_js(source[start:end] + """
            const I18n = {trFor: (_plugin, text) => text};
            const accounts = [
                {value: "a", text: "Work"},
                {value: "b", text: "Work"},
                {value: "c", text: "Work (2)"},
                {value: "d", text: "Default account"},
                {value: "e", text: "All accounts"}
            ];
            function selectedIds(first) {
                const choices = accountOptions(first, accounts);
                return choices.map(option => choices.find(c => c.text === option.text).value);
            }
            console.log(JSON.stringify([
                selectedIds({value: "", text: "Default account"}),
                selectedIds({value: "all", text: "All accounts"})
            ]));
        """)
        self.assertEqual(result, [["", "a", "b", "c", "d", "e"], ["all", "a", "b", "c", "d", "e"]])

    def test_resize_never_pushes_a_card_past_the_last_row(self):
        # Five columns, eight rows: growing the lower card used to be checked in the stored order
        # while the preview places it first, so it could push the other card to a ninth row.
        result = run_js("""
            const cards = [{id: "a", col: 2, row: 3, w: 3, h: 2}, {id: "b", col: 0, row: 4, w: 2, h: 4}];
            const size = fitResizeFirst(cards, [0, 1], 5, 8, 1, {w: 4, h: 4}, {w: 2, h: 2});
            const trial = cards.slice();
            trial[1] = Object.assign({}, cards[1], size);
            console.log(JSON.stringify({size: size, rows: packCells(trial, [1, 0], 5).rows}));
        """)
        self.assertLessEqual(result["rows"], 8)
        self.assertEqual(result["size"]["w"], 4)

    def test_a_damaged_saved_place_is_placed_anew(self):
        result = run_js("""
            const defs = [{type: "limit", w: 1, h: 1, minW: 1, minH: 1, maxW: 4, maxH: 2}];
            const out = resolve(defs, [{id: "limit#1", col: 0, row: 1000000}, {id: "limit#2", col: 1.5, row: 0},
                                       {id: "limit#3", col: 2, row: 3}]);
            console.log(JSON.stringify(out.map(c => [c.col ?? null, c.row ?? null])));
        """)
        self.assertEqual(result, [[None, None], [None, None], [2, 3]])

    def test_a_day_whose_models_do_not_add_up_counts_as_unknown(self):
        # 1000 tokens, only 10 of them from a reply with a model id: Opus must not get 100%.
        result = run_js("""
            const days = [{state: "used", tokens: 1000, by_model: {"claude-opus-5-5": 10}},
                          {state: "used", tokens: 50, by_model: {"claude-sonnet-5-5": 50}}];
            console.log(JSON.stringify({coverage: modelCoverage(days), totals: modelTotals(days)}));
        """, USAGE)
        self.assertEqual(result["coverage"], {"used": 2, "known": 1})
        self.assertEqual(result["totals"], [{"id": "claude-sonnet-5-5", "tokens": 50}])


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class ChartViewLimitsTest(unittest.TestCase):
    NOW = 1_800_000_000
    H = 3600
    D = 86400
    MAX_HISTORY = 35 * 86400

    def view(self, range_index, default_view, asked):
        """The view the chart card shows for an asked [start, end], and its limits."""
        return run_js(f"""
            const limits = chartLimits({range_index}, {json.dumps(default_view)}, {self.NOW}, {self.MAX_HISTORY});
            console.log(JSON.stringify({{limits: limits, view: clampChartView({asked[0]}, {asked[1]}, limits)}}));
        """)

    def test_five_hours_zooms_out_to_the_window_only(self):
        window = [self.NOW - 2 * self.H, self.NOW + 3 * self.H]
        result = self.view(0, window, [self.NOW - 10 * self.H, self.NOW + 10 * self.H])
        self.assertEqual(result["view"], window)

    def test_five_hours_zooms_in_to_half_an_hour(self):
        window = [self.NOW - 2 * self.H, self.NOW + 3 * self.H]
        result = self.view(0, window, [self.NOW, self.NOW + 60])
        self.assertEqual(result["view"][1] - result["view"][0], 1800)
        self.assertEqual(result["view"][0] + result["view"][1], 2 * self.NOW + 60)

    def test_five_hours_pans_only_inside_the_window(self):
        window = [self.NOW - 2 * self.H, self.NOW + 3 * self.H]
        before = self.view(0, window, [self.NOW - 4 * self.H, self.NOW - 3 * self.H])["view"]
        after = self.view(0, window, [self.NOW + 5 * self.H, self.NOW + 6 * self.H])["view"]
        self.assertEqual(before, [window[0], window[0] + self.H])
        self.assertEqual(after, [window[1] - self.H, window[1]])

    def test_several_accounts_windows_stay_reachable(self):
        # Two accounts' 5-hour windows together cover 8 hours: the default view must stay reachable.
        both = [self.NOW - 5 * self.H, self.NOW + 3 * self.H]
        result = self.view(0, both, [self.NOW - 20 * self.H, self.NOW + 20 * self.H])
        self.assertEqual(result["view"], both)

    def test_one_week_zooms_between_a_day_and_the_weekly_window(self):
        week = [self.NOW - 3 * self.D, self.NOW + 4 * self.D]
        wide = self.view(1, week, [self.NOW - 30 * self.D, self.NOW + 30 * self.D])["view"]
        narrow = self.view(1, week, [self.NOW, self.NOW + self.H])["view"]
        self.assertEqual(wide, week)
        self.assertEqual(narrow[1] - narrow[0], self.D)

    def test_one_week_pans_only_inside_the_weekly_window(self):
        week = [self.NOW - 3 * self.D, self.NOW + 4 * self.D]
        result = self.view(1, week, [self.NOW - 10 * self.D, self.NOW - 8 * self.D])
        self.assertEqual(result["view"], [week[0], week[0] + 2 * self.D])

    def test_one_month_zooms_between_three_days_and_thirty_days(self):
        log = [self.NOW - 20 * self.D, self.NOW]
        wide = self.view(2, log, [self.NOW - 60 * self.D, self.NOW + 60 * self.D])["view"]
        narrow = self.view(2, log, [self.NOW - self.D, self.NOW])["view"]
        self.assertEqual(wide, [self.NOW - 30 * self.D, self.NOW])
        self.assertEqual(narrow, [self.NOW - 3 * self.D, self.NOW])

    def test_one_month_pans_only_inside_the_last_thirty_days(self):
        log = [self.NOW - 20 * self.D, self.NOW]
        result = self.view(2, log, [self.NOW - 40 * self.D, self.NOW - 35 * self.D])
        self.assertEqual(result["view"], [self.NOW - 30 * self.D, self.NOW - 25 * self.D])

    def test_a_short_month_log_keeps_its_own_view(self):
        # A day of measurements: the default view is narrower than the usual 3-day zoom limit.
        log = [self.NOW - self.D, self.NOW]
        result = self.view(2, log, log)
        self.assertEqual(result["view"], log)

    def test_unknown_window_falls_back_to_the_range_length(self):
        result = self.view(1, None, [self.NOW - 30 * self.D, self.NOW])
        self.assertEqual(result["limits"]["lo"], self.NOW - 7 * self.D)
        self.assertEqual(result["view"], [self.NOW - 7 * self.D, self.NOW])

    def test_a_broken_asked_view_falls_back_to_the_widest_view(self):
        window = [self.NOW - 2 * self.H, self.NOW + 3 * self.H]
        result = run_js(f"""
            const limits = chartLimits(0, {json.dumps(window)}, {self.NOW}, {self.MAX_HISTORY});
            console.log(JSON.stringify([clampChartView(NaN, 5, limits), clampChartView(10, 10, limits)]));
        """)
        self.assertEqual(result, [window, window])


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class BarCriticalWeeklyTest(unittest.TestCase):
    NOW = "2026-12-15T12:00:00Z"
    RESET = "2026-12-15T16:19:00Z"   # 4 h 19 min after NOW

    def critical(self, provider):
        return run_js(f"""
            const r = criticalWeekly({json.dumps(provider)}, Date.parse("{self.NOW}"), 90);
            console.log(JSON.stringify(r ? r.window.resets_at : null));
        """, BAR)

    def weekly(self, **fields):
        w = {"id": "weekly", "percent": 95, "resets_at": self.RESET}
        w.update(fields)
        return {"id": "claude", "windows": [{"id": "session", "percent": 55}, w]}

    def test_below_the_threshold_keeps_the_percentages(self):
        self.assertIsNone(self.critical(self.weekly(percent=89.9)))

    def test_at_the_threshold_shows_the_reset(self):
        self.assertEqual(self.critical(self.weekly(percent=90)), self.RESET)

    def test_a_passed_or_missing_reset_keeps_the_percentages(self):
        self.assertIsNone(self.critical(self.weekly(reset_passed=True)))
        self.assertIsNone(self.critical(self.weekly(resets_at="2026-12-15T11:59:00Z")))
        self.assertIsNone(self.critical(self.weekly(resets_at=None)))

    def test_an_unknown_offline_or_stale_value_keeps_the_old_behaviour(self):
        self.assertIsNone(self.critical(self.weekly(percent=None)))
        self.assertIsNone(self.critical(self.weekly(percent=None, offline=True)))
        self.assertIsNone(self.critical(self.weekly(stale=True)))
        stale_provider = self.weekly()
        stale_provider["stale"] = True
        self.assertIsNone(self.critical(stale_provider))

    def test_a_critical_session_window_alone_does_not_count(self):
        self.assertIsNone(self.critical({"id": "codex", "windows": [
            {"id": "session", "percent": 99, "resets_at": self.RESET},
            {"id": "weekly", "percent": 40, "resets_at": self.RESET}]}))

    def test_time_left_formats(self):
        result = run_js(f"""
            const now = Date.parse("{self.NOW}");
            const m = 60000;
            console.log(JSON.stringify([
                leftParts(now + (2 * 1440 + 4 * 60 + 30) * m, now),
                leftParts(now + (4 * 60 + 19) * m, now),
                leftParts(now + 45 * m, now),
                leftParts(now + 30 * 1000, now),
                leftParts(now + 60 * m, now)
            ].map(parts => parts.map(p => p.value + p.unit).join(" "))));
        """, BAR)
        self.assertEqual(result, ["2d 4h", "4h 19m", "45m", "1m", "1h 0m"])

    def test_plan_names_are_capitalized(self):
        result = run_js("""
            console.log(JSON.stringify(["max", "plus", "Pro", " team ", "", null, undefined, 5].map(planName)));
        """, BAR)
        self.assertEqual(result, ["Max", "Plus", "Pro", "Team", "", "", "", ""])


WIDGET = os.path.join(ROOT, "plugin", "KotaWidget.qml")
# English source text in, QString.arg out: the lowest %N takes the value
TR_STUB = """
    const I18n = {trFor: (_plugin, text) => text};
    String.prototype.arg = function (value) {
        const numbers = (this.match(/%\\d+/g) || []).map(p => +p.slice(1));
        if (!numbers.length)
            return String(this);
        return this.split("%" + Math.min(...numbers)).join(String(value));
    };
"""


def widget_functions(*names):
    """The QML file's JS functions with these names, ready to run in Node."""
    with open(WIDGET, encoding="utf-8") as f:
        source = f.read()
    out = []
    for name in names:
        start = source.index(f"    function {name}(")
        end = source.index("\n    }\n", start) + len("\n    }\n")
        out.append(source[start:end])
    return TR_STUB + "\n".join(out)


def run_widget(names, body):
    with tempfile.NamedTemporaryFile("w", suffix=".js", encoding="utf-8", delete=False) as f:
        f.write(widget_functions(*names))
    try:
        return run_js(body, f.name)
    finally:
        os.unlink(f.name)


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class WidgetTextTest(unittest.TestCase):
    def test_token_counts_agree_in_number(self):
        result = run_widget(["compactTokens", "fmtTokens"], """
            console.log(JSON.stringify([0, 1, 2, 999, 1500, 2500000, null].map(fmtTokens)));
        """)
        self.assertEqual(result, ["0 tokens", "1 token", "2 tokens", "999 tokens", "2k tokens", "2.5M tokens", ""])

    def test_window_lengths_read_as_modifiers(self):
        # "the 5-hour window", never "the 5 hours window"
        result = run_widget(["spanName"], """
            console.log(JSON.stringify([
                spanName({window_seconds: 5 * 3600}),
                spanName({window_seconds: 7 * 86400}),
                spanName({window_seconds: 86400}),
                spanName({window_seconds: 0, label: "5h"})
            ]));
        """)
        self.assertEqual(result, ["5-hour", "7-day", "1-day", "5h"])

    def test_sources_are_named_in_words(self):
        result = run_widget(["sourceName"], """
            console.log(JSON.stringify(["api", "statusline", "rollout", "app-server", "other", "", undefined].map(sourceName)));
        """)
        self.assertEqual(result, ["API", "status line", "session log", "app server", "other", "", ""])


if __name__ == "__main__":
    unittest.main()
