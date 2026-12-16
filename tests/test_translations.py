"""The plugin's strings and tr.json agree (offline, no shell needed).

Every I18n.trFor("kotaBar", "...") call in the QML and JS has a Turkish entry, every entry is used,
both sides carry the same %N placeholders, and no visible text is written without I18n.
"""
import json
import re
import unittest
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent / "plugin"
TABLE = PLUGIN / "translations" / "tr.json"
CALL = re.compile(r'I18n\.trFor\(')
STRING = re.compile(r'I18n\.trFor\("kotaBar",\s*"((?:[^"\\]|\\.)*)"')
PLACEHOLDER = re.compile(r'%(\d+)')
# A visible property given a literal word: text the user reads without a translation. Brand names
# and font probes ("Ag") are the only literals allowed.
LITERAL = re.compile(r'\b(text|title|subtitle|label|labelText|placeholderText|tooltipText|tooltip|description|details)'
                     r'"?\s*:\s*"([^"]*[A-Za-z]{2,}[^"]*)"')
ALLOWED_LITERALS = {"Ag", "Claude", "Codex"}


def sources():
    return sorted(p for p in PLUGIN.rglob("*") if p.suffix in (".qml", ".js"))


def unescape(text):
    return text.encode().decode("unicode_escape") if "\\" in text else text


def used_strings():
    """{source text: [file names]} for every trFor call."""
    out = {}
    for path in sources():
        for text in STRING.findall(path.read_text(encoding="utf-8")):
            out.setdefault(unescape(text), []).append(path.name)
    return out


def table():
    return json.loads(TABLE.read_text(encoding="utf-8"))


class TranslationTest(unittest.TestCase):
    def test_entries_have_the_dux_shape(self):
        # { "source": { "source": "translation" } }: Dux looks the term up inside its own bucket
        bad = [key for key, entry in table().items()
               if not isinstance(entry, dict) or list(entry) != [key] or not isinstance(entry[key], str)]
        self.assertEqual(bad, [])

    def test_every_string_has_turkish(self):
        entries = table()
        missing = [f"{', '.join(sorted(set(files)))}: {text}" for text, files in used_strings().items()
                   if not (entries.get(text) or {}).get(text)]
        self.assertEqual(missing, [])

    def test_no_unused_entries(self):
        used = used_strings()
        self.assertEqual([key for key in table() if key not in used], [])

    def test_placeholders_match(self):
        wrong = []
        for key, entry in table().items():
            value = entry.get(key, "") if isinstance(entry, dict) else ""
            if sorted(PLACEHOLDER.findall(key)) != sorted(PLACEHOLDER.findall(value)):
                wrong.append(f"{key} → {value}")
        self.assertEqual(wrong, [])

    def test_placeholders_are_numbered_from_one(self):
        # QString.arg fills the lowest number first: a gap would put a value in the wrong place
        wrong = []
        for text in used_strings():
            numbers = sorted({int(n) for n in PLACEHOLDER.findall(text)})
            if numbers != list(range(1, len(numbers) + 1)):
                wrong.append(text)
        self.assertEqual(wrong, [])

    def test_trFor_uses_the_literal_plugin_id_and_a_literal_string(self):
        # A variable in either place hides the string from this test and from translators
        for path in sources():
            source = path.read_text(encoding="utf-8")
            calls = len(CALL.findall(source))
            self.assertEqual(len(STRING.findall(source)), calls, path.name)

    def test_range_buttons_do_not_read_as_other_units(self):
        # "1h" is an hour to a Turkish reader, not a week (hafta); a month's "1a" reads as a minute's "dk"
        # neighbour at best. The chart's buttons name the unit with its own letters, apart from the number.
        entries = table()
        names = {key: entries[key][key] for key in ("5h", "1w", "1mo")}
        self.assertEqual(names, {"5h": "5 sa", "1w": "1 hf", "1mo": "1 ay"})

    def test_no_untranslated_literal_text(self):
        found = []
        for path in sources():
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                if line.lstrip().startswith("//"):
                    continue
                for _prop, text in LITERAL.findall(line):
                    if text not in ALLOWED_LITERALS:
                        found.append(f"{path.name}:{number}: {text}")
        self.assertEqual(found, [])


if __name__ == "__main__":
    unittest.main()
