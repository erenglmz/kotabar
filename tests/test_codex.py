"""Codex provider tests. Run: python3 -m unittest discover -s tests"""
import io
import json
import os
import sys
import time
import unittest
from unittest import mock
from contextlib import redirect_stdout
from unittest.mock import patch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import codex  # noqa: E402
import common  # noqa: E402
import kotabar  # noqa: E402
from common import iso, parse_iso  # noqa: E402

# The moment wham_not_started.json was captured: the 5 h window's reset is exactly "now + 5 h"
NOW = 1794893514 - 18000


def load(name):
    with open(os.path.join(HERE, "fixtures", "codex", name)) as fh:
        return fh.read() if name.endswith(".jsonl") else json.load(fh)


class Fake:
    def __init__(self, auth=None, responses=None, app=None, rollouts=None, cli="/usr/bin/codex"):
        self.t = NOW
        self.auth = auth if auth is not None else {"token": "tok", "account_id": "acc"}
        self.responses = list(responses or [])
        self.app = app
        self.rollout_texts = rollouts or []
        self.cli_path = cli
        self.http_calls = []
        self.app_calls = 0

    def deps(self):
        return codex.Deps(now=lambda: self.t, http=self.http, read_auth=lambda: self.auth,
                          cli=lambda: self.cli_path, app_server=self.app_server,
                          rollouts=lambda: list(self.rollout_texts))

    def http(self, url, headers):
        self.http_calls.append(headers)
        return self.responses.pop(0) if self.responses else (None, {}, None)

    def app_server(self, cli):
        self.app_calls += 1
        return self.app


class ParseTests(unittest.TestCase):
    def test_wham_not_started_window(self):
        w, plan, reached = codex.parse_wham(load("wham_not_started.json"), NOW)
        self.assertEqual(plan, "plus")
        self.assertFalse(reached)
        self.assertEqual([(x["id"], x["percent"]) for x in w], [("session", 0), ("weekly", 16)])
        self.assertTrue(w[0]["not_started"])
        self.assertIsNone(w[0]["resets_at"])
        self.assertEqual(w[1]["resets_at"], 1795457050)

    def test_wham_started_window_keeps_reset(self):
        body = load("wham_not_started.json")
        body["rate_limit"]["primary_window"].update(used_percent=0, reset_after_seconds=17000, reset_at=NOW + 17000)
        w, _, _ = codex.parse_wham(body, NOW)
        self.assertNotIn("not_started", w[0])
        self.assertEqual(w[0]["resets_at"], NOW + 17000)

    def test_wham_full(self):
        w, _, reached = codex.parse_wham(load("wham_full.json"), NOW)
        self.assertTrue(reached)
        self.assertEqual(w[0]["percent"], 100)

    def test_wham_empty_primary_keeps_session(self):
        for block in ({}, None, {"used_percent": None, "limit_window_seconds": 18000, "reset_at": None}):
            with self.subTest(block=block):
                body = load("wham_not_started.json")
                body["rate_limit"]["primary_window"] = block
                body["rate_limit"]["secondary_window"]["used_percent"] = 33
                windows, _, _ = codex.parse_wham(body, NOW)
                self.assertEqual([(w["id"], w["percent"]) for w in windows], [("session", 0), ("weekly", 33)])

    def test_wham_weekly_only_primary_is_not_a_session(self):
        body = load("wham_not_started.json")
        limits = body["rate_limit"]
        limits["primary_window"] = limits.pop("secondary_window")
        windows, _, _ = codex.parse_wham(body, NOW)
        self.assertEqual([(w["id"], w["percent"]) for w in windows], [("weekly", 16)])

    def test_wham_unknown_percentage_with_active_reset_keeps_session(self):
        body = load("wham_not_started.json")
        body["rate_limit"]["primary_window"]["used_percent"] = None
        windows, _, _ = codex.parse_wham(body, NOW)
        self.assertEqual((windows[0]["id"], windows[0]["percent"], windows[0]["resets_at"]),
                         ("session", None, NOW + 18000))

    def test_app_server_prefers_codex_bucket(self):
        w, plan, _ = codex.parse_app_server(load("app_server_ok.json"), NOW)
        self.assertEqual([(x["id"], x["percent"]) for x in w], [("session", 0), ("weekly", 16)])
        self.assertEqual(plan, "plus")

    def test_app_server_empty_primary_keeps_session(self):
        body = load("app_server_ok.json")
        limits = body["rateLimitsByLimitId"]["codex"]
        limits["primary"] = None
        limits["secondary"]["usedPercent"] = 33
        windows, _, _ = codex.parse_app_server(body, NOW)
        self.assertEqual([(w["id"], w["percent"]) for w in windows], [("session", 0), ("weekly", 33)])

    def test_rollout_empty_primary_keeps_session(self):
        line = json.loads(load("rollout_normal.jsonl").splitlines()[0])
        limits = line["payload"]["rate_limits"]
        limits["primary"] = {"used_percent": None, "window_minutes": 300, "resets_at": None}
        limits["secondary"]["used_percent"] = 33
        reading = codex.parse_rollout(json.dumps(line), NOW)
        self.assertEqual([(w["id"], w["percent"]) for w in reading["windows"]], [("session", 0), ("weekly", 33)])

    def test_app_server_legacy_non_codex_rejected(self):
        res = {"rateLimits": {"limitId": "codex_bengalfox",
                              "primary": {"usedPercent": 70, "windowDurationMins": 300, "resetsAt": NOW}}}
        self.assertEqual(codex.parse_app_server(res, NOW)[0], [])

    def test_rollout_limit_hit(self):
        r = codex.parse_rollout(load("rollout_limit_hit.jsonl"), NOW)
        # the premium line (null) did not erase the last value; still 99% but the limit-reached flag is set
        self.assertEqual(r["windows"][0]["percent"], 99.0)
        self.assertEqual(r["limit_reached_at"], parse_iso("2026-11-16T17:51:20.763Z"))
        self.assertLess(r["measured_at"], r["limit_reached_at"])   # a limit event does not refresh the measurement

    def test_rollout_skips_other_buckets_and_truncated_tail(self):
        r = codex.parse_rollout(load("rollout_normal.jsonl"), NOW)
        self.assertEqual(r["windows"][0]["percent"], 94.0)
        self.assertEqual(r["measured_at"], parse_iso("2026-11-16T20:55:02.963Z"))
        self.assertIsNone(r["limit_reached_at"])

    def test_rollout_limit_event_before_last_reading_is_ignored(self):
        text = load("rollout_limit_hit.jsonl") + load("rollout_normal.jsonl")
        r = codex.parse_rollout(text, NOW)
        self.assertIsNone(r["limit_reached_at"])
        self.assertEqual(r["windows"][0]["percent"], 94.0)

    def test_rollout_garbage(self):
        self.assertIsNone(codex.parse_rollout("", NOW))
        self.assertIsNone(codex.parse_rollout('{"rate_limits": 1}\nnot json "rate_limits"\n', NOW))


class CollectTests(unittest.TestCase):
    def test_wham_happy_path(self):
        f = Fake(responses=[(200, {}, load("wham_not_started.json"))])
        s = codex.collect({}, f.deps())
        self.assertEqual(f.http_calls[0]["ChatGPT-Account-Id"], "acc")
        self.assertEqual(s["reading"]["source"], "api")
        self.assertEqual(f.app_calls, 0)
        v = codex.view(s, NOW + 10)
        self.assertEqual(v["status"], "ok")
        self.assertEqual(v["plan"], "plus")
        self.assertFalse(v["limit_reached"])

    def test_no_login_and_no_history_hides_provider(self):
        f = Fake()
        f.auth = None
        s = codex.collect({}, f.deps())
        self.assertIsNone(codex.view(s, NOW))
        self.assertEqual(f.http_calls, [])

    def test_logout_hides_provider_even_with_history(self):
        f = Fake(rollouts=[load("rollout_normal.jsonl")])
        s = codex.collect({}, f.deps())
        self.assertIsNotNone(codex.view(s, NOW))
        f.auth = None                       # logged out, log files remain
        s = codex.collect(s, f.deps())
        self.assertIsNone(codex.view(s, NOW))
        self.assertNotIn("reading", s)

    def test_rollout_only_when_network_down_is_stale(self):
        f = Fake(rollouts=[load("rollout_normal.jsonl")], cli=None)
        s = codex.collect({}, f.deps())
        v = codex.view(s, NOW)
        self.assertEqual(v["status"], "stale")
        self.assertEqual(v["windows"][0]["source"], "rollout")

    def test_wham_fails_app_server_fallback(self):
        f = Fake(responses=[(None, {}, None)], app=load("app_server_ok.json"))
        s = codex.collect({}, f.deps())
        self.assertEqual(f.app_calls, 1)
        self.assertEqual(s["reading"]["source"], "app-server")
        self.assertIsNone(s["error"])

    def test_app_server_failure_stands_down(self):
        f = Fake(responses=[(401, {}, None), (401, {}, None)], app=None)
        s = codex.collect({}, f.deps())
        self.assertEqual(s["error"]["code"], "needs_auth")
        f.t += codex.MIN_FETCH
        codex.collect(s, f.deps())
        self.assertEqual(len(f.http_calls), 2)
        self.assertEqual(f.app_calls, 1)

    def test_app_server_retries_after_five_minutes_for_needs_auth(self):
        for status in (401, 403):
            with self.subTest(status=status):
                f = Fake(responses=[(status, {}, None)] * 3)
                s = codex.collect({}, f.deps())
                self.assertEqual(f.app_calls, 1)
                f.t = NOW + 270
                codex.collect(s, f.deps())
                self.assertEqual(f.app_calls, 1)
                f.t = NOW + 300
                codex.collect(s, f.deps(), force=True)
                self.assertEqual(f.app_calls, 2)

    def test_app_server_retries_after_thirty_minutes_for_bad_response(self):
        f = Fake(responses=[(500, {}, None)] * 4)
        s = codex.collect({}, f.deps())
        self.assertEqual(f.app_calls, 1)
        for elapsed in (300, 1770):
            f.t = NOW + elapsed
            codex.collect(s, f.deps())
            self.assertEqual(f.app_calls, 1)
        f.t = NOW + 1800
        codex.collect(s, f.deps(), force=True)
        self.assertEqual(f.app_calls, 2)

    def test_needs_auth_shortens_earlier_thirty_minute_stand_down(self):
        f = Fake(responses=[(500, {}, None)] + [(401, {}, None)] * 4)
        s = codex.collect({}, f.deps())
        self.assertEqual(f.app_calls, 1)
        self.assertEqual(s["app_server_off_until"], NOW + codex.APP_SERVER_STAND_DOWN)
        f.t = NOW + 60
        codex.collect(s, f.deps(), force=True)          # 401: stand-down cut to now + 5 min
        self.assertEqual(len(f.http_calls), 2)
        self.assertEqual(f.app_calls, 1)
        self.assertEqual(s["app_server_off_until"], NOW + 60 + codex.APP_SERVER_AUTH_STAND_DOWN)
        f.t = NOW + 120
        codex.collect(s, f.deps(), force=True)          # another 401 does not push it further out
        self.assertEqual(len(f.http_calls), 3)
        self.assertEqual(s["app_server_off_until"], NOW + 60 + codex.APP_SERVER_AUTH_STAND_DOWN)
        f.t = NOW + 60 + codex.APP_SERVER_AUTH_STAND_DOWN
        codex.collect(s, f.deps(), force=True)
        self.assertEqual(f.app_calls, 2)
        self.assertLess(s["app_server_off_until"], NOW + codex.APP_SERVER_STAND_DOWN)

    def test_running_429_wait_keeps_its_error_in_view(self):
        f = Fake(responses=[(429, {"Retry-After": "3600"}, None)])
        s = codex.collect({}, f.deps())
        later = NOW + codex.STALE_AFTER + 1
        v = codex.view(s, later)
        self.assertEqual(v["error"]["code"], "rate_limited")
        self.assertEqual(v["retry_after"], iso(NOW + 3600))
        v = codex.view(s, NOW + 3599)
        self.assertEqual(v["error"]["code"], "rate_limited")
        # Once the wait is over the error ages out as before.
        v = codex.view(s, NOW + 3600)
        self.assertIsNone(v["error"])
        self.assertIsNone(v["retry_after"])

    def test_429_no_app_server_and_backoff(self):
        f = Fake(responses=[(429, {"Retry-After": "120"}, None)], app=load("app_server_ok.json"))
        s = codex.collect({}, f.deps())
        self.assertEqual(f.app_calls, 0)
        self.assertEqual(s["backoff_until"], NOW + 120)
        f.t += 60
        codex.collect(s, f.deps(), force=True)
        self.assertEqual(len(f.http_calls), 1)

    def test_newer_rollout_wins_over_api(self):
        api_body = load("wham_not_started.json")
        f = Fake(responses=[(200, {}, api_body)])
        s = codex.collect({}, f.deps())
        # Codex ran: a line written after the API reading
        line = ('{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","rate_limits":'
                '{"limit_id":"codex","primary":{"used_percent":12.0,"window_minutes":300,"resets_at":%d},'
                '"secondary":{"used_percent":17.0,"window_minutes":10080,"resets_at":1795457050}}}}'
                % (iso(NOW + 60), NOW + 17000))
        f.rollout_texts = [line]
        f.t = NOW + 65
        codex.collect(s, f.deps())  # rate limit: no API call, but the file is read
        self.assertEqual(len(f.http_calls), 1)
        self.assertEqual(s["reading"]["source"], "rollout")
        self.assertEqual(codex.view(s, f.t)["windows"][0]["percent"], 12.0)

    def test_same_timestamp_rollout_updates_rollout_reading(self):
        def line(pct):
            return ('{"timestamp":"2026-11-17T00:31:00Z","type":"event_msg","payload":{"type":"token_count",'
                    '"rate_limits":{"limit_id":"codex","primary":{"used_percent":%s,"window_minutes":300,'
                    '"resets_at":%d}}}}' % (pct, NOW + 9000))
        f = Fake(rollouts=[line(10.0)], cli=None)
        s = codex.collect({}, f.deps())
        f.rollout_texts = [line(11.0)]
        codex.collect(s, f.deps())
        self.assertEqual(s["reading"]["windows"][0]["percent"], 11.0)

    def test_older_rollout_does_not_override_api(self):
        f = Fake(responses=[(200, {}, load("wham_not_started.json"))], rollouts=[load("rollout_normal.jsonl")])
        s = codex.collect({}, f.deps())
        self.assertEqual(s["reading"]["source"], "api")

    def test_limit_reached_flag_clears_after_reset(self):
        f = Fake(rollouts=[load("rollout_limit_hit.jsonl")], cli=None)
        f.t = parse_iso("2026-11-16T17:52:00Z")
        s = codex.collect({}, f.deps())
        self.assertTrue(codex.view(s, f.t)["limit_reached"])
        after_reset = 1794856685 + 1
        v = codex.view(s, after_reset)
        self.assertFalse(v["limit_reached"])
        self.assertIsNone(v["windows"][0]["percent"])

    def test_protocol_change_falls_back_then_keeps_last(self):
        # wham changed its format → app-server is tried; if that is not understood either, the last reading stays
        f = Fake(responses=[(200, {}, load("wham_not_started.json")),
                            (200, {}, {"rate_limit": {"windows": []}})], app={"unexpected": True})
        s = codex.collect({}, f.deps())
        f.t += codex.MIN_FETCH
        codex.collect(s, f.deps())
        self.assertEqual(f.app_calls, 1)
        self.assertEqual(s["error"]["code"], "bad_response")
        self.assertEqual(s["reading"]["measured_at"], NOW)
        self.assertEqual(codex.view(s, f.t)["windows"][1]["percent"], 16)

    def test_http_error_detail_survives_success_and_expires_from_view(self):
        f = Fake(responses=[(500, {}, None), (200, {}, load("wham_not_started.json")), (503, {}, None)])
        s = codex.collect({}, f.deps())
        self.assertEqual(f.app_calls, 1)
        error = codex.view(s, f.t)["error"]
        self.assertEqual((error["code"], error["detail"]), ("bad_response", "HTTP 500"))
        self.assertEqual(error["at"], iso(NOW))
        self.assertEqual(s["last_error"], {"code": "bad_response", "at": NOW, "detail": "HTTP 500"})

        f.t += codex.MIN_FETCH
        codex.collect(s, f.deps())
        self.assertIsNone(s["error"])
        # The panel drops the error once a remote read succeeds; `status` keeps it as last_error
        self.assertIsNone(codex.view(s, f.t)["error"])
        self.assertEqual(codex.view(s, f.t)["last_error"], error)
        self.assertEqual(codex.view(s, NOW + codex.STALE_AFTER)["last_error"], error)
        self.assertIsNone(codex.view(s, NOW + codex.STALE_AFTER + 1)["last_error"])

        f.t += codex.MIN_FETCH
        codex.collect(s, f.deps())
        self.assertEqual(s["last_error"], {"code": "bad_response", "at": f.t, "detail": "HTTP 503"})
        self.assertEqual(codex.view(s, f.t)["error"]["detail"], "HTTP 503")   # a failure after it shows again

    def test_status_prints_last_http_error_after_fallback_succeeds(self):
        f = Fake(responses=[(500, {}, None)], app=load("app_server_ok.json"))
        s = codex.collect({}, f.deps())
        self.assertIsNone(s["error"])
        provider = codex.view(s, f.t)
        self.assertEqual(provider["status"], "ok")
        self.assertIsNone(provider["error"])         # the panel shows no error after the fallback worked
        out = io.StringIO()
        with patch.object(kotabar, "build_state", return_value={"providers": [provider]}), redirect_stdout(out):
            self.assertEqual(kotabar.status(), 0)
        self.assertIn("  ! Could not parse the Codex usage response. (HTTP 500)", out.getvalue().splitlines())

    def test_network_error_retries_fast(self):
        f = Fake(responses=[(None, {}, None)], cli=None)
        s = codex.collect({}, f.deps())
        self.assertEqual(s["error"]["code"], "network")
        self.assertEqual(codex.due(s, NOW + codex.NETWORK_RETRY), (True, False))
        self.assertEqual(codex.due(s, NOW + codex.NETWORK_RETRY - 1)[0], False)

    def test_network_error_withholds_old_percent(self):
        f = Fake(responses=[(200, {}, load("wham_full.json")), (None, {}, None)], cli=None)
        s = codex.collect({}, f.deps())
        self.assertIsNotNone(codex.view(s, NOW)["windows"][0]["percent"])
        f.t += codex.MIN_FETCH
        s = codex.collect(s, f.deps())
        v = codex.view(s, f.t)
        self.assertTrue(v["offline"])
        self.assertTrue(all(w["offline"] and w["percent"] is None for w in v["windows"]))
        self.assertFalse(v["limit_reached"])

    def test_empty_primary_never_replaces_a_window_still_running(self):
        # A window cannot reset before its reset time: a later response that leaves the primary
        # slot out keeps the old 100% session, aging as the old measurement it is.
        full = load("wham_full.json")
        empty = load("wham_not_started.json")
        empty["rate_limit"]["primary_window"] = None
        f = Fake(responses=[(200, {}, full), (200, {}, empty)], cli=None)
        s = codex.collect({}, f.deps())
        first = f.t
        f.t += codex.MIN_FETCH
        codex.collect(s, f.deps())
        session = codex.view(s, f.t)["windows"][0]
        self.assertEqual(session["percent"], full["rate_limit"]["primary_window"]["used_percent"])
        self.assertEqual(session["measured_at"], common.iso(first))
        f.t = first + codex.STALE_AFTER + 1
        self.assertTrue(codex.view(s, f.t)["windows"][0]["stale"])

    def test_an_empty_primary_in_the_log_keeps_the_window_still_running(self):
        line = json.loads(load("rollout_normal.jsonl").splitlines()[0])
        line["timestamp"] = iso(NOW + 2)
        limits = line["payload"]["rate_limits"]
        limits["primary"] = {"used_percent": None, "window_minutes": 300, "resets_at": None}
        reading = codex.parse_rollout(json.dumps(line), NOW + 5)
        old = {"id": "session", "percent": 80, "resets_at": reading["measured_at"] + 600, "window_seconds": 18000}
        s = {"present": True, "last_fetch": NOW + 5, "reading": {
            "windows": [old], "measured_at": reading["measured_at"] - 2, "source": "api"}}
        with mock.patch.object(codex, "_newest_rollout", side_effect=lambda *_: json.loads(json.dumps(reading))):
            f = Fake()
            f.t = NOW + 5
            for _ in range(2):
                codex.collect(s, f.deps())
                session = next(w for w in s["reading"]["windows"] if w["id"] == "session")
                self.assertEqual((session["percent"], session["source"], session["measured_at"]),
                                 (80, "api", reading["measured_at"] - 2))
            # Without network the kept API value goes at once: Codex's own log is what gets a grace period
            s["error"] = {"code": "network", "at": NOW + 5}
            v = codex.view(s, NOW + 5)
            shown = {w["id"]: w["offline"] for w in v["windows"]}
            self.assertEqual((shown["session"], shown["weekly"], v["offline"]), (True, False, True))
            # The same line read again after the reset does not say that the new window is unused
            f.t = old["resets_at"] + 1
            s["error"] = None
            codex.collect(s, f.deps())
            session = next(w for w in codex.view(dict(s, error=None), f.t)["windows"] if w["id"] == "session")
            self.assertEqual((session["percent"], session.get("reset_passed")), (None, True))

    def test_reset_window_and_empty_primary_remain_a_session_offline(self):
        full = load("wham_full.json")
        full["rate_limit"]["secondary_window"]["used_percent"] = 33
        empty = load("wham_not_started.json")
        empty["rate_limit"]["primary_window"] = None
        empty["rate_limit"]["secondary_window"]["used_percent"] = 33
        f = Fake(responses=[(200, {}, full), (200, {}, empty), (None, {}, None)], cli=None)
        s = codex.collect({}, f.deps())
        f.t = full["rate_limit"]["primary_window"]["reset_at"] + 1
        session, weekly = codex.view(s, f.t)["windows"]
        self.assertTrue(session["reset_passed"])
        self.assertIsNone(session["percent"])
        self.assertEqual(weekly["percent"], 33)
        codex.collect(s, f.deps())
        self.assertEqual(codex.view(s, f.t)["windows"][0]["percent"], 0)
        f.t += codex.MIN_FETCH
        codex.collect(s, f.deps())
        self.assertTrue(all(w["offline"] and w["percent"] is None for w in codex.view(s, f.t)["windows"]))

    def test_reset_credits(self):
        body = load("wham_not_started.json")
        body["rate_limit_reset_credits"] = {"available_count": 2, "applicable_available_count": 2}
        f = Fake(responses=[(200, {}, body)])
        s = codex.collect({}, f.deps())
        self.assertEqual(codex.view(s, NOW)["reset_credits"], 2)
        f2 = Fake(responses=[(None, {}, None)], app=load("app_server_ok.json"))
        s2 = codex.collect({}, f2.deps())
        self.assertEqual(codex.view(s2, NOW)["reset_credits"], 0)

    def test_app_server_hard_timeout_on_partial_line(self):
        # A server that writes half a line and hangs: released at the strict time limit
        import tempfile
        d = tempfile.mkdtemp()
        fake = os.path.join(d, "codex")
        with open(fake, "w") as fh:
            fh.write("#!/bin/sh\nprintf '{\"id\": 1, \"res'\nexec sleep 30\n")
        os.chmod(fake, 0o755)
        t0 = time.monotonic()
        self.assertIsNone(codex.run_app_server(fake, timeout=0.5))
        self.assertLess(time.monotonic() - t0, 3)

    def test_rollout_window_is_never_not_started(self):
        # A log line is written at the moment of a model call: the window has started even with 0% and ≈ 5 h left
        line = ('{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","rate_limits":'
                '{"limit_id":"codex","primary":{"used_percent":0.0,"window_minutes":300,"resets_at":%d}}}}'
                % (iso(NOW), NOW + 18000 - 2))
        f = Fake(rollouts=[line], cli=None)
        s = codex.collect({}, f.deps())
        w = codex.view(s, NOW + 5)["windows"][0]
        self.assertFalse(w.get("not_started"))
        self.assertEqual(w["resets_at"], iso(NOW + 18000 - 2))

    def test_api_window_started_when_reset_stays_fixed(self):
        def body(t):
            b = load("wham_not_started.json")
            b["rate_limit"]["primary_window"].update(used_percent=0, reset_after_seconds=NOW + 18000 - t,
                                                     reset_at=NOW + 18000)
            return b
        f = Fake(responses=[(200, {}, body(NOW))])
        s = codex.collect({}, f.deps())
        self.assertTrue(codex.view(s, f.t)["windows"][0].get("not_started"))   # single reading: undetermined
        f.t = NOW + codex.MIN_FETCH
        f.responses = [(200, {}, body(f.t))]
        codex.collect(s, f.deps())
        w = codex.view(s, f.t)["windows"][0]
        self.assertFalse(w.get("not_started"))                                   # stayed fixed: started
        self.assertEqual(w["resets_at"], iso(NOW + 18000))

    def test_old_rollout_does_not_erase_fixed_api_reset(self):
        body = load("wham_not_started.json")
        f = Fake(rollouts=[load("rollout_normal.jsonl")], responses=[(200, {}, body)] * 2)
        s = codex.collect({}, f.deps())
        self.assertTrue(codex.view(s, f.t)["windows"][0]["not_started"])

        f.t += 61
        codex.collect(s, f.deps(), force=True)
        self.assertEqual(len(f.http_calls), 2)
        window = codex.view(s, f.t)["windows"][0]
        self.assertEqual(window["source"], "api")
        self.assertNotIn("not_started", window)
        self.assertEqual(window["resets_at"], iso(NOW + 18000))

    def test_matching_rollout_reset_confirms_api_window_immediately(self):
        reset = NOW + 18000
        line = json.dumps({"timestamp": iso(NOW - 1), "type": "event_msg", "payload": {
            "type": "token_count", "rate_limits": {"limit_id": "codex", "primary": {
                "used_percent": 0, "window_minutes": 300, "resets_at": reset}}}})
        f = Fake(rollouts=[line], responses=[(200, {}, load("wham_not_started.json"))])
        s = codex.collect({}, f.deps())
        window = codex.view(s, f.t)["windows"][0]
        self.assertEqual(window["source"], "api")
        self.assertNotIn("not_started", window)
        self.assertEqual(window["resets_at"], iso(reset))

    def test_api_window_not_started_when_reset_moves(self):
        def body(t):
            b = load("wham_not_started.json")
            b["rate_limit"]["primary_window"].update(used_percent=0, reset_after_seconds=18000, reset_at=t + 18000)
            return b
        f = Fake(responses=[(200, {}, body(NOW))])
        s = codex.collect({}, f.deps())
        f.t = NOW + codex.MIN_FETCH
        f.responses = [(200, {}, body(f.t))]
        codex.collect(s, f.deps())
        self.assertTrue(codex.view(s, f.t)["windows"][0].get("not_started"))

    def test_store_never_contains_token(self):
        f = Fake(auth={"token": "SECRET", "account_id": "acc"}, responses=[(200, {}, load("wham_full.json"))])
        s = codex.collect({}, f.deps())
        self.assertNotIn("SECRET", json.dumps(s))


class RolloutScanTests(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.home = tempfile.mkdtemp(prefix="kotabar-codex-")
        self.old = os.environ.get("CODEX_HOME")
        os.environ["CODEX_HOME"] = self.home
        codex.reset()
        self.now = time.time()

    def tearDown(self):
        import shutil
        shutil.rmtree(self.home, ignore_errors=True)
        if self.old is None:
            os.environ.pop("CODEX_HOME", None)
        else:
            os.environ["CODEX_HOME"] = self.old
        codex.reset()

    def put(self, day, name, mtime):
        d = os.path.join(self.home, "sessions", day)
        os.makedirs(d, exist_ok=True)
        path = os.path.join(d, f"rollout-{name}.jsonl")
        with open(path, "w") as fh:
            fh.write("{}\n")
        os.utime(path, (mtime, mtime))
        return path

    def test_new_session_today_found_between_full_scans(self):
        old = self.put("2020/01/01", "old", self.now - 9000)
        self.assertEqual(codex.rollout_paths(1, self.now), [old])
        today = self.put(time.strftime("%Y/%m/%d", time.localtime(self.now)), "new", self.now)
        self.assertEqual(codex.rollout_paths(1, self.now + 2), [today])

    def test_old_folder_only_seen_on_full_scan(self):
        a = self.put("2020/01/01", "a", self.now - 9000)
        codex.rollout_paths(1, self.now)
        resumed = self.put("2020/01/02", "b", self.now)        # a file outside the recent folders
        self.assertEqual(codex.rollout_paths(1, self.now + 2), [a])
        self.assertEqual(codex.rollout_paths(1, self.now + codex.FULL_SCAN_EVERY), [resumed])

    def test_known_file_written_again_moves_to_top(self):
        a = self.put("2020/01/01", "a", self.now - 9000)
        b = self.put("2020/01/02", "b", self.now - 8000)
        self.assertEqual(codex.rollout_paths(1, self.now), [b])
        os.utime(a, (self.now, self.now))
        self.assertEqual(codex.rollout_paths(1, self.now + 2), [a])


if __name__ == "__main__":
    unittest.main()
