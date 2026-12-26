"""Tests of launcher/frontend.py: Caddy's config, the Caddy child (a
stand-in shell script that records its words and sleeps, or fails), and the
work around it (first start, the "https" Action, the upkeep, the card's
status) against the stand-in broker of tests/fake_broker.py. Also a real
waitress with runlauncher's options: forwarded headers count from
127.0.0.1 only. No real Caddy, broker or DNS."""
import http.client
import json
import os
import socket
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from unittest import mock

from django.http import HttpResponse
from django.test import Client, RequestFactory, SimpleTestCase, TestCase, override_settings

from launcher import frontend as frontend_module
from launcher import tls
from launcher.actions import new_action, run_action
from launcher.auth import owner_user
from launcher.dcf import LauncherSettings, free_port
from launcher.frontend import (
    LOCAL_ONLY, NO_ADDRESS, NO_CADDY, NOT_SET_UP, RESOLVE_FAIL_TTL, RESOLVE_TTL, Frontend,
    HttpsRedirectMiddleware,
    caddy_config, caddy_listen, first_start, get_frontend, https_action, https_origin,
    https_status, set_frontend, upkeep,
)
from launcher.management.commands.runlauncher import serve_options
from launcher.models import Toast
from launcher.system import own_ports
from launcher.tests.fake_broker import CaddyStandIn, FakeBroker, TestCA, needs_https

DAY = 86400.0


@needs_https
class CaCase:
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.ca = TestCA()

    @classmethod
    def tearDownClass(cls):
        cls.ca.close()
        super().tearDownClass()

    def make_scratch(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.home = Path(scratch.name)
        self.folder = self.home / "tls"
        self.caddy = CaddyStandIn(self.home)

    def frontend(self, program=None, host="0.0.0.0", port=18765, https_port=18443):
        front = Frontend(self.folder, str(self.caddy.path) if program is None else program,
                         startup=0.3)
        self.addCleanup(front.stop)
        front.configure(host, port, https_port)
        return front

    def pair(self, days=90):
        name = tls.Identity.load(self.folder).name
        self.ca.make_pair(self.folder, name, days)
        return name


@needs_https
class CaddyConfigTests(SimpleTestCase):
    def test_listen_follows_host(self):
        self.assertEqual(caddy_listen("0.0.0.0", 8443), ":8443")
        self.assertEqual(caddy_listen("::", 8443), ":8443")
        self.assertIsNone(caddy_listen("127.0.0.1", 8443))
        self.assertIsNone(caddy_listen("::1", 8443))
        self.assertEqual(caddy_listen("192.168.1.5", 8443), "192.168.1.5:8443")
        self.assertEqual(caddy_listen("fd00::5", 8443), "[fd00::5]:8443")

    def test_config(self):
        config = caddy_config("/x/tls", "abc.local.dipterix.org", ":8443", "127.0.0.1:18765")
        self.assertEqual(config["admin"], {"disabled": True, "config": {"persist": False}})
        self.assertEqual(config["storage"], {"module": "file_system", "root": "/x/tls/caddy"})
        self.assertEqual(config["apps"]["tls"]["certificates"]["load_files"],
                         [{"certificate": "/x/tls/cert.pem", "key": "/x/tls/key.pem"}])
        server = config["apps"]["http"]["servers"]["launcher"]
        self.assertEqual(server["listen"], [":8443"])
        self.assertEqual(server["protocols"], ["h1", "h2"])
        self.assertEqual(server["automatic_https"], {"disable": True})
        self.assertEqual(server["tls_connection_policies"],
                         [{"fallback_sni": "abc.local.dipterix.org"}])
        self.assertEqual(https_origin("abc.local.dipterix.org", 443), "https://abc.local.dipterix.org")
        self.assertEqual(https_origin("abc.local.dipterix.org", 8443),
                         "https://abc.local.dipterix.org:8443")
        bare, session, launcher = server["routes"]
        self.assertEqual(bare["handle"][0]["status_code"], 308)
        self.assertTrue(bare["terminal"])
        self.assertEqual(session["match"], [{"path_regexp": {"name": "s", "pattern": "^/s/([^/]+)(/.*)$"}}])
        self.assertEqual(session["handle"][0], {"handler": "vars", "rave_upstream": ""})
        self.assertEqual(session["handle"][1]["rewrite"],
                         {"method": "GET", "uri": "/_session-auth/{http.regexp.s.1}/"})
        self.assertEqual(session["handle"][1]["upstreams"], [{"dial": "127.0.0.1:18765"}])
        self.assertEqual(session["handle"][2],
                         {"handler": "rewrite", "strip_path_prefix": "/s/{http.regexp.s.1}"})
        self.assertEqual(session["handle"][3],
                         {"handler": "reverse_proxy",
                          "upstreams": [{"dial": "{http.vars.rave_upstream}"}]})
        self.assertTrue(session["terminal"])
        self.assertEqual(launcher, {"handle": [{"handler": "reverse_proxy",
                                                "upstreams": [{"dial": "127.0.0.1:18765"}]}]})
        # no trusted_proxies: Caddy drops the X-Forwarded-* a visitor sends
        self.assertNotIn("trusted_proxies", json.dumps(config))


class FrontendTests(CaCase, SimpleTestCase):
    def setUp(self):
        self.make_scratch()

    def test_not_configured(self):
        front = Frontend(self.folder, str(self.caddy.path))
        self.assertFalse(front.start())
        self.assertEqual(front.state()["error"], NOT_SET_UP)

    def test_loopback_host_is_a_note_not_an_error(self):
        self.pair()
        front = self.frontend(host="127.0.0.1")
        self.assertFalse(front.start())
        state = front.state()
        self.assertEqual(state["error"], "")
        self.assertEqual(state["note"], LOCAL_ONLY.format(host="127.0.0.1"))
        self.assertEqual(self.caddy.calls(), [])

    def test_faults(self):
        front = self.frontend(port=18443, https_port=18443)
        self.assertFalse(front.start())
        self.assertIn("is the same as Port", front.state()["error"])
        front = self.frontend(program="")
        self.assertFalse(front.start())
        self.assertEqual(front.state()["error"], NO_CADDY)
        front = self.frontend()
        self.assertFalse(front.start())
        self.assertEqual(front.state()["error"], "HTTPS is off: There is no certificate yet.")
        self.assertEqual(self.caddy.calls(), [])

    def test_start_stop_restart(self):
        name = self.pair()
        front = self.frontend()
        self.assertTrue(front.start())
        self.assertTrue(front.running())
        self.assertEqual(front.url(), f"https://{name}:18443/")
        self.assertEqual(front.state(), {"running": True, "url": f"https://{name}:18443/",
                                         "error": "", "note": ""})
        config = self.folder / "caddy.json"
        self.assertEqual(self.caddy.calls(), [["run", "--config", str(config)]])
        self.assertEqual(self.caddy.data_homes(), [str(self.folder / "caddy" / "data")])
        written = json.loads(config.read_text())
        self.assertEqual(written, caddy_config(self.folder, name, ":18443", "127.0.0.1:18765"))
        pid = int((self.folder / "caddy.pid").read_text())
        self.assertTrue(front.start())  # runs already: no second Caddy
        self.assertEqual(len(self.caddy.calls()), 1)
        self.assertTrue(front.restart())
        self.assertEqual(len(self.caddy.calls()), 2)
        self.assertNotEqual(int((self.folder / "caddy.pid").read_text()), pid)
        front.stop()
        self.assertFalse(front.running())
        self.assertEqual(front.url(), "")
        self.assertFalse((self.folder / "caddy.pid").exists())

    def test_a_caddy_that_cannot_start(self):
        self.pair()
        self.caddy.fail()
        front = self.frontend()
        self.assertFalse(front.start())
        self.assertEqual(front.state()["error"], "Caddy could not start: Error: loading initial "
                         "config: listen tcp :8443: bind: address already in use")
        self.assertFalse(front.running())

    def test_a_caddy_that_stopped_shows_why(self):
        self.pair()
        front = self.frontend()
        self.assertTrue(front.start())
        with open(self.folder / "caddy.log", "a") as log:
            log.write('{"level":"error","msg":"oops","error":"tls: bad certificate"}\n')
        front._process.kill()
        front._process.wait(5)
        self.assertEqual(front.state()["error"], "Caddy stopped: tls: bad certificate")
        self.assertTrue(front.start())
        self.assertEqual(front.state()["error"], "")

    def test_a_left_behind_caddy_is_stopped(self):
        self.pair()
        config = self.folder / "caddy.json"
        old = subprocess.Popen([str(self.caddy.path), "run", "--config", str(config)])
        self.addCleanup(old.kill)
        (self.folder / "caddy.pid").write_text(f"{old.pid}\n")
        time.sleep(0.2)
        front = self.frontend()
        self.assertTrue(front.start())
        self.assertIsNotNone(old.wait(5))

    def test_another_program_in_the_pid_file_is_left_alone(self):
        self.pair()
        other = subprocess.Popen(["/bin/sleep", "30"])
        self.addCleanup(other.kill)
        (self.folder / "caddy.pid").write_text(f"{other.pid}\n")
        front = self.frontend()
        self.assertTrue(front.start())
        self.assertIsNone(other.poll())


class HttpsWorkTests(CaCase, TestCase):
    """first_start(), https_action(), upkeep() and https_status() with
    DATA_DIR a scratch home, the stand-in broker and caddy."""

    def setUp(self):
        self.make_scratch()
        self.broker = FakeBroker(self.ca).start()
        self.addCleanup(self.broker.stop)
        override = override_settings(DATA_DIR=self.home)
        override.enable()
        self.addCleanup(override.disable)
        self.write_settings()
        self.front = self.frontend()
        set_frontend(self.front)
        self.addCleanup(set_frontend, None)
        for target, value in (("default_route_address", "192.168.1.20"),
                              ("resolves_to", True)):
            patcher = mock.patch.object(tls, target, return_value=value)
            self.mocks = getattr(self, "mocks", {})
            self.mocks[target] = patcher.start()
            self.addCleanup(patcher.stop)
        patcher = mock.patch("launcher.net.local_addresses",
                             return_value=frozenset({"127.0.0.1", "192.168.1.20"}))
        self.local = patcher.start()
        self.addCleanup(patcher.stop)

    def write_settings(self, extra=""):
        (self.home / "settings.dcf").write_text(
            "Host: 0.0.0.0\nPort: 18765\nHttpsPort: 18443\n"
            f"CertBroker: {self.broker.url}\n{extra}")

    def launcher(self):
        return LauncherSettings(self.home).load()

    def toasts(self):
        return list(Toast.objects.order_by("pk").values_list("level", "text"))

    def test_first_start_works(self):
        text = first_start()
        name = tls.Identity.load(self.folder).name
        self.assertEqual(self.launcher().https, "yes")
        self.assertTrue(self.front.running())
        self.assertEqual(text, f"HTTPS works: https://{name}:18443/ {name} and this computer's "
                               "address 192.168.1.20 are now in public DNS.")
        self.assertEqual(self.toasts(), [("success", text)])
        [toast] = Toast.objects.all()
        self.assertEqual(toast.user, owner_user())
        self.assertEqual(self.broker.requests[0][1]["lan_ip"], "192.168.1.20")

    def test_first_start_warns_when_the_name_does_not_resolve(self):
        self.mocks["resolves_to"].return_value = False
        text = first_start()
        self.assertIn("does not resolve to 192.168.1.20 here yet", text)
        self.assertIn("DNS rebinding protection", text)

    def test_first_start_with_a_local_host(self):
        self.write_settings("Host: 127.0.0.1\n")
        self.front.configure("127.0.0.1", 18765, 18443)
        text = first_start()
        self.assertEqual(self.launcher().https, "yes")
        self.assertFalse(self.front.running())
        self.assertIn("is ready. " + LOCAL_ONLY.format(host="127.0.0.1"), text)
        self.assertEqual(self.toasts()[0][0], "info")

    def test_first_start_uses_a_private_host(self):
        self.write_settings("Host: 10.0.0.7\n")
        first_start()
        self.assertEqual(self.broker.requests[0][1]["lan_ip"], "10.0.0.7")

    def test_first_start_uses_https_prefix(self):
        self.write_settings("HttpsPrefix: neuro-3\n")
        first_start()
        ident = self.broker.requests[0][1]["install_id"]
        self.assertRegex(ident, r"^neuro-3-[a-z2-7]{8}$")
        self.assertEqual(https_status()["name"], f"{ident}.local.dipterix.org")

    def test_first_start_uses_a_public_host(self):
        self.write_settings("Host: 203.0.113.10\n")
        self.mocks["resolves_to"].return_value = False
        text = first_start()
        self.assertEqual(self.broker.requests[0][1]["lan_ip"], "203.0.113.10")
        self.assertIn("DNS may still be updating", text)
        self.assertNotIn("DNS rebinding protection", text)

    def test_first_start_fails_once(self):
        self.broker.reply = (403, {"detail": "Invalid install secret"})
        text = first_start()
        self.assertEqual(self.launcher().https, "no")
        self.assertFalse(self.front.running())
        self.assertEqual(text, "HTTPS is off: The certificate broker refused (403): Invalid "
                               "install secret " + frontend_module.LATER)
        self.assertEqual(self.toasts(), [("info", text)])
        self.assertIn("refused (403)", tls.Identity.load(self.folder).last_error)
        # HTTPS no: the upkeep never tries again
        self.assertEqual(upkeep(), "")
        self.assertEqual(len(self.broker.requests), 1)

    def test_first_start_without_an_address(self):
        self.mocks["default_route_address"].return_value = None
        text = first_start()
        self.assertEqual(self.launcher().https, "no")
        self.assertIn(NO_ADDRESS, text)
        self.assertEqual(tls.Identity.load(self.folder).last_error, NO_ADDRESS)
        self.assertEqual(self.broker.requests, [])

    def test_the_https_action(self):
        self.write_settings("HTTPS: no\n")
        owner = owner_user()
        action = new_action(owner, "https", "https", ["request", "192.168.1.20"])
        run_action(action.pk)
        action.refresh_from_db()
        name = tls.Identity.load(self.folder).name
        self.assertEqual((action.status, action.output),
                         ("done", f"HTTPS works: https://{name}:18443/"))
        self.assertEqual(self.launcher().https, "yes")
        self.assertTrue(self.front.running())
        self.assertEqual(self.toasts(), [("success", action.output)])
        action = new_action(owner, "https", "https", ["update-ip", "10.0.0.9"])
        run_action(action.pk)
        action.refresh_from_db()
        self.assertEqual(action.output, f"{name} now points at 10.0.0.9.")
        self.assertEqual(tls.Identity.load(self.folder).address, "10.0.0.9")
        self.broker.reply = (429, {"detail": "rateLimited"})
        action = new_action(owner, "https", "https", ["request", "192.168.1.20"])
        run_action(action.pk)
        action.refresh_from_db()
        self.assertEqual(action.status, "failed")
        self.assertIn("rate limit", action.output)
        self.assertEqual(self.toasts()[-1], ("danger", action.output))
        # the pair that works stays, and so does Caddy
        self.assertTrue(self.front.running())
        with self.assertRaisesMessage(tls.TlsError, "There is no HTTPS action nothing"):
            https_action(["nothing"])

    def test_upkeep_renews_when_due_and_backs_off(self):
        self.write_settings("HTTPS: yes\n")
        first = tls.request_certificate(self.folder, self.broker.url, "192.168.1.20")
        self.front.start()
        self.assertEqual(upkeep(lambda: first.not_before + 50 * DAY), "")
        self.assertEqual(len(self.broker.requests), 1)
        self.assertEqual(upkeep(lambda: first.not_before + 61 * DAY), "")
        self.assertEqual(len(self.broker.requests), 2)
        self.assertEqual(len(self.caddy.calls()), 2)  # restarted with the new pair
        self.assertIn("was renewed", self.toasts()[-1][1])
        # a renewal that fails keeps the pair and waits 6 hours
        second = tls.check_pair(self.folder, tls.Identity.load(self.folder).name)
        self.broker.reply = (500, {"detail": "ACME error: boom"})
        due = second.not_before + 61 * DAY
        text = upkeep(lambda: due)
        self.assertIn("The certificate was not renewed: The certificate broker refused (500)",
                      text)
        self.assertEqual(self.toasts()[-1][0], "danger")
        self.assertEqual(len(self.broker.requests), 3)
        self.assertIn("next try in 6 hours", upkeep(lambda: due + 3600))
        self.assertEqual(len(self.broker.requests), 3)
        self.broker.reply = None
        self.assertEqual(upkeep(lambda: due + 6 * 3600), "")
        self.assertEqual(len(self.broker.requests), 4)

    def test_upkeep_follows_a_new_address(self):
        self.write_settings("HTTPS: yes\n")
        tls.request_certificate(self.folder, self.broker.url, "192.168.1.20")
        self.local.return_value = frozenset({"127.0.0.1", "10.0.0.3"})
        self.mocks["default_route_address"].return_value = "10.0.0.3"
        self.assertEqual(upkeep(), "")
        self.assertEqual(self.broker.requests[-1][0], "/update-ip")
        self.assertEqual(tls.Identity.load(self.folder).address, "10.0.0.3")
        self.assertIn("now points at 10.0.0.3", self.toasts()[-1][1])
        # no private address now: the status bar says so
        self.local.return_value = frozenset({"127.0.0.1"})
        self.mocks["default_route_address"].return_value = None
        self.assertIn("is no longer this computer's address", upkeep())

    def test_upkeep_starts_a_caddy_that_stopped(self):
        self.write_settings("HTTPS: yes\n")
        tls.request_certificate(self.folder, self.broker.url, "192.168.1.20")
        self.front.start()
        self.front._process.kill()
        self.front._process.wait(5)
        self.assertEqual(upkeep(), "")
        self.assertTrue(self.front.running())

    def test_upkeep_does_nothing_unless_https_is_yes(self):
        for value in ("auto", "no"):
            self.write_settings(f"HTTPS: {value}\n")
            self.assertEqual(upkeep(), "")
        self.assertEqual(self.broker.requests, [])
        self.assertEqual(self.caddy.calls(), [])

    def test_status(self):
        with mock.patch.object(tls, "network_addresses", return_value=["192.168.1.20", "10.0.0.3"]):
            status = https_status()
            self.assertEqual(status["setting"], "no")
            self.assertEqual(status["problem"], "There is no certificate yet.")
            self.assertIsNone(status["valid_until"])
            self.assertEqual(status["suggested"], "192.168.1.20")
            self.assertFalse(status["address_is_mine"])
            tls.request_certificate(self.folder, self.broker.url, "192.168.1.20")
            self.front.start()
            status = https_status()
        self.assertEqual(status["problem"], "")
        self.assertAlmostEqual((status["valid_until"] - status["valid_from"]).days, 90)
        self.assertTrue(status["address_is_mine"])
        self.assertTrue(status["running"])
        self.assertEqual(status["addresses"], ["192.168.1.20", "10.0.0.3"])
        self.assertEqual(status["broker"], self.broker.url)

    def test_get_frontend_uses_the_settings(self):
        set_frontend(None)
        with override_settings(CADDY_COMMAND="/opt/caddy"):
            front = get_frontend()
        self.assertEqual((front.folder, front.program), (self.folder, "/opt/caddy"))
        self.assertFalse(front.configured)


def echo_app(environ, start_response):
    body = json.dumps({"remote": environ.get("REMOTE_ADDR"),
                       "scheme": environ.get("wsgi.url_scheme"),
                       "forwarded": environ.get("HTTP_X_FORWARDED_FOR")}).encode()
    start_response("200 OK", [("Content-Type", "application/json")])
    return [body]


class HttpsUrlTests(CaCase, SimpleTestCase):
    """Frontend.https_url(): where a page asked for over HTTP goes."""

    def setUp(self):
        self.make_scratch()

    def test_only_while_caddy_runs_and_the_name_resolves_here(self):
        name = self.pair()
        tls.Identity.load(self.folder).save(Address="192.168.1.20")
        front = self.frontend()
        with mock.patch.object(tls, "resolves_to", return_value=True) as resolves:
            self.assertEqual(front.https_url("/apps/"), "")  # not started
            self.assertTrue(front.start())
            self.assertEqual(front.https_url("/apps/?a=1"), f"https://{name}:18443/apps/?a=1")
            self.assertEqual(front.https_url(), f"https://{name}:18443/")
        # one lookup, kept for RESOLVE_TTL seconds
        resolves.assert_called_once_with(name, "192.168.1.20")
        front._resolved = (name, True, time.monotonic() - RESOLVE_TTL - 1)
        with mock.patch.object(tls, "resolves_to", return_value=False) as resolves:
            self.assertEqual(front.https_url("/apps/"), "")
        resolves.assert_called_once_with(name, "192.168.1.20")
        # a failed lookup expires after RESOLVE_FAIL_TTL (shorter than RESOLVE_TTL)
        front._resolved = (name, False, time.monotonic() - RESOLVE_FAIL_TTL - 1)
        with mock.patch.object(tls, "resolves_to", return_value=True) as resolves:
            self.assertEqual(front.https_url("/apps/"), f"https://{name}:18443/apps/")
        resolves.assert_called_once_with(name, "192.168.1.20")
        # port 443 omits :443 from url() and https_url()
        front.https_port = 443
        self.assertEqual(front.url(), f"https://{name}/")
        self.assertEqual(front.https_url("/apps/"), f"https://{name}/apps/")
        front.clear_resolved()
        self.assertIsNone(front._resolved)
        front.stop()
        self.assertEqual(front.https_url("/apps/"), "")

    def test_no_registered_address_means_no_redirect(self):
        self.pair()
        front = self.frontend()
        self.assertTrue(front.start())
        with mock.patch.object(tls, "resolves_to", return_value=True) as resolves:
            self.assertEqual(front.https_url("/apps/"), "")
        resolves.assert_not_called()


class StubFrontend:
    """Gives https_url() as a running Caddy whose name resolves would, or
    "" (base "")."""

    def __init__(self, base):
        self.base = base

    def https_url(self, path="/"):
        return self.base + path if self.base else ""


class HttpsRedirectTests(TestCase):
    """HttpsRedirectMiddleware: pages that another computer opens over HTTP
    go to HTTPS; this Mac's 127.0.0.1, the pages' own calls, other methods
    and HTTPS requests do not."""

    BASE = "https://abc.local.dipterix.org:18443"
    REMOTE = "192.168.1.50"

    def setUp(self):
        set_frontend(StubFrontend(self.BASE))
        self.addCleanup(set_frontend, None)
        self.factory = RequestFactory()
        self.middleware = HttpsRedirectMiddleware(lambda request: HttpResponse("page"))

    def answer(self, method="get", path="/apps/?x=1", remote=REMOTE, secure=False, **headers):
        request = getattr(self.factory, method)(path, REMOTE_ADDR=remote, secure=secure, **headers)
        return self.middleware(request)

    def assertRedirected(self, response, path="/apps/?x=1"):
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response["Location"], self.BASE + path)

    def assertServed(self, response):
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.content, b"page")

    def test_a_page_opened_from_another_computer_goes_to_https(self):
        self.assertRedirected(self.answer(HTTP_SEC_FETCH_MODE="navigate"))
        self.assertRedirected(self.answer(method="head", HTTP_SEC_FETCH_MODE="navigate"))
        # a browser without Sec-Fetch headers: a page is what accepts text/html
        self.assertRedirected(self.answer(HTTP_ACCEPT="text/html,application/xhtml+xml,*/*;q=0.8"))
        self.assertRedirected(self.answer(remote="fd00::5", HTTP_SEC_FETCH_MODE="navigate"))

    def test_what_stays_on_http(self):
        for remote in ("127.0.0.1", "::1", "::ffff:127.0.0.1"):
            with self.subTest(remote=remote):
                self.assertServed(self.answer(remote=remote, HTTP_SEC_FETCH_MODE="navigate"))
        self.assertServed(self.answer(HTTP_SEC_FETCH_MODE="cors"))
        self.assertServed(self.answer(HTTP_SEC_FETCH_MODE="no-cors"))
        self.assertServed(self.answer(HTTP_ACCEPT="application/json"))
        self.assertServed(self.answer(method="post", HTTP_SEC_FETCH_MODE="navigate"))
        with override_settings(ALLOWED_HOSTS=["abc.local.dipterix.org", "192.168.1.20"]):
            self.assertServed(self.answer(
                secure=True, HTTP_HOST="abc.local.dipterix.org:18443", HTTP_SEC_FETCH_MODE="navigate"))
            # HTTPS at another host (e.g. LAN IP after clicking through the warning) moves to the name
            self.assertRedirected(self.answer(
                secure=True, HTTP_HOST="192.168.1.20:18443", HTTP_SEC_FETCH_MODE="navigate"))
            self.assertServed(self.answer(
                secure=True, HTTP_HOST="192.168.1.20:18443", HTTP_SEC_FETCH_MODE="cors"))
            self.assertServed(self.answer(
                method="post", secure=True, HTTP_HOST="192.168.1.20:18443"))
            # A host outside ALLOWED_HOSTS is left to Django's own host check (400)
            self.assertServed(self.answer(
                secure=True, HTTP_HOST="other.example:18443", HTTP_SEC_FETCH_MODE="navigate"))
            # /_session-auth/ internal forward-auth subrequests are never redirected
            self.assertServed(self.answer(
                path="/_session-auth/session-1/", secure=True,
                HTTP_HOST="192.168.1.20:18443", HTTP_SEC_FETCH_MODE="navigate"))
        set_frontend(StubFrontend(""))
        self.assertServed(self.answer(HTTP_SEC_FETCH_MODE="navigate"))

    def test_the_launcher_redirects_before_asking_for_a_sign_in(self):
        client = Client(REMOTE_ADDR=self.REMOTE)
        response = client.get("/apps/", HTTP_SEC_FETCH_MODE="navigate")
        self.assertRedirected(response, "/apps/")


class TrustedProxyTests(SimpleTestCase):
    """A real waitress with runlauncher's serve_options() and own_ports()."""

    def serve(self, host):
        from waitress.server import create_server
        port = free_port("127.0.0.1")
        server = create_server(echo_app, **own_ports(serve_options(host, port, 2)))

        def run():
            try:
                server.run()
            except (OSError, ValueError):
                pass  # close() from the test's thread ends the loop this way
        thread = threading.Thread(target=run, daemon=True)
        thread.start()

        def stop():
            server.close()
            thread.join(5)
        self.addCleanup(stop)
        return port

    def get(self, host, port, headers):
        connection = http.client.HTTPConnection(host, port, timeout=5)
        try:
            connection.request("GET", "/", headers=headers)
            return json.loads(connection.getresponse().read())
        finally:
            connection.close()

    def test_forwarded_headers_count_from_127_0_0_1_only(self):
        port = self.serve("::1")
        forged = {"X-Forwarded-For": "203.0.113.9", "X-Forwarded-Proto": "https"}
        # Caddy: 127.0.0.1
        self.assertEqual(self.get("127.0.0.1", port, forged),
                         {"remote": "203.0.113.9", "scheme": "https", "forwarded": "203.0.113.9"})
        # anyone else (here ::1): the headers are dropped
        self.assertEqual(self.get("::1", port, forged),
                         {"remote": "::1", "scheme": "http", "forwarded": None})
        # no headers from 127.0.0.1: itself, as before
        self.assertEqual(self.get("127.0.0.1", port, {}),
                         {"remote": "127.0.0.1", "scheme": "http", "forwarded": None})

    def test_options(self):
        self.assertEqual(serve_options("127.0.0.1", 18765, 4), {
            "threads": 4, "ident": "RAVE launcher", "trusted_proxy": "127.0.0.1",
            "trusted_proxy_count": 1, "trusted_proxy_headers": "x-forwarded-for x-forwarded-proto",
            "clear_untrusted_proxy_headers": True, "host": "127.0.0.1", "port": 18765})
        self.assertEqual(serve_options("0.0.0.0", 18765, 4)["host"], "0.0.0.0")
        self.assertEqual(serve_options("192.168.1.5", 18765, 4)["listen"],
                         "192.168.1.5:18765 127.0.0.1:18765")
        self.assertEqual(serve_options("::", 18765, 4)["listen"], "[::]:18765 127.0.0.1:18765")
        self.assertNotIn("host", serve_options("::", 18765, 4))
