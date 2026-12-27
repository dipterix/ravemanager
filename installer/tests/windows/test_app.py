"""RAVE-launcher.exe (installer/windows/app), made by stage app of the build. A small web server runs in place
of `rave`, the windows are on a desktop that nobody sees, or for an administrator on the account's own
(installer/windows/desktop.py), and the addresses for the web browser go into a file (/define:TRIAL)."""

import contextlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
from pathlib import Path
from unittest import mock

from fixtures import (CHECKOUT, INSTALLER, WEBVIEW2, WRAPPER, ScratchTestCase, account_variables, end_program, needs_window,
                      postinstall, small_python, stand_in_build, write)
from desktop import Desktop, try_window
from helpers import answer, compile_window, pin, read_state, signer, step

SOURCE = (INSTALLER / "app" / "RAVE-launcher.cs").read_text(encoding="utf-8")
# What runs in place of `rave`. `launcher` serves a page, which runs the JavaScript in the variable PAGE_CODE; its
# page /end/<status> ends it so. `session stop` ends the process SESSION.
RAVE = r'''
import http.server, os, sys, threading

print("rave", *sys.argv[1:], flush=True)
if sys.argv[1] == "session":
    os.kill(int(os.environ["SESSION"]), 9)
if sys.argv[1] != "launcher" or "FAILS" in os.environ:
    sys.exit(4)
if "RUNS_ALREADY" in os.environ:
    sys.exit(print("A launcher runs already for this account.\nURL:", os.environ["RUNS_ALREADY"]))

class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        code = os.environ.get("PAGE_CODE", "")
        self.wfile.write(f"<title>Launcher</title><script>onload = () => {{ {code} }}</script>".encode())
        if self.path.startswith("/end/"):
            self.server.status = int(self.path[5:])
            threading.Thread(target=self.server.shutdown).start()

    def log_message(self, *words):
        pass

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
server.status = 0
print(f"URL: http://127.0.0.1:{server.server_port}/", flush=True)
try:
    server.serve_forever(0.1)
except KeyboardInterrupt:
    print("Ctrl+C", flush=True)
sys.exit(server.status)
'''


class ContractTests(unittest.TestCase):
    """What the program knows of the rest of RAVE."""

    def test_it_knows_the_lines_the_marks_and_the_status_of_the_others(self):
        def text(*file):
            return CHECKOUT.joinpath(*file).read_text(encoding="utf-8")

        launcher = text("inst", "launcher2", "launcher", "management", "commands", "runlauncher.py")
        for line in ("A launcher runs already", "URL: "):
            self.assertIn(f'line.StartsWith("{line}")', SOURCE)
            self.assertRegex(launcher, rf'self\._say\(f?"{line}')
        for mark, file in (("rave-pkg-start:", "sessions.py"), ("rave-pkg-change:", "installation.py")):
            self.assertIn(f'CountPrograms("{mark}")', SOURCE)
            self.assertIn(f"# {mark}", text("installer", "cli", "rave_cli", file))
        for option in ("--no-browser", "--exit-on-restart"):
            self.assertIn(f'"{option}"', text("installer", "cli", "rave_cli", "sessions.py"))
            self.assertRegex(SOURCE, f'"launcher [a-z -]*{option}')
        self.assertIn("Ended.Result == 75", SOURCE)
        self.assertIn("request_exit(75)", text("inst", "launcher2", "launcher", "views.py"))
        self.assertIn('"session stop --all"', SOURCE)


@needs_window
class WindowTests(ScratchTestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = Path(tempfile.mkdtemp(prefix="rt-")).resolve()
        cls.addClassCleanup(postinstall.remove_tree, cls.folder)
        cls.made = stand_in_build(cls.folder / "b")
        environment = cls.made.clean_environment("app", str(cls.folder))
        with mock.patch.dict(os.environ, environment):
            cls.build = step()
        shutil.copy2(WEBVIEW2, cls.build.downloads / f"microsoft.web.webview2.{cls.build.pins['WebView2Version']}.nupkg")
        cls.stage = subprocess.run([sys.executable, "-I", "-B", "-X", "utf8", INSTALLER / "steps" / "app.py"], env=environment,
                                   cwd=cls.folder, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, encoding="utf-8")
        if cls.stage.returncode:
            raise AssertionError(cls.stage.stdout)
        # The same program, but for the web browser
        cls.program = cls.folder / "trial"
        shutil.copytree(cls.build.roots / "app", cls.program)
        compile_window(cls.build, cls.program, "/define:TRIAL")
        cls.python = small_python(cls.folder / "python")

    def setUp(self):
        super().setUp()
        self.root = self.scratch / "Programs dir" / "RAVE"
        shutil.copytree(self.program, self.root)
        (self.root / "bin").mkdir()
        shutil.copy2(WRAPPER, self.root / "bin" / "rave.exe")
        write(self.root / "bin" / "rave-script.py", f"#!{self.python}\n{RAVE}")
        self.variables = account_variables(self.home)
        self.desktop = Desktop()
        self.addCleanup(self.desktop.__exit__)

    def remove_scratch(self):
        """The web view's own programs, which have files in this folder open, have a low priority: on a busy computer
        they can take minutes to end. The folder stays in %TEMP% then."""
        with contextlib.suppress(OSError):
            super().remove_scratch()

    def start(self, page=True, **variables):
        """Starts the program, and waits until it shows the launcher's page."""
        window = self.desktop.start(self.root / "RAVE-launcher.exe", {**self.variables, **variables})
        if page:
            self.assertTrue(window.wait(window.page), (window.said(), window.texts()))
        return window

    def assertAsks(self, window, question, answer):
        """The window asks a question; gives an answer."""
        self.assertTrue(window.wait(lambda: window.shows(question)), (question, window.said(), window.texts()))
        window.press(answer)
        self.assertTrue(window.wait(lambda: not window.shows(question) or window.status() is not None), question)

    def assertEnds(self, window):
        self.assertEqual(window.status(60), 0, (window.said(), window.texts()))

    def end_launcher(self, window, status):
        """The page that the window shows ends the launcher, with this exit status."""
        urllib.request.build_opener(urllib.request.ProxyHandler({})).open(f"{window.page()}end/{status}").close()

    def program_of(self, root, mark):
        """A program with a mark on its command line, as R has one that runs for the RAVE in `root`."""
        code = f'import time; time.sleep(300) # "{root.as_posix()}/current/library" {mark}2026.12.0'
        program = subprocess.Popen([self.python, "-c", code], creationflags=subprocess.CREATE_NO_WINDOW)
        self.addCleanup(program.wait)
        self.addCleanup(program.kill)
        return program

    def test_the_stage_makes_a_signed_web_view_and_a_program_with_the_builds_version(self):
        app = self.build.roots / "app"
        self.assertEqual({path.name for path in app.rglob("*") if path.is_file()}, {
            "RAVE-launcher.exe", "RAVE-launcher.exe.config", "Microsoft.Web.WebView2.Core.dll", "LICENSE.txt",
            "Microsoft.Web.WebView2.WinForms.dll", "WebView2Loader.dll"})
        self.assertEqual(signer(app / "ExternBin" / "webview2" / "WebView2Loader.dll"), "Microsoft Corporation")
        self.assertEqual(read_state(self.build.dir)["WebView2Version"], pin(self.build, "WebView2Version"))
        self.assertIn("2026.12.0".encode("utf-16-le"), (app / "RAVE-launcher.exe").read_bytes())

    def test_it_shows_the_launcher_and_ends_it_when_it_is_closed(self):
        window = self.start(page=False)
        self.assertTrue(window.wait(lambda: window.shows("Starting RAVE")), window.texts())
        self.assertTrue(window.wait(window.page), window.said())
        self.assertFalse(window.shows("Starting RAVE"))
        self.assertIn("rave launcher --no-browser --exit-on-restart\n", window.said())
        # A second start shows the window that there is
        self.assertEqual(self.start(page=False).status(20), 0)
        self.assertEqual((window.said().count("rave launcher"), window.status()), (1, None))
        lock = self.home / "AppData" / "Local" / "RAVE" / "UserPreferences" / "RAVE-launcher" / "EBWebView" / "lockfile"
        self.assertTrue(lock.exists())  # as long as the web view runs
        page, closed = window.page(), time.monotonic()
        window.close()
        self.assertEnds(window)
        # It ends after the web view, unless that takes longer than it waits
        waits = int(re.search(r"WhenAny\(webEnded, Task\.Delay\((\d+)\)\)", SOURCE)[1]) / 1000
        self.assertTrue(time.monotonic() - closed > waits or not lock.exists())
        self.assertIn("\nCtrl+C\n", window.said())
        self.assertEqual(answer(page), 0)
        self.assertEqual(try_window(self.root / "RAVE-launcher.exe", self.variables)[0], "")

    def test_it_can_be_closed_before_the_page_is_there_and_opened_again_at_once(self):
        window = self.start(page=False)
        self.assertTrue(window.wait(lambda: window.shows("Starting RAVE")), window.texts())
        window.close()
        self.assertTrue(window.wait(lambda: not window.texts()), window.texts())
        again = self.start()
        self.assertEnds(window)
        again.close()
        self.assertEnds(again)

    def test_it_asks_what_to_do_with_the_sessions_of_this_rave(self):
        one, two = (self.program_of(self.root, "rave-pkg-start:") for _ in range(2))
        self.program_of(self.scratch / "Programs dir" / "RAVEN", "rave-pkg-start:")
        window = self.start()
        window.close()
        self.assertAsks(window, "2 RAVE sessions are running.", "Cancel")
        self.assertEqual(answer(window.page()), 200)
        window.close()
        self.assertAsks(window, "2 RAVE sessions are running.", "Keep the sessions running")
        self.assertEnds(window)
        self.assertEqual((one.poll(), two.poll()), (None, None))

        window = self.start(SESSION=str(one.pid))
        window.close()
        self.assertAsks(window, "2 RAVE sessions are running.", "Shut down RAVE")
        self.assertAsks(window, "A RAVE session could not be stopped.", "OK")
        self.assertEnds(window)
        self.assertIn("rave session stop --all\n", window.said())
        self.assertEqual((one.wait(5) is None, two.poll()), (False, None))

    def test_it_waits_for_an_update_of_rave(self):
        update = self.program_of(self.root, "rave-pkg-change:")
        window = self.start()
        window.close()
        self.assertTrue(window.wait(lambda: window.shows("Waiting for an install or update of RAVE to finish.")))
        self.assertEqual((window.status(3), answer(window.page())), (None, 200))
        update.kill()
        self.assertEnds(window)

    def test_a_launcher_that_ends_is_started_again_or_the_window_says_why(self):
        window = self.start()
        first = window.page()
        self.end_launcher(window, 75)
        self.assertTrue(window.wait(lambda: window.page() != first), window.said())
        self.end_launcher(window, 3)
        self.assertTrue(window.wait(lambda: window.shows("The RAVE launcher ended (exit status 3).")), window.texts())
        self.assertTrue(window.shows(f"URL: {window.page()}"), window.texts())  # the end of the log
        second = window.page()
        self.assertAsks(window, "The RAVE launcher does not run", "Try Again")
        self.assertTrue(window.wait(lambda: window.page() != second), window.said())
        self.end_launcher(window, 3)
        self.assertAsks(window, "The RAVE launcher does not run", "Quit")
        self.assertEnds(window)

        window = self.start(page=False, FAILS="1")
        self.assertAsks(window, "stopped before its page was ready (exit status 4)", "Quit")
        self.assertEnds(window)

    def test_a_launcher_that_runs_already_is_shown_and_goes_on(self):
        # Its output goes to a file, which the test reads without waiting on the program
        said = self.scratch / "said.txt"
        with open(said, "w") as output:
            other = subprocess.Popen([self.root / "bin" / "rave.exe", "launcher"], stdout=output, env=self.variables,
                                     creationflags=subprocess.CREATE_NO_WINDOW)
        self.addCleanup(end_program, other)
        # Its first two lines: the command, and the address of its page
        until = time.monotonic() + 60
        while said.read_text().count("\n") < 2 and other.poll() is None and time.monotonic() < until:
            time.sleep(0.1)
        lines = said.read_text().splitlines()
        self.assertGreaterEqual(len(lines), 2, lines)
        page = lines[1].split()[1]
        window = self.start(RUNS_ALREADY=page)
        self.assertEqual(window.page(), page)
        window.close()
        self.assertEnds(window)
        self.assertEqual(answer(page), 200)

    def test_other_addresses_open_in_the_web_browser(self):
        window = self.start(PAGE_CODE="window.open('http://localhost:9/session'); window.open('ms-settings:about'); "
                                      "location.href = 'http://localhost:9/other'")
        opened = self.root / "opened.txt"
        wanted = ["http://localhost:9/other", "http://localhost:9/session"]
        self.assertTrue(window.wait(lambda: opened.exists() and sorted(opened.read_text().split()) == wanted), window.said())
        self.assertRegex(window.page(), r"\Ahttp://127\.0\.0\.1:\d+/\Z")
        window.close()
        self.assertEnds(window)
        self.assertEqual(sorted(opened.read_text().split()), wanted)

    def test_without_the_web_view_the_launcher_opens_in_the_web_browser(self):
        # Without WebView2's loader no web view can be made, for any account. The variable that names another folder
        # for WebView2 (WEBVIEW2_BROWSER_EXECUTABLE_FOLDER) would not do: a program of an administrator ignores it.
        (self.root / "ExternBin" / "webview2" / "WebView2Loader.dll").unlink()
        window = self.start(page=False)
        self.assertTrue(window.wait(lambda: window.shows("RAVE is open in your web browser")), window.said())
        page = (self.root / "opened.txt").read_text().strip()
        self.assertEqual(answer(page), 200)
        window.close()
        self.assertEnds(window)
        self.assertEqual(answer(page), 0)

    def test_windows_ends_the_launcher_when_the_program_is_killed(self):
        window = self.start()
        page = window.page()
        window.kill()
        until = time.monotonic() + 10
        while answer(page) and time.monotonic() < until:
            time.sleep(0.2)
        self.assertEqual(answer(page), 0)


if __name__ == "__main__":
    sys.exit(unittest.main())
