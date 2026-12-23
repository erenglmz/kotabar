"""The provider registry: its order, what each row must offer, and that accounts and the watcher
read it."""
import dataclasses
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import accounts  # noqa: E402
import kotabar  # noqa: E402
from providers import REGISTRY  # noqa: E402


class Registry(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = os.path.realpath(tmp.name)
        patcher = mock.patch.dict(os.environ, {"HOME": self.home, "XDG_STATE_HOME": self.home + "/state",
                                               "XDG_CACHE_HOME": self.home + "/cache"}, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_order(self):
        self.assertEqual(list(REGISTRY), ["claude", "codex"])
        self.assertEqual([spec.id for spec in REGISTRY.values()], list(REGISTRY))
        self.assertEqual(accounts.PROVIDERS, ("claude", "codex"))
        self.assertEqual(list(kotabar.PROVIDERS), list(REGISTRY))

    def test_every_row_has_a_complete_collector(self):
        for pid, spec in REGISTRY.items():
            for name in ("signature", "due", "collect", "mark_offline", "mark_online", "view"):
                self.assertTrue(callable(getattr(spec.collector, name, None)), f"{pid}: {name}")
            view = spec.collector.view({"present": True}, 0)
            self.assertEqual((view["id"], view["name"]), (pid, spec.name))
            self.assertIn(spec.color, accounts.ACCENTS)

    def test_account_defaults(self):
        self.assertEqual(accounts.default_accounts(), [
            {"id": "claude", "provider": "claude", "name": "Claude", "dir": "", "color": "orange", "enabled": True},
            {"id": "codex", "provider": "codex", "name": "Codex", "dir": "", "color": "teal", "enabled": True}])
        for pid, spec in REGISTRY.items():
            self.assertEqual((accounts.DEFAULT_NAME[pid], accounts.DEFAULT_COLOR[pid]), (spec.name, spec.color))
        for pid, env in (("claude", "CLAUDE_CONFIG_DIR"), ("codex", "CODEX_HOME")):
            self.assertEqual(accounts.default_dir(pid), os.path.join(self.home, "." + pid))
            with mock.patch.dict(os.environ, {env: "/elsewhere"}):
                self.assertEqual(accounts.default_dir(pid), "/elsewhere")

    def test_accounts_reads_folders_and_logins_from_the_row(self):
        row = dataclasses.replace(
            REGISTRY["codex"], id="other", env_dir="OTHER_HOME", default_dir="~/.other", dir_glob=".other*",
            login_file="login.json", identity=lambda login, folder, default: {"logged_in": True, "uid": login["u"]})
        folder = os.path.join(self.home, ".other-alt")
        os.makedirs(folder)
        with open(os.path.join(folder, "login.json"), "w") as fh:
            json.dump({"u": "u-1"}, fh)
        with mock.patch.dict(REGISTRY, {"other": row}):
            self.assertEqual(accounts.candidate_dirs("other"), [os.path.join(self.home, ".other"), folder])
            self.assertEqual(accounts.identity("other", folder),
                             {"logged_in": True, "email": None, "plan": None, "uid": "u-1"})

    def test_source_passes_the_account_to_the_row(self):
        calls = []
        for pid in list(REGISTRY):
            row = dataclasses.replace(REGISTRY[pid], deps=lambda *a: calls.append(a),
                                      signature=lambda *a: calls.append(a))
            with mock.patch.dict(REGISTRY, {pid: row}):
                for aid, folder in ((pid, ""), (pid + "-b", self.home)):
                    calls.clear()
                    src = kotabar.Source({"id": aid, "provider": pid, "dir": folder})
                    src.deps()
                    src.signature()
                    expected = (folder or None, aid if folder else None)
                    self.assertEqual(calls, [expected, expected])


if __name__ == "__main__":
    unittest.main()
