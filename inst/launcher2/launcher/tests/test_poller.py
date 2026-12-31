"""Tests of the poller (launcher/poller.py) and the exit helper
(launcher/lifecycle.py).

With the database: the fake rave of launcher/tests/fakes.py answers, with
canned("status") edited in each test. Without it: Poller subclasses whose
poll, refresh and sweep only record what ran, so no rave runs and no row is
written; every thread a test starts is stopped and joined.
"""
import json
import os
import re
import tempfile
import threading
import time
import unittest
from datetime import datetime, timedelta
from datetime import timezone as dt_timezone
from pathlib import Path
from unittest import mock

from django.contrib.auth import get_user_model
from django.db import connection
from django.test import TestCase, override_settings
from django.test.utils import CaptureQueriesContext
from django.utils import timezone

from launcher import lifecycle
from launcher import poller as poller_module
from launcher.auth import owner_user
from launcher.dcf import DcfFile, LauncherSettings
from launcher.models import Fact, Job, Profile, Session, Toast
from launcher.poller import (
    EVERY, FAST, PAGE_WINDOW, SLOW, TOAST_DAYS, ChangeConfirmer, Poller, apply_status,
    get_poller, refresh, refresh_profiles, set_poller, sweep, toast_text,
)
from launcher.rave import JOB_KEYS, PROFILE_KEYS, SESSION_KEYS, rave_command
from launcher.tests.fakes import canned, make_fake_rave

User = get_user_model()

S1 = "session-261216-150000-EST-AAAA"
S2 = "session-261216-140000-EST-BBBB"
S3 = "session-261216-130000-EST-CCCC"
J1 = "job-261216-160000-DDDD"
J2 = "job-261216-150000-AAAA"
J3 = "job-261216-140000-BBBB"
J4 = "job-261216-120000-EEEE"
J5 = "job-261216-170000-FFFF"

_WRITE = re.compile(r'(INSERT INTO|UPDATE|DELETE FROM) "(\w+)"')


def writes(queries):
    """(verb, table) of each statement that wrote, in their order."""
    found = []
    for query in queries.captured_queries:
        match = _WRITE.match(query["sql"])
        if match:
            found.append((match.group(1).split()[0], match.group(2)))
    return found


def job_in(payload, ident):
    """The object of job `ident` in a status payload, to edit."""
    return next(item for item in payload["jobs"] if item["job"] == ident)


def session_in(payload, ident):
    """The object of session `ident` in a status payload, to edit."""
    return next(item for item in payload["sessions"] if item["id"] == ident)


class PollerDatabaseTests(TestCase):
    def setUp(self):
        tmp = self.enterContext(tempfile.TemporaryDirectory(prefix="home with space "))
        self.home = Path(tmp)
        self.fake = make_fake_rave(tmp)
        self.enterContext(mock.patch.dict(os.environ, self.fake.env))
        self.enterContext(override_settings(RAVE_COMMAND=self.fake.path, DATA_DIR=self.home))
        self.alice = User.objects.create_user("alice", password="pw")
        self.poller = Poller()

    def poll(self, payload):
        """One poll of the poller, with `payload` as rave's answer."""
        self.fake.set("status", out=json.dumps(payload))
        self.assertIs(self.poller.poll_once(), True, self.poller.state()["error"])

    def toast_aged(self, text, days):
        toast = Toast.objects.create(level="info", text=text)
        Toast.objects.filter(pk=toast.pk).update(created=timezone.now() - timedelta(days=days))

    def test_the_first_poll_fills_the_tables_and_makes_no_toast(self):
        self.poll(canned("status"))
        self.assertEqual(Session.objects.count(), 3)
        self.assertEqual(Job.objects.count(), 4)
        self.assertFalse(Toast.objects.exists())
        owner = owner_user()
        self.assertNotEqual(owner.pk, self.alice.pk)
        self.assertEqual(Job.objects.get(job=J3).user, self.alice)
        self.assertEqual(Job.objects.get(job=J2).user, owner)
        self.assertEqual(Session.objects.get(id=S2).user, self.alice)
        self.assertEqual(Session.objects.get(id=S3).user, owner)
        self.assertEqual(dict(Job.objects.values_list("job", "user")),
                         {J1: owner.pk, J2: owner.pk, J3: self.alice.pk, J4: owner.pk})
        self.assertEqual(dict(Session.objects.values_list("id", "user")),
                         {S1: owner.pk, S2: self.alice.pk, S3: owner.pk})
        self.assertEqual(self.fake.calls(), [["status", "--json"]])
        state = self.poller.state()
        self.assertIs(state["ok"], True)
        self.assertEqual(state["error"], "")
        self.assertIsNone(state["running_since"])
        self.assertIsInstance(state["finished"], float)

    def test_a_poll_writes_only_the_rows_that_changed(self):
        payload = canned("status")
        self.poll(payload)
        jobs_before = dict(Job.objects.values_list("job", "changed"))
        sessions_before = dict(Session.objects.values_list("id", "changed"))
        job_in(payload, J1)["status"] = "done"
        with CaptureQueriesContext(connection) as queries:
            self.poll(payload)
        self.assertEqual(writes(queries), [("UPDATE", "launcher_job")])
        self.assertEqual(Job.objects.get(job=J1).status, "done")
        # `changed` moves with a change, and only then
        jobs_after = dict(Job.objects.values_list("job", "changed"))
        self.assertGreater(jobs_after.pop(J1), jobs_before.pop(J1))
        self.assertEqual(jobs_after, jobs_before)
        self.assertEqual(dict(Session.objects.values_list("id", "changed")), sessions_before)
        # the second poll that agrees writes only its toast; the next nothing
        with CaptureQueriesContext(connection) as queries:
            self.poll(payload)
        self.assertEqual(writes(queries), [("INSERT", "launcher_toast")])
        self.assertEqual(Toast.objects.get().text, "Install r-foo is done.")
        with CaptureQueriesContext(connection) as queries:
            self.poll(payload)
        self.assertEqual(writes(queries), [])

    def test_rows_rave_no_longer_lists_are_deleted(self):
        payload = canned("status")
        confirmer = ChangeConfirmer()
        self.assertEqual(apply_status(payload, confirmer, baseline=True),
                         {"written": 7, "deleted": 0, "toasts": []})
        payload["jobs"] = [item for item in payload["jobs"] if item["job"] != J4]
        payload["sessions"] = [item for item in payload["sessions"] if item["id"] != S3]
        self.assertEqual(apply_status(payload, confirmer),
                         {"written": 0, "deleted": 2, "toasts": []})
        self.assertEqual(set(Job.objects.values_list("job", flat=True)), {J1, J2, J3})
        self.assertEqual(set(Session.objects.values_list("id", flat=True)), {S1, S2})
        # an empty listing empties the tables
        self.assertEqual(apply_status({"sessions": [], "jobs": []}, confirmer),
                         {"written": 0, "deleted": 5, "toasts": []})
        self.assertFalse(Job.objects.exists())
        self.assertFalse(Session.objects.exists())

    def test_a_change_becomes_a_toast_only_when_two_polls_agree(self):
        payload = canned("status")
        self.poll(payload)
        for status in ("failed", "running", "failed"):
            job_in(payload, J2)["status"] = status
            self.poll(payload)
            # the table follows every poll; the toast waits for two
            self.assertEqual(Job.objects.get(job=J2).status, status)
            self.assertFalse(Toast.objects.exists(), status)
        self.poll(payload)
        toast = Toast.objects.get()
        self.assertEqual((toast.level, toast.text),
                         ("danger", "session-261216-150000-EST-AAAA failed."))
        self.assertEqual(toast.job, J2)
        self.assertEqual(toast.user, owner_user())
        self.poll(payload)
        self.assertEqual(Toast.objects.count(), 1)

    def test_toast_texts(self):
        def session_job(**fields):
            return Job(job=J2, type="rave_session", title="RAVE session", session_id=S1,
                       **fields)

        def install_job(**fields):
            return Job(job=J4, type="install", **fields)

        url = "http://127.0.0.1:18001/"
        error = "its command ended with exit status 1"
        cases = [
            (session_job(message="The session runs.", url=url), "running",
             ("success", "The session runs.")),
            (session_job(url=url), "running",
             ("success", "session-261216-150000-EST-AAAA runs at http://127.0.0.1:18001/.")),
            (session_job(), "running", ("success", "session-261216-150000-EST-AAAA runs.")),
            (Job(job=J5, type="rave_session", title="RAVE session"), "running",
             ("success", "RAVE session runs.")),
            (Job(job=J5, type="rave_session"), "running",
             ("success", "job-261216-170000-FFFF runs.")),
            (install_job(title="Install py-numpy", url=url, message="x"), "running", None),
            (install_job(title="Install py-numpy"), "done",
             ("success", "Install py-numpy is done.")),
            (Job(job=J1, type="install", title="Install r-foo", session_id=S1), "done",
             ("success", "Install r-foo is done.")),
            (session_job(), "done", ("success", "session-261216-150000-EST-AAAA is done.")),
            (install_job(title="Install py-numpy", error=error), "failed",
             ("danger", "Install py-numpy failed: its command ended with exit status 1")),
            (install_job(), "failed", ("danger", "job-261216-120000-EEEE failed.")),
            (session_job(stopped_by="age limit"), "stopped",
             ("info", "session-261216-150000-EST-AAAA was stopped by the age limit.")),
            # the session limit (launcher/limits.py) stopped it for a newer one
            (session_job(stopped_by="session limit"), "stopped",
             ("info", "session-261216-150000-EST-AAAA was stopped by the session limit.")),
            (session_job(stopped_by="you"), "stopped",
             ("info", "session-261216-150000-EST-AAAA was stopped.")),
            (install_job(title="Install py-numpy"), "stopped",
             ("info", "Install py-numpy was stopped.")),
            # the status given decides, not the row's own
            (session_job(status="running"), "failed",
             ("danger", "session-261216-150000-EST-AAAA failed.")),
        ]
        for job, status, expected in cases:
            with self.subTest(job=job.job, type=job.type, status=status):
                self.assertEqual(toast_text(job, status), expected)
        for status in ("queued", "starting", "stopping", "", "unknown"):
            with self.subTest(status=status):
                self.assertIsNone(toast_text(session_job(url=url), status))
                self.assertIsNone(toast_text(install_job(title="Install py-numpy"), status))

    def test_a_toast_belongs_to_the_jobs_user(self):
        payload = canned("status")
        self.poll(payload)
        job_in(payload, J3)["status"] = "running"
        self.poll(payload)
        self.poll(payload)
        toast = Toast.objects.get()
        self.assertEqual(toast.user, self.alice)
        self.assertEqual(toast.job, J3)
        self.assertEqual((toast.level, toast.text),
                         ("success", "session-261216-140000-EST-BBBB runs."))

    def test_a_failed_poll_keeps_the_tables_and_reports_rave_s_message(self):
        self.poll(canned("status"))
        self.fake.set("status", err="rave: something broke", status=1)
        with self.assertLogs("launcher.poller", "WARNING") as logs:
            self.assertIs(self.poller.poll_once(), False)
        self.assertEqual(Job.objects.count(), 4)
        self.assertEqual(Session.objects.count(), 3)
        state = self.poller.state()
        self.assertEqual(state["error"], "rave status failed: rave: something broke")
        self.assertIs(state["ok"], False)
        self.assertIsNone(state["running_since"])
        self.assertIsInstance(state["finished"], float)
        self.assertIn("rave status failed: rave: something broke", logs.output[0])
        # the same failure again is not logged again
        with self.assertNoLogs("launcher.poller", "WARNING"):
            self.assertIs(self.poller.poll_once(), False)
        # a payload without both lists changes nothing either; its error is
        # logged once
        with self.assertLogs("launcher.poller", "WARNING") as logs:
            for text in ('{"sessions": []}', '{"jobs": []}', "[]",
                         '{"sessions": {}, "jobs": []}'):
                with self.subTest(text=text):
                    self.fake.set("status", out=text, status=0)
                    self.assertIs(self.poller.poll_once(), False)
                    self.assertEqual(Job.objects.count(), 4)
                    self.assertEqual(Session.objects.count(), 3)
                    self.assertEqual(
                        self.poller.state()["error"],
                        "rave status failed: rave status --json printed something without "
                        "the lists of sessions and jobs.")
        self.assertEqual(len(logs.output), 1)
        # the next good poll clears the error
        self.fake.set("status", out=json.dumps(canned("status")))
        with self.assertLogs("launcher.poller", "INFO"):
            self.assertIs(self.poller.poll_once(), True)
        state = self.poller.state()
        self.assertEqual((state["ok"], state["error"]), (True, ""))

    def test_sweep_passes_the_settings_and_is_skipped_when_both_are_0(self):
        dcf = DcfFile(self.home / "settings.dcf")
        dcf.write({"SessionMaxDays": "3", "LogKeepDays": "10"})
        lines = ["Stopped session-261216-140000-EST-BBBB (job-261216-140000-BBBB): "
                 "it ran more than 3 days.", "Deleted job-261216-120000-EEEE"]
        self.fake.set("job-sweep", out="\n".join(lines) + "\n")
        self.toast_aged("two days old", days=2)
        Toast.objects.create(level="info", text="from now")
        with self.assertLogs("launcher.poller", "INFO"):
            self.assertIs(self.poller.sweep_once(), True)
        self.assertEqual(self.fake.calls(), [["job", "sweep", "--max-days=3", "--keep-days=10"]])
        self.assertEqual(self.poller.state()["sweep_lines"], lines)
        self.assertEqual(list(Toast.objects.values_list("text", flat=True)), ["from now"])
        # 0 and 0: no call, and old toasts still go
        dcf.write({"SessionMaxDays": "0", "LogKeepDays": "0"})
        self.toast_aged("also two days old", days=2)
        self.assertEqual(sweep(rave_command(), LauncherSettings(self.home).load()), [])
        self.assertEqual(len(self.fake.calls()), 1)
        self.assertEqual(list(Toast.objects.values_list("text", flat=True)), ["from now"])
        # one limit is enough for a call
        dcf.write({"SessionMaxDays": "0", "LogKeepDays": "30"})
        self.fake.set("job-sweep", out="")
        self.assertEqual(sweep(rave_command(), LauncherSettings(self.home).load()), [])
        self.assertEqual(self.fake.calls()[-1],
                         ["job", "sweep", "--max-days=0", "--keep-days=30"])

    def test_refresh_copies_profiles_and_info_and_writes_nothing_the_second_time(self):
        rave = rave_command()
        refresh(rave)
        columns = ("position", "name", "kind", "label", "path", "writable")
        expected = [(position, item["name"], item["kind"], item["label"], item["path"],
                     item["writable"]) for position, item in enumerate(canned("profile-list"))]
        self.assertEqual(list(Profile.objects.order_by("position").values_list(*columns)),
                         expected)
        self.assertEqual(Fact.read("info"), canned("info"))
        with CaptureQueriesContext(connection) as queries:
            refresh(rave)
        self.assertEqual(writes(queries), [])
        # a listing that changed: the changed row only, and the row gone goes
        profiles = canned("profile-list")
        del profiles[1]
        profiles[1]["label"] = "mine (User, renamed)"
        self.fake.set("profile-list", out=json.dumps(profiles))
        with CaptureQueriesContext(connection) as queries:
            refresh(rave)
        self.assertEqual(sorted(writes(queries)),
                         [("DELETE", "launcher_profile"), ("UPDATE", "launcher_profile")])
        self.assertEqual(
            list(Profile.objects.order_by("position").values_list(*columns)),
            [(0, "default", "application", "default (Application)",
              "/Applications/rave/profiles/rave.dcf", False),
             (1, "mine", "user", "mine (User, renamed)",
              "/Users/someone/Library/Application Support/RAVE/profiles/mine.dcf", True)])
        self.assertEqual(self.fake.calls(),
                         [["profile", "list", "--json"], ["info", "--json"]] * 3)

    def test_a_profile_row_another_thread_just_wrote_is_no_error(self):
        # the poller and the Profile page may copy a new profile at once: the
        # other one writes its row after this one read the table
        real = Profile.objects.bulk_create
        first = canned("profile-list")[0]

        def racing(rows, **options):
            Profile.objects.create(position=0, **first)
            return real(rows, **options)

        with mock.patch.object(Profile.objects, "bulk_create", side_effect=racing):
            refresh_profiles(rave_command())
        self.assertEqual(list(Profile.objects.order_by("position").values_list("path", flat=True)),
                         [item["path"] for item in canned("profile-list")])

    def test_the_models_hold_every_key_rave_reports(self):
        for model, keys in ((Job, JOB_KEYS), (Session, SESSION_KEYS), (Profile, PROFILE_KEYS)):
            names = {field.name for field in model._meta.get_fields()}
            with self.subTest(model=model.__name__):
                self.assertEqual(sorted(set(keys) - names), [])
        payload = canned("status")
        self.poll(payload)
        numbers = {"port", "pid", "exit_status"}
        for model, keys, key, items in ((Job, JOB_KEYS, "job", payload["jobs"]),
                                        (Session, SESSION_KEYS, "id", payload["sessions"])):
            for item in items:
                row = model.objects.get(pk=item[key])
                for name in keys:
                    value = item[name]
                    if value is None:
                        value = None if name in numbers else ""
                    with self.subTest(row=item[key], key=name):
                        self.assertEqual(getattr(row, name), value)
        refresh(rave_command())
        for position, item in enumerate(canned("profile-list")):
            row = Profile.objects.get(path=item["path"])
            for name in PROFILE_KEYS:
                with self.subTest(profile=item["name"], key=name):
                    self.assertEqual(getattr(row, name), item[name])
            self.assertEqual(row.position, position)

    def test_created_at_is_the_parsed_created_time_or_none(self):
        payload = canned("status")
        job_in(payload, J3)["created"] = "2026-12-16T14:00:00"
        job_in(payload, J4)["created"] = "not a time"
        session_in(payload, S3)["created"] = None
        self.poll(payload)
        utc = dt_timezone.utc
        self.assertEqual(Job.objects.get(job=J1).created_at, datetime(2026, 12, 16, 21, 0, tzinfo=utc))
        self.assertEqual(Session.objects.get(id=S1).created_at,
                         datetime(2026, 12, 16, 20, 0, tzinfo=utc))
        # a time without an offset is in the launcher's time zone
        self.assertEqual(Job.objects.get(job=J3).created_at,
                         timezone.make_aware(datetime(2026, 12, 16, 14, 0)))
        self.assertIsNone(Job.objects.get(job=J4).created_at)
        self.assertEqual(Job.objects.get(job=J4).created, "not a time")
        self.assertIsNone(Session.objects.get(id=S3).created_at)
        with CaptureQueriesContext(connection) as queries:
            self.poll(payload)
        self.assertEqual(writes(queries), [])

    def test_a_failed_refresh_or_sweep_is_logged_and_kept_in_the_state(self):
        self.fake.set("profile-list", err="rave: no profile folder", status=1)
        self.fake.set("job-sweep", err="rave job sweep: --max-days needs a whole number of "
                                       "days, 0 for never.", status=1)
        self.toast_aged("two days old", days=2)
        with self.assertLogs("launcher.poller", "WARNING") as logs:
            self.assertIs(self.poller.refresh_once(), False)
            self.assertIs(self.poller.sweep_once(), False)
        self.assertEqual(len(logs.output), 2)
        state = self.poller.state()
        self.assertEqual(state["refresh_error"],
                         "rave profile list failed: rave: no profile folder")
        self.assertEqual(state["sweep_error"],
                         "rave job sweep failed: rave job sweep: --max-days needs a whole "
                         "number of days, 0 for never.")
        self.assertEqual(state["error"], "")
        self.assertEqual(state["sweep_lines"], [])
        self.assertFalse(Profile.objects.exists())
        self.assertEqual(Fact.read("info"), {})
        # old toasts go even when the sweep fails
        self.assertFalse(Toast.objects.exists())
        # once rave works again, the errors go
        self.fake.set("profile-list", status=0)
        self.fake.set("job-sweep", status=0)
        self.assertIs(self.poller.refresh_once(), True)
        self.assertIs(self.poller.sweep_once(), True)
        state = self.poller.state()
        self.assertEqual((state["refresh_error"], state["sweep_error"]), ("", ""))
        self.assertEqual(Profile.objects.count(), 3)


class RecordingPoller(Poller):
    """A poller whose poll, refresh and sweep only record what ran."""

    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.events = []
        self.count_lock = threading.Lock()
        self.polls = 0

    def poll_once(self):
        with self.count_lock:
            self.polls += 1
            number = self.polls
        self.events.append(("poll", number))
        self.polled(number)
        return True

    def polled(self, number):
        """What a test does during poll <number>."""

    def refresh_once(self):
        self.events.append(("refresh", self.polls))
        return True

    def sweep_once(self):
        self.events.append(("sweep", self.polls))
        return True

    def https_once(self):
        return True


class PollerThreadTests(unittest.TestCase):
    def end(self, poller, thread):
        """Stop the poller and check its thread ended."""
        poller.stop(timeout=5.0)
        thread.join(5.0)
        self.assertFalse(thread.is_alive())

    def test_the_interval_is_3_s_while_a_page_is_open_and_30_s_otherwise(self):
        self.assertEqual((FAST, SLOW, PAGE_WINDOW, EVERY, TOAST_DAYS),
                         (3.0, 30.0, 10.0, 600.0, 1))
        now = [0.0]
        poller = RecordingPoller(clock=lambda: now[0])
        self.assertEqual(poller.interval(), 30.0)
        poller.touch()
        now[0] = 5.0
        self.assertEqual(poller.interval(), 3.0)
        now[0] = 11.0
        self.assertEqual(poller.interval(), 30.0)

    def test_a_page_that_opens_while_the_poller_is_slow_wakes_it(self):
        now = [0.0]
        wakes = []

        class WakeCounter(RecordingPoller):
            def wake(self):
                wakes.append(now[0])
                super().wake()

        poller = WakeCounter(clock=lambda: now[0])
        poller.touch()
        now[0] = 5.0
        poller.touch()
        now[0] = 16.0
        poller.touch()
        self.assertEqual(wakes, [0.0, 16.0])

    def test_a_wake_during_a_poll_gives_exactly_one_more_poll(self):
        class BlockingPoller(RecordingPoller):
            def __init__(self):
                super().__init__()
                self.first = threading.Event()
                self.release = threading.Event()
                self.second = threading.Event()
                self.third = threading.Event()

            def polled(self, number):
                if number == 1:
                    self.first.set()
                    self.release.wait(5.0)
                elif number == 2:
                    self.second.set()
                else:
                    self.third.set()

        poller = BlockingPoller()
        thread = poller.start()
        self.addCleanup(self.end, poller, thread)
        self.addCleanup(poller.release.set)
        self.assertEqual(thread.name, "launcher-poller")
        self.assertTrue(thread.daemon)
        self.assertTrue(poller.first.wait(5.0))
        for _ in range(3):
            poller.wake()
        poller.release.set()
        self.assertTrue(poller.second.wait(5.0))
        # then the loop waits (30 s: no page is open)
        self.assertFalse(poller.third.wait(0.5))
        self.assertEqual(poller.polls, 2)
        self.assertEqual(poller.events,
                         [("poll", 1), ("refresh", 1), ("sweep", 1), ("poll", 2)])
        self.end(poller, thread)

    def test_polls_never_overlap(self):
        class OverlapPoller(RecordingPoller):
            def __init__(self):
                super().__init__()
                self.active = 0
                self.most = 0
                self.enough = threading.Event()

            def polled(self, number):
                with self.count_lock:
                    self.active += 1
                    self.most = max(self.most, self.active)
                time.sleep(0.002)
                with self.count_lock:
                    self.active -= 1
                if number >= 20:
                    self.enough.set()

        poller = OverlapPoller()
        thread = poller.start()
        self.addCleanup(self.end, poller, thread)
        # a second start runs no second loop
        self.assertIs(poller.start(), thread)
        deadline = time.monotonic() + 10.0

        def waker():
            while not poller.enough.is_set() and time.monotonic() < deadline:
                poller.wake()
                time.sleep(0.0005)

        wakers = [threading.Thread(target=waker) for _ in range(4)]
        for item in wakers:
            item.start()
        for item in wakers:
            item.join(15.0)
        self.assertTrue(poller.enough.wait(5.0))
        self.end(poller, thread)
        self.assertGreaterEqual(poller.polls, 20)
        self.assertEqual(poller.most, 1)

    def test_the_refresh_and_the_sweep_run_after_the_first_poll_and_every_10_minutes(self):
        now = [0.0]

        class ClockPoller(RecordingPoller):
            def polled(self, number):
                now[0] += 300.0
                if number == 5:
                    self.stop()

        poller = ClockPoller(clock=lambda: now[0])
        close = mock.patch.object(poller_module, "close_old_connections",
                                  lambda: poller.events.append(("close",)))
        with close:
            thread = poller.start()
            thread.join(5.0)
        self.assertFalse(thread.is_alive())
        self.assertEqual(poller.events, [
            ("close",), ("poll", 1), ("refresh", 1), ("sweep", 1), ("close",),
            ("close",), ("poll", 2), ("close",),
            ("close",), ("poll", 3), ("refresh", 3), ("sweep", 3), ("close",),
            ("close",), ("poll", 4), ("close",),
            ("close",), ("poll", 5), ("close",),
        ])

    def test_the_confirmer_confirms_new_jobs_and_forgets_gone_ones(self):
        confirmer = ChangeConfirmer()
        confirmer.baseline({J1: "running"})
        self.assertEqual(confirmer.observe({J1: "running", J5: "starting"}), [])
        self.assertEqual(confirmer.observe({J1: "running", J5: "running"}), [])
        self.assertEqual(confirmer.observe({J1: "done", J5: "running"}), [(J5, "running")])
        self.assertEqual(confirmer.observe({J5: "running"}), [])
        self.assertEqual(confirmer.observe({J1: "done", J5: "running"}), [])
        self.assertEqual(confirmer.observe({J1: "done", J5: "running"}), [(J1, "done")])
        self.assertEqual(confirmer.observe({J1: "done", J5: "running"}), [])

    def test_get_poller_gives_one_poller_until_another_is_set(self):
        self.addCleanup(set_poller, None)
        set_poller(None)
        first = get_poller()
        self.assertIsInstance(first, Poller)
        self.assertIs(get_poller(), first)
        other = RecordingPoller()
        set_poller(other)
        self.assertIs(get_poller(), other)

    def test_request_exit_stops_the_poller_then_exits_with_the_status(self):
        from launcher.frontend import set_frontend
        order = []

        class FakePoller:
            def stop(self, timeout=5.0):
                order.append("stop")

        class FakeFrontend:
            def stop(self):
                order.append("frontend")

        self.addCleanup(set_poller, None)
        self.addCleanup(set_frontend, None)
        set_poller(FakePoller())
        set_frontend(FakeFrontend())
        with mock.patch.object(lifecycle, "_exit", order.append):
            thread = lifecycle.request_exit(75, delay=0)
            thread.join(5.0)
        self.assertFalse(thread.is_alive())
        self.assertTrue(thread.daemon)
        self.assertEqual(order, ["stop", "frontend", 75])
