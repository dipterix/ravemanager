"""Stage check of the RAVE installer build for Windows, after check.R. Like there, a check that
fails fails the build, and nothing downloads:

  dlls      every program and DLL of RAVE (but conda's, which bring their own) finds the DLLs it
            asks for in RAVE's folders or in Windows itself
  paths     no file names the build's folders
  smoke     a scratch installation, laid out as the setup will, answers on
            http://127.0.0.1:8799/ within 180 s of `rave start`
  launcher  the page of `rave launcher` answers too
  window    RAVE-launcher.exe shows that page, on a desktop that nobody sees (for an administrator
            on the account's own: desktop.py), and ends the launcher when it is closed
  changes   none of them changed a file of the programs, or of the shared data but where RAVE keeps
            what an account made (template brains, settings)

rave.exe is killed to end the first two, and must take along everything it started.

Records CheckedAt in state/check.dcf, and for the setup the characters of the longest path below
the folder of the programs (LongestProgram): Windows' own programs stop at paths over 259."""

import _winapi
import os
import re
import shutil
import sys
import time
from importlib.util import cache_from_source
from pathlib import Path

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from desktop import try_window, web_view  # noqa: E402
from dlls import missing_dlls  # noqa: E402
from helpers import (answer, fail, files_below, long_path, mentioning, remove_tree, say, snapshot, step,  # noqa: E402
                     try_page, write_state, written_forms)
from postinstall import (compile_python, complete_paths, complete_template, make_folders,  # noqa: E402
                         set_up_profile)

PORT = 8799
# Where each root goes in the folder of the programs, and in the account's RAVE folder
PROGRAMS = {"app": "", "build": "current", "bin": "bin", "r": r"ExternBin\R", "python": r"ExternBin\python",
            "pandoc": r"ExternBin\pandoc", "conda": r"ExternBin\conda", "nodejs": r"ExternBin\nodejs"}
SHARED = r"UserPreferences\shared\data"

build = step()
roots = build.roots
problems = []


def report(found, title):
    """Logs what a check found, and keeps that it failed."""
    if found:
        problems.append(title)
        say(f"{title} ({len(found)}):", *found[:40], sep="\n  ")
        if len(found) > 40:
            say(f"  and {len(found) - 40} more")


def try_command(name, words, address):
    """Runs the scratch installation's rave.exe until its page answers (try_page()). Returns its
    line of the summary."""
    log = build.logs / f"check-{name}.log"
    say(f"== rave {' '.join(words)} (log: {log})")
    problem, seconds = try_page([rave / "bin" / "rave.exe", *words], log, address, cwd=home, env=account)
    if problem:
        problems.append(name)
        say("The end of its log:", *log.read_text(encoding="utf-8", errors="replace").splitlines()[-40:], sep="\n  ")
    return f"{name}: {problem or f'HTTP 200 after {seconds} s'}"


say("== DLLs")
extra = {"build": ["r/bin/x64"], "r": ["r/bin/x64", "r/Tcl/bin"], "python": ["python"]}
read, lacking = 0, []
for root in ("app", "build", "r", "bin", "python", "pandoc", "nodejs"):
    found, count = missing_dlls(long_path(roots / root), [roots / folder for folder in extra.get(root, [])])
    read += count
    lacking += [f"{path[4:]} asks for {', '.join(names)}" for path, names in found.items()]
report(lacking, "DLLs that neither RAVE nor Windows has")
summary = [f"dlls: {len(lacking)} of {read} programs and DLLs lack one"]

say("== Paths of this computer")
shipped = [file for root in (*PROGRAMS, "shared") for file in files_below(roots / root)]
naming = [file[4:] for file in mentioning(shipped, written_forms(build.dir, os.environ["TEMP"]))]
report(naming, "Files that name the build's folders")
summary.append(f"paths: {len(naming)} files name the build's folders")

# The scratch installation, with an account of its own: links in place of the large folders of the
# programs, and copies of those that it changes as the setup will
smoke = build.dir / "smoke"
remove_tree(smoke)
rave, home = smoke / "rave", smoke / "home dir"
local, roaming, files = home / "AppData" / "Local", home / "AppData" / "Roaming", home / "AppData" / "Local" / "RAVE"
for folder in (rave / "ExternBin", home / "Documents", files / "UserPreferences" / "shared", roaming, smoke / "temp"):
    folder.mkdir(parents=True)
for root in ("r", "pandoc"):
    _winapi.CreateJunction(str(roots / root), str(rave / PROGRAMS[root]))
for root in ("app", "bin", "python"):
    shutil.copytree(roots / root, rave / PROGRAMS[root], dirs_exist_ok=True)
shutil.copytree(long_path(roots / "shared"), long_path(files / SHARED))
(rave / "current").mkdir()
for entry in (roots / "build").iterdir():
    if entry.name == "cli":
        shutil.copytree(entry, rave / "current" / "cli")
    elif entry.is_dir():
        _winapi.CreateJunction(str(entry), str(rave / "current" / entry.name))
    else:
        shutil.copy2(entry, rave / "current")
complete_paths(rave)
compile_python(rave)
make_folders(files)
set_up_profile(complete_template(rave, files, smoke / "temp"), roaming / "RAVE" / "profiles" / "default.dcf")
kept = ("SystemRoot", "windir", "SystemDrive", "ComSpec", "PATHEXT", "ProgramData", "ProgramFiles", "OS", "USERNAME",
        "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE")
system = Path(os.environ["SystemRoot"], "System32")
account = {**{name: os.environ[name] for name in kept if name in os.environ},
           "PATH": f"{system};{system.parent};{system / 'WindowsPowerShell' / 'v1.0'}",
           "USERPROFILE": str(home), "LOCALAPPDATA": str(local), "APPDATA": str(roaming),
           "TEMP": str(smoke / "temp"), "TMP": str(smoke / "temp"),
           **{name: "http://127.0.0.1:9" for name in ("http_proxy", "https_proxy", "all_proxy")}}


def look():
    """What may not change: the programs, and the shared data that RAVE brings."""
    found = snapshot(files / SHARED, skip=[r"R\threeBrain"])
    for folder in (roots / "build", roots / "r", roots / "pandoc", rave / "bin", rave / "current" / "cli",
                   rave / "ExternBin" / "python", rave / "ExternBin" / "webview2"):
        found.update(snapshot(folder))
    return found


before = look()
start = f"http://127.0.0.1:{PORT}/"
if answer(start):
    fail(f"Something answers on port {PORT} already; the smoke start needs it free.")
summary.append(try_command("smoke", ["start", "--no-browser", "--port", str(PORT)], lambda _: start))
summary.append(try_command("launcher", ["launcher", "--no-browser"],
                           lambda said: (re.findall(r"^URL: (\S+)", said, re.MULTILINE) or [None])[-1]))
if web_view():
    say("== RAVE-launcher.exe")
    problem, seconds = try_window(rave / "RAVE-launcher.exe", account)
    said = (files / "Logs" / "Launcher" / "launcher.log").read_text(encoding="utf-8", errors="replace")
    say("The end of its log:", *said.splitlines()[-40:], sep="\n  ")
    if problem:
        problems.append("window")
    summary.append(f"window: {problem or f'shows the launcher after {seconds} s, and ends it'}")
else:
    summary.append("window: not tried, as this computer has no Microsoft Edge WebView2")
after = look()
changed = sorted(path for path in {**before, **after} if before.get(path) != after.get(path))
report(changed, "Files that changed while RAVE ran")
summary.append(f"changes: {len(changed)} files")


# With the .pyc files that the setup makes
longest = max((os.path.join(below, os.path.relpath(cache_from_source(file) if file.endswith(".py") else file,
                                                   long_path(roots / root)))
               for root, below in PROGRAMS.items() for file in files_below(roots / root)), key=len)
say(f"The longest path in the programs has {len(longest)} characters: {longest}")
say("== Summary", *summary, sep="\n")
if problems:
    fail(f"Failed: {', '.join(problems)}.")
remove_tree(smoke)
write_state(build.dir, "check", CheckedAt=int(time.time()), LongestProgram=len(longest))
