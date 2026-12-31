"""Tests of the About page: launcher/about_views.py, its routes and its
templates.

`rave` is the fake: `module list` and `module show` answer their canned
files (module-list, module-show); the Fact `info` is info.out. The test
client's requests come from 127.0.0.1: the owner; alice signs in from
another computer, in the enabled group lab (profile lab); bob is in no
group.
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
from django.utils.html import escape

from launcher import poller as poller_module
from launcher.about_views import (
    NO_BUILD, NO_LOGS, NO_MODULE, ONLY_OWNER_HERE, changed_text, linked,
)
from launcher.auth import owner_user
from launcher.models import Fact, GroupSettings, Profile, UserSettings
from launcher.poller import set_poller
from launcher.system import LINUX_UNINSTALL, _linux, uninstall_hint
from launcher.tests.fakes import canned, make_fake_rave
from launcher.tests.test_views import FakePoller

User = get_user_model()

REMOTE = "203.0.113.7"
LAB = "/Applications/rave/profiles/lab.dcf"
MINE = "/Users/someone/Library/Application Support/RAVE/profiles/mine.dcf"
LIST = ["module", "list", "--json"]
SHOW = ["module", "show", "power_explorer", "--json"]


class AboutTests(TestCase):
    def setUp(self):
        tmp = self.enterContext(tempfile.TemporaryDirectory(prefix="home with space "))
        self.tmp = Path(tmp)
        data = self.tmp / "launcher data"
        data.mkdir()
        self.fake = make_fake_rave(tmp)
        self.enterContext(mock.patch.dict(os.environ, self.fake.env))
        self.enterContext(override_settings(RAVE_COMMAND=self.fake.path, DATA_DIR=data))
        self.addCleanup(set_poller, poller_module._poller)
        set_poller(FakePoller())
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

    def text(self, response):
        self.assertEqual(response.status_code, 200, response.content)
        return response.content.decode()

    def html(self, response):
        self.assertEqual(response.status_code, 200, response.content)
        return response.json()["html"]

    # ---- the page -------------------------------------------------------------------

    def test_the_owner_sees_rave_its_papers_the_build_logs_and_uninstall(self):
        text = self.text(self.client.get("/about/"))
        self.assertIn("About RAVE - Reproducible Analysis and Visualization of iEEG", text)
        self.assertRegex(text, r'<img src="/static/ravemanager/img/attribution\.png"')
        self.assertIn('href="https://rave.wiki"', text)
        self.assertIn('href="mailto:help@rave.wiki"', text)
        self.assertIn('href="https://github.com/orgs/rave-ieeg/discussions"', text)
        self.assertIn('href="https://doi.org/10.1016/j.neuroimage.2020.117341"', text)
        self.assertIn('href="https://doi.org/10.1523/ENEURO.0328-23.2023"', text)
        self.assertIn("&ldquo;YAEL: Your advanced electrode localizer.&rdquo;", text)
        # the modules come later, from /about/modules/
        self.assertIn("data-launcher-about-modules", text)
        self.assertIn('<dialog id="launcher_module"', text)
        self.assertIn("Module Information", text)
        # Build information, from the Fact `info`
        builds = dict(re.findall(r'<dt class="col-sm-3">([^<]+)</dt><dd class="col-sm-9">(.*?)</dd>',
                                 text, re.S))
        self.assertEqual(builds["Build version"], "2026.12.1")
        self.assertEqual(builds["R"], "4.6.2")
        self.assertEqual(builds["Made on"], "2026-12-01")
        self.assertEqual(builds["Changed"],
                         "Last updated 10 Dec 2026 by someone: <code>rave install py-django</code>")
        self.assertEqual(builds["Folder"], "<code>/Applications/rave/builds/2026.12.1</code>")
        # the owner on this computer: Logs with Open, and Uninstall
        self.assertIn('Logs (<a href="#" data-launcher-open-logs>Open</a>)', text)
        self.assertIn("<code>/Users/someone/Library/Logs/RAVE</code>", text)
        hint = uninstall_hint("/Applications/rave/builds/2026.12.1/uninstall.sh")
        self.assertEqual(hint["command"], "" if os.name == "nt" else
                         LINUX_UNINSTALL if _linux() else
                         "sudo /Applications/rave/builds/2026.12.1/uninstall.sh")
        self.assert_uninstall(text, hint)
        # the nav names the page; the page itself runs no `rave`
        self.assertRegex(text, r'<a href="/about/" class="nav-link active" title="About"'
                               r' aria-current="page">')
        self.assertEqual(self.fake.calls(), [])

    def assert_uninstall(self, text, hint):
        """The page shows `hint` (uninstall_hint()): no command, no empty box."""
        self.assertIn(escape(hint["how"]), text)
        self.assertIn(escape(hint["keeps"]), text)
        if hint["command"]:
            self.assertIn(f'<pre class="launcher-command">{escape(hint["command"])}</pre>', text)
        else:
            self.assertNotIn("launcher-command", text)

    def test_others_see_the_build_but_not_the_logs_or_uninstall(self):
        for client in (self.remote(), self.remote(self.bob)):
            text = self.text(client.get("/about/"))
            self.assertIn("Build version", text)
            self.assertIn('href="/about/"', text)
            self.assertNotIn("Logs", text)
            self.assertNotIn("data-launcher-open-logs", text)
            self.assertNotIn("To remove RAVE", text)
        # the owner from another computer: Logs without Open
        text = self.text(self.remote(self.owner).get("/about/"))
        self.assertIn("<code>/Users/someone/Library/Logs/RAVE</code>", text)
        self.assertNotIn("data-launcher-open-logs", text)
        self.assertIn("To remove RAVE", text)

    def test_a_build_not_read_yet_says_so_and_shows_how_to_uninstall_any(self):
        Fact.write("info", {})
        text = self.text(self.client.get("/about/"))
        self.assertIn(NO_BUILD.replace("'", "&#x27;"), text)
        self.assertNotIn("Build version", text)
        self.assertIn("Not known yet.", text)
        self.assertNotIn("data-launcher-open-logs", text)
        self.assert_uninstall(text, uninstall_hint())
        # a change without who and how; a path with a space is quoted
        info = canned("info")
        info.update(updated_by="", change="")
        info["paths"]["uninstall"] = "/Applications/rave x/uninstall.sh"
        Fact.write("info", info)
        text = self.text(self.client.get("/about/"))
        self.assertIn('<dd class="col-sm-9">Last updated 10 Dec 2026</dd>', text)
        self.assert_uninstall(text, uninstall_hint("/Applications/rave x/uninstall.sh"))

    def test_changed_text(self):
        self.assertEqual(changed_text({}), "")
        self.assertEqual(changed_text({"updated": "2026-12-05T01:02:03-05:00", "updated_by": "root"}),
                         "Last updated 5 Dec 2026 by root")
        # a time that is not ISO is shown as it is
        self.assertEqual(changed_text({"updated": "yesterday"}), "Last updated yesterday")
        self.assertEqual(changed_text({"updated": 5}), "")

    # ---- the modules ------------------------------------------------------------------

    def test_the_modules_are_buttons_in_rave_s_order(self):
        response = self.client.get("/about/modules/")
        self.assertEqual(response.json()["notes"], [])
        html = response.json()["html"]
        self.assertEqual(re.findall(r'data-launcher-module="([^"]+)"[^>]*>([^<]+)</button>', html), [
            ("import_lfp_native", "Import Signal Data"), ("notch_filter", "Notch Filter"),
            ("power_explorer", "Power Explorer"), ("jupyterlab", "JupyterLab")])
        self.assertIn("btn-outline-secondary", html)
        # the owner without a default profile: the profile `rave` uses
        self.assertEqual(self.fake.calls(), [LIST])

    def test_the_modules_are_those_of_the_person_s_profile(self):
        UserSettings.objects.create(user=self.owner, default_profile=MINE)
        self.html(self.client.get("/about/modules/"))
        self.html(self.remote().get("/about/modules/"))
        # bob has no profile; a default profile that is not listed is none
        self.html(self.remote(self.bob).get("/about/modules/"))
        UserSettings.objects.filter(user=self.owner).update(default_profile="/gone.dcf")
        self.html(self.client.get("/about/modules/"))
        self.assertEqual(self.fake.calls(), [
            [f"--profile={MINE}", *LIST], [f"--profile={LAB}", *LIST], LIST, LIST])

    def test_no_modules_a_note_and_ids_that_are_not_folder_names(self):
        self.fake.set("module-list", out=json.dumps({"modules": []}))
        self.assertIn("No RAVE modules are installed.", self.html(self.client.get("/about/modules/")))
        self.fake.set("module-list", out=json.dumps({
            "modules": [{"id": "-rf", "label": "Bad"}, {"id": "../x", "label": "Up"},
                        {"id": "ok", "label": ""}, "nothing"],
            "problem": "Could not read the modules: no yaml"}))
        response = self.client.get("/about/modules/")
        self.assertEqual(response.json()["notes"], ["Could not read the modules: no yaml"])
        self.assertEqual(re.findall(r'data-launcher-module="([^"]+)"[^>]*>([^<]+)</button>',
                                    response.json()["html"]), [("ok", "ok")])

    def test_modules_that_cannot_be_read_say_why(self):
        self.fake.set("module-list", err="Error: no ravepipeline\n", status=1)
        response = self.client.get("/about/modules/")
        self.assertEqual(response.status_code, 502)
        self.assertEqual(response.json()["error"],
                         "The modules could not be read: Error: no ravepipeline")
        self.fake.set("module-list", out="[]", err="", status=0)
        response = self.client.get("/about/modules/")
        self.assertEqual(response.status_code, 502)
        self.assertIn("is not an object", response.json()["error"])
        self.assertEqual(self.client.post("/about/modules/").status_code, 405)

    # ---- a module's dialog ------------------------------------------------------------------

    def test_a_module_s_dialog_has_its_description_links_and_citations(self):
        html = self.html(self.client.get("/about/module/power_explorer/"))
        self.assertIn("<dt>Module ID</dt>\n  <dd><code>power_explorer</code> (version 1.0.2)</dd>",
                      html)
        self.assertIn("<dt>Title</dt><dd>Power Explorer</dd>", html)
        self.assertIn("<dt>License</dt><dd>MIT</dd>", html)
        self.assertIn('<li><a href="https://github.com/rave-ieeg/rave-pipelines/issues"'
                      ' target="_blank" rel="noopener">', html)
        self.assertIn("<li>Zhengjia Wang [aut, cre]</li>", html)
        # R's text style: _italic_, *bold*, and the DOI once, as a link
        self.assertIn("&quot;RAVE: Comprehensive open-source software.&quot; <em>NeuroImage</em>,"
                      " <strong>223</strong>, 117341. <a href=\"https://doi.org/10.1016/"
                      "j.neuroimage.2020.117341\" target=\"_blank\" rel=\"noopener\">"
                      "doi:10.1016/j.neuroimage.2020.117341</a>.</li>", html)
        self.assertEqual(self.fake.calls(), [SHOW])
        # with the person's profile
        self.html(self.remote().get("/about/module/power_explorer/"))
        self.assertEqual(self.fake.calls()[-1], [f"--profile={LAB}", *SHOW])

    def test_only_web_addresses_become_links_and_text_is_escaped(self):
        shown = canned("module-show")
        shown.update(website=["javascript:alert(1)", "https://ok.example"],
                     title="<b>bold</b>", citations=["See <script>x</script> https://a.example/x."])
        self.fake.set("module-show", out=json.dumps(shown))
        html = self.html(self.client.get("/about/module/power_explorer/"))
        self.assertNotIn("javascript:", html)
        self.assertIn('href="https://ok.example"', html)
        self.assertIn("&lt;b&gt;bold&lt;/b&gt;", html)
        self.assertIn("See &lt;script&gt;x&lt;/script&gt; <a href=\"https://a.example/x\"", html)

    def test_a_module_that_is_not_there_says_why(self):
        for ident in ("-x", ".hidden", "a b"):
            response = self.client.get(f"/about/module/{ident}/")
            self.assertEqual((response.status_code, response.json()),
                             (404, {"error": NO_MODULE.format(ident=ident)}))
        self.assertEqual(self.fake.calls(), [])
        message = "Could not read the description of nothing: no DESCRIPTION"
        self.fake.set("module-show", err=message + "\n", status=1)
        response = self.client.get("/about/module/nothing/")
        self.assertEqual((response.status_code, response.json()), (502, {"error": message}))
        self.assertEqual(self.client.post("/about/module/nothing/").status_code, 405)

    def test_linked(self):
        self.assertEqual(linked("plain"), [{"text": "plain"}])
        self.assertEqual(linked("x https://a.example/b_c), y"), [
            {"text": "x "}, {"text": "https://a.example/b_c", "url": "https://a.example/b_c"},
            {"text": "), y"}])
        # snake_case is no italic
        self.assertEqual(linked("a_b_c and *x*"), [
            {"text": "a_b_c and "}, {"text": "x", "strong": True}])

    # ---- Open of Logs -------------------------------------------------------------------

    def test_open_makes_the_logs_folder_and_opens_it_for_the_owner_here(self):
        logs = self.tmp / "Logs here" / "RAVE"
        info = canned("info")
        info["paths"]["logs"] = str(logs)
        Fact.write("info", info)
        with mock.patch("launcher.about_views.open_folder", return_value=None) as opened:
            response = self.client.post("/about/open-logs/")
            self.assertEqual((response.status_code, response.json()),
                             (202, {"text": f"Opened {logs}."}))
            self.assertTrue(logs.is_dir())
            opened.assert_called_once_with(str(logs))
            # others, the owner from another computer, and GET: refused
            for client in (self.remote(), self.remote(self.owner)):
                response = client.post("/about/open-logs/")
                self.assertEqual((response.status_code, response.json()),
                                 (403, {"error": ONLY_OWNER_HERE}))
            self.assertEqual(self.client.get("/about/open-logs/").status_code, 405)
            # no logs folder known, or one that cannot be made
            Fact.write("info", {})
            response = self.client.post("/about/open-logs/")
            self.assertEqual((response.status_code, response.json()), (404, {"error": NO_LOGS}))
            blocker = self.tmp / "a file"
            blocker.write_text("")
            info["paths"]["logs"] = str(blocker / "RAVE")
            Fact.write("info", info)
            response = self.client.post("/about/open-logs/")
            self.assertEqual(response.status_code, 400)
            self.assertTrue(response.json()["error"].startswith("The logs folder cannot be made: "))
            self.assertEqual(opened.call_count, 1)
        # no file browser can open it (Linux without a desktop): where it is
        info["paths"]["logs"] = str(logs)
        Fact.write("info", info)
        with mock.patch("launcher.about_views.open_folder", return_value=str(logs)):
            response = self.client.post("/about/open-logs/")
        self.assertEqual((response.status_code, response.json()), (200, {
            "text": f"No file browser can open folders here. The logs folder is {logs}."}))
