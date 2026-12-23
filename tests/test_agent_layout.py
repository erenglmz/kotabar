"""The agent canvas's arrangement (plugin/KotaAgents.js), run with Node when it is installed."""
import json
import os
import shutil
import subprocess
import unittest

AGENTS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "plugin", "KotaAgents.js")
STUB = """
    const leaf = (id, status = "running") => ({id, status, children: []});
    const parent = (id, count, status = "running") => ({id, status, children: Array.from({length: count}, (_, i) => leaf(id + i))});
"""


def run_js(body):
    with open(AGENTS, encoding="utf-8") as f:
        source = f.read().replace(".pragma library", "")
    out = subprocess.run(["node", "-e", source + STUB + body], capture_output=True, text=True, timeout=30)
    if out.returncode:
        raise AssertionError(out.stderr)
    return json.loads(out.stdout)


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class AgentLayoutTest(unittest.TestCase):
    def arrangements(self):
        return run_js("""
            const forests = [[parent("a", 3)], [parent("a", 3), parent("b", 6)], [parent("a", 13)], [1, 2, 3, 4, 5].map(i => leaf("l" + i)),
                             [{...parent("a", 2), children: [parent("b", 3), leaf("c")]}, leaf("d")]];
            const out = [];
            for (const tree of forests)
                for (const [w, h] of [[240, 160], [380, 260], [780, 470], [1000, 160]])
                    out.push({...layout(tree, w, h, 124, 90), agents: rows(tree, 0, []).length});
            console.log(JSON.stringify(out));
        """)

    def test_every_agent_has_a_place_of_its_own_inside_the_world(self):
        for a in self.arrangements():
            self.assertEqual(len(a["nodes"]), a["agents"])
            for n in a["nodes"]:
                self.assertTrue(0 <= n["col"] <= a["cols"] - 1 and 0 <= n["row"] < a["rows"], a)
            for i, n in enumerate(a["nodes"]):
                for m in a["nodes"][i + 1:]:
                    self.assertTrue(n["row"] != m["row"] or abs(n["col"] - m["col"]) >= 1, (n, m))

    def test_a_parents_line_never_crosses_an_agent(self):
        for a in self.arrangements():
            for b in a["branches"]:
                last = max(k["row"] for k in b["rows"][-1])
                for n in a["nodes"]:
                    if b["parent"]["row"] < n["row"] < last:
                        self.assertGreaterEqual(abs(n["col"] - b["parent"]["col"]), 0.5)

    def test_several_trees_use_the_height_of_a_narrow_card(self):
        wide, narrow = run_js("""
            const tree = [parent("a", 3), parent("b", 3)];
            console.log(JSON.stringify([layout(tree, 1000, 200, 124, 90), layout(tree, 400, 400, 124, 90)].map(l => [l.cols, l.rows])));
        """)
        self.assertEqual((wide, narrow), ([6, 2], [3, 4]))

    def test_only_the_groups_that_need_it_wrap(self):
        # Three beside six in five columns: the three stay in one row
        rows = run_js("""
            const l = layout([parent("a", 3), parent("b", 6)], 650, 370, 124, 90);
            console.log(JSON.stringify(l.branches.map(b => b.rows.map(r => r.length))));
        """)
        self.assertEqual(rows, [[3], [2, 2, 2]])

    def test_finished_agents_are_left_out_and_an_idle_orchestrator_stays(self):
        ids = run_js("""
            const tree = [parent("idle", 1, "idle"), leaf("quiet", "idle"), {id: "gone", status: "done", children: [leaf("orphan")]}];
            console.log(JSON.stringify([layout(tree, 500, 500, 124, 90).nodes.map(n => n.node.id).sort(), layout([], 500, 500, 124, 90).nodes]));
        """)
        self.assertEqual(ids, [["idle", "idle0", "orphan"], []])

    def test_list_rows_know_which_lines_go_on(self):
        rows = run_js("""
            const tree = [{id: 1, children: [{id: 2, children: [{id: 3}]}, {id: 4}]}];
            console.log(JSON.stringify(rows(tree, 0, []).map(r => [r.node.id, r.depth, r.last, r.rails])));
        """)
        self.assertEqual(rows, [[1, 0, True, []], [2, 1, False, []], [3, 2, True, [True]], [4, 1, True, []]])


if __name__ == "__main__":
    unittest.main()
