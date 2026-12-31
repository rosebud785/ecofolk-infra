"""The stop switch's rules, run from workflow.yaml through tests/sim.py (ecofolk-infra#270). Needs PyYAML.

    python3 -m unittest discover -s modules/spend_stop/tests -p 'test_*.py'

Proved here: the decision rules, which actions run and which calls they make, that one failure does not stop
the others, that a repeat changes nothing, and that neither switch answers the other's budget. Proved only by
the dev run: that Google accepts and evaluates the file the same way, the trigger, and the permissions.
"""

import base64
import datetime
import json
import pathlib
import sys
import types
import unittest

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(1, str(HERE.parent.parent / "billing_killswitch" / "function"))
try:
    import functions_framework  # noqa: F401
except ImportError:
    stub = types.ModuleType("functions_framework")
    stub.cloud_event = lambda f: f
    sys.modules["functions_framework"] = stub

import main as old_switch  # noqa: E402
import sim  # noqa: E402

NAME = "ecofolk-test-spend-stop"
SERVICE = "projects/p/locations/r/services/api"
PARENT = "projects/p/locations/r"
ENV = {
    "BUDGET_NAME": NAME,
    "STOP_PERCENT": "80",
    "API_SERVICE": SERVICE,
    "SCHEDULER_PARENT": PARENT,
    "KEEP_JOBS": "export-job",
}
NOW = datetime.datetime(2027, 3, 15, 12, tzinfo=datetime.timezone.utc)
RUN = "https://run.googleapis.com/v2/"
SCHEDULER = "https://cloudscheduler.googleapis.com/v1/"


class Project:
    """The project as the workflow sees it, over HTTP, plus every write it made."""

    def __init__(self, broken=()):
        self.broken, self.writes, self.calls = broken, [], 0
        self.scaling = {}
        self.reads_to_settle = 3
        self.jobs = {"sweep": "ENABLED", "export-job": "ENABLED", "already": "PAUSED", "sync": "ENABLED"}

    def __call__(self, method, url, query, body):
        self.calls += 1
        if any(part in f"{method} {url}" for part in self.broken):
            return 500, {}
        if method != "GET":
            self.writes.append((method, url, query, body))
        if url == RUN + SERVICE and method == "GET":
            self.reads_to_settle -= 1
            return 200, {"scaling": self.scaling, "reconciling": self.reads_to_settle > 0}
        if url == RUN + SERVICE and method == "PATCH":
            self.scaling = dict(body["scaling"])
            return 200, {}
        if url == SCHEDULER + PARENT + "/jobs":
            jobs = [{"name": f"{PARENT}/jobs/{n}", "state": s} for n, s in self.jobs.items()]
            # two pages, so a missed nextPageToken would lose the last jobs
            if not query["pageToken"]:
                return 200, {"jobs": jobs[:2], "nextPageToken": "2"}
            return 200, {"jobs": jobs[2:]}
        if url.endswith(":pause") and body is None:
            self.jobs[url.split("/")[-1][: -len(":pause")]] = "PAUSED"
            return 200, {}
        raise AssertionError(f"unexpected request {method} {url}")


def message(cost=80, budget=100, name=NAME, start="2027-03-01T08:00:00Z", **extra):
    note = {"budgetDisplayName": name, "costAmount": cost, "budgetAmount": budget, "costIntervalStart": start}
    note.update(extra)
    return note


def event(note, **extra):
    raw = note if isinstance(note, bytes) else json.dumps(note).encode()
    return {"data": {"message": {"data": base64.b64encode(raw).decode()}}, **extra}


def run(data, project=None, now=NOW):
    project = project or Project()
    workflow = sim.Workflow(ENV, project, now)
    return workflow.run(data), project, workflow.logs


class Decision(unittest.TestCase):
    def nothing(self, data, severity, words, now=NOW):
        result, project, logs = run(data, now=now)
        self.assertEqual((result["act"], project.calls), (False, 0))
        self.assertEqual([line["severity"] for line in logs], [severity], logs)
        self.assertIn(words, result["reason"])

    def acts(self, note, now=NOW):
        result, project, _ = run(event(note), now=now)
        self.assertTrue(result["act"])
        self.assertTrue(project.writes)

    def test_below_the_limit(self):
        self.nothing(event(message(cost=79.99)), "INFO", "not stopping: $79.99 is below $80")

    def test_exactly_at_and_above_the_limit(self):
        self.acts(message(cost=80))
        self.acts(message(cost=500.5))

    def test_a_raised_budget_does_not_stop(self):
        self.nothing(event(message(cost=82, budget=200)), "INFO", "below $160")

    def test_wrong_budget_name(self):
        for name in ("ecofolk-test-killswitch", NAME + "-2", "", None):
            with self.subTest(name=name):
                self.nothing(event(message(cost=999, name=name)), "INFO", "another budget")

    def test_amounts_missing_or_text_or_zero(self):
        for note in (
            message(cost=None),
            message(cost="999"),
            message(cost=True),
            message(budget=None),
            message(budget="100"),
        ):
            with self.subTest(note=note):
                self.nothing(event(note), "ERROR", "not a number")
        for budget in (0, -5):
            with self.subTest(budget=budget):
                self.nothing(event(message(budget=budget)), "ERROR", "not above 0")

    def test_bad_start(self):
        for start in (None, "soon", "2027-03-01T08:00:00"):
            with self.subTest(start=start):
                self.nothing(event(message(start=start)), "ERROR", "not a timestamp")

    def test_broken_messages(self):
        for data in (event(b"not json"), {"data": {}}, {}, None):
            with self.subTest(data=data):
                self.nothing(data, "ERROR", "could not be read")
        self.nothing(event([1]), "ERROR", "not an object")

    def test_last_months_message(self):
        self.nothing(event(message(start="2027-02-01T08:00:00Z")), "INFO", "for 2027-02")

    def test_the_month_of_the_message_is_read_in_pacific_time(self):
        # 03:00Z on 1 March is still February on US Pacific time.
        self.nothing(event(message(start="2027-03-01T03:00:00Z")), "INFO", "for 2027-02")

    def test_midnight_on_the_first_pacific_time(self):
        utc = datetime.timezone.utc
        # 07:00Z on 1 April is midnight Pacific (daylight time): a minute before it is still March.
        before = datetime.datetime(2027, 4, 1, 6, 59, tzinfo=utc)
        after = datetime.datetime(2027, 4, 1, 7, 1, tzinfo=utc)
        self.acts(message(), now=before)
        self.nothing(event(message()), "INFO", "not the current month", now=after)
        self.acts(message(start="2027-04-01T07:00:00Z"), now=after)

    def test_a_forecast_alone_never_stops(self):
        self.nothing(event(message(cost=1, forecastThresholdExceeded=2.0)), "INFO", "is below")

    def test_dry_run_changes_nothing(self):
        for flag in (True, "false", "yes", 0):
            with self.subTest(flag=flag):
                result, project, _ = run(event(message(), dry_run=flag))
                self.assertEqual((result["act"], result["dry_run"], project.calls), (True, True, 0))
        result, project, _ = run(event(message(cost=1), dry_run=True))
        self.assertEqual((result["act"], project.calls), (False, 0))
        result, project, _ = run(event(message(), dry_run=False))
        self.assertTrue(project.writes)


class Action(unittest.TestCase):
    def test_stop(self):
        result, project, logs = run(event(message()))
        self.assertEqual(result["failures"], [])
        self.assertEqual(result["stopped"], ["api"])
        self.assertEqual(result["paused_jobs"], [f"{PARENT}/jobs/sweep", f"{PARENT}/jobs/sync"])
        self.assertEqual(project.scaling, {"scalingMode": "MANUAL", "manualInstanceCount": 0})
        self.assertEqual(project.jobs["export-job"], "ENABLED", "the export must keep running")
        self.assertEqual(
            project.writes[0],
            (
                "PATCH",
                RUN + SERVICE,
                {"updateMask": "scaling.scalingMode,scaling.manualInstanceCount"},
                {"scaling": {"scalingMode": "MANUAL", "manualInstanceCount": 0}},
            ),
        )
        self.assertEqual([w[0] for w in project.writes], ["PATCH", "POST", "POST"])
        self.assertEqual(logs[-1]["paused_jobs"], result["paused_jobs"])

    def test_repeat_changes_nothing(self):
        _, project, _ = run(event(message()))
        project.writes.clear()
        # The API answers without the zero count.
        project.scaling = {"scalingMode": "MANUAL"}
        result, _, logs = run(event(message()), project)
        self.assertEqual(project.writes, [])
        self.assertEqual((result["stopped"], result["paused_jobs"], result["failures"]), ([], [], []))
        self.assertNotIn("spend_stop.changed", [line.get("event") for line in logs])

    def test_each_action_is_tried_when_another_fails(self):
        for broken, failed in (("PATCH", "api: "), ("/jobs/sweep:pause", "/jobs/sweep: "), ("/jobs", "scheduler: ")):
            with self.subTest(broken=broken):
                result, project, logs = run(event(message()), Project(broken=(broken,)))
                self.assertEqual(len(result["failures"]), 1)
                self.assertIn(failed, result["failures"][0])
                self.assertIn(("spend_stop.failed", "ERROR"), [(l.get("event"), l["severity"]) for l in logs])
                if failed != "api: ":
                    self.assertEqual(result["stopped"], ["api"])
                if failed == "api: ":
                    self.assertEqual(project.jobs["sweep"], "PAUSED")
                if failed == "/jobs/sweep: ":
                    self.assertEqual(project.jobs["sync"], "PAUSED")


class Settling(unittest.TestCase):
    def test_a_change_that_never_settles_is_a_failure_and_the_jobs_are_still_paused(self):
        project = Project()
        project.reads_to_settle = 10**6
        result, project, _ = run(event(message()), project)
        self.assertEqual(result["stopped"], [])
        self.assertIn("had not settled", result["failures"][0])
        self.assertEqual(project.jobs["sweep"], "PAUSED")


class ResultShape(unittest.TestCase):
    def test_every_path_returns_the_same_keys(self):
        cases = [event(message()), event(message(cost=1)), event(message(), dry_run=True), event(b"x"), event([1])]
        for data in cases:
            result, _, _ = run(data)
            self.assertEqual(set(result), {"act", "dry_run", "reason", "stopped", "paused_jobs", "failures"})


class KeptApartFromTheOldSwitch(unittest.TestCase):
    """The old switch cuts billing, so it must never answer this budget, nor this one the old budget."""

    def test_old_switch_refuses_our_budget_at_any_amount(self):
        for name in ("ecofolk-dev-spend-stop", "ecofolk-prod-spend-stop"):
            for cost in (0, 100, 10**9):
                decision, _ = old_switch.should_unlink(
                    message(cost=cost, name=name),
                    "ecofolk-dev",
                    ["ecofolk-dev"],
                    old_switch.DEFAULT_BUDGET_DISPLAY_NAME,
                    1.0,
                )
                self.assertFalse(decision)

    def test_we_refuse_the_old_budget(self):
        result, project, _ = run(event(message(cost=10**9, name=old_switch.DEFAULT_BUDGET_DISPLAY_NAME)))
        self.assertEqual((result["act"], project.calls), (False, 0))


if __name__ == "__main__":
    unittest.main()
