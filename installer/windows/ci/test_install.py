"""Installs RAVE with its setup program and tries what it installed. The jobs windows-test-install and
windows-test-replace of .github/workflows/installer.yaml run this, each on a new computer:

  python test_install.py install <setup program>
      Installs RAVE silently, runs each of its parts, and removes it. as_account.ps1 runs this
      as a new account that is no administrator and has no internet.
  python test_install.py replace <setup program> <setup program of the next build>
      In an account with R and a RAVE that was installed without this program: installs RAVE,
      changes it and adds packages to it, and installs the next build over it, then once more
      without Python and Node.js. Removes it at the end, and that other RAVE must still be as it
      was. `rave install` needs the internet.

Options:
  --id=<id>          The id of a trial setup (setup.iss), to run this on a computer in use, with
                     LOCALAPPDATA, APPDATA, USERPROFILE and RAVE_ENVIRONMENT_KEY set for it. RAVE's
                     own id is accepted on GitHub's own runners only: this changes the account.
  --own-environment  Use the variables of the account this runs as: a program that another account
                     started (as_account.ps1) may have that one's.

RAVE's programs run with a proxy that does not answer, but `rave install` does not."""

import ctypes
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import winreg
from ctypes import wintypes
from pathlib import Path

# These two are in installer/windows, or beside this file (as_account.ps1)
here = Path(__file__).resolve().parent
sys.path[:0] = [str(here), str(here.parent)]

from desktop import Desktop, try_window, web_view  # noqa: E402
from helpers import answer, read_dcf, snapshot, try_page  # noqa: E402

RAVE_ID = "org.rave-ieeg.rave"
PORT = 8799
# R/cli-jobs.R and R/cli-sessions.R have the same
JOB_ID = r"job-[0-9]{6}-[0-9]{6}-[A-Z0-9]{4}"
SESSION_ID = r"session-[0-9]{6}-[0-9]{6}-[+-]?[^-]+-[A-Z0-9]{4}"
OFFLINE = {name: "http://127.0.0.1:9" for name in ("http_proxy", "https_proxy", "all_proxy")}
SILENT = ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"]


def heading(text):
    print(f"\n== {text}", flush=True)


def check(what, passed, shown=""):
    """Says that a check passed; ends this program when it did not."""
    if not passed:
        print(f"::error::{what}", flush=True)
        sys.exit(f"Failed: {what}\n{shown}".rstrip())
    print(f"ok: {what}", flush=True)


def run(words, status=0, online=False, **variables):
    """Runs a program to its end and prints what it says. Its exit status must be `status`.
    Returns what it wrote to stdout, and that with what it wrote to stderr."""
    words = [str(word) for word in words]
    environment = {**os.environ, **({} if online else OFFLINE), **variables}
    done = subprocess.run(words, env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          encoding="utf-8", errors="replace")
    said = done.stdout + done.stderr
    print(f"> {Path(words[0]).stem} {' '.join(words[1:])}", said.rstrip(), sep="\n", flush=True)
    if done.returncode != status:
        check(f"{Path(words[0]).stem} {' '.join(words[1:3])} ends with status {status}, not {done.returncode}", False)
    return done.stdout, said


def registry(key, name):
    """A value of the account's registry, or None."""
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key) as place:
            return winreg.QueryValueEx(place, name)[0]
    except FileNotFoundError:
        return None


def own_environment():
    """The variables that Windows gives this account when it logs on."""
    advapi32, kernel32, userenv = (ctypes.WinDLL(name, use_last_error=True) for name in ("advapi32", "kernel32", "userenv"))
    kernel32.GetCurrentProcess.restype = wintypes.HANDLE
    advapi32.OpenProcessToken.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.POINTER(wintypes.HANDLE)]
    userenv.CreateEnvironmentBlock.argtypes = [ctypes.POINTER(ctypes.c_void_p), wintypes.HANDLE, wintypes.BOOL]
    token, block = wintypes.HANDLE(), ctypes.c_void_p()
    query_and_duplicate = 0x0008 | 0x0002
    if not (advapi32.OpenProcessToken(kernel32.GetCurrentProcess(), query_and_duplicate, ctypes.byref(token)) and
            userenv.CreateEnvironmentBlock(ctypes.byref(block), token, False)):
        raise ctypes.WinError(ctypes.get_last_error())
    variables, place = {}, block.value
    while text := ctypes.wstring_at(place):
        name, _, value = text[1:].partition("=")
        variables[text[0] + name] = value
        place += len(text.encode("utf-16-le")) + 2
    return variables


class Rave:
    """The RAVE that the setup programs with one id install for this account. A call runs `rave`."""

    def __init__(self, given_id):
        # On a computer in use, nobody is to see the windows
        self.trial = given_id != RAVE_ID
        self.record = rf"Software\Microsoft\Windows\CurrentVersion\Uninstall\{given_id}_is1"
        self.path_key = os.environ.get("RAVE_ENVIRONMENT_KEY", "Environment")
        self.files = Path(os.environ["LOCALAPPDATA"], "RAVE")
        self.profiles = Path(os.environ["APPDATA"], "RAVE", "profiles")
        self.shortcut = Path(os.environ["APPDATA"], "Microsoft", "Windows", "Start Menu", "Programs", "RAVE.lnk")
        self.logs = Path(tempfile.mkdtemp(prefix="rave-test-"))
        self.root = None

    def __call__(self, *words, **options):
        return run([self.root / "bin" / "rave.exe", *words], **options)

    def on_path(self):
        folders = (registry(self.path_key, "Path") or "").split(";")
        return folders.count(str(self.root / "bin"))

    def fact(self, name):
        return read_dcf(self.root / "current" / "BUILD")[name]

    @property
    def environment(self):
        return self.root / "ExternBin" / "conda" / "envs" / "rave-rpymat-conda-env"

    def set_up(self, program, *options, status=0):
        """Installs silently. Returns the setup's log."""
        log = self.logs / "setup.log"
        started = time.monotonic()
        done = subprocess.run([str(program), *SILENT, f"/LOG={log}", *options], env={**os.environ, **OFFLINE})
        said = log.read_text(encoding="utf-8-sig", errors="replace")
        print(*said.splitlines()[-40:], sep="\n", flush=True)
        check(f"{Path(program).name} ends with status {status} (after {time.monotonic() - started:.0f} s)",
              done.returncode == status, f"It ended with {done.returncode}.")
        self.root = Path(registry(self.record, "InstallLocation") or "")
        return said

    def remove(self):
        """Runs the uninstaller, and checks what goes and what stays."""
        heading("Uninstall")
        kept = [self.profiles / "default.dcf", *(self.files / name for name in ("data", "comments", "Logs", "launcher2"))]
        kept = [path for path in kept if path.exists()]
        done = subprocess.run([str(self.root / "unins000.exe"), *SILENT], env={**os.environ, **OFFLINE})
        check("the uninstaller ends with status 0", done.returncode == 0, f"It ended with {done.returncode}.")
        until = time.monotonic() + 60  # its own program goes a moment later
        while self.root.exists() and time.monotonic() < until:
            time.sleep(1)
        check(f"{self.root} is gone", not self.root.exists())
        check("RAVE's settings and pipelines are gone", not (self.files / "UserPreferences").exists())
        check("`rave` is off the PATH", not self.on_path())
        check("the shortcut and the record of the program are gone",
              not self.shortcut.exists() and registry(self.record, "DisplayVersion") is None)
        check(f"these stay: {', '.join(path.name for path in kept)}", len(kept) > 1 and all(path.exists() for path in kept))

    def check_build(self, program, parts=True):
        """`rave --version` names the build of a setup program and, with both parts, Python and Node.js."""
        said = self("--version")[0]
        build_id = Path(program).name.split("-")[1]
        check(f"this is build {build_id}", f"RAVE installer build {build_id} " in said and self.fact("BuildId") == build_id)
        for text in (f"Python {self.fact('PythonVersion')} (RAVE's environment)", f"Node.js {self.fact('NodeVersion')}"):
            check(f"rave --version {'names' if parts else 'does not name'} {text}", (text in said) == parts)

    def check_start(self, *words, address=f"http://127.0.0.1:{PORT}/", meanwhile=None):
        """`rave <words>` opens its page. `address` is that, or finds it in what the command says."""
        log = self.logs / f"{words[0]}.log"
        find = address if callable(address) else lambda _: address
        problem, seconds = try_page([self.root / "bin" / "rave.exe", *words], log, find, meanwhile=meanwhile,
                                    env={**os.environ, **OFFLINE}, cwd=self.logs)
        check(f"rave {words[0]} answers (after {seconds} s), and ends when rave.exe is killed", not problem,
              problem + "\n" + log.read_text(encoding="utf-8", errors="replace"))


def check_programs(rave):
    """RAVE's Python, Jupyter, Node.js and R run, each the one of RAVE."""
    heading("RAVE's programs")
    environment = rave.environment
    said = rave("configure", "python")[1]
    works = f"Python for RAVE works: Python {rave.fact('PythonVersion')} in {environment.as_posix()}"
    check("rave configure python finds every package", works in said, works)
    out = rave("run", "python", "-c", "import sys, ants, mne; print(sys.prefix)")[0]
    check("Python is RAVE's, with ants and mne", out.strip() == str(environment))
    rave("run", "jupyter", "--version")
    kernel = environment / "share" / "jupyter" / "kernels" / "ir"
    said = rave("run", "jupyter", "kernelspec", "list")[1]
    check("Jupyter has the R kernel of RAVE's Python",
          re.search(rf"^\s*ir\s+{re.escape(str(kernel))}\s*$", said, re.MULTILINE | re.IGNORECASE), kernel)
    check("Node.js is RAVE's", rave("run", "node", "--version")[0].strip() == f"v{rave.fact('NodeVersion')}")
    rave("run", "npx", "--version")
    # An MCP server can run below `rave run`
    out = rave("run", "node", "-e", "process.stdout.write('x')")[0]
    check("rave run writes nothing of its own to stdout", out == "x", repr(out))
    out = rave("run", "Rscript", "-e", "cat(R.version$major, R.version$minor, find.package('rave'))")[0]
    major, minor, folder = (out.split(" ", 2) + ["", ""])[:3]
    check("R is RAVE's, with its library", f"{major}.{minor}" == rave.fact("RVersion") and
          Path(folder) == rave.root / "current" / "library" / "rave", out)
    folders = rave("run", "python", "-c", "import os; print(os.environ['PATH'])")[0].strip().split(";")
    check("the PATH starts with RAVE's bin folder, which it has once",
          [Path(folder) for folder in folders].index(rave.root / "bin") == 0 and folders.count(folders[0]) == 1)


def check_job(rave):
    """A RAVE session as a background job: started, listed, stopped, deleted."""
    def jobs():
        return {row["job"]: row for row in json.loads(rave("job", "list", "--json")[0])}

    heading("A RAVE session as a job")
    said = rave("job", "start", "--type=rave_session", f"--port={PORT}", "--wait")[1]
    job = next(iter(re.findall(rf"^{JOB_ID}$", said, re.MULTILINE)), "")
    check("rave job start says where the session is", f"{job or 'job-'} runs at http://127.0.0.1:{PORT}" in said)
    row = jobs()[job]
    session = row["session_id"] or ""
    check("the job runs, with a session", row["status"] == "running" and re.fullmatch(SESSION_ID, session), row)
    check("rave job stop stops it", f"Stopped {job}" in rave("job", "stop", job)[1] and jobs()[job]["status"] == "stopped")
    code = "Get-CimInstance Win32_Process | ForEach-Object { $_.CommandLine } | Select-String -SimpleMatch -Quiet -Pattern "
    powershell = Path(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
    # The question itself has the id on its command line
    halves = f"('{session[:12]}' + '{session[12:]}')"
    out = run([powershell, "-NoProfile", "-Command", code + halves])[0]
    check("no process of the session is left", out.strip() != "True")
    rave("job", "delete", job)
    check("rave job delete removes it", job not in jobs() and not (rave.files / "Logs" / "Jobs" / job).exists())


def check_window(rave):
    """RAVE-launcher.exe shows the launcher in a window. Closing that ends the launcher, and the
    session too when the account says so."""
    heading("The window of the launcher")
    program, variables = rave.root / "RAVE-launcher.exe", {**os.environ, **OFFLINE}
    version = web_view()
    check(f"this computer has Microsoft Edge WebView2 {version}", version)
    problem, seconds = try_window(program, variables, hidden=rave.trial)
    check(f"it shows the launcher (after {seconds} s), which ends with it", not problem, problem)
    rave("job", "start", "--type=rave_session", f"--port={PORT}", "--wait")
    with Desktop(hidden=rave.trial) as desktop:
        window = desktop.start(program, variables)
        check("it opens again", window.wait(window.page, 200), window.said())
        window.close()
        check("it asks about the session", window.wait(lambda: window.shows("A RAVE session is running."), 60), window.said())
        window.press("Shut down RAVE")
        check("it stops the session and ends", window.status(180) == 0 and not answer(f"http://127.0.0.1:{PORT}/"),
              window.said())


def install(rave, program):
    heading("Install")
    if rave.record.endswith(f"\\{RAVE_ID}_is1"):
        curl = Path(os.environ["SystemRoot"], "System32", "curl.exe")
        done = subprocess.run([str(curl), "--silent", "--max-time", "15", "--output", "NUL", "https://cloud.r-project.org/"])
        check("this account has no internet", done.returncode)
    rave.set_up(program)
    check("`rave` is on the PATH, once", rave.on_path() == 1)
    check("RAVE is in the Start menu, with its window",
          rave.shortcut.is_file() and "RAVE-launcher.exe".encode("utf-16-le") in rave.shortcut.read_bytes())
    rave.check_build(program)
    packages = [rave.root / "current" / "cli" / "rave_cli", *(python / "Lib" / "site-packages" / name for python, name in (
        (rave.root / "ExternBin" / "python", "django"), (rave.root / "ExternBin" / "conda", "conda"),
        (rave.environment, "numpy")))]
    check("the modules of RAVE's Pythons are compiled", all(any(package.glob("__pycache__/*.pyc")) for package in packages))
    changes = (rave.root / "current" / "UPDATED").read_text(encoding="utf-8")
    check("the record of changes starts with this install", f"Change: RAVE installer {rave.fact('BuildId')}" in changes)
    profile = read_dcf(rave.profiles / "default.dcf")
    check("the account's profile has its folders", Path(profile["paths/data"]) == rave.files / "data" / "data_dir" and
          Path(profile["build/root"]) == rave.root / "current" and Path(profile["paths/data"]).is_dir(), profile)
    check_programs(rave)

    def python_files():
        return {file: facts for file, facts in snapshot(rave.root / "ExternBin" / "conda", skip=["pkgs"]).items()
                if "__pycache__" not in file}

    heading("RAVE's Python is complete")
    before = python_files()
    rave("run", "Rscript", "-e", "ravemanager::configure_python()")
    after = python_files()
    changed = sorted(file for file in {**before, **after} if before.get(file) != after.get(file))
    check("ravemanager::configure_python() changes nothing", not changed, "\n".join(changed[:50]))

    heading("RAVE and its launcher")
    rave.check_start("start", "--no-browser", "--port", str(PORT))
    rave.check_start("launcher", "--no-browser",
                     address=lambda said: (re.findall(r"^URL: (\S+)", said, re.MULTILINE) or [None])[-1])
    shared = rave.files / "UserPreferences" / "shared"
    snippets = list(shared.glob("users/*/cache/R/raveio/rave-gists-main"))
    check("the account's snippets are the shared ones", len(snippets) == 1 and
          os.path.samefile(snippets[0], shared / "data" / "R" / "raveio" / "rave-gists-main"), snippets)
    check_job(rave)
    check_window(rave)
    rave.remove()


def other_rave(rscript):
    """Makes what a RAVE installed without the setup program has: packages in the account's R
    library, a settings file and ~/rave_data. Returns its data folder, and a function that gives
    the SHA-256 of each of its files."""
    home = Path(os.environ["USERPROFILE"])
    code = """
      lib <- Sys.getenv("R_LIBS_USER")
      dir.create(lib, recursive = TRUE, showWarnings = FALSE)
      install.packages(c("ravemanager", "praise"), lib = lib,
                       repos = c("https://rave-ieeg.r-universe.dev", "https://cloud.r-project.org"))
      cat("", "FOLDERS", lib, tools::R_user_dir("raveio", "config"), sep = "\\n")"""
    file = Path(tempfile.gettempdir(), "other-rave.R")
    file.write_text(code, encoding="utf-8")
    library, settings = run([rscript, file], online=True)[0].split("FOLDERS\n")[1].splitlines()[:2]
    data = home / "rave_data"
    for name, text in {data / "data_dir" / "demo" / "note.txt": "subject\n", data / "raw_dir" / "demo" / "note.txt": "raw\n",
                       Path(settings, "settings.yaml"): f"data_dir: {(data / 'data_dir').as_posix()}\n"
                                                        f"raw_data_dir: {(data / 'raw_dir').as_posix()}\n"}.items():
        name.parent.mkdir(parents=True, exist_ok=True)
        name.write_text(text, encoding="utf-8")

    def files():
        found = [path for folder in (library, settings, data) for path in Path(folder).rglob("*") if path.is_file()]
        return {path: hashlib.sha256(path.read_bytes()).hexdigest() for path in found}
    return data, files


def replace(rave, program, following):
    heading("A RAVE that was installed without the setup program")
    for name in ("R_LIBS", "R_LIBS_USER"):  # the account's own library is R's default
        os.environ.pop(name, None)
    rscript = shutil.which("Rscript")
    check("R is on the PATH", rscript)
    data, files = other_rave(rscript)
    before = files()

    heading("Install")
    rave.set_up(program)
    rave.check_build(program)
    profile = read_dcf(rave.profiles / "user.dcf")
    check("the profile user has the data folder of that RAVE", Path(profile["paths/data"]) == data / "data_dir", profile)

    heading("The account changes RAVE")
    moved = Path(os.environ["USERPROFILE"], "moved data")
    moved.mkdir()
    default = rave.profiles / "default.dcf"
    changed = re.sub(r"(?m)^paths/data: .*$", f"paths/data: {moved.as_posix()}", default.read_text(encoding="utf-8"))
    default.write_text(changed, encoding="utf-8", newline="\n")
    added = [rave.root / "ExternBin" / "nodejs" / "added.txt", rave.root / "current" / "library" / "added.txt",
             rave.environment / "Lib" / "site-packages" / "added.py"]
    for path in added:
        path.write_text("added\n", encoding="utf-8")
    versions = "import numpy, scipy; print(numpy.__version__, scipy.__version__)"
    numpy = rave("run", "python", "-c", versions)[0]
    # Small ones that RAVE does not have, and that need no others
    packages = ["r-fortunes", "pip-pyfiglet", "py-humanize"]
    rave("install", *packages, online=True)
    rave("run", "python", "-c", "import pyfiglet, humanize")
    out = rave("run", "Rscript", "-e", "cat(dirname(find.package('fortunes')))")[0]
    check("the added packages are in RAVE", Path(out) == rave.root / "current" / "library")
    check("numpy and scipy are as they were", rave("run", "python", "-c", versions)[0] == numpy)
    check("the record of changes has the packages",
          f"Change: rave install {' '.join(packages)}" in (rave.root / "current" / "UPDATED").read_text(encoding="utf-8"))

    heading("The next build")
    rave.check_start("start", "--no-browser", "--port", str(PORT), meanwhile=lambda: check(
        "the setup refuses while RAVE runs", "RAVE is running." in rave.set_up(following, status=7)))
    rave.check_build(program)
    rave.set_up(following)
    rave.check_build(following)
    check("what was added to the programs is gone", not any(path.exists() for path in added))
    left = list(rave.root.parent.glob(f"{rave.root.name}*"))
    check("nothing is left of the build before", left == [rave.root], left)
    check("the account's profile is as it was", default.read_text(encoding="utf-8") == changed)
    said = rave("package", "missing")[1]
    check("rave package missing names the packages that were added",
          all(name in said for name in ("fortunes", "pyfiglet", "humanize")))
    rave.check_start("start", "--no-browser", "--port", str(PORT))

    heading("Without Python and Node.js")
    rave.set_up(following, "/COMPONENTS=")
    rave.check_build(following, parts=False)
    check("their folders are gone", not any((rave.root / "ExternBin" / name).exists() for name in ("conda", "nodejs")))
    said = rave("configure", "python", status=1)[1]
    check("rave configure python says that there is none", "Python for RAVE isn't installed" in said)
    rave.check_start("start", "--no-browser", "--port", str(PORT))
    rave.remove()

    heading("The other RAVE")
    after = files()
    changed = sorted(str(path) for path in {**before, **after} if before.get(path) != after.get(path))
    check(f"its {len(before)} files are as they were", not changed, "\n".join(changed[:50]))


def main(words):
    options = [word for word in words if word.startswith("--")]
    scenario, *programs = [word for word in words if word not in options] or [""]
    wanted = {"install": 1, "replace": 2}.get(scenario)
    given_id = next((word[5:] for word in options if word.startswith("--id=")), RAVE_ID)
    known = [word for word in options if word == "--own-environment" or word.startswith("--id=")]
    if wanted != len(programs) or known != options:
        sys.exit(__doc__)
    if "--own-environment" in options:
        variables = own_environment()
        os.environ.clear()
        os.environ.update(variables)
    elif given_id == RAVE_ID and [os.environ.get(name) for name in ("GITHUB_ACTIONS", "RUNNER_ENVIRONMENT")] != [
            "true", "github-hosted"]:
        sys.exit("This installs RAVE, changes the account and removes RAVE: it runs on GitHub's own runners only, or "
                 "with a trial setup (--id=).")
    {"install": install, "replace": replace}[scenario](Rave(given_id), *(Path(name).resolve() for name in programs))
    print("\nEverything passed.")


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    main(sys.argv[1:])
