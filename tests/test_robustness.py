"""Robustness tests: failed state writes, unreadable config/login files, implausible timestamps.
Run: python3 -m unittest discover -s tests

No test touches the real accounts: HOME, XDG_*, CLAUDE_CONFIG_DIR, CODEX_HOME and the observation
file all point into a temporary folder."""
import contextlib
import glob
import io
import json
import os
import shutil
import sys
import tempfile
import time
import unittest
from urllib.error import HTTPError
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import accounts  # noqa: E402
import activity  # noqa: E402
import claude  # noqa: E402
import codex  # noqa: E402
import common  # noqa: E402
import kotabar  # noqa: E402
from common import parse_iso  # noqa: E402

HOUR = 3600
DAY = 86400


class Isolated(unittest.TestCase):
    """Every path the helper reads or writes is inside a temporary folder."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="kotabar-robust-")
        self.claude_dir = os.path.join(self.root, ".claude")
        self.codex_dir = os.path.join(self.root, ".codex")
        os.makedirs(self.claude_dir)
        os.makedirs(self.codex_dir)
        env = {"HOME": self.root, "XDG_STATE_HOME": os.path.join(self.root, "state"),
               "XDG_CACHE_HOME": os.path.join(self.root, "cache"), "XDG_RUNTIME_DIR": self.root,
               "CLAUDE_CONFIG_DIR": self.claude_dir, "CODEX_HOME": self.codex_dir,
               "KOTABAR_CLAUDE_OBSERVATION": os.path.join(self.root, "claude-usage.json")}
        patcher = mock.patch.dict(os.environ, env)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.state = os.path.join(self.root, "state", "kotabar")
        os.makedirs(self.state)
        accounts._last_good.clear()
        activity.reset()
        kotabar._grid_cache.update(key=None, grid=None)

    def tearDown(self):
        accounts._last_good.clear()
        activity.reset()
        kotabar._grid_cache.update(key=None, grid=None)
        shutil.rmtree(self.root, ignore_errors=True)

    @property
    def config(self):
        return os.path.join(self.state, "config.json")

    def write_text(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write(text)

    def read_text(self, path):
        with open(path) as fh:
            return fh.read()


# ---------------------------------------------------------------- finding 1: failed state writes

class WriteJsonTests(Isolated):
    def test_failed_write_leaves_no_temp_file(self):
        target = os.path.join(self.state, "state.json")
        os.makedirs(target)                     # os.replace onto a folder fails (IsADirectoryError)
        with self.assertRaises(OSError):
            common.write_json(target, {"a": 1})
        self.assertEqual(glob.glob(os.path.join(self.state, "*.tmp")), [])

    def test_failed_serialisation_leaves_no_temp_file(self):
        with self.assertRaises(TypeError):
            common.write_json(os.path.join(self.state, "x.json"), {"a": object()})
        self.assertEqual(glob.glob(os.path.join(self.state, "*.tmp")), [])
        self.assertFalse(os.path.exists(os.path.join(self.state, "x.json")))


class PublishTests(Isolated):
    def run_watch(self, rounds, disabled=None):
        """Run the real watch() in this process; the collector loop is replaced by `rounds`, which
        call the publish callback themselves. → (return value, stdout, stderr)."""
        def fake_loop(collectors, stop, interval, wake_gap, after_round=None):
            if "agents" in collectors:            # the local loop; the network loops do nothing
                rounds(after_round)
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(kotabar, "_loop", fake_loop), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = kotabar.watch(disabled=disabled)
        return rc, out.getvalue(), err.getvalue()

    def test_state_write_error_does_not_end_the_watcher_and_is_retried(self):
        target = os.path.join(self.state, "state.json")
        os.makedirs(target)                      # state.json cannot be written
        results = []

        def rounds(publish):
            results.append(publish())
            results.append(publish())            # still failing: logged only once
            os.rmdir(target)                     # writable again
            results.append(publish())

        rc, out, err = self.run_watch(rounds)
        self.assertEqual(rc, 0)
        self.assertEqual(results, [True, True, True])
        self.assertEqual([ln for ln in err.splitlines() if ln.startswith("kotabar: state:")],
                         ["kotabar: state: IsADirectoryError"])
        self.assertTrue(os.path.isfile(target))   # the next round wrote it
        self.assertEqual(glob.glob(os.path.join(self.state, "*.tmp")), [])
        self.assertTrue(out.strip())             # the panel still got the state on stdout

    def test_growing_tokens_wait_for_the_panel_and_the_grid_is_sent_once(self):
        tokens, panels = [0], []
        real = kotabar.Panel

        def view(store, now):
            return {"running_count": 1, "fresh_done": [], "tree": [{"id": "a", "tokens": tokens[0], "children": []}]}

        def rounds(publish):
            for count, word in ((10, b"closed"), (20, b"closed"), (30, b"open"), (30, b"open"), (40, b"open")):
                tokens[0] = count
                panels[0].feed(word)
                publish()

        def panel(*args):
            panels.append(real(*args))
            return panels[-1]

        with mock.patch.object(kotabar.agents, "view", view), mock.patch.object(kotabar, "Panel", panel):
            _, out, _ = self.run_watch(rounds)
        sent = [json.loads(line) for line in out.splitlines()]
        self.assertEqual([s["agents"]["tree"][0]["tokens"] for s in sent], [0, 30, 40])
        self.assertEqual(["usage_grid" in s for s in sent], [True, False, False])

    def test_unreadable_config_does_not_stop_the_watcher_and_is_not_overwritten(self):
        broken = '{"accounts": [{"id": "claude-alt", "provider": "claude", "dir": "/x"}], "disab'
        self.write_text(self.config, broken)
        rc, _, err = self.run_watch(lambda publish: publish(), disabled=["codex"])
        self.assertEqual(rc, 0)
        self.assertIn("kotabar: config: ConfigUnreadable", err)
        self.assertEqual(self.read_text(self.config), broken)

    def test_malformed_disabled_config_still_publishes_initial_status(self):
        for cfg, disabled in (({"disabled": [[], {}, "codex"]}, {"codex"}),
                              ({"disabled": "x"}, set()), ([], set())):
            with self.subTest(cfg=cfg):
                accounts._last_good.clear()
                self.write_text(self.config, json.dumps(cfg))
                rc, out, _ = self.run_watch(lambda publish: None)
                self.assertEqual(rc, 0)
                self.assertIsInstance(json.loads(out.splitlines()[0]), dict)
                self.assertEqual(kotabar.disabled_providers(), disabled)

    def run_watch_providers(self, disabled):
        """Run watch() and return the accounts handed to the network loop."""
        seen = []

        def fake_loop(collectors, stop, interval, wake_gap, after_round=None):
            if "agents" not in collectors:
                seen.append(sorted(collectors))
            else:
                after_round()
        with mock.patch.object(kotabar, "_loop", fake_loop), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            kotabar.watch(disabled=disabled)
        return seen

    def test_disable_argument_picks_providers_when_config_is_unreadable_at_start(self):
        self.write_text(self.config, '{"disabled": ["claude"], "acc')    # broken, no good copy in memory
        self.assertEqual(self.run_watch_providers(["codex"]), [["claude"]])

    def test_readable_config_still_decides_the_providers(self):
        self.write_text(self.config, json.dumps({"disabled": ["claude"]}))
        # set_config applies the argument to the file first, so the config and argument agree here.
        self.assertEqual(self.run_watch_providers(["claude"]), [["codex"]])
        self.write_text(self.config, json.dumps({"disabled": ["claude"]}))
        with mock.patch.object(kotabar, "set_config"):       # the argument alone must not override it
            self.assertEqual(self.run_watch_providers(["codex"]), [["codex"]])

    def test_follower_stops_quietly_when_the_reader_is_gone(self):
        with mock.patch.object(kotabar, "_lock", return_value=None), \
                mock.patch.object(kotabar, "_follow", side_effect=BrokenPipeError):
            self.assertEqual(kotabar.watch(), 0)


# ---------------------------------------------------------------- finding 2: unreadable config.json

def asst(mid, ts, inp=10):
    return {"type": "assistant", "timestamp": ts, "message": {
        "id": mid, "model": "claude-opus-5-5", "role": "assistant",
        "usage": {"input_tokens": inp, "cache_creation_input_tokens": 0, "output_tokens": 0}}}


class ConfigTests(Isolated):
    def setUp(self):
        super().setUp()
        self.alt = os.path.join(self.root, ".claude-alt")
        self.accounts = [
            {"id": "claude", "provider": "claude", "name": "main", "dir": "", "color": "orange", "enabled": True},
            {"id": "claude-alt", "provider": "claude", "name": "alt", "dir": self.alt, "color": "blue",
             "enabled": True}]
        self.write_text(self.config, json.dumps({"accounts": self.accounts, "disabled": ["codex"]}))

    def logs(self):
        self.write_text(os.path.join(self.claude_dir, "projects", "p", "a.jsonl"),
                        json.dumps(asst("m1", "2026-12-01T10:00:00Z", inp=100)) + "\n")
        self.write_text(os.path.join(self.alt, "projects", "p", "b.jsonl"),
                        json.dumps(asst("a1", "2026-12-01T11:00:00Z", inp=40)) + "\n")

    def test_missing_config_is_an_empty_config(self):
        os.remove(self.config)
        self.assertEqual(accounts.load_config(), {})
        self.assertEqual(kotabar.read_config(), {})
        self.assertEqual([a["id"] for a in kotabar.account_list()], ["claude", "codex"])

    def test_activity_keeps_account_totals_while_config_is_unreadable(self):
        self.logs()
        store = {}
        activity.collect(store, force=True)
        self.assertEqual(store["accounts"]["claude-alt"]["days"]["2026-12-01"]["tokens"], 40)
        self.write_text(self.config, "")                         # an editor is saving it
        activity.collect(store, force=False)                     # the last good list is used
        self.assertEqual(store["accounts"]["claude-alt"]["days"]["2026-12-01"]["tokens"], 40)
        self.assertEqual(store["days"]["2026-12-01"]["tokens"], 140)
        accounts._last_good.clear()                              # a fresh process: nothing good known
        before = json.dumps(store, sort_keys=True)
        activity.collect(store, force=True)                      # the round is skipped
        self.assertEqual(json.dumps(store, sort_keys=True), before)

    def test_readers_use_the_last_good_config(self):
        self.assertEqual([a["id"] for a in kotabar.account_list()], ["claude", "claude-alt"])
        self.write_text(self.config, "{bozuk")
        self.assertEqual([a["id"] for a in kotabar.account_list()], ["claude", "claude-alt"])
        self.assertEqual(kotabar.disabled_providers(), {"codex"})
        key = kotabar._accounts_key()
        self.assertIsNotNone(key)
        accounts._last_good.clear()
        self.assertIsNone(kotabar._accounts_key())             # unknown: no restart on a guess

    def test_set_config_and_save_accounts_refuse_an_unreadable_file(self):
        broken = json.dumps({"accounts": self.accounts, "disabled": ["codex"]})[:-20]
        self.write_text(self.config, broken)
        with self.assertRaises(accounts.ConfigUnreadable):
            kotabar.set_config(["claude"])
        with self.assertRaises(accounts.ConfigUnreadable):
            kotabar.save_accounts([])
        self.assertEqual(self.read_text(self.config), broken)    # accounts not destroyed

    def test_set_config_refuses_a_config_that_is_not_an_object(self):
        self.write_text(self.config, "[1, 2]")
        with self.assertRaises(accounts.ConfigUnreadable):
            kotabar.set_config(["claude"])
        self.assertEqual(self.read_text(self.config), "[1, 2]")

    def test_accounts_command_reports_the_error_code_and_changes_nothing(self):
        self.write_text(self.config, "{bozuk")
        store = os.path.join(self.state, "claude.json")
        self.write_text(store, "{}")
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            rc = kotabar.main(["kotabar.py", "accounts", "remove", "claude"])
        self.assertEqual(rc, 1)
        self.assertTrue(err.getvalue().startswith("error: config_unreadable:"), err.getvalue())
        self.assertEqual(self.read_text(self.config), "{bozuk")
        self.assertTrue(os.path.exists(store))                   # its reading was not deleted either


# ---------------------------------------------------------------- finding 3: unreadable Codex login

CODEX_NOW = 1794893514 - 18000


class CodexAuthTests(Isolated):
    def test_missing_file_is_no_login_but_an_unreadable_one_raises(self):
        self.assertIsNone(codex.read_auth(self.codex_dir))
        path = os.path.join(self.codex_dir, "auth.json")
        self.write_text(path, '{"tokens": {"access_tok')          # half written
        with self.assertRaises(codex.AuthUnreadable):
            codex.read_auth(self.codex_dir)
        os.remove(path)
        os.makedirs(path)                                        # cannot be opened as a file
        with self.assertRaises(codex.AuthUnreadable):
            codex.read_auth(self.codex_dir)

    def test_unreadable_login_keeps_reading_backoff_and_seen_resets(self):
        reading = {"windows": [{"id": "session", "label": "5h", "percent": 40.0,
                                "resets_at": CODEX_NOW + HOUR, "window_seconds": 5 * HOUR}],
                   "measured_at": CODEX_NOW - 60, "source": "api", "plan": "plus", "limit_reached_at": None}
        store = {"present": True, "reading": reading, "backoff_until": CODEX_NOW + 1800, "backoff_n": 2,
                 "last_fetch": CODEX_NOW - 60, "seen_resets": {"session": [CODEX_NOW + HOUR, CODEX_NOW - 60, True]},
                 "app_server_off_until": CODEX_NOW + 600}
        before = dict(store)

        def unreadable():
            raise codex.AuthUnreadable()

        def no_network(url, headers):
            raise AssertionError("no request may go out")

        deps = codex.Deps(now=lambda: CODEX_NOW, http=no_network, read_auth=unreadable,
                          cli=lambda: None, rollouts=lambda: [])
        codex.collect(store, deps)
        rest = {k: v for k, v in store.items() if k != "last_error"}
        self.assertEqual(json.dumps(rest, sort_keys=True), json.dumps(before, sort_keys=True))
        self.assertEqual(store["last_error"]["code"], "auth_unreadable")
        v = codex.view(store, CODEX_NOW)
        self.assertEqual(v["windows"][0]["percent"], 40.0)
        self.assertIsNotNone(v["retry_after"])
        self.assertEqual(v["error"]["code"], "auth_unreadable")

    def test_unreadable_login_error_drops_on_the_next_good_round(self):
        store = {"present": True, "reading": None}
        calls = []

        def read_auth():
            calls.append(1)
            if len(calls) == 1:
                raise codex.AuthUnreadable()
            return {"token": "tok", "account_id": None}

        usage = {"plan_type": "plus", "rate_limit": {"primary_window": {
            "used_percent": 10, "limit_window_seconds": 5 * 3600, "reset_at": CODEX_NOW + HOUR}}}
        deps = codex.Deps(now=lambda: CODEX_NOW + 60, http=lambda url, headers: (200, {}, usage),
                          read_auth=read_auth, cli=lambda: None, rollouts=lambda: [])
        codex.collect(store, deps)
        self.assertEqual(codex.view(store, CODEX_NOW + 60)["error"]["code"], "auth_unreadable")
        codex.collect(store, deps)
        self.assertIsNone(store["last_error"])
        v = codex.view(store, CODEX_NOW + 60)
        self.assertIsNone(v["error"])
        self.assertEqual(v["windows"][0]["percent"], 10.0)


# ---------------------------------------------------------------- findings 4 and 5: timestamps

CLAUDE_NOW = parse_iso("2026-11-17T01:00:00+00:00")


def claude_usage():
    with open(os.path.join(HERE, "fixtures", "claude", "usage_ok.json")) as fh:
        return json.load(fh)


def claude_deps(t, obs=None, responses=None):
    queue = list(responses or [])
    return claude.Deps(now=lambda: t, http=lambda url, headers: queue.pop(0) if queue else (None, {}, None),
                       read_creds=lambda: {"token": "tok", "expires_at": t + 6 * HOUR},
                       cli=lambda: None, renew=lambda cli: None, observation=lambda: obs)


class IsoTests(unittest.TestCase):
    def test_out_of_range_values_do_not_raise(self):
        for bad in (1.79e15, 1e300, float("nan"), float("inf"), float("-inf"), -1e20):
            self.assertIsNone(common.iso(bad), bad)
        self.assertEqual(common.iso(0), "1970-01-01T00:00:00+00:00")

    def test_epoch_accepts_seconds_only(self):
        self.assertEqual(common.epoch(1794941400), 1794941400.0)
        for bad in (1794941400000, 5000000000, 0, -5, float("nan"), True, "1794941400", None):
            self.assertIsNone(common.epoch(bad), bad)


class ProviderStoreTests(Isolated):
    def test_invalid_provider_timing_does_not_block_collection(self):
        cases = (
            ({"last_fetch": "invalid"}, {}),
            ({"backoff_until": None, "backoff_n": True, "app_server_off_until": []}, {}),
            ({"reading": {"windows": [{"id": "session", "resets_at": "invalid"}]}}, {"reading": {"windows": [{"id": "session"}]}}),
            ({"token_expires_at": {}, "renew": []}, {}),
            ({"renew": {"last_attempt": [], "attempted_for": {}, "failures": "invalid"}},
             {"renew": {}}),
        )
        for provider in (claude, codex):
            for broken, expected in cases:
                with self.subTest(provider=provider.__name__, state=broken):
                    name = provider.__name__ + "-alt"
                    self.write_text(kotabar.store_path(name), json.dumps(broken))
                    store = kotabar.load_store(name)
                    self.assertEqual(provider.due(store, CLAUDE_NOW), (True, False))
                    self.assertEqual(store, expected)


class CollectRoundTests(Isolated):
    class Provider:
        def __init__(self):
            self.value = 1

        def signature(self):
            return None

        def due(self, store, now):
            for w in (store.get("reading") or {}).get("windows") or []:
                w.get("resets_at")
            return True, False

        def collect(self, store, force=False):
            store["value"] = self.value

    def test_a_failed_write_is_tried_again(self):
        p, stores, sigs = self.Provider(), {"x": {}}, {}
        with mock.patch.object(kotabar, "write_json", side_effect=OSError):
            kotabar._collect_round({"x": p}, stores, sigs, set(), 1)
        with mock.patch.object(kotabar, "write_json") as write:
            kotabar._collect_round({"x": p}, stores, sigs, set(), 2)
            kotabar._collect_round({"x": p}, stores, sigs, set(), 3)
        self.assertEqual(write.call_count, 1)      # once more, and not again when it worked

    def test_a_damaged_saved_reading_does_not_stop_collecting(self):
        for reading in ({"windows": [None]}, {"windows": [{"percent": 3}]}, {"windows": [{"id": "session", "percent": "80"}]}, {"windows": "x"}, "text", [1]):
            with self.subTest(reading=reading):
                kotabar.write_json(kotabar.store_path("claude"), {"present": True, "reading": reading})
                stores = {"claude": kotabar.load_store("claude")}
                kotabar._collect_round({"claude": self.Provider()}, stores, {}, {"claude"}, 1)
                self.assertEqual(stores["claude"]["value"], 1)
                self.assertFalse((stores["claude"].get("reading") or {}).get("windows"))

    def test_a_failed_offline_mark_is_written_later(self):
        p, stores, unsaved = self.Provider(), {"x": {}}, set()
        p.mark_offline = lambda store, now: store.update(error=1)
        p.due = lambda store, now: (False, False)
        with mock.patch.object(kotabar, "write_json", side_effect=OSError):
            kotabar._network_change({"x": p}, stores, True, 1, route=lambda: False, unsaved=unsaved)
        with mock.patch.object(kotabar, "write_json") as write:
            kotabar._collect_round({"x": p}, stores, {"x": None, "unsaved": unsaved}, set(), 2)
        self.assertEqual(write.call_args.args[1], {"error": 1})

    def test_an_account_change_never_starts_from_a_guess(self):
        kotabar.save_accounts([{"id": "claude-work", "provider": "claude", "name": "Work", "dir": "/w", "color": "blue", "enabled": True}])
        before = kotabar.read_json(kotabar.config_path())
        with mock.patch.object(kotabar.accts, "load_config", side_effect=kotabar.accts.ConfigUnreadable):
            with self.assertRaises(kotabar.accts.ConfigUnreadable):
                kotabar.accounts_cmd(["set", "claude", "--name", "x"])
        self.assertEqual(kotabar.read_json(kotabar.config_path()), before)

    def test_two_account_changes_at_once_are_both_kept(self):
        import threading
        save, both = kotabar.save_accounts, [{"id": i, "provider": i, "name": i, "dir": "", "color": "orange", "enabled": True}
                                             for i in ("claude", "codex")]
        save(both)

        def slow(items):
            threading.Event().wait(0.1)
            save(items)
        with mock.patch.object(kotabar, "save_accounts", slow):
            threads = [threading.Thread(target=kotabar.accounts_cmd, args=(a,)) for a in
                       (["set", "claude", "--enabled", "false"], ["set", "codex", "--name", "Work"])]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
        items = {a["id"]: a for a in kotabar.account_list()}
        self.assertEqual((items["claude"]["enabled"], items["codex"]["name"]), (False, "Work"))


class BackoffTests(unittest.TestCase):
    def test_retry_after_survives_unreadable_http_error_body(self):
        headers = {"Retry-After": "3600"}
        for failure in (TimeoutError, OSError):
            with self.subTest(failure=failure):
                error = HTTPError("https://example.invalid", 429, "Too Many Requests", headers, None)
                with mock.patch.object(error, "read", side_effect=failure), \
                        mock.patch("urllib.request.urlopen", side_effect=error):
                    self.assertEqual(common.http_get_json(error.url, {}), (429, headers, None))

    def test_huge_retry_after_is_capped_at_24_hours(self):
        now = 1794941400.0
        for value in ("999999999", "Fri, 31 Dec 9999 23:59:59 GMT", "9" * 5000):
            store = {}
            common.apply_backoff(store, {"Retry-After": value}, now)
            self.assertLessEqual(store["backoff_until"] - now, common.BACKOFF_MAX, value)
            self.assertGreaterEqual(store["backoff_until"] - now, common.BACKOFF_BASE, value)

    def test_ordinary_retry_after_still_extends_the_wait(self):
        store = {}
        common.apply_backoff(store, {"Retry-After": "3600"}, 1000.0)
        self.assertEqual(store["backoff_until"], 1000.0 + 3600)

    def test_persisted_endless_backoff_is_shortened(self):
        store = {"present": True, "backoff_until": 253402300799.0, "backoff_n": 3}
        claude.collect(store, claude_deps(CLAUDE_NOW))
        self.assertEqual(store["backoff_until"], CLAUDE_NOW + common.BACKOFF_MAX)
        v = claude.view(store, CLAUDE_NOW)
        self.assertEqual(v["retry_after"], common.iso(CLAUDE_NOW + common.BACKOFF_MAX))


class ClaudeTimestampTests(Isolated):
    def test_ms_epoch_observation_file_is_ignored(self):
        path = os.environ["KOTABAR_CLAUDE_OBSERVATION"]
        self.write_text(path, json.dumps({"epoch": 1794875494000, "five": 54.0, "seven": 16.0,
                                          "five_reset": 1794883800000, "seven_reset": 1794906000000}))
        self.assertIsNone(claude.read_observation(path))
        self.write_text(path, json.dumps({"epoch": 1794875494, "five": 54.0, "seven": 16.0,
                                          "five_reset": 1794883800000, "seven_reset": 1794906000}))
        self.assertEqual(claude.read_observation(path)["session"], (54.0, None))   # reset unknown

    def test_ms_epoch_observation_neither_hides_nor_crashes_the_provider(self):
        obs = {"measured_at": CLAUDE_NOW * 1000, "session": (61.0, CLAUDE_NOW * 1000 + HOUR)}
        store = claude.collect({}, claude_deps(CLAUDE_NOW, obs=obs, responses=[(200, {}, claude_usage())]))
        v = claude.view(store, CLAUDE_NOW)
        self.assertIsNotNone(v)
        self.assertEqual(v["windows"][0]["source"], "api")
        self.assertEqual(v["windows"][0]["percent"], 54)

    def test_stored_implausible_reset_is_shown_as_unknown_and_does_not_stick(self):
        store = {"present": True, "reading": {
            "windows": [{"id": "session", "label": "5h", "percent": 50.0, "resets_at": 1794883800000.0,
                         "window_seconds": 5 * HOUR, "source": "statusline", "measured_at": CLAUDE_NOW - 30}],
            "measured_at": CLAUDE_NOW - 30, "source": "statusline"}}
        v = claude.view(store, CLAUDE_NOW)
        self.assertIsNone(v["windows"][0]["resets_at"])
        reset = CLAUDE_NOW + 2 * HOUR
        claude.collect(store, claude_deps(CLAUDE_NOW, obs={"measured_at": CLAUDE_NOW - 5,
                                                           "session": (20.0, reset)}))
        w = claude.view(store, CLAUDE_NOW)["windows"][0]
        self.assertEqual((w["percent"], w["resets_at"]), (20.0, common.iso(reset)))

    def test_future_observation_is_not_taken(self):
        reset = CLAUDE_NOW + 2 * HOUR
        usage = {"five_hour": {"utilization": 54, "resets_at": common.iso(reset)}}
        f_obs = {"measured_at": CLAUDE_NOW + HOUR, "session": (61.0, reset)}
        store = claude.collect({}, claude_deps(CLAUDE_NOW, obs=f_obs, responses=[(200, {}, usage)]))
        self.assertEqual(store["reading"]["source"], "api")
        # Within the slack (a clock a little ahead) it is still taken.
        near = {"measured_at": CLAUDE_NOW + 200, "session": (61.0, reset)}
        claude.collect(store, claude_deps(CLAUDE_NOW + 1, obs=near))
        self.assertEqual(store["reading"]["source"], "statusline")

    def test_statusline_drops_implausible_reset_times(self):
        payload = json.dumps({"rate_limits": {
            "five_hour": {"used_percentage": 31, "resets_at": 1794941400000},
            "seven_day": {"used_percentage": 4, "resets_at": 1795510800}}}).encode()
        stdin = io.TextIOWrapper(io.BytesIO(payload))
        with mock.patch.object(sys, "stdin", stdin), mock.patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": ""}):
            self.assertEqual(kotabar.statusline(["kotabar.py", "statusline"]), 0)
        with open(os.environ["KOTABAR_CLAUDE_OBSERVATION"]) as fh:
            obs = json.load(fh)
        self.assertEqual((obs["five"], obs["five_reset"], obs["seven_reset"]), (31.0, None, 1795510800))

    def test_statusline_round_trips_each_window_on_its_own(self):
        path = os.environ["KOTABAR_CLAUDE_OBSERVATION"]
        five_reset = CLAUDE_NOW + HOUR
        seven_reset = CLAUDE_NOW + DAY
        for field, key, window, percent, reset in (
            ("five_hour", "five", "session", 31, five_reset),
            ("seven_day", "seven", "weekly", 0, seven_reset),
        ):
            with self.subTest(window=window):
                self.write_text(path, json.dumps({"epoch": CLAUDE_NOW - 1,
                                                 "five": 31, "five_reset": five_reset,
                                                 "seven": 0, "seven_reset": seven_reset}))
                payload = json.dumps({"rate_limits": {field: {
                    "used_percentage": percent, "resets_at": reset}}}).encode()
                with mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO(payload))), \
                     mock.patch.object(kotabar.time, "time", return_value=CLAUDE_NOW):
                    self.assertEqual(kotabar.statusline(["kotabar.py", "statusline"]), 0)
                self.assertEqual(json.loads(self.read_text(path)),
                                 {"epoch": CLAUDE_NOW, key: percent, f"{key}_reset": reset})
                self.assertEqual(claude.read_observation(path), {"measured_at": CLAUDE_NOW, window: (percent, reset)})


class CodexTimestampTests(unittest.TestCase):
    def rollout_line(self, ts, pct, reset):
        return json.dumps({"timestamp": common.iso(ts), "type": "event_msg", "payload": {
            "type": "token_count", "rate_limits": {
                "limit_id": "codex", "plan_type": "plus",
                "primary": {"used_percent": pct, "window_minutes": 300, "resets_at": reset}}}}) + "\n"

    def test_future_rollout_line_is_not_taken(self):
        text = (self.rollout_line(CODEX_NOW - 60, 30.0, CODEX_NOW + HOUR)
                + self.rollout_line(CODEX_NOW + HOUR, 90.0, CODEX_NOW + HOUR))
        r = codex.parse_rollout(text, CODEX_NOW)
        self.assertEqual((r["measured_at"], r["windows"][0]["percent"]), (CODEX_NOW - 60, 30.0))
        self.assertIsNone(codex.parse_rollout(self.rollout_line(CODEX_NOW + HOUR, 90.0, CODEX_NOW + HOUR),
                                              CODEX_NOW))
        near = codex.parse_rollout(self.rollout_line(CODEX_NOW + 200, 35.0, CODEX_NOW + HOUR), CODEX_NOW)
        self.assertEqual(near["windows"][0]["percent"], 35.0)          # within the slack

    def test_ms_epoch_reset_times_are_unknown_not_fatal(self):
        r = codex.parse_rollout(self.rollout_line(CODEX_NOW - 60, 30.0, (CODEX_NOW + HOUR) * 1000), CODEX_NOW)
        self.assertIsNone(r["windows"][0]["resets_at"])
        body = {"plan_type": "plus", "rate_limit": {"primary_window": {
            "used_percent": 12, "limit_window_seconds": 18000, "reset_at": (CODEX_NOW + HOUR) * 1000}}}
        windows, _, _ = codex.parse_wham(body, CODEX_NOW)
        self.assertIsNone(windows[0]["resets_at"])
        store = {"present": True, "reading": {"windows": [{"id": "session", "label": "5h", "percent": 12,
                                                           "resets_at": 1.79e15, "window_seconds": 18000}],
                                              "measured_at": CODEX_NOW, "source": "api"},
                 "backoff_until": 1e300}
        v = codex.view(store, CODEX_NOW)                  # a value stored by an older version
        self.assertIsNone(v["windows"][0]["resets_at"])
        self.assertIsNone(v["retry_after"])


if __name__ == "__main__":
    unittest.main()
