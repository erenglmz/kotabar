"""End to end: the real `kotabar.py` process, with a fake home folder, without touching the network.

Expired Claude token + no `claude`/`codex` on PATH → no request can go out.
Values come only from local sources (status line observation, Codex log file).
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, "..", "plugin", "helper", "kotabar.py")


class E2E(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="kotabar-e2e-")
        self.claude_dir = os.path.join(self.root, "claude")
        self.codex_dir = os.path.join(self.root, "codex")
        self.state = os.path.join(self.root, "state")
        self.obs = os.path.join(self.root, "claude-usage.json")
        os.makedirs(self.claude_dir)
        os.makedirs(self.codex_dir)
        bindir = os.path.join(self.root, "bin")   # only python3 is available; no claude/codex
        os.makedirs(bindir)
        os.symlink(sys.executable, os.path.join(bindir, "python3"))
        self.env = {
            "HOME": self.root,
            "PATH": bindir,
            "XDG_STATE_HOME": self.state,
            "XDG_CACHE_HOME": os.path.join(self.root, "cache"),
            "XDG_RUNTIME_DIR": self.root,
            "CLAUDE_CONFIG_DIR": self.claude_dir,
            "CODEX_HOME": self.codex_dir,
            "KOTABAR_CLAUDE_OBSERVATION": self.obs,
            # The Codex login is fake; no request may leave: point it at a closed local port (connection refused = network error)
            "HTTPS_PROXY": "http://127.0.0.1:9", "https_proxy": "http://127.0.0.1:9",
        }

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def run_cmd(self, *args):
        return subprocess.run([sys.executable, "-I", "-B", HELPER, *args], env=self.env,
                              capture_output=True, text=True, timeout=20)

    def write(self, path, obj):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write(obj if isinstance(obj, str) else json.dumps(obj))

    def expired_claude_login(self):
        self.write(os.path.join(self.claude_dir, ".credentials.json"),
                   {"claudeAiOauth": {"accessToken": "SECRET-TOKEN", "refreshToken": "SECRET-REFRESH",
                                      "expiresAt": int((time.time() - 3600) * 1000)}})

    def codex_login(self, token="SECRET-CODEX"):
        self.write(os.path.join(self.codex_dir, "auth.json"),
                   {"tokens": {"access_token": token, "account_id": "acc"}})

    def codex_rollout(self, pct, age=30):
        if not os.path.exists(os.path.join(self.codex_dir, "auth.json")):
            self.codex_login()
        now = time.time()
        line = {"timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - age)),
                "type": "event_msg",
                "payload": {"type": "token_count", "rate_limits": {
                    "limit_id": "codex",
                    "primary": {"used_percent": pct, "window_minutes": 300, "resets_at": int(now + 3600)},
                    "secondary": {"used_percent": 20.0, "window_minutes": 10080, "resets_at": int(now + 86400)},
                    "plan_type": "plus"}}}
        self.write(os.path.join(self.codex_dir, "sessions", "2026", "11", "17", "rollout-x.jsonl"),
                   json.dumps(line) + "\n")

    def test_no_logins_shows_nothing(self):
        r = self.run_cmd("refresh")
        self.assertEqual(r.returncode, 0, r.stderr)
        st = json.loads(self.run_cmd("json").stdout)
        self.assertEqual(st["providers"], [])
        self.assertIn("No provider is logged in", self.run_cmd("status").stdout)

    def test_local_sources_only(self):
        self.expired_claude_login()
        now = time.time()
        self.write(self.obs, {"epoch": int(now - 5), "five": 42.0, "seven": 7.0,
                              "five_reset": int(now + 7200), "seven_reset": int(now + 400000)})
        self.codex_rollout(33.0)
        r = self.run_cmd("refresh")
        self.assertEqual(r.returncode, 0, r.stderr)
        st = json.loads(self.run_cmd("json").stdout)
        by = {p["id"]: p for p in st["providers"]}
        c = by["claude"]
        self.assertEqual([(w["id"], w["percent"], w["source"]) for w in c["windows"]],
                         [("session", 42.0, "statusline"), ("weekly", 7.0, "statusline")])
        self.assertEqual(c["error"]["code"], "no_cli")   # no CLI to refresh with, token not sent
        x = by["codex"]
        self.assertEqual(x["windows"][0]["percent"], 33.0)
        self.assertEqual(x["windows"][0]["source"], "rollout")
        self.assertEqual(x["status"], "ok")
        # No file contains the token
        for name in os.listdir(os.path.join(self.state, "kotabar")):
            with open(os.path.join(self.state, "kotabar", name)) as fh:
                self.assertNotIn("SECRET", fh.read())

    def test_corrupt_store_is_survived(self):
        self.codex_rollout(10.0)
        self.write(os.path.join(self.state, "kotabar", "codex.json"), "{bozuk")
        self.write(os.path.join(self.state, "kotabar", "claude.json"), "[]")
        r = self.run_cmd("refresh")
        self.assertEqual(r.returncode, 0, r.stderr)
        st = json.loads(self.run_cmd("json").stdout)
        self.assertEqual([p["id"] for p in st["providers"]], ["codex"])

    def test_store_that_is_not_a_dict_does_not_crash(self):
        self.codex_rollout(10.0)
        r = self.run_cmd("refresh")
        self.assertEqual(r.returncode, 0, r.stderr)
        for name in ("codex", "claude", "agents"):
            self.write(os.path.join(self.state, "kotabar", f"{name}.json"), "[1]")
        r = self.run_cmd("json")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(r.stdout)["agents"]["tree"], [])
        r = self.run_cmd("refresh")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([p["id"] for p in json.loads(self.run_cmd("json").stdout)["providers"]], ["codex"])

    def test_bad_token_never_reaches_logs(self):
        # Trailing newline in the token: Python's header error contains the token; it must not leak
        self.codex_login("SECRET-CODEX\nX")
        self.codex_rollout(10.0)
        r = self.run_cmd("refresh")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("SECRET", r.stderr + r.stdout)
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch"], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(3)
        p.terminate()
        out, err = p.communicate(timeout=5)
        self.assertNotIn("SECRET", out + err)

    def test_state_files_are_private(self):
        self.codex_rollout(10.0)
        os.makedirs(os.path.join(self.state, "kotabar"), exist_ok=True)
        old = os.path.join(self.state, "kotabar", "seen.json")
        self.write(old, {"seen_at": 1})
        os.chmod(old, 0o644)                                    # left over from an older version
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch"], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(3)
        p.terminate()
        p.communicate(timeout=5)
        d = os.path.join(self.state, "kotabar")
        self.assertEqual(os.stat(d).st_mode & 0o777, 0o700)
        for name in os.listdir(d):
            path = os.path.join(d, name)
            self.assertEqual(os.stat(path).st_mode & 0o777, 0o700 if os.path.isdir(path) else 0o600, name)

    def test_disabled_provider_is_hidden_and_not_collected(self):
        self.codex_rollout(10.0)
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch", "--disable", "codex"], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(3)
        p.terminate()
        out, _ = p.communicate(timeout=5)
        for line in out.splitlines():
            self.assertNotIn("codex", [x["id"] for x in json.loads(line)["providers"]])
        self.assertFalse(os.path.exists(os.path.join(self.state, "kotabar", "codex.json")))  # never collected
        st = json.loads(self.run_cmd("json").stdout)            # the other commands obey the setting too
        self.assertEqual(st["providers"], [])
        self.assertIn("disabled: codex", self.run_cmd("status").stdout)
        # The plugin now always starts with an empty --disable: the old provider switch is carried
        # over as the provider's accounts turned off, so Codex is still never queried.
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch", "--disable", ""], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(3)
        p.terminate()
        p.communicate(timeout=5)
        st = json.loads(self.run_cmd("json").stdout)
        self.assertEqual(st["providers"], [])
        self.assertFalse(os.path.exists(os.path.join(self.state, "kotabar", "codex.json")))
        accounts = json.loads(self.run_cmd("accounts", "--json").stdout)["accounts"]
        self.assertEqual([a["enabled"] for a in accounts if a["provider"] == "codex"], [False])
        # Turned back on per account in Settings
        self.run_cmd("accounts", "set", "codex", "--enabled", "true")
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch", "--disable", ""], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(3)
        p.terminate()
        p.communicate(timeout=5)
        st = json.loads(self.run_cmd("json").stdout)
        self.assertEqual([x["id"] for x in st["providers"]], ["codex"])

    def test_watch_emits_and_reacts_to_codex_file(self):
        self.codex_rollout(10.0)
        p = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch"], env=self.env,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            import select

            def next_state(timeout=8):
                ready, _, _ = select.select([p.stdout], [], [], timeout)
                if not ready:
                    self.fail("watcher printed no line")
                return json.loads(p.stdout.readline())

            def codex_pct(st):
                return [p_ for p_ in st["providers"] if p_["id"] == "codex"][0]["windows"][0]["percent"]

            st = next_state()                       # startup: the last known state (may be empty)
            self.assertIn("usage_grid", st)
            while not st["providers"]:
                st = next_state()
            self.assertEqual(codex_pct(st), 10.0)
            p.stdin.write("open\n")                 # the panel opens
            p.stdin.flush()
            t0 = time.time()
            self.codex_rollout(55.0, age=0)         # Codex ran: a newer line
            st = next_state()
            self.assertEqual(codex_pct(st), 55.0)
            self.assertLess(time.time() - t0, 9)    # idle round (6 s) + margin
            self.assertNotIn("usage_grid", st)      # unchanged: not sent again
        finally:
            p.terminate()
            p.communicate(timeout=5)                # reaps the process and closes both pipes

    def test_statusline_wrapper(self):
        payload = json.dumps({"model": {"display_name": "Opus"}, "rate_limits": {
            "five_hour": {"used_percentage": 31, "resets_at": 1794941400},
            "seven_day": {"used_percentage": 4, "resets_at": 1795510800}}})
        user_cmd = ["python3", "-c", "import sys,json;print('benim satirim', json.load(sys.stdin)['model']['display_name'])"]

        def run():
            return subprocess.run([sys.executable, "-I", "-B", HELPER, "statusline", "--", *user_cmd],
                                  input=payload, env=self.env, capture_output=True, text=True, timeout=20)

        r = run()
        self.assertEqual(r.stdout.strip(), "benim satirim Opus")   # the user's status line, unchanged
        with open(self.obs) as fh:
            obs = json.load(fh)
        self.assertEqual((obs["five"], obs["seven"], obs["five_reset"]), (31.0, 4.0, 1794941400))
        first_epoch = obs["epoch"]
        os.utime(self.obs, (0, 0))
        run()                                                    # same value: the file is not rewritten
        self.assertEqual(os.stat(self.obs).st_mtime, 0)
        with open(self.obs) as fh:
            self.assertEqual(json.load(fh)["epoch"], first_epoch)
        # Another idle session's old quota (same window, lower) does not overwrite the file
        stale = json.dumps({"rate_limits": {
            "five_hour": {"used_percentage": 25, "resets_at": 1794941400},
            "seven_day": {"used_percentage": 4, "resets_at": 1795510800}}})
        subprocess.run([sys.executable, "-I", "-B", HELPER, "statusline"], input=stale, env=self.env,
                       capture_output=True, text=True, timeout=20)
        with open(self.obs) as fh:
            self.assertEqual(json.load(fh)["five"], 31.0)
        # Broken input does not bring the status line down; no observation is written
        r = subprocess.run([sys.executable, "-I", "-B", HELPER, "statusline"], input="bozuk",
                           env=self.env, capture_output=True, text=True, timeout=20)
        self.assertEqual(r.returncode, 0)

    def test_follower_mirrors_leader(self):
        self.codex_rollout(12.0)
        leader = subprocess.Popen([sys.executable, "-I", "-B", HELPER, "watch"], env=self.env,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        try:
            line = leader.stdout.readline()
            while '"codex"' not in line:
                line = leader.stdout.readline()
            try:
                out = subprocess.run([sys.executable, "-I", "-B", HELPER, "watch"], env=self.env,
                                     capture_output=True, text=True, timeout=3).stdout
            except subprocess.TimeoutExpired as e:
                out = e.stdout.decode() if isinstance(e.stdout, bytes) else (e.stdout or "")
            first = json.loads(out.splitlines()[0])
            self.assertEqual([p["id"] for p in first["providers"]], ["codex"])
        finally:
            leader.terminate()
            leader.communicate(timeout=5)           # reaps the process and closes its pipe


if __name__ == "__main__":
    unittest.main()
