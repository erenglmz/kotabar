"""Claude provider tests. Run: python3 -m unittest discover -s tests"""
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import claude  # noqa: E402
import common  # noqa: E402
from common import parse_iso  # noqa: E402

NOW = parse_iso("2026-11-17T01:00:00+00:00")  # before the resets in the fixtures
HOUR = 3600


def fixture(name):
    with open(os.path.join(HERE, "fixtures", "claude", name)) as fh:
        return json.load(fh)


class Fake:
    """Fake outside world: clock, credentials file, HTTP, CLI."""

    def __init__(self, creds=None, responses=None, renew_to=None, cli="/usr/bin/claude"):
        self.t = NOW
        self.creds = creds if creds is not None else {"token": "tok-1", "expires_at": NOW + 6 * HOUR}
        self.responses = list(responses or [])
        self.renew_to = renew_to          # credentials after refresh (None: unchanged)
        self.cli_path = cli
        self.http_calls = []
        self.renew_calls = 0
        self.creds_after_first_read = None  # 401 scenario: credentials that change on the second read
        self.obs = None                     # status line observation

    def deps(self):
        return claude.Deps(now=lambda: self.t, http=self.http, read_creds=self.read,
                           cli=lambda: self.cli_path, renew=self.renew, observation=lambda: self.obs)

    def read(self):
        return dict(self.creds) if self.creds is not None else None

    def http(self, url, headers):
        self.http_calls.append(headers["Authorization"])
        if self.creds_after_first_read is not None:
            self.creds, self.creds_after_first_read = self.creds_after_first_read, None
        return self.responses.pop(0) if self.responses else (None, {}, None)

    def renew(self, cli):
        self.renew_calls += 1
        if self.renew_to is not None:
            self.creds = dict(self.renew_to)


OK = (200, {}, None)


def ok(name="usage_ok.json"):
    return (200, {}, fixture(name))


class ParseTests(unittest.TestCase):
    def test_limits_main_shape(self):
        w = claude.parse_usage(fixture("usage_ok.json"))
        self.assertEqual([x["id"] for x in w], ["session", "weekly", "weekly:Fable"])
        self.assertEqual([x["percent"] for x in w], [54, 16, 12])
        self.assertEqual(w[0]["resets_at"], parse_iso("2026-11-17T02:50:00.495460+00:00"))

    def test_legacy_fallback(self):
        w = claude.parse_usage(fixture("usage_legacy.json"))
        self.assertEqual([(x["id"], x["percent"]) for x in w], [("session", 54.0), ("weekly", 16.0)])

    def test_rolled_session_filled_from_legacy_and_unknown_kind_skipped(self):
        w = claude.parse_usage(fixture("usage_session_rolled.json"))
        self.assertEqual([(x["id"], x["percent"]) for x in w], [("session", 3.0), ("weekly", 16)])

    def test_empty_session_slots_are_unused_not_weekly_only(self):
        for block in ({}, None, {"utilization": None, "resets_at": None},
                      {"utilization": 0, "resets_at": None}):
            with self.subTest(block=block):
                body = fixture("usage_legacy.json")
                body["five_hour"] = block
                body["seven_day"]["utilization"] = 33
                windows = claude.parse_usage(body)
                self.assertEqual([(w["id"], w["percent"]) for w in windows], [("session", 0), ("weekly", 33)])

    def test_empty_modern_session_uses_the_legacy_measurement_if_available(self):
        body = fixture("usage_ok.json")
        body["limits"][0].update(percent=None, resets_at=None)
        self.assertEqual(claude.parse_usage(body)[0]["percent"], 54)
        del body["five_hour"]
        self.assertEqual(claude.parse_usage(body)[0]["percent"], 0)
        body["limits"][0]["resets_at"] = "2026-11-17T02:50:00Z"
        self.assertEqual(claude.parse_usage(body)[0]["id"], "session")
        self.assertIsNone(claude.parse_usage(body)[0]["percent"])

    def test_weekly_only_response_has_no_session(self):
        body = fixture("usage_legacy.json")
        del body["five_hour"]
        self.assertEqual([w["id"] for w in claude.parse_usage(body)], ["weekly"])

    def test_garbage(self):
        self.assertEqual(claude.parse_usage(None), [])
        self.assertEqual(claude.parse_usage({"limits": [{"kind": "session", "percent": "54"}]}), [])
        self.assertEqual(claude.parse_usage({"limits": "x", "five_hour": {"utilization": True}}), [])

    def test_odd_shaped_item_only_loses_itself(self):
        # A scoped weekly whose model is not an object, or a non-list `limits`, must not raise:
        # the exception left every later round without a reading or an error.
        body = {"limits": [{"kind": "session", "percent": 54},
                           {"kind": "weekly_scoped", "percent": 12, "scope": {"model": "Fable"}}]}
        self.assertEqual([(x["id"], x["percent"]) for x in claude.parse_usage(body)], [("session", 54)])
        body = {"limits": 7, "five_hour": {"utilization": 3}}
        self.assertEqual([(x["id"], x["percent"]) for x in claude.parse_usage(body)], [("session", 3)])


class CollectTests(unittest.TestCase):
    def test_happy_path(self):
        f = Fake(responses=[ok()])
        s = claude.collect({}, f.deps())
        self.assertIsNone(s["error"])
        self.assertEqual(s["reading"]["measured_at"], NOW)
        self.assertEqual(f.renew_calls, 0)
        v = claude.view(s, NOW + 60)
        self.assertEqual(v["status"], "ok")
        self.assertEqual(v["windows"][0]["percent"], 54)
        self.assertFalse(v["windows"][0]["stale"])

    def test_no_login_hides_provider(self):
        f = Fake()
        f.creds = None
        s = claude.collect({"reading": {"windows": []}}, f.deps())
        self.assertFalse(s["present"])
        self.assertIsNone(claude.view(s, NOW))
        self.assertEqual(f.http_calls, [])

    def test_expired_token_is_renewed_then_fetched(self):
        f = Fake(creds={"token": "old", "expires_at": NOW - 8 * HOUR},
                 renew_to={"token": "new", "expires_at": NOW + 8 * HOUR}, responses=[ok()])
        s = claude.collect({}, f.deps())
        self.assertEqual(f.renew_calls, 1)
        self.assertEqual(f.http_calls, ["Bearer new"])
        self.assertIsNone(s["error"])
        self.assertEqual(s["renew"]["failures"], 0)

    def test_expired_token_never_sent_when_renewal_fails(self):
        f = Fake(creds={"token": "old", "expires_at": NOW - HOUR}, responses=[ok()])
        s = claude.collect({}, f.deps())
        self.assertEqual(f.renew_calls, 1)
        self.assertEqual(f.http_calls, [])
        self.assertEqual(s["error"]["code"], "token_expired")
        # not retried right away for the same token; retried after a 2× wait
        f.t += claude.RENEW_COOLDOWN
        claude.collect(s, f.deps())
        self.assertEqual(f.renew_calls, 1)
        f.t += claude.RENEW_COOLDOWN
        claude.collect(s, f.deps())
        self.assertEqual(f.renew_calls, 2)

    def test_no_renewal_while_token_fresh(self):
        f = Fake(creds={"token": "t", "expires_at": NOW + claude.RENEW_MARGIN + 5}, responses=[ok()])
        claude.collect({}, f.deps())
        self.assertEqual(f.renew_calls, 0)

    def test_no_cli(self):
        f = Fake(creds={"token": "old", "expires_at": NOW - HOUR}, cli=None)
        s = claude.collect({}, f.deps())
        self.assertEqual(s["error"]["code"], "no_cli")
        self.assertEqual(f.http_calls, [])

    def test_401_rereads_and_retries_once(self):
        f = Fake(responses=[(401, {}, None), ok()])
        f.creds_after_first_read = {"token": "rotated", "expires_at": NOW + 8 * HOUR}
        s = claude.collect({}, f.deps())
        self.assertEqual(f.http_calls, ["Bearer tok-1", "Bearer rotated"])
        self.assertIsNone(s["error"])

    def test_401_same_token_is_needs_auth(self):
        f = Fake(responses=[(401, {}, None)])
        s = claude.collect({}, f.deps())
        self.assertEqual(len(f.http_calls), 1)
        self.assertEqual(s["error"]["code"], "needs_auth")

    def test_429_backoff_doubles_and_respects_retry_after(self):
        f = Fake(responses=[(429, {}, None), (429, {"Retry-After": "3600"}, None), ok()])
        s = claude.collect({}, f.deps())
        self.assertEqual(s["backoff_until"], NOW + 60)
        f.t += 30
        claude.collect(s, f.deps(), force=True)      # during the wait even a manual refresh sends no request
        self.assertEqual(len(f.http_calls), 1)
        f.t = NOW + 61
        claude.collect(s, f.deps(), force=True)
        self.assertEqual(s["backoff_until"], f.t + 3600)  # not 120: Retry-After extended it (even past the cap)
        f.t += 3601
        claude.collect(s, f.deps())
        self.assertIsNone(s["error"])
        self.assertEqual(s["backoff_n"], 0)

    def test_failure_keeps_last_reading_and_marks_stale(self):
        f = Fake(responses=[ok(), (None, {}, None)])
        s = claude.collect({}, f.deps())
        f.t += claude.STALE_AFTER + 1
        claude.collect(s, f.deps())
        self.assertEqual(s["error"]["code"], "network")
        v = claude.view(s, f.t)
        self.assertEqual(v["status"], "stale")
        self.assertTrue(v["windows"][0]["stale"])
        self.assertEqual(s["reading"]["windows"][0]["percent"], 54)  # the reading itself is kept

    def test_network_error_withholds_old_percent(self):
        # Without network the old percentage is not shown at all (not even greyed); the reset time stays.
        f = Fake(responses=[ok(), (None, {}, None), ok()])
        s = claude.collect({}, f.deps())
        f.t += claude.MIN_FETCH
        claude.collect(s, f.deps())
        v = claude.view(s, f.t)
        self.assertTrue(v["offline"])
        self.assertTrue(all(w["offline"] and w["percent"] is None for w in v["windows"]))
        self.assertIsNotNone(v["windows"][0]["resets_at"])
        self.assertEqual(v["error"]["code"], "network")
        f.t += claude.NETWORK_RETRY
        claude.collect(s, f.deps())          # back online
        v = claude.view(s, f.t)
        self.assertFalse(v["offline"])
        self.assertEqual(v["windows"][0]["percent"], 54)

    def test_protocol_change_keeps_last_reading(self):
        # The server changed its format: 200 but no field we know → nothing made up, the last reading stays and goes stale
        f = Fake(responses=[ok(), (200, {}, {"usage": {"session_pct": 40}})])
        s = claude.collect({}, f.deps())
        f.t += claude.MIN_FETCH
        claude.collect(s, f.deps())
        self.assertEqual(s["error"]["code"], "bad_response")
        self.assertEqual(s["reading"]["measured_at"], NOW)
        self.assertEqual(claude.view(s, f.t)["windows"][0]["percent"], 54)

    def test_fetch_floor(self):
        f = Fake(responses=[ok(), ok(), ok()])
        s = claude.collect({}, f.deps())
        f.t += claude.MIN_FETCH_FORCED
        claude.collect(s, f.deps())
        self.assertEqual(len(f.http_calls), 1)
        claude.collect(s, f.deps(), force=True)
        self.assertEqual(len(f.http_calls), 2)

    def test_window_reset_passed_hides_old_percent(self):
        f = Fake(responses=[ok()])
        s = claude.collect({}, f.deps())
        v = claude.view(s, parse_iso("2026-11-17T03:00:00+00:00"))  # the session reset at 02:50
        session = v["windows"][0]
        self.assertIsNone(session["percent"])
        self.assertTrue(session["reset_passed"])
        self.assertEqual(v["windows"][1]["percent"], 16)

    def test_empty_session_after_reset_replaces_old_measurement(self):
        body = fixture("usage_legacy.json")
        body["five_hour"] = {"utilization": None, "resets_at": None}
        body["seven_day"]["utilization"] = 33
        f = Fake(responses=[ok(), (200, {}, body), (None, {}, None)])
        s = claude.collect({}, f.deps())
        f.t = parse_iso("2026-11-17T03:00:00Z")
        claude.collect(s, f.deps())
        session, weekly = claude.view(s, f.t)["windows"]
        self.assertEqual((session["percent"], weekly["percent"]), (0, 33))
        self.assertTrue(session["not_started"])
        self.assertEqual(session["measured_at"], common.iso(f.t))
        f.t += claude.MIN_FETCH
        claude.collect(s, f.deps())
        self.assertTrue(all(w["offline"] and w["percent"] is None for w in claude.view(s, f.t)["windows"]))

    def test_response_with_only_an_empty_session_keeps_the_old_reading(self):
        # Nothing measured in it: a bad response, never a reading that drops the weekly windows.
        self.assertEqual(claude.parse_usage({"five_hour": None}), [])
        f = Fake(responses=[ok(), (200, {}, {"five_hour": None})])
        s = claude.collect({}, f.deps())
        before = [w["id"] for w in claude.view(s, f.t)["windows"]]
        f.t += claude.MIN_FETCH
        claude.collect(s, f.deps())
        self.assertEqual([w["id"] for w in claude.view(s, f.t)["windows"]], before)
        self.assertIn("weekly", before)

    def test_partial_response_keeps_previous_session_identity(self):
        body = fixture("usage_legacy.json")
        del body["five_hour"]
        f = Fake(responses=[ok(), (200, {}, body)])
        s = claude.collect({}, f.deps())
        f.t = parse_iso("2026-11-17T03:00:00Z")
        claude.collect(s, f.deps())
        session, weekly = claude.view(s, f.t)["windows"]
        self.assertEqual(session["id"], "session")
        self.assertTrue(session["reset_passed"])
        self.assertEqual(session["measured_at"], common.iso(NOW))

    def test_numeric_zero_without_reset_is_accepted_after_the_previous_reset(self):
        body = fixture("usage_legacy.json")
        body["five_hour"] = {"utilization": 0, "resets_at": None}
        f = Fake(responses=[ok(), (200, {}, body), (200, {}, body)])
        s = claude.collect({}, f.deps())
        f.t += claude.MIN_FETCH
        claude.collect(s, f.deps())
        self.assertEqual(claude.view(s, f.t)["windows"][0]["percent"], 54)
        f.t = parse_iso("2026-11-17T03:00:00Z")
        claude.collect(s, f.deps())
        session = claude.view(s, f.t)["windows"][0]
        self.assertEqual(session["percent"], 0)
        self.assertIsNone(session["resets_at"])

    def test_store_never_contains_token(self):
        f = Fake(creds={"token": "SECRET-old", "expires_at": NOW - HOUR},
                 renew_to={"token": "SECRET-new", "expires_at": NOW + 8 * HOUR}, responses=[ok()])
        s = claude.collect({}, f.deps())
        self.assertNotIn("SECRET", json.dumps(s))
        self.assertNotIn("SECRET", json.dumps(claude.view(s, NOW)))


class ObservationTests(unittest.TestCase):
    def obs(self, t, five=None, seven=None, five_reset=None):
        out = {"measured_at": t}
        if five is not None:
            out["session"] = (five, five_reset)
        if seven is not None:
            out["weekly"] = (seven, None)
        return out

    def test_newer_statusline_overrides_api_keeps_scoped_window(self):
        f = Fake(responses=[ok()])
        s = claude.collect({}, f.deps())
        f.t += claude.MIN_FETCH - 1
        f.obs = self.obs(f.t - 5, five=61.0, seven=17.0, five_reset=parse_iso("2026-11-17T02:50:00+00:00"))
        claude.collect(s, f.deps())        # rate limit: no API call, the observation is merged
        self.assertEqual(len(f.http_calls), 1)
        v = claude.view(s, f.t)
        ws = {w["id"]: w for w in v["windows"]}
        self.assertEqual((ws["session"]["percent"], ws["session"]["source"]), (61.0, "statusline"))
        self.assertEqual((ws["weekly"]["percent"], ws["weekly"]["source"]), (17.0, "statusline"))
        self.assertEqual((ws["weekly:Fable"]["percent"], ws["weekly:Fable"]["source"]), (12, "api"))
        self.assertEqual(v["status"], "ok")

    def test_a_reading_without_a_reset_keeps_the_known_one(self):
        reset = NOW + 30
        window = lambda pct, at: {"id": "session", "percent": pct, "resets_at": at}
        old = {"windows": [dict(window(80, reset), measured_at=NOW)], "measured_at": NOW, "source": "api"}
        api = claude._monotonic_api(old, [window(81, None)], NOW + 5)
        self.assertEqual((api[0]["percent"], api[0]["resets_at"]), (81, reset))
        s = {"reading": old}
        claude.merge_observation(s, self.obs(NOW + 5, five=81), NOW + 5)
        claude.merge_observation(s, self.obs(NOW + 10, five=3), NOW + 10)     # an idle session's old value
        w = s["reading"]["windows"][0]
        self.assertEqual((w["percent"], w["resets_at"]), (81, reset))

    def test_idle_session_stale_value_does_not_flip(self):
        # An idle session writes its old quota (39) with the current time every 5 s
        reset = parse_iso("2026-11-17T02:50:00+00:00")
        f = Fake(responses=[ok()])
        s = claude.collect({}, f.deps())
        f.t += 5
        f.obs = self.obs(f.t, five=60.0, seven=17.0, five_reset=reset)
        claude.collect(s, f.deps())
        for i, (pct, expect) in enumerate([(55.0, 60.0), (61.0, 61.0), (55.0, 61.0)]):
            f.t += 5
            f.obs = self.obs(f.t, five=pct, seven=17.0, five_reset=reset + 1)
            claude.collect(s, f.deps())
            self.assertEqual(claude.view(s, f.t)["windows"][0]["percent"], expect, i)

    def test_statusline_without_reset_accepts_only_equal_or_higher_usage(self):
        for percent in (53, 54, 55):
            with self.subTest(percent=percent):
                f = Fake(responses=[ok()])
                store = claude.collect({}, f.deps())
                f.t += 1
                f.obs = self.obs(f.t, five=percent)
                claude.collect(store, f.deps())
                window = claude.view(store, f.t)["windows"][0]
                expected = (54, "api", common.iso(NOW)) if percent < 54 else (percent, "statusline", common.iso(f.t))
                self.assertEqual((window["percent"], window["source"], window["measured_at"]),
                                 expected)

    def test_new_window_resets_monotonic_guard(self):
        reset = parse_iso("2026-11-17T02:50:00+00:00")
        f = Fake(responses=[ok(), (429, {}, None)])
        s = claude.collect({}, f.deps())
        f.t += 5
        f.obs = self.obs(f.t, five=80.0, seven=17.0, five_reset=reset)
        claude.collect(s, f.deps())
        f.t = reset + 1
        f.obs = self.obs(f.t, five=3.0, seven=17.0, five_reset=reset + 5 * HOUR)   # new window
        claude.collect(s, f.deps())
        self.assertEqual(claude.view(s, f.t)["windows"][0]["percent"], 3.0)
        f.t += 5
        f.obs = self.obs(f.t, five=80.0, seven=17.0, five_reset=reset)              # left over from the old window
        claude.collect(s, f.deps())
        self.assertEqual(claude.view(s, f.t)["windows"][0]["percent"], 3.0)

    def test_api_old_window_keeps_new_statusline_window(self):
        old_reset = NOW + claude.MIN_FETCH - 1
        new_reset = old_reset + claude.FIVE_HOURS
        delayed = (200, {}, {"five_hour": {"utilization": 80, "resets_at": common.iso(old_reset)}})
        f = Fake(responses=[delayed, delayed])
        store = claude.collect({}, f.deps())
        f.t = old_reset
        f.obs = self.obs(f.t, five=3, five_reset=new_reset)
        claude.collect(store, f.deps())
        f.t = NOW + claude.MIN_FETCH
        claude.collect(store, f.deps())
        self.assertEqual(len(f.http_calls), 2)
        window, = claude.view(store, f.t)["windows"]
        self.assertEqual((window["percent"], window["resets_at"], window["source"], window["measured_at"]),
                         (3, common.iso(new_reset), "statusline", common.iso(old_reset)))
        self.assertFalse(window.get("reset_passed"))

    def test_later_reset_requires_expired_window_or_api_confirmation(self):
        old_reset = "2026-12-16T04:00:00+03:00"
        new_reset = "2026-12-16T06:30:00+03:00"
        early = parse_iso("2026-12-16T03:40:00+03:00")
        late = parse_iso("2026-12-16T04:01:00+03:00")
        f = Fake(responses=[(200, {}, {"five_hour": {"utilization": 35, "resets_at": old_reset}}),
                            (200, {}, {"five_hour": {"utilization": 0, "resets_at": new_reset}})])
        f.t = parse_iso("2026-12-16T03:00:00+03:00")
        f.creds["expires_at"] = late + HOUR
        store = claude.collect({}, f.deps())
        f.obs = self.obs(early, five=0, seven=17, five_reset=parse_iso(new_reset))

        # A window cannot roll over before its old reset: the observation is another account's
        # and is dropped whole, its weekly value included.
        before = json.loads(json.dumps(store["reading"]))
        claude.merge_observation(store, f.obs, early)
        self.assertEqual(store["reading"], before)

        # Still dropped once the old reset has passed: it was measured before it.
        after_reset = {"reading": json.loads(json.dumps(before))}
        claude.merge_observation(after_reset, f.obs, late)
        self.assertEqual(after_reset["reading"], before)

        # A reading measured after the old reset may roll the window over.
        claude.merge_observation(after_reset, self.obs(late, five=0, seven=17, five_reset=parse_iso(new_reset)), late)
        rolled = after_reset["reading"]["windows"][0]
        self.assertEqual((rolled["percent"], rolled["resets_at"], rolled["source"]),
                         (0, parse_iso(new_reset), "statusline"))

        f.t = early
        claude.collect(store, f.deps())
        confirmed = store["reading"]["windows"][0]
        self.assertEqual((confirmed["percent"], confirmed["resets_at"], confirmed["source"], confirmed["measured_at"]),
                         (0, parse_iso(new_reset), "api", early))

    def test_another_accounts_weekly_does_not_leak_in_with_its_session(self):
        # Main at 35 % / 12 %; another account's status line says 1 % with a later session reset and
        # 82 % weekly with main's weekly reset. The weekly window alone would look like main's.
        session_reset = parse_iso("2026-12-16T04:00:00+03:00")
        weekly_reset = parse_iso("2026-12-20T10:00:00+03:00")
        t = parse_iso("2026-12-16T03:00:00+03:00")
        store = {"reading": {"measured_at": t, "source": "api", "windows": [
            {"id": "session", "label": "5h", "percent": 35, "resets_at": session_reset, "source": "api", "measured_at": t},
            {"id": "weekly", "label": "7d", "percent": 12, "resets_at": weekly_reset, "source": "api", "measured_at": t}]}}
        before = json.loads(json.dumps(store["reading"]))
        obs = {"measured_at": t + 600, "session": (1, parse_iso("2026-12-16T08:00:00+03:00")),
               "weekly": (82, weekly_reset)}
        claude.merge_observation(store, obs, t + 600)
        self.assertEqual(store["reading"], before)

    def test_kept_statusline_percent_keeps_its_own_source_and_time(self):
        # Status line 70 %, then 33 min later the API says 60 % in the same window: 70 stays
        # (usage never goes down), but as a status line value measured 33 min ago, not a fresh API one.
        reset = parse_iso("2026-11-17T02:50:00.495460+00:00")
        f = Fake(responses=[ok()])
        s = claude.collect({}, f.deps())
        f.t += 5
        obs_t = f.t
        f.obs = self.obs(obs_t, five=70.0, seven=17.0, five_reset=reset)
        claude.collect(s, f.deps())
        body = fixture("usage_ok.json")
        for item in body["limits"]:
            if item["kind"] == "session":
                item["percent"] = 60
        f.responses = [(200, {}, body)]
        f.t = obs_t + 33 * 60
        claude.collect(s, f.deps())
        v = claude.view(s, f.t)
        ws = {w["id"]: w for w in v["windows"]}
        self.assertEqual(ws["session"]["percent"], 70.0)
        self.assertEqual(ws["session"]["source"], "statusline")
        self.assertEqual(ws["session"]["measured_at"], common.iso(obs_t))
        self.assertTrue(ws["session"]["stale"])
        # The API's own fresh windows carry the API source and time.
        self.assertEqual((ws["weekly:Fable"]["source"], ws["weekly:Fable"]["measured_at"]),
                         ("api", common.iso(f.t)))
        self.assertFalse(ws["weekly:Fable"]["stale"])

    def test_older_statusline_ignored(self):
        f = Fake(responses=[ok()])
        f.obs = self.obs(NOW - 600, five=99.0, seven=99.0)
        s = claude.collect({}, f.deps())
        self.assertEqual(claude.view(s, NOW)["windows"][0]["percent"], 54)

    def test_statusline_works_while_token_expired(self):
        f = Fake(creds={"token": "old", "expires_at": NOW - HOUR})
        f.obs = self.obs(NOW - 10, five=70.0, seven=20.0)
        s = claude.collect({}, f.deps())
        self.assertEqual(f.http_calls, [])
        v = claude.view(s, NOW)
        self.assertEqual(v["windows"][0]["percent"], 70.0)
        self.assertEqual(v["error"]["code"], "token_expired")

    def test_read_observation_file(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump({"five": 54.0, "seven": 16.0, "five_reset": 1794883800, "seven_reset": 1794906000,
                       "epoch": 1794875494}, fh)
        try:
            o = claude.read_observation(fh.name)
            self.assertEqual(o, {"measured_at": 1794875494, "session": (54.0, 1794883800),
                                 "weekly": (16.0, 1794906000)})
            with open(fh.name, "w") as w:
                json.dump({"five": 0, "seven": 0, "epoch": 1}, w)
            self.assertIsNone(claude.read_observation(fh.name))  # all zeros = not measured
            with open(fh.name, "w") as w:
                w.write("{bozuk")
            self.assertIsNone(claude.read_observation(fh.name))
        finally:
            os.unlink(fh.name)


class DueTests(unittest.TestCase):
    def test_due_rules(self):
        f = Fake(responses=[ok()])
        s = claude.collect({}, f.deps())
        self.assertEqual(claude.due(s, NOW + claude.MIN_FETCH - 1), (False, False))
        self.assertEqual(claude.due(s, NOW + claude.MIN_FETCH), (True, False))
        # forced query when the session window resets at 02:50
        reset = parse_iso("2026-11-17T02:50:00.495460+00:00")
        s["last_fetch"] = reset - 100
        self.assertEqual(claude.due(s, reset + 1), (True, True))

    def test_due_network_retry_fast(self):
        f = Fake(responses=[(None, {}, None)])
        s = claude.collect({}, f.deps())
        self.assertEqual(claude.due(s, NOW + claude.NETWORK_RETRY), (True, False))

    def test_due_renewal_on_time(self):
        f = Fake(creds={"token": "t", "expires_at": NOW + 2 * HOUR}, responses=[ok()])
        s = claude.collect({}, f.deps())
        exp = NOW + 2 * HOUR
        self.assertEqual(claude.due(s, exp - claude.RENEW_MARGIN + 1), (True, False))

    def test_due_in_backoff(self):
        f = Fake(responses=[(429, {"Retry-After": "600"}, None)])
        s = claude.collect({}, f.deps())
        self.assertEqual(claude.due(s, NOW + 300), (False, False))


class UserAgentTests(unittest.TestCase):
    def test_user_agent_names_the_running_version_in_english(self):
        with open(os.path.join(HERE, "..", "plugin", "plugin.json")) as fh:
            version = json.load(fh)["version"]
        self.assertEqual(common.USER_AGENT, f"kotabar/{version} (Dux Shell plugin)")
        self.assertTrue(common.USER_AGENT.isascii())


if __name__ == "__main__":
    unittest.main()
