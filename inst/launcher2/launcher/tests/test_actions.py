"""Tests of launcher/actions.py: Start, Stop and Delete as Action rows."""
import json
import os
import tempfile
from unittest import mock

from django.test import TestCase, override_settings

from launcher import actions
from launcher.actions import (
    ActionRunner, action_toast, delete_words, get_runner, new_action, run_action,
    start_words, stop_words,
)
from launcher.auth import owner_user
from launcher.models import Action, Toast
from launcher.rave import RaveCommand

from .fakes import canned, make_fake_rave

SESSION = "session-261216-140000-EST-BBBB"


class RecordingExecutor:
    def __init__(self):
        self.calls = []

    def submit(self, fn, *args):
        self.calls.append((fn, args))
        return None


class RunningExecutor:
    def submit(self, fn, *args):
        from concurrent.futures import Future
        future = Future()
        try:
            future.set_result(fn(*args))
        except BaseException as error:
            future.set_exception(error)
        return future


class ActionsTests(TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.tmp = scratch.name
        self.fake = make_fake_rave(self.tmp)
        patch = mock.patch.dict(os.environ, self.fake.env)
        patch.start()
        self.addCleanup(patch.stop)
        self.rave = RaveCommand(self.fake.path)
        self.user = owner_user()

    def run_new(self, kind, target, words):
        action = new_action(self.user, kind, target, words)
        run_action(action.pk, self.rave)
        action.refresh_from_db()
        return action, Toast.objects.get(user=self.user)

    def test_start_words_put_the_profile_first_and_json_last(self):
        words = start_words(
            profile="/a b/p.dcf", host="127.0.0.1", port="8123", session=SESSION,
            owner="dipterix", client="127.0.0.1", open_browser=True)
        self.assertEqual(words, [
            "--profile=/a b/p.dcf", "job", "start", "--type=rave_session",
            "--owner=dipterix", "--client=127.0.0.1", "--host=127.0.0.1",
            "--port=8123", "--session=session-261216-140000-EST-BBBB", "--open",
            "--json"])

    def test_start_words_leave_out_what_is_empty(self):
        words = start_words(
            profile="", host="0.0.0.0", port="", session="", owner="alice",
            client="203.0.113.7", open_browser=False)
        self.assertEqual(words, [
            "job", "start", "--type=rave_session", "--owner=alice",
            "--client=203.0.113.7", "--host=0.0.0.0", "--json"])

    def test_stop_and_delete_words_use_the_job_else_the_session(self):
        self.assertEqual(stop_words(job="job-1"), ["job", "stop", "job-1"])
        self.assertEqual(stop_words(session="s-1"), ["session", "stop", "s-1"])
        self.assertEqual(
            stop_words(job="job-261216-150000-AAAA", by="alice"),
            ["job", "stop", "--by=alice", "job-261216-150000-AAAA"])
        self.assertEqual(stop_words(session="s-1", by="alice"), ["session", "stop", "s-1"])
        self.assertEqual(delete_words(job="job-1"), ["job", "delete", "job-1"])
        self.assertEqual(delete_words(session="s-1"), ["session", "delete", "s-1"])

    def test_a_start_is_recorded_and_says_what_starts(self):
        words = start_words(
            profile="", host="127.0.0.1", port="", session="", owner="o",
            client="127.0.0.1", open_browser=False)
        action, toast = self.run_new("start", "", words)
        self.assertEqual(action.status, "done")
        self.assertEqual(action.output, self.fake.out_text("job-start"))
        self.assertIsNotNone(action.finished)
        self.assertEqual(
            (toast.level, toast.text),
            ("info", "Starting a new RAVE session (job-261216-170000-FFFF)."))
        # the toast is about the job and the action: a page shows one toast
        # for them, the newest
        self.assertEqual((toast.job, toast.action), ("job-261216-170000-FFFF", action))
        self.assertEqual(self.fake.calls()[0], words)

    def test_a_start_of_a_running_session_says_where_it_runs(self):
        self.fake.set("job-start", out=json.dumps(canned("status")["jobs"][1]))
        action, toast = self.run_new("start", "", ["job", "start", "--json"])
        self.assertEqual(
            (toast.level, toast.text),
            ("success",
             "session-261216-150000-EST-AAAA runs at http://127.0.0.1:18001/."))

    def test_a_failed_action_shows_rave_s_message(self):
        message = ("job-261216-160000-DDDD is changing packages: stop it with "
                   "--force. A library or Python environment left half-changed "
                   "breaks RAVE.")
        self.fake.set("job-stop", err=message, status=1)
        action, toast = self.run_new("stop", "job-261216-160000-DDDD",
                                     ["job", "stop", "job-261216-160000-DDDD"])
        self.assertEqual(action.status, "failed")
        self.assertEqual((toast.level, toast.text), ("danger", message))
        self.assertEqual((toast.job, toast.action), ("job-261216-160000-DDDD", action))

    def test_stop_and_delete_repeat_what_rave_printed(self):
        _, toast = self.run_new("stop", "job-261216-150000-AAAA",
                                ["job", "stop", "job-261216-150000-AAAA"])
        self.assertEqual((toast.level, toast.text),
                         ("success", "Stopped job-261216-150000-AAAA"))
        Toast.objects.all().delete()
        _, toast = self.run_new("delete", "session-261216-130000-EST-CCCC",
                                ["session", "delete", "session-261216-130000-EST-CCCC"])
        self.assertEqual((toast.level, toast.text),
                         ("success", "Deleted session-261216-130000-EST-CCCC."))

    def test_delete_inactive_says_how_many_jobs_went_or_what_was_refused(self):
        # Delete inactive (Settings, the card Jobs): a count, not a line a job
        words = ["job", "delete", "job-261216-140000-BBBB", "job-261216-120000-EEEE"]
        self.fake.set("job-delete", out="Deleted job-261216-140000-BBBB\n"
                                        "Deleted job-261216-120000-EEEE\n")
        _, toast = self.run_new("delete", "all-inactive", words)
        self.assertEqual((toast.level, toast.text), ("success", "Deleted 2 jobs."))
        self.assertEqual(self.fake.calls()[0], words)
        Toast.objects.all().delete()
        self.fake.set("job-delete", out="Deleted job-261216-140000-BBBB\n")
        _, toast = self.run_new("delete", "all-inactive", words[:3])
        self.assertEqual((toast.level, toast.text), ("success", "Deleted 1 job."))
        # one that became active is refused: the toast says which, and why
        Toast.objects.all().delete()
        refused = "job-261216-120000-EEEE is running: stop it before you delete it."
        self.fake.set("job-delete", err=refused, status=1)
        _, toast = self.run_new("delete", "all-inactive", words)
        self.assertEqual((toast.level, toast.text), ("danger", refused))

    def assert_failed(self, action_id, text=None):
        action = Action.objects.get(pk=action_id)
        self.assertEqual(action.status, "failed")
        self.assertIsNotNone(action.finished)
        if text:
            self.assertIn(text, action.output)
        return action

    def test_a_word_with_a_nul_character_fails_the_action(self):
        action = new_action(self.user, "stop", "j", ["job", "stop", "a\x00b"])
        with self.assertLogs("launcher", "ERROR"):
            run_action(action.pk, self.rave)
        done = self.assert_failed(action.pk, "The launcher could not run this action: ")
        self.assertIn("ValueError", done.output)
        self.assertEqual(Toast.objects.get(user=self.user).level, "danger")

    def test_a_rave_command_that_cannot_be_made_fails_the_action(self):
        action = new_action(self.user, "stop", "j", ["job", "stop", "j"])
        with mock.patch.object(actions, "rave_command", side_effect=RuntimeError("no settings")):
            with self.assertLogs("launcher", "ERROR"):
                run_action(action.pk)
        self.assert_failed(action.pk, "RuntimeError: no settings")
        self.assertEqual(Toast.objects.get(user=self.user).level, "danger")

    def test_a_toast_that_cannot_be_made_still_ends_the_action(self):
        action = new_action(self.user, "stop", "j", ["job", "stop", "j"])
        with mock.patch.object(actions, "action_toast", side_effect=KeyError("x")):
            with self.assertLogs("launcher", "ERROR"):
                run_action(action.pk, self.rave)
        self.assert_failed(action.pk, "KeyError")
        self.assertEqual(Toast.objects.get(user=self.user).level, "danger")

    def test_submit_hands_the_action_to_the_executor_and_returns(self):
        executor = RecordingExecutor()
        runner = ActionRunner(executor=executor, on_done=lambda a: None)
        action = new_action(self.user, "stop", "j", ["job", "stop", "j"])
        runner.submit(action)
        self.assertEqual(executor.calls, [(runner._work, (action.pk,))])
        self.assertEqual(self.fake.calls(), [])

    def test_the_worker_runs_the_action_then_calls_on_done(self):
        done = []
        runner = ActionRunner(
            executor=RunningExecutor(), on_done=done.append, close_connections=False)
        action = new_action(self.user, "stop", "job-261216-150000-AAAA",
                            ["job", "stop", "job-261216-150000-AAAA"])
        with mock.patch.object(actions, "rave_command", return_value=self.rave):
            runner.submit(action)
        action.refresh_from_db()
        self.assertEqual(action.status, "done")
        self.assertEqual(len(done), 1)
        self.assertEqual(done[0].pk, action.pk)

    def test_an_error_that_escapes_run_action_is_logged(self):
        # a database error in Action.objects.get() or a save, say
        done = []
        runner = ActionRunner(
            executor=RunningExecutor(), on_done=done.append, close_connections=False)
        action = new_action(self.user, "stop", "j", ["job", "stop", "j"])
        with mock.patch.object(actions, "run_action",
                               side_effect=RuntimeError("database is locked")):
            with self.assertLogs("launcher", "ERROR") as logs:
                future = runner.submit(action)
        self.assertIsNone(future.exception())
        self.assertEqual(len(logs.records), 1)
        self.assertIn(str(action.pk), logs.records[0].getMessage())
        self.assertIsInstance(logs.records[0].exc_info[1], RuntimeError)
        self.assertEqual(done, [])

    def test_the_default_runner_has_four_worker_threads(self):
        runner = ActionRunner()
        try:
            self.assertEqual(runner.executor._max_workers, 4)
            self.assertEqual(runner.executor._thread_name_prefix, "launcher-action")
        finally:
            runner.executor.shutdown(wait=False)
