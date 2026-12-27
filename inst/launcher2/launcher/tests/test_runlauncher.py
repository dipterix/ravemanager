"""Tests of `manage.py runlauncher` (launcher/management/commands/runlauncher.py).

DATA_DIR is a scratch folder holding a settings.dcf. `serve`, `open_browser`,
`start_https` (the first start's certificate request), the poller and the
indexer of comments are replaced by recorders, and the frontend is one whose
Caddy is a stand-in
script (tests/fake_broker.py): no server starts, no browser opens, no port
is bound, no broker is asked.
"""
import errno
import io
import os
import tempfile
import threading
from pathlib import Path
from unittest import mock

from django.core.management import call_command
from django.test import TestCase, override_settings

from launcher.auth import owner_username
from launcher.comments import get_indexer, set_indexer
from launcher.dcf import DcfFile
from launcher.frontend import NO_CADDY, Frontend, set_frontend
from launcher.management.commands import runlauncher
from launcher.models import Action
from launcher.poller import get_poller, set_poller
from launcher.system import https_supported, lock_file
from launcher.tests.fake_broker import CaddyStandIn, TestCA, needs_https
from launcher.tls import Identity


class RecordingPoller:
    def __init__(self, calls):
        self.calls = calls

    def start(self):
        self.calls.append("start")

    def stop(self, timeout=5.0):
        self.calls.append("stop")
        return True


class RunLauncherTests(TestCase):
    def setUp(self):
        self._scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self._scratch.cleanup)
        self.folder = Path(self._scratch.name)
        self.settings_path = self.folder / "settings.dcf"
        self.write_settings("Host: 127.0.0.1\nPort: 18765\nThreads: 4\nOpenBrowser: yes\n")
        override = override_settings(DATA_DIR=self.folder)
        override.enable()
        self.addCleanup(override.disable)

        self.poller_calls = []
        self.serve_calls = []
        self.browser_calls = []
        self.serve_effect = None

        def fake_serve(app, **kwargs):
            self.serve_calls.append((app, kwargs))
            if self.serve_effect is not None:
                raise self.serve_effect

        self.https_calls = []
        self.https_done = threading.Event()

        def fake_start_https():
            self.https_calls.append("first start")
            self.https_done.set()
            return "HTTPS is off: a test."

        # own_ports() would bind the ports on Windows: test_system.py
        for name, value in (("serve", fake_serve),
                            ("own_ports", lambda options: options),
                            ("open_browser", lambda url: self.browser_calls.append(url)),
                            ("start_https", fake_start_https)):
            patcher = mock.patch.object(runlauncher, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self._old_poller = get_poller()
        set_poller(RecordingPoller(self.poller_calls))
        self.addCleanup(set_poller, self._old_poller)
        # the indexer of comments starts and stops with the poller
        self.indexer_calls = []
        self._old_indexer = get_indexer()
        set_indexer(RecordingPoller(self.indexer_calls))
        self.addCleanup(set_indexer, self._old_indexer)
        self.caddy = CaddyStandIn(self.folder)
        self.frontend = Frontend(self.folder / "tls", str(self.caddy.path), startup=0.3)
        set_frontend(self.frontend)
        self.addCleanup(set_frontend, None)
        self.addCleanup(self.frontend.stop)

    def write_settings(self, text):
        self.settings_path.write_text(text)

    def run_command(self, *args):
        out, err = io.StringIO(), io.StringIO()
        call_command("runlauncher", *args, stdout=out, stderr=err)
        return out.getvalue(), err.getvalue()

    def test_runlauncher_serves_on_the_settings_host_port_and_threads(self):
        seen = {}
        original = runlauncher.write_record

        def spy(stream, record):
            seen["inode_before"] = os.fstat(stream.fileno()).st_ino
            seen["calls_so_far"] = list(self.poller_calls)
            original(stream, record)
            seen["inode_after"] = os.fstat(stream.fileno()).st_ino

        with mock.patch.object(runlauncher, "write_record", spy):
            out, _ = self.run_command("--no-browser")
        self.assertIn("RAVE launcher 2 of " + owner_username(), out)
        self.assertIn("URL: http://127.0.0.1:18765/", out)
        self.assertEqual(len(self.serve_calls), 1)
        app, kwargs = self.serve_calls[0]
        from launcher2.wsgi import application
        self.assertIs(app, application)
        self.assertEqual(kwargs["host"], "127.0.0.1")
        self.assertEqual(kwargs["port"], 18765)
        self.assertEqual(kwargs["threads"], 4)
        self.assertEqual(kwargs["ident"], "RAVE launcher")
        self.assertEqual(self.poller_calls, ["start", "stop"])
        self.assertEqual(self.indexer_calls, ["start", "stop"])
        self.assertEqual(seen["calls_so_far"], ["start"])
        self.assertTrue(self.owner_exists())
        record = DcfFile(self.folder / "launcher.lock").read()
        self.assertEqual(record["URL"], "http://127.0.0.1:18765/")
        self.assertEqual(record["Pid"], str(os.getpid()))
        self.assertTrue(record["Started"])
        # the record goes into the file that holds the lock: same inode
        self.assertEqual(seen["inode_before"], seen["inode_after"])

    def owner_exists(self):
        from django.contrib.auth import get_user_model
        return get_user_model().objects.filter(username=owner_username()).exists()

    def test_serve_trusts_forwarded_headers_from_127_0_0_1_only(self):
        self.run_command("--no-browser")
        kwargs = self.serve_calls[0][1]
        self.assertEqual(kwargs, runlauncher.serve_options("127.0.0.1", 18765, 4))
        self.assertEqual(kwargs["trusted_proxy"], "127.0.0.1")
        self.assertEqual(kwargs["trusted_proxy_headers"], "x-forwarded-for x-forwarded-proto")
        self.assertIs(kwargs["clear_untrusted_proxy_headers"], True)
        # Host a LAN address: also 127.0.0.1, where Caddy passes requests
        self.write_settings("Host: 10.0.0.5\nPort: 18765\nThreads: 4\nHTTPS: no\n")
        self.run_command("--no-browser")
        self.assertEqual(self.serve_calls[1][1]["listen"], "10.0.0.5:18765 127.0.0.1:18765")

    def test_a_port_in_use_is_found_before_the_launcher_serves(self):
        self.write_settings("Host: 127.0.0.1\nPort: 18765\n")
        err = io.StringIO()
        with (mock.patch.object(runlauncher, "own_ports", side_effect=OSError("in use")),
              self.assertRaises(SystemExit) as caught):
            call_command("runlauncher", "--no-browser", stdout=io.StringIO(), stderr=err)
        self.assertEqual(caught.exception.code, 1)
        self.assertIn("Port 18765 of 127.0.0.1 is in use", err.getvalue())
        self.assertEqual(self.serve_calls, [])
        self.assertEqual(self.poller_calls, ["start", "stop"])

    @needs_https
    def test_a_first_start_requests_a_certificate_in_a_thread(self):
        self.write_settings("Host: 127.0.0.1\nPort: 18765\nHTTPS: auto\n")
        out, _ = self.run_command("--no-browser")
        self.assertTrue(self.https_done.wait(5))
        self.assertEqual(self.https_calls, ["first start"])
        self.assertIn("HTTPS: requesting a certificate from https://cert.dipterix.org "
                      f"(HTTPS: no in {self.settings_path} prevents it)", out)
        self.assertEqual(len(self.serve_calls), 1)
        self.assertEqual(self.caddy.calls(), [])

    @needs_https
    def test_a_first_start_without_caddy_requests_nothing_and_stays_auto(self):
        self.write_settings("Host: 127.0.0.1\nPort: 18765\nHTTPS: auto\n")
        self.frontend.program = ""
        out, _ = self.run_command("--no-browser")
        self.assertFalse(self.https_done.wait(0.3))
        self.assertEqual(self.https_calls, [])
        self.assertIn("HTTPS: Caddy is not installed, so no certificate is requested; the first "
                      f"start with Caddy requests one (HTTPS: no in {self.settings_path} "
                      "prevents it)", out)
        self.assertIn("HTTPS: auto", self.settings_path.read_text())
        self.assertEqual(len(self.serve_calls), 1)

    def test_https_no_requests_nothing(self):
        # default HTTPS is no (no settings file needed)
        out, _ = self.run_command("--no-browser")
        self.assertFalse(self.https_done.wait(0.3))
        self.assert_no_https(out)
        self.write_settings("Host: 0.0.0.0\nPort: 18765\nHTTPS: no\n")
        out, _ = self.run_command("--no-browser")
        self.assertFalse(self.https_done.wait(0.3))
        self.assert_no_https(out)

    def assert_no_https(self, out):
        """The launcher says nothing of HTTPS, or only that this system has
        none; no Caddy started."""
        if https_supported():
            self.assertNotIn("HTTPS", out)
        else:
            self.assertEqual([line for line in out.splitlines() if "HTTPS" in line],
                             ["HTTPS: not available on this system; the launcher serves HTTP only"])
        self.assertEqual(self.caddy.calls(), [])

    def test_https_yes_starts_nothing_where_there_is_no_https(self):
        self.write_settings("Host: 0.0.0.0\nPort: 18765\nHTTPS: yes\n")
        with mock.patch.object(runlauncher, "https_supported", return_value=False):
            out, _ = self.run_command("--no-browser")
        self.assertIn("HTTPS: not available on this system; the launcher serves HTTP only", out)
        self.assertEqual((self.caddy.calls(), self.https_calls), ([], []))
        self.assertEqual(len(self.serve_calls), 1)

    def https_yes(self, host="0.0.0.0"):
        self.write_settings(f"Host: {host}\nPort: 18765\nHttpsPort: 18443\nHTTPS: yes\n"
                            "OpenBrowser: yes\n")
        ca = TestCA()
        self.addCleanup(ca.close)
        identity = Identity.load(self.folder / "tls")
        identity.save(Address="192.168.1.20")
        ca.make_pair(self.folder / "tls", identity.name)
        return f"https://{identity.name}:18443/"

    @needs_https
    def test_https_yes_starts_caddy_and_opens_the_https_url(self):
        https_url = self.https_yes()
        with mock.patch.object(runlauncher, "resolves_to", return_value=True) as resolves:
            out, _ = self.run_command()
        resolves.assert_called_with(https_url.split("/")[2].split(":")[0], "192.168.1.20")
        self.assertIn(f"HTTPS: {https_url}", out)
        self.assertEqual(self.browser_calls, [https_url])
        record = DcfFile(self.folder / "launcher.lock").read()
        self.assertEqual((record["URL"], record["HttpsURL"]),
                         ("http://127.0.0.1:18765/", https_url))
        self.assertEqual(len(self.caddy.calls()), 1)
        # stopped with the launcher
        self.assertFalse(self.frontend.running())
        self.assertEqual(self.https_calls, [])
        # a restart at the same HTTPS URL opens nothing
        self.browser_calls.clear()
        with mock.patch.object(runlauncher, "resolves_to", return_value=True):
            self.run_command("--restarted")
        self.assertEqual(self.browser_calls, [])

    @needs_https
    def test_https_yes_opens_http_when_the_name_does_not_resolve(self):
        self.https_yes()
        with mock.patch.object(runlauncher, "resolves_to", return_value=False):
            out, _ = self.run_command()
        self.assertEqual(self.browser_calls, ["http://127.0.0.1:18765/"])
        self.assertIn("HTTPS: https://", out)

    @needs_https
    def test_https_yes_without_caddy_serves_http_and_says_why(self):
        self.https_yes()
        self.frontend.program = ""
        out, _ = self.run_command()
        self.assertIn(f"HTTPS: {NO_CADDY}", out)
        self.assertEqual(self.browser_calls, ["http://127.0.0.1:18765/"])
        self.assertEqual(len(self.serve_calls), 1)
        self.assertNotIn("HttpsURL", DcfFile(self.folder / "launcher.lock").read())

    @needs_https
    def test_https_yes_with_a_local_host_says_why_it_waits(self):
        self.https_yes(host="127.0.0.1")
        out, _ = self.run_command("--no-browser")
        self.assertIn("HTTPS: HTTPS starts when Host lets other computers in", out)
        self.assertEqual(self.caddy.calls(), [])

    def test_runlauncher_opens_the_browser_unless_told_not_to(self):
        self.run_command()
        self.assertEqual(self.browser_calls, ["http://127.0.0.1:18765/"])
        self.browser_calls.clear()
        self.run_command("--no-browser")
        self.assertEqual(self.browser_calls, [])
        self.write_settings("Host: 127.0.0.1\nPort: 18765\nOpenBrowser: no\n")
        self.run_command()
        self.assertEqual(self.browser_calls, [])

    def test_a_restart_opens_the_browser_only_when_the_url_changed(self):
        # a first start opens it, also when the last run had the same URL
        self.run_command()
        self.assertEqual(self.browser_calls, ["http://127.0.0.1:18765/"])
        self.browser_calls.clear()
        self.run_command()
        self.assertEqual(self.browser_calls, ["http://127.0.0.1:18765/"])
        # a restart at the same URL: the page that asked reconnects by itself
        self.browser_calls.clear()
        self.run_command("--restarted")
        self.assertEqual(self.browser_calls, [])
        # Host 0.0.0.0 keeps the URL http://127.0.0.1:<port>/
        self.write_settings("Host: 0.0.0.0\nPort: 18765\nOpenBrowser: yes\n")
        self.run_command("--restarted")
        self.assertEqual(self.browser_calls, [])
        # a restart after Port changed in Settings opens the new URL
        self.write_settings("Host: 127.0.0.1\nPort: 18766\nOpenBrowser: yes\n")
        self.run_command("--restarted")
        self.assertEqual(self.browser_calls, ["http://127.0.0.1:18766/"])
        self.assertEqual(DcfFile(self.folder / "launcher.lock").read()["URL"],
                         "http://127.0.0.1:18766/")
        # no record of the last run: its URL is not known, so it opens
        (self.folder / "launcher.lock").write_text("")
        self.browser_calls.clear()
        self.run_command("--restarted")
        self.assertEqual(self.browser_calls, ["http://127.0.0.1:18766/"])
        # --no-browser and OpenBrowser no still win
        self.browser_calls.clear()
        self.write_settings("Host: 127.0.0.1\nPort: 18767\nOpenBrowser: yes\n")
        self.run_command("--restarted", "--no-browser")
        self.write_settings("Host: 127.0.0.1\nPort: 18768\nOpenBrowser: no\n")
        self.run_command("--restarted")
        self.assertEqual(self.browser_calls, [])
        self.assertEqual(len(self.serve_calls), 8)

    def test_a_second_launcher_prints_the_first_ones_url_and_exits_0(self):
        lock = self.folder / "launcher.lock"
        lock.write_text("Pid: 1\nURL: http://127.0.0.1:19999/\nStarted: now\n")
        with open(lock, "a+") as held:
            self.assertTrue(lock_file(held))
            out, _ = self.run_command("--no-browser")
            self.assertEqual(
                out.splitlines(),
                ["A launcher runs already for this account.", "URL: http://127.0.0.1:19999/"])
            self.assertEqual(self.browser_calls, [])
            self.run_command()
            self.assertEqual(self.browser_calls, ["http://127.0.0.1:19999/"])
            # the record was not emptied by the second launcher
            self.assertIn("19999", lock.read_text())
        self.assertEqual(self.serve_calls, [])
        self.assertEqual(self.poller_calls, [])
        self.assertEqual(self.indexer_calls, [])

    def test_a_port_in_use_exits_1_naming_the_settings_file(self):
        self.serve_effect = OSError(errno.EADDRINUSE, "Address already in use")
        err = io.StringIO()
        with self.assertRaises(SystemExit) as caught:
            call_command("runlauncher", "--no-browser", stdout=io.StringIO(), stderr=err)
        self.assertEqual(caught.exception.code, 1)
        self.assertIn(str(self.settings_path), err.getvalue())
        self.assertIn("Port 18765 of 127.0.0.1 is in use", err.getvalue())
        self.assertEqual(self.poller_calls, ["start", "stop"])

    def test_actions_an_earlier_launcher_left_are_marked_failed(self):
        from launcher.auth import owner_user
        user = owner_user()
        queued = Action.objects.create(user=user, kind="start", status="queued")
        running = Action.objects.create(user=user, kind="stop", status="running")
        done = Action.objects.create(user=user, kind="start", status="done", output="ok")
        self.run_command("--no-browser")
        for row in (queued, running):
            row.refresh_from_db()
            self.assertEqual(row.status, "failed")
            self.assertEqual(row.output, "The launcher stopped before this action ended.")
            self.assertIsNotNone(row.finished)
        done.refresh_from_db()
        self.assertEqual((done.status, done.output), ("done", "ok"))

    def test_a_stop_by_keyboard_interrupt_stops_the_poller(self):
        self.serve_effect = KeyboardInterrupt()
        self.run_command("--no-browser")
        self.assertEqual(self.poller_calls, ["start", "stop"])
        self.assertEqual(self.indexer_calls, ["start", "stop"])

    def test_launcher_record_written_with_owner_pid_and_not_clobbered_when_locked(self):
        record_path = self.folder / "Launcher" / "launcher.dcf"
        seen = {}
        original = runlauncher.serve

        def capture_serve(app, **kwargs):
            seen["during"] = DcfFile(record_path).read()
            return original(app, **kwargs)

        env = {"RAVE_LAUNCHER2_RECORD": str(record_path),
               "RAVE_LAUNCHER2_OWNER_PID": "4242",
               "RAVE_LAUNCHER2_BUILD": "2026.12.3"}
        with mock.patch.dict(os.environ, env), mock.patch.object(runlauncher, "serve", capture_serve):
            self.run_command("--no-browser")
        self.assertEqual(seen["during"], {
            "Pid": "4242",
            "Port": "18765",
            "URL": "http://127.0.0.1:18765/",
            "Build": "2026.12.3",
        })
        self.assertFalse(record_path.exists())

        # A second launcher that hits the lock neither overwrites nor removes it
        record_path.parent.mkdir(parents=True, exist_ok=True)
        record_path.write_text("Pid: 1111\nPort: 19999\nURL: http://127.0.0.1:19999/\n")
        lock = self.folder / "launcher.lock"
        lock.write_text("Pid: 2222\nURL: http://127.0.0.1:19999/\n")
        with open(lock, "a+") as held, mock.patch.dict(os.environ, env):
            self.assertTrue(lock_file(held))
            self.run_command("--no-browser")
        self.assertEqual(DcfFile(record_path).read()["Pid"], "1111")

    def test_launcher_url_forms(self):
        self.assertEqual(runlauncher.launcher_url("127.0.0.1", 8000), "http://127.0.0.1:8000/")
        self.assertEqual(runlauncher.launcher_url("0.0.0.0", 8000), "http://127.0.0.1:8000/")
        self.assertEqual(runlauncher.launcher_url("::", 8000), "http://127.0.0.1:8000/")
        self.assertEqual(runlauncher.launcher_url("::1", 8000), "http://[::1]:8000/")
        self.assertEqual(runlauncher.launcher_url("192.168.1.5", 8000), "http://127.0.0.1:8000/")
