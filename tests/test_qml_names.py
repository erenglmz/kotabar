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


if __name__ == "__main__":
    unittest.main()
