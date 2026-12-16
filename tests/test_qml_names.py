import glob
import os
import re
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGIN = os.path.join(HERE, "..", "plugin")

# Item properties Qt marks FINAL: declaring one again stops the whole component from loading
# ("Cannot override FINAL property"), so the widget disappears from the bar.
FINAL = {"left", "right", "top", "bottom", "horizontalCenter", "verticalCenter", "baseline",
         "parent", "children", "data", "resources", "anchors", "x", "y", "z", "width", "height"}
DECL = re.compile(r"^\s*(?:readonly\s+|required\s+)*property\s+[\w<>.]+\s+(\w+)", re.M)


class QmlNameTests(unittest.TestCase):
    def test_no_declared_property_shadows_a_final_item_property(self):
        bad = []
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True):
            with open(path, encoding="utf-8") as fh:
                for name in DECL.findall(fh.read()):
                    if name in FINAL:
                        bad.append(f"{os.path.relpath(path, PLUGIN)}: {name}")
        self.assertEqual(bad, [])


def object_blocks(lines, opener):
    """Yield (first line number, text) of every `opener {` block, up to its closing brace."""
    for start, line in enumerate(lines):
        if not re.match(rf"\s*{opener}\s*\{{", line):
            continue
        depth, body = 0, []
        for text in lines[start:]:
            body.append(text)
            depth += text.count("{") - text.count("}")
            if depth <= 0:
                break
        yield start + 1, "\n".join(body)


class QmlTextTests(unittest.TestCase):
    def test_text_sized_by_its_own_implicit_width_never_wraps(self):
        # StyledText wraps at its width by default, and a wrapping text's implicitWidth follows its
        # width: `width: Math.min(implicitWidth, ...)` is then a binding loop (KotaLimitCard.qml:467)
        # and a name squeezed below its natural width breaks in two instead of eliding.
        bad = []
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True):
            with open(path, encoding="utf-8") as fh:
                lines = fh.read().splitlines()
            for number, block in object_blocks(lines, "StyledText"):
                own = "\n".join(line for line in block.splitlines()[1:] if not line.lstrip().startswith("//"))
                if re.search(r"\bwidth:.*(?<![.\w])implicitWidth", own) and "wrapMode: Text.NoWrap" not in own:
                    bad.append(f"{os.path.relpath(path, PLUGIN)}:{number}")
        self.assertEqual(bad, [])

    def test_the_agent_row_never_wraps_its_one_line_texts(self):
        with open(os.path.join(PLUGIN, "KotaWidget.qml"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        start = next(i for i, line in enumerate(lines) if "component AgentRow:" in line)
        end = next(i for i, line in enumerate(lines) if i > start and line.startswith("    component "))
        blocks = list(object_blocks(lines[start:end], "StyledText"))
        self.assertGreaterEqual(len(blocks), 4)
        self.assertEqual([n for n, block in blocks if "wrapMode: Text.NoWrap" not in block and "text: \"└\"" not in block], [])

    def test_the_ring_percentage_fits_inside_the_ring(self):
        # The text box is the gauge's inner disc: a three-digit value would otherwise run into the ring
        with open(os.path.join(PLUGIN, "cards", "KotaLimitCard.qml"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        text = next(block for _, block in object_blocks(lines, "StyledText") if "pctText(cell.win.percent)" in block)
        self.assertIn("width: gauge.discSize", text)
        self.assertIn("height: gauge.discSize", text)

    def test_the_edit_controls_add_button_has_our_own_turkish(self):
        # Dux's own "Add widget" has no Turkish: the panel binds the button's label to ours
        with open(os.path.join(PLUGIN, "KotaPanel.qml"), encoding="utf-8") as fh:
            source = fh.read()
        self.assertRegex(source, r'target: editControls\.actionButtons\[0\]\s+property: "label"\s+'
                                 r'value: I18n\.trFor\("kotaBar", "Add widget"\)')


if __name__ == "__main__":
    unittest.main()
