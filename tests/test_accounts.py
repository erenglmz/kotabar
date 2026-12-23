"""Accounts: the list, discovery and several logins of one provider. Run: python3 -m unittest discover -s tests

Fake home folder; no request can go out (expired Claude tokens, no claude/codex on PATH, closed proxy).
"""
import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))
HELPER = os.path.join(HERE, "..", "plugin", "helper", "kotabar.py")

import accounts  # noqa: E402
import claude  # noqa: E402


def write(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write(obj if isinstance(obj, str) else json.dumps(obj))


def claude_login(folder, uid="u-1", email="a@example.com", plan="pro", profile=None):
    write(os.path.join(folder, ".credentials.json"),
          {"claudeAiOauth": {"accessToken": "SECRET-TOKEN", "subscriptionType": plan,
                             "expiresAt": int((time.time() - 3600) * 1000)}})
    write(profile or os.path.join(folder, ".claude.json"),
          {"oauthAccount": {"accountUuid": uid, "emailAddress": email}})


def codex_login(folder, email="c@example.com", plan="plus"):
    claims = {"email": email, "https://api.openai.com/auth": {"chatgpt_plan_type": plan}}
    body = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
    write(os.path.join(folder, "auth.json"),
          {"tokens": {"access_token": "SECRET-CODEX", "account_id": "acc-1", "id_token": f"h.{body}.s"}})


class ConfigTest(unittest.TestCase):
    def test_no_list_means_default_accounts(self):
        self.assertEqual([a["id"] for a in accounts.from_config({})], ["claude", "codex"])
        self.assertTrue(all(a["dir"] == "" and a["enabled"] for a in accounts.from_config({})))

    def test_bad_entries_are_dropped_or_defaulted(self):
        got = accounts.from_config({"accounts": [
            {"id": "claude", "provider": "claude", "color": "#ff0000"},     # hex: not a theme color
            {"id": "claude", "provider": "claude"},                          # duplicate id
            {"id": "x", "provider": "gemini"},                               # unknown provider
            {"id": "../evil", "provider": "codex"},                          # id becomes a file name
            {"id": "claude-alt", "provider": "claude", "name": " Alt ", "dir": "~/.claude-alt",
             "color": "blue", "enabled": False},
        ]})
        self.assertEqual([a["id"] for a in got], ["claude", "claude-alt"])
        self.assertEqual(got[0]["color"], "orange")
        self.assertEqual((got[1]["name"], got[1]["color"], got[1]["enabled"]), ("Alt", "blue", False))

    def test_empty_list_follows_nothing(self):
        self.assertEqual(accounts.from_config({"accounts": []}), [])

    def test_id_comes_from_the_folder_name(self):
        self.assertEqual(accounts.folder_label("/h/.claude-alt", "claude"), "alt")
        self.assertEqual(accounts.folder_label("/h/.codex_work/", "codex"), "work")
        self.assertEqual(accounts.folder_label("/h/profiles/second", "claude"), "second")

    def test_new_id_is_unique_and_safe(self):
        first = accounts.new_id("claude", "İş Hesabı!", set())
        second = accounts.new_id("claude", "İş Hesabı!", {first})
        self.assertRegex(first, r"^claude-[a-f0-9]{32}$")
        self.assertNotEqual(first, second)
        self.assertEqual(accounts._clean({"id": second, "provider": "claude"})["id"], second)

    def test_observation_file_per_account(self):
        with mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": "/run/x"}, clear=False):
            os.environ.pop("KOTABAR_CLAUDE_OBSERVATION", None)
            self.assertEqual(claude.observation_path(), "/run/x/claude-usage.json")
            self.assertEqual(claude.observation_path("claude-alt"), "/run/x/claude-usage.claude-alt.json")


class Home(unittest.TestCase):
    """A fake home folder with the default Claude/Codex folders inside it."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="kotabar-acc-")
        self.state = os.path.join(self.root, "state")
        bindir = os.path.join(self.root, "bin")
        os.makedirs(bindir)
        os.symlink(sys.executable, os.path.join(bindir, "python3"))
        self.env = {"HOME": self.root, "PATH": bindir, "XDG_STATE_HOME": self.state,
                    "XDG_CACHE_HOME": os.path.join(self.root, "cache"), "XDG_RUNTIME_DIR": self.root,
                    "HTTPS_PROXY": "http://127.0.0.1:9", "https_proxy": "http://127.0.0.1:9"}
        self.main = os.path.join(self.root, ".claude")
        self.alt = os.path.join(self.root, ".claude-alt")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def run_cmd(self, *args, env=None, stdin=None):
        return subprocess.run([sys.executable, "-I", "-B", HELPER, *args], env=env or self.env, input=stdin,
                              capture_output=True, text=True, timeout=20)

    def listing(self):
        r = self.run_cmd("accounts", "--json")
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)


class DiscoveryTest(Home):
    def test_finds_logged_in_folders_not_yet_followed(self):
        claude_login(self.main, uid="u-main", email="main@example.com",
                     profile=os.path.join(self.root, ".claude.json"))   # default: profile next to the folder
        claude_login(self.alt, uid="u-alt", email="alt@example.com")
        os.makedirs(os.path.join(self.root, ".claude-empty"))           # no login: not offered
        codex_login(os.path.join(self.root, ".codex"))
        data = self.listing()
        by = {a["id"]: a for a in data["accounts"]}
        self.assertEqual((by["claude"]["email"], by["claude"]["plan"]), ("main@example.com", "pro"))
        self.assertEqual((by["codex"]["email"], by["codex"]["plan"]), ("c@example.com", "plus"))
        self.assertEqual([(f["provider"], f["path"], f["email"]) for f in data["found"]],
                         [("claude", os.path.realpath(self.alt), "alt@example.com")])
        self.assertEqual(data["colors"], list(accounts.ACCENTS))
        self.assertNotIn("SECRET", json.dumps(data))

    def test_same_login_twice_is_marked(self):
        claude_login(self.main, uid="same", profile=os.path.join(self.root, ".claude.json"))
        claude_login(self.alt, uid="same")
        found = self.listing()["found"]
        self.assertEqual(found[0]["duplicate_of"], "claude")
        result = self.run_cmd("accounts", "add", "claude", self.alt)
        self.assertEqual(result.returncode, 0, result.stderr)
        aid = result.stdout.strip()
        acc = {a["id"]: a for a in self.listing()["accounts"]}
        self.assertEqual(acc[aid]["duplicate_of"], "claude")


class CommandTest(Home):
    def test_accounts_json_accepts_non_object_codex_claims(self):
        write(os.path.join(self.root, ".codex", "auth.json"),
              {"tokens": {"account_id": "acc-1", "id_token": "h.W10.s"}})
        acc = next(a for a in self.listing()["accounts"] if a["provider"] == "codex")
        self.assertTrue(acc["logged_in"])
        self.assertIsNone(acc["email"])
        self.assertIsNone(acc["plan"])

    def test_add_set_remove(self):
        claude_login(self.alt)
        r = self.run_cmd("accounts", "add", "claude", self.alt, "--name", "Alt", "--color", "blue")
        self.assertEqual(r.returncode, 0, r.stderr)
        aid = r.stdout.strip()
        self.assertEqual(self.run_cmd("accounts", "add", "claude", self.alt).returncode, 1)   # already followed
        self.assertEqual(self.run_cmd("accounts", "add", "claude", self.root).returncode, 1)  # no login there
        self.assertEqual(self.run_cmd("accounts", "set", aid, "--color", "#123456").returncode, 2)
        self.assertEqual(self.run_cmd("accounts", "set", aid, "--enabled", "false",
                                      "--name", "Second").returncode, 0)
        acc = {a["id"]: a for a in self.listing()["accounts"]}
        self.assertEqual(list(acc), ["claude", "codex", aid])
        self.assertEqual((acc[aid]["name"], acc[aid]["enabled"]), ("Second", False))
        self.assertEqual(self.run_cmd("accounts", "remove", aid).returncode, 0)
        self.assertEqual([a["id"] for a in self.listing()["accounts"]], ["claude", "codex"])
        self.assertEqual(self.run_cmd("accounts", "remove", "nope").returncode, 1)

    def test_same_name_in_another_folder_does_not_reuse_removed_id(self):
        other = os.path.join(self.root, "profiles", ".claude-alt")
        claude_login(self.alt, uid="u-alt")
        claude_login(other, uid="u-other")
        first = self.run_cmd("accounts", "add", "claude", self.alt, "--name", "Work")
        self.assertEqual(first.returncode, 0, first.stderr)
        old_id = first.stdout.strip()
        self.assertEqual(self.run_cmd("accounts", "remove", old_id).returncode, 0)

        second = self.run_cmd("accounts", "add", "claude", other, "--name", "Work")
        self.assertEqual(second.returncode, 0, second.stderr)
        new_id = second.stdout.strip()
        self.assertNotEqual(old_id, new_id)
        by_id = {a["id"]: a for a in self.listing()["accounts"]}
        self.assertNotIn(old_id, by_id)
        self.assertEqual((by_id[new_id]["path"], by_id[new_id]["name"]), (other, "Work"))

    def test_auto_detects_the_provider_and_names_after_the_folder(self):
        work = os.path.join(self.root, ".codex-work")
        codex_login(work)
        r = self.run_cmd("accounts", "add", "auto", work)
        self.assertEqual(r.returncode, 0, r.stderr)
        acc = {a["id"]: a for a in self.listing()["accounts"]}[r.stdout.strip()]
        self.assertEqual((acc["provider"], acc["name"], acc["color"]), ("codex", "work", "teal"))

    def test_symlinked_default_folder_is_not_offered_or_added_twice(self):
        # ~/.claude as a link (e.g. kept in a dotfiles folder): the default account follows it already
        target = os.path.join(self.root, "dotfiles", "claude")
        claude_login(target, profile=os.path.join(self.root, ".claude.json"))
        os.symlink(target, self.main)
        self.assertEqual(self.listing()["found"], [])
        self.assertEqual(self.run_cmd("accounts", "add", "claude", self.main).returncode, 1)
        self.assertEqual([a["id"] for a in self.listing()["accounts"]], ["claude", "codex"])

    def test_default_folder_added_back_keeps_its_id(self):
        claude_login(self.main, profile=os.path.join(self.root, ".claude.json"))
        self.run_cmd("accounts", "remove", "claude")
        self.assertEqual(self.listing()["found"][0]["default"], True)
        r = self.run_cmd("accounts", "add", "claude", self.main)
        self.assertEqual(r.stdout.strip(), "claude")
        self.assertEqual({a["id"]: a["dir"] for a in self.listing()["accounts"]}["claude"], "")


class TwoAccountsTest(Home):
    def observe(self, path, five):
        now = time.time()
        write(path, {"epoch": int(now - 5), "five": five, "seven": 3.0,
                     "five_reset": int(now + 7200), "seven_reset": int(now + 400000)})

    def test_each_account_has_its_own_reading(self):
        claude_login(self.main, uid="u-main", profile=os.path.join(self.root, ".claude.json"))
        claude_login(self.alt, uid="u-alt")
        added = self.run_cmd("accounts", "add", "claude", self.alt, "--name", "Alt", "--color", "blue")
        self.assertEqual(added.returncode, 0, added.stderr)
        aid = added.stdout.strip()
        self.observe(os.path.join(self.root, "claude-usage.json"), 40.0)
        self.observe(os.path.join(self.root, f"claude-usage.{aid}.json"), 70.0)
        r = self.run_cmd("refresh")
        self.assertEqual(r.returncode, 0, r.stderr)
        st = json.loads(self.run_cmd("json").stdout)
        got = [(p["id"], p["account"]["id"], p["account"]["color"], p["windows"][0]["percent"])
               for p in st["providers"]]
        self.assertEqual(got, [("claude", "claude", "orange", 40.0), ("claude", aid, "blue", 70.0)])
        self.assertTrue(os.path.exists(os.path.join(self.state, "kotabar", f"{aid}.json")))
        self.run_cmd("accounts", "set", aid, "--enabled", "false")   # off: not shown
        st = json.loads(self.run_cmd("json").stdout)
        self.assertEqual([p["account"]["id"] for p in st["providers"]], ["claude"])

    def test_statusline_writes_to_its_accounts_file(self):
        claude_login(self.alt)
        added = self.run_cmd("accounts", "add", "claude", self.alt)
        self.assertEqual(added.returncode, 0, added.stderr)
        aid = added.stdout.strip()
        payload = json.dumps({"rate_limits": {"five_hour": {"used_percentage": 61, "resets_at": 1794941400},
                                              "seven_day": {"used_percentage": 9, "resets_at": 1795510800}}})
        r = self.run_cmd("statusline", env={**self.env, "CLAUDE_CONFIG_DIR": self.alt + "/"}, stdin=payload)
        self.assertEqual(r.returncode, 0)
        with open(os.path.join(self.root, f"claude-usage.{aid}.json")) as fh:
            self.assertEqual(json.load(fh)["five"], 61.0)
        self.assertFalse(os.path.exists(os.path.join(self.root, "claude-usage.json")))   # main untouched

    def test_statusline_keeps_a_reset_that_is_left_out(self):
        claude_login(self.alt)
        aid = self.run_cmd("accounts", "add", "claude", self.alt).stdout.strip()
        reset = int(time.time()) + 600
        for pct, at in ((80, reset), (81, None), (3, None)):
            payload = json.dumps({"rate_limits": {"five_hour": {"used_percentage": pct, "resets_at": at}}})
            self.run_cmd("statusline", env={**self.env, "CLAUDE_CONFIG_DIR": self.alt}, stdin=payload)
        with open(os.path.join(self.root, f"claude-usage.{aid}.json")) as fh:
            saved = json.load(fh)
        self.assertEqual((saved["five"], saved["five_reset"]), (81, reset))

    def test_claude_agents_keep_their_account_when_quota_is_disabled(self):
        claude_login(self.alt, uid="u-alt")
        added = self.run_cmd("accounts", "add", "claude", self.alt)
        self.assertEqual(added.returncode, 0, added.stderr)
        aid = added.stdout.strip()
        # A live session of the second account (this test's own process stands in for Claude Code)
        write(os.path.join(self.alt, "sessions", f"{os.getpid()}.json"),
              {"pid": os.getpid(), "sessionId": "s-alt", "status": "busy", "cwd": self.root,
               "statusUpdatedAt": int(time.time() * 1000)})
        self.assertEqual(self.run_cmd("refresh").returncode, 0)
        # Codex workers are found in the real /proc: one running on this computer is not this test's
        def sessions(state):
            return [(n["id"], n["account"]) for n in state["agents"]["tree"] if n["id"].startswith("claude:")]
        self.assertEqual(sessions(json.loads(self.run_cmd("json").stdout)), [("claude:s-alt", aid)])
        # Disabling quota polling leaves the account's live session in the agent tree.
        self.assertEqual(self.run_cmd("accounts", "set", aid, "--enabled", "false").returncode, 0)
        import agents
        for _ in range(agents.MISSING_ROUNDS):     # outlast the grace period for a missing session
            self.assertEqual(self.run_cmd("refresh").returncode, 0)
        state = json.loads(self.run_cmd("json").stdout)
        self.assertNotIn(aid, [p["account"]["id"] for p in state["providers"]])
        self.assertGreaterEqual(state["agents"]["running_count"], 1)
        self.assertEqual(sessions(state), [("claude:s-alt", aid)])

    def test_codex_log_belongs_to_its_folder(self):
        from agents import _most_specific_owner

        items = accounts.from_config({"accounts": [
            {"id": "codex", "provider": "codex", "dir": ""},
            {"id": "codex-work", "provider": "codex", "dir": "/h/.codex-work"}]})
        with mock.patch.dict(os.environ, {"CODEX_HOME": "/h/.codex"}):
            folders = accounts.folders("codex", items)
        self.assertEqual(_most_specific_owner("/h/.codex-work/sessions/2026/r.jsonl", folders, exact=False),
                         "codex-work")
        self.assertEqual(_most_specific_owner("/h/.codex/sessions/r.jsonl", folders, exact=False), "codex")
        self.assertIsNone(_most_specific_owner("/elsewhere/r.jsonl", folders, exact=False))

    def test_watcher_restarts_when_accounts_change(self):
        claude_login(self.alt, uid="u-alt")
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch"], env=self.env,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            import select
            p.stdout.readline()                                     # startup line
            added = self.run_cmd("accounts", "add", "claude", self.alt)
            self.assertEqual(added.returncode, 0, added.stderr)
            aid = added.stdout.strip()
            self.observe(os.path.join(self.root, f"claude-usage.{aid}.json"), 70.0)
            p.stdin.write("look\n")                                 # as the settings page does
            p.stdin.flush()
            deadline = time.time() + 8                              # well before the closed panel's next rounds
            while time.time() < deadline:
                ready, _, _ = select.select([p.stdout], [], [], deadline - time.time())
                if not ready:
                    break
                st = json.loads(p.stdout.readline())
                if any((x.get("account") or {}).get("id") == aid for x in st["providers"]):
                    return
            self.fail("the watcher did not pick up the new account")
        finally:
            p.terminate()
            p.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()
