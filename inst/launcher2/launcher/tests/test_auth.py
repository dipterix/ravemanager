"""Tests of sign-in (launcher/auth.py, launcher/net.py), the login page,
the admin and the models' helpers."""
import ipaddress
import os
import socket
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import psutil
from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.models import AnonymousUser, Group
from django.http import HttpResponse
from django.test import Client, RequestFactory, SimpleTestCase, TestCase, override_settings

from launcher import net
from launcher.auth import (
    LocalOwnerMiddleware,
    allowed_profile,
    can_manage_session,
    default_group_for,
    is_local,
    owner_user,
    owner_username,
    resolve_session_group,
    session_owner_label,
    start_groups_for,
    visible_jobs,
    visible_sessions,
)
from launcher.dcf import DcfFile
from launcher.models import Fact, GroupSettings, Job, Profile, Session, UserSettings

User = get_user_model()
REMOTE = "203.0.113.7"


class SignInTests(TestCase):
    def test_a_local_request_is_the_owner_superuser(self):
        seen = []

        def view(request):
            seen.append(request)
            return HttpResponse("ok")

        middleware = LocalOwnerMiddleware(view)
        for _ in range(2):
            request = RequestFactory().get("/", REMOTE_ADDR="127.0.0.1")
            request.user = AnonymousUser()
            middleware(request)
        self.assertTrue(owner_username())
        for request in seen:
            self.assertIs(request.launcher_local, True)
            self.assertEqual(request.user.username, owner_username())
            self.assertTrue(request.user.is_superuser)
            self.assertTrue(request.user.is_staff)
            self.assertFalse(request.user.has_usable_password())
        self.assertEqual(User.objects.count(), 1)
        self.assertEqual(seen[0].user.pk, seen[1].user.pk)
        # a remote request keeps its own user
        request = RequestFactory().get("/", REMOTE_ADDR=REMOTE)
        request.user = AnonymousUser()
        middleware(request)
        self.assertIs(seen[-1].launcher_local, False)
        self.assertFalse(seen[-1].user.is_authenticated)

    def test_a_local_request_signed_in_as_another_person_stays_that_person(self):
        # Switch user on this Mac: the session's person, not the owner
        alice = User.objects.create_user("alice", password="pw")
        client = Client()
        client.force_login(alice)
        request = client.get("/apps/").wsgi_request
        self.assertIs(request.launcher_local, True)
        self.assertEqual(request.user.username, "alice")
        self.assertFalse(request.user.is_superuser)
        # a session of the owner's own name is the owner, as before
        client.force_login(owner_user())
        request = client.get("/apps/").wsgi_request
        self.assertEqual(request.user.username, owner_username())
        self.assertTrue(request.user.is_superuser)
        # signed out: this Mac's requests are the owner's again
        client.logout()
        self.assertEqual(client.get("/apps/").wsgi_request.user.username, owner_username())

    def test_owner_user_puts_back_the_flags_the_owner_unticked(self):
        owner = owner_user()
        flags = ("is_superuser", "is_staff", "is_active")
        for flag in flags:
            with self.subTest(flag=flag):
                User.objects.filter(pk=owner.pk).update(**{flag: False})
                again = owner_user()
                self.assertEqual(again.pk, owner.pk)
                self.assertEqual([getattr(again, name) for name in flags], [True] * 3)
                again.refresh_from_db()
                self.assertEqual([getattr(again, name) for name in flags], [True] * 3)
        # all three unticked in the admin: Admin and Admin Tools (with
        # Launcher settings) still open from this Mac
        User.objects.filter(pk=owner.pk).update(is_superuser=False, is_staff=False,
                                                is_active=False)
        self.assertEqual(self.client.get("/admin/").status_code, 200)
        self.assertContains(self.client.get("/admin-tools/"), 'id="launcher_settings"')
        # nothing to put back: only the read
        with self.assertNumQueries(1):
            owner_user()

    def test_ipv6_loopback_and_mapped_addresses_are_local(self):
        factory = RequestFactory()
        for address, local in (("::1", True), ("::ffff:127.0.0.1", True),
                               ("127.0.0.1", True), (REMOTE, False), ("", False)):
            with self.subTest(address=address):
                self.assertIs(is_local(factory.get("/", REMOTE_ADDR=address)), local)

    def test_a_remote_request_is_sent_to_the_login_page(self):
        response = self.client.get("/", REMOTE_ADDR=REMOTE)
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], "/accounts/login/?next=/")
        self.assertFalse(User.objects.exists())

    def test_forwarding_headers_do_not_make_a_remote_request_the_owner(self):
        # only REMOTE_ADDR decides whether a request comes from this Mac
        response = self.client.get(
            "/",
            REMOTE_ADDR=REMOTE,
            HTTP_HOST="127.0.0.1",
            HTTP_X_FORWARDED_FOR="127.0.0.1",
            HTTP_X_REAL_IP="127.0.0.1",
            HTTP_FORWARDED="for=127.0.0.1",
        )
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], "/accounts/login/?next=/")
        self.assertFalse(User.objects.exists())

    def test_a_remote_user_signs_in_with_a_password(self):
        User.objects.create_user("alice", password="pw")
        response = self.client.post(
            "/accounts/login/", {"username": "alice", "password": "wrong"}, REMOTE_ADDR=REMOTE
        )
        self.assertEqual(response.status_code, 200)
        response = self.client.post(
            "/accounts/login/", {"username": "alice", "password": "pw"}, REMOTE_ADDR=REMOTE
        )
        self.assertEqual(response.status_code, 302)
        self.assertIn(settings.SESSION_COOKIE_NAME, self.client.cookies)
        response = self.client.get("/", REMOTE_ADDR=REMOTE)
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], "/apps/")

    def test_the_owner_opens_the_admin_from_this_mac(self):
        for url in ("/admin/", "/admin/auth/group/add/", "/admin/launcher/job/"):
            with self.subTest(url=url):
                self.assertEqual(self.client.get(url).status_code, 200)

    def test_allowed_profile_follows_enabled_groups_and_the_default_profile(self):
        alice = User.objects.create_user("alice", password="pw")
        self.assertIsNone(allowed_profile(alice))
        b = Group.objects.create(name="b")
        settings_b = GroupSettings.objects.create(group=b, profile="/p/b.dcf", enabled=False)
        alice.groups.add(b)
        self.assertIsNone(allowed_profile(alice))
        settings_b.enabled = True
        settings_b.save()
        a = Group.objects.create(name="a")
        GroupSettings.objects.create(group=a, profile="/p/a.dcf", enabled=True)
        alice.groups.add(a)
        self.assertEqual(allowed_profile(alice), "/p/a.dcf")
        UserSettings.objects.create(user=alice, default_profile="/p/mine.dcf")
        self.assertEqual(allowed_profile(alice), "/p/mine.dcf")

        # a default profile does not help without an enabled group; a group
        # without settings is not enabled; an enabled group without a
        # profile gives None
        bob = User.objects.create_user("bob", password="pw")
        UserSettings.objects.create(user=bob, default_profile="/p/bob.dcf")
        bare = Group.objects.create(name="bare")
        bob.groups.add(bare)
        self.assertIsNone(allowed_profile(bob))
        carol = User.objects.create_user("carol", password="pw")
        empty = Group.objects.create(name="empty")
        GroupSettings.objects.create(group=empty, profile="", enabled=True)
        carol.groups.add(empty)
        self.assertIsNone(allowed_profile(carol))
        # A superuser is not asked: the pages let the owner choose any
        # profile and call allowed_profile() only for other people.

    def test_the_login_page_opens(self):
        response = self.client.get("/accounts/login/", REMOTE_ADDR=REMOTE)
        self.assertEqual(response.status_code, 200)
        self.assertContains(response, "RAVE Launcher")
        for css in ("/static/bootstrap/bootstrap.min.css",
                    "/static/shidashi/shidashi/css/shidashi.css",
                    "/static/launcher/launcher.css"):
            self.assertContains(response, f'href="{css}"')
        self.assertContains(response, 'name="csrfmiddlewaretoken"')
        self.assertContains(response, 'name="username"')
        self.assertContains(response, 'name="password"')

    def test_static_files_are_served_without_signing_in(self):
        with tempfile.TemporaryDirectory() as tmp:
            bootstrap = Path(tmp) / "css precompiled 5"
            bootstrap.mkdir()
            (bootstrap / "bootstrap.min.css").write_text("body{margin:0}", encoding="utf-8")
            with override_settings(STATICFILES_DIRS=[("bootstrap", str(bootstrap))]):
                response = Client().get("/static/bootstrap/bootstrap.min.css", REMOTE_ADDR=REMOTE)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(b"".join(response.streaming_content), b"body{margin:0}")

    def test_the_name_on_the_pages_is_read_from_settings_dcf_at_each_request(self):
        with tempfile.TemporaryDirectory() as home, override_settings(DATA_DIR=Path(home)):
            DcfFile(Path(home) / "settings.dcf").write({"Name": "Lab Launcher"})
            self.assertContains(self.client.get("/accounts/login/", REMOTE_ADDR=REMOTE),
                                "Lab Launcher")
            DcfFile(Path(home) / "settings.dcf").write({"Name": "Other Name"})
            response = self.client.get("/accounts/login/", REMOTE_ADDR=REMOTE)
            self.assertContains(response, "Other Name")
            self.assertIs(response.context["launcher_local"], False)
            self.assertIs(response.context["is_owner"], False)
            response = self.client.get("/accounts/login/")
            self.assertIs(response.context["launcher_local"], True)
            self.assertIs(response.context["is_owner"], True)

    def test_visible_rows_are_every_row_for_the_owner_and_their_own_for_others(self):
        owner = owner_user()
        alice = User.objects.create_user("alice", password="pw")
        Job.objects.create(job="job-a", user=alice)
        Job.objects.create(job="job-o", user=owner)
        Job.objects.create(job="job-n")
        Session.objects.create(id="session-a", user=alice)
        Session.objects.create(id="session-o", user=owner)
        self.assertEqual(set(visible_jobs(owner).values_list("job", flat=True)),
                         {"job-a", "job-o", "job-n"})
        self.assertEqual(list(visible_jobs(alice).values_list("job", flat=True)), ["job-a"])
        self.assertEqual(set(visible_sessions(owner).values_list("id", flat=True)),
                         {"session-a", "session-o"})
        self.assertEqual(list(visible_sessions(alice).values_list("id", flat=True)),
                         ["session-a"])
        self.assertEqual(list(visible_jobs(AnonymousUser())), [])
        self.assertEqual(list(visible_sessions(AnonymousUser())), [])

    def test_session_group_visibility_management_and_labels(self):
        owner = owner_user()
        alice = User.objects.create_user("alice", password="pw")
        bob = User.objects.create_user("bob", password="pw")
        carol = User.objects.create_user("carol", password="pw")
        alpha = Group.objects.create(name="alpha")
        beta = Group.objects.create(name="beta")
        off = Group.objects.create(name="off")
        bare = Group.objects.create(name="bare")
        GroupSettings.objects.create(group=alpha, profile="/p/a.dcf", enabled=True)
        GroupSettings.objects.create(group=beta, profile="/p/b.dcf", enabled=True)
        GroupSettings.objects.create(group=off, profile="/p/o.dcf", enabled=False)
        alice.groups.add(alpha, beta, off, bare)
        bob.groups.add(alpha, off)
        carol.groups.add(beta)

        self.assertEqual([g.name for g in start_groups_for(alice)], ["alpha", "beta"])
        self.assertEqual(default_group_for(alice), alpha)
        self.assertEqual([g.name for g in start_groups_for(owner)], ["alpha", "beta"])
        self.assertIsNone(default_group_for(owner))
        self.assertEqual(resolve_session_group(alice, None), (True, alpha))
        self.assertEqual(resolve_session_group(alice, ""), (True, None))
        self.assertEqual(resolve_session_group(alice, "beta"), (True, beta))
        self.assertEqual(resolve_session_group(alice, "off"), (False, None))
        self.assertEqual(resolve_session_group(alice, "bare"), (False, None))
        self.assertEqual(resolve_session_group(bob, "beta"), (False, None))
        self.assertEqual(resolve_session_group(owner, None), (True, None))
        self.assertEqual(resolve_session_group(owner, "alpha"), (True, alpha))

        s_alpha = Session.objects.create(id="s-alpha", user=alice, group=alpha)
        s_beta = Session.objects.create(id="s-beta", user=alice, group=beta)
        s_priv = Session.objects.create(id="s-priv", user=alice, group=None)
        s_off = Session.objects.create(id="s-off", user=alice, group=off)
        s_owner = Session.objects.create(id="s-owner", user=owner, group=None)

        self.assertEqual(session_owner_label(s_alpha), "alpha:alice")
        self.assertEqual(session_owner_label(s_priv), "-:alice")
        self.assertEqual(session_owner_label(s_owner), f"-:{owner.username}")
        self.assertEqual(set(visible_sessions(bob).values_list("id", flat=True)), {"s-alpha"})
        self.assertEqual(set(visible_sessions(carol).values_list("id", flat=True)), {"s-beta"})
        self.assertEqual(set(visible_sessions(alice).values_list("id", flat=True)),
                         {"s-alpha", "s-beta", "s-priv", "s-off"})
        self.assertEqual(set(visible_sessions(owner).values_list("id", flat=True)),
                         {"s-alpha", "s-beta", "s-priv", "s-off", "s-owner"})
        self.assertTrue(can_manage_session(alice, s_alpha))
        self.assertTrue(can_manage_session(owner, s_alpha))
        self.assertFalse(can_manage_session(bob, s_alpha))
        # kicking bob out of alpha hides s-alpha immediately
        bob.groups.remove(alpha)
        self.assertEqual(list(visible_sessions(bob).values_list("id", flat=True)), [])


class AdminTests(TestCase):
    """Requests from this Mac (the test client's 127.0.0.1): the owner."""

    def test_the_copies_are_read_only_in_the_admin(self):
        Job.objects.create(job="job-261216-150000-AAAA", type="rave_session", status="running")
        for model in ("profile", "job", "session", "toast", "action"):
            with self.subTest(model=model):
                self.assertEqual(self.client.get(f"/admin/launcher/{model}/").status_code, 200)
                self.assertEqual(self.client.get(f"/admin/launcher/{model}/add/").status_code, 403)
        url = "/admin/launcher/job/job-261216-150000-AAAA/"
        response = self.client.get(url + "change/")
        self.assertEqual(response.status_code, 200)
        self.assertNotContains(response, 'name="_save"')
        self.assertEqual(self.client.post(url + "delete/").status_code, 403)
        self.assertTrue(Job.objects.filter(job="job-261216-150000-AAAA").exists())
        # Other launchers is gone, with its table
        self.assertEqual(self.client.get("/admin/launcher/otherlauncher/").status_code, 404)

    def test_the_group_profile_is_a_choice_among_the_profiles(self):
        Profile.objects.create(path="/Applications/rave/profiles/rave.dcf", name="default",
                               kind="application", label="default (Application)", position=0)
        Profile.objects.create(path="/Applications/rave/profiles/lab.dcf", name="lab",
                               kind="application", label="lab (Application)", position=1)
        group = Group.objects.create(name="old")
        GroupSettings.objects.create(group=group, profile="/Volumes/gone/old.dcf")
        response = self.client.get(f"/admin/auth/group/{group.pk}/change/")
        self.assertContains(
            response,
            '<option value="/Applications/rave/profiles/lab.dcf">lab (Application)</option>',
            html=True,
        )
        self.assertContains(
            response,
            '<option value="/Volumes/gone/old.dcf" selected>/Volumes/gone/old.dcf (not listed)</option>',
            html=True,
        )

        def add_group(name, profile):
            return self.client.post("/admin/auth/group/add/", {
                "name": name,
                "groupsettings-TOTAL_FORMS": "1",
                "groupsettings-INITIAL_FORMS": "0",
                "groupsettings-MIN_NUM_FORMS": "0",
                "groupsettings-MAX_NUM_FORMS": "1",
                "groupsettings-0-profile": profile,
                "groupsettings-0-enabled": "on",
                # the group's umasks (launcher.permissions): none
                "launcher_umasks-TOTAL_FORMS": "0",
                "launcher_umasks-INITIAL_FORMS": "0",
            })

        self.assertEqual(add_group("lab", "/Applications/rave/profiles/lab.dcf").status_code, 302)
        row = GroupSettings.objects.get(group__name="lab")
        self.assertEqual((row.profile, row.enabled), ("/Applications/rave/profiles/lab.dcf", True))
        # a path that is not offered is refused
        response = add_group("other", "/etc/passwd.dcf")
        self.assertEqual(response.status_code, 200)
        self.assertFalse(Group.objects.filter(name="other").exists())
        # the settings of a new group are kept even when left as they are
        self.assertEqual(add_group("plain", "").status_code, 302)
        row = GroupSettings.objects.get(group__name="plain")
        self.assertEqual((row.profile, row.enabled), ("", True))
        # a user's default profile is a choice too
        alice = User.objects.create_user("alice", password="pw")
        response = self.client.get(f"/admin/auth/user/{alice.pk}/change/")
        self.assertContains(response, "default (Application)")


class FactTests(TestCase):
    def test_a_fact_is_written_only_when_its_json_changes(self):
        self.assertEqual(Fact.read("info"), {})
        self.assertIs(Fact.write("info", {"build": "2026.12.1", "age_days": 6}), True)
        self.assertEqual(Fact.read("info"), {"build": "2026.12.1", "age_days": 6})
        with self.assertNumQueries(1):
            self.assertIs(Fact.write("info", {"age_days": 6, "build": "2026.12.1"}), False)
        self.assertIs(Fact.write("info", {"build": "2026.12.2", "age_days": 0}), True)
        self.assertEqual(Fact.read("info")["build"], "2026.12.2")
        self.assertEqual(Fact.objects.count(), 1)


def interface_address(family, text):
    """One address of psutil.net_if_addrs()."""
    return SimpleNamespace(family=family, address=text, netmask=None, broadcast=None, ptp=None)


class AddressTests(SimpleTestCase):
    def test_this_macs_addresses_are_read_once_a_minute(self):
        interfaces = {
            "lo0": [interface_address(socket.AF_INET, "127.0.0.1"),
                    interface_address(socket.AF_INET6, "fe80::1%lo0")],
            "en0": [interface_address(psutil.AF_LINK, "aa:bb:cc:dd:ee:ff"),
                    interface_address(socket.AF_INET, "192.168.1.20"),
                    interface_address(socket.AF_INET6, "fe80::aede:48ff:fe00:1122%en0")],
            "en5": [interface_address(socket.AF_INET, "10.0.0.5")],
        }
        now = [1000.0]
        with mock.patch.dict(net._cache, {"at": None, "addresses": frozenset()}), \
                mock.patch.object(net, "_clock", lambda: now[0]), \
                mock.patch.object(net.psutil, "net_if_addrs", return_value=interfaces) as read:
            self.assertEqual(net.local_addresses(), frozenset({
                "127.0.0.1", "::1", "192.168.1.20", "10.0.0.5",
            }))
            self.assertEqual(net.ipv4_addresses(), ["10.0.0.5", "192.168.1.20"])
            now[0] += 59
            net.local_addresses()
            self.assertEqual(read.call_count, 1)
            now[0] += 2
            net.local_addresses()
            self.assertEqual(read.call_count, 2)

    def test_link_local_and_unspecified_addresses_are_never_local(self):
        # Without its zone, an IPv6 link-local address names no single
        # interface (every Mac's lo0 holds fe80::1), so it cannot show that
        # a request comes from this Mac. 2001:db8::5 (the documentation
        # prefix) stands for a global IPv6 address. IPv4 link-local has no
        # zone and stays.
        interfaces = {
            "lo0": [interface_address(socket.AF_INET, "127.0.0.1"),
                    interface_address(socket.AF_INET6, "::1"),
                    interface_address(socket.AF_INET6, "fe80::1%lo0")],
            "en0": [interface_address(socket.AF_INET6, "fe80::aede:48ff:fe00:1122%en0"),
                    interface_address(socket.AF_INET6, "2001:db8::5"),
                    interface_address(socket.AF_INET, "169.254.10.20")],
            "utun9": [interface_address(socket.AF_INET, "0.0.0.0"),
                      interface_address(socket.AF_INET6, "::")],
        }
        factory = RequestFactory()
        with mock.patch.dict(net._cache, {"at": None, "addresses": frozenset()}), \
                mock.patch.object(net.psutil, "net_if_addrs", return_value=interfaces):
            self.assertEqual(net.local_addresses(),
                             frozenset({"127.0.0.1", "::1", "2001:db8::5", "169.254.10.20"}))
            self.assertEqual(net.ipv4_addresses(), ["169.254.10.20"])
            for address, local in (("fe80::1", False), ("fe80::1%lo0", False),
                                   ("fe80::aede:48ff:fe00:1122", False),
                                   ("0.0.0.0", False), ("::", False),
                                   ("::1", True), ("127.0.0.1", True),
                                   ("2001:db8::5", True), ("169.254.10.20", True)):
                with self.subTest(address=address):
                    self.assertIs(is_local(factory.get("/", REMOTE_ADDR=address)), local)
        # this Mac's own interfaces: no link-local or unspecified address
        for address in net.local_addresses():
            ip = ipaddress.ip_address(address)
            self.assertFalse(ip.is_unspecified, address)
            self.assertFalse(ip.version == 6 and ip.is_link_local, address)
        for address in ("0.0.0.0", "::", "fe80::1"):
            with self.subTest(address=address):
                self.assertIs(is_local(factory.get("/", REMOTE_ADDR=address)), False)

    def test_host_names_and_normal_addresses(self):
        # getfqdn() gives the name back when DNS knows no other
        def same():
            return mock.patch.object(net.socket, "getfqdn", side_effect=lambda name="": name)
        with mock.patch.object(net.socket, "gethostname", return_value="labmac"), same():
            self.assertEqual(net.host_names(), ["labmac", "labmac.local"])
        with mock.patch.object(net.socket, "gethostname", return_value="labmac.example.org"), \
                same():
            self.assertEqual(net.host_names(), ["labmac.example.org"])
        # a Linux server's short host name, and the full name DNS gives it
        with mock.patch.object(net.socket, "gethostname", return_value="labserver"), \
                mock.patch.object(net.socket, "getfqdn",
                                  return_value="labserver.example.org") as full:
            self.assertEqual(net.host_names(),
                             ["labserver", "labserver.local", "labserver.example.org"])
        full.assert_called_once_with("labserver")
        # a full name already listed is listed once, whatever its letter case
        with mock.patch.object(net.socket, "gethostname", return_value="labmac"), \
                mock.patch.object(net.socket, "getfqdn", return_value="labmac.local"):
            self.assertEqual(net.host_names(), ["labmac", "labmac.local"])
        with mock.patch.object(net.socket, "gethostname", return_value="Mac.lan"), \
                mock.patch.object(net.socket, "getfqdn", return_value="mac.lan"):
            self.assertEqual(net.host_names(), ["Mac.lan"])
        # a name that DNS cannot encode has no full name, and the launcher still starts
        with mock.patch.object(net.socket, "gethostname", return_value="a" * 70), \
                mock.patch.object(net.socket, "getfqdn",
                                  side_effect=UnicodeError("label too long")):
            self.assertEqual(net.host_names(), ["a" * 70, "a" * 70 + ".local"])
        self.assertEqual(net.normal_address("::ffff:127.0.0.1"), "127.0.0.1")
        self.assertEqual(net.normal_address("::ffff:192.168.1.20"), "192.168.1.20")
        self.assertEqual(net.normal_address(REMOTE), REMOTE)
        self.assertEqual(net.normal_address("::1"), "::1")
        self.assertEqual(net.normal_address("not an address"), "not an address")
