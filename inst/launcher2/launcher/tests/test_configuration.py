"""Tests of the Configuration page: launcher/config_views.py, its routes,
its templates, and the old /settings/ address (Launcher settings and
Restart are in Admin Tools: test_admin_tools.py).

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
    CONTROL, DASH, NO_CONDA, NO_NAMES, NO_PROFILE, NO_RESTART, NO_SECTION, NO_TEMPLATE, NOT_ALLOWED,
    NOT_FAILED, NOT_SAVED, OTHER_PROFILE, PROFILE_TEXT, RUNNING_CHOICE, SESSION_JOB,
    running_choices,
)
from launcher.models import (
    Action, Fact, GroupSettings, ItemPermission, Job, Profile, Session, UserPermission,
    UserSettings,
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

    def job(self, ident, type="install", status="failed", command="", profile=LAB, user=None):
        """A Job row as the poller copies it, of `user` (the owner)."""
        user = user or self.owner
        return Job.objects.create(job=ident, type=type, status=status, command=command,
                                  profile=profile, user=user, owner=user.username,
                                  title=f"{type} {ident}")

    def restart_buttons(self, html):
        """{job id: whether its Restart is enabled} of a table's HTML."""
        found = {}
        for button in re.findall(r'<button[^>]*data-launcher-action="restart-job"[^>]*>', html):
            ident = re.search(r'data-launcher-job="([^"]*)"', button).group(1)
            found[ident] = 'aria-disabled="true"' not in button
        return found

    # ---- the page -------------------------------------------------------------------

    def test_the_owner_has_every_card_and_the_menu(self):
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
        # Launcher settings and Restart live in Admin Tools now
        self.assertNotContains(response, 'id="launcher_settings"')
        self.assertNotContains(response, "Restart")
        self.assertNotIn("SecretKey", text)
        # the nav: Profile is this page; the old Settings page is gone
        self.assertInHTML('<a href="/configuration/" class="nav-link active"'
                          ' title="Profile" aria-current="page"><i class="fas fa-gear"'
                          ' aria-hidden="true"></i><span class="launcher-nav-label">'
                          'Profile</span></a>', text)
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

    def test_the_old_settings_address_opens_the_card_in_admin_tools(self):
        response = self.client.get("/settings/")
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], "/admin-tools/#launcher_settings")
        # the old addresses of Save and Restart are gone
        self.assertEqual(self.client.post("/configuration/settings/").status_code, 404)
        self.assertEqual(self.client.post("/configuration/restart/").status_code, 404)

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
        # conda is the first choice where RAVE has it (not on Linux, below)
        with mock.patch("launcher.system._linux", return_value=False):
            html = self.html(self.client.get(section_url("python", LAB)))
        self.assertIn("2 packages in <code>/Applications/rave/ExternBin/conda/envs/rave</code>",
                      html)
        self.assertIn("<tr><td>antspyx</td><td>0.6.3</td><td>pip</td></tr>", html)
        self.assertIn('<option value="conda" selected>conda</option>', html)

    def test_python_packages_come_from_pypi_alone_on_linux(self):
        def installs(fields, names="nibabel pip-x"):
            return self.client.post("/configuration/run/",
                                    {"action": "install_python", "names": names, "path": LAB,
                                     **fields})

        # RAVE has no conda on Linux (system.python_sources())
        with mock.patch("launcher.system._linux", return_value=True):
            html = self.html(self.client.get(section_url("python", LAB)))
            via = re.search(r'<select name="via".*?</select>', html, re.S).group(0)
            self.assertEqual(re.findall(r'<option value="([^"]*)"', via), ["pip"])
            self.assertIn('<option value="pip" selected>pip</option>', via)
            for fields in ({}, {"via": ""}, {"via": "pip"}, {"via": "something"}):
                with self.subTest(fields=fields):
                    response = installs(fields)
                    self.assertEqual(response.status_code, 202, response.content)
                    self.assertEqual(self.words(response)[3:6],
                                     ["--type=install", "pip-nibabel", "pip-x"])
            refused = installs({"via": "conda"})
            self.assertEqual((refused.status_code, refused.json()), (400, {"error": NO_CONDA}))
            # New job (Apps) offers the same
            page = self.client.get("/apps/").content.decode()
            via = re.search(r'<select id="launcher_job_py_via".*?</select>', page, re.S).group(0)
            self.assertEqual(re.findall(r'<option value="([^"]*)"', via), ["pip"])
        # elsewhere conda first, as before
        with mock.patch("launcher.system._linux", return_value=False):
            html = self.html(self.client.get(section_url("python", LAB)))
            via = re.search(r'<select name="via".*?</select>', html, re.S).group(0)
            self.assertEqual(re.findall(r'<option value="([^"]*)"', via), ["conda", "pip"])
            self.assertEqual(self.words(installs({}, "nibabel"))[3:5],
                             ["--type=install", "py-nibabel"])
            page = self.client.get("/apps/").content.decode()
            via = re.search(r'<select id="launcher_job_py_via".*?</select>', page, re.S).group(0)
            self.assertEqual(re.findall(r'<option value="([^"]*)"', via), ["conda", "pip"])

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
        # via=conda is a choice where RAVE has conda (not on Linux,
        # test_python_packages_come_from_pypi_alone_on_linux)
        not_linux = mock.patch("launcher.system._linux", return_value=False)
        not_linux.start()
        self.addCleanup(not_linux.stop)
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

    def test_a_python_name_with_the_other_ways_prefix_is_installed_under_that_name_with_a_note(self):
        def installs(names, via):
            return self.client.post("/configuration/run/", {"action": "install_python", "names": names,
                                                            "via": via, "path": LAB})

        with mock.patch("launcher.system._linux", return_value=False):
            # pip gets py-h5py as it is, and the answer says so; pip-py-spy names
            # PyPI's py-spy, with no note
            response = installs("py-h5py nibabel pip-py-spy", "pip")
            self.assertEqual(response.status_code, 202, response.content)
            self.assertEqual(self.words(response)[3:7],
                             ["--type=install", "pip-py-h5py", "pip-nibabel", "pip-py-spy"])
            self.assertEqual(response.json()["text"],
                             "Starting... Note: pip looks for a package named py-h5py; without py-, it "
                             "looks for h5py.")
            # conda and pip- the same way
            response = installs("pip-requests", "conda")
            self.assertEqual(self.words(response)[3:5], ["--type=install", "py-pip-requests"])
            self.assertEqual(response.json()["text"],
                             "Starting... Note: conda looks for a package named pip-requests; without "
                             "pip-, it looks for requests.")
        # On Linux, where pip is the only way
        with mock.patch("launcher.system._linux", return_value=True):
            response = installs("py-h5py, py-", "pip")
            self.assertEqual(self.words(response)[3:6], ["--type=install", "pip-py-h5py", "pip-py-"])
            self.assertEqual(response.json()["text"],
                             "Starting... Note: pip looks for a package named py-h5py; without py-, it "
                             "looks for h5py.")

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

    def test_a_job_that_changes_packages_asks_about_the_sessions_that_run(self):
        tail = [f"--owner={self.owner.username}", "--client=127.0.0.1", "--json"]
        # every person's sessions count, and a starting one as a running one
        Session.objects.create(id="session-a", status="running", user=self.alice)
        Session.objects.create(id="session-b", status="starting", user=self.owner)
        Session.objects.create(id="session-c", status="stopped", user=self.owner)
        asked = {"error": "2 RAVE sessions are running.", "running": 2,
                 "choices": ["stop", "ignore"]}
        # macOS's choices, wherever the tests run
        self.enterContext(mock.patch("launcher.config_views.running_choices",
                                     return_value=["stop", "ignore"]))
        cases = [
            ({"action": "update_rave"}, ["--type=update"]),
            ({"action": "install_r", "names": "ggplot2"}, ["--type=install", "r-ggplot2"]),
            ({"action": "install_python", "names": "nibabel", "via": "pip"},
             ["--type=install", "pip-nibabel"]),
            ({"action": "reinstall", "name": ["r-ggplot2", "py-nibabel"]},
             ["--type=install", "r-ggplot2", "py-nibabel"]),
        ]
        for fields, words in cases:
            with self.subTest(fields=fields):
                fields = {**fields, "path": LAB}
                # no choice: the question, and nothing starts
                response = self.client.post("/configuration/run/", fields)
                self.assertEqual((response.status_code, response.json()), (409, asked))
                response = self.client.post("/configuration/run/", {**fields, "running": "kill"})
                self.assertEqual((response.status_code, response.json()),
                                 (400, {"error": RUNNING_CHOICE}))
                # the choice is the option `rave job start` gets, after the type's words
                for choice, option in (("stop", "--stop-running"), ("ignore", "--ignore-running")):
                    response = self.client.post("/configuration/run/",
                                                {**fields, "running": choice})
                    self.assertEqual(response.status_code, 202, response.content)
                    self.assertEqual(self.words(response),
                                     [f"--profile={LAB}", "job", "start", *words, option, *tail])
        self.assertEqual(Action.objects.count(), 2 * len(cases))

        # a job that changes no packages starts while sessions run, and takes no choice
        response = self.client.post("/configuration/run/", {
            "action": "add_template", "name": "N27", "kind": "threebrain", "path": LAB,
            "running": "stop"})
        self.assertEqual(response.status_code, 202, response.content)
        self.assertEqual(self.words(response), [f"--profile={LAB}", "job", "start",
                                                "--type=add_template", "N27", *tail])

        # on Windows only `stop` is offered, and taken
        self.assertEqual((running_choices("nt"), running_choices("posix")),
                         (["stop"], ["stop", "ignore"]))
        Session.objects.filter(id="session-b").delete()
        with mock.patch("launcher.config_views.running_choices", return_value=["stop"]):
            response = self.client.post("/configuration/run/",
                                        {"action": "update_rave", "path": LAB})
            self.assertEqual((response.status_code, response.json()), (409, {
                "error": "1 RAVE session is running.", "running": 1, "choices": ["stop"]}))
            response = self.client.post("/configuration/run/", {
                "action": "update_rave", "path": LAB, "running": "ignore"})
            self.assertEqual((response.status_code, response.json()),
                             (400, {"error": RUNNING_CHOICE}))
            response = self.client.post("/configuration/run/", {
                "action": "update_rave", "path": LAB, "running": "stop"})
            self.assertEqual(response.status_code, 202, response.content)

        # no session runs: as before, and a choice made anyway is passed on
        Session.objects.all().update(status="stopped")
        response = self.client.post("/configuration/run/", {"action": "update_rave", "path": LAB})
        self.assertEqual(response.status_code, 202, response.content)
        self.assertEqual(self.words(response),
                         [f"--profile={LAB}", "job", "start", "--type=update", *tail])
        response = self.client.post("/configuration/run/", {
            "action": "update_rave", "path": LAB, "running": "stop"})
        self.assertEqual(self.words(response), [f"--profile={LAB}", "job", "start", "--type=update",
                                                "--stop-running", *tail])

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

    # ---- Restart (Background Jobs) ----------------------------------------------------------

    def test_restart_of_a_failed_job_runs_rave_job_restart_as_the_person_who_asks(self):
        tail = [f"--owner={self.owner.username}", "--client=127.0.0.1", "--json"]
        jobs = [
            self.job("job-261224-100000-AAAA", command="rave install r-ggplot2 py-nibabel --stop-running"),
            self.job("job-261224-100000-BBBB", type="add_template", command="rave template add N27"),
            self.job("job-261224-100000-CCCC", type="add_subject",
                     command="rave subject install /data/sub 1.zip"),
            self.job("job-261224-100000-DDDD", type="update", command="rave update"),
            self.job("job-261224-100000-EEEE", type="update_snippets", profile="",
                     command="rave snippets update"),
            # the owner restarts another person's job too: the new job is the owner's
            self.job("job-261224-100000-FFFF", type="add_template", user=self.alice),
        ]
        for job in jobs:
            with self.subTest(job=job.job):
                response = self.client.post("/apps/restart-job/", {"job": job.job})
                self.assertEqual(response.status_code, 202, response.content)
                self.assertEqual(response.json()["text"], f"Restarting {job.job}...")
                self.assertEqual(self.words(response), ["job", "restart", job.job, *tail])
                row = Action.objects.get(pk=response.json()["action"])
                self.assertEqual((row.kind, row.target, row.user), ("job", job.job, self.owner))
        self.assertEqual(len(self.executor.calls), len(jobs))
        self.assertEqual(self.fake.calls(), [])

    def test_restart_refuses_a_job_that_did_not_fail_or_is_not_one_it_can_start(self):
        cases = [
            (self.job("job-261224-110000-AAAA", status="done", command="rave install r-x"), 400,
             NOT_FAILED),
            (self.job("job-261224-110000-BBBB", status="running", command="rave install r-x"), 400,
             NOT_FAILED),
            (self.job("job-261224-110000-CCCC", status="stopped", type="add_template"), 400,
             NOT_FAILED),
            (self.job("job-261224-110000-DDDD", type="rave_session"), 400, SESSION_JOB),
            (self.job("job-261224-110000-EEEE", type="frobnicate"), 400, NO_RESTART),
            # an install whose names are not known
            (self.job("job-261224-110000-FFFF", command=""), 400, NO_RESTART),
        ]
        for job, status, error in cases:
            with self.subTest(job=job.job):
                response = self.client.post("/apps/restart-job/", {"job": job.job})
                self.assertEqual((response.status_code, response.json()), (status, {"error": error}))
        # a job the person does not see, or none
        mine = self.job("job-261224-110000-GGGG", type="add_template")
        response = self.remote().post("/apps/restart-job/", {"job": mine.job})
        self.assertEqual(response.status_code, 404)
        self.assertEqual(self.client.post("/apps/restart-job/", {}).status_code, 404)
        self.assertEqual(self.client.get("/apps/restart-job/").status_code, 405)
        self.assertEqual(Action.objects.count(), 0)

    def test_alice_restarts_her_own_jobs_she_may_start_on_her_profile_only(self):
        client = self.remote()
        ok = self.job("job-261224-120000-AAAA", type="add_template", user=self.alice)
        response = client.post("/apps/restart-job/", {"job": ok.job})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), ["job", "restart", ok.job, "--owner=alice",
                                                f"--client={REMOTE}", "--json"])
        cases = [
            (self.job("job-261224-120000-BBBB", type="add_template", profile=MINE, user=self.alice),
             OTHER_PROFILE),
            (self.job("job-261224-120000-CCCC", command="rave install r-x", user=self.alice),
             NOT_ALLOWED),
            (self.job("job-261224-120000-DDDD", type="update_snippets", profile="",
                      user=self.alice), NOT_ALLOWED),
        ]
        for job, error in cases:
            with self.subTest(job=job.job):
                response = client.post("/apps/restart-job/", {"job": job.job})
                self.assertEqual((response.status_code, response.json()), (403, {"error": error}))
        # a row of 0777 gives her R packages, not Python's
        UserPermission.objects.create(user=self.alice, item="config.r_packages", mode=0o777)
        response = client.post("/apps/restart-job/", {"job": "job-261224-120000-CCCC"})
        self.assertEqual(response.status_code, 202)
        mixed = self.job("job-261224-120000-EEEE", command="rave install r-x pip-y", user=self.alice)
        response = client.post("/apps/restart-job/", {"job": mixed.job})
        self.assertEqual((response.status_code, response.json()), (403, {"error": NOT_ALLOWED}))
        # bob, in no group, configures no profile
        bob = self.job("job-261224-120000-FFFF", type="add_template", user=self.bob)
        response = self.remote(self.bob).post("/apps/restart-job/", {"job": bob.job})
        self.assertEqual((response.status_code, response.json()), (403, {"error": NO_PROFILE}))
        self.assertEqual(Action.objects.count(), 2)

    def test_restart_of_a_job_that_changes_packages_asks_about_the_sessions_that_run(self):
        Session.objects.create(id="session-261224-130000-UTC-AAAA", status="running")
        install = self.job("job-261224-130000-AAAA", command="rave install r-x --ignore-running")
        response = self.client.post("/apps/restart-job/", {"job": install.job})
        self.assertEqual((response.status_code, response.json()), (409, {
            "error": "1 RAVE session is running.", "running": 1, "choices": running_choices()}))
        response = self.client.post("/apps/restart-job/", {"job": install.job, "running": "stop"})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(self.words(response), [
            "job", "restart", install.job, f"--owner={self.owner.username}", "--client=127.0.0.1",
            "--stop-running", "--json"])
        response = self.client.post("/apps/restart-job/", {"job": install.job, "running": "maybe"})
        self.assertEqual((response.status_code, response.json()), (400, {"error": RUNNING_CHOICE}))
        # a job that changes no packages asks nothing
        template = self.job("job-261224-130000-BBBB", type="add_template")
        response = self.client.post("/apps/restart-job/", {"job": template.job})
        self.assertEqual(response.status_code, 202)
        self.assertEqual(Action.objects.count(), 2)

    def test_the_tables_enable_restart_on_the_failed_jobs_the_person_may_restart(self):
        self.job("job-261224-140000-AAAA", type="add_template", user=self.alice)
        self.job("job-261224-140000-BBBB", type="add_template", user=self.alice, profile=MINE)
        self.job("job-261224-140000-CCCC", type="add_template", user=self.alice, status="done")
        self.job("job-261224-140000-DDDD", type="add_template", status="running")
        expected_owner = {"job-261224-140000-AAAA": True, "job-261224-140000-BBBB": True,
                          "job-261224-140000-CCCC": False, "job-261224-140000-DDDD": False}
        html = self.client.get("/state/?tables=1").json()["jobs_html"]
        self.assertEqual(self.restart_buttons(html), expected_owner)
        # the rows of jobs that ended are marked inactive; a running one is not
        inactive = re.findall(r'<tr class="launcher-row-inactive">\s*<td class="launcher-job-id">'
                              r'([^<]+)</td>', html)
        self.assertEqual(sorted(inactive), ["job-261224-140000-AAAA", "job-261224-140000-BBBB",
                                            "job-261224-140000-CCCC"])
        self.assertNotIn("launcher-none-active", html)
        # Admin Tools' card Jobs: the same buttons
        page = self.client.get("/tools/").content.decode()
        self.assertEqual(self.restart_buttons(page), expected_owner)
        # alice sees her own jobs, and may restart the one on her profile
        html = self.remote().get("/state/?tables=1").json()["jobs_html"]
        self.assertEqual(self.restart_buttons(html), {"job-261224-140000-AAAA": True,
                                                      "job-261224-140000-BBBB": False,
                                                      "job-261224-140000-CCCC": False})
        # none of hers is active: Hide inactive leaves a line in place of the table
        self.assertIn("launcher-none-active", html)
        self.assertIn("launcher-all-inactive", html)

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
        # a permissive group umask (such as 0000) also works with no ItemPermission row
        ItemPermission.objects.filter(item="config.update_rave").delete()
        group.launcher_umasks.filter(item="config.update_rave").update(umask=0)
        response = self.remote().post("/configuration/run/", {"action": "update_rave",
                                                              "path": LAB})
        self.assertEqual(response.status_code, 202)
