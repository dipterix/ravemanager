# NOTE: OS-specific
"""Stage check of the RAVE .deb build, after check.R. Like there, a check that fails fails the
build.

RAVE at /opt/rave is used as an account uses it, through /opt/rave/bin/rave, as root with a home
folder of its own under the build folder (<build>/check/home): no `rave` command used here refuses
root. First the steps of the .deb's postinst that the commands need are made: the profile
/opt/rave/profiles/rave.dcf, copied from the build's profile.dcf, and the data folders
data/data_dir, raw_dir and bids_dir. Everything the check adds below /opt/rave is removed at the
end, also when a check fails, so that stage deb packs what the build made.

  version       rave --version
  info          rave info
  python        rave configure python; a build without antspyx (arm64) may fail only for ants
  launcher      rave launcher --no-browser answers on the URL that it prints within 180 s, ends on
                SIGINT (as systemd stops the launcher service) and takes along what it started
  session       check/session.R through `rave run Rscript --vanilla`, which applies RAVE's profile:
                R's packages, plots and HTTPS, and Python through rpymat, in both orders (r-first,
                py-first; Decision 22)
  modules       check/modules.R the same way: every module of validate_python()'s list
  registration  check/registration.R the same way, on amd64 only: SyN and Affine registrations
                through rpyANTs
  changes       none of them changed a file of the programs (the build, ExternBin, bin, current,
                site-library), or of the shared data but where RAVE keeps template brains
                (R/threeBrain)

The first four run offline (a dead proxy); the session, module and registration checks reach
cloud.r-project.org over HTTPS, as the planning test T3h did. Records CheckedAt in
state/check.dcf."""

import os
import re
import shutil
import signal
import subprocess
import sys
import time

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (fail, group_members, read_state, remove_tree, say, snapshot, step, try_page,  # noqa: E402
                     write_state)

# A command that runs longer is stopped, with what it started
TIMEOUT = 1800
PROXIES = ("http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")

build = step()
roots = build.roots
state = read_state(build.dir)
left_out = [name for name in state.get("PythonLeftOut", "none").split(",") if name and name != "none"]
skipped_modules = ["ants"] if "antspyx" in left_out else []
rave = roots.bin / "rave"
scripts = build.checkout / "installer" / "linux" / "steps" / "check"
work = build.dir / "check"
home = work / "home"
problems = []
summary = []

# The account's variables: nothing of the build's (RAVE_BUILD_DIR would send `rave` to the build
# folder), and no proxy offline but a dead one, which localhost bypasses
account = {"PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME": str(home),
           "USER": "root", "LOGNAME": "root", "LANG": "C.UTF-8", "TMPDIR": str(work / "tmp"),
           "PYTHONDONTWRITEBYTECODE": "1", **({"TZ": os.environ["TZ"]} if os.environ.get("TZ") else {})}
online = {**account, **{name: os.environ[name] for name in (*PROXIES, "no_proxy", "NO_PROXY") if name in os.environ}}
offline = {**account, **{name: "http://127.0.0.1:9" for name in PROXIES},
           "no_proxy": "localhost,127.0.0.1,::1", "NO_PROXY": "localhost,127.0.0.1,::1"}


def report(found, title):
    """Logs what a check found, and keeps that it failed."""
    if found:
        problems.append(title)
        say(f"{title} ({len(found)}):", *found[:40], sep="\n  ")
        if len(found) > 40:
            say(f"  and {len(found) - 40} more")


def run_rave(name, words, variables, accept=None):
    """Runs `rave <words>` with its output in a log of its own, which is then copied into this
    one. It runs in a process group of its own; what is left of that group when it ends, or
    after TIMEOUT seconds, is killed. `accept` may turn a failure that this build expects into
    a pass: it gets the output and returns the summary's text, or None. Returns the output."""
    log = build.logs / f"check-{re.sub(r'[^A-Za-z0-9]+', '-', name)}.log"
    say(f"== rave {' '.join(map(str, words))} (log: {log})")
    started = time.monotonic()
    with open(log, "w", encoding="utf-8") as out:
        process = subprocess.Popen([str(rave), *map(str, words)], stdin=subprocess.DEVNULL, stdout=out,
                                   stderr=subprocess.STDOUT, env=variables, cwd=home, start_new_session=True)
        try:
            status = process.wait(TIMEOUT)
        except subprocess.TimeoutExpired:
            status = None
        left = group_members(process.pid)
        for pid in left:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        process.wait()
    took = round(time.monotonic() - started)
    said = log.read_text(encoding="utf-8", errors="replace")
    say(said.rstrip())
    if left:
        say(f"Killed what it left running: {', '.join(map(str, left))}")
    if status == 0:
        summary.append(f"{name}: passed ({took} s)")
    elif status is not None and accept and accept(said):
        summary.append(f"{name}: {accept(said)} ({took} s)")
    else:
        problems.append(name)
        summary.append(f"{name}: failed, " + (f"it did not end within {TIMEOUT} s" if status is None
                                               else f"exit status {status}") + f" ({took} s)")
    return said


def only_ants(said):
    """`rave configure python` in a build without antspyx: it may fail for ants alone."""
    found = re.findall(r"Python for RAVE is incomplete: (.+?) cannot be imported", said)
    if skipped_modules and found and [name.strip() for name in found[-1].split(",")] == skipped_modules:
        return "passed, but for ants, which this build does not have (antspyx is left out on this processor)"
    return None


def look():
    """What may not change: the programs, and the shared data that RAVE brings."""
    found = {}
    for name, folder in (("build", roots.build), ("pandoc", roots.pandoc), ("conda", roots.conda),
                         ("nodejs", roots.nodejs), ("bin", roots.bin), ("site-library", roots.site_library)):
        found.update({f"{name}/{path}": info for path, info in snapshot(folder).items()})
    found.update({f"shared/{path}": info for path, info in snapshot(roots.shared, skip=["R/threeBrain"]).items()})
    for link in (roots.current, roots.r):
        found[link.name] = ("link", os.readlink(link)) if os.path.islink(link) else ("missing",)
    return found


def tidy(before):
    """Removes what the check added below /opt/rave."""
    added = sorted(set(snapshot(build.root)) - set(before))
    removed = []
    for path in added:
        if not any(path.startswith(top + "/") for top in removed):
            remove_tree(build.root / path)
            removed.append(path)
    if removed:
        say("Removed what the check added below", build.root, *removed, sep="\n  ")


for needed in (rave, roots.build / "profile.dcf", roots.conda / "bin" / "python"):
    if not os.path.lexists(needed):
        fail(f"{needed} is missing: run stage info (and the stages before it) first.")
if not (scripts / "session.R").is_file():
    fail(f"{scripts / 'session.R'} is missing.")
remove_tree(work)
for folder in (home, work / "tmp"):
    folder.mkdir(parents=True)

everything = snapshot(build.root)
try:
    # The steps of the postinst that the commands need
    profile = roots.profiles / "rave.dcf"
    if not profile.exists():
        roots.profiles.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(roots.build / "profile.dcf", profile)
        say(f"Copied {roots.build / 'profile.dcf'} to {profile}, as the postinst does")
    for name in ("data_dir", "raw_dir", "bids_dir"):
        (roots.data / name).mkdir(parents=True, exist_ok=True)
    before = look()

    run_rave("version", ["--version"], offline)
    run_rave("info", ["info"], offline)
    run_rave("python", ["configure", "python"], offline, accept=only_ants)

    log = build.logs / "check-launcher.log"
    say(f"== rave launcher --no-browser (log: {log})")
    problem, seconds = try_page([rave, "launcher", "--no-browser"], log,
                                lambda said: (re.findall(r"^URL: (\S+)", said, re.MULTILINE) or [None])[-1],
                                cwd=home, env=offline)
    if problem:
        problems.append("launcher")
        say("The end of its log:", *log.read_text(encoding="utf-8", errors="replace").splitlines()[-40:],
            sep="\n  ")
    summary.append(f"launcher: {problem or f'HTTP 200 after {seconds} s, and it ended on SIGINT'}")

    for order in ("r-first", "py-first"):
        run_rave(f"session {order}", ["run", "Rscript", "--vanilla", scripts / "session.R", order, *skipped_modules],
                 online)
    run_rave("modules", ["run", "Rscript", "--vanilla", scripts / "modules.R", *skipped_modules], online)
    if build.arch == "amd64" and not skipped_modules:
        run_rave("registration", ["run", "Rscript", "--vanilla", scripts / "registration.R"], online)
    else:
        summary.append(f"registration: not run, as this build for {build.arch} has no antspyx")

    after = look()
    changed = sorted(path for path in {**before, **after} if before.get(path) != after.get(path))
    report(changed, "Files of the programs or of the shared data that changed while RAVE ran")
    summary.append(f"changes: {len(changed)} files")
finally:
    tidy(everything)

say("== Summary", *summary, sep="\n")
if problems:
    fail(f"Failed: {', '.join(problems)}.")
remove_tree(work)
write_state(build.dir, "check", CheckedAt=int(time.time()))
