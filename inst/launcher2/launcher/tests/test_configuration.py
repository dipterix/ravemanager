"""Tests of the Configuration page: launcher/config_views.py, its routes,
its templates, and Restart and the old /settings/ address.

`rave` is the fake: the lists answer their canned files (template-list,
package-list, package-list-python, package-missing, subject-samples,
snippets-status). The test client's requests come from 127.0.0.1: the
owner; alice signs in from another computer, in the enabled group lab
(profile lab); bob is in no group.
"""
import json
import os
import re
import tempfile
from pathlib import Path
from unittest import mock

from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group
from django.test import Client, TestCase, override_settings

from launcher import actions
from launcher import poller as poller_module
from launcher.actions import ActionRunner, action_toast, set_runner
from launcher.auth import owner_user
from launcher.config_views import (
    CONTROL, DASH, NO_NAMES, NO_PROFILE, NO_SECTION, NO_TEMPLATE, NOT_ALLOWED, NOT_SAVED,
    PROFILE_TEXT,
)
from launcher.dcf import DcfFile, LauncherSettings
from launcher.forms import SAVED
from launcher.models import (
    Action, Fact, GroupSettings, ItemPermission, Profile, UserPermission, UserSettings,
)
from launcher.poller import set_poller
from launcher.tests.fakes import canned, make_fake_rave
from launcher.tests.test_views import FakePoller, RecordingExecutor

User = get_user_model()

REMOTE = "203.0.113.7"
DEFAULT = "/Applications/rave/profiles/rave.dcf"
LAB = "/Applications/rave/profiles/lab.dcf"
MINE = "/Users/someone/Library/Application Support/RAVE/profiles/mine.dcf"
SECTIONS = ("subjects", "snippets", "templates", "r", "python")


def section_url(name, path=None):
    return f"/configuration/section/{name}/" + ("" if path is None else f"?path={path}")


class ConfigurationTests(TestCase):
    def setUp(self):
        tmp = self.enterContext(tempfile.TemporaryDirectory(prefix="home with space "))
        self.data = Path(tmp) / "launcher data"
        self.data.mkdir()
        self.fake = make_fake_rave(tmp)
        self.enterContext(mock.patch.dict(os.environ, self.fake.env))
        self.enterContext(override_settings(RAVE_COMMAND=self.fake.path, DATA_DIR=self.data))
        self.addCleanup(set_poller, poller_module._poller)
        self.addCleanup(set_runner, actions._runner)
        set_poller(FakePoller())
        self.executor = RecordingExecutor()
        set_runner(ActionRunner(executor=self.executor, on_done=lambda action: None))
        self.alice = User.objects.create_user("alice", password="pw")
        self.bob = User.objects.create_user("bob", password="pw")
        lab = Group.objects.create(name="lab")
        GroupSettings.objects.create(group=lab, profile=LAB, enabled=True)
        self.alice.groups.add(lab)
        self.owner = owner_user()
        for position, item in enumerate(canned("profile-list")):
            Profile.objects.create(position=position, **item)
        Fact.write("info", canned("info"))

    def remote(self, user=None):
        client = Client(REMOTE_ADDR=REMOTE)
        client.force_login(user or self.alice)
        return client

    def words(self, response):
        """The words of the Action a 202 answer names."""
        return json.loads(Action.objects.get(pk=response.json()["action"]).words)

    def html(self, response):
        self.assertEqual(response.status_code, 200, response.content)
        return response.json()["html"]

    # ---- the page -------------------------------------------------------------------

    def test_the_owner_has_every_card_the_menu_and_launcher_settings(self):
        response = self.client.get("/configuration/")
        self.assertEqual(response.status_code, 200)
        text = response.content.decode()
        # each card reads its content later: the page runs no rave
        self.assertEqual(re.findall(r'data-launcher-section="([^"]+)"', text), list(SECTIONS))
        self.assertEqual(self.fake.calls(), [])
        self.assertContains(response, "Reading the list...", count=5)
        # the menu of every listed profile, the first one chosen
        menu = re.search(r'<select id="launcher_config_profile".*?</select>', text, re.S).group(0)
        self.assertEqual(re.findall(r'<option value="([^"]*)"', menu), [DEFAULT, LAB, MINE])
        self.assertInHTML(f'<option value="{DEFAULT}" selected>default (Application)</option>',
                          menu)
        self.assertIn(f'data-launcher-path="{DEFAULT}"', text)
        update = re.search(r'<button[^>]*data-launcher-config="update_rave"[^>]*>', text).group(0)
        self.assertNotIn("aria-disabled", update)
        # Launcher settings: the fields of settings.dcf and the default
        # profile, their help as tooltips; Save, then Restart
        self.assertContains(response, 'id="launcher_settings"')
        self.assertContains(response, "Launcher settings (admin)")
        names = re.findall(r'<(?:input|select) [^>]*name="([^"]+)"',
                           re.search(r'<form id="launcher_settings_form".*?</form>', text,
                                     re.S).group(0))
        self.assertEqual(names, [*LauncherSettings.DEFAULTS, "default_profile"])
        self.assertContains(response, 'title="Empty: a free port, picked at the next start and'
                                      ' kept here."')
        buttons = re.search(r'<div class="launcher-settings-buttons">.*?</div>', text, re.S).group(0)
        self.assertEqual(re.findall(r">(Save|Restart)</button>", buttons), ["Save", "Restart"])
        self.assertNotIn("aria-disabled", buttons)
        self.assertNotIn("SecretKey", text)
        # the nav: Configuration is this page; Settings is gone
        self.assertInHTML('<li class="shidashi-nav-item active"><a href="/configuration/"'
                          ' class="shidashi-nav-link" title="Configuration"><i class="nav-icon'
                          ' fas fa-gear" aria-hidden="true"></i><span>Configuration</span></a>'
                          '</li>', text)
        self.assertNotContains(response, 'href="/settings/"')
        # no line in the page says anything: toasts do
        self.assertNotContains(response, "alert")

    def test_the_path_and_the_default_profile_choose_the_owner_s_profile(self):
        text = self.client.get(f"/configuration/?path={LAB}").content.decode()
        self.assertInHTML(f'<option value="{LAB}" selected>lab (Application)</option>', text)
        text = self.client.get("/configuration/?path=/nowhere.dcf").content.decode()
        self.assertIn(f'data-launcher-path="{DEFAULT}"', text)
        UserSettings.objects.create(user=self.owner, default_profile=MINE)
        text = self.client.get("/configuration/").content.decode()
        self.assertIn(f'data-launcher-path="{MINE}"', text)

    def test_a_remote_person_configures_their_own_profile_and_sees_no_launcher_settings(self):
        response = self.remote().get(f"/configuration/?path={MINE}")
        self.assertEqual(response.status_code, 200)
        text = response.content.decode()
        # their profile as text, whatever the address asks
        self.assertNotContains(response, 'id="launcher_config_profile"')
        self.assertIn(f'data-launcher-path="{LAB}"', text)
        self.assertContains(response, "lab (Application)")
        self.assertEqual(re.findall(r'data-launcher-section="([^"]+)"', text), list(SECTIONS))
        # the admin items show, and their buttons say why they do not run
        update = re.search(r'<button[^>]*data-launcher-config="update_rave"[^>]*>', text).group(0)
        self.assertIn(f'aria-disabled="true" title="{NOT_ALLOWED}"', update)
        self.assertNotContains(response, 'id="launcher_settings"')
        self.assertNotContains(response, "Restart")
        self.assertNotContains(response, "default_profile")
        self.assertContains(response, 'href="/configuration/"')

    def test_a_card_a_person_may_not_read_is_left_out(self):
        UserPermission.objects.create(user=self.alice, item="config.r_packages", mode=0)
        UserPermission.objects.create(user=self.alice, item="config.snippets", mode=0o333)
        text = self.remote().get("/configuration/").content.decode()
        self.assertEqual(re.findall(r'data-launcher-section="([^"]+)"', text),
                         ["subjects", "templates", "python"])
        self.assertNotIn("Update RAVE", text)
        self.assertNotIn("R packages", text)

    def test_launcher_settings_shown_to_someone_who_may_only_read_it(self):
        ItemPermission.objects.create(item="launcher.settings", mode=0o744)
        response = self.remote().get("/configuration/")
        text = response.content.decode()
        self.assertContains(response, 'id="launcher_settings"')
        buttons = re.search(r'<div class="launcher-settings-buttons">.*?</div>', text, re.S).group(0)
        self.assertEqual(buttons.count(f'aria-disabled="true" title="{NOT_ALLOWED}"'), 2)
        # never the default profile: allowed_profile() trusts it
        self.assertNotContains(response, "default_profile")

    def test_someone_without_an_enabled_group_has_no_profile_to_configure(self):
        response = self.remote(self.bob).get("/configuration/")
        self.assertEqual(response.status_code, 200)
        text = response.content.decode()
        # only Code snippets is not about a profile
        self.assertEqual(re.findall(r'data-launcher-section="([^"]+)"', text), ["snippets"])
        self.assertContains(response, NO_PROFILE)
        update = re.search(r'<button[^>]*data-launcher-config="update_rave"[^>]*>', text).group(0)
        self.assertIn("aria-disabled", update)
        response = self.remote(self.bob).get(section_url("templates", LAB))
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": NO_PROFILE})

    def test_the_old_settings_address_opens_the_card(self):
        response = self.client.get("/settings/")
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], "/configuration/#launcher_settings")

    # ---- the cards' content --------------------------------------------------------------

    def test_each_card_reads_its_lists_with_the_profile(self):
        expected = {
            "subjects": [["subject", "samples", "--json"]],
            "snippets": [["snippets", "status", "--json"]],
            "templates": [[f"--profile={LAB}", "template", "list", "--json"]],
            "r": [[f"--profile={LAB}", "package", "list", "--json"],
                  [f"--profile={LAB}", "package", "missing", "--json"]],
            "python": [[f"--profile={LAB}", "package", "list", "--python", "--json"]],
        }
        for name, calls in expected.items():
            with self.subTest(name=name):
                before = len(self.fake.calls())
                response = self.client.get(section_url(name, LAB))
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.json()["notes"], [])
                self.assertEqual(self.fake.calls()[before:], calls)

    def test_add_new_subjects_offers_the_samples_and_three_methods(self):
        html = self.html(self.client.get(section_url("subjects", LAB)))
        self.assertIn('data-launcher-config-form="add_subject"', html)
        self.assertEqual(re.findall(r'<option value="([^"]+)"></option>', html),
                         ["DemoSubject", "yael_demo_001"])
        self.assertEqual(re.findall(r'data-launcher-method="([^"]+)"', html),
                         ["sample", "archive", "openneuro"])
        # only the sample's field is sent at first
        self.assertEqual(len(re.findall(r"<input [^>]*disabled>", html)), 4)
        self.assertNotIn("aria-disabled", html)

    def test_code_snippets_offers_the_shared_folder_when_rave_says_so(self):
        html = self.html(self.client.get(section_url("snippets")))
        self.assertIn('data-launcher-config="update_snippets"', html)
        self.assertIn('data-launcher-config="use_shared_snippets"', html)
        status = canned("snippets-status")
        status["offered"] = False
        self.fake.set("snippets-status", out=json.dumps(status))
        html = self.html(self.client.get(section_url("snippets")))
        self.assertNotIn("use_shared_snippets", html)
        # alice sees it; its button says why it does not run
        html = self.html(self.remote().get(section_url("snippets")))
        self.assertIn(f'aria-disabled="true" title="{NOT_ALLOWED}"', html)

    def test_templates_list_both_kinds_with_their_buttons(self):
        html = self.html(self.client.get(section_url("templates", LAB)))
        rows = dict(re.findall(r"<tr>\s*<td><code>([^<]+)</code></td>\s*<td>(.*?)</td>", html, re.S))
        self.assertEqual(rows, {
            "N27": "installed",
            "fsaverage": "not installed",
            "cvs_avg35_inMNI152": '<span class="badge text-bg-success">default</span>',
            "bert": "not installed",
            "mni_icbm152_nlin_asym_09a": "not installed",
            "mni_icbm152_nlin_asym_09b": "installed",
        })
        self.assertIn('data-launcher-config="make_default" data-launcher-name="N27"', html)
        self.assertIn('data-launcher-config="add_template" data-launcher-name="fsaverage"'
                      ' data-launcher-kind="threebrain"', html)
        self.assertIn('data-launcher-config="add_template"'
                      ' data-launcher-name="mni_icbm152_nlin_asym_09a" data-launcher-kind="ants"',
                      html)
        self.assertEqual(html.count('data-launcher-config="add_template"'), 3)
        # alice adds templates; Make default is the owner's
        html = self.html(self.remote().get(section_url("templates", LAB)))
        add = re.search(r'<button[^>]*data-launcher-name="fsaverage"[^>]*>', html).group(0)
        self.assertNotIn("aria-disabled", add)
        default = re.search(r'<button[^>]*data-launcher-config="make_default"[^>]*>', html).group(0)
        self.assertIn(f'aria-disabled="true" title="{NOT_ALLOWED}"', default)

    def test_only_names_that_start_with_a_letter_are_templates(self):
        # the folders an unzipped archive or Finder leave in the templates'
        # folder are not templates
        listed = canned("template-list")
        listed["threebrain"]["installed"] += ["__MACOSX", ".DS_Store", "_tmp", "2024"]
        listed["threebrain"]["offered"] += ["__MACOSX"]
        listed["ants"]["installed"] += ["__MACOSX"]
        self.fake.set("template-list", out=json.dumps(listed))
        html = self.html(self.client.get(section_url("templates", LAB)))
        names = re.findall(r"<tr>\s*<td><code>([^<]+)</code></td>", html)
        self.assertEqual(names, ["N27", "fsaverage", "cvs_avg35_inMNI152", "bert",
                                 "mni_icbm152_nlin_asym_09a", "mni_icbm152_nlin_asym_09b"])
        for name in ("__MACOSX", "DS_Store", "_tmp", "2024"):
            self.assertNotIn(name, html)

    def test_r_packages_list_the_library_and_what_to_reinstall(self):
        html = self.html(self.client.get(section_url("r", LAB)))
        self.assertIn("3 packages in <code>/Applications/rave/r4.6/library</code>"
                      " (shared by all accounts)", html)
        self.assertIn("<tr><td>ravecore</td><td>0.1.2</td></tr>", html)
        self.assertIn('data-launcher-config="reinstall" data-launcher-names="r-ggplot2 py-nibabel"',
                      html)
        self.assertIn("Reinstall 2 packages", html)
        self.assertIn('data-launcher-config-form="install_r"', html)
        missing = canned("package-missing")
        missing["missing"][1]["waits_for_python"] = True
        self.fake.set("package-missing", out=json.dumps(missing))
        html = self.html(self.client.get(section_url("r", LAB)))
        self.assertIn('data-launcher-names="r-ggplot2"', html)
        self.assertIn("Waiting for RAVE's Python environment: <code>py-nibabel</code>", html)

    def test_a_locked_target_disables_its_buttons_with_the_reason(self):
        listed = canned("package-list")
        listed.update(locked=True, lock_reason="Only an administrator can change it.")
        self.fake.set("package-list", out=json.dumps(listed))
        html = self.html(self.client.get(section_url("r", LAB)))
        self.assertEqual(html.count('aria-disabled="true" title="Only an administrator can'
                                    ' change it."'), 2)
        # no Python: the reason in place of the list
        self.fake.set("package-list-python", out=json.dumps({
            "kind": "python", "target": "", "shared": False, "locked": True,
            "lock_reason": "RAVE has no Python environment.", "packages": []}))
        html = self.html(self.client.get(section_url("python", LAB)))
        self.assertNotIn("<table", html)
        self.assertIn("RAVE has no Python environment.", html)
        self.assertIn('aria-disabled="true" title="RAVE has no Python environment."', html)

    def test_python_packages_name_their_installer(self):
        html = self.html(self.client.get(section_url("python", LAB)))
        self.assertIn("2 packages in <code>/Applications/rave/ExternBin/conda/envs/rave</code>",
                      html)
        self.assertIn("<tr><td>antspyx</td><td>0.6.3</td><td>pip</td></tr>", html)
        self.assertIn('<option value="conda" selected>conda</option>', html)

    def test_what_a_list_could_not_read_is_a_note_not_part_of_the_card(self):
        listed = canned("template-list")
        listed["threebrain"]["problem"] = "threeBrain cannot be loaded."
        listed["ants"]["problem"] = "rpyANTs cannot be loaded."
        self.fake.set("template-list", out=json.dumps(listed))
        response = self.client.get(section_url("templates", LAB))
        self.assertEqual(response.json()["notes"],
                         ["threeBrain cannot be loaded.", "rpyANTs cannot be loaded."])
        self.assertNotIn("cannot be loaded", response.json()["html"])
        self.fake.set("subject-samples", out=json.dumps(
            {"samples": [], "problem": "ravecore cannot be loaded."}))
        response = self.client.get(section_url("subjects", LAB))
        self.assertEqual(response.json()["notes"], ["ravecore cannot be loaded."])

    def test_a_card_that_cannot_be_read_says_why(self):
        response = self.client.get(section_url("nothing", LAB))
        self.assertEqual((response.status_code, response.json()), (404, {"error": NO_SECTION}))
        # not allowed, or not this person's profile: rave is not asked
        UserPermission.objects.create(user=self.alice, item="config.r_packages", mode=0)
        response = self.remote().get(section_url("r", LAB))
        self.assertEqual((response.status_code, response.json()), (403, {"error": NOT_ALLOWED}))
        response = self.remote().get(section_url("templates", MINE))
        self.assertEqual((response.status_code, response.json()), (400, {"error": NO_PROFILE}))
        for path in (None, "/nowhere.dcf"):
            response = self.client.get(section_url("templates", path))
            self.assertEqual((response.status_code, response.json()),
                             (400, {"error": PROFILE_TEXT}))
        self.assertEqual(self.fake.calls(), [])
        # rave fails, or prints no object
        self.fake.set("template-list", err="Error: no threeBrain\n", status=1)
        response = self.client.get(section_url("templates", LAB))
        self.assertEqual(response.status_code, 502)
        self.assertTrue(response.json()["error"].startswith("The list could not be read: "))
        self.assertIn("no threeBrain", response.json()["error"])
        self.fake.set("subject-samples", out="[]")
        response = self.client.get(section_url("subjects", LAB))
        self.assertEqual(response.status_code, 502)
        self.assertIn("printed something that is not an object", response.json()["error"])
        # GET only
        self.assertEqual(self.client.post(section_url("snippets")).status_code, 405)

    # ---- the buttons ------------------------------------------------------------------------

    def test_each_action_starts_its_job_for_the_profile_with_its_owner_and_client(self):
        tail = [f"--owner={self.owner.username}", "--client=127.0.0.1", "--json"]
        cases = [
            ({"action": "add_subject", "method": "sample", "what": " DemoSubject "},
             ["--type=add_subject", "--method=native", "DemoSubject"]),
            ({"action": "add_subject", "method": "archive", "what": "/data/sub 1.zip"},
             ["--type=add_subject", "--method=native", "/data/sub 1.zip"]),
            ({"action": "add_subject", "method": "openneuro", "accession": "ds000001",
              "subjects": "sub-01,sub-02", "tag": "1.0.0"},
             ["--type=add_subject", "--method=openneuro", "ds000001", "--subjects=sub-01,sub-02",
              "--tag=1.0.0"]),
            ({"action": "add_subject", "method": "openneuro", "accession": "ds000001",
              "subjects": "", "tag": ""},
             ["--type=add_subject", "--method=openneuro", "ds000001"]),
            ({"action": "add_template", "name": "fsaverage", "kind": "threebrain"},
             ["--type=add_template", "fsaverage"]),
            ({"action": "add_template", "name": "mni_icbm152_nlin_asym_09a", "kind": "ants"},
             ["--type=add_template", "ants-mni_icbm152_nlin_asym_09a"]),
            ({"action": "install_r", "names": "ggplot2, user/repo@ref  r-dplyr"},
             ["--type=install", "r-ggplot2", "r-user/repo@ref", "r-dplyr"]),
            ({"action": "install_python", "names": "nibabel py-h5py", "via": "conda"},
             ["--type=install", "py-nibabel", "py-h5py"]),
            ({"action": "install_python", "names": "antspyx pip-x", "via": "pip"},
             ["--type=install", "pip-antspyx", "pip-x"]),
            ({"action": "reinstall", "name": ["r-ggplot2", "py-nibabel"]},
             ["--type=install", "r-ggplot2", "py-nibabel"]),
            ({"action": "update_rave"}, ["--type=update"]),
        ]
        for fields, words in cases:
            with self.subTest(fields=fields):
                response = self.client.post("/configuration/run/", {**fields, "path": LAB})
                self.assertEqual(response.status_code, 202, response.content)
                self.assertEqual(response.json()["text"], "Starting...")
                self.assertEqual(self.words(response),
                                 [f"--profile={LAB}", "job", "start", *words, *tail])
                row = Action.objects.get(pk=response.json()["action"])
                self.assertEqual((row.kind, row.target, row.user), ("job", fields["action"],
                                                                    self.owner))
        # the snippets are the account's, not a profile's
        for action in ("update_snippets", "use_shared_snippets"):
            response = self.client.post("/configuration/run/", {"action": action})
            self.assertEqual(response.status_code, 202)
            self.assertEqual(self.words(response),
                             ["job", "start", f"--type={action}", *tail])
        self.assertEqual(len(self.executor.calls), len(cases) + 2)
        self.assertEqual(self.fake.calls(), [])

    def test_alice_runs_normal_items_on_her_profile_only(self):
        client = self.remote()
        response = client.post("/configuration/run/",
                               {"action": "add_template", "name": "N27", "path": LAB})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), [
            f"--profile={LAB}", "job", "start", "--type=add_template", "N27", "--owner=alice",
            f"--client={REMOTE}", "--json"])
        response = client.post("/configuration/run/",
                               {"action": "add_template", "name": "N27", "path": MINE})
        self.assertEqual((response.status_code, response.json()), (400, {"error": NO_PROFILE}))
        for fields in ({"action": "update_rave"}, {"action": "install_r", "names": "x"},
                       {"action": "update_snippets"}, {"action": "reinstall", "name": "r-x"}):
            response = client.post("/configuration/run/", {**fields, "path": LAB})
            self.assertEqual((response.status_code, response.json()),
                             (403, {"error": NOT_ALLOWED}), fields)
        # a row of 0777 gives her R packages, not Python's
        UserPermission.objects.create(user=self.alice, item="config.r_packages", mode=0o777)
        response = client.post("/configuration/run/",
                               {"action": "reinstall", "name": "r-ggplot2", "path": LAB})
        self.assertEqual(response.status_code, 202)
        response = client.post("/configuration/run/", {"action": "reinstall", "path": LAB,
                                                       "name": ["r-ggplot2", "py-nibabel"]})
        self.assertEqual((response.status_code, response.json()), (403, {"error": NOT_ALLOWED}))
        self.assertEqual(Action.objects.count(), 2)

    def test_words_that_are_not_safe_to_pass_are_refused(self):
        cases = [
            ({"action": "nothing"}, "There is no such action."),
            ({"action": "add_subject", "method": "ftp", "what": "x"},
             "Choose a method: sample data or URL, OpenNeuro, or a subject archive."),
            ({"action": "add_subject", "method": "sample", "what": "-rf"},
             DASH.format(what="The subject")),
            ({"action": "add_subject", "method": "sample", "what": "a\nb"},
             CONTROL.format(what="The subject")),
            ({"action": "add_subject", "method": "openneuro", "accession": "ds1",
              "subjects": "--all"}, DASH.format(what="Subjects")),
            ({"action": "add_template", "name": "", "kind": "ants"}, NO_TEMPLATE),
            ({"action": "add_template", "name": "--x"}, DASH.format(what="The template")),
            ({"action": "install_r", "names": " , "}, NO_NAMES),
            ({"action": "install_r", "names": "ggplot2 --force"}, DASH.format(what="--force")),
            ({"action": "install_python", "names": "a\x00b"}, CONTROL.format(what="The names")),
            ({"action": "reinstall"}, NO_NAMES),
            ({"action": "reinstall", "name": "ggplot2"},
             "ggplot2 is not a package to install again."),
        ]
        for fields, error in cases:
            with self.subTest(fields=fields):
                response = self.client.post("/configuration/run/", {**fields, "path": LAB})
                self.assertEqual((response.status_code, response.json()), (400, {"error": error}))
        response = self.client.post("/configuration/run/", {"action": "update_rave"})
        self.assertEqual((response.status_code, response.json()), (400, {"error": PROFILE_TEXT}))
        self.assertEqual(Action.objects.count(), 0)
        self.assertEqual(self.client.get("/configuration/run/").status_code, 405)

    def test_a_job_s_toast_says_it_started_or_waits(self):
        job = {"job": "job-261217-100000-AAAA", "title": "Install r-ggplot2", "status": "running"}
        row = Action(kind="job", target="install_r", status="done", output=json.dumps(job))
        self.assertEqual(action_toast(row), (
            "info", "Install r-ggplot2 (job-261217-100000-AAAA) started. Its log is in Terminal."))
        job["status"] = "queued"
        row.output = json.dumps(job)
        self.assertEqual(action_toast(row), (
            "info", "Install r-ggplot2 (job-261217-100000-AAAA) waits for the jobs before it."))
        row.status, row.output = "failed", "<r-x> is not a package."
        self.assertEqual(action_toast(row), ("danger", "<r-x> is not a package."))

    # ---- Make default -------------------------------------------------------------------------

    def test_make_default_sets_the_profile_s_template_brain(self):
        self.fake.set("profile-set", out=json.dumps({"path": LAB, "saved": True, "problems": []}))
        response = self.client.post("/configuration/make-default/", {"path": LAB, "name": "N27"})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {
            "saved": True, "text": "N27 is the default template brain of lab (Application) now."})
        self.assertEqual(self.fake.calls(), [
            ["profile", "set", LAB, "threeBrain/template_subject=N27", "--json"]])
        # problems: nothing saved, and why
        self.fake.set("profile-set", out=json.dumps(
            {"path": LAB, "saved": False, "problems": ["paths/data: /x cannot be made."]}),
            status=1)
        response = self.client.post("/configuration/make-default/", {"path": LAB, "name": "N27"})
        self.assertEqual(response.json(), {"saved": False, "text": NOT_SAVED,
                                           "problems": ["paths/data: /x cannot be made."]})
        # rave fails without an answer
        self.fake.set("profile-set", out="", err="Error: boom\n", status=1)
        response = self.client.post("/configuration/make-default/", {"path": LAB, "name": "N27"})
        self.assertEqual(response.status_code, 400)
        self.assertIn("boom", response.json()["error"])

    def test_make_default_is_the_owner_s_and_needs_a_name_and_a_listed_profile(self):
        calls = len(self.fake.calls())
        response = self.remote().post("/configuration/make-default/", {"path": LAB, "name": "N27"})
        self.assertEqual((response.status_code, response.json()), (403, {"error": NOT_ALLOWED}))
        response = self.client.post("/configuration/make-default/", {"path": LAB, "name": " "})
        self.assertEqual((response.status_code, response.json()), (400, {"error": NO_TEMPLATE}))
        response = self.client.post("/configuration/make-default/",
                                    {"path": "/nowhere.dcf", "name": "N27"})
        self.assertEqual((response.status_code, response.json()), (400, {"error": PROFILE_TEXT}))
        self.assertEqual(len(self.fake.calls()), calls)
        self.assertEqual(self.client.get("/configuration/make-default/").status_code, 405)

    # ---- Launcher settings (admin) ---------------------------------------------------------------

    def settings_values(self, **changes):
        values = {"Name": "Lab Launcher", "Host": "0.0.0.0", "Port": "18765",
                  "AllowedHosts": "lab.example.org, 10.0.0.5", "Threads": "4",
                  "SessionMaxDays": "3", "LogKeepDays": "10", "OpenBrowser": "no",
                  "Debug": "no", "default_profile": LAB}
        values.update(changes)
        return values

    def test_save_writes_settings_dcf_and_the_owner_s_default_profile(self):
        settings_dcf = self.data / "settings.dcf"
        DcfFile(settings_dcf).write({"Name": "Old Name", "Port": "18001", "SecretKey": "k" * 60,
                                     "Extra": "kept"})
        page = self.client.get("/configuration/")
        self.assertContains(page, 'value="Old Name"')
        self.assertContains(page, 'value="18001"')
        self.assertNotContains(page, "k" * 60)
        before = settings_dcf.read_bytes()
        response = self.client.post("/configuration/settings/",
                                    self.settings_values(Threads="0", Port="80"))
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": NOT_SAVED, "errors": {
            "Port": ["Port must be empty, or a number from 1024 to 65535."],
            "Threads": ["Threads must be a number from 1 to 64."]}})
        self.assertEqual(settings_dcf.read_bytes(), before)
        self.assertFalse(UserSettings.objects.exists())
        response = self.client.post("/configuration/settings/", self.settings_values())
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"text": SAVED})
        values = self.settings_values()
        self.assertEqual(DcfFile(settings_dcf).read(), {
            **{name: values[name] for name in LauncherSettings.DEFAULTS},
            "SecretKey": "k" * 60, "Extra": "kept"})
        self.assertEqual(UserSettings.objects.get(user=self.owner).default_profile, LAB)
        self.assertContains(self.client.get("/configuration/"), 'value="Lab Launcher"')
        self.assertEqual(self.client.get("/configuration/settings/").status_code, 405)

    def test_a_settings_file_that_cannot_be_written_is_said(self):
        with mock.patch("launcher.forms.LauncherSettings.update",
                        side_effect=OSError("Read-only file system")):
            response = self.client.post("/configuration/settings/", self.settings_values())
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {
            "error": "The settings were not saved: Read-only file system", "errors": {}})

    def test_save_is_refused_without_the_right_and_never_sets_another_s_default_profile(self):
        settings_dcf = self.data / "settings.dcf"
        response = self.remote().post("/configuration/settings/", self.settings_values())
        self.assertEqual((response.status_code, response.json()), (403, {"error": NOT_ALLOWED}))
        ItemPermission.objects.create(item="launcher.settings", mode=0o744)
        response = self.remote().post("/configuration/settings/", self.settings_values())
        self.assertEqual(response.status_code, 403)
        self.assertFalse(settings_dcf.exists())
        # given the right, alice saves the settings, but her default profile
        # (which allowed_profile() trusts) stays hers to be given
        UserPermission.objects.create(user=self.alice, item="launcher.settings", mode=0o777)
        response = self.remote().post("/configuration/settings/",
                                      self.settings_values(default_profile=MINE))
        self.assertEqual(response.json(), {"text": SAVED})
        self.assertTrue(settings_dcf.exists())
        self.assertFalse(UserSettings.objects.filter(user=self.alice).exists())
        # and Restart is hers too
        with mock.patch("launcher.lifecycle.request_exit") as request_exit:
            response = self.remote().post("/configuration/restart/")
        self.assertEqual(response.status_code, 202)
        request_exit.assert_called_once_with(75)

    # ---- the admin pages ------------------------------------------------------------------------

    def test_the_admin_pages_edit_the_permissions(self):
        ItemPermission.objects.create(item="config.update_rave", owner=self.alice, mode=0o744)
        response = self.client.get("/admin/launcher/itempermission/")
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, "0744")
        response = self.client.get(f"/admin/auth/user/{self.alice.pk}/change/")
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, "launcher_permissions-TOTAL_FORMS")
        group = Group.objects.get(name="lab")
        response = self.client.get(f"/admin/auth/group/{group.pk}/change/")
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, "launcher_umasks-TOTAL_FORMS")
        # a umask typed in the group's page: lab's members may run Update RAVE
        # when the item's group is lab
        settings_row = GroupSettings.objects.get(group=group)
        response = self.client.post(f"/admin/auth/group/{group.pk}/change/", {
            "name": "lab",
            "groupsettings-TOTAL_FORMS": "1", "groupsettings-INITIAL_FORMS": "1",
            "groupsettings-0-id": settings_row.pk, "groupsettings-0-group": group.pk,
            "groupsettings-0-profile": LAB, "groupsettings-0-enabled": "on",
            "launcher_umasks-TOTAL_FORMS": "1", "launcher_umasks-INITIAL_FORMS": "0",
            "launcher_umasks-0-item": "config.update_rave", "launcher_umasks-0-umask": "0002",
        })
        self.assertEqual(response.status_code, 302)
        self.assertEqual(group.launcher_umasks.get().umask, 0o002)
        ItemPermission.objects.filter(item="config.update_rave").update(owner=None, group=group,
                                                                        mode=0o774)
        response = self.remote().post("/configuration/run/", {"action": "update_rave",
                                                              "path": LAB})
        self.assertEqual(response.status_code, 202)
