"""Tests of the comments over the REST API (launcher/comment_api.py): what a
Bearer token's account sees and may do, by the Comments page's own rules.

The comments are those of test_comments.PageCase (C1 and C2 of alice's
session in group lab, C3 of the owner's, C4 of bob's, V1 of vanilla RAVE).
Each person has a token; the requests come from another computer
(203.0.113.7), as a remote launcher's or `rave remote`'s do.
"""
import io
import json
import zipfile

from django.test import Client

from launcher import comments
from launcher.actions import run_action
from launcher.auth import owner_username
from launcher.models import (
    ApiToken, Comment, CommentArchive, PendingSessionGroup, Session, UserSettings,
)
from launcher.rave import RaveCommand
from launcher.tests.fakes import TINY_PNG, make_comment
from launcher.tests.test_comments import (
    C1, C2, C3, C4, DEFAULT, LAB, OTHER_KEY, REMOTE, S_ALICE, S_BOB, V1, PageCase,
)
from launcher.tokens import generate_api_token

REPLY = "reply-261223T100000-abcd"


class ApiCase(PageCase):
    def setUp(self):
        super().setUp()
        self.raw = {}
        for user in (self.alice, self.bob, self.carol, self.owner):
            raw, prefix, digest = generate_api_token()
            ApiToken.objects.create(user=user, name="laptop", prefix=prefix, token_hash=digest)
            self.raw[user.username] = raw

    def api(self, user, method, path, data=None, **extra):
        """A request to /api/v1/<path> with `user`'s token from another
        computer; a POST sends `data` as JSON."""
        client = Client(REMOTE_ADDR=REMOTE)
        headers = {"HTTP_AUTHORIZATION": f"Bearer {self.raw[user.username]}", **extra}
        url = f"/api/v1/{path}"
        if method == "GET":
            return client.get(url, data or {}, **headers)
        return client.post(url, json.dumps(data or {}), content_type="application/json",
                           **headers)

    def listed(self, user, **query):
        response = self.api(user, "GET", "comments/", query)
        self.assertEqual(response.status_code, 200, response.content)
        return [item["comment_id"] for item in response.json()["comments"]]


class ApiTableTests(ApiCase):
    def test_each_account_sees_what_the_page_shows_it(self):
        self.assertEqual(self.listed(self.alice), [C1, C2])
        self.assertEqual(self.listed(self.carol), [C1, C2])
        self.assertEqual(self.listed(self.bob), [C4])
        # the launcher's owner: every comment, vanilla RAVE's too
        self.assertEqual(self.listed(self.owner), [C1, C2, C3, C4, V1])
        data = self.api(self.alice, "GET", "comments/").json()
        self.assertEqual((data["count"], data["page"], data["pages"], data["per_page"]),
                         (2, 1, 1, 25))
        first = data["comments"][0]
        self.assertEqual(first["id"], self.pk(C1))
        self.assertEqual((first["session"], first["author"], first["tags"]),
                         (S_ALICE, "alice", ["hot", "check"]))
        self.assertEqual(comments.parse_time(first["created"]),
                         comments.parse_time("2026-12-22T11:33:32-05:00"))
        self.assertTrue(first["has_settings"])
        self.assertFalse(first["archived"] or first["vanilla"])
        self.assertEqual(data["tags"], ["check", "hot"])
        self.assertEqual([item["label"] for item in data["subjects"]], ["DemoSubject", "Other"])
        self.assertIsNotNone(comments.parse_time(data["updated"]))
        self.assertIsNone(data["last_report"])

    def test_the_pages_filters_and_the_subject_code(self):
        self.assertEqual(self.listed(self.alice, tag=["hot", "check"]), [C1])
        self.assertEqual(self.listed(self.alice, subject=OTHER_KEY), [C2])
        self.assertEqual(self.listed(self.alice, subject_code="Other"), [C2])
        self.assertEqual(self.listed(self.owner, subject_code="DemoSubject"), [C1, C4, V1])
        self.assertEqual(self.listed(self.owner, **{"from": "2026-12-21", "to": "2026-12-21"}),
                         [C3])
        response = self.api(self.alice, "GET", "comments/", {"from": "yesterday"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["error"], "A date must be a day, as 2026-12-22.")

    def test_only_a_bearer_token_opens_the_comments(self):
        browser = Client(REMOTE_ADDR=REMOTE)
        browser.force_login(self.alice)
        self.assertEqual(browser.get("/api/v1/comments/").status_code, 401)
        # not even a request from this Mac, which is the owner on the pages
        self.assertEqual(self.client.get("/api/v1/comments/").status_code, 401)
        ApiToken.objects.filter(user=self.alice).update(revoked=True)
        self.assertEqual(self.api(self.alice, "GET", "comments/").status_code, 401)

    def test_update_looks_for_new_comments_now(self):
        make_comment(self.launcher, ident="comment-261223T090000-nnnn",
                     created="2026-12-23T09:00:00-05:00")
        response = self.api(self.alice, "POST", "comments/update/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual((response.json()["text"], response.json()["added"]),
                         ("Comments: 1 new.", 1))
        self.assertEqual(self.listed(self.alice)[0], "comment-261223T090000-nnnn")


class ApiCommentTests(ApiCase):
    def test_one_comment_by_its_number_or_its_name(self):
        data = self.api(self.alice, "GET", f"comments/{self.pk(C1)}/").json()
        self.assertEqual(data["comment"], "This electrode (ch14) looks hot!")
        self.assertEqual((data["comment_id"], data["tags"], data["module_label"]),
                         (C1, ["hot", "check"], "Power Explorer"))
        self.assertEqual(data["screenshot"], "screenshot.png")
        self.assertEqual(data["figures"], ["figures/figure-01-power_explorer-brain_viewer.png"])
        self.assertEqual(data["tables"][0]["header"], ["Electrode", "Label"])
        self.assertEqual(len(data["tables"][0]["rows"]), 20)
        self.assertTrue(data["tables"][0]["more"])
        self.assertEqual(data["inputs"][1], {"name": "electrode_text", "value": "13-16, 24"})
        self.assertIn("subject_code: DemoSubject", data["settings"])
        self.assertTrue(data["can_edit"])
        self.assertFalse(data["archived"])
        self.assertEqual(self.api(self.alice, "GET", f"comments/{C1}/").json()["id"], self.pk(C1))
        # carol sees it (group lab), and may not edit it; bob does not see it
        self.assertFalse(self.api(self.carol, "GET", f"comments/{C1}/").json()["can_edit"])
        for ident in (self.pk(C1), C1):
            response = self.api(self.bob, "GET", f"comments/{ident}/")
            self.assertEqual(response.status_code, 404)
            self.assertEqual(response.json()["error"], "There is no such comment.")
        self.assertEqual(self.api(self.alice, "GET", "comments/nothing/").status_code, 404)

    def test_a_name_two_comments_have_must_be_a_number(self):
        make_comment(self.launcher, session=S_BOB, ident=C1, author="bob")
        comments.scan()
        response = self.api(self.owner, "GET", f"comments/{C1}/")
        self.assertEqual(response.status_code, 409)
        self.assertIn("name it by the number", response.json()["error"])
        # alice sees one of them only
        self.assertEqual(self.api(self.alice, "GET", f"comments/{C1}/").json()["session"], S_ALICE)

    def test_images_only_under_names_the_record_lists(self):
        response = self.api(self.alice, "GET", f"comments/{self.pk(C1)}/file/screenshot.png")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "image/png")
        self.assertEqual(b"".join(response.streaming_content), TINY_PNG)
        figure = self.api(self.alice, "GET", f"comments/{C1}/file/figures/"
                                             "figure-01-power_explorer-brain_viewer.png")
        self.assertEqual(figure.status_code, 200)
        self.assertEqual(b"".join(figure.streaming_content), TINY_PNG)
        missing = self.api(self.alice, "GET", f"comments/{self.pk(C1)}/file/context.md")
        self.assertEqual(missing.status_code, 404)
        self.assertEqual(missing.json()["error"], "This comment has no such image.")
        self.assertEqual(
            self.api(self.bob, "GET", f"comments/{self.pk(C1)}/file/screenshot.png").status_code,
            404)

    def test_edit_by_the_pages_rules(self):
        response = self.api(self.alice, "POST", f"comments/{self.pk(C1)}/edit/",
                            {"comment": "Not hot\r\n", "tags": ["cold", " two  words ", "cold"]})
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["text"], "Saved the comment.")
        self.assertEqual(response.json()["id"], self.pk(C1))
        self.assertEqual(self.fake.calls()[0][:3], ["comment", "edit", self.f1])
        self.assertEqual(self.input_of("comment-edit"),
                         {"comment": "Not hot", "tags": ["cold", "two words"]})
        # tags as one text, as the page's form gives them
        self.api(self.alice, "POST", f"comments/{C1}/edit/", {"comment": "x", "tags": "a, b"})
        self.assertEqual(self.input_of("comment-edit")["tags"], ["a", "b"])
        refused = self.api(self.carol, "POST", f"comments/{self.pk(C1)}/edit/", {"comment": "mine"})
        self.assertEqual(refused.status_code, 403)
        self.assertIn("Only the owner of the session", refused.json()["error"])
        empty = self.api(self.alice, "POST", f"comments/{self.pk(C1)}/edit/", {"comment": " "})
        self.assertEqual(empty.status_code, 400)
        self.assertEqual(len(self.fake.calls()), 2)

    def test_replies_are_the_accounts(self):
        with open(f"{self.f1}/replies.json", "w", encoding="utf-8") as handle:
            json.dump({"replies": [{"id": REPLY, "author": "carol", "text": "Agreed",
                                    "created_at": "2026-12-23T10:00:00-05:00",
                                    "updated_at": "2026-12-23T10:00:00-05:00"}]}, handle)
        comments.scan()
        response = self.api(self.carol, "POST", f"comments/{self.pk(C1)}/reply/",
                            {"text": "Me too"})
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["text"], "Added the reply.")
        self.assertEqual(self.input_of("comment-reply"), {"author": "carol", "text": "Me too"})
        replies = self.api(self.carol, "GET", f"comments/{C1}/").json()["replies"]
        self.assertEqual([(item["id"], item["mine"]) for item in replies], [(REPLY, True)])
        self.assertFalse(self.api(self.alice, "GET", f"comments/{C1}/").json()["replies"][0]["mine"])
        # a change of a reply: its author's only
        refused = self.api(self.alice, "POST", f"comments/{C1}/reply/",
                           {"text": "edited", "reply": REPLY})
        self.assertEqual(refused.status_code, 403)
        self.assertEqual(refused.json()["error"], "Only carol can change this reply.")
        changed = self.api(self.carol, "POST", f"comments/{C1}/reply/",
                           {"text": "edited", "id": REPLY})
        self.assertEqual(changed.json()["text"], "Saved the reply.")
        self.assertEqual(self.input_of("comment-reply"),
                         {"author": "carol", "text": "edited", "id": REPLY})


class ApiBulkTests(ApiCase):
    def test_archive_marks_are_the_accounts_on_the_server(self):
        response = self.api(self.alice, "POST", "comments/archive/",
                            {"ids": [self.pk(C1)], "archive": True})
        self.assertEqual(response.json(), {"text": "Archived 1 comment.", "count": 1})
        self.assertTrue(CommentArchive.objects.filter(user=self.alice,
                                                      comment__comment_id=C1).exists())
        self.assertEqual(self.listed(self.alice), [C2])
        self.assertEqual(self.listed(self.alice, archived="1"), [C1, C2])
        self.assertTrue(self.api(self.alice, "GET", f"comments/{C1}/").json()["archived"])
        # nobody else's table; the server's own page hides it from alice too
        self.assertEqual(self.listed(self.carol), [C1, C2])
        self.assertEqual(self.shown(self.table(self.remote(self.alice))), [C2])
        # all=1 with the filters: every match
        response = self.api(self.alice, "POST", "comments/archive/",
                            {"all": "1", "tag": ["hot"], "archived": "1", "archive": "0"})
        self.assertEqual(response.json(), {"text": "Unarchived 1 comment.", "count": 1})
        nothing = self.api(self.alice, "POST", "comments/archive/", {"ids": [self.pk(C4)]})
        self.assertEqual((nothing.status_code, nothing.json()["error"]),
                         (400, "Tick the comments first."))

    def test_export_gives_the_zip_of_the_folders(self):
        response = self.api(self.alice, "GET", "comments/export/", {"ids": str(self.pk(C1))})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response["Content-Type"], "application/zip")
        with zipfile.ZipFile(io.BytesIO(b"".join(response.streaming_content))) as archive:
            self.assertIn(f"{S_ALICE}/{C1}/meta.json", archive.namelist())
        self.assertEqual(self.api(self.bob, "GET", "comments/export/",
                                  {"ids": str(self.pk(C1))}).status_code, 400)

    def test_a_report_starts_and_says_when_it_is_ready(self):
        response = self.api(self.alice, "POST", "comments/report/",
                            {"ids": [self.pk(C1)], "format": "html"})
        self.assertEqual(response.status_code, 202, response.content)
        data = response.json()
        self.assertEqual((data["count"], data["status"], data["text"]),
                         (1, "queued", "Making a report of 1 comment..."))
        status = self.api(self.alice, "GET", f"comments/report/{data['action']}/").json()
        self.assertEqual((status["status"], status["ready"], status["text"]),
                         ("queued", False, ""))
        folder = comments.report_dir(data["action"])
        with open(folder / "input.json", encoding="utf-8") as handle:
            self.assertEqual(json.load(handle)["by"], "alice")
        self.fake.set("comment-report", out=json.dumps({"html": str(folder / "report.html"),
                                                        "comments": 1}))
        run_action(data["action"], rave=RaveCommand(self.fake.path))
        (folder / "report.html").write_text("<html>the report</html>")
        status = self.api(self.alice, "GET", f"comments/report/{data['action']}/").json()
        self.assertEqual((status["status"], status["ready"], status["text"]),
                         ("done", True, "The report of 1 comment is ready."))
        made = self.api(self.alice, "GET", f"comments/report/{data['action']}/file/")
        self.assertEqual(b"".join(made.streaming_content), b"<html>the report</html>")
        self.assertEqual(self.api(self.alice, "GET", "comments/").json()["last_report"],
                         data["action"])
        # someone else's report is no report
        self.assertEqual(self.api(self.carol, "GET", f"comments/report/{data['action']}/")
                         .status_code, 404)
        self.assertEqual(self.api(self.carol, "GET", f"comments/report/{data['action']}/file/")
                         .status_code, 404)
        refused = self.api(self.alice, "POST", "comments/report/",
                           {"ids": [self.pk(C1)], "format": "pdf"})
        self.assertEqual(refused.status_code, 400)

    def test_reproduce_starts_a_job_in_the_comments_group(self):
        response = self.api(self.carol, "POST", f"comments/{self.pk(C1)}/reproduce/")
        self.assertEqual(response.status_code, 202, response.content)
        data = response.json()
        self.assertEqual((data["job"], data["module"], data["comment_id"]),
                         ("job-261216-170000-FFFF", "power_explorer", C1))
        self.assertEqual(data["text"], f"Starting a RAVE session with the settings of {C1} "
                                       "(profile: lab (Application))...")
        self.assertEqual(data["profile"], "lab (Application)")
        self.assertEqual(self.fake.calls(), [[
            f"--profile={LAB}", "job", "start", "--type=rave_session", "--owner=carol",
            f"--client={REMOTE}", "--host=0.0.0.0", f"--from-comment={self.f1}", "--json"]])
        # carol is in lab, the group of the comment's session
        self.assertEqual(PendingSessionGroup.objects.get(job="job-261216-170000-FFFF").group,
                         self.lab)
        no_settings = self.api(self.owner, "POST", f"comments/{C3}/reproduce/")
        self.assertEqual(no_settings.status_code, 400)
        # bob sees his comment but may not start sessions
        refused = self.api(self.bob, "POST", f"comments/{C4}/reproduce/")
        self.assertEqual(refused.status_code, 403)
        self.assertIn("cannot start RAVE sessions", refused.json()["error"])
        self.assertEqual(len(self.fake.calls()), 1)

    def test_reproduce_asks_for_the_profile_over_the_api_too(self):
        # the comment names no profile; carol may start remote sessions with
        # her own default and her group's
        Comment.objects.filter(session_id=S_ALICE).update(profile="")
        Session.objects.filter(id=S_ALICE).update(profile="")
        UserSettings.objects.create(user=self.carol, default_profile=DEFAULT)
        path = f"comments/{self.pk(C1)}/reproduce/"
        response = self.api(self.carol, "POST", path)
        self.assertEqual(response.status_code, 409)
        data = response.json()
        self.assertEqual(data["error"], f"The profile {C1} was made with is not known. Choose "
                                        "the profile for the new session: default, lab.")
        self.assertEqual([(item["name"], item["default"]) for item in data["choices"]],
                         [("default", True), ("lab", False)])
        self.assertEqual(self.fake.calls(), [])
        response = self.api(self.carol, "POST", path, {"profile": "lab"})
        self.assertEqual(response.status_code, 202, response.content)
        self.assertEqual(response.json()["profile"], "lab (Application)")
        self.assertEqual(self.fake.calls()[-1][0], f"--profile={LAB}")
        # the owner's token: a remote start has the launcher's default alone,
        # so it is taken at once
        response = self.api(self.owner, "POST", path)
        self.assertEqual(response.status_code, 202, response.content)
        self.assertEqual(self.fake.calls()[-1][0], f"--profile={DEFAULT}")
        # an empty JSON list, what `rave remote` sent before profiles: no fields
        response = Client(REMOTE_ADDR=REMOTE).post(
            f"/api/v1/{path}", "[]", content_type="application/json",
            HTTP_AUTHORIZATION=f"Bearer {self.raw[self.owner.username]}")
        self.assertEqual(response.status_code, 202, response.content)
        # the comment's own profile, when the account may use it, wins
        Comment.objects.filter(session_id=S_ALICE).update(profile=LAB)
        response = self.api(self.carol, "POST", path, {"profile": "default"})
        self.assertEqual(response.status_code, 202, response.content)
        self.assertEqual(self.fake.calls()[-1][0], f"--profile={LAB}")

    def test_the_owner_token_names_the_owner(self):
        # the comments of vanilla RAVE are the owner's alone, over the API too
        self.assertIn(V1, self.listed(self.owner))
        self.assertEqual(self.api(self.owner, "GET", f"comments/{V1}/").json()["author"], "someone")
        self.assertEqual(self.api(self.alice, "GET", f"comments/{self.pk(V1, 'vanilla')}/")
                         .status_code, 404)
        self.assertEqual(owner_username(), self.owner.username)
