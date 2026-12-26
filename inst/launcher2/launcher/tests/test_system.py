"""The helpers that differ between systems (launcher/system.py): their macOS
side, and that each Windows side not written yet says so."""
import pwd
import signal
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from launcher import system
from launcher.dcf import default_data_dir


class SystemHelperTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_owner_username_is_the_account_that_owns_what_the_launcher_makes(self):
        made = self.tmp / "made"
        made.write_text("x", encoding="utf-8")
        self.assertEqual(system.owner_username(), pwd.getpwuid(made.stat().st_uid).pw_name)

    def test_lock_file_takes_the_lock_once_until_the_file_is_closed(self):
        path = self.tmp / "launcher.lock"
        first = open(path, "a+", encoding="utf-8")
        second = open(path, "a+", encoding="utf-8")
        try:
            self.assertTrue(system.lock_file(first))
            self.assertFalse(system.lock_file(second))
            first.close()
            self.assertTrue(system.lock_file(second))
        finally:
            first.close()
            second.close()

    def test_catch_stop_turns_sigterm_into_keyboardinterrupt_until_restored(self):
        before = signal.getsignal(signal.SIGTERM)
        restore = system.catch_stop()
        try:
            with self.assertRaises(KeyboardInterrupt):
                signal.raise_signal(signal.SIGTERM)
        finally:
            restore()
        self.assertIs(signal.getsignal(signal.SIGTERM), before)

    def test_catch_stop_changes_nothing_off_the_main_thread(self):
        before = signal.getsignal(signal.SIGTERM)
        found = []
        worker = threading.Thread(target=lambda: found.append(system.catch_stop()))
        worker.start()
        worker.join()
        self.assertEqual(found, [None])
        self.assertIs(signal.getsignal(signal.SIGTERM), before)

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

    def test_https_and_loaded_packages_are_off_on_windows_only(self):
        self.assertEqual((system.https_supported("posix"), system.https_supported("nt")),
                         (True, False))
        self.assertEqual((system.can_replace_loaded_packages("posix"),
                          system.can_replace_loaded_packages("nt")), (True, False))

    def test_openssl_program_runs(self):
        done = subprocess.run([system.openssl_program(), "version"], capture_output=True,
                              text=True, timeout=30)
        self.assertEqual(done.returncode, 0)

    def test_open_folder_starts_open_without_waiting(self):
        with mock.patch("launcher.system.subprocess.Popen") as popen:
            system.open_folder(self.tmp)
        self.assertEqual(popen.call_args.args[0], ["/usr/bin/open", str(self.tmp)])
        popen.return_value.wait.assert_not_called()

    def test_run_with_time_limit_gives_the_ended_process_or_stops_at_the_limit(self):
        done = system.run_with_time_limit([sys.executable, "-c", "print(1)"], 30,
                                          capture_output=True, text=True)
        self.assertEqual((done.returncode, done.stdout), (0, "1\n"))
        with self.assertRaises(subprocess.TimeoutExpired):
            system.run_with_time_limit([sys.executable, "-c", "import time; time.sleep(30)"],
                                       0.5, capture_output=True)

    def test_uninstall_hint_quotes_the_script(self):
        self.assertEqual(system.uninstall_hint("/A b/uninstall.sh"), "sudo '/A b/uninstall.sh'")
        self.assertEqual(system.uninstall_hint(""), system.UNINSTALL_EXAMPLE)

    def test_the_launchers_data_folder_is_in_the_support_folder(self):
        self.assertEqual(default_data_dir(), system.support_dir() / "launcher2")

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

    def test_each_windows_side_not_written_yet_says_so(self):
        stream = open(self.tmp / "lock", "a+", encoding="utf-8")
        self.addCleanup(stream.close)
        calls = {
            "owner_username": lambda: system.owner_username(),
            "lock_file": lambda: system.lock_file(stream),
            "catch_stop": lambda: system.catch_stop(),
            "local_time_zone": lambda: system.local_time_zone({}),
            "openssl_program": lambda: system.openssl_program(),
            "open_folder": lambda: system.open_folder(self.tmp),
            "run_with_time_limit": lambda: system.run_with_time_limit([sys.executable, "-V"]),
            "support_dir": lambda: system.support_dir(),
            "replace_file": lambda: system.replace_file(self.tmp / "a", self.tmp / "b"),
        }
        with mock.patch("launcher.system._windows", return_value=True):
            for name, call in calls.items():
                with self.subTest(name), self.assertRaises(system.NotOnWindowsYet) as caught:
                    call()
                self.assertEqual(str(caught.exception), f"not on Windows yet: {name}()")
            self.assertFalse(system.https_supported())
            self.assertFalse(system.can_replace_loaded_packages())
            self.assertEqual(system.uninstall_hint("/x"), "not on Windows yet: uninstall_hint()")
