"""Tests of the session limit (launcher/limits.py): how many RAVE sessions
each person may have at a time (SessionLimit), and what a start beyond it
does (SessionLimitAction: stop-oldest or refuse).

LimitTests run limits.py with ScriptedRave, a stand-in for RaveCommand in
this process. CallSiteTests run the four places that start a RAVE session
(Start on Apps, Reproduce on Comments, and the REST API's session start and
comment reproduce) with the fake rave of fakes.py.
"""
import json
import tempfile
import threading
from datetime import datetime, timezone
from pathlib import Path

from django.test import TestCase, override_settings

from launcher import actions, limits
from launcher.actions import ActionRunner, run_action, set_runner, start_words
from launcher.auth import owner_username
from launcher.dcf import LauncherSettings
from launcher.limits import LimitReached
from launcher.models import Job, Session, Toast
from launcher.rave import RaveCommand, RaveError
from launcher.tests.test_comment_api import ApiCase
from launcher.tests.test_comments import C1, DEFAULT
from launcher.tests.test_views import RecordingExecutor

A = "job-261230-090000-AAAA"
B = "job-261230-100000-BBBB"
C = "job-261230-110000-CCCC"
D = "job-261230-113000-DDDD"
E = "job-261230-114000-EEEE"
# the job of the new session (fakes.py's job-start.out names the same)
NEW = "job-261216-170000-FFFF"
S_CAROL = "session-261230-080000-EST-CARL"
S_NONE = "session-261230-080000-EST-NONE"
FULL_1 = ("You have 1 RAVE session, the most that each person may have. Stop one, then "
          "start again.")
FULL_4 = ("You have 4 RAVE sessions, the most that each person may have. Stop one, then "
          "start again.")


def record(job, status="running", started="2026-12-30T09:00:00-05:00", created="",
           owner="alice"):
    """A RAVE session's job as `rave job list --json` gives it."""
    return {"job": job, "type": "rave_session", "title": "RAVE session", "status": status,
            "owner": owner, "created": created or "2026-12-30T08:00:00-05:00",
            "started": started if status == "running" else None,
            "session_id": "session-" + job[len("job-"):], "stopped_by": None}


def words_of(owner="alice", session=""):
    """The words of a start, as the launcher gives them to rave."""
    return start_words(profile="/a b/lab.dcf", host="127.0.0.1", port="0" if session else "",
                       session=session, owner=owner, client="127.0.0.1", open_browser=False)


class ScriptedRave:
    """A stand-in for RaveCommand in this process: `rave job list` prints
    `jobs` (any JSON value), `rave job start` prints `started` (the record of
    job NEW by default), `rave job stop` fails with `stop_error` when one is
    given; every call is kept in `calls`. With `gate` (a threading.Event), a
    start first sets `entered` and then waits until the gate is set."""

    def __init__(self, jobs=(), started=None, gate=None, stop_error=""):
        self.jobs = list(jobs) if isinstance(jobs, (list, tuple)) else jobs
        self.started = started if started is not None else json.dumps(
            {"job": NEW, "status": "starting"})
        self.gate = gate
        self.stop_error = stop_error
        self.entered = threading.Event()
        self.calls = []

    def run(self, words):
        words = list(words)
        self.calls.append(words)
        plain = [word for word in words if not word.startswith("--profile=")]
        if plain[:2] == ["job", "start"]:
            self.entered.set()
            if self.gate is not None and not self.gate.wait(10):
                raise AssertionError("The gate was never opened.")
            return self.started
        if plain[:2] == ["job", "list"]:
            return json.dumps(self.jobs)
        if plain[:2] == ["job", "stop"] and self.stop_error:
            raise RaveError(self.stop_error, words, 1)
        return ""

    def json(self, words):
        return json.loads(self.run(words))


def in_thread(work, *args):
    """A started thread that runs work(*args), and the list that gets the
    exception it raised, if any."""
    raised = []

    def run():
        try:
            work(*args)
        except BaseException as error:
            raised.append(error)

    thread = threading.Thread(target=run)
    thread.start()
    return thread, raised


class LimitTests(TestCase):
    def setUp(self):
        tmp = self.enterContext(tempfile.TemporaryDirectory(prefix="limits with space "))
        self.data = Path(tmp)
        self.enterContext(override_settings(DATA_DIR=self.data))

    def settings(self, limit=4, action="stop-oldest"):
        """settings.dcf of the data folder with this limit; its settings."""
        settings = LauncherSettings(self.data)
        settings.update({"SessionLimit": str(limit), "SessionLimitAction": action})
        return settings

    def runner(self):
        """An Action runner that keeps what it is given, as the process's."""
        self.addCleanup(set_runner, actions._runner)
        executor = RecordingExecutor()
        runner = ActionRunner(executor=executor, on_done=lambda action: None)
        set_runner(runner)
        return runner, executor

    def test_live_sessions_are_the_running_and_starting_jobs_with_their_launch_time(self):
        rave = ScriptedRave([
            record(A, started="2026-12-30T09:00:00-05:00"),
            record(B, status="starting"),
            {**record(C, status="starting"), "started": "2026-12-30T09:30:00-05:00"},
            record(D, status="stopped"),
            record(E, status="stopping"),
            {**record(E, status="failed"), "job": "job-261230-115000-GGGG"},
            "not a job",
        ])
        jobs = limits.live_sessions(rave, "alice")
        self.assertEqual(rave.calls,
                         [["job", "list", "--type=rave_session", "--owner=alice", "--json"]])
        self.assertEqual([job["job"] for job in jobs], [A, B, C])
        self.assertEqual(jobs[0]["launched"], datetime(2026, 12, 30, 14, 0, tzinfo=timezone.utc))
        # empty while it starts, even when a restart's `started` is there
        self.assertEqual([job["launched"] for job in jobs[1:]], [None, None])
        self.assertEqual(jobs[1]["created_at"],
                         datetime(2026, 12, 30, 13, 0, tzinfo=timezone.utc))
        with self.assertRaises(RaveError):
            limits.live_sessions(ScriptedRave({"jobs": []}), "alice")

    def test_make_room_stops_the_earliest_launch_across_a_change_of_utc_offset(self):
        # New York, 2026-11-01: 01:30 EDT (05:30 UTC) came before 01:10 EST
        # (06:10 UTC), though its text sorts after
        earlier = record(A, started="2026-11-01T01:30:00-04:00")
        later = record(B, started="2026-11-01T01:10:00-05:00")
        rave = ScriptedRave([later, earlier, record(NEW, status="starting")])
        self.assertEqual(limits.make_room(rave, self.settings(2), "alice", NEW), [A])
        self.assertEqual(rave.calls[-1], ["job", "stop", "--by=session limit", A])

    def test_make_room_breaks_ties_by_creation_time_then_job_id_in_one_stop(self):
        same = "2026-12-30T09:00:00-05:00"
        rave = ScriptedRave([
            record(C, started=same, created="2026-12-30T08:00:00-05:00"),
            record(B, started=same, created="2026-12-30T07:00:00-05:00"),
            record(A, started=same, created="2026-12-30T08:00:00-05:00"),
            record(NEW, status="starting"),
        ])
        self.assertEqual(limits.make_room(rave, self.settings(1), "alice", NEW), [B, A, C])
        self.assertEqual(rave.calls[1:], [["job", "stop", "--by=session limit", B, A, C]])

    def test_make_room_never_stops_the_new_job_or_one_that_starts(self):
        rave = ScriptedRave([
            # the new session runs already, and was launched first
            record(NEW, started="2026-12-30T08:00:00-05:00"),
            record(B, status="starting"),
            record(C, started="not a time"),
            record(A, started="2026-12-30T09:00:00-05:00"),
        ])
        self.assertEqual(limits.make_room(rave, self.settings(1), "alice", NEW), [A])
        # at the limit, or nothing that may be stopped: no stop at all
        for jobs in ([record(NEW), record(B, status="starting")], [record(NEW)], []):
            with self.subTest(jobs=[job["job"] for job in jobs]):
                rave = ScriptedRave(jobs)
                self.assertEqual(limits.make_room(rave, self.settings(1), "alice", NEW), [])
                self.assertEqual([call[:2] for call in rave.calls], [["job", "list"]])

    def test_refuse_if_full_refuses_at_the_limit_with_refuse_only(self):
        rave = ScriptedRave([record(A), record(B), record(C), record(D, status="starting")])
        with self.assertRaises(LimitReached) as refused:
            limits.refuse_if_full(rave, self.settings(4, "refuse"), "alice")
        self.assertEqual(str(refused.exception), FULL_4)
        limits.refuse_if_full(rave, self.settings(5, "refuse"), "alice")
        asked = len(rave.calls)
        # stop-oldest, or no limit: rave is not even asked; nor by make_room()
        # with refuse or no limit
        limits.refuse_if_full(rave, self.settings(4, "stop-oldest"), "alice")
        limits.refuse_if_full(rave, self.settings(0, "refuse"), "alice")
        self.assertEqual(limits.make_room(rave, self.settings(1, "refuse"), "alice", NEW), [])
        self.assertEqual(limits.make_room(rave, self.settings(0), "alice", NEW), [])
        self.assertEqual(len(rave.calls), asked)

    def test_the_refusal_says_how_many_to_stop(self):
        self.assertEqual(limits.limit_text(1, 1), FULL_1)
        self.assertEqual(limits.limit_text(4, 4), FULL_4)
        # the limit was lowered since
        self.assertEqual(limits.limit_text(6, 4),
                         "You have 6 RAVE sessions, more than the 4 that each person may "
                         "have. Stop 3 of them, then start again.")

    def test_a_start_again_counts_for_the_owner_of_the_sessions_job(self):
        Job.objects.create(job=A, type="rave_session", owner="carol")
        Session.objects.create(id=S_CAROL, job=A)
        Session.objects.create(id=S_NONE)
        self.assertEqual(limits.start_owner(words_of("boss", S_CAROL)), "carol")
        self.assertEqual(limits.start_owner(words_of("boss", S_NONE)), "boss")
        self.assertEqual(limits.start_owner(words_of("boss", "session-261230-EST-GONE")), "boss")
        self.assertEqual(limits.start_owner(words_of("boss")), "boss")
        self.assertEqual(limits.start_owner(["job", "start", "--json"]), "")

    def test_a_refused_start_starts_nothing(self):
        self.settings(1, "refuse")
        rave = ScriptedRave([record(A)])
        with self.assertRaises(LimitReached) as refused:
            limits.start_session(rave, words_of())
        self.assertEqual(str(refused.exception), FULL_1)
        self.assertEqual(rave.calls,
                         [["job", "list", "--type=rave_session", "--owner=alice", "--json"]])

    def test_the_new_session_starts_first_then_the_oldest_stops(self):
        self.settings(2)
        rave = ScriptedRave([record(B, started="2026-12-30T10:00:00-05:00"),
                             record(A, started="2026-12-30T09:00:00-05:00"),
                             record(NEW, status="starting")])
        output = limits.start_session(rave, words_of())
        self.assertEqual(json.loads(output)["job"], NEW)
        self.assertEqual(rave.calls, [
            words_of(),
            ["job", "list", "--type=rave_session", "--owner=alice", "--json"],
            ["job", "stop", "--by=session limit", A]])
        # the settings are read at each start: no limit now
        self.settings(0)
        rave = ScriptedRave([record(A), record(B), record(NEW, status="starting")])
        limits.start_session(rave, words_of())
        self.assertEqual(rave.calls, [words_of()])

    def test_a_stop_that_fails_leaves_the_started_session_alone(self):
        self.settings(1)
        rave = ScriptedRave([record(A), record(NEW, status="starting")],
                            stop_error="job-261230-090000-AAAA could not be stopped.")
        with self.assertLogs("launcher", "WARNING") as logged:
            output = limits.start_session(rave, words_of())
        self.assertEqual(json.loads(output)["job"], NEW)
        self.assertIn("could not be stopped", logged.output[0])

    def test_an_api_start_leaves_the_stops_to_the_action_workers(self):
        self.settings(1)
        runner, executor = self.runner()
        rave = ScriptedRave([record(A), record(NEW, status="starting")])
        self.assertEqual(limits.start_session_json(rave, words_of())["job"], NEW)
        # answered before any stop
        self.assertEqual(rave.calls, [words_of()])
        [(work, (make_room, args))] = executor.calls
        self.assertEqual(work, runner._run_work)
        make_room(*args)
        self.assertEqual(rave.calls[1:], [
            ["job", "list", "--type=rave_session", "--owner=alice", "--json"],
            ["job", "stop", "--by=session limit", A]])
        with self.assertRaises(RaveError) as caught:
            limits.start_session_json(ScriptedRave(started="not JSON"), words_of())
        self.assertIn("printed something that is not JSON", caught.exception.message)

    def test_one_owners_starts_wait_for_each_other_while_others_go_on(self):
        gate = threading.Event()
        first = ScriptedRave(gate=gate)
        second = ScriptedRave()
        other = ScriptedRave()
        one, raised_one = in_thread(limits.start_session, first, words_of("alice"))
        self.addCleanup(gate.set)
        self.assertTrue(first.entered.wait(5))
        # alice's first start holds her lock inside `rave job start`
        two, raised_two = in_thread(limits.start_session, second, words_of("alice"))
        three, raised_three = in_thread(limits.start_session, other, words_of("bob"))
        self.assertTrue(other.entered.wait(5))
        three.join(5)
        self.assertFalse(three.is_alive())
        self.assertFalse(second.entered.wait(0.5))
        self.assertEqual(second.calls, [])
        gate.set()
        self.assertTrue(second.entered.wait(5))
        for thread in (one, two):
            thread.join(5)
            self.assertFalse(thread.is_alive())
        self.assertEqual(raised_one + raised_two + raised_three, [])
        self.assertIs(limits.owner_lock("alice"), limits.owner_lock("alice"))
        self.assertIsNot(limits.owner_lock("alice"), limits.owner_lock("bob"))


class CallSiteTests(ApiCase):
    """The four places that start a RAVE session run under the limit; the
    comments and people are test_comments.PageCase's (carol is in lab)."""

    def limit(self, limit, action, *jobs):
        """This limit in settings.dcf, and `jobs` as `rave job list` gives
        them."""
        LauncherSettings(self.data).update({"SessionLimit": str(limit),
                                            "SessionLimitAction": action})
        self.fake.set("job-list", out=json.dumps(list(jobs)))

    def run_started(self, response):
        """The Action a 202 answer names, run with the fake rave."""
        self.assertEqual(response.status_code, 202, response.content)
        return run_action(response.json()["action"], rave=RaveCommand(self.fake.path))

    def listing(self, owner):
        return ["job", "list", "--type=rave_session", f"--owner={owner}", "--json"]

    def test_start_on_apps_runs_under_the_limit(self):
        me = owner_username()
        self.limit(1, "refuse", record(A, owner=me))
        action = self.run_started(self.client.post("/apps/start/", {
            "profile": DEFAULT, "host": "127.0.0.1", "port": ""}))
        self.assertEqual((action.status, action.output), ("failed", FULL_1))
        toast = Toast.objects.get(action=action)
        self.assertEqual((toast.level, toast.text), ("danger", FULL_1))
        self.assertEqual(self.fake.calls(), [self.listing(me)])
        # stop-oldest: the new session starts, then the oldest stops
        self.limit(1, "stop-oldest", record(A, owner=me), record(NEW, status="starting", owner=me))
        action = self.run_started(self.client.post("/apps/start/", {
            "profile": DEFAULT, "host": "127.0.0.1", "port": ""}))
        self.assertEqual(action.status, "done")
        calls = self.fake.calls()[1:]
        self.assertEqual([call[:3] for call in calls],
                         [[f"--profile={DEFAULT}", "job", "start"], self.listing(me)[:3],
                          ["job", "stop", "--by=session limit"]])
        self.assertEqual(calls[2], ["job", "stop", "--by=session limit", A])

    def test_reproduce_on_comments_runs_under_the_limit(self):
        me = owner_username()
        self.limit(1, "refuse", record(A, owner=me))
        action = self.run_started(self.client.post(f"/comments/{self.pk(C1)}/reproduce/"))
        self.assertEqual((action.status, action.output), ("failed", FULL_1))
        self.assertEqual(self.fake.calls(), [self.listing(me)])

    def test_the_apis_session_start_is_refused_with_409_and_no_choices(self):
        self.limit(1, "refuse", record(A, owner="carol"))
        response = self.api(self.carol, "POST", "sessions/start/", {})
        self.assertEqual((response.status_code, response.json()), (409, {"error": FULL_1}))
        self.assertEqual(self.fake.calls(), [self.listing("carol")])
        # stop-oldest: answered at once; the stop waits in the Action workers
        self.limit(1, "stop-oldest", record(A, owner="carol"),
                   record(NEW, status="starting", owner="carol"))
        response = self.api(self.carol, "POST", "sessions/start/", {})
        self.assertEqual(response.status_code, 202, response.content)
        self.assertEqual(response.json()["job"], NEW)
        self.assertEqual([call[1:3] for call in self.fake.calls()[1:]], [["job", "start"]])
        _, (make_room, args) = self.executor.calls[-1]
        make_room(*args)
        self.assertEqual(self.fake.calls()[2:], [
            self.listing("carol"), ["job", "stop", "--by=session limit", A]])

    def test_the_apis_comment_reproduce_is_refused_with_409_and_no_choices(self):
        self.limit(1, "refuse", record(A, owner="carol"))
        response = self.api(self.carol, "POST", f"comments/{self.pk(C1)}/reproduce/")
        self.assertEqual((response.status_code, response.json()), (409, {"error": FULL_1}))
        self.assertEqual(self.fake.calls(), [self.listing("carol")])
        self.limit(1, "stop-oldest", record(A, owner="carol"),
                   record(NEW, status="starting", owner="carol"))
        response = self.api(self.carol, "POST", f"comments/{self.pk(C1)}/reproduce/")
        self.assertEqual(response.status_code, 202, response.content)
        _, (make_room, args) = self.executor.calls[-1]
        make_room(*args)
        self.assertEqual(self.fake.calls()[-1], ["job", "stop", "--by=session limit", A])
