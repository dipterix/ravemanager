"""installer/windows/postinstall.py: what the setup does after it copied RAVE's files, and before
an uninstall. The account's PATH is a scratch key of the registry here (RAVE_ENVIRONMENT_KEY)."""

import contextlib
import hashlib
import io
import marshal
import os
import stat
import subprocess
import sys
import time
import unittest
import winreg
from pathlib import Path
from unittest import mock

from fixtures import (RSCRIPT, ScratchTestCase, account_variables, link_folder, needs_r, postinstall, small_python,
                      write)
from postinstall import PATH_LIST, PLACEHOLDER

KEY = rf"Software\RaveTests-{os.getpid()}"
TEMPLATE = """\
paths/library: {root}/current/library
paths/data: {files}/data/data_dir
paths/runtime_root: {temp}/tmp-rave-cache-{user_md5}
paths/bin: {root}/bin;{root}/ExternBin/R/bin/x64
build/root: {root}/current
"""


def printed(function, *arguments):
    """What a function prints."""
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        function(*arguments)
    return out.getvalue()


class FileTests(ScratchTestCase):
    def test_a_path_is_replaced_in_each_way_to_write_it(self):
        file = write(self.scratch / "settings.txt", 'json "C:\\\\old\\\\a", unix C:/old/b, plain C:\\old\\c, other C:\\older\n')
        self.assertEqual(postinstall.replace_path(file, "C:\\old", "D:\\new folder"), 4)
        self.assertEqual(file.read_text(), 'json "D:\\\\new folder\\\\a", unix D:/new folder/b, plain D:\\new folder\\c, '
                                           'other D:\\new folderer\n')
        self.assertEqual(postinstall.replace_path(file, "C:\\absent", "D:\\x"), 0)
        self.assertEqual([path.name for path in self.scratch.iterdir()], ["settings.txt"])

    def test_the_files_that_name_the_folder_get_the_real_one(self):
        root = self.scratch / "RAVE"
        write(root / "bin" / "rave-script.py", f"#!{PLACEHOLDER}\\ExternBin\\python\\python.exe\nprint()\n")
        conda = root / "ExternBin" / "conda"
        write(conda / "etc" / "a.json", '{"prefix": "%s"}' % (PLACEHOLDER + r"\ExternBin\conda").replace("\\", "\\\\"))
        write(conda / "etc" / "not listed.txt", PLACEHOLDER)
        write(conda / PATH_LIST, "etc/a.json\n")
        self.assertEqual(postinstall.complete_paths(root), 2)
        self.assertEqual((root / "bin" / "rave-script.py").read_text().splitlines()[0],
                         f"#!{root}\\ExternBin\\python\\python.exe")
        self.assertEqual((conda / "etc" / "a.json").read_text(),
                         '{"prefix": "%s"}' % str(conda).replace("\\", "\\\\"))
        self.assertEqual((conda / "etc" / "not listed.txt").read_text(), PLACEHOLDER)
        # Without conda, which may be left out, there is only the command
        postinstall.remove_tree(conda)
        write(root / "bin" / "rave-script.py", f"#!{PLACEHOLDER}\\x\n")
        self.assertEqual(postinstall.complete_paths(root), 1)

    def test_removing_a_folder_takes_read_only_and_far_files_and_never_follows_a_link(self):
        folder, elsewhere = self.scratch / "gone", self.scratch / "elsewhere"
        kept = write(elsewhere / "kept.txt", "kept")
        os.chmod(write(folder / "read only.txt", "x"), stat.S_IREAD)
        far = postinstall.long_path(folder / ("a" * 120) / ("b" * 120))
        os.makedirs(far)
        with open(os.path.join(far, "far.txt"), "w"):
            pass
        link_folder(elsewhere, folder / "link")
        postinstall.remove_tree(folder)
        self.assertFalse(os.path.lexists(folder))
        self.assertEqual(kept.read_text(), "kept")
        postinstall.remove_tree(folder)  # nothing there is fine

    def test_a_folder_that_cannot_go_is_an_error_that_names_it(self):
        file = write(self.scratch / "used" / "open.txt", "x")
        with open(file), mock.patch("time.sleep") as sleep, self.assertRaisesRegex(OSError, "Cannot remove .*used"):
            postinstall.remove_tree(file.parent)
        self.assertGreater(sum(call.args[0] for call in sleep.call_args_list), 5)


class ProfileTests(ScratchTestCase):
    def setUp(self):
        super().setUp()
        self.profile = self.scratch / "Roaming" / "RAVE" / "profiles" / "default.dcf"

    def template(self, name):
        """The build's template in a folder of programs, completed as the setup does."""
        root = self.scratch / name
        write(root / "current" / "profile.dcf", TEMPLATE)
        return postinstall.complete_template(root, self.scratch / "Local é" / "RAVE", self.scratch / "Local é" / "Temp")

    def test_the_template_gets_the_real_folders_and_keeps_the_accounts_token(self):
        text = self.template("Programs").read_text(encoding="utf-8")
        here = str(self.scratch).replace("\\", "/")
        self.assertEqual(text, TEMPLATE.replace("{root}", f"{here}/Programs").replace("{files}", f"{here}/Local é/RAVE")
                         .replace("{temp}", f"{here}/Local é/Temp"))
        self.assertIn("{user_md5}", text)

    def test_a_profile_is_made_once_and_then_kept(self):
        template = self.template("Programs")
        self.assertIn("Made the profile", printed(postinstall.set_up_profile, template, self.profile))
        self.assertEqual(self.profile.read_bytes(), template.read_bytes())
        own = self.profile.read_text(encoding="utf-8").replace("data/data_dir", "moved") + "my/field: x\r\n"
        self.profile.write_bytes(own.encode())
        self.assertIn("Kept the profile", printed(postinstall.set_up_profile, template, self.profile))
        self.assertEqual(self.profile.read_bytes(), own.encode())

    def test_a_kept_profile_follows_programs_that_moved_and_nothing_else_changes(self):
        here = str(self.scratch).replace("\\", "/")
        self.template("Old")
        write(self.profile, (self.scratch / "Old" / "current" / "profile.dcf").read_text(encoding="utf-8")
              .replace(f"{here}/Old/bin", f"{here.upper()}/OLD/bin") + f"my/tool: {here}/Older/tool;{here}/Old/x\n")
        said = printed(postinstall.set_up_profile, self.template("New"), self.profile)
        self.assertIn(f"RAVE's programs were in {here}/Old", said)
        self.assertEqual(self.profile.read_text(encoding="utf-8"),
                         (self.scratch / "New" / "current" / "profile.dcf").read_text(encoding="utf-8")
                         + f"my/tool: {here}/Older/tool;{here}/New/x\n")

    def test_the_accounts_folders_are_added_and_nothing_in_them_changes(self):
        files = self.scratch / "RAVE"
        data = write(files / "data" / "data_dir" / "demo" / "x.h5", "voltage")
        for _ in range(2):
            postinstall.make_folders(files)
        self.assertEqual(data.read_text(), "voltage")
        for folder in ("data/raw_dir", "data/bids_dir", "UserPreferences/shared/users",
                       "UserPreferences/shared/data/R/threeBrain"):
            self.assertTrue((files / folder).is_dir(), folder)


class PathTests(unittest.TestCase):
    def setUp(self):
        self.addCleanup(self.remove_key)
        patch = mock.patch.dict(os.environ, RAVE_ENVIRONMENT_KEY=KEY, RAVE_TEST_PLACE=r"C:\some")
        patch.start()
        self.addCleanup(patch.stop)

    @staticmethod
    def remove_key():
        with contextlib.suppress(FileNotFoundError):
            winreg.DeleteKey(winreg.HKEY_CURRENT_USER, KEY)

    def path(self, *new):
        """The value Path and its type, after setting it when `new` names both."""
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, KEY) as key:
            if new:
                winreg.SetValueEx(key, "Path", 0, new[1], new[0])
            try:
                return winreg.QueryValueEx(key, "Path")
            except FileNotFoundError:
                return None

    def test_the_command_goes_on_an_accounts_path_once_and_off_it_again(self):
        self.assertTrue(postinstall.set_on_path(r"C:\RAVE\bin", True))
        self.assertEqual(self.path(), (r"C:\RAVE\bin", winreg.REG_EXPAND_SZ))
        self.assertFalse(postinstall.set_on_path(r"C:\RAVE\bin", True))
        self.assertTrue(postinstall.set_on_path(r"C:\RAVE\bin", False))
        self.assertIsNone(self.path())
        self.assertFalse(postinstall.set_on_path(r"C:\RAVE\bin", False))

    def test_everything_else_on_the_path_stays_as_it_is_written(self):
        for kind in (winreg.REG_SZ, winreg.REG_EXPAND_SZ):
            before = r'%USERPROFILE%\bin;"C:\with; semicolon";;C:\Tools\\'
            self.path(before, kind)
            self.assertTrue(postinstall.set_on_path(r"C:\RAVE\bin", True))
            self.assertEqual(self.path(), (before + r";C:\RAVE\bin", kind))
            self.assertTrue(postinstall.set_on_path(r"C:\RAVE\bin", False))
            self.assertEqual(self.path(), (before, kind))

    def test_an_entry_that_means_the_same_folder_counts(self):
        for entry in (r"c:\SOME\rave\BIN", "C:\\some\\RAVE\\bin\\", r'"C:\some\RAVE\bin"', r"%RAVE_TEST_PLACE%\RAVE\bin",
                      "C:/some/RAVE/bin"):
            self.path(f"C:\\a;{entry};C:\\b", winreg.REG_EXPAND_SZ)
            self.assertFalse(postinstall.set_on_path(r"C:\some\RAVE\bin", True), entry)
            self.assertTrue(postinstall.set_on_path(r"C:\some\RAVE\bin", False), entry)
            self.assertEqual(self.path()[0], r"C:\a;C:\b")


class CompileTests(ScratchTestCase):
    def test_each_python_that_is_there_compiles_its_own_modules_in_their_place(self):
        root = self.scratch / "Programs dir" / "RAVE"
        small, conda = root / "ExternBin" / "python", root / "ExternBin" / "conda"
        environment = conda / "envs" / "rave-rpymat-conda-env"
        for folder in (small, conda):
            small_python(folder)
        sources = [write(file, "def where():\n    return __file__\n") for file in (
            small / "Lib" / "site-packages" / "django" / "a.py", root / "current" / "cli" / "rave_cli" / "b.py",
            conda / "Lib" / "site-packages" / "conda" / "c.py", environment / "Lib" / "d.py")]
        # A file for a package's own tests, such as numpy has
        broken = write(conda / "Lib" / "site-packages" / "conda" / "broken.py", "print 'a'\n")

        def compiled(source):
            return list((source.parent / "__pycache__").glob(source.stem + ".*.pyc"))

        said = printed(postinstall.compile_python, root)
        self.assertEqual([len(compiled(source)) for source in (*sources, broken)], [1, 1, 1, 0, 0])
        for folder in (small, conda):
            self.assertIn(f"Compiled the modules of {folder} (", said)
        self.assertNotIn(str(environment), said)
        for source in sources[:3]:
            self.assertEqual(marshal.loads(compiled(source)[0].read_bytes()[16:]).co_filename, str(source))

        # One that takes too long is stopped (run()); the installation goes on
        with mock.patch.object(postinstall, "run", return_value="none: stopped after 600 s"):
            said = printed(postinstall.compile_python, root)
        self.assertIn(f"Could not compile the modules of {conda} (exit status none: stopped after 600 s)", said)


class WholeTests(ScratchTestCase):
    """install() and uninstall(), with a stand-in for R."""

    def setUp(self):
        super().setUp()
        self.addCleanup(PathTests.remove_key)
        patch = mock.patch.dict(os.environ, {**account_variables(self.home), "RAVE_ENVIRONMENT_KEY": KEY}, clear=True)
        patch.start()
        self.addCleanup(patch.stop)
        self.local, self.root = self.home / "AppData" / "Local", self.home / "AppData" / "Local" / "Programs" / "RAVE"
        write(self.root / "bin" / "rave-script.py", f"#!{PLACEHOLDER}\\ExternBin\\python\\python.exe\n")
        write(self.root / "current" / "profile.dcf", TEMPLATE)

    def install(self, r=True):
        """install() with an R that ends with success or not: what it prints, and the calls of R."""
        with mock.patch.object(postinstall, "run_r", return_value=r) as run_r:
            return printed(postinstall.install, self.root), run_r.call_args_list

    def test_an_install_completes_the_files_then_asks_r_and_removes_the_old_rave_last(self):
        old = [write(self.root.with_name(name) / "x", "old").parent for name in ("RAVE.old1", "RAVE.old2")]
        other = write(self.root.with_name("RAVEN") / "x", "not RAVE's")
        with mock.patch.object(postinstall, "compile_python") as compile_python:
            said, calls = self.install()
        compile_python.assert_called_once_with(self.root)
        profile = self.home / "AppData" / "Roaming" / "RAVE" / "profiles" / "default.dcf"
        self.assertIn(f"1 files name {self.root} now", said)
        self.assertIn(f"Made the profile {profile}", said)
        self.assertIn("/AppData/Local/RAVE/data/data_dir\n", profile.read_text(encoding="utf-8"))
        self.assertTrue((self.local / "RAVE" / "data" / "data_dir").is_dir())
        self.assertEqual([call.args[1] for call in calls], [postinstall.RECORDS, postinstall.OWN_RAVE])
        self.assertEqual(calls[0].args[2:], (self.root / "current" / "library", self.root / "current" / "profile.dcf",
                                             profile, self.root / "current"))
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, KEY) as key:
            self.assertEqual(winreg.QueryValueEx(key, "Path")[0], str(self.root / "bin"))
        self.assertEqual([path.exists() for path in old], [False, False])
        self.assertTrue(other.exists())

    def test_only_what_rave_cannot_start_without_fails_an_install(self):
        write(self.root.with_name("RAVE.old1") / "x", "old")
        with mock.patch.object(postinstall, "set_on_path", side_effect=OSError("no registry")), \
                mock.patch.object(postinstall, "remove_tree", side_effect=OSError("still open")):
            said, _ = self.install(r=False)
        for text in ("on the PATH of this account: no registry", "still open", "To try again: rave profile vanilla"):
            self.assertIn(text, said)
        with mock.patch.object(postinstall, "write_file", side_effect=OSError("disk full")), self.assertRaises(OSError):
            self.install()

    def test_an_uninstall_takes_the_command_off_the_path_and_removes_the_cache_alone(self):
        self.install()
        account = hashlib.md5(os.getlogin().encode()).hexdigest()[:8]
        cache = write(self.local / "Temp" / f"tmp-rave-cache-{account}" / "x", "cache").parent
        others = [write(self.local / "Temp" / "tmp-rave-cache-00000000" / "x", "another account's"),
                  write(self.local / "RAVE" / "data" / "data_dir" / "demo" / "x.h5", "voltage")]
        postinstall.uninstall(self.root)
        self.assertFalse(cache.exists())
        self.assertTrue(all(path.exists() for path in others))
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, KEY) as key, self.assertRaises(FileNotFoundError):
            winreg.QueryValueEx(key, "Path")

    def test_the_setup_reads_what_it_prints_as_utf_8(self):
        root = self.scratch / "é"
        write(root / "bin" / "rave-script.py", "x")
        done = subprocess.run([sys.executable, "-I", postinstall.__file__, str(root)], stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE)
        self.assertEqual(done.returncode, 1)  # there is no template
        self.assertIn(f"0 files name {root} now", done.stdout.decode("utf-8"))

    @needs_r
    def test_r_gets_its_arguments_and_is_stopped_when_it_takes_too_long(self):
        (self.root / "ExternBin").mkdir()
        link_folder(next(folder for folder in Path(RSCRIPT).parents if (folder / "bin" / "x64" / "Rscript.exe").is_file()),
                    self.root / "ExternBin" / "R")
        seen = self.scratch / "seen é.txt"
        code = "args <- commandArgs(TRUE); writeLines(enc2utf8(args[-1]), args[[1]], useBytes = TRUE)"
        self.assertTrue(postinstall.run_r(self.root, code, seen, 'a "b" c', "é%PATH%"))
        self.assertEqual(seen.read_text(encoding="utf-8"), 'a "b" c\né%PATH%\n')
        self.assertIn("(exit status 3)", printed(postinstall.run_r, self.root, "quit(status = 3)"))
        started = time.monotonic()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertFalse(postinstall.run_r(self.root, "Sys.sleep(60)", seconds=2))
        self.assertLess(time.monotonic() - started, 30)
        self.assertIn("stopped after 2 s", out.getvalue())


if __name__ == "__main__":
    sys.exit(unittest.main())
