"""Layout rules of plugin/KotaCards.js, run with Node when it is installed."""
import json
import os
import shutil
import subprocess
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CARDS = os.path.join(ROOT, "plugin", "KotaCards.js")
TYPES = os.path.join(ROOT, "plugin", "cards", "KotaCardTypes.qml")
USAGE = os.path.join(ROOT, "plugin", "cards", "KotaUsageData.js")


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


if __name__ == "__main__":
    unittest.main()
