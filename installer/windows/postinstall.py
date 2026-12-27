"""What the setup program does after it copied RAVE's files, run by the small Python:

    python.exe postinstall.py <the folder RAVE is installed in>
    python.exe postinstall.py --uninstall <the same folder>

After an install, in this order:
  1. The folder RAVE is in goes into the files that name it (complete_paths()).
  2. The account's RAVE folder, %LOCALAPPDATA%\\RAVE, gets the folders it lacks; files and
     folders that are there stay as they are.
  3. The account's profile, %APPDATA%\\RAVE\\profiles\\default.dcf, is made from the build's
     template. One that is there is kept: it gets the fields it lacks, and its paths into
     RAVE's programs are changed when those are in another folder now.
  4. The build's record of changes (UPDATED) is written.
  5. The `rave` command goes on the account's PATH.
  6. The modules of RAVE's Pythons are compiled (compile_python()).
  7. An account with a rave_data folder, of a RAVE installed without this program, gets the
     profile user.dcf for it, and its template brains are copied for this RAVE.
  8. The RAVE that was installed before, which the setup had put aside, is removed.
Only what RAVE cannot start without (1 to 3, and an R that starts) fails the install, with exit
status 1. The rest says what went wrong. The setup writes what this prints into its log.

Before an uninstall: takes the command off the PATH, and removes RAVE's cache.

installer/macos/scripts/build/postinstall does the same on a Mac. The build uses some of the
functions here: steps/check.py tries them on a scratch installation. Standard library only.

For trials, RAVE_ENVIRONMENT_KEY names another key of the account's registry than Environment,
which has its PATH."""

import hashlib
import os
import re
import shutil
import stat
import subprocess
import sys
import time
from pathlib import Path

# What the build writes in place of the folder RAVE will be installed in, which only the
# setup knows. PATH_LIST, in the conda folder, lists the files there that hold it.
PLACEHOLDER = r"C:\RAVE-INSTALL-ROOT"
PATH_LIST = "files-with-paths.txt"


def say(*words):
    print(*words, flush=True)


# ---- Files ----------------------------------------------------------------------

def path_forms(path):
    """The ways a file writes a Windows path: C:\\\\a (JSON, Python's strings), C:/a and C:\\a.
    The first one comes first: the last one is a part of it for a path of one folder."""
    path = str(path).replace("/", "\\")
    return [form.encode() for form in (path.replace("\\", "\\\\"), path.replace("\\", "/"), path)]


def write_file(file, data):
    """Writes `file` through another one beside it, so that it is never half written."""
    part = Path(file).with_name(".part")
    part.write_bytes(data)
    os.replace(part, file)


def long_path(path):
    """The path in the form that Windows' limit of 259 characters does not apply to."""
    path = os.path.abspath(path)
    return path if path.startswith("\\\\") else "\\\\?\\" + path


def remove_tree(path):
    """Removes a file or folder, read-only parts included. Never follows a junction. A virus
    scanner may still read a file that was just written, so it tries for a few seconds."""
    path = long_path(path)

    def writable(function, name, _):
        os.chmod(name, stat.S_IWRITE)
        function(name)

    problem = None
    for wait in (0, 0.5, 1, 2, 4):
        time.sleep(wait)
        try:
            if os.path.isdir(path):
                shutil.rmtree(path, onerror=writable)
            elif os.path.lexists(path):
                os.unlink(path)
        except OSError as error:
            problem = error
        if not os.path.lexists(path):
            return
    raise OSError(f"Cannot remove {path[4:]}: {problem}")


# ---- 1. The folder RAVE is in ---------------------------------------------------

def replace_path(file, old, new):
    """Writes the path `new` for `old` in a file, in each form. Returns how many places it changed."""
    data = Path(file).read_bytes()
    count = 0
    for before, after in zip(path_forms(old), path_forms(new)):
        count += data.count(before)
        data = data.replace(before, after)
    if count:
        write_file(file, data)
    return count


def complete_paths(root):
    """Puts the folder RAVE is installed in into the files that name it: the program of `rave`,
    whose first line names the Python it runs with, and conda's. Returns how many it changed."""
    files = [Path(root, "bin", "rave-script.py")]
    conda = Path(root, "ExternBin", "conda")
    if (conda / PATH_LIST).is_file():
        files += [conda / line for line in (conda / PATH_LIST).read_text(encoding="utf-8").splitlines()]
    return sum(replace_path(file, PLACEHOLDER, root) > 0 for file in files)


# ---- 2. The account's folders ---------------------------------------------------

def account_folders():
    """%LOCALAPPDATA% and %APPDATA% of the account, or their usual places."""
    home = Path(os.environ["USERPROFILE"], "AppData")
    return (Path(os.environ.get("LOCALAPPDATA") or home / "Local"),
            Path(os.environ.get("APPDATA") or home / "Roaming"))


def make_folders(files):
    """Makes the account's folders that are missing in its RAVE folder: for subject data, and
    for what RAVE's packages keep."""
    for folder in ("data/data_dir", "data/raw_dir", "data/bids_dir",
                   "UserPreferences/shared/data/R/threeBrain", "UserPreferences/shared/users"):
        Path(files, folder).mkdir(parents=True, exist_ok=True)


# ---- 3. The profile -------------------------------------------------------------

def complete_template(root, files, temporary):
    """Puts the real folders into the build's profile template, which has them as {root},
    {files} and {temp}. Returns the template's path."""
    template = Path(root, "current", "profile.dcf")
    folders = {"{root}": root, "{files}": files, "{temp}": temporary}
    text = re.sub("|".join(map(re.escape, folders)), lambda found: str(folders[found[0]]).replace("\\", "/"),
                  template.read_text(encoding="utf-8"))
    write_file(template, text.encode())
    return template


def programs_folder(profile):
    """Where a profile has RAVE's programs, from its build/root (<folder>/current); "" when it
    does not say."""
    found = re.search(r"^build/root:\s*(\S.*?)/current/?\s*$", Path(profile).read_text(encoding="utf-8"), re.MULTILINE)
    return found[1] if found else ""


def set_up_profile(template, profile):
    """Makes the profile from the template, or keeps the one that is there, with its paths into
    RAVE's programs changed when those have moved. R adds the fields it lacks (write_records())."""
    if not profile.exists():
        profile.parent.mkdir(parents=True, exist_ok=True)
        write_file(profile, template.read_bytes())
        say("Made the profile", profile)
        return
    say("Kept the profile", profile)
    old, new = programs_folder(profile), programs_folder(template)
    if old and old.lower() != new.lower():
        text = re.sub(re.escape(old) + "(?=/)", lambda _: new, profile.read_text(encoding="utf-8"), flags=re.IGNORECASE)
        write_file(profile, text.encode())
        say(f"RAVE's programs were in {old}, so the profile's paths into that folder name {new} now")


# ---- 4 and 7. What RAVE's R does ------------------------------------------------

# Arguments: the build's library, the profile's template, the profile, the build
RECORDS = r"""
args <- commandArgs(TRUE)
.libPaths(args[[1]], include.site = FALSE)
try({
  added <- ravemanager:::merge_profile_fields(args[[2]], args[[3]])
  cat(if (length(added)) c("Added to the profile:", added) else "The profile has every field", "\n")
})
try({
  id <- ravemanager:::read_build_record(args[[4]])[["BuildId"]]
  ravemanager:::write_updated_record(args[[4]], paste("RAVE installer", id))
  cat("Wrote the build's record of changes\n")
})
"""

# Arguments: the build's library, the profile, and the seconds after which no new copy starts
# and at which a running copy is stopped
OWN_RAVE = r"""
args <- commandArgs(TRUE)
.libPaths(c(args[[1]], .libPaths()))
result <- ravemanager:::vanilla_setup(args[[2]], start_within = as.numeric(args[[3]]), stop_at = as.numeric(args[[4]]))
writeLines(ravemanager:::vanilla_report(result))
"""


def run(words, seconds):
    """Runs a program; after so many seconds it is stopped, with what it started. Returns its exit
    status, or the words that say so."""
    child = subprocess.Popen([str(word) for word in words], stdin=subprocess.DEVNULL)
    try:
        return child.wait(seconds)
    except subprocess.TimeoutExpired:
        taskkill = Path(os.environ["SystemRoot"], "System32", "taskkill.exe")
        subprocess.run([taskkill, "/T", "/F", "/PID", str(child.pid)], stdout=subprocess.DEVNULL)
        child.kill()
        child.wait()
        return f"none: stopped after {seconds} s"


def run_r(root, code, *arguments, option="--vanilla", seconds=120):
    """Runs R code with RAVE's R for so many seconds at most. Whether it ended well; if not, that is
    only said."""
    rscript = Path(root, "ExternBin", "R", "bin", "x64", "Rscript.exe")
    status = run([rscript, option, "-e", code, *arguments], seconds)
    if status:
        say(f"R could not finish this (exit status {status})")
    return status == 0


# ---- 5. The PATH ----------------------------------------------------------------

def set_on_path(folder, there):
    """Puts a folder at the end of the account's PATH, or takes it off; everything else on it
    stays as it is written. Whether it changed something. The setup tells other programs."""
    import winreg

    key = os.environ.get("RAVE_ENVIRONMENT_KEY") or "Environment"

    def plain(entry):
        return os.path.normcase(os.path.expandvars(entry.strip().strip('"'))).rstrip("\\")

    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, key, access=winreg.KEY_READ | winreg.KEY_WRITE) as place:
        try:
            value, kind = winreg.QueryValueEx(place, "Path")
        except FileNotFoundError:
            value, kind = "", winreg.REG_EXPAND_SZ
        entries = value.split(";") if value else []
        others = [entry for entry in entries if plain(entry) != plain(str(folder))]
        if there == (len(others) < len(entries)):
            return False
        if there:
            others = [*value.rstrip(";").split(";"), str(folder)] if value else [str(folder)]
        if others:
            winreg.SetValueEx(place, "Path", 0, kind, ";".join(others))
        else:
            winreg.DeleteValue(place, "Path")
        return True


# ---- 6. Compiled Python files ----------------------------------------------------

def compile_python(root, seconds=600):
    """Makes the .pyc files of RAVE's Pythons, each with that Python. Python makes them itself when
    it first uses a module, but the launcher's Python runs with -B: it would compile the launcher's
    packages at every start. The build does not bring them, as each names the folder it was made in."""
    conda = Path(root, "ExternBin", "conda")
    environment = conda / "envs" / "rave-rpymat-conda-env"
    small = Path(root, "ExternBin", "python")
    for python, folders in ((small, [small / "Lib", Path(root, "current", "cli")]), (conda, [conda / "Lib"]),
                            (environment, [environment / "Lib"])):
        if not (python / "python.exe").is_file():
            continue  # left out
        started = time.monotonic()
        # 12 at the same time, however few processors there are: most of the time each waits for the
        # virus scanner, which looks into every new file. Status 1 says that a file is no valid
        # Python: some packages bring such ones, for their own tests.
        status = run([python / "python.exe", "-I", "-m", "compileall", "-qq", "-j", "12", *folders], seconds)
        if status in (0, 1):
            say(f"Compiled the modules of {python} ({time.monotonic() - started:.0f} s)")
        else:
            say(f"Could not compile the modules of {python} (exit status {status}): Python does it when it uses them")


# ---- All of it ------------------------------------------------------------------

def install(root):
    local, roaming = account_folders()
    files, build = local / "RAVE", root / "current"
    say("Completing RAVE's programs")
    say(f"{complete_paths(root)} files name {root} now")
    make_folders(files)
    template = complete_template(root, files, local / "Temp")
    profile = roaming / "RAVE" / "profiles" / "default.dcf"
    set_up_profile(template, profile)

    run_r(root, RECORDS, build / "library", template, profile, build)
    try:
        if set_on_path(root / "bin", True):
            say(f"Put {root / 'bin'} on the PATH of this account")
    except OSError as error:
        say(f"Could not put {root / 'bin'} on the PATH of this account: {error}")

    say("Compiling the modules of RAVE's Python")
    compile_python(root)

    say("Looking for an earlier RAVE of this account, and copying its template brains")
    if not run_r(root, OWN_RAVE, build / "library", profile, 240, 290, option="--no-init-file", seconds=300):
        say("To try again: rave profile vanilla")

    for old in root.parent.glob(root.name + ".old*"):
        say("Removing the RAVE that was installed before")
        try:
            remove_tree(old)
        except OSError as error:
            say(error)


def uninstall(root):
    set_on_path(root / "bin", False)
    # {temp}/tmp-rave-cache-{user_md5} in the profile
    account = hashlib.md5(os.getlogin().encode()).hexdigest()[:8]
    remove_tree(account_folders()[0] / "Temp" / f"tmp-rave-cache-{account}")


if __name__ == "__main__":
    # What this prints goes to the setup; names of folders may have any letter
    sys.stdout.reconfigure(encoding="utf-8")
    if sys.argv[1] == "--uninstall":
        uninstall(Path(sys.argv[2]))
    else:
        install(Path(sys.argv[1]))
