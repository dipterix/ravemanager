"""Tests of the card RAVE Profile of Admin Tools: launcher/profile_views.py,
its routes and its template (_admin_profile.html). The old address /profile/
takes the owner to Admin Tools.

`rave` is the fake: `profile list` answers canned("profile-list"), `profile
show` canned("profile-show") (mine, a profile of the account's own, with R's
data and cache folders left empty) unless a test sets another answer. The test client's requests come from 127.0.0.1:
the owner; alice signs in from another computer.
"""
import json
import os
import re
import tempfile
from pathlib import Path
from unittest import mock

from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import Client, TestCase, override_settings

from launcher import poller as poller_module
from launcher import profile_views
from launcher.auth import owner_user
from launcher.models import Fact, Profile, UserSettings
from launcher.poller import set_poller
from launcher.profile_views import (
    CHECKED, CONTROL, FOLDER_TEXT, NO_DEFAULT, NO_FILE, NO_NAME, NO_PROFILES, NOT_EDITABLE,
    NOT_LISTED, NOT_SAVED, NOTHING, OWNER_ONLY, PROBLEMS, PROFILE_TEXT, SAVED_PROBLEMS, TOO_BIG,
    name_from_file, page_url,
)
from launcher.rave import RaveCommand, RaveError
from launcher.tests.fakes import canned, make_fake_rave, page_messages
from launcher.tests.test_views import FakePoller

User = get_user_model()

REMOTE = "203.0.113.7"
DEFAULT = "/Applications/rave/profiles/rave.dcf"
LAB = "/Applications/rave/profiles/lab.dcf"
MINE = "/Users/someone/Library/Application Support/RAVE/profiles/mine.dcf"
USER_FIELDS = ["paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject",
               "paths/library", "paths/r_user_data", "paths/r_user_config", "paths/r_user_cache",
               "paths/pandoc", "paths/conda_env"]
# what only a profile of the account's own may change
OWN_ONLY = USER_FIELDS[4:]
POSTS = ("/profile/check/", "/profile/save/", "/profile/save-as/", "/profile/import/",
         "/profile/new/")


def application_show(path=LAB, name="lab"):
    """canned("profile-show") as an application profile this account cannot
    write: the R library, R's own folders, pandoc and conda_env are read
    only there."""
    shown = canned("profile-show")
    shown.update(name=name, kind="application", label=f"{name} (Application)", path=path,
                 writable=False)
    for item in shown["fields"]:
        if item["field"] in OWN_ONLY:
            item["editable"] = False
    return shown


def saved(path):
    return json.dumps({"path": path, "saved": True, "problems": []})


class ProfilePageTests(TestCase):
    def setUp(self):
        tmp = self.enterContext(tempfile.TemporaryDirectory(prefix="home with space "))
        self.data = Path(tmp) / "launcher data"
        self.data.mkdir()
        self.fake = make_fake_rave(tmp)
        self.enterContext(mock.patch.dict(os.environ, self.fake.env))
        self.enterContext(override_settings(RAVE_COMMAND=self.fake.path, DATA_DIR=self.data))
        self.addCleanup(set_poller, poller_module._poller)
        set_poller(FakePoller())
        self.alice = User.objects.create_user("alice", password="pw")
        self.owner = owner_user()
        for position, item in enumerate(canned("profile-list")):
            Profile.objects.create(position=position, **item)
        Fact.write("info", canned("info"))

    def remote(self):
        client = Client(REMOTE_ADDR=REMOTE)
        client.force_login(self.alice)
        return client

    def last_call(self):
        calls = self.fake.calls()
        return calls[-1] if calls else None

    def post(self, url, fields, client=None):
        return (client or self.client).post(url, fields)

    # ---- who ------------------------------------------------------------------

    def test_only_the_owner_has_the_page_and_its_link(self):
        client = self.remote()
        # Non-owners can open Tools (/tools/), but do not see RAVE Profile
        response = client.get("/tools/")
        self.assertEqual(response.status_code, 200)
        self.assertNotContains(response, 'id="launcher_profile"')
        for url in POSTS:
            response = self.post(url, {"path": MINE, "field:paths/data": "/x", "name": "x"},
                                 client)
            self.assertEqual(response.status_code, 403, url)
            self.assertEqual(response.json(), {"error": OWNER_ONLY})
        self.assertEqual(self.fake.calls(), [])
        self.assertContains(client.get("/apps/"), 'href="/tools/"')
        self.assertContains(self.client.get("/apps/"), 'href="/tools/"')

    def test_the_old_address_opens_admin_tools_with_its_profile(self):
        response = self.client.get("/profile/", {"path": MINE})
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], page_url(MINE))
        self.assertTrue(page_url(MINE).startswith("/admin-tools/?path="))
        self.assertEqual(self.client.get("/profile/")["Location"], "/admin-tools/")

    def test_the_posts_take_post_only(self):
        for url in POSTS:
            self.assertEqual(self.client.get(url).status_code, 405, url)
        self.assertEqual(self.client.post("/admin-tools/").status_code, 405)

    # ---- the page -----------------------------------------------------------------

    def test_a_profile_of_the_account_s_own_shows_ten_fields(self):
        response = self.client.get(page_url(MINE))
        self.assertEqual(response.status_code, 200)
        # the profiles are listed again, then the one asked for is shown
        self.assertEqual(self.fake.calls(), [["profile", "list", "--json"],
                                             ["profile", "show", MINE, "--json"]])
        text = response.content.decode()
        self.assertContains(response, "RAVE Profile")
        self.assertContains(response, f'data-launcher-path="{MINE}"')
        # the menu: every profile, this one chosen, and [new profile] last
        menu = re.search(r'<select id="launcher_profile_choose".*?</select>', text, re.S).group(0)
        self.assertInHTML(f'<option value="{MINE}" selected>mine (User)</option>', menu)
        self.assertInHTML(f'<option value="{LAB}">lab (Application)</option>', menu)
        self.assertInHTML(f'<option value="{DEFAULT}">default (Application)</option>', menu)
        options = re.findall(r"<option[^>]*>[^<]*</option>", menu)
        self.assertEqual(len(options), 4)
        self.assertIn("data-launcher-new-profile", options[-1])
        self.assertIn(">[new profile]<", options[-1])
        # where it is
        self.assertInHTML('<span class="badge text-bg-primary">User</span>', text)
        self.assertInHTML(f'<span class="text-muted">{MINE}</span>', text)
        # the fields that may change, in the page's order, each with its value
        self.assertEqual(re.findall(r'data-launcher-field="([^"]+)"', text), USER_FIELDS)
        self.assertIn('data-launcher-field="paths/data" data-launcher-initial='
                      '"/Users/someone/rave_data/data_dir"', text)
        self.assertInHTML('<label class="form-label" for="launcher_profile_field_1">Path to'
                          ' processing folder (<code>paths/data</code>)</label>', text)
        self.assertInHTML('<label class="form-label" for="launcher_profile_field_10">Path to'
                          " RAVE's conda environment (<code>paths/conda_env</code>)</label>", text)
        # R's own folders come after the R library
        self.assertInHTML('<label class="form-label" for="launcher_profile_field_6">Path to'
                          " R&#x27;s data folder (pipelines and modules)"
                          " (<code>paths/r_user_data</code>)</label>", text)
        # the template brain: a menu of the installed ones
        self.assertInHTML('<option value="N27" selected>N27</option>', text)
        self.assertInHTML('<option value="fsaverage">fsaverage</option>', text)
        # the others, read only
        self.assertContains(response, "Read-only fields (6)")
        self.assertInHTML("<tr><td>Path to RAVE build (<code>build/root</code>)</td>"
                          "<td>/Applications/rave/r4.6</td></tr>", text)
        self.assertInHTML("<tr><td>(<code>build/id</code>)</td><td>2026.12.1</td></tr>", text)
        # the four buttons; this profile may be saved in place
        self.assertEqual(re.findall(r'data-launcher-profile="([^"]+)"', text),
                         ["save", "check", "revert", "save-as"])
        save = re.search(r'<button[^>]*data-launcher-profile="save"[^>]*>', text).group(0)
        self.assertNotIn("aria-disabled", save)
        for label in ("Save", "Validate", "Revert", "Save as a copy"):
            self.assertContains(response, f">{label}</button>")
        # Save As: a name (this one's), the user folder, and the application
        # folder offered only where this account may write
        self.assertContains(response, '<dialog id="launcher_profile_save_as"')
        self.assertIn('id="launcher_profile_save_as_name" name="name" type="text"'
                      ' class="form-control" value="mine"', text)
        application = re.search(r'<input id="launcher_profile_save_as_application"[^>]*>',
                                text).group(0)
        self.assertIn(" disabled", application)
        self.assertContains(response, "this account cannot write there")
        self.assertContains(response, "<code>/Applications/rave/profiles</code>")
        self.assertContains(response, 'id="launcher_profile_save_as_overwrite"')
        self.assertContains(response, '<dialog id="launcher_profile_import"')
        self.assertContains(response, 'accept=".dcf"')
        # no problems: no toast, and nothing in the page says any
        self.assertEqual(page_messages(response), [])
        self.assertNotContains(response, "alert")

    def box(self, text, field):
        return re.search(rf'<input[^>]*data-launcher-field="{re.escape(field)}"[^>]*>',
                         text).group(0)

    def test_an_empty_box_says_in_grey_what_empty_means(self):
        text = self.client.get(page_url(MINE)).content.decode()
        # R's data and cache folders are empty in this profile
        for field, folder in (
                ("paths/r_user_data", "/Applications/rave/UserPreferences/shared/data"),
                ("paths/r_user_cache", "/Users/someone/Library/Caches/org.R-project.R")):
            box = self.box(text, field)
            self.assertIn(' value="" ', box)
            self.assertIn(f' placeholder="When empty: {folder}"', box)
            # a box too narrow for the line shows it whole on hover
            self.assertIn(f' title="When empty: {folder}"', box)
        # a filled box keeps the line: it shows once the box is emptied
        box = self.box(text, "paths/r_user_config")
        self.assertIn(' value="/Applications/rave/UserPreferences/shared/users/{user}/config" ',
                      box)
        self.assertIn(' placeholder="When empty: /Users/someone/Library/Preferences/'
                      'org.R-project.R"', box)
        # a field whose empty value means nothing in particular has no such line
        for field in ("paths/data", "paths/library", "paths/pandoc", "paths/conda_env"):
            box = self.box(text, field)
            self.assertNotIn("placeholder", box)
            self.assertNotIn("title=", box)
        # an answer of an older `rave`, without `default`: no line anywhere
        shown = canned("profile-show")
        for item in shown["fields"]:
            del item["default"]
        self.fake.set("profile-show", out=json.dumps(shown))
        text = self.client.get(page_url(MINE)).content.decode()
        self.assertEqual(re.findall(r'data-launcher-field="([^"]+)"', text), USER_FIELDS)
        self.assertNotIn("placeholder", text)
        self.assertNotIn("When empty", text)

    def test_without_an_application_folder_there_is_no_folder_to_choose(self):
        # Windows: every profile is in one folder
        shown = canned("profile-show")
        shown["folders"]["application"] = {"path": "", "writable": False}
        self.fake.set("profile-show", out=json.dumps(shown))
        response = self.client.get("/tools/")
        self.assertNotContains(response, 'name="to"')
        self.assertNotContains(response, "Application: every account")
        # both dialogs, Save As and New profile, say where it goes
        self.assertContains(response, "It is saved with your other profiles, in <code>"
                                      f"{shown['folders']['user']['path']}</code>.", count=2)

    def test_an_application_profile_shows_four_fields_and_save_points_to_save_as(self):
        shown = application_show()
        shown["folders"]["application"]["writable"] = True
        self.fake.set("profile-show", out=json.dumps(shown))
        response = self.client.get(page_url(LAB))
        text = response.content.decode()
        self.assertEqual(re.findall(r'data-launcher-field="([^"]+)"', text), USER_FIELDS[:4])
        self.assertInHTML('<span class="badge text-bg-secondary">Application</span>', text)
        self.assertContains(response, "Read-only fields (12)")
        # R's own folders are read only there, with their values
        self.assertInHTML("<tr><td>Path to R&#x27;s settings folder (RAVE settings and module"
                          " registries) (<code>paths/r_user_config</code>)</td>"
                          "<td>/Applications/rave/UserPreferences/shared/users/{user}/config</td>"
                          "</tr>", text)
        save = re.search(r'<button[^>]*data-launcher-profile="save"[^>]*>', text).group(0)
        self.assertIn('aria-disabled="true"', save)
        self.assertIn("Save As saves a copy", save)
        application = re.search(r'<input id="launcher_profile_save_as_application"[^>]*>',
                                text).group(0)
        self.assertNotIn("disabled", application)
        self.assertNotContains(response, "this account cannot write there")

    def test_a_template_brain_that_is_not_installed_stays_first_in_its_menu(self):
        shown = canned("profile-show")
        shown["templates"] = ["fsaverage"]
        self.fake.set("profile-show", out=json.dumps(shown))
        text = self.client.get(page_url(MINE)).content.decode()
        menu = re.search(r'<select id="launcher_profile_field_4".*?</select>', text, re.S).group(0)
        self.assertEqual(re.findall(r'<option value="([^"]*)"', menu), ["N27", "fsaverage"])
        self.assertInHTML('<option value="N27" selected>N27 (not installed)</option>', menu)
        shown["fields"] = [dict(item, value="") if item["field"] == "threeBrain/template_subject"
                           else item for item in shown["fields"]]
        self.fake.set("profile-show", out=json.dumps(shown))
        text = self.client.get(page_url(MINE)).content.decode()
        self.assertInHTML('<option value="" selected>(none)</option>', text)

    def test_the_problems_of_the_saved_profile_are_a_warning_toast(self):
        shown = canned("profile-show")
        shown["problems"] = ["paths/data: /nowhere cannot be made.", "paths/raw: <none>"]
        self.fake.set("profile-show", out=json.dumps(shown))
        response = self.client.get(page_url(MINE))
        self.assertEqual(page_messages(response), [{
            "level": "warning",
            "text": f"{SAVED_PROBLEMS}\npaths/data: /nowhere cannot be made.\npaths/raw: <none>"}])
        # a toast, not a line in the page; the text cannot end the script
        self.assertNotContains(response, "alert")
        self.assertNotContains(response, "<none>")

    def test_without_a_path_the_default_profile_opens_and_an_unlisted_path_is_reported(self):
        self.client.get("/admin-tools/")
        self.assertEqual(self.last_call(), ["profile", "show", DEFAULT, "--json"])
        UserSettings.objects.create(user=self.owner, default_profile=LAB)
        self.client.get("/admin-tools/")
        self.assertEqual(self.last_call(), ["profile", "show", LAB, "--json"])
        response = self.client.get(page_url("/nowhere/x.dcf"))
        self.assertEqual(self.last_call(), ["profile", "show", LAB, "--json"])
        self.assertEqual(page_messages(response), [{
            "level": "warning",
            "text": NOT_LISTED.format(path="/nowhere/x.dcf", label="lab (Application)")}])

    def test_a_profile_rave_cannot_show_leaves_the_menu_and_the_import(self):
        self.fake.set("profile-show", err="rave profile: mine.dcf cannot be read\n", status=1)
        response = self.client.get(page_url(MINE))
        self.assertEqual(response.status_code, 200)
        self.assertEqual(page_messages(response), [
            {"level": "danger", "text": "rave profile: mine.dcf cannot be read"}])
        self.assertContains(response, 'id="launcher_profile_choose"')
        self.assertContains(response, '<dialog id="launcher_profile_import"')
        self.assertNotContains(response, 'id="launcher_profile_form"')
        self.assertNotContains(response, '<dialog id="launcher_profile_save_as"')

    def test_with_no_profile_the_page_offers_an_import(self):
        Profile.objects.all().delete()
        self.fake.set("profile-list", out="[]")
        response = self.client.get("/admin-tools/")
        self.assertEqual(page_messages(response), [{"level": "info", "text": NO_PROFILES}])
        self.assertContains(response, 'data-launcher-profile="import"')
        self.assertEqual(self.fake.calls(), [["profile", "list", "--json"]])
        text = response.content.decode()
        menu = re.search(r'<select id="launcher_profile_choose".*?</select>', text, re.S).group(0)
        self.assertEqual(len(re.findall(r"<option", menu)), 1)
        self.assertIn("selected", menu)

    def test_a_failed_profile_list_is_a_warning_and_the_page_still_works(self):
        self.fake.set("profile-list", err="rave profile list: boom\n", status=1)
        response = self.client.get(page_url(MINE))
        self.assertEqual(page_messages(response), [
            {"level": "warning", "text": "rave profile list failed: rave profile list: boom"}])
        self.assertContains(response, 'id="launcher_profile_form"')

    # ---- Validate -----------------------------------------------------------------

    def test_validate_passes_the_changed_fields_trimmed_and_answers_the_problems(self):
        self.fake.set("profile-check", out=json.dumps({"path": MINE, "problems": []}))
        response = self.post("/profile/check/", {"path": MINE, "field:paths/data": " /d/new ",
                                                 "field:paths/pandoc": "/opt/pandoc"})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"problems": [], "text": CHECKED})
        self.assertEqual(self.fake.calls(), [["profile", "check", MINE, "paths/data=/d/new",
                                              "paths/pandoc=/opt/pandoc", "--json"]])
        # R's own folders are fields of the account's own profiles; an
        # emptied one is passed empty
        self.post("/profile/check/", {
            "path": MINE, "field:paths/r_user_data": "~/R data",
            "field:paths/r_user_config": "", "field:paths/r_user_cache": "/c"})
        self.assertEqual(self.last_call(), [
            "profile", "check", MINE, "paths/r_user_data=~/R data", "paths/r_user_config=",
            "paths/r_user_cache=/c", "--json"])
        # problems: `rave` ends with status 1 and still answers
        self.fake.set("profile-check", out=json.dumps(
            {"path": MINE, "problems": ["paths/data: /d/new cannot be made."]}), status=1)
        response = self.post("/profile/check/", {"path": MINE, "field:paths/data": "/d/new"})
        self.assertEqual(response.json(), {"problems": ["paths/data: /d/new cannot be made."],
                                           "text": PROBLEMS})

    def test_a_field_the_kind_keeps_a_line_break_or_an_unlisted_profile_is_refused(self):
        cases = [
            ({"path": LAB, "field:paths/library": "/lib"},
             NOT_EDITABLE.format(field="paths/library")),
            ({"path": LAB, "field:paths/r_user_data": "/d"},
             NOT_EDITABLE.format(field="paths/r_user_data")),
            ({"path": LAB, "field:paths/r_user_config": ""},
             NOT_EDITABLE.format(field="paths/r_user_config")),
            ({"path": LAB, "field:paths/r_user_cache": "/c"},
             NOT_EDITABLE.format(field="paths/r_user_cache")),
            ({"path": MINE, "field:paths/nothing": "/x"},
             NOT_EDITABLE.format(field="paths/nothing")),
            ({"path": MINE, "field:paths/data": "/a\n/b"}, CONTROL.format(what="paths/data")),
            ({"path": "/nowhere/x.dcf", "field:paths/data": "/a"}, PROFILE_TEXT),
            ({"field:paths/data": "/a"}, PROFILE_TEXT),
        ]
        for url in ("/profile/check/", "/profile/save/", "/profile/save-as/"):
            for fields, error in cases:
                response = self.post(url, dict(fields, name="copy"))
                self.assertEqual(response.status_code, 400, (url, fields))
                self.assertEqual(response.json(), {"error": error})
        self.assertEqual(self.fake.calls(), [])

    def test_rave_s_own_failure_is_the_answer(self):
        self.fake.set("profile-check", err="rave profile: no profile named mine\n", status=1)
        response = self.post("/profile/check/", {"path": MINE})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": "rave profile: no profile named mine"})

    # ---- Validate & Save ------------------------------------------------------------

    def test_save_writes_in_place_lists_the_profiles_again_and_opens_it(self):
        self.fake.set("profile-set", out=saved(MINE))
        response = self.post("/profile/save/", {"path": MINE, "field:paths/raw": "/raw"})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"saved": True, "path": MINE, "redirect": page_url(MINE)})
        self.assertEqual(self.fake.calls(), [
            ["profile", "set", MINE, "paths/raw=/raw", "--json"],
            ["profile", "list", "--json"],
        ])
        # the page it opens says so in a toast, once
        response = self.client.get(page_url(MINE))
        self.assertEqual(page_messages(response), [{"level": "success", "text": f"Saved {MINE}."}])
        self.assertEqual(page_messages(self.client.get(page_url(MINE))), [])

    def test_save_with_problems_or_refused_writes_nothing(self):
        self.fake.set("profile-set", out=json.dumps(
            {"path": LAB, "saved": False, "problems": [
                "This account cannot write this profile, /Applications/rave/profiles/lab.dcf."
                " Save a copy instead (Save As, or --as=<name>)."]}), status=1)
        response = self.post("/profile/save/", {"path": LAB, "field:paths/raw": "/raw"})
        self.assertEqual(response.status_code, 200)
        answer = response.json()
        self.assertEqual((answer["saved"], answer["text"]), (False, NOT_SAVED))
        self.assertIn("Save a copy instead", answer["problems"][0])
        # no list again: nothing changed
        self.assertEqual(len(self.fake.calls()), 1)

    def test_save_without_a_change_checks_the_profile_and_writes_nothing(self):
        self.fake.set("profile-check", out=json.dumps({"path": MINE, "problems": ["p1"]}),
                      status=1)
        response = self.post("/profile/save/", {"path": MINE})
        self.assertEqual(response.json(), {"saved": False, "text": NOTHING, "problems": ["p1"]})
        self.assertEqual(self.fake.calls(), [["profile", "check", MINE, "--json"]])

    # ---- Save As ----------------------------------------------------------------------

    def test_save_as_passes_the_name_the_folder_and_overwrite(self):
        copy = "/Applications/rave/profiles/lab2.dcf"
        self.fake.set("profile-set", out=saved(copy))
        response = self.post("/profile/save-as/", {
            "path": LAB, "field:paths/data": "/d", "name": " lab2 ", "to": "application",
            "overwrite": "1"})
        self.assertEqual(response.json(), {"saved": True, "path": copy, "redirect": page_url(copy)})
        self.assertEqual(self.fake.calls()[0], [
            "profile", "set", LAB, "paths/data=/d", "--as=lab2", "--to=application",
            "--overwrite", "--json"])
        # no change, the account's own folder, no overwrite
        self.post("/profile/save-as/", {"path": MINE, "name": "mine2"})
        self.assertEqual(self.fake.calls()[2], [
            "profile", "set", MINE, "--as=mine2", "--to=user", "--json"])

    def test_save_as_answers_why_nothing_was_saved(self):
        self.fake.set("profile-set", out=json.dumps({"path": MINE, "saved": False, "problems": [
            "mine exists already. Choose another name, or overwrite it."]}), status=1)
        response = self.post("/profile/save-as/", {"path": MINE, "name": "mine"})
        self.assertEqual(response.json(), {
            "saved": False, "text": NOT_SAVED,
            "problems": ["mine exists already. Choose another name, or overwrite it."]})

    def test_save_as_refuses_another_folder_and_a_name_with_a_line_break(self):
        response = self.post("/profile/save-as/", {"path": MINE, "name": "x", "to": "system"})
        self.assertEqual(response.json(), {"error": FOLDER_TEXT})
        response = self.post("/profile/save-as/", {"path": MINE, "name": "a\nb"})
        self.assertEqual(response.json(), {"error": CONTROL.format(what="The name")})
        self.assertEqual(self.fake.calls(), [])

    # ---- [new profile] -----------------------------------------------------------------

    def spy(self, answer=None, error=None):
        """A json_result that records the words and the temporary file's
        bytes, then answers `answer` (a function of the file's path), raises
        `error` (the same), or runs the fake."""
        seen = {}
        real = RaveCommand.json_result

        def json_result(rave, words):
            seen["words"] = list(words)
            with open(words[2], "rb") as handle:
                seen["bytes"] = handle.read()
            if error is not None:
                raise RaveError(error(words[2]), words, 1)
            if answer is not None:
                return answer(words[2])
            return real(rave, words)

        self.enterContext(mock.patch.object(RaveCommand, "json_result", json_result))
        return seen

    def upload(self, name="My Lab.dcf", content=b"paths/data: /x\n"):
        return SimpleUploadedFile(name, content, content_type="application/octet-stream")

    def test_import_saves_the_upload_through_a_temporary_file_and_deletes_it(self):
        made = "/Users/someone/Library/Application Support/RAVE/profiles/My-Lab.dcf"
        self.fake.set("profile-import", out=saved(made))
        seen = self.spy()
        response = self.post("/profile/import/", {"file": self.upload(), "name": "", "to": "user"})
        self.assertEqual(response.json(), {"saved": True, "path": made, "redirect": page_url(made)})
        temp = seen["words"][2]
        self.assertEqual(seen["words"], ["profile", "import", temp, "--name=My-Lab", "--to=user",
                                         "--json"])
        self.assertTrue(os.path.basename(temp).startswith("rave-import-"))
        self.assertTrue(temp.endswith(".dcf"))
        self.assertEqual(seen["bytes"], b"paths/data: /x\n")
        self.assertFalse(os.path.exists(temp))
        # a name given, into the application's folder
        self.post("/profile/import/", {"file": self.upload(), "name": " shared ",
                                       "to": "application"})
        self.assertEqual(seen["words"][3:], ["--name=shared", "--to=application", "--json"])
        self.assertFalse(os.path.exists(seen["words"][2]))

    def test_import_messages_name_the_upload_not_the_temporary_file(self):
        seen = self.spy(error=lambda temp: f"rave profile: {temp} is not a RAVE profile")
        response = self.post("/profile/import/", {"file": self.upload("odd.dcf")})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": "rave profile: odd.dcf is not a RAVE profile"})
        self.assertFalse(os.path.exists(seen["words"][2]))
        self.spy(answer=lambda temp: {"path": temp, "saved": False,
                                      "problems": [f"{temp}: paths/data is missing."]})
        response = self.post("/profile/import/", {"file": self.upload("odd.dcf")})
        self.assertEqual(response.json(), {"saved": False, "text": NOT_SAVED,
                                           "problems": ["odd.dcf: paths/data is missing."]})

    def test_import_refuses_no_file_a_big_file_another_folder_and_a_bad_name(self):
        cases = [
            ({}, NO_FILE),
            ({"file": self.upload(content=b"x" * (profile_views.MAX_UPLOAD + 1))}, TOO_BIG),
            ({"file": self.upload(), "to": "system"}, FOLDER_TEXT),
            ({"file": self.upload(), "name": "a\rb"}, CONTROL.format(what="The name")),
        ]
        for fields, error in cases:
            response = self.post("/profile/import/", fields)
            self.assertEqual(response.status_code, 400, fields)
            self.assertEqual(response.json(), {"error": error})
        self.assertEqual(self.fake.calls(), [])

    # ---- [new profile] from the default profile ----------------------------------------

    def new_profile_dialog(self, text):
        return re.search(r'<dialog id="launcher_profile_import".*?</dialog>', text, re.S).group(0)

    def source(self, dialog, which):
        return re.search(rf'<input id="launcher_profile_import_source_{which}"[^>]*>',
                         dialog).group(0)

    def test_new_profile_starts_from_the_default_profile_unless_a_file_is_chosen(self):
        dialog = self.new_profile_dialog(self.client.get(page_url(MINE)).content.decode())
        self.assertIn(">New profile</h5>", dialog)
        self.assertIn("Start from", dialog)
        # the default profile (the admin's) is chosen, a file is the other
        # choice, in that order
        self.assertEqual(re.findall(r'name="source"[^>]*value="([^"]+)"', dialog),
                         ["default", "file"])
        default = self.source(dialog, "default")
        self.assertIn(" checked", default)
        self.assertNotIn("disabled", default)
        self.assertNotIn(" checked", self.source(dialog, "file"))
        self.assertInHTML(
            '<label class="form-check-label" for="launcher_profile_import_source_default">'
            f"The default profile (the admin's) (<code>{DEFAULT}</code>)</label>", dialog)
        self.assertInHTML(
            '<label class="form-check-label" for="launcher_profile_import_source_file">'
            "A profile file</label>", dialog)
        # the file box shows only once a file is the choice
        block = re.search(r'<div[^>]*data-launcher-profile-file[^>]*>', dialog).group(0)
        self.assertIn(" hidden", block)
        self.assertIn('name="file" type="file"', dialog)
        self.assertIn(">Create</button>", dialog)

    def test_new_profile_offers_only_a_file_when_no_default_profile_is_listed(self):
        # the installer's profile is not listed: a file is the only choice
        rows = [item for item in canned("profile-list") if item["name"] != "default"]
        self.fake.set("profile-list", out=json.dumps(rows))
        dialog = self.new_profile_dialog(self.client.get(page_url(MINE)).content.decode())
        default = self.source(dialog, "default")
        self.assertIn(" disabled", default)
        self.assertNotIn(" checked", default)
        self.assertIn(" checked", self.source(dialog, "file"))
        self.assertIn("The default profile (the admin's) - none is listed", dialog)
        block = re.search(r'<div[^>]*data-launcher-profile-file[^>]*>', dialog).group(0)
        self.assertNotIn("hidden", block)
        # a profile an account named default is not the admin's
        rows.append({"name": "default", "kind": "user", "label": "default (User)",
                     "path": "/Users/someone/Library/Application Support/RAVE/profiles/default.dcf",
                     "writable": True})
        self.fake.set("profile-list", out=json.dumps(rows))
        dialog = self.new_profile_dialog(self.client.get(page_url(MINE)).content.decode())
        self.assertIn(" disabled", self.source(dialog, "default"))
        # with no profile at all, too
        Profile.objects.all().delete()
        self.fake.set("profile-list", out="[]")
        dialog = self.new_profile_dialog(self.client.get("/admin-tools/").content.decode())
        self.assertIn(" disabled", self.source(dialog, "default"))
        self.assertIn(" checked", self.source(dialog, "file"))

    def test_new_from_the_default_copies_the_default_profile_under_the_name(self):
        made = "/Users/someone/Library/Application Support/RAVE/profiles/lab3.dcf"
        self.fake.set("profile-set", out=saved(made))
        # what the page showed, and any change typed on it, is not part of it
        response = self.post("/profile/new/", {
            "name": " lab3 ", "to": "user", "path": MINE, "field:paths/data": "/elsewhere",
            "overwrite": "1"})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"saved": True, "path": made, "redirect": page_url(made)})
        self.assertEqual(self.fake.calls(), [
            ["profile", "set", DEFAULT, "--as=lab3", "--to=user", "--json"],
            ["profile", "list", "--json"],
        ])
        # the page it opens says so
        response = self.client.get(page_url(MINE))
        self.assertEqual(page_messages(response), [{"level": "success", "text": f"Saved {made}."}])
        # into the application's folder; the account's own when none is named
        self.post("/profile/new/", {"name": "shared", "to": "application"})
        self.assertEqual(self.last_call(), ["profile", "list", "--json"])
        self.assertIn(["profile", "set", DEFAULT, "--as=shared", "--to=application", "--json"],
                      self.fake.calls())
        self.post("/profile/new/", {"name": "own"})
        self.assertIn(["profile", "set", DEFAULT, "--as=own", "--to=user", "--json"],
                      self.fake.calls())

    def test_new_from_the_default_answers_why_nothing_was_saved(self):
        self.fake.set("profile-set", out=json.dumps({"path": DEFAULT, "saved": False, "problems": [
            "lab exists already. Choose another name."]}), status=1)
        response = self.post("/profile/new/", {"name": "lab"})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {
            "saved": False, "text": NOT_SAVED,
            "problems": ["lab exists already. Choose another name."]})
        # nothing changed: the profiles are not listed again
        self.assertEqual(len(self.fake.calls()), 1)
        # `rave` failing without an answer (the default profile's file is gone)
        self.fake.set("profile-set", out="", err="rave profile: no profile file at /x\n",
                      status=1)
        response = self.post("/profile/new/", {"name": "lab"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": "rave profile: no profile file at /x"})

    def test_new_from_the_default_refuses_no_name_another_folder_and_a_bad_name(self):
        cases = [
            ({}, NO_NAME),
            ({"name": "   "}, NO_NAME),
            ({"name": "x", "to": "system"}, FOLDER_TEXT),
            ({"name": "a\nb"}, CONTROL.format(what="The name")),
        ]
        for fields, error in cases:
            response = self.post("/profile/new/", fields)
            self.assertEqual(response.status_code, 400, fields)
            self.assertEqual(response.json(), {"error": error})
        self.assertEqual(self.fake.calls(), [])

    def test_new_from_the_default_needs_the_default_profile_to_be_listed(self):
        # the installer's profile is the first application profile named
        # default; without it there is nothing to copy
        Profile.objects.filter(path=DEFAULT).delete()
        response = self.post("/profile/new/", {"name": "lab3"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": NO_DEFAULT})
        Profile.objects.filter(path=MINE).update(name="default")
        self.assertEqual(self.post("/profile/new/", {"name": "lab3"}).json(), {"error": NO_DEFAULT})
        self.assertEqual(self.fake.calls(), [])
        # two application profiles named default: the first listed is the
        # installer's (`rave profile list` puts it first)
        Profile.objects.create(position=-1, name="default", kind="application",
                               label="default (Application)", path=DEFAULT, writable=False)
        Profile.objects.filter(path=LAB).update(name="default")
        self.fake.set("profile-set", out=saved("/x/lab3.dcf"))
        self.post("/profile/new/", {"name": "lab3"})
        self.assertEqual(self.fake.calls()[0],
                         ["profile", "set", DEFAULT, "--as=lab3", "--to=user", "--json"])

    def test_name_from_file_makes_the_name_rave_would(self):
        self.assertEqual(name_from_file("lab.dcf"), "lab")
        self.assertEqual(name_from_file("My Lab.DCF"), "My-Lab")
        self.assertEqual(name_from_file("C:\\fake path\\_old profile.dcf"), "old-profile")
        self.assertEqual(name_from_file("/a/b/rave.dcf.txt"), "rave.dcf.txt")
        self.assertEqual(name_from_file("..."), "")
        self.assertEqual(name_from_file(""), "")
