# NOTE: OS-specific
# Every function in this file serves the install test of the Linux .deb.
"""The install test of the RAVE .deb (Expected results 15-17, 19 and 20).

    python3 installer/linux/install_test.py --deb <file.deb> --account <name>
        [--other-account <name>] [--skip <step>,...]

Runs as root, on an Ubuntu 24.04 with systemd that has CRAN's R repository (INSTALL.md):
in the container of docker/Dockerfile.install (`docker.py install-test`), or with sudo on
a clean GitHub runner. Python's standard library only.

The steps, in this order; each prints PASS or FAIL lines with the reason, and the test goes
on after a failure where the later steps can still run. The exit status is 1 when anything
failed (2 for wrong options).
  install  as INSTALL.md says: the .deb is copied into the account's ~/Downloads, and root
           runs apt install -y ./<file> in that folder; what apt prints goes into this
           output in full. Then: CRAN's R, /usr/bin/rave, the profile, the data folders,
           UPDATED, curl and dbus-user-session installed (Depends; the image of docker.py
           has neither), the access of Decisions 10 and 12; nothing of RAVE runs. When
           dbus-user-session is not installed before, no user manager of the accounts may
           run before apt installs it, because such a user manager would have no user bus.
  load     every package of the build's library loads, as the account, in one R that
           rave run starts (so that the profile applies), as stage check loads them; every
           namespace that this R loaded comes from that library or is R's own base or
           recommended package
  version  rave --version names the .deb's build; plain Rscript of the account (without
           rave, no change of .libPaths()) finds ravemanager at /usr/lib/R/site-library
           with its RAVE-INSTALLER, and that folder is the .deb's link to
           /opt/rave/site-library/ravemanager, the copy that rave update refreshes
           (Decision 19)
  service  lingering for the account (root turns it on), then rave service enable as the
           account; the address it prints answers within 30 seconds (the launcher writes
           the record that rave service waits for just before its web server answers).
           The same for --other-account.
  session  a real session: rave job start --type=rave_session, rave job wait; its address
           answers. Prints, for the job runner, the session's processes and its R, and the
           launcher's processes, whether the marker of the maintainer scripts
           (SESSION_MARKER in the installed preinst) is in their /proc/<pid>/environ, with
           what is there of RAVE_LIB_PATH, R_LIBS and RAVE_PKG_PROFILE. Then a second
           session, which the account's launcher starts inside its service, as the page's
           New session does (POST apps/start/): it answers, and its R runs in a scope of
           its own, outside rave-launcher.service (Expected results 6 and 17).
  refuse   the check for running sessions and jobs of the installed preinst and prerm
           (their own SESSION_MARKER and rave_processes(), run alone, so that nothing is
           stopped or removed) finds the session's processes; apt-get install --reinstall
           is refused while the session runs; the installed version stays, the launchers
           run again, the session still answers. Then apt-get remove -y rave is refused
           too: rave stays installed, and the launchers answer. The removal runs only when
           the prerm's check finds the session; otherwise apt would remove RAVE, so the
           check counts as failed and the removal is skipped.
  restart  rave service restart: a new launcher process that answers (within 30 seconds,
           as in step service); both sessions still answer, and the R of the launcher's
           session runs on, outside rave-launcher.service; the restarted launcher lists
           both sessions as running in its Sessions table (Expected result 6)
  stop     rave job stop ends both sessions
  upgrade  apt-get install --reinstall while the launchers run: each is stopped and
           started again (a new process), and answers; the lines that this reinstall
           added to /var/log/rave-install.log say so
  python   rave install pip-tomli-w puts tomli_w into RAVE's Python; rave install
           py-tomli-w stops with the message of Decision 4
  sysreqs  Decision 24, with libxml2-dev removed: rave install r-xml2 in a terminal
           (script) with the answer s prints the sudo apt-get command and stops; without
           a terminal it prints the list and installs xml2
  remove   apt-get remove: the launchers stopped and disabled, the programs gone, the
           accounts' files kept. Before it, the test writes the account into
           /run/rave-launchers, as an installation that ended before its postinst leaves
           that file; the removal removes the file and logs which launchers it listed.
  purge    apt-get purge, with a folder that the test made in /opt/rave first, as an
           administrator might: /opt/rave then holds only data/, UserPreferences/ and that
           folder; apt shows that purge kept that folder, and a command that removes only
           data/ and UserPreferences/
  log      /var/log/rave-install.log has the lines of all four maintainer scripts

The accounts run their commands through runuser, with a clean environment, in their home,
with XDG_RUNTIME_DIR=/run/user/<uid>, as after a login. The account must be an
administrator (Decision 10): when it is not in the group sudo, the test adds it. The other
account (optional) is an ordinary one, outside the group sudo. --skip leaves steps out, for
example load,python,sysreqs with a stand-in package that has no R packages.
"""

import argparse
import http.cookiejar
import json
import os
import pwd
import grp
import re
import shutil
import stat
import subprocess
import sys
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path("/opt/rave")
UNIT = "rave-launcher.service"
LOG = Path("/var/log/rave-install.log")
# The launchers that an installation stopped, for its postinst (REMEMBERED of
# debian/common.sh)
REMEMBERED = Path("/run/rave-launchers")
PREINST = Path("/var/lib/dpkg/info/rave.preinst")
# The Python of RAVE's environment, as the launcher file finds it
PYTHON = ROOT / "ExternBin" / "conda" / "bin" / "python"
PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
STEPS = ["install", "load", "version", "service", "session", "refuse", "restart", "stop", "upgrade", "python",
         "sysreqs", "remove", "purge", "log"]
# A small package of pure Python, which RAVE's Python does not have
PIP_PACKAGE, PIP_MODULE = "tomli-w", "tomli_w"
APT_ENV = {**os.environ, "DEBIAN_FRONTEND": "noninteractive"}
# NOTE: OS-specific
# Ubuntu packages that the .deb's Depends must bring (Decision 14); the image of
# docker.py install-test has neither (docker/Dockerfile.install)
BROUGHT = ("curl", "dbus-user-session")
# Decision 19: plain R of an account, started without rave, prints the folder where it
# finds ravemanager (the link that the .deb ships) and whether its RAVE-INSTALLER is there
SITE_COPY = "/usr/lib/R/site-library/ravemanager"
SITE_CODE = 'cat(find.package("ravemanager"), file.exists(system.file("RAVE-INSTALLER", package = "ravemanager")))'
# The start of every line that the R code of step load prints for the test
LOAD_TAG = "RAVE-LOAD-CHECK"


class Stop(Exception):
    """A failure after which no later step can run."""


def run(words, timeout=3600, env=None, **options):
    """(exit status, what it printed: stdout and stderr together) of a program run as root."""
    try:
        done = subprocess.run([str(word) for word in words], stdin=options.pop("stdin", subprocess.DEVNULL),
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
                              timeout=timeout, env=env, **options)
    except subprocess.TimeoutExpired as late:
        output = late.stdout.decode(errors="replace") if isinstance(late.stdout, bytes) else (late.stdout or "")
        return 124, output + f"\n(stopped after {timeout} s)"
    return done.returncode, done.stdout


def tail(text, count=30):
    lines = text.replace("\r", "").splitlines()
    return "\n".join(lines[-count:])


def http_status(address):
    """The HTTP status of a page on this computer, after redirects; 0 when nothing answers."""
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(address, timeout=10) as page:
            return page.status
    except urllib.error.HTTPError as error:
        return error.code
    except Exception:
        return 0


def fetch(opener, request):
    """(HTTP status, text of the answer) of `request` (an address or a Request); 0 and ""
    when nothing answers."""
    try:
        with opener.open(request, timeout=30) as answer:
            return answer.status, answer.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode("utf-8", "replace")
    except OSError:
        return 0, ""


def launcher_post(url, path, fields):
    """(HTTP status, text of the answer) of a form that a page of launcher 2 at `url` sends
    to <url><path>, as installer/tests/linux/launcher_http.py sends it: first the page
    apps/, which gives the CSRF cookie and the token, then the fields with that token. A
    request from this computer is the launcher's owner (launcher/auth.py), who needs no
    password."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                         urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    status, page = fetch(opener, urllib.parse.urljoin(url, "apps/"))
    token = re.search(r'<meta name="csrf-token" content="([^"]+)"', page)
    if status != 200 or token is None:
        return status, f"The page {url}apps/ gave no CSRF token (HTTP {status})."
    request = urllib.request.Request(urllib.parse.urljoin(url, path),
                                     data=urllib.parse.urlencode(fields).encode("utf-8"),
                                     headers={"X-CSRFToken": token[1]})
    return fetch(opener, request)


def launcher_toasts(url):
    """The messages that launcher 2 at `url` has shown (the toasts of its page state/), one
    per line, such as why a start failed."""
    status, text = fetch(urllib.request.build_opener(urllib.request.ProxyHandler({})),
                         urllib.parse.urljoin(url, "state/?after=0"))
    try:
        toasts = json.loads(text)["toasts"]
    except (ValueError, KeyError, TypeError):
        return f"{url}state/ answered HTTP {status}: {text[:500]}"
    return "\n".join(f"{toast.get('level')}: {toast.get('text')}" for toast in toasts) or "The launcher showed no message."


def wait_until(test, seconds, step=0.5):
    """Whether test() became true within `seconds`."""
    end = time.monotonic() + seconds
    while True:
        if test():
            return True
        if time.monotonic() >= end:
            return False
        time.sleep(step)


def answers_within(url, seconds):
    """(whether the page at `url` answered with HTTP 200 within `seconds`, its last HTTP
    status)."""
    last = {}

    def answered():
        last["status"] = http_status(url)
        return last["status"] == 200

    return wait_until(answered, seconds), last["status"]


def session_rows(url, jobs):
    """The rows of the Sessions table of launcher 2 at `url` (its page state/?tables=1, as
    the page fetches it) for the session jobs `jobs`: ({job: the HTML of its row}, ""), or
    ({}, why the page gave no table)."""
    status, text = fetch(urllib.request.build_opener(urllib.request.ProxyHandler({})),
                         urllib.parse.urljoin(url, "state/?tables=1"))
    try:
        table = json.loads(text)["sessions_html"]
    except (ValueError, KeyError, TypeError):
        return {}, f"{url}state/?tables=1 answered HTTP {status}: {text[:300]}"
    rows = {}
    for row in re.findall(r"<tr[\s>].*?</tr>", table, re.DOTALL):
        for job in jobs:
            if f'data-launcher-job="{job}"' in row:
                rows[job] = row
    return rows, ""


def read_fields(path):
    """The fields of a one-record DCF file (job.dcf, launcher.dcf); {} when it cannot be read."""
    fields = {}
    try:
        lines = Path(path).read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return fields
    for line in lines:
        name, colon, value = line.partition(":")
        if colon and name and not name[0].isspace():
            fields[name] = value.strip()
    return fields


def dpkg_status(package="rave"):
    """dpkg's status and version of a package, such as "install ok installed 2026.12.0"."""
    code, output = run(["dpkg-query", "-W", "-f=${Status} ${Version}", package])
    return output.strip() if code == 0 else "not known"


# NOTE: OS-specific
def log_size():
    """The size of /var/log/rave-install.log in bytes; 0 when there is none."""
    try:
        return LOG.stat().st_size
    except OSError:
        return 0


# NOTE: OS-specific
def log_after(offset):
    """The lines of /var/log/rave-install.log after its first `offset` bytes."""
    try:
        with LOG.open("rb") as handle:
            handle.seek(offset)
            return handle.read().decode("utf-8", errors="replace").splitlines()
    except OSError:
        return []


def session_marker():
    """SESSION_MARKER of the installed preinst (debian/common.sh), the one place that defines it."""
    try:
        found = re.search(r"^SESSION_MARKER='([^']*)'", PREINST.read_text(encoding="utf-8"), re.M)
    except OSError:
        found = None
    return found[1] if found else ""


def environ(pid):
    """The variables a process started with, from /proc/<pid>/environ (a change that the
    process makes later, such as R's Sys.setenv(), does not show there); None when the
    process has ended, a zombie included."""
    try:
        state = Path(f"/proc/{pid}/stat").read_text(errors="replace").rsplit(")", 1)[1].split()[0]
        data = Path(f"/proc/{pid}/environ").read_bytes()
    except (OSError, IndexError):
        return None
    if state == "Z":
        return None
    return [item.decode(errors="replace") for item in data.split(b"\0") if item]


def command_line(pid):
    try:
        return Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace").strip()
    except OSError:
        return ""


# NOTE: OS-specific
def cgroup(pid):
    """The control group of a process: the line 0:: of /proc/<pid>/cgroup (cgroup v2),
    else the whole file on one line; "" when the process has ended."""
    try:
        lines = Path(f"/proc/{pid}/cgroup").read_text(errors="replace").splitlines()
    except OSError:
        return ""
    found = [line[3:] for line in lines if line.startswith("0::")]
    return found[0] if found else " ".join(lines)


def parents():
    """{pid: parent pid} of every process, from /proc/<pid>/stat."""
    found = {}
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            try:
                fields = Path(f"/proc/{entry}/stat").read_text(errors="replace").rsplit(")", 1)[1].split()
                found[int(entry)] = int(fields[1])
            except (OSError, IndexError, ValueError):
                pass
    return found


def descendants(pid):
    """The processes below `pid`, its own process first when it runs."""
    table = parents()
    found = [pid] if pid in table else []
    for parent in found:
        found += [child for child, above in table.items() if above == parent and child not in found]
    return found


def is_r(pid):
    """Whether the process runs R's own program (R_HOME/bin/exec/R)."""
    try:
        return os.path.basename(os.readlink(f"/proc/{pid}/exe")) == "R"
    except OSError:
        return False


# NOTE: OS-specific
def load_code(library):
    """The R code of step load: the load check of stage check (.check_loads_code in
    installer/common/R/helpers.R) for the folder `library`. In one R, loadNamespace() of
    every package folder of the library; then where every loaded namespace comes from. It
    prints its findings instead of saving them: "<LOAD_TAG> <packages> <failed>
    <foreign>", then a line "<LOAD_TAG>-FAILED <package> does not load: <error>" for each
    package that does not load and "<LOAD_TAG>-FOREIGN <namespace> was loaded from
    outside the library: <folder>" for each namespace from elsewhere. R's messages keep
    plain quotes (useFancyQuotes), so that what it prints is ASCII."""
    return "\n".join([
        "options(useFancyQuotes = FALSE)",
        f"lib <- normalizePath({json.dumps(str(library))})",
        "r_library <- normalizePath(.Library)",
        "pkgs <- sort(list.dirs(lib, full.names = FALSE, recursive = FALSE), method = 'radix')",
        "pkgs <- pkgs[file.exists(file.path(lib, pkgs, 'DESCRIPTION'))]",
        "failed <- character()",
        "for (pkg in pkgs) {",
        "  msg <- tryCatch({",
        "    suppressPackageStartupMessages(loadNamespace(pkg))",
        "    ''",
        "  }, error = function(e) paste(conditionMessage(e), collapse = ' '))",
        "  if (nzchar(msg)) failed[[pkg]] <- msg",
        "}",
        "base_rec <- rownames(utils::installed.packages(r_library, priority = c('base', 'recommended'),",
        "                                               noCache = TRUE))",
        "foreign <- character()",
        "# base has no path in its namespace information; it is always R's own",
        "for (ns in setdiff(loadedNamespaces(), 'base')) {",
        "  path <- tryCatch(normalizePath(getNamespaceInfo(ns, 'path')), error = function(e) NA_character_)",
        "  from <- dirname(path)",
        "  ok <- !is.na(path) && (identical(from, lib) || (identical(from, r_library) && ns %in% base_rec))",
        "  if (!ok) foreign[[ns]] <- path",
        "}",
        "one_line <- function(text) gsub('[[:space:]]+', ' ', text)",
        f"cat(sprintf('{LOAD_TAG} %d %d %d\\n', length(pkgs), length(failed), length(foreign)))",
        "for (pkg in names(failed)) {",
        f"  cat(sprintf('{LOAD_TAG}-FAILED %s does not load: %s\\n', pkg, one_line(failed[[pkg]])))",
        "}",
        "for (ns in names(foreign)) {",
        f"  cat(sprintf('{LOAD_TAG}-FOREIGN %s was loaded from outside the library: %s\\n', ns, foreign[[ns]]))",
        "}",
    ])


class InstallTest:
    def __init__(self, options):
        self.deb = Path(options.deb).resolve()
        self.account = options.account
        self.other = options.other_account
        self.skip = {name.strip() for name in (options.skip or "").split(",") if name.strip()}
        self.failed = []
        self.version = ""
        self.r_minor = ""
        self.urls = {}
        self.job = ""
        self.session_url = ""
        self.session_pids = []
        # The second session, which the account's launcher starts inside its service
        self.launcher_job = ""
        self.launcher_session_url = ""
        self.launcher_session_pids = []
        self.launcher_session_r = []
        self.started = time.strftime("%Y-%m-%d %H:%M:%S")

    # ---- Reporting -------------------------------------------------------------------

    def check(self, step, ok, what, detail="", lines=30):
        """Prints PASS or FAIL for `what`; with a failure also `detail` (what a program
        printed): its last `lines` lines, or all of it when `lines` is None."""
        print(f"{'PASS' if ok else 'FAIL'} {step}: {what}", flush=True)
        if not ok:
            self.failed.append(f"{step}: {what}")
            if detail:
                shown = tail(detail, lines) if lines else detail.replace("\r", "")
                print("\n".join(f"    {line}" for line in shown.splitlines()), flush=True)
        return ok

    def info(self, step, text):
        print(f"INFO {step}: {text}", flush=True)

    # ---- Accounts --------------------------------------------------------------------

    def accounts(self):
        """The accounts whose launcher the test runs."""
        return [self.account] + ([self.other] if self.other else [])

    def as_account(self, account, words, timeout=900, input=None):
        """(exit status, output) of a program run by `account` through runuser, in its home,
        with a clean environment as after a login."""
        user = pwd.getpwnam(account)
        variables = [f"HOME={user.pw_dir}", f"USER={account}", f"LOGNAME={account}",
                     f"SHELL={user.pw_shell or '/bin/sh'}", f"PATH={PATH}", "LANG=C.UTF-8",
                     f"XDG_RUNTIME_DIR=/run/user/{user.pw_uid}",
                     f"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{user.pw_uid}/bus"]
        words = ["runuser", "-u", account, "--", "env", "-i", *variables, *words]
        if input is None:
            return run(words, timeout=timeout, cwd=user.pw_dir)
        try:
            done = subprocess.run(words, input=input, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                  errors="replace", timeout=timeout, cwd=user.pw_dir)
        except subprocess.TimeoutExpired:
            return 124, f"(stopped after {timeout} s)"
        return done.returncode, done.stdout

    def user_systemctl(self, account, *words):
        """(exit status, output) of systemctl for the account's user manager, run by root."""
        return run(["systemctl", "--user", "-M", f"{account}@", *words], timeout=120)

    def launcher(self, account):
        """The launcher service of an account: (ActiveState, MainPID, the URL of its record)."""
        code, output = self.user_systemctl(account, "show", UNIT, "--property=ActiveState", "--property=MainPID")
        state = dict(line.partition("=")[::2] for line in output.splitlines() if "=" in line) if code == 0 else {}
        home = pwd.getpwnam(account).pw_dir
        record = read_fields(Path(home, ".local", "state", "RAVE", "Logs", "Launcher", "launcher.dcf"))
        main = state.get("MainPID", "0")
        url = record.get("URL", "") if record.get("Pid") == main else ""
        return state.get("ActiveState", ""), main, url

    def launcher_answers(self, account, seconds=90):
        """Waits for the account's launcher to run and answer; returns (MainPID, URL) or ("", "")."""
        found = {}

        def answers():
            state, main, url = self.launcher(account)
            found.update(main=main, url=url)
            return state == "active" and url and http_status(url) == 200

        if wait_until(answers, seconds, 1):
            return found["main"], found["url"]
        return "", ""

    # NOTE: OS-specific
    def service_evidence(self, account):
        """What systemd says of the account's launcher service: the evidence when the
        launcher does not answer."""
        _, status = self.user_systemctl(account, "status", UNIT, "--no-pager", "--full", "--lines=20")
        return f"systemctl --user -M {account}@ status {UNIT}:\n{status}"

    # NOTE: OS-specific
    def launcher_evidence(self, account):
        """What systemd says of the account's launcher service, and what rave says of the
        launcher's session job: the evidence when that session did not outlive a restart."""
        _, job = self.as_account(account, ["rave", "job", "show", self.launcher_job], timeout=300) \
            if self.launcher_job else (0, "")
        return f"{self.service_evidence(account)}\nrave job show {self.launcher_job}:\n{job}"

    def log_since_start(self):
        """The lines of /var/log/rave-install.log written since the test started."""
        try:
            lines = LOG.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            return []
        return [line for line in lines if line[:19] >= self.started]

    # ---- Steps -----------------------------------------------------------------------

    # NOTE: OS-specific
    def step_install(self):
        step = "install"
        code, output = run(["dpkg-deb", "-f", self.deb, "Version", "Depends"])
        fields = dict(line.partition(": ")[::2] for line in output.splitlines() if ": " in line)
        self.version = fields.get("Version", "")
        found = re.search(r"r-base-core \(>= (\d+\.\d+)\.0\)", fields.get("Depends", ""))
        self.r_minor = found[1] if found else ""
        if not self.check(step, code == 0 and self.version and self.r_minor,
                          f"{self.deb.name}: version {self.version}, for R {self.r_minor}", output):
            raise Stop()
        for account in self.accounts():
            try:
                pwd.getpwnam(account)
            except KeyError:
                self.check(step, False, f"the account {account} exists")
                raise Stop()
        if self.account not in grp.getgrnam("sudo").gr_mem:
            code, output = run(["usermod", "-aG", "sudo", self.account])
            self.check(step, code == 0, f"{self.account} joins the group sudo, as RAVE's administrators (Decision 10)",
                       output)
        if self.other and self.other in grp.getgrnam("sudo").gr_mem:
            self.info(step, f"{self.other} is in the group sudo, so it is not an ordinary account")

        # Decision 14: the .deb's Depends bring curl and dbus-user-session
        before = {name: dpkg_status(name).startswith("install ok installed") for name in BROUGHT}
        self.info(step, "before the installation: " +
                  "; ".join(f"{name} {'is' if there else 'is not'} installed" for name, there in before.items()))
        if not before["dbus-user-session"]:
            # A user manager that started before dbus-user-session was installed has no user
            # bus until it restarts, so root could not reach its services
            for account in self.accounts():
                uid = pwd.getpwnam(account).pw_uid
                _, state = run(["systemctl", "is-active", f"user@{uid}.service"], timeout=60)
                self.check(step, state.strip() != "active",
                           f"no user manager of {account} runs before apt installs dbus-user-session "
                           f"(user@{uid}.service: {state.strip() or 'unknown'})")

        code, output = run(["apt-get", "update"], env=APT_ENV)
        self.check(step, code == 0, "apt-get update", output)
        folder, name = self.downloaded(step)
        # As INSTALL.md says: in the folder that holds the file, apt install ./<file> as root
        words = ["apt", "install", "-y", f"./{name}"]
        code, output = run(words, env=APT_ENV, cwd=folder)
        self.info(step, f"what {' '.join(words)} in {folder} printed (exit status {code}):")
        print("\n".join(f"    {line}" for line in output.splitlines()), flush=True)
        # apt prints this note only when its output goes to a terminal (seen with apt 2.8.4 of
        # Ubuntu 24.04); here it goes to a pipe
        self.info(step, "apt printed the note that the download is performed unsandboxed as root: "
                        f"{'yes' if 'unsandboxed' in output.lower() else 'no'} (apt's output went to a pipe, "
                        "not to a terminal)")
        if not self.check(step, code == 0, f"{' '.join(words)} in {folder}"):
            raise Stop()
        status = dpkg_status()
        self.check(step, status == f"install ok installed {self.version}", f"dpkg has rave {self.version} installed",
                   status)
        for package in BROUGHT:
            status = dpkg_status(package)
            self.check(step, status.startswith("install ok installed"),
                       f"{package} is installed ({'it was before' if before[package] else 'apt installed it for rave'}: "
                       f"{status})")
        r_version = dpkg_status("r-base-core").rpartition(" ")[2]
        self.check(step, r_version.startswith(self.r_minor + "."), f"CRAN's R {self.r_minor} is installed "
                   f"(r-base-core {r_version})")
        build = ROOT / f"r{self.r_minor}"
        self.check(step, os.path.realpath("/usr/bin/rave") == str(build / "bin" / "rave"),
                   f"/usr/bin/rave leads to {build / 'bin' / 'rave'}", os.path.realpath("/usr/bin/rave"))
        for path in [ROOT / "profiles" / "rave.dcf", build / "UPDATED", ROOT / "UserPreferences" / "shared" / "users",
                     *[ROOT / "data" / name for name in ("data_dir", "raw_dir", "bids_dir")]]:
            self.check(step, path.exists(), f"the postinst made {path}")
        code, output = run(["getfacl", "-p", build / "library"])
        self.check(step, code == 0 and "default:group:sudo:rwx" in output,
                   f"{build / 'library'} has the default ACL of the group sudo", output)
        running = [pid for pid in parents() if "/opt/rave/" in command_line(pid)]
        self.check(step, not running, "nothing of RAVE runs after the installation",
                   "\n".join(f"{pid}: {command_line(pid)}" for pid in running))
        self.access_checks(step, build)

    # NOTE: OS-specific
    def downloaded(self, step):
        """Copies the .deb into the account's ~/Downloads, where a browser saves a download:
        the folder and the copy belong to the account, and the home folder keeps its mode
        (750 on Ubuntu 24.04). Gives (the folder, the file's name)."""
        user = pwd.getpwnam(self.account)
        folder = Path(user.pw_dir, "Downloads")
        copy = folder / self.deb.name
        try:
            if not folder.is_dir():
                folder.mkdir(mode=0o755)
                os.chown(folder, user.pw_uid, user.pw_gid)
            if copy.resolve() != self.deb:
                shutil.copyfile(self.deb, copy)
            os.chown(copy, user.pw_uid, user.pw_gid)
            os.chmod(copy, 0o644)
        except OSError as error:
            self.check(step, False, f"the .deb is copied into {folder}, for {self.account}: {error}")
            raise Stop()
        mode = stat.S_IMODE(os.stat(user.pw_dir).st_mode)
        self.info(step, f"the .deb is in {folder}, which belongs to {self.account}; the home folder {user.pw_dir} "
                        f"has mode {mode:o}")
        return folder, copy.name

    def access_checks(self, step, build):
        """Decision 10: the administrator writes in the build's library, an ordinary account
        does not. Decision 12: what one account writes in the data folders, another changes."""
        probe = build / "library" / ".rave-install-test"
        code, output = self.as_account(self.account, ["touch", probe], timeout=60)
        self.check(step, code == 0, f"{self.account} (group sudo) can write in {build / 'library'}", output)
        self.as_account(self.account, ["rm", "-f", probe], timeout=60)
        if not self.other:
            return
        code, _ = self.as_account(self.other, ["touch", probe], timeout=60)
        self.check(step, code != 0, f"{self.other} (not in group sudo) cannot write in {build / 'library'}")
        run(["rm", "-f", probe])
        shared = ROOT / "data" / "data_dir" / ".rave-install-test"
        code, output = self.as_account(self.other, ["sh", "-c", f"echo one > '{shared}'"], timeout=60)
        self.check(step, code == 0, f"{self.other} can write in {shared.parent}", output)
        code, output = self.as_account(self.account, ["sh", "-c", f"echo two >> '{shared}' && rm '{shared}'"],
                                       timeout=60)
        self.check(step, code == 0, f"{self.account} can change and remove what {self.other} wrote there", output)

    # NOTE: OS-specific
    def step_load(self):
        """Every package of the build's library loads in one R that rave run starts as the
        account, so that the profile applies, as stage check loads them."""
        step = "load"
        library = ROOT / f"r{self.r_minor}" / "library"
        code, output = self.as_account(self.account, ["rave", "run", "Rscript", "-e", load_code(library)],
                                       timeout=1800)
        summary = re.search(rf"^{LOAD_TAG} (\d+) (\d+) (\d+)$", output, re.M)
        if not summary:
            self.check(step, False, f"the load check of {library} runs, as {self.account}, through rave run "
                                    f"(exit status {code})", output)
            return
        total, failed, foreign = (int(value) for value in summary.groups())
        failures = re.findall(rf"^{LOAD_TAG}-FAILED (.*)$", output, re.M)
        self.check(step, code == 0 and total > 0 and not failed,
                   f"every package of {library} loads, as {self.account}, in one R that rave run starts "
                   f"({total - failed} of {total} load; exit status {code})",
                   "\n".join(failures) or tail(output), lines=None)
        self.check(step, not foreign,
                   f"every namespace that this R loaded comes from {library} or is R's own base or recommended "
                   f"package ({foreign} from elsewhere)",
                   "\n".join(re.findall(rf"^{LOAD_TAG}-FOREIGN (.*)$", output, re.M)), lines=None)

    # NOTE: OS-specific
    def step_version(self):
        step = "version"
        code, output = self.as_account(self.account, ["rave", "--version"], timeout=300)
        self.check(step, code == 0 and f"RAVE installer build {self.version} " in output,
                   f"rave --version names build {self.version}", output)
        # Decision 19: R started without rave, with no change of .libPaths(), finds the
        # copy of ravemanager through the link of the .deb, with its marker file
        code, output = self.as_account(self.account, ["Rscript", "-e", SITE_CODE], timeout=300)
        printed = output.strip().splitlines()[-1:] or [""]
        expected = f"{SITE_COPY} TRUE"
        self.check(step, code == 0 and printed[0] == expected,
                   f"plain Rscript of {self.account}, without rave, finds ravemanager at {SITE_COPY} with its "
                   f"RAVE-INSTALLER (it prints: {printed[0] or 'nothing'}; expected: {expected})", output)
        # find.package() gives the path inside R's library, without following the link
        target = ROOT / "site-library" / "ravemanager"
        found = os.path.realpath(SITE_COPY)
        self.check(step, os.path.islink(SITE_COPY) and found == str(target),
                   f"{SITE_COPY} is a link to {target}, the copy that rave update refreshes (it leads to {found})")

    def step_service(self):
        step = "service"
        for account in self.accounts():
            uid = pwd.getpwnam(account).pw_uid
            code, output = run(["loginctl", "enable-linger", account])
            self.check(step, code == 0, f"loginctl enable-linger {account}", output)
            bus = Path(f"/run/user/{uid}/bus")
            if not self.check(step, wait_until(bus.exists, 60), f"the user manager of {account} runs ({bus})"):
                continue
            code, output = self.as_account(account, ["rave", "service", "enable"], timeout=300)
            found = re.search(r"The RAVE launcher runs at (\S+)", output)
            if not self.check(step, code == 0 and found, f"rave service enable, as {account}, prints the address",
                              output):
                continue
            url = self.urls[account] = found[1]
            # rave service enable returns once the launcher has written its record, which
            # the launcher writes just before its web server answers (runlauncher.py)
            answered, status = answers_within(url, 30)
            self.check(step, answered, f"the launcher of {account} answers at {url} (HTTP {status})",
                       "" if answered else self.service_evidence(account))

    # NOTE: OS-specific
    def step_session(self):
        step = "session"
        account = self.account
        home = pwd.getpwnam(account).pw_dir
        code, output = self.as_account(account, ["rave", "job", "start", "--type=rave_session", "--json"], timeout=600)
        try:
            view = json.loads(output[output.index("{"):output.rindex("}") + 1])
        except ValueError:
            view = {}
        self.job = view.get("job") or ""
        if self.check(step, code == 0 and self.job, "rave job start --type=rave_session makes a job", output):
            self.first_session(step, account, home)
        self.launcher_session(step)

    # NOTE: OS-specific
    def first_session(self, step, account, home):
        """The session that `rave job start` started (job self.job): it runs and answers;
        the marker of the maintainer scripts in its processes and in the launcher's."""
        record = Path(home, ".local", "state", "RAVE", "Logs", "Jobs", self.job, "job.dcf")
        runner = {}
        wait_until(lambda: runner.update(read_fields(record)) or runner.get("RunnerPid"), 30)
        marker = session_marker()
        self.info(step, f"the marker of the maintainer scripts: {marker or '(none found in ' + str(PREINST) + ')'}")
        if runner.get("RunnerPid"):
            self.report_marker(step, "job runner", int(runner["RunnerPid"]), marker)
        code, output = self.as_account(account, ["rave", "job", "wait", self.job, "--timeout=900"], timeout=1000)
        found = re.search(r" runs at (\S+)", output)
        if not self.check(step, code == 0 and found, f"rave job wait {self.job}: the session runs", output):
            return
        self.session_url = found[1]
        status = http_status(self.session_url)
        self.check(step, status == 200, f"the session answers at {self.session_url} (HTTP {status})")
        fields = read_fields(record)
        if fields.get("RunnerPid") and not runner.get("RunnerPid"):
            self.report_marker(step, "job runner", int(fields["RunnerPid"]), marker)
        pid = int(fields.get("Pid") or 0)
        self.session_pids = descendants(pid) if pid else []
        if not self.session_pids:
            self.info(step, f"the job's Pid ({fields.get('Pid') or 'none'}) does not run")
        for each in self.session_pids:
            self.report_marker(step, "session R" if is_r(each) else "session process", each, marker)
        # The launcher's processes, which a marker that also they carry would find
        _, main, _ = self.launcher(account)
        for each in descendants(int(main)) if main.isdigit() and main != "0" else []:
            self.report_marker(step, "launcher R" if is_r(each) else "launcher process", each, marker)

    # NOTE: OS-specific
    def launcher_session(self, step):
        """Expected results 6 and 17: a session that the account's launcher starts inside its
        service, as the page's New session does from this computer (POST apps/start/ with a
        profile, host 127.0.0.1 and a random port). job_spawn_runner() starts its runner in
        a scope of its own (RAVE_LAUNCHER_SERVICE of the unit file, detached_command()), so
        its R must run there, outside rave-launcher.service."""
        account = self.account
        url = self.urls.get(account, "")
        if not self.check(step, bool(url), f"the launcher of {account} runs (step service), to start a second "
                                           "session"):
            return
        user = pwd.getpwnam(account)
        jobs = Path(user.pw_dir, ".local", "state", "RAVE", "Logs", "Jobs")
        before = set(os.listdir(jobs)) if jobs.is_dir() else set()
        code, output = self.as_account(account, ["rave", "profile", "list", "--json"], timeout=300)
        try:
            paths = [entry.get("path") or "" for entry in json.loads(output[output.index("["):output.rindex("]") + 1])]
        except (ValueError, AttributeError):
            paths = []
        installer = str(ROOT / "profiles" / "rave.dcf")
        profile = installer if installer in paths else next((path for path in paths if path), "")
        if not self.check(step, code == 0 and bool(profile),
                          f"rave profile list, as {account}, names a profile ({profile or 'none'})", output):
            return
        # The launcher knows the profiles once its first look at RAVE has listed them; until
        # then it answers 400
        answer = {}

        def start():
            answer["status"], answer["text"] = launcher_post(url, "apps/start/",
                                                             {"profile": profile, "host": "127.0.0.1", "port": ""})
            return answer["status"] != 400

        wait_until(start, 90, 3)
        if not self.check(step, answer.get("status") == 202,
                          f"the launcher of {account} starts a second session with {profile}, as its page's New "
                          f"session does (POST {url}apps/start/: HTTP {answer.get('status')})", answer.get("text", "")):
            return
        found = {}

        def new_job():
            for name in sorted((set(os.listdir(jobs)) if jobs.is_dir() else set()) - before):
                if read_fields(jobs / name / "job.dcf").get("Type") == "rave_session":
                    found["job"] = name
                    return True
            return False

        if not self.check(step, wait_until(new_job, 180, 1), "the launcher made a job for the second session",
                          launcher_toasts(url)):
            return
        self.launcher_job = found["job"]
        code, output = self.as_account(account, ["rave", "job", "wait", self.launcher_job, "--timeout=900"],
                                       timeout=1000)
        match = re.search(r" runs at (\S+)", output)
        if not self.check(step, code == 0 and bool(match),
                          f"rave job wait {self.launcher_job}: the launcher's session runs", output):
            return
        self.launcher_session_url = match[1]
        status = http_status(self.launcher_session_url)
        self.check(step, status == 200, f"the launcher's session answers at {self.launcher_session_url} (HTTP {status})")
        fields = read_fields(jobs / self.launcher_job / "job.dcf")
        pid = int(fields.get("Pid") or 0)
        self.launcher_session_pids = descendants(pid) if pid else []
        self.launcher_session_r = [each for each in self.launcher_session_pids if is_r(each)]
        groups = {each: cgroup(each) for each in self.launcher_session_r}
        own = bool(groups) and all(group.endswith(".scope") and f"/user@{user.pw_uid}.service/" in group and
                                   UNIT not in group for group in groups.values())
        shown = "; ".join(f"{each}: {group}" for each, group in groups.items())
        self.check(step, own, f"the R of the launcher's session runs in a scope of its own under the user manager of "
                              f"{account}, outside {UNIT} ({shown or 'no R below the Pid of its job'})",
                   "" if own else self.launcher_evidence(account))
        runner = fields.get("RunnerPid", "")
        if runner.isdigit():
            self.info(step, f"the runner {runner} of the launcher's session: control group "
                            f"{cgroup(int(runner)) or '(it has ended)'}")
        marker = session_marker()
        for each in self.launcher_session_pids:
            self.report_marker(step, "launcher's session R" if is_r(each) else "launcher's session process", each,
                               marker)

    def report_marker(self, step, kind, pid, marker):
        """Prints whether the process `pid` has the marker in /proc/<pid>/environ, and what
        is there of RAVE_LIB_PATH and of the variables that the front sets for every
        program that it starts (R_LIBS, RAVE_PKG_PROFILE)."""
        variables = environ(pid)
        if variables is None:
            self.info(step, f"{kind} {pid}: no longer runs")
            return
        has = bool(marker) and any(item.startswith(marker) for item in variables)
        found = [next((item for item in variables if item.startswith(f"{name}=")), f"{name} is not set")
                 for name in ("RAVE_LIB_PATH", "R_LIBS", "RAVE_PKG_PROFILE")]
        self.info(step, f"{kind} {pid} ({command_line(pid)[:120]}): marker in /proc/{pid}/environ: "
                        f"{'yes' if has else 'no'} ({'; '.join(found)})")

    def running_check(self, script):
        """What the check for running sessions and jobs of an installed maintainer script
        finds now: (its answer, "<pid> (<account>), ..." or "", or None when it could not
        run; what it printed). The script's own SESSION_MARKER line and rave_processes()
        (debian/common.sh) run alone, so that nothing is stopped, removed or refused."""
        path = Path(f"/var/lib/dpkg/info/rave.{script}")
        try:
            text = path.read_text(encoding="utf-8")
        except OSError as error:
            return None, f"cannot read {path}: {error}"
        marker = re.search(r"^SESSION_MARKER='[^']*'$", text, re.M)
        function = re.search(r"^rave_processes\(\) \{$.*?^\}$", text, re.M | re.S)
        if not marker or not function:
            return None, f"{path} has no SESSION_MARKER line or no rave_processes()"
        code, output = run(["sh", "-c", f"{marker[0]}\n{function[0]}\nrave_processes"], timeout=120)
        return (output.strip() if code == 0 else None), output

    # NOTE: OS-specific
    def step_refuse(self):
        step = "refuse"
        if not self.session_url:
            self.check(step, False, "a session runs (step session)")
            return
        session = set(self.session_pids)
        for script in ("preinst", "prerm"):
            found, said = self.running_check(script)
            pids = {int(pid) for pid in re.findall(r"(\d+) \(", found or "")}
            self.check(step, bool(pids & session),
                       f"the check of the installed {script} for running sessions and jobs finds the session's "
                       f"processes ({', '.join(map(str, sorted(session))) or 'none'}); it finds: "
                       f"{found or ('nothing' if found is not None else 'it could not run')}", said)
        code, output = run(["apt-get", "install", "--reinstall", "-y", self.deb], env=APT_ENV)
        self.check(step, code != 0, "apt-get install --reinstall is refused while the session runs", output)
        self.check(step, "sessions or jobs of RAVE are running" in output, "apt shows the preinst's message", output)
        status = dpkg_status()
        self.check(step, status == f"install ok installed {self.version}", f"rave {self.version} stays installed",
                   status)
        for account in self.urls:
            main, url = self.launcher_answers(account)
            self.check(step, bool(url), f"the launcher of {account} runs and answers again")
        status = http_status(self.session_url)
        self.check(step, status == 200, f"the session still answers (HTTP {status})")
        if self.launcher_session_url:
            self.info(step, f"the launcher's session answers with HTTP {http_status(self.launcher_session_url)}")

        # Decision 11: a removal while the session runs and the launcher is active. The prerm
        # refuses before it stops anything. The removal runs only when the prerm's check finds
        # the session: otherwise apt would remove RAVE, and the later steps could not run.
        what = "apt-get remove -y rave is refused while the session runs and the launcher is active"
        found, said = self.running_check("prerm")
        pids = {int(pid) for pid in re.findall(r"(\d+) \(", found or "")}
        if not pids & session:
            reason = ("the session check could not run" if found is None else
                      "the session check finds nothing (Decision point 7)" if not found else
                      f"the session check does not find the session's processes (it finds: {found})")
            self.check(step, False, f"{what}: skipped: {reason}", said if found is None else "")
            return
        code, output = run(["apt-get", "remove", "-y", "rave"], env=APT_ENV)
        self.check(step, code != 0, what, output)
        self.check(step, "sessions or jobs of RAVE are running" in output, "apt shows the prerm's message", output)
        status = dpkg_status()
        if not self.check(step, status == f"install ok installed {self.version}",
                          f"rave {self.version} stays installed after the refused removal", status):
            raise Stop()
        for account in self.urls:
            main, url = self.launcher_answers(account)
            self.check(step, bool(url), f"the launcher of {account} still runs and answers after the refused removal")

    # NOTE: OS-specific
    def step_restart(self):
        step = "restart"
        account = self.account
        _, before, _ = self.launcher(account)
        code, output = self.as_account(account, ["rave", "service", "restart"], timeout=300)
        found = re.search(r"The RAVE launcher runs at (\S+)", output)
        if not self.check(step, code == 0 and found, "rave service restart prints the address", output):
            return
        _, after, _ = self.launcher(account)
        self.check(step, after not in ("", "0", before), f"the launcher is a new process ({before} before, {after} now)")
        url = found[1]
        # As in step service: the record comes just before the web server answers
        answered, status = answers_within(url, 30)
        self.check(step, answered, f"the restarted launcher answers at {url} (HTTP {status})",
                   "" if answered else self.service_evidence(account))
        if self.session_url:
            status = http_status(self.session_url)
            self.check(step, status == 200, f"the session still answers (HTTP {status})")
        if self.launcher_session_url:
            # Expected results 6 and 17: the session that the launcher started in its service
            status = http_status(self.launcher_session_url)
            running = [each for each in self.launcher_session_r if environ(each) is not None]
            groups = {each: cgroup(each) for each in running}
            outside = bool(running) and all(UNIT not in group for group in groups.values())
            evidence = "" if status == 200 and outside else self.launcher_evidence(account)
            self.check(step, status == 200,
                       f"the launcher's session still answers at {self.launcher_session_url} (HTTP {status})", evidence)
            shown = "; ".join(f"{each}: {group}" for each, group in groups.items())
            self.check(step, outside, f"the R of the launcher's session still runs, outside {UNIT} "
                                      f"({shown or 'it no longer runs'})", evidence)
        jobs = [job for job in (self.job, self.launcher_job) if job]
        if answered and jobs:
            self.listed_check(step, url, jobs)

    def listed_check(self, step, url, jobs):
        """Expected result 6: the launcher at `url` lists each session job of `jobs` as
        running. In the Sessions table of its page (state/?tables=1), the row with the job's
        data-launcher-job shows the status running and the Stop button. A launcher reads
        RAVE's sessions a few seconds after it starts (launcher/poller.py), so this waits up
        to 90 seconds, then looks again 7 seconds later."""
        found = {}

        def listed():
            rows, problem = session_rows(url, jobs)
            found.update(rows=rows, problem=problem)
            return len(rows) == len(jobs) and \
                all("launcher-icon-stop" in row and ">running</span>" in row for row in rows.values())

        stays = wait_until(listed, 90, 3)
        if stays:
            time.sleep(7)
            stays = listed()
        rows = found.get("rows", {})
        shown = found.get("problem") or "\n".join(
            f"{job}: {' '.join(re.sub(r'<[^>]+>', ' ', rows[job]).split())[:300]}" if job in rows else f"{job}: no row"
            for job in jobs)
        self.check(step, stays, f"the restarted launcher lists {' and '.join(jobs)} as running sessions "
                                f"({url}state/?tables=1, and again 7 seconds later)", shown)

    # NOTE: OS-specific
    def step_stop(self):
        step = "stop"
        if self.job:
            self.stop_session(step, self.job, "", self.session_url, self.session_pids, "the session",
                              "the session's processes")
        else:
            self.check(step, False, "a session job exists (step session)")
        if self.launcher_job:
            self.stop_session(step, self.launcher_job, " (the launcher's session)", self.launcher_session_url,
                              self.launcher_session_pids, "the launcher's session",
                              "the processes of the launcher's session")

    # NOTE: OS-specific
    def stop_session(self, step, job, label, url, pids, name, processes):
        """rave job stop of `job`, as the account: then the session `name` no longer answers
        at `url`, and its `processes` (`pids`) have ended."""
        code, output = self.as_account(self.account, ["rave", "job", "stop", job], timeout=300)
        self.check(step, code == 0, f"rave job stop {job}{label}", output)
        if url:
            self.check(step, wait_until(lambda: http_status(url) == 0, 60), f"{name} no longer answers")
        left = [pid for pid in pids if environ(pid) is not None]
        self.check(step, wait_until(lambda: not [pid for pid in left if environ(pid) is not None], 60),
                   f"{processes} have ended",
                   "\n".join(f"{pid}: {command_line(pid)}" for pid in left if environ(pid) is not None))

    # NOTE: OS-specific
    def step_upgrade(self):
        step = "upgrade"
        before = {account: self.launcher(account)[1] for account in self.urls}
        # Only the lines that this reinstall adds count: step refuse wrote such lines too
        offset = log_size()
        code, output = run(["apt-get", "install", "--reinstall", "-y", self.deb], env=APT_ENV)
        if not self.check(step, code == 0, "apt-get install --reinstall while the launchers run", output):
            return
        status = dpkg_status()
        self.check(step, status == f"install ok installed {self.version}", f"rave {self.version} is installed", status)
        log = "\n".join(log_after(offset))
        for account, pid in before.items():
            main, url = self.launcher_answers(account)
            self.check(step, bool(url) and main != pid,
                       f"the launcher of {account} runs again as a new process ({pid} before, {main or 'none'} now) "
                       f"and answers")
            self.check(step, f"stopped the launcher of {account}" in log and
                       f"started the launcher of {account} again" in log,
                       f"the lines that this reinstall added to {LOG} say that the launcher of {account} was "
                       f"stopped and started again", log)

    def step_python(self):
        step = "python"
        code, output = self.as_account(self.account, ["rave", "install", f"pip-{PIP_PACKAGE}"], timeout=1800)
        self.check(step, code == 0, f"rave install pip-{PIP_PACKAGE}", output)
        code, output = self.as_account(self.account, [PYTHON, "-c", f"import {PIP_MODULE}; print({PIP_MODULE}.__file__)"],
                                       timeout=120)
        self.check(step, code == 0 and str(ROOT) in output, f"RAVE's Python imports {PIP_MODULE} from {ROOT}", output)
        code, output = self.as_account(self.account, ["rave", "install", f"py-{PIP_PACKAGE}"], timeout=900)
        self.check(step, code != 0 and "This RAVE installation has no conda." in output and
                   "rave install pip-<name>" in output,
                   f"rave install py-{PIP_PACKAGE} stops with the message of Decision 4", output)

    def step_sysreqs(self):
        step = "sysreqs"
        if dpkg_status("libxml2-dev").startswith("install ok installed"):
            code, output = run(["apt-get", "remove", "-y", "libxml2-dev"], env=APT_ENV)
            self.check(step, code == 0, "apt-get remove -y libxml2-dev", output)
        code, output = self.as_account(self.account, ["script", "-q", "-e", "-c", "rave install r-xml2", "/dev/null"],
                                       timeout=1800, input="s\n")
        output = output.replace("\r", "")
        self.check(step, code == 1 and "sudo apt-get install -y" in output and "libxml2-dev" in output,
                   "in a terminal, rave install r-xml2 with the answer s prints the sudo apt-get command and stops "
                   f"(exit status {code})", output)
        code, output = self.as_account(self.account, ["rave", "install", "r-xml2"], timeout=3600)
        self.check(step, code == 0 and "The R packages need these Ubuntu packages, which are not installed:" in output
                   and "libxml2-dev" in output,
                   f"without a terminal, rave install r-xml2 prints the list and goes on (exit status {code})", output)
        code, output = run(["Rscript", "--vanilla", "-e", f".libPaths('{ROOT}/current/library'); "
                            "cat(format(packageVersion('xml2')), '\\n'); invisible(xml2::read_xml('<a/>'))"])
        self.check(step, code == 0, f"xml2 {output.strip()} loads from the build's library", output)

    def step_remove(self):
        step = "remove"
        # As an installation leaves it when it stopped this launcher and ended before its
        # postinst: the removal must remove the file, so that no later installation starts
        # a launcher that the removal disabled
        REMEMBERED.write_text(f"{self.account}\n", encoding="utf-8")
        offset = log_size()
        code, output = run(["apt-get", "remove", "-y", "rave"], env=APT_ENV)
        if not self.check(step, code == 0, "apt-get remove -y rave", output):
            return
        self.check(step, dpkg_status().startswith("deinstall ok config-files"), "dpkg keeps only rave's scripts",
                   dpkg_status())
        log = "\n".join(log_after(offset))
        self.check(step, not REMEMBERED.exists() and
                   f"removed {REMEMBERED}: no later installation starts the launchers of {self.account}" in log,
                   f"the removal removed {REMEMBERED}, which listed {self.account}, and logged it", log)
        for account in self.urls:
            _, state = self.user_systemctl(account, "is-active", UNIT)
            _, enabled = self.user_systemctl(account, "is-enabled", UNIT)
            home = pwd.getpwnam(account).pw_dir
            link = Path(home, ".config", "systemd", "user", "default.target.wants", UNIT)
            self.check(step, state.strip() != "active" and enabled.strip() != "enabled" and not os.path.lexists(link),
                       f"the launcher of {account} is stopped and disabled (is-active: {state.strip()}, "
                       f"is-enabled: {enabled.strip() or 'nothing'})")
            logs = Path(home, ".local", "state", "RAVE", "Logs")
            self.check(step, logs.is_dir(), f"the files of {account} stay ({logs})")
        for path in ("/usr/bin/rave", ROOT / "current", ROOT / f"r{self.r_minor}" / "bin" / "rave"):
            self.check(step, not os.path.lexists(path), f"{path} is gone")

    def step_purge(self):
        step = "purge"
        # A folder that an administrator made in /opt/rave, with a file: purge keeps both
        admin = ROOT / "admin-folder"
        admin.mkdir(exist_ok=True)
        (admin / "notes.txt").write_text("made by the install test\n", encoding="utf-8")
        code, output = run(["apt-get", "purge", "-y", "rave"], env=APT_ENV)
        if not self.check(step, code == 0, "apt-get purge -y rave", output):
            return
        left = sorted(os.listdir(ROOT)) if ROOT.is_dir() else []
        self.check(step, set(left) <= {"data", "UserPreferences", admin.name} and "data" in left,
                   f"{ROOT} holds only data, UserPreferences and {admin.name} (it holds: {', '.join(left) or 'nothing'})")
        self.check(step, (admin / "notes.txt").is_file() and f"RAVE: kept {admin}, which RAVE did not add" in output,
                   f"purge kept {admin} with its file, and apt says so", output)
        self.check(step, f"When nobody needs them any more: sudo rm -rf {ROOT}/data {ROOT}/UserPreferences" in output,
                   "apt shows where the kept folders are, with a command that removes only them", output)
        self.check(step, not dpkg_status().startswith(("install", "deinstall")), "dpkg no longer knows rave",
                   dpkg_status())
        shutil.rmtree(admin, ignore_errors=True)

    def step_log(self):
        lines = self.log_since_start()
        for script in ("preinst", "postinst", "prerm", "postrm"):
            self.check("log", any(f" rave {script} " in line for line in lines),
                       f"{LOG} has lines of the {script}", "\n".join(lines))

    # ---- The run ---------------------------------------------------------------------

    def main(self):
        print(f"Install test of {self.deb} as {', '.join(self.accounts())}, started {self.started}", flush=True)
        if os.geteuid() != 0:
            sys.exit("The install test runs as root (sudo).")
        if not self.deb.is_file():
            sys.exit(f"No file {self.deb}.")
        for name in STEPS:
            if name in self.skip:
                print(f"SKIP {name}", flush=True)
                continue
            print(f"== {name}", flush=True)
            try:
                getattr(self, f"step_{name}")()
            except Stop:
                print("The later steps cannot run.", flush=True)
                break
            except Exception:
                self.check(name, False, "the step ended with an error", traceback.format_exc())
        if self.failed:
            print(f"\n{len(self.failed)} checks failed:", *(f"  {line}" for line in self.failed), sep="\n", flush=True)
            return 1
        print("\nEvery check passed.", flush=True)
        return 0


def options(words):
    parser = argparse.ArgumentParser(description="The install test of the RAVE .deb; runs as root.")
    parser.add_argument("--deb", required=True, help="the .deb to install")
    parser.add_argument("--account", required=True, help="the administrator account that runs RAVE (group sudo)")
    parser.add_argument("--other-account", default="", help="an ordinary account (not in group sudo) that runs "
                                                              "its own launcher too")
    parser.add_argument("--skip", default="", help=f"steps to leave out, comma separated: {', '.join(STEPS)}")
    parsed = parser.parse_args(words)
    unknown = {name.strip() for name in parsed.skip.split(",") if name.strip()} - set(STEPS)
    if unknown:
        parser.error(f"unknown steps for --skip: {', '.join(sorted(unknown))}")
    return parsed


if __name__ == "__main__":
    sys.exit(InstallTest(options(sys.argv[1:])).main())
