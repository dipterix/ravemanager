"""Tests of the pages: launcher/views.py, forms.py, context.py, urls.py and
the templates.

The tables hold canned("status") as the poller leaves them after its first
poll (apply_status() with a baseline), Profile the rows of
canned("profile-list") and Fact `info` canned("info"). alice is a person in
an enabled group whose profile is lab's; her requests are signed in and come
from 203.0.113.7. The test client's own requests come from 127.0.0.1: the
owner. The poller and the action runner are stand-ins, so no `rave` runs
(the fake's trace stays empty) and no thread starts.
"""
import json
import os
import re
import tempfile
import time
from pathlib import Path
from unittest import mock

from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group
from django.test import Client, TestCase, override_settings

from launcher import actions
from launcher import poller as poller_module
from launcher.actions import ActionRunner, set_runner, start_words
from launcher.auth import owner_user, owner_username
from launcher.dcf import DcfFile, LauncherSettings
from launcher.models import (
    Action, Fact, GroupSettings, Job, OtherLauncher, Profile, Session, Toast, UserSettings,
)
from launcher.poller import ChangeConfirmer, apply_status, set_poller
from launcher.tests.fakes import canned, make_fake_rave

User = get_user_model()

REMOTE = "203.0.113.7"
LAB = "/Applications/rave/profiles/lab.dcf"
DEFAULT = "/Applications/rave/profiles/rave.dcf"

S1 = "session-261216-150000-EST-AAAA"
S2 = "session-261216-140000-EST-BBBB"
S3 = "session-261216-130000-EST-CCCC"
J1 = "job-261216-160000-DDDD"
J2 = "job-261216-150000-AAAA"
J3 = "job-261216-140000-BBBB"
J4 = "job-261216-120000-EEEE"
# session jobs that have no session
J5 = "job-261216-170000-GGGG"
J6 = "job-261216-173000-HHHH"
J7 = "job-261216-163000-IIII"

PORT_TEXT = "The port must be a number from 1024 to 65535, or empty (or 0) for a random free one."
CANNOT_START = ("Your account cannot start RAVE sessions: ask the owner to add you to an "
                "enabled group.")
OFFSET_TEXT = "The offset must be a whole number of bytes."
SAVED = "Saved. Host, Port, AllowedHosts, Threads and Debug take effect after a restart."


class FakePoller:
    """Counts touch(); state() gives a copy of `values`."""

    def __init__(self):
        self.touched = 0
        self.values = {"ok": True, "error": "", "finished": None, "running_since": None,
                       "sweep_lines": [], "refresh_error": "", "sweep_error": ""}

    def touch(self):
        self.touched += 1

    def wake(self):
        pass

    def state(self):
        return dict(self.values)


class RecordingExecutor:
    """Keeps what it is given; runs nothing."""

    def __init__(self):
        self.calls = []

    def submit(self, fn, *args):
        self.calls.append((fn, args))


def table_of(text, name):
    """The <table> of a page whose class holds `name`, from <table> to
    </table> (whole HTML, so assertInHTML can parse it); "" without one."""
    found = re.search(rf'<table class="[^"]*\b{name}\b[^"]*">.*?</table>', text, re.S)
    return found.group(0) if found else ""


class ViewTests(TestCase):
    def setUp(self):
        tmp = self.enterContext(tempfile.TemporaryDirectory(prefix="home with space "))
        self.home = Path(tmp)
        self.data = self.home / "launcher data"
        self.data.mkdir()
        self.fake = make_fake_rave(tmp)
        self.enterContext(mock.patch.dict(os.environ, self.fake.env))
        self.enterContext(override_settings(RAVE_COMMAND=self.fake.path, DATA_DIR=self.data))
        # the poller and the runner of the process, put back after the test
        self.addCleanup(set_poller, poller_module._poller)
        self.addCleanup(set_runner, actions._runner)
        self.poller = FakePoller()
        set_poller(self.poller)
        self.executor = RecordingExecutor()
        set_runner(ActionRunner(executor=self.executor, on_done=lambda action: None))
        self.alice = User.objects.create_user("alice", password="pw")
        lab = Group.objects.create(name="lab")
        GroupSettings.objects.create(group=lab, profile=LAB, enabled=True)
        self.alice.groups.add(lab)
        self.owner = owner_user()
        apply_status(canned("status"), ChangeConfirmer(), baseline=True)
        for position, item in enumerate(canned("profile-list")):
            Profile.objects.create(position=position, **item)
        Fact.write("info", canned("info"))

    def remote(self, user=None):
        """A client signed in as `user` (alice) from another computer."""
        client = Client(REMOTE_ADDR=REMOTE)
        client.force_login(user or self.alice)
        return client

    def words(self, response):
        """The words of the Action a 202 answer names."""
        return json.loads(Action.objects.get(pk=response.json()["action"]).words)

    def test_the_owner_sees_every_session_and_job_on_apps(self):
        response = self.client.get("/apps/")
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, "RAVE Sessions")
        self.assertContains(response, "New session")
        for ident in (S1, S2, S3):
            self.assertContains(response, ident)
        text = response.content.decode()
        sessions = table_of(text, "launcher-sessions")
        other_jobs = table_of(text, "launcher-jobs")
        # each table sits in the container that /state/ draws again
        self.assertRegex(text, r'<div id="launcher_sessions">\s*<table class="[^"]*launcher-sessions')
        self.assertRegex(text, r'<div id="launcher_jobs">\s*<table class="[^"]*launcher-jobs')
        self.assertIn("Install r-foo", other_jobs)
        self.assertIn("Install py-numpy", other_jobs)
        self.assertNotIn("Install r-foo", sessions)
        self.assertNotIn(J2, other_jobs)
        # the old columns and texts
        for column in ("Job ID", "Type", "Meta Data", "Profile", "Address", "Status", "Operation"):
            self.assertRegex(sessions, rf"<th[^>]*>{column}</th>")
        for column in ("Job ID", "Type", "What", "Owner", "Created", "Status", "Operation"):
            self.assertRegex(other_jobs, rf"<th[^>]*>{column}</th>")
        self.assertIn("RAVE Session", sessions)
        # S1 runs: a link that opens it in a new tab; S2 ran at 0.0.0.0:18002;
        # S3 (a plain rave start) has no job, address or profile
        self.assertInHTML(
            '<a href="http://127.0.0.1:18001/" target="_blank" rel="noopener"'
            ' title="Open in browser">127.0.0.1:18001</a>', sessions)
        self.assertInHTML(
            '<span class="text-muted" title="Where its last start listened: it is not running">'
            "0.0.0.0:18002</span>", sessions)
        self.assertInHTML(
            '<span class="text-muted" title="Not known: not started from the launcher, and not'
            ' running">-</span>', sessions)
        self.assertInHTML(
            '<span class="text-muted" title="Not recorded: made in Terminal, or by an older'
            ' launcher">unknown</span>', sessions)
        self.assertInHTML(f'<span title="{DEFAULT}">default (Application)</span>', sessions)
        self.assertInHTML('<span class="badge text-bg-success">running</span>', sessions)
        self.assertInHTML('<span class="badge text-bg-secondary">stopped</span>', sessions)
        # the row buttons: S1 runs (Stop, Open in browser), S2 and S3 do not
        for title in ("Stop", "Start", "Open in browser", "Open in browser (once it runs)",
                      "Show log", "Open folder in Finder", "Delete", "Delete (stop it first)"):
            self.assertIn(f'title="{title}"', sessions)
        self.assertIn('data-launcher-confirm="Delete?"', sessions)
        stop = re.search(r'<button[^>]*data-launcher-action="stop"[^>]*>', sessions).group(0)
        self.assertIn(f'data-launcher-job="{J2}"', stop)
        self.assertIn(f'data-launcher-session="{S1}"', stop)
        self.assertNotIn("aria-disabled", stop)
        # Delete of the running S1 does not apply
        delete = re.search(r'<button[^>]*title="Delete \(stop it first\)"[^>]*>', sessions).group(0)
        self.assertIn('aria-disabled="true"', delete)
        self.assertInHTML('<span class="badge text-bg-danger"'
                          ' title="its command ended with exit status 1">failed</span>', other_jobs)
        # the frame, and the status bar's first values before any fetch
        for ident in ("launcher_terminal_toggle", "launcher_terminal_count", "launcher_statusbar",
                      "launcher_sessions_running", "launcher_poll_error", "launcher_terminal",
                      "launcher_terminal_output", "launcher_toasts"):
            self.assertContains(response, f'id="{ident}"')
        self.assertContains(response, '<meta name="csrf-token"')
        self.assertContains(response, '<body class="launcher-frame has-sidebar sidebar-open"')
        self.assertContains(response, "someone (admin)")
        self.assertContains(response, "RAVE 2026.12.1")
        self.assertContains(response, "launcher-age-dot launcher-age-green")
        self.assertContains(response, "1 session running")
        self.assertContains(response, '<dialog id="launcher_start"')
        self.assertContains(response, "New RAVE session")
        self.assertContains(response, 'placeholder="random"')
        # the owner chooses the profile and the host; no Sign out on this Mac
        self.assertContains(response, f'<option value="{LAB}">lab (Application)</option>', html=True)
        self.assertContains(response, '<option value="0.0.0.0">All network interfaces (0.0.0.0)'
                                      "</option>", html=True)
        self.assertNotContains(response, "Sign out")
        for link in ("/apps/", "/launchers/", "/settings/", "/admin/"):
            self.assertContains(response, f'href="{link}"')

    def test_a_remote_user_sees_only_their_own_rows(self):
        client = self.remote()
        response = client.get("/apps/")
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, S2)
        self.assertContains(response, J3)
        for ident in (S1, S3, J1, J2, J4):
            self.assertNotContains(response, ident)
        self.assertNotContains(response, "Install r-foo")
        # their name and Sign out (a POST form); no Settings or Admin, and
        # their profile and host as text
        self.assertContains(response, "alice")
        self.assertInHTML('<button type="submit" class="btn btn-sm btn-link nav-link">Sign out'
                          "</button>", response.content.decode())
        self.assertContains(response, 'action="/accounts/logout/"')
        self.assertNotContains(response, 'href="/settings/"')
        self.assertNotContains(response, 'href="/admin/"')
        self.assertNotContains(response, "Open folder in Finder")
        self.assertNotContains(response, f'<option value="{LAB}"')
        self.assertContains(response, "lab (Application)")
        # the state has their rows only
        data = client.get("/state/?tables=1").json()
        self.assertIn(S2, data["sessions_html"])
        self.assertNotIn(S1, data["sessions_html"])
        self.assertNotIn(S3, data["sessions_html"])
        self.assertEqual(data["jobs_html"].strip(), "")
        self.assertEqual(data["logs"], [{"kind": "job", "id": J3, "label": f"{J3} {S2}",
                                         "file": "log"}])
        self.assertEqual(data["statusbar"]["sessions_running"], 0)
        self.assertEqual(data["statusbar"]["jobs_running"], 0)
        # a session of theirs that runs opens at the address they reached
        Session.objects.filter(id=S2).update(status="running")
        response = client.get("/apps/", HTTP_HOST="testserver:8000")
        self.assertInHTML('<a href="http://testserver:18002/" target="_blank" rel="noopener"'
                          ' title="Open in browser">0.0.0.0:18002</a>', response.content.decode())

    def test_state_gives_tables_toasts_and_the_status_bar_and_keeps_the_poller_fast(self):
        old = Toast.objects.create(level="info", text="before the page", user=self.owner)
        response = self.client.get("/state/?tables=1")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(set(data), {"toast_after", "toasts", "statusbar", "logs",
                                     "sessions_html", "jobs_html"})
        self.assertEqual(self.poller.touched, 1)
        self.assertEqual(data["toasts"], [])
        self.assertEqual(data["toast_after"], old.pk)
        self.assertEqual(data["statusbar"], {
            "items": ["someone (admin)", "RAVE 2026.12.1", "Python 3.11.17"],
            "age": "green", "sessions_running": 1, "jobs_running": 1, "error": "",
        })
        for ident in (S1, S2, S3):
            self.assertIn(ident, data["sessions_html"])
        self.assertIn("Install r-foo", data["jobs_html"])
        # every visible job, newest first, then the sessions no job owns
        self.assertEqual(data["logs"], [
            {"kind": "job", "id": J1, "label": f"{J1} Install r-foo", "file": "log"},
            {"kind": "job", "id": J2, "label": f"{J2} {S1}", "file": "log"},
            {"kind": "job", "id": J3, "label": f"{J3} {S2}", "file": "log"},
            {"kind": "job", "id": J4, "label": f"{J4} Install py-numpy", "file": "log"},
            {"kind": "session", "id": S3, "label": S3, "file": "log"},
        ])
        # a toast made now comes with the next call, and only then
        toast = Toast.objects.create(level="success", text="Stopped job-1", user=self.owner)
        data = self.client.get("/state/", {"after": data["toast_after"]}).json()
        self.assertEqual(set(data), {"toast_after", "toasts", "statusbar", "logs"})
        self.assertEqual(self.poller.touched, 2)
        self.assertEqual(data["toasts"], [{"id": toast.pk, "level": "success",
                                           "text": "Stopped job-1"}])
        self.assertEqual(data["toast_after"], toast.pk)
        data = self.client.get("/state/", {"after": data["toast_after"]}).json()
        self.assertEqual((data["toasts"], data["toast_after"]), ([], toast.pk))
        self.assertEqual(self.poller.touched, 3)
        # others see their own toasts; the owner sees every one
        theirs = Toast.objects.create(level="danger", text="alice's failed", user=self.alice)
        mine = Toast.objects.create(level="info", text="the owner's", user=self.owner)
        data = self.remote().get("/state/", {"after": toast.pk}).json()
        self.assertEqual([item["id"] for item in data["toasts"]], [theirs.pk])
        self.assertEqual(data["toast_after"], theirs.pk)
        data = self.client.get("/state/", {"after": toast.pk}).json()
        self.assertEqual([item["id"] for item in data["toasts"]], [theirs.pk, mine.pk])
        # an `after` that is not an id is no `after`
        data = self.client.get("/state/", {"after": "x"}).json()
        self.assertEqual((data["toasts"], data["toast_after"]), ([], mine.pk))
        # the age of the build
        for days, age in ((90, "green"), (91, "yellow"), (181, "yellow"), (182, "red"),
                          (None, "")):
            with self.subTest(days=days):
                Fact.write("info", {**canned("info"), "age_days": days})
                self.assertEqual(self.client.get("/state/").json()["statusbar"]["age"], age)
        # facts that are missing are left out; a standard account
        Fact.write("info", {"account": "lab", "admin": False, "build": "2026.12.1",
                            "python": ""})
        self.assertEqual(self.client.get("/state/").json()["statusbar"]["items"],
                         ["lab (standard)", "RAVE 2026.12.1"])
        Fact.objects.all().delete()
        self.assertEqual(self.client.get("/state/").json()["statusbar"]["items"], [])
        # the poller's error, and a rave status that runs for long
        self.poller.values["error"] = "rave status failed: no R"
        self.assertEqual(self.client.get("/state/").json()["statusbar"]["error"],
                         "rave status failed: no R")
        self.poller.values["running_since"] = time.time() - 45
        self.assertRegex(self.client.get("/state/").json()["statusbar"]["error"],
                         r"^rave status has run for 4[5-9] s$")
        self.poller.values["running_since"] = time.time() - 5
        self.assertEqual(self.client.get("/state/").json()["statusbar"]["error"],
                         "rave status failed: no R")

    def test_a_failed_refresh_or_sweep_shows_in_the_status_bar(self):
        def error():
            return self.client.get("/state/").json()["statusbar"]["error"]

        sweep = "rave job sweep failed: Could not delete /a b/Session-1."
        refresh = "rave profile list failed: no R"
        self.poller.values["sweep_error"] = sweep
        self.assertEqual(error(), sweep)
        self.poller.values["refresh_error"] = refresh
        self.assertEqual(error(), f"{refresh} | {sweep}")
        # beside a failed or hung rave status, which comes first
        self.poller.values["error"] = "rave status failed: no R"
        every = f"rave status failed: no R | {refresh} | {sweep}"
        self.assertEqual(error(), every)
        self.poller.values["running_since"] = time.time() - 45
        self.assertRegex(error(), rf"^rave status has run for 4[5-9] s \| {refresh} \| ")
        self.poller.values["running_since"] = None
        # the page's first render: the poll error's one line, the whole text
        # in its title
        page = self.client.get("/apps/").content.decode()
        self.assertInHTML(f'<span id="launcher_poll_error" class="launcher-poll-error"'
                          f' title="{every}">{every}</span>', page)
        # a refresh that works again takes its error away
        self.poller.values.update(error="", refresh_error="")
        self.assertEqual(error(), sweep)
        self.poller.values["sweep_error"] = ""
        self.assertEqual(error(), "")

    def test_a_session_job_that_ended_with_no_session_shows_among_the_other_jobs(self):
        # `rave session new` failed: the job has no session id, so no session
        # row shows it; alice's was stopped before it had one; another one is
        # still starting
        status = canned("status")
        nothing = {"session_id": None, "session_path": None, "host": None, "port": None,
                   "url": None, "message": None, "pid": None}
        failed_error = "rave session new ended with exit status 1 and no session id"
        status["jobs"][:0] = [
            {**status["jobs"][1], **nothing, "job": J5, "status": "failed", "exit_status": 1,
             "error": failed_error, "created": "2026-12-16T17:00:00-05:00"},
            {**status["jobs"][1], **nothing, "job": J6, "status": "starting",
             "created": "2026-12-16T17:30:00-05:00"},
            {**status["jobs"][1], **nothing, "job": J7, "owner": "alice", "status": "stopped",
             "stopped_by": "alice", "created": "2026-12-16T16:30:00-05:00"},
        ]
        apply_status(status, ChangeConfirmer(), baseline=True)
        text = self.client.get("/apps/").content.decode()
        sessions = table_of(text, "launcher-sessions")
        other_jobs = table_of(text, "launcher-jobs")
        for job in (J5, J7):
            with self.subTest(job=job):
                self.assertIn(job, other_jobs)
                self.assertNotIn(job, sessions)
        # one that starts gets its session in a few seconds: it would only
        # flash the Other jobs card; one with its session stays in its row
        self.assertNotIn(J6, text)
        self.assertNotIn(J2, other_jobs)
        self.assertInHTML(f'<span class="badge text-bg-danger" title="{failed_error}">failed'
                          "</span>", other_jobs)
        for job in (J5, J7):
            with self.subTest(job=job):
                delete = re.search(rf'<button[^>]*data-launcher-action="delete"'
                                   rf'[^>]*data-launcher-job="{job}"[^>]*>', other_jobs).group(0)
                self.assertIn('title="Delete"', delete)
                self.assertNotIn("aria-disabled", delete)
        # Delete runs `rave job delete <job>`
        response = self.client.post("/apps/delete/", {"job": J5})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), ["job", "delete", J5])
        actions.run_action(response.json()["action"])
        self.assertEqual(self.fake.calls(), [["job", "delete", J5]])
        # alice sees and deletes her own
        client = self.remote()
        jobs_html = client.get("/state/?tables=1").json()["jobs_html"]
        self.assertIn(J7, jobs_html)
        self.assertNotIn(J5, jobs_html)
        response = client.post("/apps/delete/", {"job": J7})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), ["job", "delete", J7])

    def test_a_remote_person_reads_this_macs_urls_at_the_address_they_reached(self):
        before = Toast.objects.create(level="info", text="before", user=self.alice)
        # rave's message for a session on 0.0.0.0, and the poller's own text
        message = (f"{S2} runs at http://127.0.0.1:18002/. Other computers on the network can "
                   "open it on port 18002 of this Mac.")
        own = f"{S2} runs at http://127.0.0.1:18002/."
        for text in (message, own):
            Toast.objects.create(level="success", text=text, user=self.alice)
        data = self.remote().get("/state/", {"after": before.pk},
                                 HTTP_HOST="testserver:8000").json()
        self.assertEqual([toast["text"] for toast in data["toasts"]], [
            f"{S2} runs at http://testserver:18002/. Other computers on the network can open it"
            " on port 18002 of this Mac.",
            f"{S2} runs at http://testserver:18002/."])
        # a URL that is not this Mac's own loopback is left as rave wrote it
        mine = Toast.objects.create(level="success", user=self.alice,
                                    text=f"{S2} runs at http://192.168.1.20:18002/.")
        data = self.remote().get("/state/", {"after": mine.pk - 1},
                                 HTTP_HOST="testserver:8000").json()
        self.assertEqual([toast["text"] for toast in data["toasts"]],
                         [f"{S2} runs at http://192.168.1.20:18002/."])
        # on this Mac nothing changes
        data = self.client.get("/state/", {"after": before.pk}).json()
        self.assertEqual([toast["text"] for toast in data["toasts"]][:2], [message, own])

    def test_a_start_queues_an_action_and_answers_202_without_running_rave(self):
        response = self.client.post("/apps/start/", {"profile": LAB, "host": "127.0.0.1",
                                                      "port": "", "session": ""})
        self.assertEqual(response.status_code, 202)
        action = Action.objects.get()
        self.assertEqual(response.json(), {"action": action.pk, "text": "Starting a RAVE session..."})
        self.assertEqual(json.loads(action.words), start_words(
            profile=LAB, host="127.0.0.1", port="", session="", owner=owner_username(),
            client="127.0.0.1", open_browser=True))
        self.assertEqual((action.kind, action.user, action.status), ("start", self.owner, "queued"))
        self.assertEqual(len(self.executor.calls), 1)
        self.assertEqual(self.executor.calls[0][1], (action.pk,))
        self.assertEqual(self.fake.calls(), [])
        # a start again: the session's own profile (no --profile), and an
        # empty port is a random one (--port=0: without --port rave would
        # take the port of the last start)
        response = self.client.post("/apps/start/", {"profile": LAB, "host": "0.0.0.0",
                                                      "port": "", "session": S2})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), start_words(
            profile="", host="0.0.0.0", port="0", session=S2, owner=owner_username(),
            client="127.0.0.1", open_browser=True))
        self.assertEqual(Action.objects.get(pk=response.json()["action"]).target, S2)
        response = self.client.post("/apps/start/", {"profile": DEFAULT, "host": "127.0.0.1",
                                                      "port": "18010", "session": ""})
        self.assertIn("--port=18010", self.words(response))
        self.assertEqual(len(self.executor.calls), 3)
        self.assertEqual(self.fake.calls(), [])

    def test_start_refuses_a_bad_port_or_host(self):
        with mock.patch("launcher.views.ipv4_addresses", return_value=["192.168.1.20"]):
            from launcher.views import start_hosts

            self.assertEqual(start_hosts(), [
                ("127.0.0.1", "localhost (this Mac only)"),
                ("0.0.0.0", "All network interfaces (0.0.0.0)"),
                ("192.168.1.20", "192.168.1.20"),
            ])
            for port in ("abc", "--x", "80", "70000", "123456", " 1"):
                with self.subTest(port=port):
                    response = self.client.post("/apps/start/", {
                        "profile": LAB, "host": "127.0.0.1", "port": port})
                    self.assertEqual(response.status_code, 400)
                    self.assertEqual(response.json(), {"error": PORT_TEXT})
            for host in ("10.9.8.7", "--x", ""):
                with self.subTest(host=host):
                    response = self.client.post("/apps/start/", {
                        "profile": LAB, "host": host, "port": ""})
                    self.assertEqual(response.status_code, 400)
                    self.assertEqual(response.json(), {"error": "Choose a host from the list."})
            for profile in ("/etc/passwd", "--x", ""):
                with self.subTest(profile=profile):
                    response = self.client.post("/apps/start/", {
                        "profile": profile, "host": "127.0.0.1", "port": ""})
                    self.assertEqual(response.status_code, 400)
                    self.assertEqual(response.json(), {"error": "Choose a profile from the list."})
            response = self.client.post("/apps/start/", {
                "profile": LAB, "host": "192.168.1.20", "port": "0", "session": "session-x"})
            self.assertEqual(response.status_code, 404)
            self.assertEqual(response.json(), {"error": "No session session-x."})
            self.assertFalse(Action.objects.exists())
            # this Mac's addresses are hosts too
            response = self.client.post("/apps/start/", {
                "profile": LAB, "host": "192.168.1.20", "port": "0"})
        self.assertEqual(response.status_code, 202)
        self.assertIn("--host=192.168.1.20", self.words(response))
        self.assertIn("--port=0", self.words(response))
        self.assertEqual(len(self.executor.calls), 1)

    def test_a_remote_user_starts_with_their_profile_at_the_address_they_reached(self):
        client = self.remote()
        for http_host, host in (("127.0.0.1:8000", "127.0.0.1"), ("testserver", "0.0.0.0")):
            with self.subTest(http_host=http_host):
                response = client.post(
                    "/apps/start/", {"profile": DEFAULT, "host": "127.0.0.1", "port": ""},
                    HTTP_HOST=http_host)
                self.assertEqual(response.status_code, 202)
                words = self.words(response)
                self.assertEqual(words, [
                    f"--profile={LAB}", "job", "start", "--type=rave_session", "--owner=alice",
                    f"--client={REMOTE}", f"--host={host}", "--json"])
                self.assertNotIn("--open", words)
        # the start dialog says where it listens
        self.assertContains(client.get("/apps/", HTTP_HOST="testserver"),
                            '<div class="launcher-start-host">0.0.0.0</div>', html=True)
        # a start again of their own session; another one's is not there
        response = client.post("/apps/start/", {"session": S2, "port": "18002"},
                               HTTP_HOST="127.0.0.1:8000")
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), [
            "job", "start", "--type=rave_session", "--owner=alice", f"--client={REMOTE}",
            "--host=127.0.0.1", "--port=18002", f"--session={S2}", "--json"])
        response = client.post("/apps/start/", {"session": S1, "port": ""})
        self.assertEqual(response.status_code, 404)
        self.assertEqual(response.json(), {"error": f"No session {S1}."})
        self.assertEqual(len(self.executor.calls), 3)
        self.assertEqual(self.fake.calls(), [])

    def test_a_remote_user_without_an_enabled_group_cannot_start(self):
        GroupSettings.objects.update(enabled=False)
        client = self.remote()
        for fields in ({"port": ""}, {"session": S2, "port": ""}):
            with self.subTest(fields=fields):
                response = client.post("/apps/start/", fields)
                self.assertEqual(response.status_code, 403)
                self.assertEqual(response.json(), {"error": CANNOT_START})
        self.assertFalse(Action.objects.exists())
        self.assertEqual(self.executor.calls, [])
        # the page says why New session and Start do nothing
        page = client.get("/apps/").content.decode()
        new = re.search(r'<button[^>]*data-launcher-action="new"[^>]*>', page).group(0)
        self.assertIn('aria-disabled="true"', new)
        self.assertIn(f'title="{CANNOT_START}"', new)

    def test_stop_and_delete_use_the_job_else_the_session(self):
        response = self.client.post("/apps/stop/", {"session": S1})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json()["text"], f"Stopping {S1}...")
        self.assertEqual(self.words(response), ["job", "stop", f"--by={owner_username()}", J2])
        self.assertEqual(Action.objects.get(pk=response.json()["action"]).target, J2)
        response = self.client.post("/apps/delete/", {"session": S3})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json()["text"], f"Deleting {S3}...")
        self.assertEqual(self.words(response), ["session", "delete", S3])
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual((action.kind, action.target), ("delete", S3))
        # a job's own row; a session that no job owns
        response = self.client.post("/apps/stop/", {"job": J1})
        self.assertEqual(response.json()["text"], f"Stopping {J1}...")
        self.assertEqual(self.words(response), ["job", "stop", f"--by={owner_username()}", J1])
        response = self.client.post("/apps/delete/", {"job": J4})
        self.assertEqual(self.words(response), ["job", "delete", J4])
        response = self.client.post("/apps/stop/", {"session": S3})
        self.assertEqual(self.words(response), ["session", "stop", S3])
        response = self.client.post("/apps/delete/", {"session": S2})
        self.assertEqual(self.words(response), ["job", "delete", J3])
        # a person stops their own session's job, as themselves
        response = self.remote().post("/apps/stop/", {"session": S2})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), ["job", "stop", "--by=alice", J3])
        self.assertEqual(len(self.executor.calls), 7)
        self.assertEqual(self.fake.calls(), [])
        response = self.client.post("/apps/stop/", {})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(self.client.get("/apps/stop/").status_code, 405)

    def test_a_remote_user_cannot_touch_other_jobs(self):
        client = self.remote()
        for url in ("/apps/stop/", "/apps/delete/"):
            with self.subTest(url=url):
                response = client.post(url, {"job": J2})
                self.assertEqual(response.status_code, 404)
                self.assertEqual(response.json(), {"error": f"No job {J2}."})
                response = client.post(url, {"session": S3})
                self.assertEqual(response.status_code, 404)
                self.assertEqual(response.json(), {"error": f"No session {S3}."})
                response = client.post(url, {"session": S1})
                self.assertEqual(response.status_code, 404)
        # a session of theirs that no job owns is the owner's to stop
        Session.objects.filter(id=S3).update(user=self.alice)
        response = client.post("/apps/stop/", {"session": S3})
        self.assertEqual(response.status_code, 403)
        self.assertEqual(response.json(), {
            "error": "Only the owner can stop or delete a session that no job owns."})
        self.assertFalse(Action.objects.exists())
        self.assertEqual(self.executor.calls, [])
        # nobody signed in: the login page
        response = Client(REMOTE_ADDR=REMOTE).post("/apps/stop/", {"job": J3})
        self.assertEqual(response.status_code, 302)
        self.assertTrue(response["Location"].startswith("/accounts/login/"))

    def test_log_view_reads_only_the_file_rave_named(self):
        log = self.home / "J1 output.log"
        log.write_bytes(b"line one\nline two\n")
        Job.objects.filter(job=J1).update(log=str(log))
        response = self.client.get(f"/logs/job/{J1}/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"text": "line one\nline two\n", "offset": 18,
                                           "reset": False, "path": str(log)})
        response = self.client.get(f"/logs/job/{J1}/", {"file": "log", "offset": "9"})
        self.assertEqual(response.json()["text"], "line two\n")
        self.assertEqual(response.json()["offset"], 18)
        # a file shorter than the offset is read again from its start
        response = self.client.get(f"/logs/job/{J1}/", {"offset": "100"})
        self.assertEqual((response.json()["offset"], response.json()["reset"]), (18, True))
        for name in ("../x", str(log), "output.log", "LOG"):
            with self.subTest(file=name):
                response = self.client.get(f"/logs/job/{J1}/", {"file": name})
                self.assertEqual(response.status_code, 400)
                self.assertIn("error", response.json())
        for offset in ("abc", "-5", "", "1.5", " 3"):
            with self.subTest(offset=offset):
                response = self.client.get(f"/logs/job/{J1}/", {"offset": offset})
                self.assertEqual(response.status_code, 400)
                self.assertEqual(response.json(), {"error": OFFSET_TEXT})
        # a field rave left empty; a session has only its log
        empty = {"text": "", "offset": 0, "reset": False, "path": ""}
        self.assertEqual(self.client.get(f"/logs/job/{J1}/", {"file": "start_log"}).json(), empty)
        self.assertEqual(self.client.get(f"/logs/session/{S3}/").json(), empty)
        response = self.client.get(f"/logs/session/{S3}/", {"file": "start_log"})
        self.assertEqual(response.status_code, 400)
        # rows that are not there, or not hers
        response = self.client.get("/logs/job/job-nothing/")
        self.assertEqual(response.status_code, 404)
        self.assertEqual(response.json(), {"error": "No job job-nothing."})
        response = self.client.get("/logs/process/1/")
        self.assertEqual(response.status_code, 404)
        client = self.remote()
        response = client.get(f"/logs/job/{J1}/")
        self.assertEqual(response.status_code, 404)
        self.assertEqual(response.json(), {"error": f"No job {J1}."})
        self.assertEqual(client.get(f"/logs/session/{S3}/").status_code, 404)
        self.assertEqual(client.get(f"/logs/job/{J3}/").status_code, 200)

    def test_settings_are_the_owners_and_save_settings_dcf(self):
        settings_dcf = self.data / "settings.dcf"
        values = {"Name": "Lab Launcher", "Host": "0.0.0.0", "Port": "18765",
                  "AllowedHosts": "lab.example.org, 10.0.0.5", "Threads": "4",
                  "SessionMaxDays": "3", "LogKeepDays": "10", "OpenBrowser": "no",
                  "Debug": "no", "default_profile": LAB}
        client = self.remote()
        self.assertEqual(client.get("/settings/").status_code, 403)
        self.assertEqual(client.post("/settings/", values).status_code, 403)
        self.assertFalse(settings_dcf.exists())
        # Threads "0": the problem's text, and nothing written
        response = self.client.post("/settings/", {**values, "Threads": "0"})
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, "Threads must be a number from 1 to 64.")
        self.assertFalse(settings_dcf.exists())
        self.assertFalse(UserSettings.objects.exists())
        # the page shows what the file holds, but never its SecretKey
        DcfFile(settings_dcf).write({"Name": "Old Name", "Port": "18001", "SecretKey": "k" * 60,
                                     "Extra": "kept"})
        page = self.client.get("/settings/")
        self.assertEqual(page.status_code, 200)
        self.assertContains(page, 'value="Old Name"')
        self.assertContains(page, 'value="18001"')
        self.assertNotContains(page, "SecretKey")
        self.assertNotContains(page, "k" * 60)
        before = settings_dcf.read_bytes()
        response = self.client.post("/settings/", {**values, "Threads": "0", "Port": "80"})
        self.assertContains(response, "Threads must be a number from 1 to 64.")
        self.assertContains(response, "Port must be empty, or a number from 1024 to 65535.")
        self.assertEqual(settings_dcf.read_bytes(), before)
        # a valid save writes settings.dcf of DATA_DIR and the default profile
        response = self.client.post("/settings/", values, follow=True)
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, SAVED)
        written = DcfFile(settings_dcf).read()
        self.assertEqual(written, {**{name: values[name] for name in LauncherSettings.DEFAULTS},
                                   "SecretKey": "k" * 60, "Extra": "kept"})
        self.assertEqual(UserSettings.objects.get(user=self.owner).default_profile, LAB)
        self.assertContains(self.client.get("/settings/"), "Lab Launcher")
        # New session chooses the default profile first
        self.assertContains(self.client.get("/apps/"),
                            f'<option value="{LAB}" selected>lab (Application)</option>', html=True)

    def test_restart_asks_for_exit_status_75(self):
        with mock.patch("launcher.lifecycle.request_exit") as request_exit:
            response = self.remote().post("/settings/restart/")
            self.assertEqual(response.status_code, 403)
            request_exit.assert_not_called()
            self.assertEqual(self.client.get("/settings/restart/").status_code, 405)
            response = self.client.post("/settings/restart/")
            self.assertEqual(response.status_code, 202)
            self.assertEqual(response.json(), {
                "text": "The launcher restarts; this page reconnects in a few seconds."})
            request_exit.assert_called_once_with(75)
        self.assertContains(self.client.get("/settings/"), 'data-launcher-action="restart"')

    def test_other_launchers_page_lists_them(self):
        OtherLauncher.objects.create(name="Lab Mac", url="http://lab-mac.local:18000/",
                                     note="Room 3, the iMac", order=1)
        OtherLauncher.objects.create(name="Server", url="https://rave.example.org/", order=2)
        for client in (self.client, self.remote()):
            response = client.get("/launchers/")
            self.assertEqual(response.status_code, 200)
            text = response.content.decode()
            self.assertEqual(len(re.findall(r'<a [^>]*target="_blank"', text)), 2)
            self.assertInHTML('<a href="http://lab-mac.local:18000/" target="_blank"'
                              ' rel="noopener">Lab Mac</a>', text)
            self.assertInHTML('<a href="https://rave.example.org/" target="_blank"'
                              ' rel="noopener">Server</a>', text)
            self.assertIn("Room 3, the iMac", text)
            self.assertNotIn("No other launchers yet.", text)
        OtherLauncher.objects.all().delete()
        empty = "No other launchers yet. The owner adds them in the admin pages."
        response = self.client.get("/launchers/")
        self.assertContains(response, empty)
        self.assertContains(response, 'href="/admin/launcher/otherlauncher/add/"')
        response = self.remote().get("/launchers/")
        self.assertContains(response, empty)
        self.assertNotContains(response, 'href="/admin/')

    def test_open_folder_runs_open_only_for_the_owner_on_this_mac(self):
        folder = self.home / "RAVE sessions" / S1
        folder.mkdir(parents=True)
        Session.objects.filter(id=S1).update(path=str(folder))
        Session.objects.filter(id=S2).update(path=str(folder))
        root = User.objects.create_superuser("root", password="pw")
        with mock.patch("launcher.views.subprocess.Popen") as popen:
            response = self.client.post("/apps/reveal/", {"session": S1})
            self.assertEqual(response.status_code, 202)
            self.assertEqual(response.json(), {"text": f"Opened {folder}."})
            self.assertEqual(popen.call_count, 1)
            self.assertEqual(popen.call_args.args[0], ["/usr/bin/open", str(folder)])
            popen.return_value.wait.assert_not_called()
            popen.return_value.communicate.assert_not_called()
            # not on this Mac: a person, or a superuser signed in from
            # elsewhere, whatever the headers say
            for client in (self.remote(), self.remote(root)):
                response = client.post("/apps/reveal/", {"session": S2},
                                       HTTP_HOST="127.0.0.1", HTTP_X_FORWARDED_FOR="127.0.0.1",
                                       HTTP_X_REAL_IP="127.0.0.1", HTTP_FORWARDED="for=127.0.0.1")
                self.assertEqual(response.status_code, 403)
                self.assertEqual(response.json(), {"error": "Open folder works only on this Mac."})
            # a session that is not there, or has no folder
            response = self.client.post("/apps/reveal/", {"session": "session-x"})
            self.assertEqual(response.status_code, 404)
            self.assertEqual(response.json(), {"error": "No session session-x."})
            response = self.client.post("/apps/reveal/", {"session": S3})
            self.assertEqual(response.status_code, 404)
            self.assertEqual(popen.call_count, 1)

    def test_pages_load_nothing_from_outside_the_launcher(self):
        Session.objects.all().delete()
        Job.objects.all().delete()
        response = self.client.get("/apps/")
        self.assertContains(response, "No sessions yet. New session makes one and starts it.")
        for url, client in (("/apps/", self.client), ("/launchers/", self.client),
                            ("/settings/", self.client),
                            ("/accounts/login/", Client(REMOTE_ADDR=REMOTE))):
            with self.subTest(url=url):
                response = client.get(url)
                self.assertEqual(response.status_code, 200)
                text = response.content.decode()
                self.assertNotIn('src="http', text)
                self.assertNotIn('href="http', text)
                self.assertNotIn("cdn", text.lower())
                if url != "/accounts/login/":
                    for css in ("bootstrap/bootstrap.min.css", "fontawesome/css/all.min.css",
                                "shidashi/shidashi/css/shidashi.css", "launcher/launcher.css"):
                        self.assertIn(f'<link rel="stylesheet" href="/static/{css}">', text)
                    self.assertIn('<link rel="icon" href="/static/shidashi/favicon.ico">', text)
                    self.assertIn('<script src="/static/launcher/launcher.js" defer></script>',
                                  text)
