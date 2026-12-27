"""What the tests of the Windows build and setup share. Standard library only.

Everything is offline (every proxy variable names a closed port) and stays in scratch folders:
programs run with a home folder and an account's folders of their own (account_variables()).

Some tests need more than Python, and are skipped without it (starter.R names its own R):
  R             RAVE_TEST_RSCRIPT, or Rscript on PATH
  conda's cli-64.exe, which Anaconda signed: RAVE_TEST_WRAPPER, or the one of a conda (%CONDA%)
  Inno Setup    RAVE_TEST_ISCC, or ISCC.exe where Inno Setup's installer puts it
  WebView2      RAVE_TEST_WEBVIEW2, the package from nuget.org that pins.dcf names; and the WebView2 of
                Microsoft Edge on this computer, which every Windows 11 has"""

import _winapi
import atexit
import functools
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

CHECKOUT = Path(__file__).resolve().parents[3]
INSTALLER = CHECKOUT / "installer" / "windows"
for folder in (INSTALLER, INSTALLER / "steps"):
    sys.path.insert(0, str(folder))

import build  # noqa: E402
import postinstall  # noqa: E402
from desktop import web_view  # noqa: E402

if not build.PLAIN_FOLDER.fullmatch(str(Path(tempfile.gettempdir()).resolve())):
    sys.exit("These tests build in folders below %TEMP%, so its path may have only the letters A to Z, digits and "
             f"- _ . ~ in it. Set TEMP and TMP to another folder: {tempfile.gettempdir()}")

PYTHON = getattr(sys, "_base_executable", None) or sys.executable
DEAD_PROXY = {name: "http://127.0.0.1:9" for name in ("http_proxy", "https_proxy", "all_proxy")}


def _found(*candidates):
    return next((str(path) for path in candidates if path and os.path.isfile(path)), "")


RSCRIPT = _found(os.environ.get("RAVE_TEST_RSCRIPT"), shutil.which("Rscript"))
WRAPPER = _found(os.environ.get("RAVE_TEST_WRAPPER"),
                 os.path.join(os.environ.get("CONDA", ""), "Lib", "site-packages", "conda", "shell", "cli-64.exe"))
ISCC = _found(os.environ.get("RAVE_TEST_ISCC"),
              os.path.join(os.environ.get("ProgramFiles(x86)", ""), "Inno Setup 6", "ISCC.exe"))
WEBVIEW2 = _found(os.environ.get("RAVE_TEST_WEBVIEW2"))
needs_r = unittest.skipUnless(RSCRIPT, "no R (RAVE_TEST_RSCRIPT, or on PATH)")
needs_wrapper = unittest.skipUnless(WRAPPER, "no conda with cli-64.exe (RAVE_TEST_WRAPPER)")
needs_inno_setup = unittest.skipUnless(ISCC, "no Inno Setup (RAVE_TEST_ISCC)")
needs_window = unittest.skipUnless(WEBVIEW2 and WRAPPER and web_view(), "no WebView2 package (RAVE_TEST_WEBVIEW2), no "
                                   "WebView2 on this computer, or no conda with cli-64.exe (RAVE_TEST_WRAPPER)")


def account_variables(home):
    """The variables of a program that runs as an account whose home folder is `home`: what this
    process has, but nothing of RAVE's or R's, and no internet."""
    local, roaming = Path(home, "AppData", "Local"), Path(home, "AppData", "Roaming")
    for folder in (local / "Temp", roaming, Path(home, "Documents")):
        folder.mkdir(parents=True, exist_ok=True)
    ours = {name: value for name, value in os.environ.items()
            if not name.upper().startswith(("RAVE_", "R_", "PYTHON")) and name.upper() != "HOME"}
    return {**ours, **DEAD_PROXY, "USERPROFILE": str(home), "LOCALAPPDATA": str(local), "APPDATA": str(roaming),
            "TEMP": str(local / "Temp"), "TMP": str(local / "Temp")}


def link_folder(target, link):
    """A folder link, as an account can make one."""
    _winapi.CreateJunction(str(target), str(link))


def write(path, text):
    """Writes a text file, with its folder. Returns its path."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8", newline="\n")
    return path


@functools.lru_cache(maxsize=None)
def _library():
    """A copy of this Python's library for the stand-ins, so that no test can write into the real one."""
    folder = Path(tempfile.mkdtemp(prefix="rt-")).resolve()
    atexit.register(postinstall.remove_tree, folder)
    library = Path(unittest.__file__).parents[1]
    if library.is_file():  # the zip of python.org's embeddable Python
        return shutil.copy2(library, folder)
    unneeded = ("__pycache__", "site-packages", "test", "idlelib", "tkinter", "turtledemo", "lib2to3", "ensurepip")
    return shutil.copytree(library, folder / "Lib", ignore=shutil.ignore_patterns(*unneeded))


def small_python(folder):
    """A python.exe in `folder` that works: this Python's program and DLLs, with the modules of its
    own folder and a copy of this Python's library. Returns the program."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    home = Path(PYTHON).parent
    for path in [Path(PYTHON), *home.glob("python3*.dll"), *home.glob("vcruntime*.dll")]:
        shutil.copy2(path, folder)
    name = f"python{sys.version_info.major}{sys.version_info.minor}._pth"
    extensions = home / "DLLs" if (home / "DLLs").is_dir() else home
    write(folder / name, "\n".join([".", r"Lib\site-packages", str(_library()), str(extensions)]) + "\n")
    return folder / Path(PYTHON).name


def end_program(process, seconds=30):
    """Ends a program that a test started, with what it started (rave.exe starts a Python), and waits at most so
    many seconds for it to end. For a test's cleanup: a test that fails must not wait for a program that runs on,
    as a `with subprocess.Popen(...)` block does."""
    if process.poll() is None:
        taskkill = Path(os.environ["SystemRoot"], "System32", "taskkill.exe")
        subprocess.run([taskkill, "/T", "/F", "/PID", str(process.pid)], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        if process.poll() is None:
            process.kill()
    process.wait(seconds)
    if process.stdout:
        process.stdout.close()


class ScratchTestCase(unittest.TestCase):
    """Each test has a new folder, self.scratch, whose path a build folder can have."""

    def setUp(self):
        self.scratch = Path(tempfile.mkdtemp(prefix="rt-")).resolve()
        self.addCleanup(self.remove_scratch)
        self.home = self.scratch / "home dir"

    def remove_scratch(self):
        postinstall.remove_tree(self.scratch)

    def run_program(self, words, **variables):
        """Runs a program to its end: its .returncode, .stdout and .stderr, as text."""
        environment = {**account_variables(self.home), "PYTHONUTF8": "1", **variables}
        return subprocess.run([str(word) for word in words], env=environment, cwd=self.scratch, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8", errors="replace")

    def run_build(self, *options, **variables):
        """Runs build.py in a folder of this test."""
        return self.run_program([sys.executable, "-B", INSTALLER / "build.py", *options], **variables)

    def assertFails(self, done, *texts):
        """A program that ran ended with status 1, printed nothing but on stderr, and says why there."""
        self.assertEqual(done.returncode, 1, done.stderr)
        for text in texts:
            self.assertIn(text, done.stderr)
        self.assertNotIn("Traceback", done.stderr)


def stand_in_build(folder, **facts):
    """A build folder with nothing in it but its folders and these facts of its stages."""
    options = build.read_options(["--build-dir", str(folder), "--build-id", "2026.12.0", "--no-sign"])
    made = build.Build(options)
    made.make_folders()
    if facts:
        write(folder / "state" / "stand-in.dcf", "".join(f"{name}: {value}\n" for name, value in facts.items()))
    return made
