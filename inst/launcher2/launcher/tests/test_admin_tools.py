"""Tests of Admin Tools (launcher/admin_views.py, its routes and templates):
the order of its cards, Users, Groups, Jobs and Launcher settings. The card
RAVE Profile has its own tests (test_profile.py).

The tables hold canned("status") as the poller leaves them; Profile the
rows of canned("profile-list"). The test client's requests come from
127.0.0.1: the owner. alice signs in from another computer, in the enabled
group lab (profile lab); bob is in no group; carol is an admin (a superuser)
who signs in from another computer.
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

from launcher import actions
from launcher import poller as poller_module
from launcher.actions import ActionRunner, set_runner
from launcher.admin_views import (
    NO_GROUP, NO_USER, NOT_AN_ADDRESS, NOT_SAVED, OWNER_ONLY, THE_OWNER, VALUE_TEXT, YOURSELF,
)
from launcher.auth import owner_user
from launcher.dcf import DcfFile, LauncherSettings
from launcher.forms import (
    ADMIN_MODES, DEFAULT_PROFILE_HELP, GROUPS_HELP, HTTPS_FIELDS, PASSWORD_HELP, SAME_PORTS,
    SAVED_HTTP, saved_text, setting_names,
    UMASKS_HELP,
)
from launcher.models import (
    Action, Fact, GroupPermission, GroupSettings, Job, Profile, UserPermission, UserSettings,
)
from launcher.tls import Identity, tls_dir
from launcher.permissions import ITEMS
from launcher.poller import ChangeConfirmer, apply_status, set_poller
from launcher.tests.fake_broker import needs_https
from launcher.tests.fakes import canned, make_fake_rave
from launcher.tests.test_views import FakePoller, RecordingExecutor, table_of

User = get_user_model()

REMOTE = "203.0.113.7"
DEFAULT = "/Applications/rave/profiles/rave.dcf"
LAB = "/Applications/rave/profiles/lab.dcf"
MINE = "/Users/someone/Library/Application Support/RAVE/profiles/mine.dcf"
S1 = "session-261216-150000-EST-AAAA"
S2 = "session-261216-140000-EST-BBBB"
J1 = "job-261216-160000-DDDD"
J2 = "job-261216-150000-AAAA"
J3 = "job-261216-140000-BBBB"
J4 = "job-261216-120000-EEEE"
PASSWORD = "a-Long-pass-77"
MODE_ROW = (r'<tr><td><label for="launcher_admin_(\w+)">([^<]*)</label></td>'
            r'<td class="launcher-fit">(<input[^>]*>)</td>'
            r'(?:<td class="launcher-fit">([^<]*)</td>)?</tr>')


def value_of(tag):
    found = re.search(r'value="([^"]*)"', tag)
    return found.group(1) if found else ""


def card(text, ident):
    """The page from the card `ident` to the next card (or the end)."""
    start = text.index(f'id="{ident}"')
    following = re.search(r'<div id="launcher_\w+" class="card ', text[start + 1:])
    return text[start:start + 1 + following.start()] if following else text[start:]


class AdminToolsTests(TestCase):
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
        self.enterContext(mock.patch("launcher.tls.network_addresses",
                                     return_value=["192.168.1.20", "10.0.0.3"]))
        self.alice = User.objects.create_user("alice", password="pw", first_name="Alice",
                                              last_name="Liddell")
        self.bob = User.objects.create_user("bob", password="pw")
        self.carol = User.objects.create_superuser("carol", password="pw")
        self.lab = Group.objects.create(name="lab")
        GroupSettings.objects.create(group=self.lab, profile=LAB, enabled=True)
        self.alice.groups.add(self.lab)
        self.owner = owner_user()
        apply_status(canned("status"), ChangeConfirmer(), baseline=True)
        for position, item in enumerate(canned("profile-list")):
            Profile.objects.create(position=position, **item)
        Fact.write("info", canned("info"))

    def remote(self, user=None):
        client = Client(REMOTE_ADDR=REMOTE)
        client.force_login(user or self.alice)
        return client

    def page(self, client=None):
        response = (client or self.client).get("/admin-tools/")
        self.assertEqual(response.status_code, 200, response.content)
        return response.content.decode()

    def user_row(self, html, person):
        found = re.search(rf'<tr data-launcher-user="{person.pk}">.*?</tr>', html, re.S)
        return found.group(0) if found else ""

    def group_row(self, html, group):
        found = re.search(rf'<tr data-launcher-group="{group.pk}">.*?</tr>', html, re.S)
        return found.group(0) if found else ""

    def button(self, row, admin):
        return re.search(rf'<button[^>]*data-launcher-admin="{admin}"[^>]*>', row).group(0)

    # ---- the page ----------------------------------------------------------------------

    def test_the_owner_has_five_cards_in_order_and_links_to_the_admin_pages(self):
        text = self.page()
        self.assertEqual(re.findall(r'<div id="(launcher_\w+)" class="card ', text),
                         ["launcher_remotes_card", "launcher_tokens_card",
                          "launcher_profile", "launcher_users_card", "launcher_groups_card",
                          "launcher_admin_jobs_card", "launcher_settings"])
        self.assertEqual(re.findall(r'<h5 class="card-title">([^<]*?)\s*(?:<|$)', text),
                         ["Remote Server", "API Tokens",
                          "RAVE Profile", "Users", "Groups", "Jobs", "Launcher settings"])
        # Add user and Add group open the dialog; the admin pages edit every table
        users = card(text, "launcher_users_card")
        self.assertIn('data-launcher-admin="user-add"', users)
        self.assertIn('href="/admin/auth/user/"', users)
        groups = card(text, "launcher_groups_card")
        self.assertIn('data-launcher-admin="group-add"', groups)
        self.assertIn('href="/admin/auth/group/"', groups)
        self.assertIn('<dialog id="launcher_admin_dialog"', text)
        # the nav: Settings is this page; no Other launchers, no Admin
        self.assertInHTML('<a href="/tools/" class="nav-link active"'
                          ' title="Settings" aria-current="page"><i class="fas'
                          ' fa-screwdriver-wrench" aria-hidden="true"></i><span'
                          ' class="launcher-nav-label">Settings</span></a>', text)
        self.assertNotIn('href="/launchers/"', text)
        self.assertNotIn('href="/admin/"', text)

    def test_only_superusers_use_admin_tools(self):
        self.alice.is_staff = True
        self.alice.save()
        client = self.remote()
        # Non-superusers open Tools (/tools/) and see only Remote Server & API Tokens
        response = client.get("/tools/")
        self.assertEqual(response.status_code, 200)
        text = response.content.decode()
        self.assertEqual(re.findall(r'<div id="(launcher_\w+)" class="card ', text),
                         ["launcher_remotes_card", "launcher_tokens_card"])
        for hidden in ("launcher_profile", "launcher_users_card", "launcher_groups_card",
                       "launcher_admin_jobs_card", "launcher_settings"):
            self.assertNotIn(f'id="{hidden}"', text)
        urls = ["/admin-tools/user/add/", f"/admin-tools/user/{self.bob.pk}/",
                f"/admin-tools/user/{self.bob.pk}/active/",
                f"/admin-tools/user/{self.bob.pk}/delete/", "/admin-tools/group/add/",
                f"/admin-tools/group/{self.lab.pk}/", f"/admin-tools/group/{self.lab.pk}/enabled/",
                f"/admin-tools/group/{self.lab.pk}/delete/", "/admin-tools/settings/"]
        for url in urls:
            with self.subTest(url=url):
                response = client.post(url, {"value": "0"})
                self.assertEqual((response.status_code, response.json()),
                                 (403, {"error": OWNER_ONLY}))
        self.assertEqual(client.get("/admin-tools/user/add/").status_code, 403)
        self.assertTrue(User.objects.get(pk=self.bob.pk).is_active)
        self.assertTrue(Group.objects.filter(pk=self.lab.pk).exists())
        # an admin (a superuser) from another computer sees admin cards
        self.assertIn('id="launcher_users_card"', self.page(self.remote(self.carol)))

    # ---- Users --------------------------------------------------------------------------

    def test_the_users_table_lists_everyone_and_protects_the_owner_and_oneself(self):
        UserSettings.objects.create(user=self.alice, default_profile=MINE)
        self.bob.is_active = False
        self.bob.save()
        users = card(self.page(), "launcher_users_card")
        self.assertEqual(users.count("<tr data-launcher-user="), 4)
        row = self.user_row(users, self.alice)
        self.assertIn('<span class="launcher-person">alice</span>', row)
        self.assertIn("Alice Liddell", row)
        self.assertIn("<td>lab</td>", row)
        self.assertIn(f'<span title="{MINE}">mine (User)</span>', row)
        self.assertIn(">never<", row)
        self.assertIn(">active<", row)
        self.assertIn('data-launcher-value="0"', self.button(row, "user-active"))
        self.assertNotIn("aria-disabled", row)
        self.assertIn('data-launcher-confirm="Delete?"', self.button(row, "user-delete"))
        # bob: no group, no default profile, inactive, with Activate
        row = self.user_row(users, self.bob)
        self.assertEqual(row.count(">none<"), 2)
        self.assertIn(">inactive<", row)
        self.assertIn('aria-label="Activate"', self.button(row, "user-active"))
        self.assertIn('data-launcher-value="1"', self.button(row, "user-active"))
        # the owner's row is the owner's own: Deactivate and Delete say why not
        row = self.user_row(users, self.owner)
        self.assertIn(">Owner</span>", row)
        for admin in ("user-active", "user-delete"):
            tag = self.button(row, admin)
            self.assertIn('aria-disabled="true"', tag)
            self.assertIn(f'title="{escape(YOURSELF)}"', tag)
        self.assertNotIn("aria-disabled", self.button(row, "user-edit"))
        self.assertIn(">Admin</span>", self.user_row(users, self.carol))
        # carol sees the owner's row protected as the owner's
        users = card(self.page(self.remote(self.carol)), "launcher_users_card")
        tag = self.button(self.user_row(users, self.owner), "user-delete")
        self.assertIn(f'title="{escape(THE_OWNER)}"', tag)

    def test_add_user_makes_an_account_with_groups_and_a_default_profile(self):
        response = self.client.get("/admin-tools/user/add/")
        self.assertEqual(response.status_code, 200)
        dialog = response.json()
        self.assertEqual({key: dialog[key] for key in ("title", "submit", "url")},
                         {"title": "Add user", "submit": "Add", "url": "/admin-tools/user/add/"})
        html = dialog["html"]
        self.assertEqual(re.findall(r'<(?:input|select) [^>]*name="([^"]+)"', html),
                         ["username", "password1", "password2", "groups", "default_profile"])
        for text in (PASSWORD_HELP, GROUPS_HELP, DEFAULT_PROFILE_HELP):
            self.assertIn(escape(text), html)
        self.assertNotIn("Permissions", html)
        self.assertEqual(re.findall(r'<option value="([^"]*)"', html), ["", DEFAULT, LAB, MINE])
        response = self.client.post("/admin-tools/user/add/", {
            "username": "dave", "password1": PASSWORD, "password2": PASSWORD,
            "groups": [self.lab.pk], "default_profile": LAB})
        self.assertEqual(response.status_code, 200, response.content)
        data = response.json()
        self.assertEqual(data["text"], "Added dave.")
        self.assertIn('<span class="launcher-person">dave</span>', data["users_html"])
        self.assertIn("alice, dave", data["groups_html"])
        dave = User.objects.get(username="dave")
        self.assertTrue(dave.check_password(PASSWORD))
        self.assertEqual((dave.is_active, dave.is_staff, dave.is_superuser), (True, False, False))
        self.assertEqual(list(dave.groups.all()), [self.lab])
        self.assertEqual(UserSettings.objects.get(user=dave).default_profile, LAB)
        # dave signs in from another computer
        client = Client(REMOTE_ADDR=REMOTE)
        self.assertTrue(client.login(username="dave", password=PASSWORD))

    def test_add_user_refuses_a_taken_name_a_weak_or_mistyped_password_and_a_strange_profile(self):
        def refused(**changes):
            fields = {"username": "dave", "password1": PASSWORD, "password2": PASSWORD,
                      "default_profile": ""}
            fields.update(changes)
            response = self.client.post("/admin-tools/user/add/", fields)
            self.assertEqual(response.status_code, 400, response.content)
            self.assertEqual(response.json()["error"], NOT_SAVED)
            return sorted(response.json()["errors"])

        self.assertEqual(refused(username="alice"), ["username"])
        self.assertEqual(refused(password2="another-Pass-88"), ["password2"])
        self.assertEqual(refused(password1="1234", password2="1234"), ["password2"])
        self.assertEqual(refused(default_profile="/nowhere.dcf"), ["default_profile"])
        self.assertFalse(User.objects.filter(username="dave").exists())

    def test_edit_user_shows_the_permission_table_with_what_they_may_do_now(self):
        UserPermission.objects.create(user=self.alice, item="config.update_rave", mode=0o777)
        UserSettings.objects.create(user=self.alice, default_profile=MINE)
        response = self.client.get(f"/admin-tools/user/{self.alice.pk}/")
        self.assertEqual(response.status_code, 200)
        dialog = response.json()
        self.assertEqual({key: dialog[key] for key in ("title", "submit", "url")},
                         {"title": "Edit alice", "submit": "Save",
                          "url": f"/admin-tools/user/{self.alice.pk}/"})
        html = dialog["html"]
        self.assertNotIn('name="username"', html)
        self.assertNotIn('name="password1"', html)
        self.assertRegex(html, rf'<input type="checkbox" name="groups" value="{self.lab.pk}"'
                               r'[^>]*checked')
        self.assertInHTML(f'<option value="{MINE}" selected>mine (User)</option>', html)
        rows = re.findall(MODE_ROW, html)
        self.assertEqual([row[0] for row in rows],
                         ["mode_" + item.replace(".", "_") for item in ITEMS])
        self.assertEqual([row[1] for row in rows], [item.label for item in ITEMS.values()])
        values = {row[0]: value_of(row[2]) for row in rows}
        now = {row[0]: row[3] for row in rows}
        self.assertEqual(values["mode_config_update_rave"], "0777")
        self.assertEqual(values["mode_config_subjects"], "")
        self.assertIn('placeholder="0777"', rows[0][2])
        # no row: other's digit of the item's mode; a row of 0777: the owner's
        self.assertEqual(now, {"mode_config_subjects": "sees, runs",
                               "mode_config_templates": "sees, runs",
                               "mode_config_template_default": "sees",
                               "mode_config_snippets": "sees",
                               "mode_config_r_packages": "sees",
                               "mode_config_python_packages": "sees",
                               "mode_config_update_rave": "sees, runs"})
        self.assertNotIn(escape(ADMIN_MODES), html)
        # an admin may do everything; the table says so
        html = self.client.get(f"/admin-tools/user/{self.carol.pk}/").json()["html"]
        self.assertIn(escape(ADMIN_MODES), html)
        self.assertEqual({row[3] for row in re.findall(MODE_ROW, html)}, {"sees, runs"})
        response = self.client.get("/admin-tools/user/9999/")
        self.assertEqual((response.status_code, response.json()),
                         (404, {"error": NO_USER.format(pk=9999)}))

    def test_edit_user_saves_groups_the_default_profile_and_the_modes(self):
        UserPermission.objects.create(user=self.alice, item="config.update_rave", mode=0o777)
        response = self.client.post(f"/admin-tools/user/{self.alice.pk}/", {
            "default_profile": MINE, "mode_config_snippets": "0700",
            "mode_config_update_rave": " ", "mode_config_subjects": "750"})
        self.assertEqual(response.status_code, 200, response.content)
        data = response.json()
        self.assertEqual(data["text"], "Saved alice.")
        self.assertIn(f'<span title="{MINE}">mine (User)</span>',
                      self.user_row(data["users_html"], self.alice))
        self.assertEqual(list(self.alice.groups.all()), [])
        self.assertEqual(UserSettings.objects.get(user=self.alice).default_profile, MINE)
        # an empty mode is the default: its row goes
        self.assertEqual(dict(UserPermission.objects.filter(user=self.alice)
                              .values_list("item", "mode")),
                         {"config.snippets": 0o700, "config.subjects": 0o750})
        # the profile emptied: the row goes too
        response = self.client.post(f"/admin-tools/user/{self.alice.pk}/",
                                    {"groups": [self.lab.pk], "default_profile": ""})
        self.assertEqual(response.status_code, 200)
        self.assertFalse(UserSettings.objects.filter(user=self.alice).exists())
        self.assertFalse(UserPermission.objects.filter(user=self.alice).exists())
        self.assertEqual(list(self.alice.groups.all()), [self.lab])

    def test_edit_user_refuses_a_mode_that_is_not_octal_and_saves_nothing(self):
        for text in ("0800", "77", "rwx", "07777"):
            with self.subTest(mode=text):
                response = self.client.post(f"/admin-tools/user/{self.alice.pk}/", {
                    "mode_config_subjects": text, "mode_config_snippets": "0700"})
                self.assertEqual(response.status_code, 400)
                self.assertEqual(response.json(), {"error": NOT_SAVED, "errors": {
                    "mode_config_subjects": ["Type three octal digits, as in 0755."]}})
        self.assertFalse(UserPermission.objects.exists())
        self.assertEqual(list(self.alice.groups.all()), [self.lab])

    def test_deactivate_signs_them_out_and_activate_lets_them_back(self):
        client = self.remote()
        self.assertEqual(client.get("/apps/").status_code, 200)
        url = f"/admin-tools/user/{self.alice.pk}/active/"
        response = self.client.post(url, {"value": "0"})
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["text"], "alice is inactive: they cannot sign in.")
        self.assertIn(">inactive<", self.user_row(data["users_html"], self.alice))
        self.assertFalse(User.objects.get(pk=self.alice.pk).is_active)
        response = client.get("/apps/")
        self.assertEqual((response.status_code, response["Location"]),
                         (302, "/accounts/login/?next=/apps/"))
        self.assertFalse(Client(REMOTE_ADDR=REMOTE).login(username="alice", password="pw"))
        response = self.client.post(url, {"value": "1"})
        self.assertEqual(response.json()["text"], "alice is active again.")
        self.assertTrue(Client(REMOTE_ADDR=REMOTE).login(username="alice", password="pw"))
        for value in ("", "2", "yes"):
            response = self.client.post(url, {"value": value})
            self.assertEqual((response.status_code, response.json()),
                             (400, {"error": VALUE_TEXT}))
        self.assertEqual(self.client.get(url).status_code, 405)

    def test_nobody_deactivates_or_deletes_the_owner_or_themselves_here(self):
        owner = self.owner
        for kind in ("active", "delete"):
            with self.subTest(kind=kind):
                response = self.client.post(f"/admin-tools/user/{owner.pk}/{kind}/",
                                            {"value": "0"})
                self.assertEqual((response.status_code, response.json()),
                                 (403, {"error": YOURSELF}))
                carol = self.remote(self.carol)
                response = carol.post(f"/admin-tools/user/{owner.pk}/{kind}/", {"value": "0"})
                self.assertEqual((response.status_code, response.json()),
                                 (403, {"error": THE_OWNER}))
                response = carol.post(f"/admin-tools/user/{self.carol.pk}/{kind}/",
                                      {"value": "0"})
                self.assertEqual((response.status_code, response.json()),
                                 (403, {"error": YOURSELF}))
        owner.refresh_from_db()
        self.carol.refresh_from_db()
        self.assertTrue(owner.is_active and self.carol.is_active)
        # the owner removes another admin
        response = self.client.post(f"/admin-tools/user/{self.carol.pk}/delete/")
        self.assertEqual(response.json()["text"], "Deleted carol.")

    def test_delete_user_removes_the_account_and_keeps_their_jobs(self):
        UserSettings.objects.create(user=self.alice, default_profile=MINE)
        UserPermission.objects.create(user=self.alice, item="config.snippets", mode=0o700)
        response = self.client.post(f"/admin-tools/user/{self.alice.pk}/delete/")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["text"], "Deleted alice.")
        self.assertNotIn(">alice<", data["users_html"])
        self.assertFalse(User.objects.filter(username="alice").exists())
        self.assertFalse(UserSettings.objects.exists())
        self.assertFalse(UserPermission.objects.exists())
        # her job stays: the owner lists it, and may delete it
        self.assertTrue(Job.objects.filter(job=J3, owner="alice").exists())
        self.assertIn(J3, card(self.page(), "launcher_admin_jobs_card"))
        response = self.client.post(f"/admin-tools/user/{self.alice.pk}/delete/")
        self.assertEqual((response.status_code, response.json()),
                         (404, {"error": NO_USER.format(pk=self.alice.pk)}))
        self.assertEqual(self.client.get(f"/admin-tools/user/{self.bob.pk}/delete/").status_code,
                         405)

    # ---- Groups -------------------------------------------------------------------------

    def test_the_groups_table_lists_each_group_with_its_profile_members_and_switch(self):
        bare = Group.objects.create(name="bare")
        groups = card(self.page(), "launcher_groups_card")
        self.assertEqual(groups.count("<tr data-launcher-group="), 2)
        row = self.group_row(groups, self.lab)
        self.assertIn("<td>lab</td>", row)
        self.assertIn(f'<span title="{LAB}">lab (Application)</span>', row)
        self.assertIn("<td>alice</td>", row)
        self.assertIn(">enabled<", row)
        self.assertIn('data-launcher-value="0"', self.button(row, "group-enabled"))
        self.assertIn('data-launcher-confirm="Delete?"', self.button(row, "group-delete"))
        # a group made in the admin pages, with no settings: enabled, no profile
        row = self.group_row(groups, bare)
        self.assertEqual(row.count(">none<"), 2)
        self.assertIn(">enabled<", row)
        Group.objects.all().delete()
        self.assertIn("No groups yet.", card(self.page(), "launcher_groups_card"))

    def test_add_group_with_a_profile_members_and_umasks(self):
        response = self.client.get("/admin-tools/group/add/")
        dialog = response.json()
        self.assertEqual({key: dialog[key] for key in ("title", "submit", "url")},
                         {"title": "Add group", "submit": "Add",
                          "url": "/admin-tools/group/add/"})
        html = dialog["html"]
        self.assertRegex(html, r'<input type="checkbox" name="enabled"[^>]*checked')
        self.assertIn(escape(UMASKS_HELP.format(default="0022")), html)
        rows = re.findall(MODE_ROW, html)
        self.assertEqual([row[0] for row in rows],
                         ["umask_" + item.replace(".", "_") for item in ITEMS])
        self.assertIn('placeholder="0022"', rows[0][2])
        self.assertEqual(len(re.findall(r'name="members"', html)), User.objects.count())
        response = self.client.post("/admin-tools/group/add/", {
            "name": "imaging", "profile": MINE, "enabled": "on", "members": [self.bob.pk],
            "umask_config_update_rave": "0002"})
        self.assertEqual(response.status_code, 200, response.content)
        data = response.json()
        self.assertEqual(data["text"], "Added the group imaging.")
        self.assertIn("<td>imaging</td>", data["groups_html"])
        self.assertIn("<td>imaging</td>", self.user_row(data["users_html"], self.bob))
        group = Group.objects.get(name="imaging")
        settings_row = GroupSettings.objects.get(group=group)
        self.assertEqual((settings_row.profile, settings_row.enabled), (MINE, True))
        self.assertEqual(list(group.user_set.all()), [self.bob])
        self.assertEqual(list(GroupPermission.objects.filter(group=group)
                              .values_list("item", "umask")), [("config.update_rave", 0o002)])
        # a taken name, or no name
        for name in ("lab", ""):
            response = self.client.post("/admin-tools/group/add/", {"name": name})
            self.assertEqual(response.status_code, 400)
            self.assertEqual(sorted(response.json()["errors"]), ["name"])
        self.assertEqual(Group.objects.count(), 2)

    def test_edit_group_renames_it_and_changes_its_profile_switch_members_and_umasks(self):
        GroupPermission.objects.create(group=self.lab, item="config.subjects", umask=0o001)
        dialog = self.client.get(f"/admin-tools/group/{self.lab.pk}/").json()
        self.assertEqual(dialog["title"], "Edit the group lab")
        html = dialog["html"]
        self.assertRegex(html, r'<input type="text" name="name" value="lab"')
        self.assertInHTML(f'<option value="{LAB}" selected>lab (Application)</option>', html)
        self.assertRegex(html, rf'<input type="checkbox" name="members" value="{self.alice.pk}"'
                               r'[^>]*checked')
        values = {row[0]: value_of(row[2]) for row in re.findall(MODE_ROW, html)}
        self.assertEqual(values["umask_config_subjects"], "0001")
        self.assertEqual(values["umask_config_templates"], "")
        response = self.client.post(f"/admin-tools/group/{self.lab.pk}/", {
            "name": "lab2", "profile": DEFAULT, "members": [self.bob.pk],
            "umask_config_templates": "0022"})
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response.json()["text"], "Saved the group lab2.")
        self.lab.refresh_from_db()
        self.assertEqual(self.lab.name, "lab2")
        settings_row = GroupSettings.objects.get(group=self.lab)
        self.assertEqual((settings_row.profile, settings_row.enabled), (DEFAULT, False))
        self.assertEqual(list(self.lab.user_set.all()), [self.bob])
        self.assertEqual(list(GroupPermission.objects.filter(group=self.lab)
                              .values_list("item", "umask")), [("config.templates", 0o022)])
        response = self.client.post(f"/admin-tools/group/{self.lab.pk}/",
                                    {"name": "lab2", "umask_config_subjects": "9"})
        self.assertEqual(response.status_code, 400)
        self.assertEqual(sorted(response.json()["errors"]), ["umask_config_subjects"])
        response = self.client.get("/admin-tools/group/9999/")
        self.assertEqual((response.status_code, response.json()),
                         (404, {"error": NO_GROUP.format(pk=9999)}))

    def test_group_umask_0000_saves_and_grants_admin_item_to_member(self):
        response = self.client.post(f"/admin-tools/group/{self.lab.pk}/", {
            "name": "lab", "profile": LAB, "enabled": "on", "members": [self.alice.pk],
            "umask_config_update_rave": "0000"})
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(GroupPermission.objects.get(group=self.lab, item="config.update_rave").umask, 0)
        group_html = self.client.get(f"/admin-tools/group/{self.lab.pk}/").json()["html"]
        group_values = {row[0]: value_of(row[2]) for row in re.findall(MODE_ROW, group_html)}
        self.assertEqual(group_values["umask_config_update_rave"], "0000")
        user_html = self.client.get(f"/admin-tools/user/{self.alice.pk}/").json()["html"]
        now = {row[0]: row[3] for row in re.findall(MODE_ROW, user_html)}
        self.assertEqual(now["mode_config_update_rave"], "sees, runs")

    def test_disable_and_enable_a_group(self):
        url = f"/admin-tools/group/{self.lab.pk}/enabled/"
        response = self.client.post(url, {"value": "0"})
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["text"], "The group lab is disabled: its members cannot start "
                                       "RAVE sessions with it.")
        row = self.group_row(data["groups_html"], self.lab)
        self.assertIn(">disabled<", row)
        self.assertIn('aria-label="Enable"', self.button(row, "group-enabled"))
        self.assertFalse(GroupSettings.objects.get(group=self.lab).enabled)
        # alice's only group is disabled: she cannot start a session
        self.assertContains(self.remote().get("/apps/"), 'aria-disabled="true"')
        response = self.client.post(url, {"value": "1"})
        self.assertEqual(response.json()["text"], "The group lab is enabled.")
        self.assertTrue(GroupSettings.objects.get(group=self.lab).enabled)
        # a group with no settings gets them
        bare = Group.objects.create(name="bare")
        self.client.post(f"/admin-tools/group/{bare.pk}/enabled/", {"value": "0"})
        settings_row = GroupSettings.objects.get(group=bare)
        self.assertEqual((settings_row.profile, settings_row.enabled), ("", False))
        response = self.client.post(url, {"value": "off"})
        self.assertEqual((response.status_code, response.json()), (400, {"error": VALUE_TEXT}))

    def test_delete_group_keeps_its_members(self):
        GroupPermission.objects.create(group=self.lab, item="config.subjects", umask=0o001)
        response = self.client.post(f"/admin-tools/group/{self.lab.pk}/delete/")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["text"], "Deleted the group lab.")
        self.assertIn("No groups yet.", data["groups_html"])
        self.assertFalse(Group.objects.exists())
        self.assertFalse(GroupSettings.objects.exists())
        self.assertFalse(GroupPermission.objects.exists())
        self.assertTrue(User.objects.filter(username="alice").exists())
        response = self.client.post(f"/admin-tools/group/{self.lab.pk}/delete/")
        self.assertEqual(response.status_code, 404)

    # ---- Jobs ---------------------------------------------------------------------------

    def test_the_jobs_card_lists_every_job_with_stop_show_log_and_delete(self):
        jobs = table_of(card(self.page(), "launcher_admin_jobs_card"), "launcher-jobs")
        self.assertEqual(re.findall(r'<td class="launcher-job-id">([^<]*)</td>', jobs),
                         [J1, J2, J3, J4])
        # a session's job is named by its session
        self.assertEqual(re.findall(r'<td class="launcher-job-type">[^<]*</td>\s*<td>([^<]*)</td>',
                                    jobs),
                         ["Install r-foo", S1, S2, "Install py-numpy"])
        self.assertIn("<td>alice</td>", jobs)
        # just three operations a row; Stop while it runs, Delete once it ended
        self.assertEqual(re.findall(r'data-launcher-action="(\w+)"', jobs),
                         ["stop", "log", "delete"] * 4)
        buttons = re.findall(r'<button[^>]*data-launcher-action="(\w+)" data-launcher-job="'
                             r'([^"]*)"[^>]*?( aria-disabled="true")?>', jobs)
        disabled = {(action, job) for action, job, flag in buttons if flag}
        self.assertEqual(disabled, {("stop", J3), ("stop", J4), ("delete", J1), ("delete", J2)})
        # /state/ draws it again for the owner, and for no one else
        data = self.client.get("/state/?tables=admin").json()
        self.assertEqual(data["admin_jobs_html"].strip(),
                         table_of(data["admin_jobs_html"], "launcher-jobs").strip())
        self.assertIn(S1, data["admin_jobs_html"])
        self.assertNotIn("sessions_html", data)
        self.assertNotIn("admin_jobs_html", self.remote().get("/state/?tables=admin").json())
        Job.objects.all().delete()
        self.assertIn("No jobs.", card(self.page(), "launcher_admin_jobs_card"))
        self.assertIn("No jobs.", self.client.get("/state/?tables=admin").json()["admin_jobs_html"])

    def test_stop_and_delete_from_the_jobs_card_run_rave_job(self):
        response = self.client.post("/apps/stop/", {"job": J2, "session": ""})
        self.assertEqual(response.status_code, 202, response.content)
        response = self.client.post("/apps/delete/", {"job": J4, "session": ""})
        self.assertEqual(response.status_code, 202, response.content)

    def test_the_jobs_card_has_stop_all_and_delete_inactive_that_ask_first(self):
        # in its header; their requests: test_views.py
        header = re.search(r'<div class="card-header">.*?<div class="card-body">',
                           card(self.page(), "launcher_admin_jobs_card"), re.S).group(0)
        self.assertEqual(re.findall(r'<button[^>]*data-launcher-action="([a-z-]+)" '
                                    r'data-launcher-confirm="[^"]+"', header),
                         ["stop-everything", "delete-inactive"])

    # ---- Launcher settings --------------------------------------------------------------

    def settings_values(self, **changes):
        values = {"Name": "Lab Launcher", "Host": "0.0.0.0", "Port": "18765",
                  "AllowedHosts": "lab.example.org, 10.0.0.5", "Threads": "4",
                  "SessionMaxDays": "3", "SessionLimit": "6", "SessionLimitAction": "refuse",
                  "LogKeepDays": "10", "OpenBrowser": "no",
                  "Debug": "no", "HTTPS": "no", "HttpsPort": "8443", "HttpsPrefix": "lab",
                  "CertBroker": "https://cert.dipterix.org", "default_profile": LAB}
        values.update(changes)
        return values

    def test_launcher_settings_show_their_help_under_each_input(self):
        text = card(self.page(), "launcher_settings")
        names = re.findall(r'<(?:input|select) [^>]*name="([^"]+)"',
                           re.search(r'<form id="launcher_settings_form".*?</form>', text,
                                     re.S).group(0))
        self.assertEqual(names, [*setting_names(), "default_profile"])
        fields = re.findall(r'<div class="launcher-settings-field">.*?</div>', text, re.S)
        self.assertEqual(len(fields), len(names))
        for field in fields:
            self.assertRegex(field, r'(?s)<(?:input|select) .*<p class="small text-muted '
                                    r'launcher-field-help mb-0">[^<]+</p>\s*</div>$')
        self.assertIn('<p class="small text-muted launcher-field-help mb-0">Empty: a free port,'
                      ' picked at the next start and kept here.</p>', text)
        self.assertIn("New session, the card RAVE Profile and the Profile page choose this "
                      "profile first.", text)
        self.assertNotIn("launcher-help-icon", text)
        self.assertNotIn('title="Empty: a free port', text)
        buttons = re.search(r'<div class="launcher-settings-buttons">.*?</div>', text, re.S).group(0)
        self.assertEqual(re.findall(r">(Save|Restart)</button>", buttons), ["Save", "Restart"])
        self.assertNotIn("aria-disabled", buttons)
        self.assertIn('data-launcher-action="restart"', buttons)
        self.assertIn(f"Kept in <code>{self.data / 'settings.dcf'}</code>", text)

    def test_save_writes_settings_dcf_and_the_owner_s_default_profile(self):
        settings_dcf = self.data / "settings.dcf"
        DcfFile(settings_dcf).write({"Name": "Old Name", "Port": "18001", "SecretKey": "k" * 60,
                                     "Extra": "kept"})
        page = self.page()
        self.assertIn('value="Old Name"', page)
        self.assertIn('value="18001"', page)
        self.assertNotIn("k" * 60, page)
        self.assertNotIn("SecretKey", page)
        before = settings_dcf.read_bytes()
        response = self.client.post("/admin-tools/settings/",
                                    self.settings_values(Threads="0", Port="80"))
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {"error": NOT_SAVED, "errors": {
            "Port": ["Port must be empty, or a number from 1024 to 65535."],
            "Threads": ["Threads must be a number from 1 to 64."]}})
        self.assertEqual(settings_dcf.read_bytes(), before)
        self.assertFalse(UserSettings.objects.exists())
        response = self.client.post("/admin-tools/settings/", self.settings_values())
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), {"text": saved_text()})
        values = self.settings_values()
        self.assertEqual(DcfFile(settings_dcf).read(), {
            **{name: values[name] for name in setting_names()},
            "SecretKey": "k" * 60, "Extra": "kept"})
        self.assertEqual(UserSettings.objects.get(user=self.owner).default_profile, LAB)
        self.assertIn('value="Lab Launcher"', self.page())
        self.assertEqual(self.client.get("/admin-tools/settings/").status_code, 405)

    def test_a_settings_file_that_cannot_be_written_is_said(self):
        with mock.patch("launcher.forms.LauncherSettings.update",
                        side_effect=OSError("Read-only file system")):
            response = self.client.post("/admin-tools/settings/", self.settings_values())
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json(), {
            "error": "The settings were not saved: Read-only file system", "errors": {}})

    def test_save_is_the_superusers_and_sets_only_their_own_default_profile(self):
        settings_dcf = self.data / "settings.dcf"
        response = self.remote().post("/admin-tools/settings/", self.settings_values())
        self.assertEqual((response.status_code, response.json()), (403, {"error": OWNER_ONLY}))
        self.assertFalse(settings_dcf.exists())
        self.assertFalse(UserSettings.objects.exists())
        response = self.remote(self.carol).post("/admin-tools/settings/",
                                                self.settings_values(default_profile=MINE))
        self.assertEqual(response.json(), {"text": saved_text()})
        self.assertTrue(settings_dcf.exists())
        self.assertEqual(dict(UserSettings.objects.values_list("user__username",
                                                               "default_profile")),
                         {"carol": MINE})

    def test_without_https_its_fields_are_neither_shown_nor_saved(self):
        settings_dcf = self.data / "settings.dcf"
        kept = {"HTTPS": "yes", "HttpsPort": "9443", "CertBroker": "https://cert.myuni.edu"}
        DcfFile(settings_dcf).write({"Name": "Old Name", **kept})
        with (mock.patch("launcher.forms.https_supported", return_value=False),
              mock.patch("launcher.admin_views.https_supported", return_value=False)):
            text = card(self.page(), "launcher_settings")
            response = self.client.post("/admin-tools/settings/", self.settings_values(
                HTTPS="no", HttpsPort="18765", HttpsPrefix="my_lab"))
        for name in HTTPS_FIELDS:
            self.assertNotIn(f'name="{name}"', text)
        self.assertNotIn("HTTPS", text)
        self.assertIn('name="Port"', text)
        self.assertEqual((response.status_code, response.json()), (200, {"text": SAVED_HTTP}))
        saved = DcfFile(settings_dcf).read()
        self.assertEqual(saved["Name"], "Lab Launcher")
        self.assertEqual({name: saved.get(name) for name in HTTPS_FIELDS},
                         {**kept, "HttpsPrefix": None})

    @needs_https
    def test_https_port_must_differ_from_port(self):
        response = self.client.post("/admin-tools/settings/",
                                    self.settings_values(Port="18443", HttpsPort="18443"))
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["errors"], {"HttpsPort": [SAME_PORTS]})
        response = self.client.post("/admin-tools/settings/",
                                    self.settings_values(Port="18765", HttpsPort="443"))
        self.assertEqual(response.status_code, 200, response.content)

    @needs_https
    def test_https_prefix_rejects_underscores_and_updates_name(self):
        bad = self.client.post("/admin-tools/settings/",
                               self.settings_values(HttpsPrefix="my_lab"))
        self.assertEqual(bad.status_code, 400)
        self.assertIn("underscores", bad.json()["errors"]["HttpsPrefix"][0])
        ok = self.client.post("/admin-tools/settings/",
                              self.settings_values(HttpsPrefix="my-lab"))
        self.assertEqual(ok.status_code, 200, ok.content)
        dialog = self.client.get("/admin-tools/https/").json()["dialog"]
        self.assertRegex(dialog, r"<code>my-lab-[a-z2-7]{8}\.local\.dipterix\.org</code>")

    @needs_https
    def test_https_auto_shows_as_the_current_value(self):
        # default is no
        text = card(self.page(), "launcher_settings")
        select = re.search(r'<select name="HTTPS".*?</select>', text, re.S).group(0)
        self.assertEqual(re.findall(r'<option value="([^"]+)"', select), ["yes", "no"])
        self.assertIn('value="no" selected', select)
        # explicit auto in settings.dcf still displays as current
        DcfFile(self.data / "settings.dcf").write({"HTTPS": "auto"})
        text = card(self.page(), "launcher_settings")
        select = re.search(r'<select name="HTTPS".*?</select>', text, re.S).group(0)
        self.assertEqual(re.findall(r'<option value="([^"]+)"', select), ["yes", "no", "auto"])
        self.assertIn('value="auto" selected', select)

    def test_session_limit_action_is_chosen_from_its_two_choices(self):
        def options():
            text = card(self.page(), "launcher_settings")
            select = re.search(r'<select name="SessionLimitAction".*?</select>', text,
                               re.S).group(0)
            return (re.findall(r'<option value="([^"]+)"', select),
                    re.findall(r'<option value="([^"]+)" selected', select))

        self.assertEqual(options(), (["stop-oldest", "refuse"], ["stop-oldest"]))
        # a value the launcher does not use shows, and Save names its problem
        DcfFile(self.data / "settings.dcf").write({"SessionLimitAction": "never"})
        self.assertEqual(options(), (["stop-oldest", "refuse", "never"], ["never"]))
        response = self.client.post("/admin-tools/settings/", self.settings_values(
            SessionLimit="-1", SessionLimitAction="never"))
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.json()["errors"], {
            "SessionLimit": ["SessionLimit must be a whole number, 0 for no limit."],
            "SessionLimitAction": ["SessionLimitAction must be stop-oldest or refuse."]})
        response = self.client.post("/admin-tools/settings/", self.settings_values())
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(options(), (["stop-oldest", "refuse"], ["refuse"]))

    # ---- HTTPS ----------------------------------------------------------------------------

    @needs_https
    def test_the_https_part_of_the_card(self):
        name = Identity.load(tls_dir(self.data)).name
        text = card(self.page(), "launcher_settings")
        https = re.search(r'<div id="launcher_https">.*', text, re.S).group(0)
        self.assertIn(f"<code>{name}</code>", https)
        self.assertIn('data-launcher-https-valid="0"', https)
        self.assertIn("There is no certificate yet.", https)
        self.assertIn("Off (HTTPS: no).", https)
        self.assertIn('data-launcher-https="request"', https)
        self.assertIn(">Request a certificate</button>", https)
        self.assertNotIn('data-launcher-https="update-ip"', https)
        # an address that is no longer this Mac's: Update address
        Identity.load(tls_dir(self.data)).save(Address="10.9.9.9", LastError="it failed")
        https = card(self.page(), "launcher_settings")
        self.assertIn("10.9.9.9 <span class=\"text-warning\">(no longer this computer's)</span>",
                      https)
        self.assertIn('data-launcher-https="update-ip"', https)
        self.assertIn("it failed", https)
        # while running, Name is a clickable link with the full HTTPS URL (including port)
        from launcher.frontend import set_frontend

        class RunningFront:
            def state(self):
                return {"running": True, "url": f"https://{name}:8443/", "error": "", "note": ""}

            def https_url(self, path="/"):
                return f"https://{name}:8443{path}"

        self.addCleanup(set_frontend, None)
        set_frontend(RunningFront())
        https = card(self.page(), "launcher_settings")
        self.assertIn(f'<dt>Name</dt>\n    <dd><a href="https://{name}:8443/" target="_blank" '
                      f'rel="noopener">https://{name}:8443/</a></dd>', https)
        self.assertIn('<dialog id="launcher_https_dialog"', self.page())

    @needs_https
    def test_the_https_dialog(self):
        response = self.client.get("/admin-tools/https/")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(sorted(data), ["dialog", "html", "valid"])
        self.assertIs(data["valid"], False)
        self.assertIn('data-launcher-https-valid="0"', data["html"])
        options = re.findall(r'<option value="([^"]+)"( selected)?>', data["dialog"])
        self.assertEqual(options, [("192.168.1.20", " selected"), ("10.0.0.3", "")])
        self.assertIn("A private key is made on this computer and never leaves it.", data["dialog"])
        self.assertIn("https://cert.dipterix.org", data["dialog"])
        with mock.patch("launcher.tls.network_addresses", return_value=[]):
            dialog = self.client.get("/admin-tools/https/").json()["dialog"]
        self.assertIn("data-launcher-https-none", dialog)
        self.assertNotIn("<select", dialog)

    @needs_https
    def test_https_request_and_update_ip_make_https_actions(self):
        response = self.client.post("/admin-tools/https/request/", {"address": "10.0.0.3"})
        self.assertEqual(response.status_code, 202, response.content)
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual((action.kind, action.target, json.loads(action.words), action.user),
                         ("https", "https", ["request", "10.0.0.3"], self.owner))
        self.assertIn("Requesting a certificate for", response.json()["text"])
        self.assertEqual(len(self.executor.calls), 1)
        response = self.client.post("/admin-tools/https/update-ip/", {"address": "192.168.1.20"})
        self.assertEqual(response.status_code, 202, response.content)
        action = Action.objects.get(pk=response.json()["action"])
        self.assertEqual(json.loads(action.words), ["update-ip", "192.168.1.20"])
        name = Identity.load(tls_dir(self.data)).name
        self.assertEqual(response.json()["text"], f"Pointing {name} at 192.168.1.20.")

    @needs_https
    def test_https_requests_take_only_this_macs_network_addresses(self):
        for address in ("8.8.8.8", "10.0.0.4", ""):
            response = self.client.post("/admin-tools/https/request/", {"address": address})
            self.assertEqual(response.status_code, 400)
            self.assertEqual(response.json(), {"error": NOT_AN_ADDRESS.format(
                address=address or "No address")})
        self.assertFalse(Action.objects.filter(kind="https").exists())
        with mock.patch("launcher.tls.network_addresses", return_value=["203.0.113.10"]):
            response = self.client.post("/admin-tools/https/request/", {"address": "203.0.113.10"})
        self.assertEqual(response.status_code, 202, response.content)

    def test_https_is_the_owners(self):
        for method, url in (("get", "/admin-tools/https/"),
                            ("post", "/admin-tools/https/request/"),
                            ("post", "/admin-tools/https/update-ip/")):
            response = getattr(self.remote(), method)(url, {"address": "10.0.0.3"})
            self.assertEqual((response.status_code, response.json()), (403, {"error": OWNER_ONLY}))
        self.assertEqual(self.client.get("/admin-tools/https/request/").status_code, 405)
        self.assertFalse(Action.objects.filter(kind="https").exists())
