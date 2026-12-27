"""Tests of the Comments page with a remote server chosen (launcher/
remote_comment_views.py), of the client's comment requests (launcher/
remote_client.py) and of the waits for a server (kinds remote_report and
remote_reproduce, launcher/actions.py).

dave, a person on this launcher in no group, saved the server "lab" under
Tools > Remote Server with alice's token. The server is this same launcher:
the client's requests (urlopen()) go to its REST API through Django's test
client (RoundTrip), so both sides run, and the comments dave sees on "lab"
are those alice sees: C1 and C2 of test_comments.PageCase.
"""
import http.client
import io
import json
import re
import urllib.error
import urllib.parse
import zipfile
from unittest import mock

from django.contrib.auth import get_user_model
from django.test import Client

from launcher import actions, comments
from launcher.actions import ActionRunner, action_toast, new_action, run_action
from launcher.models import Action, Comment, CommentArchive, Session, Toast, UserSettings
from launcher.rave import RaveCommand
from launcher.remote_client import RemoteClient, RemoteError
from launcher.tests.fakes import TINY_PNG, make_comment, page_messages
from launcher.tests.test_comment_api import ApiCase
from launcher.tests.test_comments import C1, C2, DEFAULT, LAB, REMOTE, S_ALICE
from launcher.tests.test_views import RecordingExecutor
from launcher.tokens import UserRemoteStore

User = get_user_model()

SERVER_URL = "https://lab.example.org"
# where the client launcher's requests come from, as the server sees them
CLIENT_ADDR = "198.51.100.9"
JOB = "job-261225-090000-ABCD"


def headers(*pairs, **fields):
    """The headers of an answer: (name, value) pairs, or names with _ for -."""
    message = http.client.HTTPMessage()
    for name, value in list(pairs) + [(key.replace("_", "-"), value)
                                      for key, value in fields.items()]:
        message[name] = value
    return message


class Answer(io.BytesIO):
    """An open response of urlopen(): the body, `status`, `headers`."""

    def __init__(self, body, status=200, header=None):
        super().__init__(body)
        self.status = status
        self.headers = header or headers()


class RoundTrip:
    """urlopen() of launcher/remote_client.py answered by this launcher's
    REST API (the test client): what it was asked is in `asked`."""

    def __init__(self):
        self.asked = []

    def __call__(self, req, timeout=None):
        parts = urllib.parse.urlsplit(req.full_url)
        assert f"{parts.scheme}://{parts.netloc}" == SERVER_URL, req.full_url
        path = parts.path + ("?" + parts.query if parts.query else "")
        self.asked.append((req.get_method(), path, timeout, req.get_header("Authorization")))
        client = Client(REMOTE_ADDR=CLIENT_ADDR)
        response = client.generic(req.get_method(), path, req.data or b"",
                                  content_type=req.get_header("Content-type") or "",
                                  HTTP_AUTHORIZATION=req.get_header("Authorization") or "")
        body = (b"".join(response.streaming_content) if response.streaming
                else response.content)
        sent = headers(*response.items())
        if response.status_code >= 400:
            raise urllib.error.HTTPError(req.full_url, response.status_code, "refused", sent,
                                         io.BytesIO(body))
        return Answer(body, response.status_code, sent)


class RemoteCommentsCase(ApiCase):
    def setUp(self):
        super().setUp()
        self.dave = User.objects.create_user("dave", password="pw")
        UserRemoteStore(self.data, "dave").save_remote(
            "lab", SERVER_URL, "", self.raw["alice"])
        self.trip = RoundTrip()
        self.enterContext(mock.patch("launcher.remote_client.urllib.request.urlopen",
                                     self.trip))
        self.browser = self.remote(self.dave)

    def remote_table(self, **query):
        return self.browser.get("/comments/remote/lab/table/", query)

    def submitted(self):
        """The Actions given to the runner, in order."""
        return [Action.objects.get(pk=args[0]) for _, args in self.executor.calls]


class PageTests(RemoteCommentsCase):
    def test_the_server_menu_offers_this_mac_and_the_saved_servers(self):
        text = self.browser.get("/comments/").content.decode()
        self.assertIn("data-launcher-comments-server", text)
        self.assertRegex(text, r'<option value="" selected>This computer</option>')
        self.assertIn('<option value="lab">lab</option>', text)
        # alice saved no server: no menu
        self.assertNotIn("data-launcher-comments-server",
                         self.remote(self.alice).get("/comments/").content.decode())

    def test_a_server_in_the_address_opens_the_page_on_its_comments(self):
        text = self.browser.get("/comments/", {"server": "lab"}).content.decode()
        self.assertIn('<option value="lab" selected>lab</option>', text)
        self.assertIn("Reading the comments of lab...", text)
        # the page reads them itself: no request to the server yet
        self.assertEqual(self.trip.asked, [])
        # a server dave did not save: this Mac's comments
        text = self.browser.get("/comments/", {"server": "nothing"}).content.decode()
        self.assertRegex(text, r'<option value="" selected>This computer</option>')
        self.assertIn("No comments yet.", text)


class TableTests(RemoteCommentsCase):
    def test_the_table_is_what_the_tokens_account_sees_on_the_server(self):
        # dave sees no comment of this Mac
        self.assertEqual(self.shown(self.table(self.browser)), [])
        response = self.remote_table()
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(self.shown(response), [C1, C2])
        self.assertEqual((data["count"], data["page"]), (2, 1))
        self.assertEqual(data["tags"], ["check", "hot"])
        self.assertEqual([item["label"] for item in data["subjects"]], ["DemoSubject", "Other"])
        self.assertRegex(data["updated"], r"^\d\d:\d\d:\d\d$|^\d{4}-")
        self.assertEqual(data["last_report"], "")
        self.assertIn("2 comments, 25 per page", data["html"])
        method, path, timeout, token = self.trip.asked[-1]
        self.assertEqual((method, path, token), ("GET", "/api/v1/comments/",
                                                 f"Bearer {self.raw['alice']}"))
        self.assertEqual(timeout, 15.0)

    def test_the_filters_and_the_page_go_to_the_server(self):
        response = self.remote_table(tag=["hot", "check"], page="1", csrfmiddlewaretoken="x")
        self.assertEqual(self.shown(response), [C1])
        self.assertEqual(self.trip.asked[-1][1], "/api/v1/comments/?tag=hot&tag=check&page=1")
        self.assertIn("No comment matches these filters.",
                      self.remote_table(subject_code="Nobody").json()["html"])
        refused = self.remote_table(**{"from": "yesterday"})
        self.assertEqual(refused.status_code, 400)
        self.assertEqual(refused.json()["error"], "lab: A date must be a day, as 2026-12-22.")

    def test_more_pages_are_numbered_as_the_server_numbers_them(self):
        for number in range(30):
            make_comment(self.launcher, ident=f"comment-261201T10{number:02d}00-zz{number:02d}",
                         created=f"2026-12-01T10:{number:02d}:00-05:00")
        comments.scan()
        data = self.remote_table(page="2").json()
        self.assertEqual((data["count"], data["page"]), (32, 2))
        self.assertEqual(len(self.shown(self.remote_table(page="2"))), 7)
        self.assertIn('data-launcher-comments-goto="1"', data["html"])
        self.assertIn('aria-current="page">2<', data["html"])

    def test_update_makes_the_server_look_now(self):
        response = self.browser.post("/comments/remote/lab/update/")
        self.assertEqual(response.json()["text"], "The comments are up to date.")
        self.assertEqual(self.shown(response), [C1, C2])
        self.assertEqual([item[:2] for item in self.trip.asked],
                         [("POST", "/api/v1/comments/update/"), ("GET", "/api/v1/comments/")])
        self.assertEqual(self.trip.asked[0][2], 330.0)


class NoteTests(RemoteCommentsCase):
    def note(self, response):
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual((data["count"], data["tags"], data["subjects"]), (0, [], []))
        found = re.search(r"data-launcher-comments-note>(.*?)</p>", data["html"])
        return found.group(1) if found else ""

    def test_a_server_without_the_comments_api(self):
        def older(req, timeout=None):
            raise urllib.error.HTTPError(req.full_url, 404, "Not Found", headers(),
                                         io.BytesIO(b"<h1>Not Found</h1>"))
        with mock.patch("launcher.remote_client.urllib.request.urlopen", older):
            self.assertEqual(self.note(self.remote_table()),
                             "lab does not offer its comments yet: its RAVE launcher needs "
                             "an update.")

    def test_a_server_that_cannot_be_reached(self):
        def down(req, timeout=None):
            raise urllib.error.URLError("Connection refused")
        with mock.patch("launcher.remote_client.urllib.request.urlopen", down):
            self.assertEqual(self.note(self.remote_table()),
                             "lab: Could not reach remote server: Connection refused")
            self.assertEqual(self.note(self.browser.post("/comments/remote/lab/update/")),
                             "lab: Could not reach remote server: Connection refused")

    def test_a_token_the_server_refuses(self):
        from launcher.models import ApiToken
        ApiToken.objects.filter(user=self.alice).update(revoked=True)
        self.assertRegex(self.note(self.remote_table()), r"^lab: .+")

    def test_a_server_the_person_did_not_save(self):
        self.assertEqual(self.note(self.browser.get("/comments/remote/nothing/table/")),
                         "nothing: No remote server &#x27;nothing&#x27;.")
        # another person's server is not theirs
        self.assertEqual(self.note(self.remote(self.carol).get("/comments/remote/lab/table/")),
                         "lab: No remote server &#x27;lab&#x27;.")


class PanelTests(RemoteCommentsCase):
    def test_the_panel_of_a_servers_comment(self):
        pk = self.pk(C1)
        response = self.browser.get(f"/comments/remote/lab/{pk}/")
        self.assertEqual(response.status_code, 200, response.content)
        data = response.json()
        self.assertEqual(data["id"], pk)
        html = data["html"]
        self.assertIn("This electrode (ch14) looks hot!", html)
        self.assertIn(f'src="/comments/remote/lab/{pk}/file/screenshot.png"', html)
        self.assertIn(f'src="/comments/remote/lab/{pk}/file/figures/'
                      'figure-01-power_explorer-brain_viewer.png"', html)
        self.assertIn("Start a new RAVE session of yours on lab", html)
        # alice may edit it there (her session): its form is in the panel
        self.assertIn('data-launcher-comment-form="edit"', html)
        self.assertIn("<td>electrode_text</td><td>13-16, 24</td>", html)
        self.assertIn("subject_code: DemoSubject", html)
        self.assertIn("1 figure, 1 table", html)
        missing = self.browser.get("/comments/remote/lab/999999/")
        self.assertEqual((missing.status_code, missing.json()["error"]),
                         (404, "lab: There is no such comment."))

    def test_the_images_pass_through(self):
        pk = self.pk(C1)
        response = self.browser.get(f"/comments/remote/lab/{pk}/file/screenshot.png")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "image/png")
        self.assertEqual(response["X-Content-Type-Options"], "nosniff")
        self.assertEqual(b"".join(response.streaming_content), TINY_PNG)
        self.assertNotIn("Content-Disposition", response)
        figure = self.browser.get(f"/comments/remote/lab/{pk}/file/figures/"
                                  "figure-01-power_explorer-brain_viewer.png")
        self.assertEqual(b"".join(figure.streaming_content), TINY_PNG)
        self.assertEqual(self.trip.asked[-1][1], f"/api/v1/comments/{pk}/file/figures/"
                                                 "figure-01-power_explorer-brain_viewer.png")
        missing = self.browser.get(f"/comments/remote/lab/{pk}/file/context.md")
        self.assertEqual((missing.status_code, missing.json()["error"]),
                         (404, "lab: This comment has no such image."))

    def test_an_answer_that_is_not_an_image_is_not_passed_on(self):
        def page(req, timeout=None):
            return Answer(b"<script>alert(1)</script>", 200, headers(Content_Type="text/html"))
        with mock.patch("launcher.remote_client.urllib.request.urlopen", page):
            response = self.browser.get(f"/comments/remote/lab/{self.pk(C1)}/file/screenshot.png")
        self.assertEqual((response.status_code, response.json()["error"]),
                         (502, "lab: Its answer is not an image."))

    def test_edit_and_reply_are_made_on_the_server_as_the_tokens_account(self):
        pk = self.pk(C1)
        response = self.browser.post(f"/comments/remote/lab/{pk}/edit/",
                                     {"comment": "Not hot", "tags": "cold, warm"})
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["text"], "Saved the comment.")
        self.assertEqual(self.input_of("comment-edit"),
                         {"comment": "Not hot", "tags": ["cold", "warm"]})
        self.assertIn('data-launcher-comment-id="%d"' % pk, response.json()["html"])
        self.assertEqual(self.trip.asked[-1][2], 60.0)
        response = self.browser.post(f"/comments/remote/lab/{pk}/reply/", {"text": "Seen"})
        self.assertEqual(response.json()["text"], "Added the reply.")
        self.assertEqual(self.input_of("comment-reply"), {"author": "alice", "text": "Seen"})
        empty = self.browser.post(f"/comments/remote/lab/{pk}/reply/", {"text": " "})
        self.assertEqual((empty.status_code, empty.json()["error"]),
                         (400, "lab: The reply is empty: type some text first."))

    def test_carols_token_may_not_edit_alices_comment(self):
        UserRemoteStore(self.data, "dave").save_remote("lab", SERVER_URL, "", self.raw["carol"])
        refused = self.browser.post(f"/comments/remote/lab/{self.pk(C1)}/edit/",
                                    {"comment": "mine"})
        self.assertEqual(refused.status_code, 403)
        self.assertTrue(refused.json()["error"].startswith("lab: Only the owner of the session"))
        self.assertNotIn('data-launcher-comment-form="edit"',
                         self.browser.get(f"/comments/remote/lab/{self.pk(C1)}/").json()["html"])


class BulkTests(RemoteCommentsCase):
    def test_archive_marks_are_the_tokens_accounts_on_the_server(self):
        response = self.browser.post("/comments/remote/lab/archive/",
                                     {"ids": str(self.pk(C1)), "archive": "1"})
        self.assertEqual(response.json(), {"text": "Archived 1 comment.", "count": 1})
        self.assertEqual(list(CommentArchive.objects.values_list("user__username", flat=True)),
                         ["alice"])
        self.assertEqual(self.shown(self.remote_table()), [C2])
        # all=1 with the filters
        response = self.browser.post("/comments/remote/lab/archive/",
                                     {"all": "1", "archived": "1", "tag": "hot",
                                      "archive": "0"})
        self.assertEqual(response.json(), {"text": "Unarchived 1 comment.", "count": 1})

    def test_export_passes_the_servers_zip_on_as_a_download(self):
        response = self.browser.get("/comments/remote/lab/export/", {"ids": str(self.pk(C1))})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "application/zip")
        self.assertRegex(response["Content-Disposition"],
                         r'^attachment; filename="rave-comments-\d{8}-\d{6}\.zip"$')
        with zipfile.ZipFile(io.BytesIO(b"".join(response.streaming_content))) as archive:
            self.assertIn(f"{S_ALICE}/{C1}/meta.json", archive.namelist())
        self.assertEqual(self.trip.asked[-1][2], 1800.0)

    def test_an_export_the_server_refuses_goes_back_to_its_comments(self):
        response = self.browser.get("/comments/remote/lab/export/", {"ids": ""})
        self.assertRedirects(response, "/comments/?server=lab", fetch_redirect_response=False)
        page = self.browser.get(response["Location"])
        self.assertEqual([item["text"] for item in page_messages(page)],
                         ["lab: Tick the comments first."])

    def test_a_report_on_the_server_and_its_wait(self):
        response = self.browser.post("/comments/remote/lab/report/",
                                     {"ids": str(self.pk(C1)), "format": "html"})
        self.assertEqual(response.status_code, 202, response.content)
        data = response.json()
        server_report = Action.objects.get(kind="comment_report")
        self.assertEqual(server_report.user, self.alice)
        mine = Action.objects.get(pk=data["action"])
        self.assertEqual((mine.user, mine.kind, mine.target), (self.dave, "remote_report", "lab"))
        self.assertEqual(json.loads(mine.words), ["lab", str(server_report.pk), "html", "1"])
        self.assertEqual(data["text"], "Making a report of 1 comment on lab...")
        self.assertEqual(data["url"], f"/comments/remote/lab/report/{server_report.pk}/")
        self.assertEqual([action.kind for action in self.submitted()],
                         ["comment_report", "remote_report"])
        # the server makes it
        folder = comments.report_dir(server_report.pk)
        self.fake.set("comment-report", out=json.dumps({"html": str(folder / "report.html"),
                                                        "comments": 1}))
        run_action(server_report.pk, rave=RaveCommand(self.fake.path))
        (folder / "report.html").write_text("<html>the report</html>")
        # this launcher's wait: ready at once
        with mock.patch.object(actions, "_sleep") as pause:
            run_action(mine.pk)
        pause.assert_not_called()
        mine.refresh_from_db()
        self.assertEqual(mine.status, "done", mine.output)
        toast = Toast.objects.get(action=mine)
        self.assertEqual((toast.level, toast.text, toast.job, toast.user),
                         ("success", "The report of 1 comment on lab is ready.", "", self.dave))
        made = self.browser.get(data["url"])
        self.assertEqual(made["Content-Type"], "text/html")
        self.assertRegex(made["Content-Disposition"],
                         r'^attachment; filename="rave-comments-report-\d{8}-\d{6}\.html"$')
        self.assertEqual(b"".join(made.streaming_content), b"<html>the report</html>")
        # the table offers it again
        self.assertEqual(self.remote_table().json()["last_report"], data["url"])

    def test_a_report_the_server_no_longer_keeps(self):
        response = self.browser.get("/comments/remote/lab/report/999/")
        self.assertRedirects(response, "/comments/?server=lab", fetch_redirect_response=False)
        page = self.browser.get(response["Location"])
        self.assertEqual([item["text"] for item in page_messages(page)],
                         ["lab: That report is no longer kept. Make it again."])
        asked = len(self.trip.asked)
        refused = self.browser.post("/comments/remote/lab/report/",
                                    {"ids": str(self.pk(C1)), "format": "pdf"})
        self.assertEqual(refused.status_code, 400)
        # refused here: the server was not asked
        self.assertEqual(len(self.trip.asked), asked)

    def test_reproduce_starts_on_the_server_and_waits_here(self):
        with mock.patch("launcher.remote_comment_views.get_remote_cache") as cache:
            response = self.browser.post(f"/comments/remote/lab/{self.pk(C1)}/reproduce/")
        self.assertEqual(response.status_code, 202, response.content)
        data = response.json()
        self.assertEqual(data["text"], f"Starting a RAVE session on lab with the settings of "
                                       f"{C1} (profile: lab (Application))...")
        self.assertEqual(data["module"], "power_explorer")
        cache.return_value.invalidate.assert_called_once_with("dave", "lab")
        # the server started it, as alice, from the client launcher's address
        start = self.fake.calls()[-1]
        self.assertIn("--owner=alice", start)
        self.assertIn(f"--client={CLIENT_ADDR}", start)
        mine = Action.objects.get(pk=data["action"])
        self.assertEqual((mine.kind, mine.target), ("remote_reproduce", "job-261216-170000-FFFF"))
        self.assertEqual(json.loads(mine.words), ["lab", "job-261216-170000-FFFF", C1])
        self.assertEqual(self.trip.asked[-1][2], 120.0)


    def test_a_reproduce_the_server_asks_a_profile_for(self):
        # on the server alice may use her own default and her group's, and
        # the comment names no profile
        Comment.objects.filter(session_id=S_ALICE).update(profile="")
        Session.objects.filter(id=S_ALICE).update(profile="")
        UserSettings.objects.create(user=self.alice, default_profile=DEFAULT)
        url = f"/comments/remote/lab/{self.pk(C1)}/reproduce/"
        response = self.browser.post(url)
        self.assertEqual(response.status_code, 409)
        self.assertEqual(response.json(), {
            "error": f"lab: The profile {C1} was made with is not known. Choose the profile "
                     "for the new session: default, lab.",
            "choices": [
                {"name": "default", "label": "default (Application)", "default": True},
                {"name": "lab", "label": "lab (Application)", "default": False}]})
        self.assertEqual(Action.objects.count(), 0)
        # the choice goes on to the server
        with mock.patch("launcher.remote_comment_views.get_remote_cache"):
            response = self.browser.post(url, {"profile": "lab"})
        self.assertEqual(response.status_code, 202, response.content)
        self.assertEqual(response.json()["text"], f"Starting a RAVE session on lab with the "
                                                  f"settings of {C1} (profile: lab (Application))...")
        self.assertEqual(self.fake.calls()[-1][0], f"--profile={LAB}")
        # any other refusal of the server stays an error
        response = self.browser.post(url, {"profile": "nope"})
        self.assertEqual(response.status_code, 403)
        self.assertEqual(response.json(), {"error": "lab: Profile 'nope' is not available for alice."})


class FakeServer:
    """A RemoteClient's comment_report_status() and job_show(): the answers
    in turn (an exception is raised), and what was asked."""

    def __init__(self, *answers):
        self.answers = list(answers)
        self.asked = []

    def _next(self, *asked):
        self.asked.append(asked)
        answer = self.answers.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return answer

    def comment_report_status(self, ident):
        return self._next("report", ident)

    def job_show(self, ident, timeout=0.0):
        return self._next("job", ident, timeout)


class Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


class WaitTests(RemoteCommentsCase):
    def wait(self, kind, target, words, server):
        action = new_action(self.dave, kind, target, words)
        clock = Clock()
        with mock.patch.object(actions, "client_for_user_remote",
                               return_value=({}, server)) as found, \
                mock.patch.object(actions, "_clock", clock), \
                mock.patch.object(actions, "_sleep", clock.sleep):
            run_action(action.pk)
        found.assert_called_once_with(self.dave, "lab")
        action.refresh_from_db()
        return action, Toast.objects.get(action=action), clock

    def test_a_report_is_asked_for_until_it_is_ready(self):
        server = FakeServer({"status": "queued"}, RemoteError("Could not reach remote server"),
                            {"status": "running"},
                            {"status": "done", "ready": True, "text": "ready"})
        action, toast, clock = self.wait("remote_report", "lab", ["lab", "17", "zip", "3"], server)
        self.assertEqual((action.status, action.output), ("done", "ready"))
        self.assertEqual(toast.text, "The report of 3 comments on lab is ready.")
        self.assertEqual(server.asked, [("report", "17")] * 4)
        self.assertEqual(clock.now, 1015.0)

    def test_a_report_that_failed_or_is_gone_or_takes_too_long(self):
        server = FakeServer({"status": "failed", "text": "pandoc is missing"})
        action, toast, _ = self.wait("remote_report", "lab", ["lab", "17", "html", "1"], server)
        self.assertEqual((action.status, toast.level, toast.text),
                         ("failed", "danger", "lab: pandoc is missing"))
        server = FakeServer({"status": "done", "ready": False,
                             "text": "That report is no longer kept. Make it again."})
        action, toast, _ = self.wait("remote_report", "lab", ["lab", "17", "html", "1"], server)
        self.assertEqual(toast.text, "lab: That report is no longer kept. Make it again.")
        server = FakeServer(RemoteError("There is no such report.", 404))
        action, toast, _ = self.wait("remote_report", "lab", ["lab", "17", "html", "1"], server)
        self.assertEqual(toast.text, "lab: There is no such report.")
        server = FakeServer(*[{"status": "running"}] * (int(actions.REPORT_WAIT
                                                            / actions.REPORT_EVERY) + 1))
        action, toast, clock = self.wait("remote_report", "lab", ["lab", "17", "html", "1"],
                                         server)
        self.assertEqual(toast.text, "lab: The report is not ready after 2 hours.")
        self.assertEqual(clock.now, 1000.0 + actions.REPORT_WAIT)

    def test_a_reproduce_waits_until_the_session_runs(self):
        running = {"job": JOB, "status": "running", "session_id": "session-261225-090000-EST-WXYZ",
                   "url": "https://lab.example.org/rave/session-261225-090000-EST-WXYZ/"}
        server = FakeServer({"job": JOB, "status": "starting"},
                            RemoteError("Could not reach remote server"), running)
        action, toast, clock = self.wait("remote_reproduce", JOB, ["lab", JOB, C1], server)
        self.assertEqual(action.status, "done", action.output)
        self.assertEqual(json.loads(action.output), running)
        self.assertEqual((toast.level, toast.job), ("success", JOB))
        self.assertEqual(toast.text, "session-261225-090000-EST-WXYZ runs on lab at "
                                     "https://lab.example.org/rave/session-261225-090000-EST-WXYZ/.")
        self.assertEqual([item[2] for item in server.asked], [30.0, 30.0, 30.0])

    def test_a_reproduce_whose_session_did_not_start(self):
        server = FakeServer({"job": JOB, "status": "failed", "error": "port in use"})
        action, toast, _ = self.wait("remote_reproduce", JOB, ["lab", JOB, C1], server)
        self.assertEqual((action.status, toast.level, toast.job), ("failed", "danger", JOB))
        self.assertEqual(toast.text, "lab: The session did not start (failed): port in use")
        # still starting after the wait: Apps shows it later
        server = FakeServer(*[{"job": JOB, "status": "starting"}] * 1000)
        action, toast, clock = self.wait("remote_reproduce", JOB, ["lab", JOB, C1], server)
        self.assertEqual((action.status, toast.level), ("done", "info"))
        self.assertEqual(toast.text, f"The new session on lab ({JOB}) has not started yet: Apps "
                                     "shows it once it runs.")
        self.assertGreaterEqual(clock.now, 1000.0 + actions.SESSION_WAIT)

    def test_a_server_the_person_no_longer_saved(self):
        action = new_action(self.dave, "remote_report", "gone", ["gone", "17", "html", "1"])
        run_action(action.pk)
        action.refresh_from_db()
        self.assertEqual((action.status, action.output),
                         ("failed", "gone: No remote server 'gone'."))
        self.assertEqual(action_toast(action), ("danger", "gone: No remote server 'gone'."))

    def test_the_waits_have_workers_of_their_own(self):
        work, report, remote = RecordingExecutor(), RecordingExecutor(), RecordingExecutor()
        runner = ActionRunner(executor=work, report_executor=report, remote_executor=remote,
                              on_done=lambda action: None)
        for kind in ("start", "comment_report", "remote_report", "remote_reproduce"):
            runner.submit(new_action(self.dave, kind, "", []))
        self.assertEqual((len(work.calls), len(report.calls), len(remote.calls)), (1, 1, 2))
        # one executor given (the tests'): everything in it
        only = RecordingExecutor()
        runner = ActionRunner(executor=only, on_done=lambda action: None)
        runner.submit(new_action(self.dave, "remote_report", "", []))
        self.assertEqual(len(only.calls), 1)


class ClientTests(RemoteCommentsCase):
    def test_a_post_sends_repeated_names_as_a_list(self):
        client = RemoteClient(SERVER_URL, self.raw["alice"])
        answer = client.comments_archive([("tag", "hot"), ("tag", "check"), ("all", "1"),
                                          ("archived", "1"), ("archive", "1")])
        self.assertEqual(answer, {"text": "Archived 1 comment.", "count": 1})
        self.assertEqual(self.trip.asked[-1][:2], ("POST", "/api/v1/comments/archive/"))

    def test_an_answer_cut_off_is_a_remote_error(self):
        class Cut(Answer):
            def read(self, *args):
                raise http.client.IncompleteRead(b"")
        with mock.patch("launcher.remote_client.urllib.request.urlopen",
                        lambda req, timeout=None: Cut(b"")):
            with self.assertRaises(RemoteError) as caught:
                RemoteClient(SERVER_URL, "token").comments()
        self.assertTrue(caught.exception.message.startswith("Could not reach remote server"))
