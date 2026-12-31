"""The helpers that differ between systems (launcher/system.py). Each test
runs on every system; what one system does alone is behind ON_WINDOWS,
needs_mac or needs_windows (needs_mac: macOS and Linux). What Linux does is
also tested on the others, with _linux() made true (as_linux())."""
import contextlib
import os
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

import psutil

from launcher import system
from launcher.dcf import default_data_dir, free_port
from launcher.management.commands.runlauncher import serve_options
from launcher.tests.fakes import link_folder

ON_WINDOWS = os.name == "nt"
ON_LINUX = sys.platform.startswith("linux")
needs_mac = unittest.skipIf(ON_WINDOWS, "not on Windows")
needs_windows = unittest.skipUnless(ON_WINDOWS, "only on Windows")

# A program that says "ready", then waits as the launcher's server does, a
# short while at a time; asked to stop, it says "stopped" and ends with
# status 5. It says "ready" inside the try: a test asks it to stop as soon
# as it reads that line, which can be before print() has returned.
WAITS = """
import sys, time
sys.path.insert(0, sys.argv[1])
from launcher.system import catch_stop
restore = catch_stop()
try:
    print("ready", flush=True)
    for _ in range(200):
        time.sleep(0.1)
except KeyboardInterrupt:
    restore()
    print("stopped", flush=True)
    sys.exit(5)
"""
LAUNCHER2_DIR = str(Path(__file__).resolve().parents[2])


@contextlib.contextmanager
def as_linux():
    """The helpers of system.py as on Linux, on any system."""
    with mock.patch.object(system, "_windows", return_value=False), \
            mock.patch.object(system, "_linux", return_value=True):
        yield


def wait_until(check, within=10.0):
    """Whether `check()` is true within so many seconds."""
    end = time.monotonic() + within
    while not check():
        if time.monotonic() > end:
            return False
        time.sleep(0.05)
    return True


class SystemHelperTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    @needs_mac
    def test_owner_username_is_the_account_that_owns_what_the_launcher_makes(self):
        import pwd
        made = self.tmp / "made"
        made.write_text("x", encoding="utf-8")
        self.assertEqual(system.owner_username(), pwd.getpwuid(made.stat().st_uid).pw_name)

    @needs_windows
    def test_owner_username_is_the_account_of_this_process(self):
        self.assertEqual(system.owner_username(), psutil.Process().username().split("\\")[-1])

    def test_lock_file_takes_the_lock_once_until_the_file_is_closed(self):
        path = self.tmp / "launcher.lock"
        first = open(path, "a+", encoding="utf-8")
        second = open(path, "a+", encoding="utf-8")
        try:
            self.assertTrue(system.lock_file(first))
            self.assertFalse(system.lock_file(second))
            # the launcher that holds the lock writes its record, and others read it
            first.write("URL: http://127.0.0.1:1/\n")
            first.flush()
            self.assertEqual(path.read_text(encoding="utf-8"), "URL: http://127.0.0.1:1/\n")
            first.close()
            self.assertTrue(system.lock_file(second))
        finally:
            first.close()
            second.close()

    def test_catch_stop_turns_the_signal_into_keyboardinterrupt_until_restored(self):
        asked = signal.SIGBREAK if ON_WINDOWS else signal.SIGTERM
        before = signal.getsignal(asked)
        restore = system.catch_stop()
        try:
            with self.assertRaises(KeyboardInterrupt):
                signal.raise_signal(asked)
        finally:
            restore()
        self.assertIs(signal.getsignal(asked), before)

    def test_catch_stop_changes_nothing_off_the_main_thread(self):
        asked = signal.SIGBREAK if ON_WINDOWS else signal.SIGTERM
        before = signal.getsignal(asked)
        found = []
        worker = threading.Thread(target=lambda: found.append(system.catch_stop()))
        worker.start()
        worker.join()
        self.assertEqual(found, [None])
        self.assertIs(signal.getsignal(asked), before)

    def waiting(self, **environ):
        """WAITS, started with its standard input open."""
        child = subprocess.Popen([sys.executable, "-B", "-c", WAITS, LAUNCHER2_DIR],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                                 env={**os.environ, **environ})
        self.addCleanup(child.stdout.close)
        self.addCleanup(child.kill)
        self.assertEqual(child.stdout.readline(), "ready\n")
        return child

    @needs_windows
    def test_the_end_of_standard_input_stops_the_launcher_when_asked(self):
        child = self.waiting(**{system.STOP_VARIABLE: "yes"})
        child.stdin.close()
        self.assertEqual((child.wait(10), child.stdout.read()), (5, "stopped\n"))

    @needs_windows
    def test_the_end_of_standard_input_stops_nothing_unless_asked(self):
        child = self.waiting(**{system.STOP_VARIABLE: ""})
        child.stdin.close()
        with self.assertRaises(subprocess.TimeoutExpired):
            child.wait(1)

    @needs_mac
    def test_sigterm_stops_the_launcher(self):
        child = self.waiting()
        child.stdin.close()
        child.terminate()
        self.assertEqual((child.wait(10), child.stdout.read()), (5, "stopped\n"))

    @needs_mac
    def test_local_time_zone_takes_rs_zone_then_the_link_then_utc(self):
        link = self.tmp / "localtime"
        link.symlink_to(self.tmp / "zoneinfo" / "Europe" / "Paris")
        plain = self.tmp / "plain"
        plain.write_text("", encoding="utf-8")
        variable = system.TIME_ZONE_VARIABLE
        self.assertEqual(system.local_time_zone({variable: "Asia/Tokyo"}, str(link)), "Asia/Tokyo")
        self.assertEqual(system.local_time_zone({variable: "Not/AZone"}, str(link)), "Europe/Paris")
        self.assertEqual(system.local_time_zone({}, str(link)), "Europe/Paris")
        self.assertEqual(system.local_time_zone({}, str(plain)), "UTC")

    @needs_windows
    def test_local_time_zone_takes_rs_zone_then_utc(self):
        variable = system.TIME_ZONE_VARIABLE
        self.assertEqual(system.local_time_zone({variable: "Asia/Tokyo"}), "Asia/Tokyo")
        self.assertEqual(system.local_time_zone({variable: "Not/AZone"}), "UTC")
        self.assertEqual(system.local_time_zone({}), "UTC")

    def test_https_is_off_on_windows_and_linux_and_loaded_packages_on_windows(self):
        self.assertEqual((system.https_supported("posix", "darwin"),
                          system.https_supported("nt", "win32"),
                          system.https_supported("posix", "linux")), (True, False, False))
        self.assertIs(system.https_supported(), not (ON_WINDOWS or ON_LINUX))
        self.assertEqual((system.can_replace_loaded_packages("posix"),
                          system.can_replace_loaded_packages("nt")), (True, False))
        self.assertEqual((system._linux("linux"), system._linux("darwin"),
                          system._linux("win32")), (True, False, False))

    def test_python_packages_come_from_pypi_alone_on_linux(self):
        self.assertEqual(system.python_sources("linux"), ("pip",))
        self.assertEqual(system.python_sources("darwin"), ("conda", "pip"))
        self.assertEqual(system.python_sources("win32"), ("conda", "pip"))

    def test_own_ports_refuses_a_port_in_use_and_gives_waitress_what_it_takes(self):
        from waitress.server import create_server

        def answer(environ, start_response):
            start_response("200 OK", [("Content-Length", "0")])
            return [b""]

        port = free_port()
        options = serve_options("127.0.0.1", port, 2)
        first = create_server(answer, **system.own_ports(options))
        try:
            with self.assertRaises(OSError):
                create_server(answer, **system.own_ports(options))
            with socket.create_connection(("127.0.0.1", port), timeout=5):
                pass
        finally:
            first.close()
        # free again
        create_server(answer, **system.own_ports(options)).close()

    @needs_windows
    def test_own_ports_keeps_other_programs_off_the_launchers_port(self):
        # Host 0.0.0.0: a program on 127.0.0.1 with the same port would get
        # what the browser asks for
        port = free_port("0.0.0.0")
        taken = system.own_ports(serve_options("0.0.0.0", port, 2))["sockets"]
        self.addCleanup(lambda: [one.close() for one in taken])
        with socket.socket() as other:
            other.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            with self.assertRaises(OSError):
                other.bind(("127.0.0.1", port))

    def test_own_ports_leaves_no_port_taken_when_one_is_in_use(self):
        with socket.socket() as other:
            other.bind(("127.0.0.1", 0))
            other.listen()
            taken, free = other.getsockname()[1], free_port()
            if ON_WINDOWS:
                with self.assertRaises(OSError):
                    system.own_ports({"listen": f"127.0.0.1:{free} 127.0.0.1:{taken}"})
            with socket.socket() as again:
                again.bind(("127.0.0.1", free))

    @needs_mac
    def test_openssl_program_runs(self):
        done = subprocess.run([system.openssl_program(), "version"], capture_output=True,
                              text=True, timeout=30)
        self.assertEqual(done.returncode, 0)

    def test_the_token_format_needs_only_what_the_system_has(self):
        self.assertEqual((system.token_format(), bool(system.openssl_program())),
                         ("v2", False) if ON_WINDOWS else ("v1", True))

    @needs_mac
    def test_open_folder_starts_open_without_waiting(self):
        with mock.patch.object(system, "_linux", return_value=False), \
                mock.patch("launcher.system.subprocess.Popen") as popen:
            self.assertIsNone(system.open_folder(self.tmp))
        self.assertEqual(popen.call_args.args[0], ["/usr/bin/open", str(self.tmp)])
        popen.return_value.wait.assert_not_called()

    def linux_open_folder(self, variables, program="/usr/bin/xdg-open"):
        """open_folder(self.tmp) as on Linux, with only these of the display
        variables set and xdg-open at `program` (None: there is none): what
        it gave, and the mock of Popen."""
        environ = {name: value for name, value in os.environ.items()
                   if name not in system.DISPLAY_VARIABLES}
        with as_linux(), mock.patch.dict(os.environ, {**environ, **variables}, clear=True), \
                mock.patch("launcher.system.shutil.which", return_value=program) as which, \
                mock.patch("launcher.system.subprocess.Popen") as popen:
            given = system.open_folder(self.tmp)
        which.assert_called_once_with("xdg-open")
        return given, popen

    def test_open_folder_on_linux_needs_a_desktop_and_xdg_open(self):
        for variables in ({"DISPLAY": ":0"}, {"WAYLAND_DISPLAY": "wayland-0"}):
            with self.subTest(variables=variables):
                given, popen = self.linux_open_folder(variables)
                self.assertIsNone(given)
                self.assertEqual(popen.call_args.args[0], ["/usr/bin/xdg-open", str(self.tmp)])
                popen.return_value.wait.assert_not_called()
        # a server, the launcher's service, or no xdg-open: the path, for the
        # page to show
        for variables, program in (({}, "/usr/bin/xdg-open"),
                                   ({"DISPLAY": " ", "WAYLAND_DISPLAY": ""}, "/usr/bin/xdg-open"),
                                   ({"DISPLAY": ":0"}, None)):
            with self.subTest(variables=variables, program=program):
                given, popen = self.linux_open_folder(variables, program)
                self.assertEqual(given, str(self.tmp))
                popen.assert_not_called()

    @needs_windows
    def test_open_folder_shows_a_folder_and_never_starts_a_program(self):
        with mock.patch("launcher.system.os.startfile") as start:
            system.open_folder("C:/a folder/b")
        start.assert_called_once_with("C:\\a folder\\b", "explore")

    def test_run_with_time_limit_gives_the_ended_process_or_stops_at_the_limit(self):
        done = system.run_with_time_limit([sys.executable, "-c", "print(1)"], 30,
                                          capture_output=True, text=True)
        self.assertEqual((done.returncode, done.stdout), (0, "1\n"))
        done = system.run_with_time_limit(
            [sys.executable, "-c", "import sys; print(2, file=sys.stderr); sys.exit(3)"],
            capture_output=True, text=True)
        self.assertEqual((done.returncode, done.stdout, done.stderr), (3, "", "2\n"))
        with self.assertRaises(subprocess.TimeoutExpired):
            system.run_with_time_limit([sys.executable, "-c", "import time; time.sleep(30)"],
                                       0.5, capture_output=True)

    @needs_windows
    def test_run_with_time_limit_stops_what_the_program_started_too(self):
        # as rave.exe, whose Python starts R
        code = ("import subprocess, sys, time; "
                "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)']); "
                "print(child.pid, flush=True); time.sleep(30)")
        with self.assertRaises(subprocess.TimeoutExpired) as caught:
            system.run_with_time_limit([sys.executable, "-c", code], 2, capture_output=True,
                                       text=True)
        under = int(caught.exception.stdout)
        self.assertTrue(wait_until(lambda: not psutil.pid_exists(under)))

    @needs_windows
    def test_what_rave_starts_outlives_the_launcher(self):
        # the launcher in a job object, as `rave launcher` runs it: what it
        # starts through run_with_time_limit() is not in it
        code = ("import sys; sys.path.insert(0, sys.argv[1]); "
                "from launcher.system import run_with_time_limit as run; "
                "print(run([sys.executable, '-c', sys.argv[2]], capture_output=True, "
                "text=True).stdout)")
        in_a_job = ("import ctypes; found = ctypes.c_int(); "
                    "kernel = ctypes.windll.kernel32; "
                    "kernel.IsProcessInJob(ctypes.c_void_p(-1), None, ctypes.byref(found)); "
                    "print(found.value)")
        with self.job_object() as job:
            child = subprocess.Popen([sys.executable, "-c", code, LAUNCHER2_DIR, in_a_job],
                                     stdout=subprocess.PIPE, text=True,
                                     creationflags=0x00000004)  # CREATE_SUSPENDED
            job(child)
            out, _ = child.communicate(timeout=30)
        self.assertEqual(out.split(), [str(self.already_in_a_job())])

    def already_in_a_job(self) -> int:
        """1 when the tests themselves run in a job object that lets nothing
        out, else 0."""
        code = ("import ctypes; found = ctypes.c_int(); "
                "ctypes.windll.kernel32.IsProcessInJob(ctypes.c_void_p(-1), None, "
                "ctypes.byref(found)); print(found.value)")
        try:
            done = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True,
                                  creationflags=subprocess.CREATE_BREAKAWAY_FROM_JOB)
        except PermissionError:
            return 1
        return int(done.stdout)

    def job_object(self):
        """A job object as the front makes it (kill on close, breakaway
        allowed): gives the function that puts a suspended process in it and
        lets it run."""
        import contextlib
        import ctypes
        from ctypes import wintypes

        class Basic(ctypes.Structure):
            _fields_ = [("times", ctypes.c_int64 * 2), ("LimitFlags", wintypes.DWORD),
                        ("sizes", ctypes.c_size_t * 2), ("ActiveProcessLimit", wintypes.DWORD),
                        ("Affinity", ctypes.c_size_t), ("PriorityClass", wintypes.DWORD),
                        ("SchedulingClass", wintypes.DWORD)]

        class Extended(ctypes.Structure):
            _fields_ = [("Basic", Basic), ("IoInfo", ctypes.c_uint64 * 6),
                        ("memory", ctypes.c_size_t * 4)]

        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.CreateJobObjectW.restype = wintypes.HANDLE
        kernel.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                                   wintypes.DWORD]
        kernel.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]

        @contextlib.contextmanager
        def made():
            handle = kernel.CreateJobObjectW(None, None)
            limits = Extended()
            limits.Basic.LimitFlags = 0x2000 | 0x0800  # KILL_ON_JOB_CLOSE | BREAKAWAY_OK
            self.assertTrue(kernel.SetInformationJobObject(handle, 9, ctypes.byref(limits),
                                                           ctypes.sizeof(limits)))

            def put(child):
                self.assertTrue(kernel.AssignProcessToJobObject(handle, int(child._handle)))
                ctypes.WinDLL("ntdll").NtResumeProcess(wintypes.HANDLE(int(child._handle)))

            try:
                yield put
            finally:
                kernel.CloseHandle(handle)
        return made()

    def test_uninstall_hint_fits_the_system(self):
        known = system.uninstall_hint("/A b/uninstall.sh")
        unknown = system.uninstall_hint("")
        if ON_WINDOWS:
            self.assertEqual((known["command"], unknown["command"]), ("", ""))
            self.assertIn("Installed apps", known["how"])
        elif ON_LINUX:
            self.assertEqual((known["command"], unknown["command"]),
                             (system.LINUX_UNINSTALL, system.LINUX_UNINSTALL))
        else:
            self.assertEqual(known["command"], "sudo '/A b/uninstall.sh'")
            self.assertEqual(unknown["command"], system.UNINSTALL_EXAMPLE)
            self.assertIn("Terminal", known["how"])
        self.assertIn("profiles", known["keeps"])

    def test_uninstall_hint_on_linux_names_the_package(self):
        with as_linux():
            known = system.uninstall_hint("/A b/uninstall.sh")
            unknown = system.uninstall_hint("")
        self.assertEqual((known["command"], unknown["command"]),
                         ("sudo apt remove rave", "sudo apt remove rave"))
        self.assertIn("profiles", known["keeps"])

    def test_the_launchers_data_folder_is_in_the_support_folder(self):
        self.assertEqual(default_data_dir(), system.support_dir() / "launcher2")

    def test_the_support_folder_on_linux_is_rs_whatever_xdg_says(self):
        # R's rave_paths()$support: ~/.local/share/RAVE
        with as_linux(), mock.patch.dict(os.environ, {"XDG_DATA_HOME": str(self.tmp)}):
            self.assertEqual(system.support_dir(), Path.home() / ".local" / "share" / "RAVE")
            self.assertEqual(default_data_dir(),
                             Path.home() / ".local" / "share" / "RAVE" / "launcher2")

    @needs_windows
    def test_the_support_folder_is_local_and_never_in_documents(self):
        with mock.patch.dict(os.environ, {"LOCALAPPDATA": "C:\\Users\\x\\AppData\\Local"}):
            self.assertEqual(system.support_dir(), Path("C:/Users/x/AppData/Local/RAVE"))
        with mock.patch.dict(os.environ, {"LOCALAPPDATA": " "}):
            self.assertEqual(system.support_dir(), Path.home() / "AppData" / "Local" / "RAVE")

    def test_replace_file_puts_a_file_or_folder_in_place(self):
        target = self.tmp / "record.dcf"
        target.write_text("old\n", encoding="utf-8")
        temp = self.tmp / ".record.dcf.tmp"
        temp.write_text("new\n", encoding="utf-8")
        system.replace_file(temp, target)
        self.assertEqual((target.read_text(encoding="utf-8"), temp.exists()), ("new\n", False))
        folder = self.tmp / ".tmp-copy"
        folder.mkdir()
        (folder / "a.txt").write_text("a", encoding="utf-8")
        system.replace_file(folder, self.tmp / "copy")
        self.assertEqual((self.tmp / "copy" / "a.txt").read_text(encoding="utf-8"), "a")

    @needs_windows
    def test_replace_file_waits_for_a_program_that_reads_the_file(self):
        target = self.tmp / "record.dcf"
        target.write_text("old\n", encoding="utf-8")
        temp = self.tmp / ".record.dcf.tmp"
        temp.write_text("new\n", encoding="utf-8")
        reader = open(target, encoding="utf-8")
        with self.assertRaises(PermissionError):
            os.replace(temp, target)
        threading.Timer(0.4, reader.close).start()
        system.replace_file(temp, target)
        self.assertEqual(target.read_text(encoding="utf-8"), "new\n")
        # one that never closes it: an error, and both files stay
        temp.write_text("newer\n", encoding="utf-8")
        with (open(target, encoding="utf-8"), mock.patch.object(system, "REPLACE_WITHIN", 0.2),
              self.assertRaises(PermissionError)):
            system.replace_file(temp, target)
        self.assertEqual((target.read_text(encoding="utf-8"), temp.read_text(encoding="utf-8")),
                         ("new\n", "newer\n"))

    def test_is_link_knows_a_linked_folder(self):
        folder, link = self.tmp / "folder", self.tmp / "link"
        folder.mkdir()
        (folder / "a.txt").write_text("a", encoding="utf-8")
        link_folder(folder, link)
        self.assertEqual((link / "a.txt").read_text(encoding="utf-8"), "a")
        self.assertEqual([system.is_link(path) for path in
                          (link, folder, folder / "a.txt", self.tmp / "missing")],
                         [True, False, False, False])
