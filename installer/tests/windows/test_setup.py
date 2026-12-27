"""installer/windows/setup.iss: the setup program, compiled by Inno Setup from small stand-in files,
installs into the folders of a scratch account, with an id of its own in the registry. The real
postinstall.py runs, in a small Python; a program that always fails stands in for R, which an
install survives. Every run is silent: the wizard's pages are not tested."""

import os
import subprocess
import sys
import tempfile
import time
import unittest
import winreg
from pathlib import Path
from unittest import mock

from fixtures import (ISCC, account_variables, end_program, link_folder, needs_inno_setup, postinstall, small_python,
                      stand_in_build, write)
from helpers import compile_setup, step
from postinstall import PATH_LIST, PLACEHOLDER

ID = f"RaveTests-{os.getpid()}"
PATH_KEY = rf"Software\{ID}"
UNINSTALL = rf"Software\Microsoft\Windows\CurrentVersion\Uninstall\{ID}_is1"
FACTS = {"PythonVersion": "3.11.9", "NodeVersion": "26.1.0", "PackageCount": "2", "Templates": "N27", "LongestProgram": "90"}
PROFILE = "paths/library: {root}/current/library\npaths/data: {files}/data/data_dir\nbuild/root: {root}/current\n"
FAILING = "print('Completing')\nprint('PermissionError: C:/some/file.txt')\nraise SystemExit(1)\n"


def registry(key, name):
    """A value of the account's registry, or None."""
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key) as place:
            return winreg.QueryValueEx(place, name)[0]
    except FileNotFoundError:
        return None


def remove_keys():
    for key in (PATH_KEY, UNINSTALL):
        try:
            winreg.DeleteKey(winreg.HKEY_CURRENT_USER, key)
        except FileNotFoundError:
            pass


@needs_inno_setup
class SetupTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = Path(tempfile.mkdtemp(prefix="rt-")).resolve()
        cls.addClassCleanup(postinstall.remove_tree, cls.folder)
        cls.addClassCleanup(remove_keys)
        cls.build = stand_in_build(cls.folder / "b", **FACTS)
        with mock.patch.dict(os.environ, cls.build.clean_environment("setup", str(cls.folder))):
            cls.build = step()
        roots = cls.build.roots
        small_python(roots / "python")
        # Programs that run in place of rave.exe and of the window, and one that fails with the options of Rscript.exe
        small_python(roots / "bin").rename(roots / "bin" / "rave.exe")
        small_python(roots / "app").rename(roots / "app" / "RAVE-launcher.exe")
        small_python(roots / "r" / "bin" / "x64").rename(roots / "r" / "bin" / "x64" / "Rscript.exe")
        for file, text in {
            "bin/rave-script.py": f"#!{PLACEHOLDER}\\ExternBin\\python\\python.exe\n", "build/profile.dcf": PROFILE,
            "build/library/ravemanager/DESCRIPTION": "Package: ravemanager\n", "pandoc/pandoc.exe": "pandoc",
            "build/cli/rave_cli/__init__.py": "x = 1\n", "app/ExternBin/webview2/WebView2Loader.dll": "a DLL",
            "nodejs/node.exe": "node", "conda/etc/a.txt": PLACEHOLDER + r"\ExternBin\conda", f"conda/{PATH_LIST}": "etc/a.txt\n",
            "shared/R/threeBrain/N27.txt": "a template brain", "../tmp/documents/license.txt": "license",
            "../tmp/documents/readme.html": "readme"}.items():
            write(roots / file, text)
        real = (cls.build.installer / "postinstall.py").read_text(encoding="utf-8")
        cls.account = cls.folder / "home"
        cls.programs = {name: cls.compile(build_id, code, cls.account) for name, build_id, code in (
            ("first", "2026.12.0", real), ("update", "2026.12.1", real), ("failing", "2026.12.2", FAILING))}
        cls.programs["far"] = cls.compile("2026.12.3", real, cls.folder / "home é")

    @classmethod
    def compile(cls, build_id, code, account):
        write(cls.build.roots / "build" / "BUILD", f"BuildId: {build_id}\n")
        write(cls.build.roots / "build" / "postinstall.py", code)
        cls.build.id = build_id
        return compile_setup(cls.build, ISCC, Id=ID, LocalAppData=account / "AppData" / "Local", Menu=account / "menu",
                             ProgramData=cls.folder / "ProgramData")

    def setUp(self):
        self.use(self.account)
        self.app = self.account / "AppData" / "Local" / "Programs" / "RAVE"

    def use(self, account):
        """Runs this test in the account whose home folder is `account`, a new one."""
        self.files, self.log = account / "AppData" / "Local" / "RAVE", self.folder / "log.txt"
        self.profile = account / "AppData" / "Roaming" / "RAVE" / "profiles" / "default.dcf"
        self.variables = {**account_variables(account), "RAVE_ENVIRONMENT_KEY": PATH_KEY}
        self.addCleanup(remove_keys)
        self.addCleanup(postinstall.remove_tree, account)

    def shared_folder(self):
        """The folder that stands in for C:\\ProgramData, for the time of a test. It has rights of its own, for this
        account, Windows and the administrators, as the real one has its own. Without them it would hand down what
        Python gives its temporary folders (since 3.13): an entry for the owner (S-1-3-4) that Windows does not mark
        as inherited, so that the setup's folder would keep it."""
        folder = self.folder / "ProgramData"
        folder.mkdir()
        self.addCleanup(postinstall.remove_tree, folder)
        own = [f"{os.getlogin()}:(OI)(CI)F", "*S-1-5-18:(OI)(CI)F", "*S-1-5-32-544:(OI)(CI)F"]
        subprocess.run(["icacls", str(folder), "/inheritance:r", "/grant:r", *own], stdout=subprocess.DEVNULL, check=True)
        # The owner's entry, where the first command left it: there is none where Windows marked it as inherited
        subprocess.run(["icacls", str(folder), "/remove:g", "*S-1-3-4"], stdout=subprocess.DEVNULL)
        return folder

    def run_silently(self, program, *options):
        """The exit status of a setup program or an uninstaller; what it did is in self.log."""
        done = subprocess.run([str(program), "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", f"/LOG={self.log}", *options],
                              env=self.variables, timeout=120)
        return done.returncode

    def install(self, name, *options, status=0):
        self.assertEqual(self.run_silently(self.programs[name], *options), status, self.said())

    def uninstall(self, status=0):
        self.assertEqual(self.run_silently(self.app / "unins000.exe"), status, self.said())
        until = time.monotonic() + 30  # its own program goes a moment later
        while not status and self.app.exists() and time.monotonic() < until:
            time.sleep(0.2)

    def said(self):
        return self.log.read_text(encoding="utf-8-sig", errors="replace") if self.log.exists() else ""

    def programs_now(self):
        """The size and time of each file of the programs."""
        return {str(path.relative_to(self.app)): (path.stat().st_size, path.stat().st_mtime_ns)
                for path in self.app.rglob("*") if path.is_file()}

    def test_an_install_has_every_part_and_sets_rave_up(self):
        self.install("first")
        for file in ("RAVE-launcher.exe", "bin/rave.exe", "current/BUILD", "current/library/ravemanager/DESCRIPTION",
                     "ExternBin/R/bin/x64/Rscript.exe", "ExternBin/python/python.exe", "ExternBin/pandoc/pandoc.exe",
                     "ExternBin/webview2/WebView2Loader.dll", "ExternBin/nodejs/node.exe", "license.txt", "readme.html"):
            self.assertTrue((self.app / file).is_file(), file)
        self.assertEqual(len(list((self.app / "current" / "cli" / "rave_cli" / "__pycache__").glob("*.pyc"))), 1)
        self.assertEqual((self.app / "ExternBin" / "conda" / "etc" / "a.txt").read_text(), rf"{self.app}\ExternBin\conda")
        self.assertIn(f"#!{self.app}", (self.app / "bin" / "rave-script.py").read_text())
        self.assertIn("/AppData/Local/RAVE/data/data_dir", self.profile.read_text())
        self.assertTrue((self.files / "UserPreferences" / "shared" / "data" / "R" / "threeBrain" / "N27.txt").is_file())
        self.assertTrue((self.files / "data" / "raw_dir").is_dir())
        self.assertIn(r"\RAVE\RAVE-launcher.exe".encode("utf-16-le"), (self.account / "menu" / "RAVE.lnk").read_bytes())
        self.assertEqual(registry(PATH_KEY, "Path"), rf"{self.app}\bin")
        self.assertEqual([registry(UNINSTALL, name) for name in ("DisplayName", "DisplayVersion")], ["RAVE", "2026.12.0"])
        self.assertIn("R could not finish this", self.said())

    def test_an_update_replaces_the_programs_and_keeps_what_the_account_made(self):
        self.install("first")
        write(self.app / "current" / "library" / "added" / "DESCRIPTION", "Package: added\n")
        os.chmod(self.app / "ExternBin" / "pandoc" / "pandoc.exe", 0o444)
        own = [write(self.files / "data" / "data_dir" / "demo" / "x.h5", "voltage"),
               write(self.files / "comments" / "a.dcf", "a comment"),
               write(self.profile, self.profile.read_text().replace("data/data_dir", "moved") + "my/field: x\n")]
        before = [path.read_text() for path in own]
        self.install("update")
        self.assertEqual((self.app / "current" / "BUILD").read_text(), "BuildId: 2026.12.1\n")
        self.assertFalse((self.app / "current" / "library" / "added").exists())
        self.assertEqual([path.read_text() for path in own], before)
        self.assertEqual([path.name for path in self.app.parent.iterdir()], ["RAVE"])
        self.assertEqual(registry(UNINSTALL, "DisplayVersion"), "2026.12.1")
        self.assertEqual(registry(PATH_KEY, "Path"), rf"{self.app}\bin")

    def test_nothing_changes_while_a_program_of_rave_runs(self):
        self.install("first")
        before = self.programs_now()
        for program in ("bin/rave.exe", "RAVE-launcher.exe"):
            words = [str(self.app / program), "-c", "import time; print('runs', flush=True); time.sleep(120)"]
            running = subprocess.Popen(words, stdout=subprocess.PIPE)
            self.addCleanup(end_program, running)
            running.stdout.readline()
            self.install("update", status=7)
            self.assertIn("PrepareToInstall failed: RAVE is running.", self.said())
            self.uninstall(status=1)
            self.assertIn("RAVE is running.", self.said())
            end_program(running)
        self.assertEqual(self.programs_now(), before)
        self.install("update")

    def test_an_install_that_fails_brings_back_the_rave_that_was_there(self):
        self.install("failing", status=4)
        self.assertIn("RAVE could not be set up: PermissionError: C:/some/file.txt", self.said())
        # The first one, installed over what the failed one left
        self.install("first")
        before = self.programs_now()
        self.install("failing", status=4)
        self.assertIn("The RAVE that was there before is back", self.said())
        self.assertEqual(self.programs_now(), before)
        self.assertEqual(registry(UNINSTALL, "DisplayVersion"), "2026.12.0")

        # A program that is damaged fails while it copies
        data = bytearray(self.programs["update"].read_bytes())
        place = len(data) * 3 // 4
        data[place:place + 64] = bytes(64)
        damaged = self.folder / "damaged.exe"
        damaged.write_bytes(data)
        self.assertNotEqual(self.run_silently(damaged), 0)
        self.assertIn("The RAVE that was there before is back", self.said())
        self.assertEqual(self.programs_now(), before)
        self.assertEqual([path.name for path in self.app.parent.iterdir()], ["RAVE"])
        self.uninstall()

    def test_a_part_that_is_left_out_goes_and_the_choice_stays(self):
        def parts():
            return [name for name in ("conda", "nodejs") if (self.app / "ExternBin" / name).exists()]

        self.install("first", "/COMPONENTS=nodejs")
        self.assertEqual(parts(), ["nodejs"])
        self.install("update")
        self.assertEqual(parts(), ["nodejs"])
        self.install("update", "/COMPONENTS=python,nodejs")
        self.assertEqual(parts(), ["conda", "nodejs"])
        self.install("update", "/COMPONENTS=")
        self.assertEqual(parts(), [])
        self.assertTrue((self.app / "bin" / "rave.exe").is_file())

    def test_an_uninstall_keeps_data_comments_logs_and_profiles(self):
        self.install("first")
        elsewhere = write(self.account / "elsewhere" / "kept.txt", "kept")
        link_folder(elsewhere.parent, self.files / "UserPreferences" / "shared" / "link")
        kept = [write(self.files / place / "x.txt", "x") for place in ("data/data_dir/demo", "comments", "Logs/Jobs", "launcher2")]
        write(self.app / "current" / "library" / "added" / "DESCRIPTION", "Package: added\n")
        self.uninstall()
        self.assertFalse(self.app.exists())
        self.assertFalse((self.files / "UserPreferences").exists())
        self.assertFalse((self.account / "menu" / "RAVE.lnk").exists())
        self.assertTrue(all(path.is_file() for path in (*kept, elsewhere, self.profile)))
        self.assertEqual((registry(PATH_KEY, "Path"), registry(UNINSTALL, "DisplayVersion")), (None, None))

    def test_a_folder_that_is_not_raves_stays(self):
        own = write(self.app / "own.txt", "own")
        self.install("first", status=7)
        self.assertIn(f"The folder {self.app} is not RAVE's.", self.said())
        self.assertEqual([path.name for path in self.app.iterdir()], ["own.txt"])
        self.assertEqual(own.read_text(), "own")

    def test_an_account_whose_folder_conda_cannot_take_gets_a_closed_one_in_programdata(self):
        self.use(self.folder / "home é")
        shared = self.shared_folder()
        self.install("far")
        (self.app,) = shared.iterdir()
        self.assertRegex(self.app.name, r"\ARAVE-[0-9a-f]{8}\Z")
        self.assertIn("home é/AppData/Local/RAVE/data/data_dir", self.profile.read_text(encoding="utf-8"))
        rights = subprocess.run(["icacls", str(self.app)], stdout=subprocess.PIPE, encoding="oem", check=True).stdout
        self.assertEqual(rights.count(":(OI)(CI)(F)"), 3, rights)
        self.assertEqual(rights.count(":("), 3, rights)
        # The account by its name, not as the owner, who is another one after "Run as administrator"
        self.assertIn(rf"\{os.getlogin()}:(OI)(CI)(F)", rights)
        # An update finds it there again
        self.install("far")
        self.assertEqual([path.name for path in shared.iterdir()], [self.app.name])
        self.uninstall()
        self.assertFalse(self.app.exists())

    def test_a_folder_in_programdata_that_cannot_be_closed_is_not_used(self):
        self.use(self.folder / "home é")
        shared = self.shared_folder()
        # This account may make folders in here, but not change their rights
        own = ["/inheritance:r", "/grant:r", f"{os.getlogin()}:F"]
        subprocess.run(["icacls", str(shared), *own, "*S-1-3-4:(OI)(CI)(IO)RX"], stdout=subprocess.DEVNULL, check=True)
        trial = shared / "trial"
        trial.mkdir()
        if subprocess.run(["icacls", str(trial), *own], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            self.skipTest("an administrator can change the rights of every folder")
        trial.rmdir()
        self.install("far", status=7)
        self.assertRegex(self.said(), r"Cannot make the folder .*\\RAVE-[0-9a-f]{8} for this account alone\.")
        self.assertEqual(list(shared.iterdir()), [])


if __name__ == "__main__":
    sys.exit(unittest.main())
