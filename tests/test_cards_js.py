"""Layout rules of plugin/KotaCards.js, run with Node when it is installed."""
import json
import os
import re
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


def card_types():
    """The card types' default sizes and bounds, read from KotaCardTypes.qml (Dux's DashMetrics
    values filled in)."""
    metrics = {"DashMetrics.maximumGridColumns": 8, "DashMetrics.maximumGridRows": 8,
               "DashMetrics.defaultGridColumns": 6, "DashMetrics.defaultTabRows": 5}
    with open(TYPES, encoding="utf-8") as f:
        source = f.read()
    body = source[source.index("readonly property var types:"):source.index("function forTab(")]
    out = []
    for block in re.split(r'\n        \{\n', body)[1:]:
        spec = {"type": re.search(r'"type": "([^"]+)"', block).group(1)}
        for key in ("w", "h", "minW", "minH", "maxW", "maxH"):
            value = re.search(rf'"{key}": ([\w.]+)', block).group(1)
            spec[key] = int(value) if value.isdigit() else metrics[value]
        out.append(spec)
    return out


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class CardsLayoutTest(unittest.TestCase):
    def test_every_card_type_is_read(self):
        self.assertEqual([t["type"] for t in card_types()],
                         ["limit", "limit-chart", "agents", "agents-canvas",
                          "usage", "usage-total", "usage-streak"])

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

    def test_every_card_size_fits_every_panel_width(self):
        # Every type at every size its bounds allow, on panels of 3 to 8 columns: resolve keeps the
        # size, packing clamps only the width to the panel, and the slot has room on the panel.
        result = run_js("""
            const defs = %s;
            const problems = [];
            for (const d of defs) {
                if (!(1 <= d.minW && d.minW <= d.w && d.w <= d.maxW && d.minH <= d.h && d.h <= d.maxH))
                    problems.push([d.type, "default outside bounds"]);
                if (d.minW > 3)
                    problems.push([d.type, "wider than the narrowest panel"]);
                for (let w = d.minW; w <= d.maxW; w++)
                    for (let h = d.minH; h <= d.maxH; h++)
                        for (let columns = 3; columns <= 8; columns++) {
                            const card = resolve(defs, [{id: d.type + "#1", w: w, h: h}])[0];
                            if (card.w !== w || card.h !== h)
                                problems.push([d.type, w, h, "resized to", card.w, card.h]);
                            const layout = packCards([card], [0], columns, 800, 8, 96, false);
                            const slot = layout.slots[0];
                            if (slot.cols !== Math.min(w, columns) || slot.rows !== h || slot.col + slot.cols > columns
                                    || !(slot.w > 0) || !(slot.h > 0) || slot.x + slot.w > 800.001)
                                problems.push([d.type, w, h, columns, slot]);
                        }
            }
            console.log(JSON.stringify(problems));
        """ % json.dumps(card_types()))
        self.assertEqual(result, [])

    def test_sizes_that_only_leave_a_card_empty_or_unreadable_are_not_allowed(self):
        # Each bound below removed sizes that looked broken on screen: wider Limit cards show the same
        # rows with longer bars, a chart under three columns has no title or percentage labels, a list of agents
        # floats in an empty card, and a streak in three columns fills half of it.
        bounds = {t["type"]: (t["minW"], t["minH"], t["maxW"], t["maxH"]) for t in card_types()}
        self.assertEqual(bounds["limit"], (1, 1, 3, 2))
        self.assertEqual(bounds["limit-chart"], (3, 2, 4, 3))
        self.assertEqual(bounds["agents"], (1, 1, 4, 4))
        self.assertEqual(bounds["usage-streak"], (1, 1, 2, 2))

    def test_a_saved_card_larger_than_its_bounds_is_drawn_at_the_largest_allowed_size(self):
        result = run_js("""
            const defs = %s;
            const saved = [{id: "limit#1", w: 4, h: 2}, {id: "limit-chart#1", w: 2, h: 4},
                           {id: "agents#1", w: 8, h: 8}, {id: "usage-streak#1", w: 3, h: 2}];
            console.log(JSON.stringify(resolve(defs, saved).map(c => [c.id, c.w, c.h])));
        """ % json.dumps(card_types()))
        self.assertEqual(result, [["limit#1", 3, 2], ["limit-chart#1", 3, 3], ["agents#1", 4, 4],
                                  ["usage-streak#1", 2, 2]])

    def test_removed_and_unknown_saved_cards_are_skipped(self):
        result = run_js("""
            const defs = %s;
            const removed = [{id: "limit-reset#1", w: 1, h: 2, col: 0, row: 0},
                             {id: "usage-models", w: 3, h: 2},
                             {id: "unknown#1", w: 8, h: 64}];
            const known = {id: "limit#2", w: 2, h: 2, col: 1, row: 0};
            console.log(JSON.stringify([
                resolve(defs, removed.concat([known])),
                resolve(defs, removed)
            ]));
        """ % json.dumps(card_types()))
        self.assertEqual(result, [[{"id": "limit#2", "w": 2, "h": 2, "col": 1, "row": 0}], []])

    def test_mixed_cards_never_overlap(self):
        result = run_js("""
            const defs = %s;
            let seed = 7;
            const rand = n => (seed = (seed * 1103515245 + 12345) %% 2147483648) %% n;
            const problems = [];
            for (let round = 0; round < 300; round++) {
                const columns = 3 + rand(6);
                const cards = [];
                const count = 1 + rand(8);
                for (let i = 0; i < count; i++) {
                    const d = defs[rand(defs.length)];
                    const card = {id: d.type + "#" + (i + 1), w: d.minW + rand(d.maxW - d.minW + 1),
                                  h: d.minH + rand(d.maxH - d.minH + 1)};
                    if (rand(2)) {
                        card.col = rand(columns);
                        card.row = rand(6);
                    }
                    cards.push(card);
                }
                const placed = resolve(defs, cards);
                const cells = packCells(placed, placed.map((c, i) => i), columns).cells;
                for (let i = 0; i < cells.length; i++) {
                    const a = cells[i];
                    if (a.col < 0 || a.col + a.cols > columns)
                        problems.push([round, "outside", a]);
                    for (let j = i + 1; j < cells.length; j++) {
                        const b = cells[j];
                        if (a.col < b.col + b.cols && b.col < a.col + a.cols && a.row < b.row + b.rows && b.row < a.row + a.rows)
                            problems.push([round, "overlap", a, b]);
                    }
                }
            }
            console.log(JSON.stringify(problems));
        """ % json.dumps(card_types()))
        self.assertEqual(result, [])

    def test_a_damaged_saved_place_is_placed_anew(self):
        result = run_js("""
            const defs = [{type: "limit", w: 1, h: 1, minW: 1, minH: 1, maxW: 4, maxH: 2}];
            const out = resolve(defs, [{id: "limit#1", col: 0, row: 1000000}, {id: "limit#2", col: 1.5, row: 0},
                                       {id: "limit#3", col: 2, row: 3}]);
            console.log(JSON.stringify(out.map(c => [c.col ?? null, c.row ?? null])));
        """)
        self.assertEqual(result, [[None, None], [None, None], [2, 3]])

    def test_usage_grid_is_centered_at_its_existing_size(self):
        spec = next(t for t in card_types() if t["type"] == "usage")
        sizes = [(w, h) for w in range(spec["minW"], spec["maxW"] + 1) for h in range(spec["minH"], spec["maxH"] + 1)]
        self.assertEqual(sizes, [(2, 2), (2, 3), (3, 2), (3, 3)])
        result = run_js("""
            // Cells of 128×96 with gaps of 8; the card's padding (12) and its header (32 - 8) taken off
            console.log(JSON.stringify(%s.map(([w, h]) => {
                const width = w * 136 - 8 - 24, height = h * 104 - 8 - 24 - 24;
                return Object.assign(gridLayout(width, height, 4), {width, height});
            })));
        """ % json.dumps(sizes), USAGE)
        # Preserve the square sizes from before the period figures were removed.
        self.assertEqual([r["side"] for r in result], [27, 30, 27, 48])
        for size, r in zip(sizes, result):
            with self.subTest(size=size):
                self.assertEqual(r["gridWidth"], r["side"] * 7 + 24)
                self.assertEqual(r["gridHeight"], r["side"] * 5 + 16)
                self.assertLessEqual(abs(2 * r["x"] + r["gridWidth"] - r["width"]), 1)
                self.assertLessEqual(abs(2 * r["y"] + r["gridHeight"] - r["height"]), 1)
                self.assertNotIn("figures", r)

    def test_usage_grid_survives_a_card_without_room(self):
        result = run_js("console.log(JSON.stringify(gridLayout(10, 0, 4)));", USAGE)
        self.assertEqual((result["side"], result["x"], result["y"]), (0, 0, 0))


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


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class BarAccountsTest(unittest.TestCase):
    """Settings → Bar: which accounts the pill shows and how they are told apart."""

    @staticmethod
    def account(aid, session, weekly, **fields):
        windows = [{"id": "session", "percent": session}, {"id": "weekly", "percent": weekly}]
        acct = {"id": "claude", "account": {"id": aid, "name": aid}, "windows": windows}
        acct.update(fields)
        return acct

    def hidden(self, p, hidden_ids=None, hide_unused=False, busy=False):
        return run_js(f"""
            console.log(JSON.stringify(hiddenFromBar({json.dumps(p)}, {json.dumps(hidden_ids)},
                {json.dumps(hide_unused)}, {json.dumps(busy)})));
        """, BAR)

    def test_the_bar_shows_every_account_by_default(self):
        self.assertFalse(self.hidden(self.account("main", 0, 0)))
        self.assertFalse(self.hidden(self.account("main", 40, 10), []))
        self.assertFalse(self.hidden(self.account("main", 40, 10), None))

    def test_an_account_switched_off_is_hidden_and_the_others_stay(self):
        main, alt = self.account("main", 40, 10), self.account("alt", 40, 10)
        self.assertTrue(self.hidden(alt, ["alt"]))
        self.assertFalse(self.hidden(main, ["alt"]))

    def test_a_broken_saved_list_hides_nothing(self):
        result = run_js("""
            console.log(JSON.stringify([null, "alt", {"0": "alt"}, 5, [5, null, "", "alt", "alt"]].map(cleanHiddenIds)));
        """, BAR)
        self.assertEqual(result, [[], [], [], [], ["alt"]])

    def test_an_account_without_account_info_is_known_by_its_provider(self):
        p = {"id": "codex", "windows": [{"id": "session", "percent": 3}]}
        self.assertTrue(self.hidden(p, ["codex"]))
        self.assertFalse(self.hidden(p, ["claude"]))

    def test_unused_accounts_are_hidden_only_when_asked(self):
        idle = self.account("alt", 0, 0)
        self.assertFalse(self.hidden(idle, [], hide_unused=False))
        self.assertTrue(self.hidden(idle, [], hide_unused=True))

    def test_unused_means_zero_or_unknown_on_both_windows(self):
        for session, weekly in ((0, 0), (None, None), (0, None), (None, 0), (0.4, 0)):
            self.assertTrue(self.hidden(self.account("alt", session, weekly), [], True), (session, weekly))
        for session, weekly in ((1, 0), (0, 1), (0.6, 0), (55, 20)):
            self.assertFalse(self.hidden(self.account("alt", session, weekly), [], True), (session, weekly))

    def test_an_account_with_no_windows_is_unused(self):
        self.assertTrue(self.hidden({"id": "codex", "windows": []}, [], True))
        self.assertTrue(self.hidden({"id": "codex"}, [], True))

    def test_an_offline_account_keeps_its_place_on_the_bar(self):
        p = {"id": "claude", "windows": [{"id": "session", "percent": None, "offline": True}]}
        self.assertFalse(self.hidden(p, [], True))

    def test_other_windows_do_not_make_an_account_used(self):
        p = self.account("alt", 0, 0)
        p["windows"].append({"id": "weekly:opus", "percent": 80})
        self.assertTrue(self.hidden(p, [], True))

    def test_a_running_agent_keeps_an_unused_account_but_not_a_switched_off_one(self):
        idle = self.account("alt", 0, 0)
        self.assertFalse(self.hidden(idle, [], True, busy=True))
        self.assertTrue(self.hidden(idle, ["alt"], True, busy=True))

    def test_accounts_of_one_provider_get_different_marks(self):
        def marks(*names):
            return run_js(f"console.log(JSON.stringify(accountMarks({json.dumps(list(names))})));", BAR)
        self.assertEqual(marks("main", "alt"), ["M", "A"])
        self.assertEqual(marks("work", "Wasp", "home"), ["Wo", "Wa", "Ho"])
        self.assertEqual(marks("Claude", "Claude 2"), ["C1", "C2"])
        self.assertEqual(marks("same", "same"), ["S1", "S2"])
        self.assertEqual(marks("öğe", "ada"), ["Ö", "A"])
        self.assertEqual(marks("", ""), ["1", "2"])


class BarSettingsSourceTest(unittest.TestCase):
    """The old per-provider switches are gone: accounts have the only on/off switch."""

    def source(self, name):
        with open(os.path.join(ROOT, "plugin", name), encoding="utf-8") as f:
            return f.read()

    def test_the_old_provider_switches_are_never_read(self):
        for name in ("KotaDaemon.qml", "KotaSettings.qml", "KotaWidget.qml"):
            code = "\n".join(line for line in self.source(name).splitlines() if not line.lstrip().startswith("//"))
            self.assertNotIn("claudeEnabled", code, name)
            self.assertNotIn("codexEnabled", code, name)

    def test_the_helper_starts_with_no_provider_disabled(self):
        # An empty --disable also clears the list an earlier start with an off switch left in config.json
        self.assertIn('"watch", "--disable", ""]', self.source("KotaDaemon.qml"))

    def test_the_bar_settings_are_read_where_the_page_writes_them(self):
        for key in ("barHidden", "barHideUnused", "barBusyColor", "barAccountMark"):
            self.assertIn(f'"{key}"', self.source("KotaSettings.qml"), key)
            self.assertIn(f'"{key}"', self.source("KotaWidget.qml"), key)

    def test_the_bar_defaults_keep_todays_look(self):
        widget = self.source("KotaWidget.qml")
        self.assertIn('loadData("barHideUnused", false) === true', widget)
        self.assertIn('loadData("barBusyColor", true) !== false', widget)
        self.assertIn('loadData("barAccountMark", false) === true', widget)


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

    def test_a_count_that_rounds_to_a_thousand_k_reads_as_millions(self):
        # 999 600 used to read "1000k"; as a lower bound it is still below a million
        result = run_widget(["compactTokens"], """
            console.log(JSON.stringify([
                compactTokens(999499), compactTokens(999500), compactTokens(999501),
                compactTokens(999600, 1), compactTokens(999600, 1, true),
                compactTokens(1000000), compactTokens(1000001), compactTokens(0)
            ]));
        """)
        self.assertEqual(result, ["999k", "1.0M", "1.0M", "1.0M", "999.6k", "1.0M", "1.0M", "0"])

    def test_default_million_precision_changes_when_tenths_round_to_ten(self):
        result = run_widget(["compactTokens"], """
            console.log(JSON.stringify([
                9949999, 9950000, 9950001, 9960000, 9999999, 10000000, 10000001,
                99499999, 99500000, 99500001, 99960000
            ].map(count => compactTokens(count))));
        """)
        self.assertEqual(result, [
            "9.9M", "10M", "10M", "10M", "10M", "10M", "10M",
            "99M", "100M", "100M", "100M"
        ])

    def test_million_precision_preserves_explicit_decimals_and_lower_bounds(self):
        result = run_widget(["compactTokens"], """
            console.log(JSON.stringify([
                compactTokens(9960000, 1),
                compactTokens(9999999, undefined, true),
                compactTokens(10000000, undefined, true),
                compactTokens(10000001, undefined, true),
                compactTokens(99960000, undefined, true)
            ]));
        """)
        self.assertEqual(result, ["10.0M", "9.9M", "10M", "10M", "99M"])

    def test_agent_summary_never_counts_zero_workers(self):
        result = run_widget(["shortModel", "agentLeads", "agentSummary"], """
            const lead = label => ({kind: "claude", model_label: label});
            const worker = {kind: "claude", parent: "x", model_label: "Haiku 4.5"};
            const codex = {kind: "codex", model_label: "GPT-6.2 Sol"};
            console.log(JSON.stringify([
                agentSummary([]),
                agentSummary([codex]),
                agentSummary([codex, worker]),
                agentSummary([lead("Opus 5.5")]),
                agentSummary([lead("Opus 5.5"), worker, worker]),
                agentSummary([lead("Opus 5.5"), lead("Sonnet 5.5")]),
                agentSummary([lead("A"), lead("B"), lead("C")]),
                agentSummary([lead("A"), lead("B"), lead("C"), worker])
            ]));
        """)
        self.assertEqual(result, ["", "1 agent", "2 agents", "Opus 5.5", "Opus 5.5 + 2",
                                  "Opus 5.5 + Sonnet 5.5", "3 sessions", "3 sessions + 1"])

    def test_time_left_in_the_panel_rounds_up_as_on_the_bar(self):
        result = run_widget(["untilText"], """
            const now = Date.parse("2026-12-15T10:00:00Z");
            const at = s => new Date(now + s * 1000).toISOString();
            console.log(JSON.stringify([at(20), at(60), at(61), at(2 * 3600 + 10 * 60 + 20), at(-30), at(86400), "bad"].map(untilText)));
        """)
        self.assertEqual(result, ["1 min", "1 min", "2 min", "2 h 11 min", "0 min", "1 d 0 h", ""])

    def test_limit_default_pairs_each_account_with_its_own_chart(self):
        # One row per account: the limit card at the left, a chart of only that account at the right;
        # one account stacks them; the layout fits the panel it comes with, and no card overlaps.
        result = run_js("""
            const defs = %s;
            const out = {};
            for (const n of [0, 1, 2, 3, 4, 5, 10]) {
                const accounts = Array.from({length: n}, (_, i) => "acc" + i);
                const items = limitDefaultLayout(accounts);
                const size = defaultPanelSize("limit", accounts);
                const cards = resolve(defs, items);
                const cells = packCells(cards, cards.map((c, i) => i), size.columns).cells;
                const rowsOf = items.map(i => i.row);
                const problems = [];
                cells.forEach((a, i) => {
                    if (a.col !== items[i].col || a.row !== items[i].row || a.cols !== items[i].w || a.rows !== items[i].h)
                        problems.push(["moved", items[i].id]);
                    if (a.col + a.cols > size.columns || a.row + a.rows > size.rows)
                        problems.push(["outside", items[i].id]);
                    cells.forEach((b, j) => {
                        if (j > i && a.col < b.col + b.cols && b.col < a.col + a.cols && a.row < b.row + b.rows && b.row < a.row + a.rows)
                            problems.push(["overlap", items[i].id, items[j].id]);
                    });
                });
                // every chart shows the account of the limit card in its row
                const chartMismatch = items.filter(c => c.id.startsWith("limit-chart#")).filter(chart =>
                    items.find(l => l.id === "limit#" + chart.id.split("#")[1]).account !== chart.account);
                out[n] = {
                    problems: problems,
                    chartMismatch: chartMismatch.length,
                    chartAccounts: items.filter(c => c.id.startsWith("limit-chart#")).map(c => c.account),
                    limitAccounts: items.filter(c => c.id.startsWith("limit#")).map(c => c.account),
                    size: size,
                    rows: Math.max(...items.map(i => i.row + i.h))
                };
            }
            console.log(JSON.stringify(out));
        """ % json.dumps(card_types()))
        for n, entry in result.items():
            self.assertEqual(entry["problems"], [], n)
            self.assertEqual(entry["chartMismatch"], 0, n)
            self.assertNotIn("all", entry["chartAccounts"], n)
            self.assertLessEqual(entry["size"]["rows"], 8, n)
            self.assertEqual(entry["size"]["rows"], entry["rows"], n)
        # no account yet: one stacked pair on the default account
        self.assertEqual(result["0"]["limitAccounts"], [""])
        self.assertEqual(result["0"]["size"], {"columns": 3, "rows": 4})
        self.assertEqual(result["1"]["chartAccounts"], ["acc0"])
        self.assertEqual(result["1"]["size"], {"columns": 3, "rows": 4})
        # several accounts: side by side, two rows each, at most four accounts (eight rows)
        self.assertEqual(result["2"]["size"], {"columns": 6, "rows": 4})
        self.assertEqual(result["3"]["size"], {"columns": 6, "rows": 6})
        self.assertEqual(result["4"]["chartAccounts"], ["acc0", "acc1", "acc2", "acc3"])
        self.assertEqual(result["10"]["limitAccounts"], ["acc0", "acc1", "acc2", "acc3"])
        self.assertEqual(result["10"]["size"], {"columns": 6, "rows": 8})

    def test_limit_default_follows_the_account_count(self):
        # The default is a function of the accounts alone, so a Limit tab with no saved layout takes
        # the new layout when an account is added or removed.
        result = run_js("""
            const ids = n => limitDefaultLayout(Array.from({length: n}, (_, i) => "a" + i)).map(i => i.id);
            console.log(JSON.stringify([ids(1), ids(2), ids(1)]));
        """)
        self.assertEqual(result[0], ["limit#1", "limit-chart#1"])
        self.assertEqual(result[1], ["limit#1", "limit-chart#1", "limit#2", "limit-chart#2"])
        self.assertEqual(result[2], result[0])

    def test_pano_usage_agent_defaults(self):
        result = run_js("""
            const defs = %s;
            // the test's definitions carry no options, so the account is read from the layout itself
            const place = items => resolve(defs, items).map((c, i) => [c.id, c.w, c.h, c.col, c.row, items[i].account ?? null]);
            console.log(JSON.stringify({
                pano: place(defaultLayout("pano", ["first", "second", "third"])),
                panoSize: defaultPanelSize("pano", ["first", "second"]),
                panoNone: defaultLayout("pano", [])[0].account,
                usage: place(defaultLayout("usage", ["first"])),
                usageSize: defaultPanelSize("usage", []),
                agent: defaultLayout("agent", []),
                agentSize: defaultPanelSize("agent", []),
                support: [defaultLayout("support", []), defaultPanelSize("support", [])]
            }));
        """ % json.dumps(card_types()))
        self.assertEqual(result["pano"], [["limit#1", 3, 2, 0, 0, "first"], ["limit-chart#1", 3, 2, 0, 2, "first"],
                                          ["agents#1", 2, 4, 3, 0, None]])
        self.assertEqual(result["panoSize"], {"columns": 5, "rows": 4})
        self.assertEqual(result["panoNone"], "")
        self.assertEqual(result["usage"], [["usage#1", 3, 3, 0, 0, None], ["usage-streak#1", 2, 1, 3, 0, None],
                                           ["usage-total#1", 2, 2, 3, 1, None]])
        self.assertEqual(result["usageSize"], {"columns": 5, "rows": 3})
        self.assertEqual(result["agent"], [{"id": "agents-canvas#1"}])
        self.assertIsNone(result["agentSize"])
        self.assertEqual(result["support"], [None, None])

    def test_card_types_build_their_defaults_from_the_accounts(self):
        with open(TYPES, encoding="utf-8") as f:
            source = f.read()
        self.assertIn("KotaCards.defaultLayout(tabId, accountIds)", source)
        self.assertIn("KotaCards.defaultPanelSize(tabId, accountIds)", source)
        self.assertIn("accountIds = accounts.map(a => a.value)", source)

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

    def test_limit_tooltips_show_age_and_staleness_without_sources(self):
        result = run_widget(["windowTip", "windowLabel", "spanName", "windowStale", "pctText", "measuredAgo"], """
            const now = Date.parse("2026-12-20T10:02:00Z");
            const base = {id: "session", percent: 4, measured_at: "2026-12-20T10:00:00Z"};
            const provider = {stale: true, measured_at: base.measured_at};
            console.log(JSON.stringify([
                ...["api", "statusline", "rollout", "app-server", "unknown"].map(source =>
                    windowTip({...base, source, stale: false}, provider)),
                windowTip(base, provider),
                windowTip({...base, stale: true}, {}),
                windowTip({...base, offline: true}, provider),
                windowTip({...base, percent: null, reset_passed: true}, provider),
                windowTip({id: "session", percent: 4, stale: true}, {})
            ]));
        """)
        fresh = "5-hour: 4% · 2 min ago"
        stale = "5-hour: 4% · stale · 2 min ago"
        self.assertEqual(result, [fresh] * 5 + [stale, stale, "5-hour: Offline",
                         "5-hour: Reset · waiting for a new value", "5-hour: 4% · stale"])

    def test_unused_windows_show_zero_and_explain_first_use_only_in_tooltips(self):
        result = run_widget(["windowDetail", "windowTip", "windowLabel", "spanName", "windowStale",
                             "pctText", "measuredAgo", "agoText"], """
            const now = Date.parse("2026-12-20T10:02:00Z"), ageShowMinutes = 10;
            const untilText = () => "2 h", clockText = () => "12:00";
            const windows = [
                {id: "session", window_seconds: 18000, percent: 0, not_started: true},
                {id: "weekly", window_seconds: 604800, percent: 0, not_started: true},
                {id: "session", percent: 0, resets_at: "x"},
                {id: "session", percent: null, offline: true},
                {id: "session", percent: null, reset_passed: true}
            ];
            console.log(JSON.stringify(["codex", "claude"].map(id => windows.map(w =>
                [windowDetail(w, {id}), windowTip(w, {id})]))));
        """)
        expected = [["", "5-hour: 0% · The 5-hour window starts on first use"],
                    ["", "Weekly: 0% · The 7-day window starts on first use"],
                    ["2 h  →  12:00", "5-hour: 0%"],
                    ["Offline · no current value", "5-hour: Offline"],
                    ["Reset · waiting for a new value", "5-hour: Reset · waiting for a new value"]]
        self.assertEqual(result, [expected, expected])

    def test_stale_age_is_never_hidden_even_for_a_recent_or_missing_timestamp(self):
        result = run_widget(["agoText", "measuredAgo"], """
            const now = Date.parse("2026-12-20T10:02:00Z"), ageShowMinutes = 10;
            const at = "2026-12-20T10:00:00Z";
            console.log(JSON.stringify([agoText(at, false), agoText(at, true), agoText(null, true)]));
        """)
        self.assertEqual(result, ["", "last known · 2 min ago", "stale"])

    def test_period_labels_are_short_and_estimated_periods_are_marked(self):
        label = qml_binding(qml_source("cards", "KotaUsageTotalCard.qml"), "periodLabel")
        result = run_js(TR_STUB + label + """
            let period = "current", kota = {claudeGrid: {renewal_source: "profile"}};
            const labels = [periodLabel()];
            kota.claudeGrid.renewal_source = "resubscribed";
            labels.push(periodLabel());
            period = "today";
            labels.push(periodLabel());
            period = "week";
            labels.push(periodLabel());
            console.log(JSON.stringify(labels));
        """)
        self.assertEqual(result, ["~This period", "This period", "Today", "Last 7 days"])


def qml_source(*parts):
    with open(os.path.join(ROOT, "plugin", *parts), encoding="utf-8") as f:
        return f.read()


def qml_function(source, name):
    """A top-level JS function of a QML component."""
    start = source.index(f"    function {name}(")
    return source[start:source.index("\n    }\n", start) + len("\n    }\n")]


def qml_binding(source, name):
    """A top-level `property <type> <name>: {...}` block, as a JS function `name()`."""
    head = re.search(rf"^    (?:readonly )?property \w+ {name}: \{{\n", source, re.M)
    return f"function {name}() {{\n" + source[head.end():source.index("\n    }\n", head.end())] + "\n}\n"


def qml_expression(source, name):
    """The one-line expression of `property <type> <name>: <expression>`."""
    return re.search(rf"^    (?:readonly )?property \w+ {name}: (.+)$", source, re.M).group(1)


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class BarWindowsTest(unittest.TestCase):
    def selected(self, windows):
        widget = qml_source("KotaWidget.qml")
        return run_js(qml_function(widget, "barWindows") + """
            const critAt = 90;
            const windows = %s;
            console.log(JSON.stringify(barWindows({windows}).map(w => [w.id, w.percent])));
        """ % json.dumps(windows), BAR)

    def test_reset_session_and_noncritical_weekly_show_only_session(self):
        for session in ({"id": "session", "percent": 0},
                        {"id": "session", "percent": None, "reset_passed": True}):
            with self.subTest(session=session):
                for percent in (33, 89.9):
                    self.assertEqual(self.selected([session, {"id": "weekly", "percent": percent}]), [["session", 0]])

    def test_reset_session_and_critical_weekly_show_both(self):
        session = {"id": "session", "percent": None, "reset_passed": True}
        for percent in (90, 92):
            self.assertEqual(self.selected([session, {"id": "weekly", "percent": percent}]),
                             [["session", 0], ["weekly", percent]])

    def test_weekly_only_plan_shows_weekly(self):
        self.assertEqual(self.selected([{"id": "weekly", "percent": 33}]), [["weekly", 33]])

    def test_unknown_session_does_not_fall_back_to_weekly(self):
        self.assertEqual(self.selected([{"id": "session", "percent": None},
                                        {"id": "weekly", "percent": 33}]), [["session", None]])

    def test_offline_reset_session_stays_withheld(self):
        self.assertEqual(self.selected([{"id": "session", "percent": None, "reset_passed": True, "offline": True},
                                        {"id": "weekly", "percent": None, "offline": True}]), [["session", None]])
        self.assertEqual(self.selected([{"id": "weekly", "percent": None, "offline": True}]), [["weekly", None]])


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class BarAgentLogoTest(unittest.TestCase):
    """A running agent's account without a logo of its own on the bar gets one."""

    def off_bar(self, providers, nodes, hidden=(), hide_unused=False):
        names = ("accountId", "nodeAccount", "flatten", "runningNodes", "accountBusy", "barWindows",
                 "barHidden", "shownProviders", "offBarProviders")
        widget = qml_source("KotaWidget.qml")
        nodes = [dict({"status": "running"}, **n) for n in nodes]
        return run_js("""
            const KotaBar = {hiddenFromBar: hiddenFromBar};
            const critAt = 90, providers = %s, agTree = %s, barHiddenIds = %s, barHideUnused = %s;
            const agRunning = agTree.length;
            %s
            console.log(JSON.stringify(offBarProviders()));
        """ % (json.dumps(providers), json.dumps(nodes), json.dumps(list(hidden)), json.dumps(hide_unused),
               "\n".join(qml_function(widget, name) for name in names)), BAR)

    @staticmethod
    def account(aid, percent=None, provider="claude"):
        windows = [] if percent is None else [{"id": "session", "percent": percent}]
        return {"id": provider, "account": {"id": aid}, "windows": windows}

    def test_a_hidden_account_does_not_hide_another_accounts_agent(self):
        providers = [self.account("claude", 40), self.account("alt")]
        agent = {"kind": "claude", "account": "alt"}
        self.assertEqual(self.off_bar(providers, [agent], hidden=["claude"]), ["claude"])
        # also beside the other account's logo, which does not pulse for this agent
        self.assertEqual(self.off_bar(providers, [agent]), ["claude"])
        # an unused account is not hidden while its agent runs
        self.assertEqual(self.off_bar(providers, [agent], hidden=["claude"], hide_unused=True), ["claude"])

    def test_no_extra_logo_for_a_switched_off_or_shown_account(self):
        providers = [self.account("claude", 40), self.account("alt")]
        self.assertEqual(self.off_bar(providers, [{"kind": "claude", "account": "alt"}], hidden=["alt"]), [])
        self.assertEqual(self.off_bar(providers, [{"kind": "claude"}], hidden=["claude"]), [])
        self.assertEqual(self.off_bar(providers, [{"kind": "claude"}]), [])

    def test_an_agent_of_no_followed_account_is_decided_by_the_provider(self):
        worker = {"kind": "codex"}
        claude = self.account("claude", 40)
        self.assertEqual(self.off_bar([claude], [worker]), ["codex"])
        codex = self.account("codex", 40, "codex")
        self.assertEqual(self.off_bar([claude, codex], [worker]), [])
        self.assertEqual(self.off_bar([claude, codex], [worker], hidden=["codex"]), [])


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class AccountOrderTest(unittest.TestCase):
    """The default layouts follow Settings → Accounts, not the state's provider-by-provider order."""

    def test_default_layouts_follow_the_settings_order(self):
        result = run_js("""
            const ids = inAccountOrder(["claude", "c2", "c3", "c4", "codex"], ["codex", "claude", "c2", "c3", "c4"]);
            console.log(JSON.stringify({
                pano: defaultLayout("pano", ids)[0].account,
                limit: limitDefaultLayout(ids).filter(i => i.id.startsWith("limit#")).map(i => i.account),
                unlisted: inAccountOrder(["a", "new", "b"], ["b", "gone", "a"]),
                unread: inAccountOrder(["claude", "codex"], [])
            }));
        """)
        self.assertEqual(result["pano"], "codex")
        self.assertEqual(result["limit"], ["codex", "claude", "c2", "c3"])
        self.assertEqual(result["unlisted"], ["b", "a", "new"])
        self.assertEqual(result["unread"], ["claude", "codex"])

    def test_card_types_order_the_account_ids(self):
        build = qml_function(qml_source("cards", "KotaCardTypes.qml"), "buildAccountIds")
        result = run_js("""
            const KotaCards = {inAccountOrder: inAccountOrder};
            const accountKey = JSON.stringify([["claude", "main"], ["codex", "Codex"]]);
            const orderKey = JSON.stringify(["codex", "claude"]);
            let accountIds = [];
            %s
            buildAccountIds();
            console.log(JSON.stringify(accountIds));
        """ % build)
        self.assertEqual(result, ["codex", "claude"])

    def test_the_widget_reads_the_order_and_leaves_the_bars_alone(self):
        widget = qml_source("KotaWidget.qml")
        self.assertIn('"accounts", "--json"]', qml_function(widget, "loadAccountOrder"))
        self.assertIn("onAccountSetChanged: loadAccountOrder()", widget)
        self.assertNotIn("accountOrder", qml_function(widget, "shownProviders"))


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class ChartCurrentWindowTest(unittest.TestCase):
    NOW = 1_800_000_000
    D = 86400

    def kept(self, points, reset):
        return run_js(f"""
            console.log(JSON.stringify(currentWindowPoints({json.dumps(points)}, {reset}, {self.NOW},
                7 * 86400).map(pt => pt[1])));
        """)

    def test_an_accounts_previous_week_is_not_drawn_with_its_current_one(self):
        reset = self.NOW + 4 * self.D
        old = [self.NOW - 4 * self.D, 90, reset - 7 * self.D, "api"]
        new = [self.NOW - 2 * self.D, 10, reset + 60, "api"]
        unnamed = [self.NOW - self.D, 20, None, "api"]
        self.assertEqual(self.kept([old, new, unnamed], reset), [10])
        # no reset in the latest reading: a logged reset still ahead identifies the week
        self.assertEqual(self.kept([old, new], "NaN"), [10])
        # the week has ended and nothing of the next one is known
        self.assertEqual(self.kept([old], self.NOW - 3 * self.D), [])

    def test_both_window_ranges_filter_per_account(self):
        self.assertIn("if (rangeIndex < 2)\n            points = KotaCards.currentWindowPoints(h, resetOf(p),",
                      qml_source("cards", "KotaLimitChartCard.qml"))

    def test_range_and_account_settings_determine_the_window_and_header(self):
        card = qml_source("cards", "KotaLimitChartCard.qml")
        names = ("rangeIndex", "windowId", "rangeNames", "allAccounts", "accounts", "accountName", "headerDetail")
        bindings = "\n".join(f"const {name} = {qml_expression(card, name)};" for name in names)
        result = run_js(TR_STUB + qml_function(card, "accountLabel") + """
            const providers = [{id: "claude", name: "Claude"}, {id: "codex", name: "Codex"},
                {id: "other", name: "Claude"}];
            const accountChoices = [{value: "all", text: "All accounts"},
                {value: "claude", text: "Claude"}, {value: "other", text: "Claude (2)"}];
            const kota = {
                providers,
                limitProviderFor: id => id ? providers.find(p => p.id === id) : providers[0],
                accountId: p => p.id,
                cardAccountName: p => p.name
            };
            function header(widgetOptions) {
                %s
                return [rangeIndex, windowId, headerDetail];
            }
            console.log(JSON.stringify([
                header({}),
                header({range: "5h", account: "claude", w: 3}),
                header({range: "1w", account: "codex", w: 3}),
                header({range: "1m", account: "claude", w: 4}),
                header({range: "1w", account: "all", w: 2}),
                header({range: "invalid", account: ""}),
                header({range: "1m", account: "removed"}),
                header({range: "5h", account: "other"})
            ]));
        """ % bindings)
        self.assertEqual(result, [[0, "session", "5h · All accounts"],
                                  [0, "session", "5h · Claude"],
                                  [1, "weekly", "1 week · Codex"],
                                  [2, "weekly", "1 month · Claude"],
                                  [1, "weekly", "1 week · All accounts"],
                                  [0, "session", "5h · Claude"],
                                  [2, "weekly", "1 month"],
                                  [0, "session", "5h · Claude (2)"]])
        self.assertIn("accountChoices: registry.chartAccountChoices", qml_source("cards", "KotaCardTypes.qml"))


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class CardTextTest(unittest.TestCase):
    def test_meter_rows_reserve_detail_height_only_when_present(self):
        card = qml_source("cards", "KotaLimitCard.qml")
        functions = "".join(qml_function(card, name) for name in ("detailFor", "meterRowHeight"))
        result = run_js(functions + """
            const mediumProbe = {implicitHeight: 16}, smallProbe = {implicitHeight: 12};
            const Theme = {spacingXS: 4}, DashMetrics = {meterBarThickness: 6};
            const provider = {}, kota = {windowDetail: w => w.detail};
            const windows = [{detail: ""}, {detail: "2 h"}];
            console.log(JSON.stringify(windows.map(meterRowHeight)));
        """)
        self.assertEqual(result, [26, 42])

    def test_usage_grid_has_no_period_figures(self):
        source = qml_source("cards", "KotaUsageCard.qml")
        self.assertIn("UsageData.gridLayout(body.width, body.height, gap)", source)
        self.assertNotIn("component Figure", source)
        self.assertNotIn('I18n.trFor("kotaBar", "Tokens")', source)
        self.assertNotIn('I18n.trFor("kotaBar", "Active days")', source)
        self.assertNotIn("UsageData.totals", source)

    def test_the_streak_cards_active_days_are_a_minimum_when_days_have_no_record(self):
        source = qml_source("cards", "KotaUsageStreakCard.qml")
        self.assertIn('daysAtLeast: atLeast || (daysUnrecorded ? "≥" : "")', source)
        self.assertIn(".arg(card.daysAtLeast + card.activeDays)", source)
        self.assertIn('cell.state === "norecord"', qml_expression(source, "daysUnrecorded"))

    def side(self, windows, rings_shown):
        card = qml_source("cards", "KotaLimitCard.qml")
        functions = "".join(qml_function(card, name) for name in ("shortLabel", "known", "sideText"))
        return run_js(TR_STUB + functions + """
            const kota = {pctText: n => n + "%%", untilText: () => "2 h", windowLabel: w => w.id};
            console.log(JSON.stringify(%s.map(w => sideText(w, %s))));
        """ % (json.dumps(windows), json.dumps(rings_shown)))

    def test_the_side_line_of_an_offline_window_says_offline(self):
        windows = [{"id": "session", "percent": None, "offline": True, "resets_at": "x"},
                   {"id": "weekly", "percent": None, "offline": True},
                   {"id": "session", "percent": 5, "resets_at": "x"},
                   {"id": "session", "percent": 5, "resets_at": "x", "reset_passed": True},
                   {"id": "session", "percent": 5}]
        self.assertEqual(self.side(windows, True),
                         ["5h · Offline", "Weekly · Offline", "5h · 2 h", "5h · Reset", ""])

    def test_without_rings_the_side_line_carries_the_percentage(self):
        windows = [{"id": "session", "percent": 67, "resets_at": "x"},
                   {"id": "weekly", "percent": 12, "not_started": True},
                   {"id": "weekly", "percent": None},
                   {"id": "session", "percent": None, "offline": True}]
        self.assertEqual(self.side(windows, False),
                         ["5h · 67% · 2 h", "Weekly · 12%", "Weekly · —", "5h · Offline"])

    def test_the_full_reason_for_an_empty_limit_card(self):
        reason = qml_binding(qml_source("cards", "KotaLimitCard.qml"), "emptyReason")
        result = run_js(TR_STUB + reason + """
            let kota = {state: {}, errorText: () => "the whole error"}, provider = null, widgetOptions = {};
            const out = [emptyReason()];
            widgetOptions = {account: "gone"};
            out.push(emptyReason());
            provider = {};
            out.push(emptyReason());
            console.log(JSON.stringify(out));
        """)
        self.assertEqual(result, ["No Claude or Codex login found", "Account not found", "the whole error"])

    def test_the_helper_path_is_decoded(self):
        # A folder with a space or a non-ASCII letter comes percent-encoded in the plugin's URL
        for name in ("KotaDaemon.qml", "KotaWidget.qml", "KotaSettings.qml"):
            expression = qml_expression(qml_source(name), "helperPath")
            result = run_js("""
                const Qt = {resolvedUrl: () => ({toString: () => "file:///opt/a%%20b/%%C3%%B6/kotabar.py"})};
                console.log(JSON.stringify(%s));
            """ % expression)
            self.assertEqual(result, "/opt/a b/ö/kotabar.py", name)


if __name__ == "__main__":
    unittest.main()
