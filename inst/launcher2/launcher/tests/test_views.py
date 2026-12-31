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
from launcher.admin_views import OWNER_ONLY as ADMIN_ONLY
from launcher.auth import owner_user, owner_username
from launcher.models import (
    Action, Fact, GroupPermission, GroupSettings, Job, PendingSessionGroup, Profile, Session, Toast,
)
from launcher.poller import ChangeConfirmer, apply_status, set_poller
from launcher.tests.fakes import canned, make_fake_rave
from launcher.views import remote_text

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

    def nav_links(self, response):
        """The hrefs of the header's links to pages (the banner first), in order."""
        text = response.content.decode()
        nav = re.search(r'<nav class="shidashi-header.*?</nav>', text, re.S).group(0)
        return re.findall(r'<a href="(/[a-z-]+/)" class="(?:launcher-brand|nav-link)', nav)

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
        # the old columns and texts, plus Owner (Group:User)
        for column in ("Job ID", "Type", "Meta Data", "Owner (Group:User)", "Profile", "Address",
                       "Status", "Operation"):
            self.assertRegex(sessions, rf"<th[^>]*>{re.escape(column)}</th>")
        self.assertIn(f'<td class="launcher-session-owner">-:{owner_username()}</td>', sessions)
        self.assertIn('<td class="launcher-session-owner">-:alice</td>', sessions)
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
                      "Show log", "Open folder", "Delete", "Delete (stop it first)"):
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
                      "launcher_sessions_running", "launcher_jobs_active", "launcher_poll_error",
                      "launcher_terminal", "launcher_terminal_output", "launcher_toasts"):
            self.assertContains(response, f'id="{ident}"')
        self.assertContains(response, '<meta name="csrf-token"')
        self.assertContains(response, '<body class="launcher-frame"')
        # the theme is set before the first paint, from the tab's choice else
        # the system's; the key is the launcher's own, not shidashi's
        self.assertRegex(text, r'<body class="launcher-frame"[^>]*>\s*<script>')
        self.assertIn("sessionStorage.getItem('launcher2.theme')", text)
        self.assertIn("prefers-color-scheme: dark", text)
        # Switch user: the status bar's first entry, the owner with its role
        self.assertRegex(text, r'<footer id="launcher_statusbar"[^>]*>\s*<button type="button" '
                               r'id="launcher_user"')
        self.assertInHTML('<button type="button" id="launcher_user" class="launcher-status-item '
                          'launcher-user-switch" title="Switch user" data-launcher-switch>'
                          f'<i class="fas fa-user" aria-hidden="true"></i> {owner_username()} '
                          '(admin)</button>', text)
        self.assertContains(response, '<dialog id="launcher_switch"')
        self.assertContains(response, f"On this computer, {owner_username()} needs no password.")
        self.assertContains(response, "RAVE 2026.12.1")
        self.assertContains(response, "R 4.6.2")
        self.assertContains(response, "launcher-age-dot launcher-age-green")
        self.assertContains(response, "1 session running")
        self.assertContains(response, "1 job active")
        # the Terminal badge: running sessions and active background jobs
        self.assertRegex(text, r'id="launcher_terminal_count"[^>]*>2</span>')
        # Background Jobs: New job (every type for the owner) and Stop all of
        # each card
        self.assertContains(response, '<h5 class="card-title">Background Jobs</h5>', html=True)
        self.assertNotContains(response, "Other jobs")
        self.assertNotRegex(text, r'id="launcher_jobs_card"[^>]*hidden')
        self.assertInHTML('<button type="button" class="btn btn-sm btn-primary" '
                          'data-launcher-action="new-job"><i class="fas fa-plus" aria-hidden="true">'
                          '</i> New job</button>', text)
        for what in ("sessions", "jobs"):
            self.assertRegex(text, rf'<button[^>]*data-launcher-action="stop-all" '
                                   rf'data-launcher-what="{what}" data-launcher-confirm="Stop all\?"')
        self.assertContains(response, '<dialog id="launcher_new_job"')
        self.assertEqual(re.findall(r'<option value="([a-z_]+)" data-launcher-profile="(yes|no)"',
                                    text),
                         [("install_r", "yes"), ("install_python", "yes"),
                          ("add_template", "yes"), ("add_subject", "yes"),
                          ("update_snippets", "no"), ("use_shared_snippets", "no"),
                          ("update_rave", "yes")])
        new_job = re.search(r'<dialog id="launcher_new_job".*?</dialog>', text, re.S).group(0)
        self.assertInHTML(f'<option value="{LAB}">lab (Application)</option>', new_job)
        for action in ("install_r", "install_python", "add_template", "add_subject",
                       "update_snippets", "use_shared_snippets", "update_rave"):
            self.assertIn(f'data-launcher-job-fields="{action}" hidden disabled', new_job)
        self.assertContains(response, '<dialog id="launcher_start"')
        self.assertContains(response, "New RAVE session")
        self.assertContains(response, 'placeholder="random"')
        # the owner chooses the profile and the host; no Sign out on this Mac
        self.assertContains(response, f'<option value="{LAB}">lab (Application)</option>', html=True)
        self.assertContains(response, '<option value="0.0.0.0">All network interfaces (0.0.0.0)'
                                      "</option>", html=True)
        self.assertNotContains(response, "Sign out")
        # the owner's pages; the admin pages are reached from Tools
        for link in ("/apps/", "/tools/", "/configuration/", "/about/"):
            self.assertContains(response, f'href="{link}"')
        # the nav bar, no sidebar: the banner, Apps, Configuration, Tools, About
        self.assertNotContains(response, "shidashi-sidebar")
        self.assertEqual(self.nav_links(response), ["/apps/", "/apps/", "/comments/",
                                                    "/configuration/", "/tools/", "/about/"])
        for link in ("/settings/", "/profile/", "/launchers/", "/admin/"):
            self.assertNotContains(response, f'href="{link}"')

    def test_a_remote_user_sees_only_their_own_rows(self):
        client = self.remote()
        response = client.get("/apps/")
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, S2)
        self.assertContains(response, J3)
        for ident in (S1, S3, J1, J2, J4):
            self.assertNotContains(response, ident)
        self.assertNotContains(response, "Install r-foo")
        # their name, to switch user (no role, no Sign out, and the owner
        # needs a password from another computer); Configuration but no
        # Admin, and their profile and host as text
        text = response.content.decode()
        self.assertInHTML('<button type="button" id="launcher_user" class="launcher-status-item '
                          'launcher-user-switch" title="Switch user" data-launcher-switch>'
                          '<i class="fas fa-user" aria-hidden="true"></i> alice</button>', text)
        self.assertNotContains(response, "Sign out")
        self.assertNotContains(response, 'action="/accounts/logout/"')
        self.assertNotContains(response, "needs no password")
        self.assertContains(response, 'href="/configuration/"')
        self.assertEqual(self.nav_links(response), ["/apps/", "/apps/", "/comments/",
                                                    "/configuration/", "/tools/", "/about/"])
        self.assertNotContains(response, 'href="/settings/"')
        self.assertNotContains(response, 'href="/admin-tools/"')
        self.assertNotContains(response, 'href="/admin/"')
        self.assertNotContains(response, 'title="Open folder"')
        self.assertNotContains(response, f'<option value="{LAB}"')
        self.assertContains(response, "lab (Application)")
        # the state has their rows only
        data = client.get("/state/?tables=1").json()
        self.assertIn(S2, data["sessions_html"])
        self.assertNotIn(S1, data["sessions_html"])
        self.assertNotIn(S3, data["sessions_html"])
        # Background Jobs shows even when they have none
        self.assertEqual(data["jobs_html"].strip(),
                         '<p class="text-muted mb-0">No background jobs.</p>')
        self.assertContains(response, '<h5 class="card-title">Background Jobs</h5>', html=True)
        self.assertEqual(data["logs"], [{"kind": "job", "id": J3, "label": f"{J3} {S2}",
                                         "file": "log"}])
        self.assertEqual(data["statusbar"]["sessions_running"], 0)
        self.assertEqual(data["statusbar"]["jobs_active"], 0)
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
                                     "sessions_html", "jobs_html", "remote_servers"})
        self.assertEqual(self.poller.touched, 1)
        self.assertEqual(data["toasts"], [])
        self.assertEqual(data["toast_after"], old.pk)
        self.assertEqual(data["statusbar"], {
            "items": ["RAVE 2026.12.1", "R 4.6.2", "Python 3.11.17"],
            "age": "green", "sessions_running": 1, "jobs_active": 1, "error": "",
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
                                           "text": "Stopped job-1", "job": "", "action": None}])
        self.assertEqual(data["toast_after"], toast.pk)
        data = self.client.get("/state/", {"after": data["toast_after"]}).json()
        self.assertEqual((data["toasts"], data["toast_after"]), ([], toast.pk))
        self.assertEqual(self.poller.touched, 3)
        # a toast names the job and the action it is about
        action = Action.objects.create(user=self.owner, kind="stop", target="job-1", words="[]")
        about = Toast.objects.create(level="success", text="Stopped job-1", user=self.owner,
                                     job="job-1", action=action)
        data = self.client.get("/state/", {"after": toast.pk}).json()
        self.assertEqual(data["toasts"], [{"id": about.pk, "level": "success",
                                           "text": "Stopped job-1", "job": "job-1",
                                           "action": action.pk}])
        toast = about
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
        # facts that are missing are left out; a standard account is named
        # on the Switch user entry, not among the items
        Fact.write("info", {"account": "lab", "admin": False, "build": "2026.12.1",
                            "python": ""})
        self.assertEqual(self.client.get("/state/").json()["statusbar"]["items"],
                         ["RAVE 2026.12.1"])
        self.assertContains(self.client.get("/apps/"), f"</i> {owner_username()} (standard)</button>")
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

    def test_hide_inactive_marks_the_rows_of_sessions_that_neither_run_nor_start(self):
        def inactive(html):
            return sorted(re.findall(r'<tr class="launcher-row-inactive">.*?'
                                     r'<td class="launcher-session-id">([^<]+)</td>', html, re.S))
        html = self.client.get("/state/?tables=1").json()["sessions_html"]
        # S1 runs; S2 and S3 are stopped
        self.assertEqual(inactive(html), sorted([S2, S3]))
        self.assertNotIn("launcher-none-active", html)
        self.assertNotIn("launcher-all-inactive", html)
        # with no session running or starting, a line takes the table's place
        Session.objects.filter(pk=S1).update(status="stopped")
        html = self.client.get("/state/?tables=1").json()["sessions_html"]
        self.assertEqual(inactive(html), sorted([S1, S2, S3]))
        self.assertIn("launcher-none-active", html)
        self.assertIn("launcher-all-inactive", html)
        # a starting session is active
        Session.objects.filter(pk=S2).update(status="starting")
        html = self.client.get("/state/?tables=1").json()["sessions_html"]
        self.assertEqual(inactive(html), sorted([S1, S3]))
        self.assertNotIn("launcher-none-active", html)
        # one switch in each card of Apps
        text = self.client.get("/apps/").content.decode()
        for card in ("launcher_sessions_card", "launcher_jobs_card"):
            header = re.search(rf'<div id="{card}".*?<div class="card-body">', text, re.S).group(0)
            self.assertEqual(header.count('data-launcher-action="toggle-inactive"'), 1, card)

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
        # flash in Background Jobs; one with its session stays in its row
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
                   "open it on port 18002 of this computer.")
        own = f"{S2} runs at http://127.0.0.1:18002/."
        for text in (message, own):
            Toast.objects.create(level="success", text=text, user=self.alice)
        data = self.remote().get("/state/", {"after": before.pk},
                                 HTTP_HOST="testserver:8000").json()
        self.assertEqual([toast["text"] for toast in data["toasts"]], [
            f"{S2} runs at http://testserver:18002/. Other computers on the network can open it"
            " on port 18002 of this computer.",
            f"{S2} runs at http://testserver:18002/."])
        # a URL that is not this Mac's own loopback is left as rave wrote it
        mine = Toast.objects.create(level="success", user=self.alice,
                                    text=f"{S2} runs at http://192.168.1.20:18002/.")
        data = self.remote().get("/state/", {"after": mine.pk - 1},
                                 HTTP_HOST="testserver:8000").json()
        self.assertEqual([toast["text"] for toast in data["toasts"]],
                         [f"{S2} runs at http://192.168.1.20:18002/."])
        # on this computer nothing changes
        data = self.client.get("/state/", {"after": before.pk}).json()
        self.assertEqual([toast["text"] for toast in data["toasts"]][:2], [message, own])

    def test_the_https_address_replaces_the_network_hint(self):
        # "of this Mac": what a job made before RAVE ran on Windows says
        for where in ("computer", "Mac"):
            text = (f"{S2} runs at http://127.0.0.1:18002/. Other computers on the network can "
                    f"open it on port 18002 of this {where}.")
            self.assertEqual(remote_text(text, None, https_base="https://x.example.org"),
                             f"{S2} runs at https://x.example.org/s/{S2}/.")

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
                ("127.0.0.1", "localhost (this computer only)"),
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

    def test_group_session_choice_visibility_and_read_launch_only_access(self):
        from launcher.frontend import set_frontend

        class ActiveFront:
            def https_url(self, path="/"):
                return "https://abc.local.dipterix.org" + path

            def state(self):
                return {"running": True, "url": "https://abc.local.dipterix.org/", "error": "", "note": ""}

        lab = Group.objects.get(name="lab")
        beta = Group.objects.create(name="beta")
        GroupSettings.objects.create(group=beta, profile=LAB, enabled=True)
        off = Group.objects.create(name="off")
        GroupSettings.objects.create(group=off, profile=LAB, enabled=False)
        bob = User.objects.create_user("bob", password="pw")
        carol = User.objects.create_user("carol", password="pw")
        self.alice.groups.add(off)
        bob.groups.add(lab, beta, off)
        carol.groups.add(beta)

        bob_log = self.home / "bob.log"
        bob_log.write_text("bob output\n", encoding="utf-8")
        Job.objects.create(job="job-bob-run", type="rave_session", status="running",
                           owner="bob", user=bob, session_id="session-bob-run", log=str(bob_log))
        Job.objects.create(job="job-bob-stop", type="rave_session", status="stopped",
                           owner="bob", user=bob, session_id="session-bob-stop")
        Session.objects.create(id="session-bob-run", status="running", host="127.0.0.1",
                               port=18011, job="job-bob-run", user=bob, group=lab)
        Session.objects.create(id="session-bob-stop", status="stopped", host="127.0.0.1",
                               port=18012, job="job-bob-stop", user=bob, group=lab)
        Session.objects.create(id="session-bob-beta", status="running", host="127.0.0.1",
                               port=18013, user=bob, group=beta)
        Session.objects.create(id="session-bob-priv", status="running", host="127.0.0.1",
                               port=18014, user=bob, group=None)
        Session.objects.create(id="session-bob-off", status="running", host="127.0.0.1",
                               port=18015, user=bob, group=off)
        Session.objects.create(id="session-carol-beta", status="running", host="127.0.0.1",
                               port=18016, user=carol, group=beta)

        alice_cli = self.remote()
        page = alice_cli.get("/apps/").content.decode()
        # Start dialog offers None (only me) and enabled groups only, defaulting to lab
        self.assertIn('<select id="launcher_start_group"', page)
        self.assertIn('<option value="lab" selected>lab</option>', page)
        self.assertIn('<option value="">None (only me)</option>', page)
        self.assertNotIn('<option value="beta"', page)
        self.assertNotIn('<option value="off"', page)

        sessions = table_of(page, "launcher-sessions")
        self.assertIn("session-bob-run", sessions)
        self.assertIn("session-bob-stop", sessions)
        self.assertIn('<td class="launcher-session-owner">lab:bob</td>', sessions)
        for hidden in ("session-bob-beta", "session-bob-priv", "session-bob-off",
                       "session-carol-beta"):
            self.assertNotIn(hidden, sessions)

        # Bob's Stop and Delete buttons are disabled for Alice; Start is enabled
        stop_btn = re.search(
            r'<button[^>]*data-launcher-action="stop"[^>]*data-launcher-session="session-bob-run"[^>]*>',
            sessions,
        ).group(0)
        self.assertIn('aria-disabled="true"', stop_btn)
        self.assertIn("Only the session&#x27;s owner can stop or delete it.", stop_btn)
        del_btn = re.search(
            r'<button[^>]*data-launcher-action="delete"[^>]*data-launcher-session="session-bob-stop"[^>]*>',
            sessions,
        ).group(0)
        self.assertIn('aria-disabled="true"', del_btn)
        start_btn = re.search(
            r'<button[^>]*data-launcher-action="start"[^>]*data-launcher-session="session-bob-stop"[^>]*>',
            sessions,
        ).group(0)
        self.assertNotIn("aria-disabled", start_btn)
        self.assertIn('data-launcher-group="lab"', start_btn)

        # Alice can read Bob's session log (falling back to its job log), not his job directly
        r_log = alice_cli.get("/logs/session/session-bob-run/")
        self.assertEqual((r_log.status_code, r_log.json()["text"]), (200, "bob output\n"))
        self.assertEqual(alice_cli.get("/logs/job/job-bob-run/").status_code, 404)
        self.assertEqual(alice_cli.get("/logs/session/session-bob-beta/").status_code, 404)

        # /_session-auth/ allows lab session, denies beta/private/disabled
        self.addCleanup(set_frontend, None)
        set_frontend(ActiveFront())
        with override_settings(ALLOWED_HOSTS=["abc.local.dipterix.org", "testserver", "127.0.0.1"]):
            ok = alice_cli.get("/_session-auth/session-bob-run/", secure=True,
                               HTTP_HOST="abc.local.dipterix.org")
            self.assertEqual((ok.status_code, ok["X-Rave-Upstream"]), (200, "127.0.0.1:18011"))
            for hidden in ("session-bob-beta", "session-bob-priv", "session-bob-off"):
                self.assertEqual(
                    alice_cli.get(f"/_session-auth/{hidden}/", secure=True,
                                  HTTP_HOST="abc.local.dipterix.org").status_code,
                    404,
                )

        # Alice cannot stop, delete, or stop-all Bob's lab sessions
        for url in ("/apps/stop/", "/apps/delete/"):
            for sid in ("session-bob-run", "session-bob-stop"):
                resp = alice_cli.post(url, {"session": sid})
                self.assertEqual(resp.status_code, 403)
                self.assertEqual(resp.json()["error"],
                                 "Only the session's owner can stop or delete it.")
            self.assertEqual(alice_cli.post(url, {"job": "job-bob-run"}).status_code, 404)
        self.assertEqual(alice_cli.post("/apps/stop-all/", {"what": "sessions"}).status_code, 200)
        self.assertFalse(Action.objects.exists())

        # Alice can launch Bob's stopped lab session without stealing ownership or changing its group
        r_start = alice_cli.post("/apps/start/", {"session": "session-bob-stop", "group": ""})
        self.assertEqual(r_start.status_code, 202)
        self.assertIn("--owner=bob", self.words(r_start))
        self.assertEqual(Session.objects.get(pk="session-bob-stop").group, lab)

        # Choosing a group on a new local start: omitted -> lab, "" -> private, invalid -> 403
        r_def = alice_cli.post("/apps/start/", {})
        self.assertEqual(r_def.status_code, 202)
        act_def = Action.objects.get(pk=r_def.json()["action"])
        self.assertEqual(act_def.group, lab)
        r_priv = alice_cli.post("/apps/start/", {"group": ""})
        self.assertEqual(r_priv.status_code, 202)
        self.assertIsNone(Action.objects.get(pk=r_priv.json()["action"]).group)
        self.assertEqual(alice_cli.post("/apps/start/", {"group": "beta"}).status_code, 403)
        self.assertEqual(alice_cli.post("/apps/start/", {"group": "off"}).status_code, 403)

        # run_action records PendingSessionGroup and apply_status attaches it to the new Session
        self.fake.set(
            "job-start",
            out=json.dumps({"job": "job-261218-190000-NEW1", "status": "starting", "session_id": ""}),
            status=0,
        )
        actions.run_action(act_def.pk)
        self.assertEqual(
            PendingSessionGroup.objects.get(job="job-261218-190000-NEW1").group, lab
        )
        st = canned("status")
        st["jobs"].append({
            **st["jobs"][2], "job": "job-261218-190000-NEW1", "owner": "alice",
            "status": "running", "session_id": "session-261218-190000-EST-NEW1",
        })
        st["sessions"].append({
            **st["sessions"][1], "id": "session-261218-190000-EST-NEW1",
            "status": "running", "job": "job-261218-190000-NEW1",
        })
        apply_status(st, ChangeConfirmer(), baseline=True)
        new_sess = Session.objects.get(pk="session-261218-190000-EST-NEW1")
        self.assertEqual((new_sess.user, new_sess.group), (self.alice, lab))
        self.assertFalse(PendingSessionGroup.objects.filter(job="job-261218-190000-NEW1").exists())

        # Kicking Alice out of lab revokes access to Bob's sessions immediately
        Session.objects.create(id="session-bob-run2", status="running", host="127.0.0.1",
                               port=18019, user=bob, group=lab)
        self.alice.groups.remove(lab)
        self.assertNotIn("session-bob-run2", alice_cli.get("/apps/").content.decode())
        self.assertEqual(alice_cli.post("/apps/start/", {"session": "session-bob-run2"}).status_code, 403)
        self.assertEqual(alice_cli.post("/apps/stop/", {"session": "session-bob-run2"}).status_code, 404)

    def test_stop_all_stops_what_the_card_shows_with_one_rave_job_stop(self):
        # RAVE Sessions: S1 runs under J2; S2 and S3 are stopped
        response = self.client.post("/apps/stop-all/", {"what": "sessions"})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json()["text"], "Stopping 1 session...")
        self.assertEqual(self.words(response), ["job", "stop", f"--by={owner_username()}", J2])
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual((action.kind, action.target), ("stop", "all-sessions"))
        # Background Jobs: J1 (an install) runs; J4 failed. A running install
        # is refused by `rave job stop` itself (it needs --force)
        response = self.client.post("/apps/stop-all/", {"what": "jobs"})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json()["text"], "Stopping 1 job...")
        self.assertEqual(self.words(response), ["job", "stop", f"--by={owner_username()}", J1])
        self.assertNotIn("--force", self.words(response))
        # a session that no job owns runs: the owner stops it by its id, and
        # a queued session job with no session yet is stopped too
        Session.objects.filter(id=S3).update(status="running")
        Job.objects.filter(job=J3).update(status="queued", user=self.owner)
        response = self.client.post("/apps/stop-all/", {"what": "sessions"})
        self.assertEqual(response.json()["text"], "Stopping 3 sessions...")
        self.assertEqual(self.words(response), ["job", "stop", f"--by={owner_username()}", J2, J3])
        stops = [json.loads(row.words) for row in Action.objects.order_by("pk")][-2:]
        self.assertEqual(stops[1], ["session", "stop", S3])
        self.assertEqual(len(self.executor.calls), 4)
        self.assertEqual(self.fake.calls(), [])
        # nothing to stop; a `what` that is neither; GET
        Session.objects.update(status="stopped")
        Job.objects.update(status="done")
        for what, text in (("sessions", "No RAVE session of yours is running."),
                           ("jobs", "No background job of yours is running.")):
            with self.subTest(what=what):
                response = self.client.post("/apps/stop-all/", {"what": what})
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.json(), {"text": text})
        response = self.client.post("/apps/stop-all/", {"what": "everything"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": "Name what to stop: sessions or jobs."})
        self.assertEqual(self.client.get("/apps/stop-all/").status_code, 405)
        self.assertEqual(len(self.executor.calls), 4)

    def test_stop_all_of_a_person_stops_only_their_own_and_never_a_session_no_job_owns(self):
        client = self.remote()
        # alice's S2 is stopped; the owner's S1 and J1 run
        for what in ("sessions", "jobs"):
            with self.subTest(what=what):
                response = client.post("/apps/stop-all/", {"what": what})
                self.assertEqual(response.status_code, 200)
        self.assertFalse(Action.objects.exists())
        # her session runs; a session of hers that no job owns is the owner's
        # to stop, so it is left out
        Session.objects.filter(id=S2).update(status="running")
        Job.objects.filter(job=J3).update(status="running")
        Session.objects.filter(id=S3).update(status="running", user=self.alice)
        response = client.post("/apps/stop-all/", {"what": "sessions"})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json()["text"], "Stopping 1 session...")
        self.assertEqual(self.words(response), ["job", "stop", "--by=alice", J3])
        self.assertEqual(Action.objects.count(), 1)
        # nobody signed in: the login page
        response = Client(REMOTE_ADDR=REMOTE).post("/apps/stop-all/", {"what": "jobs"})
        self.assertEqual(response.status_code, 302)

    def test_stop_all_of_settings_stops_every_job_and_session_of_every_person(self):
        # J1 (an install) and J2 (S1's job) run: one `rave job stop`; a
        # running install is refused by `rave job stop` itself
        response = self.client.post("/admin-tools/jobs/stop-all/")
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json()["text"], "Stopping 2 jobs...")
        self.assertEqual(self.words(response), ["job", "stop", f"--by={owner_username()}", J1, J2])
        self.assertNotIn("--force", self.words(response))
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual((action.kind, action.target), ("stop", "all-running"))
        # alice's session job is queued, and a session of hers that no job
        # owns runs: the owner stops it by its id
        Job.objects.filter(job=J3).update(status="queued")
        Session.objects.filter(id=S3).update(status="running", user=self.alice)
        response = self.client.post("/admin-tools/jobs/stop-all/")
        self.assertEqual(response.json()["text"], "Stopping 3 jobs and 1 session...")
        self.assertEqual(self.words(response),
                         ["job", "stop", f"--by={owner_username()}", J1, J2, J3])
        stops = [json.loads(row.words) for row in Action.objects.order_by("pk")][-2:]
        self.assertEqual(stops[1], ["session", "stop", S3])
        self.assertEqual(len(self.executor.calls), 3)
        self.assertEqual(self.fake.calls(), [])
        # nothing runs; GET; a person who is not the owner
        Session.objects.update(status="stopped")
        Job.objects.update(status="done")
        response = self.client.post("/admin-tools/jobs/stop-all/")
        self.assertEqual((response.status_code, response.json()),
                         (200, {"text": "Nothing is running."}))
        self.assertEqual(self.client.get("/admin-tools/jobs/stop-all/").status_code, 405)
        Job.objects.filter(job=J3).update(status="running")
        response = self.remote().post("/admin-tools/jobs/stop-all/")
        self.assertEqual((response.status_code, response.json()), (403, {"error": ADMIN_ONLY}))
        self.assertEqual(len(self.executor.calls), 3)

    def test_delete_inactive_of_settings_deletes_every_job_and_session_that_ended(self):
        # alice's J3 (of the stopped S2) stopped and J4 failed: one `rave job
        # delete`; S3, which no job owns, is stopped: `rave session delete`.
        # J1 and J2 (S1's job) run, and stay
        response = self.client.post("/admin-tools/jobs/delete-inactive/")
        self.assertEqual(response.status_code, 202)
        self.assertEqual(response.json()["text"], "Deleting 2 jobs and 1 session...")
        self.assertEqual(self.words(response), ["job", "delete", J3, J4])
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual((action.kind, action.target), ("delete", "all-inactive"))
        rows = list(Action.objects.order_by("pk"))
        self.assertEqual([(row.target, json.loads(row.words)) for row in rows[1:]],
                         [(S3, ["session", "delete", S3])])
        self.assertEqual(len(self.executor.calls), 2)
        self.assertEqual(self.fake.calls(), [])
        # a job that says it ended while its session runs stays; so do one
        # that is stopping and a session that no job owns that starts
        Job.objects.filter(job=J2).update(status="done")
        Job.objects.filter(job=J4).update(status="stopping")
        Session.objects.filter(id=S3).update(status="starting")
        response = self.client.post("/admin-tools/jobs/delete-inactive/")
        self.assertEqual(response.json()["text"], "Deleting 1 job...")
        self.assertEqual(self.words(response), ["job", "delete", J3])
        self.assertEqual(len(self.executor.calls), 3)
        # nothing ended; GET; a person who is not the owner
        Job.objects.update(status="running")
        Session.objects.update(status="running")
        response = self.client.post("/admin-tools/jobs/delete-inactive/")
        self.assertEqual((response.status_code, response.json()),
                         (200, {"text": "Nothing has ended."}))
        self.assertEqual(self.client.get("/admin-tools/jobs/delete-inactive/").status_code, 405)
        Job.objects.filter(job=J3).update(status="failed")
        response = self.remote().post("/admin-tools/jobs/delete-inactive/")
        self.assertEqual((response.status_code, response.json()), (403, {"error": ADMIN_ONLY}))
        self.assertEqual(len(self.executor.calls), 3)

    def test_switch_user_signs_in_as_another_and_stays_on_a_failure(self):
        User.objects.create_user("bob", password="secret")
        client = Client()
        # the owner (this Mac) becomes alice with her password
        response = client.post("/switch-user/", {"username": "alice", "password": "pw"})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"text": "Switched to alice."})
        page = client.get("/apps/")
        self.assertEqual(page.wsgi_request.user.username, "alice")
        self.assertContains(page, "</i> alice</button>")
        self.assertContains(page, "Switched to alice.")
        self.assertNotContains(page, 'href="/admin-tools/"')
        # a wrong password, or a name nobody has: she stays alice
        for name in ("bob", "carol"):
            with self.subTest(name=name):
                response = client.post("/switch-user/", {"username": name, "password": "x"})
                self.assertEqual(response.status_code, 400)
                self.assertEqual(client.get("/apps/").wsgi_request.user.username, "alice")
        self.assertEqual(response.json(), {
            "error": "The name or the password is wrong, or the account is not active. "
                     "You are still alice."})
        self.assertEqual(client.get("/apps/").wsgi_request.user.username, "alice")
        # back to the owner on this Mac: no password
        response = client.post("/switch-user/", {"username": owner_username()})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"text": f"Switched to {owner_username()}."})
        page = client.get("/apps/")
        self.assertEqual(page.wsgi_request.user.username, owner_username())
        self.assertTrue(page.wsgi_request.user.is_superuser)
        # the same name; no name
        response = client.post("/switch-user/", {"username": owner_username()})
        self.assertEqual(response.json(), {"text": f"You are {owner_username()} already."})
        response = client.post("/switch-user/", {"username": " "})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": "Type the user name to switch to."})
        self.assertEqual(client.get("/switch-user/").status_code, 405)

    def test_from_another_computer_every_switch_needs_a_password(self):
        bob = User.objects.create_user("bob", password="secret")
        client = self.remote()
        # the owner's account has no password: never from another computer
        for password in ("", "pw"):
            with self.subTest(password=password):
                response = client.post("/switch-user/", {"username": owner_username(),
                                                         "password": password})
                self.assertEqual(response.status_code, 400)
                self.assertEqual(client.get("/apps/").wsgi_request.user.username, "alice")
        # an account that is not active
        User.objects.filter(pk=bob.pk).update(is_active=False)
        response = client.post("/switch-user/", {"username": "bob", "password": "secret"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(client.get("/apps/").wsgi_request.user.username, "alice")
        User.objects.filter(pk=bob.pk).update(is_active=True)
        response = client.post("/switch-user/", {"username": "bob", "password": "secret"})
        self.assertEqual(response.status_code, 200)
        page = client.get("/apps/")
        self.assertEqual(page.wsgi_request.user.username, "bob")
        self.assertFalse(page.wsgi_request.launcher_local)

    def test_new_job_offers_the_types_the_person_may_run(self):
        # alice may add subjects and templates (the items any person may
        # run), for her group's profile, shown as text
        text = self.remote().get("/apps/").content.decode()
        self.assertEqual(re.findall(r'<option value="([a-z_]+)" data-launcher-profile=', text),
                         ["add_template", "add_subject"])
        new_job = re.search(r'<dialog id="launcher_new_job".*?</dialog>', text, re.S).group(0)
        self.assertInHTML(f'<input type="hidden" name="path" value="{LAB}">', new_job)
        self.assertNotIn("<select id=\"launcher_job_profile\"", new_job)
        # a person whose account may run none: New job does not apply, and
        # says why
        GroupPermission.objects.create(group=Group.objects.get(name="lab"),
                                       item="config.subjects", umask=0o777)
        GroupPermission.objects.create(group=Group.objects.get(name="lab"),
                                       item="config.templates", umask=0o777)
        text = self.remote().get("/apps/").content.decode()
        self.assertNotIn('<dialog id="launcher_new_job"', text)
        self.assertInHTML('<button type="button" class="btn btn-sm btn-primary" '
                          'data-launcher-action="new-job" aria-disabled="true" title="Your account '
                          'may not start background jobs. Ask the owner if it should.">'
                          '<i class="fas fa-plus" aria-hidden="true"></i> New job</button>', text)
        # a job from the dialog goes through /configuration/run/
        response = self.client.post("/configuration/run/", {
            "action": "add_subject", "path": LAB, "method": "openneuro",
            "accession": "ds000001", "subjects": "01,02", "tag": ""})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response)[:6], [
            f"--profile={LAB}", "job", "start", "--type=add_subject", "--method=openneuro",
            "ds000001"])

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

    def test_restart_asks_for_exit_status_75(self):
        with mock.patch("launcher.lifecycle.request_exit") as request_exit:
            response = self.remote().post("/admin-tools/restart/")
            self.assertEqual(response.status_code, 403)
            self.assertEqual(response.json(), {"error": "Only the owner restarts the launcher."})
            request_exit.assert_not_called()
            self.assertEqual(self.client.get("/admin-tools/restart/").status_code, 405)
            response = self.client.post("/admin-tools/restart/")
            self.assertEqual(response.status_code, 202)
            self.assertEqual(response.json(), {
                "text": "The launcher restarts; this page reconnects in a few seconds."})
            request_exit.assert_called_once_with(75)
        self.assertEqual(self.client.post("/configuration/restart/").status_code, 404)

    def test_open_folder_opens_it_only_for_the_owner_on_this_computer(self):
        folder = self.home / "RAVE sessions" / S1
        folder.mkdir(parents=True)
        Session.objects.filter(id=S1).update(path=str(folder))
        Session.objects.filter(id=S2).update(path=str(folder))
        root = User.objects.create_superuser("root", password="pw")
        with mock.patch("launcher.views.open_folder", return_value=None) as opened:
            response = self.client.post("/apps/reveal/", {"session": S1})
            self.assertEqual(response.status_code, 202)
            self.assertEqual(response.json(), {"text": f"Opened {folder}."})
            opened.assert_called_once_with(str(folder))
            # not on this computer: a person, or a superuser signed in from
            # elsewhere, whatever the headers say
            for client in (self.remote(), self.remote(root)):
                response = client.post("/apps/reveal/", {"session": S2},
                                       HTTP_HOST="127.0.0.1", HTTP_X_FORWARDED_FOR="127.0.0.1",
                                       HTTP_X_REAL_IP="127.0.0.1", HTTP_FORWARDED="for=127.0.0.1")
                self.assertEqual(response.status_code, 403)
                self.assertEqual(response.json(), {"error": "Open folder works only on this computer."})
            # a session that is not there, or has no folder
            response = self.client.post("/apps/reveal/", {"session": "session-x"})
            self.assertEqual(response.status_code, 404)
            self.assertEqual(response.json(), {"error": "No session session-x."})
            response = self.client.post("/apps/reveal/", {"session": S3})
            self.assertEqual(response.status_code, 404)
            self.assertEqual(opened.call_count, 1)
        # no file browser can open it (Linux without a desktop): where it is
        with mock.patch("launcher.views.open_folder", return_value=str(folder)):
            response = self.client.post("/apps/reveal/", {"session": S1})
        self.assertEqual((response.status_code, response.json()), (200, {
            "text": f"No file browser can open folders here. The folder of {S1} is {folder}."}))

    def test_pages_load_nothing_from_outside_the_launcher(self):
        Session.objects.all().delete()
        Job.objects.all().delete()
        response = self.client.get("/apps/")
        self.assertContains(response, "No sessions yet. New session makes one and starts it.")
        for url, client in (("/apps/", self.client), ("/configuration/", self.client),
                            ("/admin-tools/", self.client),
                            ("/accounts/login/", Client(REMOTE_ADDR=REMOTE))):
            with self.subTest(url=url):
                response = client.get(url)
                self.assertEqual(response.status_code, 200)
                text = response.content.decode()
                # Strip random CSRF token values so a token containing "cdn" does not false-positive
                without_csrf = re.sub(
                    r'(<meta name="csrf-token" content=")[^"]+(")',
                    r"\1\2",
                    re.sub(r'(name="csrfmiddlewaretoken" value=")[^"]+(")', r"\1\2", text),
                )
                self.assertNotIn('src="http', without_csrf)
                self.assertNotIn('href="http', without_csrf)
                self.assertNotRegex(without_csrf, r'(?i)\b(?:src|href)\s*=\s*["\']?//')
                self.assertNotIn("cdn", without_csrf.lower())
                if url != "/accounts/login/":
                    for css in ("bootstrap/bootstrap.min.css", "fontawesome/css/all.min.css",
                                "shidashi/shidashi/css/shidashi.css", "launcher/launcher.css"):
                        self.assertIn(f'<link rel="stylesheet" href="/static/{css}">', text)
                    # the icon is the launcher's own, wherever it sits under /static/
                    self.assertRegex(text, r'<link rel="icon" href="/static/[^"]+">')
                    self.assertIn('<script src="/static/launcher/launcher.js" defer></script>',
                                  text)

    def test_apps_and_session_auth_use_https_proxy_when_https_is_available(self):
        from launcher.frontend import set_frontend

        class ActiveFront:
            def __init__(self, base):
                self.base = base

            def https_url(self, path="/"):
                return self.base + path

            def state(self):
                return {"running": True, "url": self.base + "/", "error": "", "note": ""}

        self.addCleanup(set_frontend, None)
        set_frontend(ActiveFront("https://abc.local.dipterix.org"))
        # S1 is running on 127.0.0.1/0.0.0.0; make S3 running on a LAN-only IP (not loopback-reachable)
        Session.objects.filter(id=S1).update(host="0.0.0.0", port=18001, status="running",
                                             url="http://127.0.0.1:18001/")
        Session.objects.filter(id=S2).update(host="127.0.0.1", port=18002, status="running",
                                             url="http://127.0.0.1:18002/", user=self.alice)
        Session.objects.filter(id=S3).update(host="192.168.1.20", port=18003, status="running",
                                             url="http://192.168.1.20:18003/")
        page = self.client.get("/apps/").content.decode()
        self.assertIn(f"https://abc.local.dipterix.org/s/{S1}/", page)
        self.assertIn(f'data-launcher-url="https://abc.local.dipterix.org/s/{S1}/"', page)
        self.assertIn("HTTPS via launcher", page)
        self.assertNotIn('id="launcher_start_host"', page)
        # LAN-only running session warns to restart for HTTPS instead of broken proxy link
        self.assertIn("Restart for HTTPS", page)
        self.assertIn(f'href="http://192.168.1.20:18003/"', page)
        # Starting a session while HTTPS is active pins host to 127.0.0.1 and omits --open
        resp = self.client.post("/apps/start/", {"profile": LAB, "host": "0.0.0.0", "port": ""})
        self.assertEqual(resp.status_code, 202)
        words = self.words(resp)
        self.assertIn("--host=127.0.0.1", words)
        self.assertNotIn("--open", words)
        # Toast loopback URL is rewritten to the HTTPS proxy URL
        t = Toast.objects.create(level="success", user=self.owner, job=J2,
                                 text=f"{S1} runs at http://127.0.0.1:18001/.")
        data = self.client.get("/state/", {"after": t.pk - 1}).json()
        self.assertEqual(data["toasts"][0]["text"],
                         f"{S1} runs at https://abc.local.dipterix.org/s/{S1}/.")
        # /_session-auth/ rejects plain HTTP
        self.assertEqual(self.client.get(f"/_session-auth/{S1}/").status_code, 404)
        # Owner over HTTPS (on loopback) gets upstream for S1 (0.0.0.0 -> 127.0.0.1), not LAN-only S3
        with override_settings(ALLOWED_HOSTS=["abc.local.dipterix.org", "testserver", "127.0.0.1"]):
            ok = self.client.get(f"/_session-auth/{S1}/", secure=True,
                                 HTTP_HOST="abc.local.dipterix.org")
            self.assertEqual(ok.status_code, 200)
            self.assertEqual(ok["X-Rave-Upstream"], "127.0.0.1:18001")
            lan = self.client.get(f"/_session-auth/{S3}/", secure=True,
                                  HTTP_HOST="abc.local.dipterix.org")
            self.assertEqual(lan.status_code, 404)
            # Remote alice sees her own S2 (127.0.0.1 -> 127.0.0.1) but not owner's S1
            alice = self.remote()
            a_ok = alice.get(f"/_session-auth/{S2}/", secure=True,
                             HTTP_HOST="abc.local.dipterix.org")
            self.assertEqual((a_ok.status_code, a_ok["X-Rave-Upstream"]), (200, "127.0.0.1:18002"))
            self.assertEqual(alice.get(f"/_session-auth/{S1}/", secure=True,
                                       HTTP_HOST="abc.local.dipterix.org").status_code, 404)
            # Anonymous navigation redirects to login with ?next=/s/<id>/; non-navigation gets 401
            anon = Client(REMOTE_ADDR=REMOTE)
            redir = anon.get(f"/_session-auth/{S2}/", secure=True,
                             HTTP_HOST="abc.local.dipterix.org",
                             HTTP_SEC_FETCH_MODE="navigate",
                             HTTP_X_FORWARDED_URI=f"/s/{S2}/?module=import_signals")
            self.assertEqual(redir.status_code, 302)
            self.assertEqual(
                redir["Location"],
                f"/accounts/login/?next=/s/{S2}/%3Fmodule%3Dimport_signals",
            )
            self.assertEqual(anon.get(f"/_session-auth/{S2}/", secure=True,
                                      HTTP_HOST="abc.local.dipterix.org").status_code, 401)
