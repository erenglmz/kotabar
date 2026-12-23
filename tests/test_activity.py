"""Daily Claude Code activity tests. Run: python3 -m unittest discover -s tests"""
import json
import os
import shutil
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "plugin", "helper"))

import activity  # noqa: E402
import agents  # noqa: E402


def asst(mid, ts, inp=10, cache_w=0, cache_r=1000, out=5, model="claude-opus-5-5", typ="assistant"):
    return {"type": typ, "timestamp": ts, "requestId": "req_" + mid,
            "message": {"id": mid, "model": model, "role": "assistant",
                        "usage": {"input_tokens": inp, "cache_creation_input_tokens": cache_w,
                                  "cache_read_input_tokens": cache_r, "output_tokens": out}}}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self._env = {k: os.environ.get(k) for k in ("CLAUDE_CONFIG_DIR", "TZ", "XDG_STATE_HOME")}
        os.environ["CLAUDE_CONFIG_DIR"] = self.tmp
        os.environ["XDG_STATE_HOME"] = os.path.join(self.tmp, "state")   # no account list: the default folder
        os.environ["TZ"] = "Europe/Istanbul"
        time.tzset()
        self.proj = os.path.join(self.tmp, "projects", "-home-x")
        os.makedirs(self.proj)
        activity.reset()

    def tearDown(self):
        for k, v in self._env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        time.tzset()
        shutil.rmtree(self.tmp)
        activity.reset()

    def write(self, rel, lines, mode="w", newline=True):
        path = os.path.join(self.proj, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, mode) as fh:
            for i, x in enumerate(lines):
                fh.write((x if isinstance(x, str) else json.dumps(x)))
                if newline or i < len(lines) - 1:
                    fh.write("\n")
        return path

    def collect(self, store=None, force=True):
        store = {} if store is None else store
        activity.collect(store, force=force)
        return store


class ParseTest(Base):
    def test_model_picker_has_no_daily_usage(self):
        with open(os.path.join(HERE, "fixtures", "claude", "model_picker.jsonl")) as fh:
            rows = [json.loads(line) for line in fh]
        self.write("picker.jsonl", rows[:4])
        store = self.collect()
        self.assertEqual((store["days"]["2026-12-20"]["tokens"], store["days"]["2026-12-20"]["responses"]),
                         (261, 1))
        self.write("picker.jsonl", rows[4:7], mode="a")
        self.collect(store)
        self.assertEqual((store["days"]["2026-12-20"]["tokens"], store["days"]["2026-12-20"]["responses"]),
                         (261, 1))
        self.write("picker.jsonl", rows[7:], mode="a")
        self.collect(store)
        day = store["days"]["2026-12-20"]
        self.assertEqual((day["tokens"], day["responses"], day["by_model"]),
                         (55216, 2, {"claude-opus-5-5": 261, "claude-haiku-4-5-20251001": 54955}))

    def test_dedupe_same_message_split_over_lines(self):
        """Claude splits a reply into one line per content block; the same id once, with the largest value."""
        self.write("s1.jsonl", [
            {"type": "user", "timestamp": "2026-12-01T08:00:00Z", "message": {"role": "user", "content": "x"}},
            asst("msg_a", "2026-12-01T08:00:01Z", out=1),
            asst("msg_a", "2026-12-01T08:00:02Z", out=5),
            asst("msg_a", "2026-12-01T08:00:03Z", out=5),
            asst("msg_b", "2026-12-01T08:01:00Z", inp=3, cache_w=100, out=7),
        ])
        d = self.collect()["days"]["2026-12-01"]
        self.assertEqual(d["responses"], 2)
        self.assertEqual(d["tokens"], (10 + 5) + (3 + 100 + 7))   # cache reads excluded

    def test_synthetic_and_noise_ignored(self):
        self.write("s1.jsonl", [
            asst("msg_s", "2026-12-01T08:00:00Z", model="<synthetic>"),
            asst("msg_p", "2026-12-01T08:00:00Z", typ="progress"),
            {"type": "assistant", "timestamp": "2026-12-01T08:00:00Z", "message": {"id": "msg_n"}},
            "{bozuk json \"usage\" \"assistant\"",
            "",
            asst("msg_ok", "2026-12-01T08:00:00Z"),
        ])
        self.assertEqual(self.collect()["days"]["2026-12-01"]["responses"], 1)

    def test_subagents_and_cross_file_duplicates(self):
        self.write("s1.jsonl", [asst("msg_1", "2026-12-01T08:00:00Z")])
        self.write("s1/subagents/agent-x.jsonl", [asst("msg_2", "2026-12-01T09:00:00Z")])
        self.write("s2.jsonl", [asst("msg_1", "2026-12-01T08:00:00Z")])   # forked session copy
        self.assertEqual(self.collect()["days"]["2026-12-01"]["responses"], 2)

    def test_local_day(self):
        self.write("s1.jsonl", [asst("msg_1", "2026-11-30T21:30:00Z")])   # 1 December 00:30 in Istanbul
        self.assertIn("2026-12-01", self.collect()["days"])


class ByModelTest(Base):
    """Per-model daily tokens: the split always sums to the day's total and moves with it."""

    def test_two_models_sum_to_the_day(self):
        self.write("s1.jsonl", [
            asst("msg_a", "2026-12-01T08:00:01Z", out=1, model="claude-opus-5-5"),
            asst("msg_a", "2026-12-01T08:00:02Z", out=5, model="claude-opus-5-5"),   # same reply, larger
            asst("msg_b", "2026-12-01T08:01:00Z", inp=3, cache_w=100, out=7, model="claude-haiku-5-5"),
            asst("msg_c", "2026-12-01T09:00:00Z", inp=20, out=0, model="claude-opus-5-5"),
            asst("msg_s", "2026-12-01T09:01:00Z", inp=999, model="<synthetic>"),       # not counted
        ])
        d = self.collect()["days"]["2026-12-01"]
        self.assertEqual(d["by_model"], {"claude-opus-5-5": (10 + 5) + 20, "claude-haiku-5-5": 3 + 100 + 7})
        self.assertEqual(sum(d["by_model"].values()), d["tokens"])

    def test_merge_keeps_the_split_with_its_total(self):
        store = {"days": {"2026-12-01": {"tokens": 100, "responses": 2, "by_model": {"m-old": 100}}}}
        activity.merge(store, {"2026-12-01": {"tokens": 40, "responses": 1, "by_model": {"m-new": 40}}}, None)
        self.assertEqual(store["days"]["2026-12-01"]["by_model"], {"m-old": 100})    # smaller scan loses
        activity.merge(store, {"2026-12-01": {"tokens": 150, "responses": 3,
                                              "by_model": {"m-old": 100, "m-new": 50}}}, None)
        self.assertEqual(store["days"]["2026-12-01"]["tokens"], 150)
        self.assertEqual(store["days"]["2026-12-01"]["by_model"], {"m-old": 100, "m-new": 50})
        activity.merge(store, {"2026-12-01": {"tokens": 200, "responses": 4}}, None)
        self.assertNotIn("by_model", store["days"]["2026-12-01"])                     # no stale split

    def test_merge_fills_missing_split_when_counts_match(self):
        day = "2026-12-01"
        store = {"days": {day: {"tokens": 100, "responses": 2}}}
        fresh = {day: {"tokens": 100, "responses": 2, "by_model": {"a": 60, "b": 40}}}
        activity.merge(store, fresh, None)
        self.assertEqual(store["days"][day]["by_model"], {"a": 60, "b": 40})
        self.assertIsNot(store["days"][day]["by_model"], fresh[day]["by_model"])

    def test_merge_keeps_existing_split_when_counts_match(self):
        day = "2026-12-01"
        store = {"days": {day: {"tokens": 100, "responses": 2, "by_model": {"a": 100}}}}
        fresh = {day: {"tokens": 100, "responses": 2, "by_model": {"a": 60, "b": 40}}}
        activity.merge(store, fresh, None)
        self.assertEqual(store["days"][day]["by_model"], {"a": 100})

    def test_merge_leaves_split_missing_when_token_total_is_smaller(self):
        day = "2026-12-01"
        store = {"days": {day: {"tokens": 100, "responses": 2}}}
        fresh = {day: {"tokens": 90, "responses": 2, "by_model": {"a": 50, "b": 40}}}
        activity.merge(store, fresh, None)
        self.assertEqual(store["days"][day], {"tokens": 100, "responses": 2})

    def test_survives_the_persisted_store_and_restart(self):
        p = self.write("old.jsonl", [asst("m1", "2026-11-20T08:00:00Z", model="claude-opus-5-5"),
                                     asst("m2", "2026-11-20T09:00:00Z", model="claude-sonnet-5-5")])
        self.write("new.jsonl", [asst("m3", "2026-12-01T08:00:00Z")])
        store = json.loads(json.dumps(self.collect()))                                # through JSON
        os.remove(p)
        activity.reset()
        self.collect(store)
        self.assertEqual(store["days"]["2026-11-20"]["by_model"],
                         {"claude-opus-5-5": 15, "claude-sonnet-5-5": 15})

    def test_old_store_without_by_model_loads(self):
        old = {"version": 1, "since": "2026-10-01", "days": {"2026-10-02": {"tokens": 999, "responses": 3}}}
        self.write("a.jsonl", [asst("m1", "2026-12-01T10:00:00Z", inp=100, out=0)])
        store = self.collect(dict(old))
        self.assertEqual(store["days"]["2026-10-02"]["tokens"], 999)
        self.assertNotIn("by_model", store["days"]["2026-10-02"])
        self.assertEqual(store["days"]["2026-12-01"]["by_model"], {"claude-opus-5-5": 100})

    def test_reply_without_a_model_counts_only_in_the_total(self):
        x = asst("m1", "2026-12-01T08:00:00Z", inp=7, out=0)
        del x["message"]["model"]
        self.write("s1.jsonl", [x, asst("m2", "2026-12-01T09:00:00Z", inp=3, out=0)])
        d = self.collect()["days"]["2026-12-01"]
        self.assertEqual((d["tokens"], d["by_model"]), (10, {"claude-opus-5-5": 3}))


class IncrementalTest(Base):
    def test_oversized_line_at_budget_boundary_keeps_scan_moving(self):
        path = self.write("oversized.jsonl", ["x" * (2 * agents.MAX_LINE + 1),
                                              asst("m1", "2026-12-01T08:00:00Z")])
        self.assertEqual(activity.ROUND_BUDGET, agents.MAX_LINE)
        store = self.collect(force=False)
        self.assertGreaterEqual(activity._files[path].get("offset", 0), agents.MAX_LINE)
        self.assertFalse(store["complete"])
        for _ in range(3):
            self.collect(store, force=False)
        self.assertTrue(store["complete"])
        self.assertEqual(activity._files[path]["offset"], os.path.getsize(path))
        self.assertEqual(store["days"]["2026-12-01"]["responses"], 1)

    def test_append_and_half_line(self):
        p = self.write("s1.jsonl", [asst("msg_1", "2026-12-01T08:00:00Z")])
        store = self.collect()
        self.assertEqual(store["days"]["2026-12-01"]["responses"], 1)
        line = json.dumps(asst("msg_2", "2026-12-01T09:00:00Z"))
        with open(p, "a") as fh:
            fh.write(line[:20])                       # half line while Claude Code is writing
        self.collect(store)
        self.assertEqual(store["days"]["2026-12-01"]["responses"], 1)
        with open(p, "a") as fh:
            fh.write(line[20:] + "\n")
        self.collect(store)
        self.assertEqual(store["days"]["2026-12-01"]["responses"], 2)

    def test_deleted_transcript_kept_after_restart(self):
        """Claude Code deletes an old log and the watcher restarts: that day's total stays with us."""
        p = self.write("old.jsonl", [asst("msg_1", "2026-11-20T08:00:00Z"), asst("msg_2", "2026-11-20T09:00:00Z")])
        self.write("new.jsonl", [asst("msg_3", "2026-12-01T08:00:00Z")])
        store = self.collect()
        os.remove(p)
        activity.reset()                               # restart: memory is empty
        self.collect(store)
        self.assertEqual(store["days"]["2026-11-20"]["responses"], 2)
        self.assertEqual(store["days"]["2026-12-01"]["responses"], 1)

    def test_budget_spreads_first_scan(self):
        for i in range(30):
            self.write(f"s{i}.jsonl", [asst(f"msg_{i}_{j}", "2026-12-01T08:00:00Z") for j in range(50)])
        old = activity.ROUND_BUDGET
        activity.ROUND_BUDGET = 4096
        try:
            store = self.collect(force=False)
            self.assertFalse(store["complete"])
            self.assertEqual(activity.due(store, time.time()), (True, False))
            for _ in range(500):
                if store["complete"]:
                    break
                self.collect(store, force=False)
            self.assertTrue(store["complete"])
            self.assertEqual(store["days"]["2026-12-01"]["responses"], 1500)
        finally:
            activity.ROUND_BUDGET = old

    def test_force_reads_everything(self):
        for i in range(10):
            self.write(f"s{i}.jsonl", [asst(f"msg_{i}_{j}", "2026-12-01T08:00:00Z") for j in range(50)])
        old = activity.ROUND_BUDGET
        activity.ROUND_BUDGET = 4096
        try:
            store = self.collect(force=True)
            self.assertTrue(store["complete"])
            self.assertEqual(store["days"]["2026-12-01"]["responses"], 500)
        finally:
            activity.ROUND_BUDGET = old


def past_due(ts):
    return {"type": "assistant", "timestamp": ts, "isApiErrorMessage": True,
            "message": {"id": "x", "model": "<synthetic>", "role": "assistant",
                        "content": [{"type": "text", "text": "Claude Code can't use your Claude subscription, "
                                     "usually because a payment is past due."}],
                        "usage": {"input_tokens": 0, "output_tokens": 0}}}


class SubscriptionTest(Base):
    def test_lapse_days_and_resubscription(self):
        """A copy of a real event: error on 24 November 17:02, error on 26 November, back on 30 November 21:37."""
        self.write("s1.jsonl", [
            asst("m1", "2026-11-24T13:59:00Z"),                      # 16:59 last success
            past_due("2026-11-24T14:02:00Z"),                        # 17:02
            past_due("2026-11-26T05:15:00Z"),
            asst("m2", "2026-11-30T18:37:00Z"),                      # 21:37
            asst("m3", "2026-12-01T08:00:00Z"),
        ])
        store = self.collect()
        self.assertEqual(store["resubscribed"], "2026-11-30")
        nosub, resub = activity.subscription(store["days"], "2026-12-01")
        self.assertEqual(sorted(nosub), ["2026-11-25", "2026-11-26", "2026-11-27", "2026-11-28", "2026-11-29"])
        self.assertEqual(resub, "2026-11-30")
        self.assertEqual(store["days"]["2026-11-26"]["tokens"], 0)   # an error is not a reply

    def test_other_synthetic_errors_are_not_lapses(self):
        x = past_due("2026-11-24T14:02:00Z")
        x["message"]["content"][0]["text"] = "API Error: 529 Overloaded"
        self.write("s1.jsonl", [x, asst("m1", "2026-11-25T08:00:00Z")])
        store = self.collect()
        self.assertNotIn("last_err", store["days"].get("2026-11-24", {}))
        self.assertIsNone(store.get("resubscribed"))

    def test_same_day_fix_is_not_a_new_period(self):
        self.write("s1.jsonl", [past_due("2026-11-24T08:00:00Z"), asst("m1", "2026-11-24T12:00:00Z")])
        store = self.collect()
        self.assertIsNone(store.get("resubscribed"))
        self.assertEqual(activity.subscription(store["days"], "2026-11-25"), (set(), None))

    def test_ongoing_lapse_until_today(self):
        self.write("s1.jsonl", [asst("m1", "2026-12-28T08:00:00Z"), past_due("2026-12-31T08:00:00Z")])
        store = self.collect()
        nosub, _ = activity.subscription(store["days"], "2027-01-03")
        self.assertEqual(sorted(nosub), ["2026-12-31", "2027-01-01", "2027-01-02", "2027-01-03"])

    def test_resubscribed_survives_pruning(self):
        self.write("s1.jsonl", [past_due("2026-11-24T14:02:00Z"), asst("m2", "2026-11-30T18:37:00Z")])
        store = self.collect()
        store["days"].pop("2026-11-24")                              # old day pruned
        store["days"].pop("2026-11-30")
        activity.merge(store, {}, None)
        self.assertEqual(store["resubscribed"], "2026-11-30")


class PruneTest(Base):
    def test_pruning_moves_coverage_forward(self):
        store = {"since": "2025-01-01", "days": {}}
        fresh = {f"2025-{m:02d}-{d:02d}": {"tokens": 1, "responses": 1}
                 for m in range(1, 13) for d in (1, 10, 20)}            # 36 days
        old = activity.KEEP_DAYS
        activity.KEEP_DAYS = 10
        try:
            activity.merge(store, fresh, None)
        finally:
            activity.KEEP_DAYS = old
        self.assertEqual(len(store["days"]), 10)
        self.assertEqual(store["since"], min(store["days"]))           # pruned days are "no record"
        self.assertEqual(store["since"], "2025-09-20")              # last 10 days: 20 September–20 December


class CoverageTest(Base):
    def test_since_is_day_after_oldest_mtime_and_only_grows_back(self):
        a = self.write("a.jsonl", [asst("msg_1", "2026-10-26T08:00:00Z")])
        b = self.write("b.jsonl", [asst("msg_2", "2026-12-01T08:00:00Z")])
        t = time.mktime((2026, 11, 3, 15, 0, 0, 0, 0, -1))
        os.utime(a, (t, t))
        os.utime(b, (t + 20 * 86400, t + 20 * 86400))
        store = self.collect()
        self.assertEqual(store["since"], "2026-11-04")   # 3 November may be incomplete, the 4th is complete
        self.assertIn("2026-10-26", store["days"])       # kept, but the grid draws it as "before coverage"
        os.remove(a)                                     # deleted: coverage never shrinks back
        activity.reset()
        self.collect(store)
        self.assertEqual(store["since"], "2026-11-04")

    def test_no_transcripts_starts_today(self):
        store = self.collect()
        self.assertEqual(store["since"], activity.local_day(time.time()))
        self.assertEqual(store.get("days"), {})


class AccountsTest(Base):
    """Several Claude accounts: the grid draws their sum; the primary account keeps the period."""

    def setUp(self):
        super().setUp()
        self.alt = os.path.join(self.tmp, "alt")
        self.alt_proj = os.path.join(self.alt, "projects", "-home-y")
        os.makedirs(self.alt_proj)
        state = os.path.join(self.tmp, "state", "kotabar")
        os.makedirs(state)
        self.config = os.path.join(state, "config.json")
        self.follow(alt_enabled=True)

    def follow(self, alt_enabled=True, alt=True):
        items = [{"id": "claude", "provider": "claude", "name": "main", "dir": "", "color": "orange",
                  "enabled": True}]
        if alt:
            items.append({"id": "claude-alt", "provider": "claude", "name": "alt", "dir": self.alt,
                          "color": "blue", "enabled": alt_enabled})
        with open(self.config, "w") as fh:
            json.dump({"accounts": items}, fh)

    def write_alt(self, lines):
        with open(os.path.join(self.alt_proj, "s.jsonl"), "w") as fh:
            fh.write("".join(json.dumps(x) + "\n" for x in lines))

    def test_sum_with_per_account_breakdown(self):
        self.write("a.jsonl", [asst("m1", "2026-12-01T10:00:00Z", inp=100, out=0)])
        self.write_alt([asst("a1", "2026-12-01T11:00:00Z", inp=40, out=0),
                        asst("a2", "2026-12-02T11:00:00Z", inp=7, out=0)])
        store = self.collect()
        self.assertEqual(store["days"]["2026-12-01"]["tokens"], 140)
        self.assertEqual(store["days"]["2026-12-01"]["responses"], 2)
        self.assertEqual(store["days"]["2026-12-01"]["by_account"], {"claude": 100, "claude-alt": 40})
        self.assertEqual(store["days"]["2026-12-02"]["tokens"], 7)
        self.assertEqual(store["accounts"]["claude-alt"]["days"]["2026-12-02"]["tokens"], 7)

    def test_combine_sums_per_model(self):
        self.write("a.jsonl", [asst("m1", "2026-12-01T10:00:00Z", inp=100, out=0, model="claude-opus-5-5")])
        self.write_alt([asst("a1", "2026-12-01T11:00:00Z", inp=40, out=0, model="claude-opus-5-5"),
                        asst("a2", "2026-12-01T12:00:00Z", inp=7, out=0, model="claude-haiku-5-5")])
        d = self.collect()["days"]["2026-12-01"]
        self.assertEqual(d["by_model"], {"claude-opus-5-5": 140, "claude-haiku-5-5": 7})
        self.assertEqual(sum(d["by_model"].values()), d["tokens"])

    def test_turning_an_account_off_leaves_it_out_and_removing_forgets_it(self):
        self.write("a.jsonl", [asst("m1", "2026-12-01T10:00:00Z", inp=100, out=0)])
        self.write_alt([asst("a1", "2026-12-01T11:00:00Z", inp=40, out=0)])
        store = self.collect()
        self.follow(alt_enabled=False)
        self.collect(store, force=False)
        self.assertEqual(store["days"]["2026-12-01"]["tokens"], 100)
        self.assertNotIn("by_account", store["days"]["2026-12-01"])
        self.assertIn("claude-alt", store["accounts"])      # kept while it is only turned off
        self.follow(alt=False)
        self.collect(store, force=False)
        self.assertNotIn("claude-alt", store["accounts"])

    def test_the_primary_account_keeps_the_period_and_coverage(self):
        self.write("a.jsonl", [asst("m1", "2026-11-20T10:00:00Z")])
        self.write_alt([past_due("2026-11-25T09:00:00Z")])   # alt's lapse is not main's
        store = self.collect()
        self.assertEqual(store["since"], store["accounts"]["claude"]["since"])
        self.assertNotIn("last_err", store["days"].get("2026-11-25", {}))
        nosub, _ = activity.subscription(store["days"], "2026-11-26")
        self.assertNotIn("2026-11-25", nosub)

    def test_no_claude_account_in_the_list_falls_back_to_the_default_folder(self):
        with open(self.config, "w") as fh:
            json.dump({"accounts": [{"id": "codex", "provider": "codex", "dir": ""}]}, fh)
        self.write("a.jsonl", [asst("m1", "2026-12-01T10:00:00Z", inp=100, out=0)])
        store = self.collect()                         # used to raise KeyError: 'claude'
        self.assertEqual(store["days"]["2026-12-01"]["tokens"], 100)

    def test_old_record_goes_to_the_primary_when_the_default_folder_is_not_followed(self):
        with open(self.config, "w") as fh:
            json.dump({"accounts": [{"id": "claude-alt", "provider": "claude", "dir": self.alt}]}, fh)
        old = {"version": 1, "since": "2026-10-01", "days": {"2026-10-02": {"tokens": 999, "responses": 3}}}
        store = self.collect(dict(old))
        self.assertEqual(store["accounts"]["claude-alt"]["days"]["2026-10-02"]["tokens"], 999)

    def test_old_single_account_record_moves_to_the_default_account(self):
        old = {"version": 1, "since": "2026-10-01", "days": {"2026-10-02": {"tokens": 999, "responses": 3}}}
        store = self.collect(dict(old))
        self.assertEqual(store["accounts"]["claude"]["days"]["2026-10-02"]["tokens"], 999)
        self.assertEqual(store["days"]["2026-10-02"]["tokens"], 999)     # a deleted log's day survives


if __name__ == "__main__":
    unittest.main()
