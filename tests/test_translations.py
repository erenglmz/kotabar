"""Every user-facing string in the QML has a Turkish entry in tr.json (offline, no shell needed)."""
import json
import re
import unittest
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent / "plugin"
STRING = re.compile(r'I18n\.trFor\("kotaBar",\s*"((?:[^"\\]|\\.)*)"')


class TranslationTest(unittest.TestCase):
    def test_every_string_has_turkish(self):
        table = json.loads((PLUGIN / "translations" / "tr.json").read_text(encoding="utf-8"))
        missing = []
        for qml in sorted(PLUGIN.glob("*.qml")):
            for text in STRING.findall(qml.read_text(encoding="utf-8")):
                text = text.encode().decode("unicode_escape") if "\\" in text else text
                entry = table.get(text)
                if not isinstance(entry, dict) or not entry.get(text):
                    missing.append(f"{qml.name}: {text}")
        self.assertEqual(missing, [])

    def test_trFor_uses_the_literal_plugin_id(self):
        for qml in sorted(PLUGIN.glob("*.qml")):
            self.assertNotRegex(qml.read_text(encoding="utf-8"), r"I18n\.trFor\((?!\"kotaBar\")", qml.name)


if __name__ == "__main__":
    unittest.main()
