"""`rave install` and `rave update`: they change the library and the Python environment
of the profile."""

import json
import os
import shutil
import sys
import tempfile

from . import system
from .installation import r_string
from .messages import fail, misused, show_usage, warn

REPOSITORY = "https://rave-ieeg.r-universe.dev"


class Change:
    """One `rave install` or `rave update`: what it does about a RAVE that runs, and
    where the profile keeps its packages."""

    def __init__(self, rave, command):
        self.rave = rave
        self.command = command
        self.stop_running = self.ignore_running = False
        self.library = self.python = ""
        # Whether they are the installation's own, rather than the profile's
        self.shared_library = self.shared_python = False

    def takes(self, word):
        """Whether `word` is one of the options of both commands."""
        if word == "--stop-running":
            self.stop_running = True
        elif word == "--ignore-running":
            self.ignore_running = True
        else:
            return False
        return True

    def prepare(self, r=False, python=False):
        """Everything before R packages (`r`) or Python packages (`python`) change."""
        self.rave.refuse_sudo()
        self.rave.check()
        self._find_targets(python)
        self._check_targets(r, python)

    def _find_targets(self, python):
        """The library and the Python environment of the profile the command uses,
        which ravemanager:::pkg_install_targets() prints. A profile that cannot be used
        stops the command, and so does one without Python when `python`; R has said
        why."""
        status, lines = system.output_of(self.rave.r(
            f"{self.rave.code_library}\nquit(save = 'no', status = ravemanager:::pkg_install_targets("
            f"python = {'TRUE' if python else 'FALSE'}))"))
        if status == 3:
            raise SystemExit(1)
        targets = dict(line.partition("=")[::2] for line in lines if line.startswith("RAVE_TARGET_"))
        self.library = targets.get("RAVE_TARGET_LIBRARY", "")
        self.python = targets.get("RAVE_TARGET_PYTHON", "")
        if status != 0 or "RAVE_TARGET_END" not in targets or not self.library:
            fail(f"rave {self.command}: RAVE's profile could not be read.")
        self.shared_library = (system.path_key(os.path.realpath(self.library))
                               == system.path_key(os.path.realpath(self.rave.library)))
        self.shared_python = system.path_key(self.python).startswith(
            system.path_key(f"{self.rave.root}/ExternBin/conda/"))

    # NOTE: OS-specific
    def _check_targets(self, r, python):
        """Whether this account can write to what changes, and that no RAVE runs with
        it: one of any account when the installation itself changes, otherwise one of
        this account. The RAVEs come last, so that none is stopped for a command that is
        refused anyway. Only on macOS and Linux, where one installation serves every
        account, does the message ask for an administrator."""
        shared = (r and self.shared_library) or (python and self.shared_python)
        if shared and not system.can_write(self.rave.library):
            if system.SHARED_BY_ACCOUNTS:
                fail(f"Changing RAVE's packages changes RAVE for every account on {system.THIS_COMPUTER}, so it "
                     f"needs an administrator. Ask an administrator to run: rave {self.rave.given}")
            fail(f"This account cannot write to RAVE's R library, {self.rave.library}. Run the RAVE installer again.")
        own = [(self.library, "R library")] if r and not self.shared_library else []
        if python and self.python and not self.shared_python:
            own.append((self.python, "Python environment"))
        for folder, name in own:
            if not system.can_write(folder):
                fail(f"This account cannot write to the profile's {name}, {folder}. Use a profile whose {name} "
                     f"is your own, or ask whoever owns it to run: rave {self.rave.given}")
        self._check_running(shared)

    # NOTE: OS-specific
    def _check_running(self, everyone):
        """Replacing packages under a running RAVE can make it fail until it is
        restarted, and `install` does that too: pak upgrades the dependencies of what it
        installs. So a RAVE of this build that runs refuses the command. With
        --stop-running the RAVEs are stopped first, each with the processes it started;
        with --ignore-running they are left to run, which only macOS and Linux allow:
        Windows locks a package that a running RAVE has loaded. With --ignore-running
        and without --stop-running the command goes on whether RAVE runs or not, so a
        look that fails only gives a warning."""
        again = f"rave {self.rave.given}"
        if self.ignore_running and not system.CAN_IGNORE_RUNNING:
            fail("--ignore-running is not available on Windows: a package that a running RAVE has loaded cannot be "
                 "replaced there. Use --stop-running.")
        if self.ignore_running and not self.stop_running:
            if system.running_pids(self.rave, everyone) is None:
                warn(f"rave {self.command}: {system.RUNNING_UNKNOWN} rave {self.command} goes on, as "
                     "--ignore-running asks.")
            return
        running = self._running(everyone)
        if running and self.stop_running:
            system.run(self.rave.r(
                f"{self.rave.code_library}\nquit(save = 'no', status = ravemanager:::stop_build_sessions("
                f"{self.rave.quoted_build_id}, everyone = {'TRUE' if everyone else 'FALSE'}))",
                options=["--no-init-file"]))
            running = self._running(everyone)
            if running and not self.ignore_running:
                if system.CAN_IGNORE_RUNNING:
                    fail(f"Could not stop RAVE (process {running}): it may run in another account. Quit RAVE there, "
                         f"or add --ignore-running: {again} --ignore-running")
                fail(f"Could not stop RAVE (process {running}). Quit RAVE, then run again: {again}")
        elif running and not self.ignore_running:
            ignore = (", or --ignore-running to go on while it runs (open sessions keep the old packages until "
                      "restarted)") if system.CAN_IGNORE_RUNNING else ""
            fail(f"RAVE is running (process {running}). Add --stop-running to stop it first{ignore}: "
                 f"{again} --stop-running")

    # NOTE: OS-specific
    def _running(self, everyone):
        """The RAVEs of this build that run (system.running_pids()), "" for none. When
        that cannot be found out, the command stops: going on could change packages
        under a RAVE that runs (with --ignore-running alone, _check_running() does not
        ask here). The message names what failed (system.RUNNING_UNKNOWN): pgrep on
        macOS and Linux, R on Windows."""
        running = system.running_pids(self.rave, everyone)
        if running is None:
            fail(f"rave {self.command}: {system.RUNNING_UNKNOWN}")
        return running

    # The line that marks the R processes which change packages comes second: a job
    # that stops looks for it
    def r(self, code, *arguments, profile=True):
        """The words that start an R which changes packages, with the profile applied."""
        return system.awake(self.rave.r("\n".join([
            self.rave.code_library, self.rave.code_change, *([self.rave.code_profile] if profile else []), code,
        ]), *arguments))

    def shared_names(self, names):
        """Those of `names` that went into the installation itself."""
        return [name for name in names
                if (self.shared_library if name.startswith("r-") else self.shared_python)]

    def record(self, change, names=()):
        """After a change of the installation itself: <build>/UPDATED records the command
        without --profile, and `install` adds its names to additions.dcf. The packages
        are changed either way, so a failure is a warning."""
        additions = system.additions_file(self.rave.root)
        code = (f"{self.rave.code_library}\nravemanager:::write_updated_record("
                f"{r_string(self.rave.build)}, {r_string(f'rave {change}')})")
        if names:
            code += (f"\nravemanager:::record_additions({r_string(additions)}, "
                     f"c({', '.join(map(r_string, names))}), {self.rave.quoted_build_id})")
        if system.run(self.rave.r(code)) != 0:
            warn(f"RAVE is updated, but the change could not be recorded in {self.rave.build}/UPDATED or {additions}.")


# NOTE: OS-specific
def say_done(shared):
    """Says that the change is done, and whom it affects: on macOS and Linux every
    account, when the installation itself changed, and open sessions keep the old
    packages."""
    who = "RAVE started with this profile"
    if shared:
        who = f"Every account on {system.THIS_COMPUTER}" if system.SHARED_BY_ACCOUNTS else "RAVE"
    open_sessions = "; RAVE sessions already open keep the old ones until restarted" if system.CAN_IGNORE_RUNNING else ""
    print(f"Done. {who} now uses the updated packages{open_sessions}.")


# NOTE: OS-specific
def install(rave, *arguments):
    """`rave install r-<name> | py-<name> | pip-<name>...`. On Linux, whose Python has
    no conda, R refuses py- names, so the message about a name without a prefix offers
    only r- and pip- there (system.PACKAGE_PREFIXES)."""
    change = Change(rave, "install")
    names = []
    for name in arguments:
        prefix, dash, package = name.partition("-")
        if name in ("-h", "--help"):
            show_usage()
        elif change.takes(name):
            pass
        elif not dash or prefix not in ("r", "py", "pip"):
            fail(system.PACKAGE_PREFIXES.format(name=name))
        elif not package:
            fail(f"`{name}` needs a package name after it.")
        else:
            names.append(name)
    if not names:
        misused()
    has_python = any(not name.startswith("r-") for name in names)
    r_names = [name.removeprefix("r-") for name in names if name.startswith("r-")]
    change.prepare(r=bool(r_names), python=has_python)
    if r_names:
        check_system_requirements(change, r_names)

    # The names reach R as arguments, so that they cannot run as code. The word before
    # them stops Rscript from reading one as its own option. An R package's name loses
    # its r- here; no R package starts with py- or pip-. R adds each name it has
    # installed to the file, so a command that stops part way still records those.
    handle, done_file = tempfile.mkstemp(prefix="rave-installed-")
    os.close(handle)
    try:
        status = system.run(change.r(f"""\
.rave_names <- commandArgs(TRUE)[-1]
.rave_conda <- startsWith(.rave_names, 'py-')
.rave_pip <- startsWith(.rave_names, 'pip-')
.rave_done <- function(names) cat(paste0(names, '\\n'), file = Sys.getenv('RAVE_INSTALLED_FILE'), sep = '', append = TRUE)
.rave_python <- function(names, prefix, method) {{
  tryCatch(
    ravemanager:::install_py_packages(sub(prefix, '', names), method = method),
    rave_python_problem = function(e) {{ message(conditionMessage(e)); quit(save = 'no', status = 3L) }}
  )
  .rave_done(names)
}}
if (any(.rave_conda | .rave_pip) && !nzchar(ravemanager:::pkg_python_environment())) {{
  message(ravemanager:::no_pkg_python_message)
  quit(save = 'no', status = 3L)
}}
for (name in .rave_names[!(.rave_conda | .rave_pip)]) {{
  ravemanager::add_r_package(name, lib = {r_string(change.library)})
  .rave_done(paste0('r-', name))
}}
if (any(.rave_conda)) {{ .rave_python(.rave_names[.rave_conda], '^py-', 'conda') }}
if (any(.rave_pip)) {{ .rave_python(.rave_names[.rave_pip], '^pip-', 'pip') }}""",
                                     "names", *[name.removeprefix("r-") for name in names]),
                            RAVE_INSTALLED_FILE=system.plain_path(done_file), RETICULATE_USE_MANAGED_VENV="no")
        with open(done_file, encoding="utf-8") as file:
            installed = file.read().split()
    finally:
        os.remove(done_file)

    shared = change.shared_names(names if status == 0 else installed)
    if shared:
        change.record(" ".join(["install", *shared]), shared)
    if status == 0:
        say_done(bool(shared))
    elif status == 3:
        # The profile has no Python environment, or not a usable one; R has said so
        raise SystemExit(1)
    elif has_python:
        fail(f"rave install {' '.join(names)} failed. Check the package names and your internet connection.")
    else:
        fail("Could not install the R packages. Check the names and your internet connection.")


# NOTE: OS-specific
def update(rave, *arguments):
    """`rave update`: the profile's R packages, its pipelines and its snippets. On
    Windows it takes ready-made packages only. On Linux it checks first which Ubuntu
    packages they need (check_system_requirements())."""
    change = Change(rave, "update")
    for argument in arguments:
        if not change.takes(argument):
            misused()
    change.prepare(r=True)
    failed = "RAVE did not finish updating. Check your internet connection and run rave update again."

    # First a newer ravemanager, in an R of its own, so that the new one runs the
    # update; update_rave() leaves ravemanager as it is. This also stops the update when
    # the repository cannot be reached: install.packages() would only warn, and
    # update_rave() report success without updating anything.
    library = r_string(change.library)
    kind, install_kind = ("binary", ", type = 'binary'") if system.BINARY_PACKAGES_ONLY else ("source", "")
    if system.run(change.r(f"""\
repo <- '{REPOSITORY}'
available <- suppressWarnings(utils::available.packages(repos = repo, type = '{kind}'))
if (!'ravemanager' %in% rownames(available)) {{ quit(save = 'no', status = 1L) }}
latest <- available['ravemanager', 'Version']
if (utils::packageVersion('ravemanager', lib.loc = {library}) < latest) {{ utils::install.packages('ravemanager', repos = repo, lib = {library}{install_kind}) }}
quit(save = 'no', status = if (utils::packageVersion('ravemanager', lib.loc = {library}) >= latest) 0L else 1L)""",
                           profile=False)) != 0:
        fail(failed)
    # The new ravemanager knows the packages that update_rave() installs
    check_system_requirements(change)
    if system.run(change.r(
            f"if (!isTRUE(ravemanager::update_rave(lib_path = {library}, python = FALSE))) "
            "{ quit(save = 'no', status = 1L) }"), RETICULATE_USE_MANAGED_VENV="no") != 0:
        fail(failed)
    if change.shared_library:
        refresh_r_library_copy(rave)
        change.record("update")

    # update_rave() gets the snippets too, but into a folder of its own, which it clears
    # when it ends. This R changes no package, so it has no change marker, and the
    # update counts without it.
    if system.run(system.awake(rave.r(
            f"{rave.code_library}\n{rave.code_profile}\nravepipeline::update_local_snippet(force = TRUE)")),
            RETICULATE_USE_MANAGED_VENV="no") != 0:
        warn("RAVE is updated, but its snippets could not be refreshed. Run rave snippets update to try again.")
    say_done(change.shared_library)


# ---- Ubuntu packages that R packages need (Linux) -------------------------------

# NOTE: OS-specific
def check_system_requirements(change, names=()):
    """Linux only: the Ubuntu packages that the R packages `names` need and that are
    missing, before pak installs anything; with no names, those that the packages of
    update_rave() need. pak itself never installs them here: its sudo cannot ask for
    a password, and it would stop the whole installation when sudo fails
    (R's pak_install()).

    In a terminal the command asks what to do: install them now with sudo, which asks
    for the account's password (the default); show the command and stop, so that an
    administrator can run it; or continue without them, since ready-made R packages
    may not need them. Without a terminal, as in launcher 2's jobs, it prints the list
    and the command, and goes on. It never runs the other commands that pak names,
    such as apt-get update or the Rust installer."""
    if not system.LINUX:
        return
    answer = _system_requirements(change, names)
    if answer is None:
        warn("Could not find out which Ubuntu packages the R packages need, so RAVE goes on without checking.")
        return
    if answer["note"]:
        warn(answer["note"])
    if answer["rust"]:
        print("The R packages tomledit and yaml12 need Rust only when they must be compiled, and RAVE does not "
              "install Rust.")
    missing = answer["missing"]
    if not missing:
        return
    print("The R packages need these Ubuntu packages, which are not installed:")
    for name in missing:
        needed_by = answer["by_package"].get(name, [])
        print(f"  {name}" + (f" (for {', '.join(needed_by)})" if needed_by else ""))
    command = answer["command"]
    if not (sys.stdin and sys.stdin.isatty() and sys.stdout.isatty()):
        print(f"To install them, an administrator can run: {command}")
        print("RAVE goes on without them; R packages that need them may fail to install.")
        return
    choice = None
    while choice not in ("", "i", "s", "c"):
        try:
            choice = input("Install them now with sudo (asks for your password), show the command, "
                           "or continue? [I/s/c] ").strip().lower()
        except EOFError:
            # Nothing more to read: as if the answer were "s"
            print()
            choice = "s"
    if choice == "c":
        return
    if choice == "s":
        fail(f"Run this command, or ask an administrator to run it:\n  {command}\n"
             f"Then run rave {change.rave.given} again.")
    status = system.run(["sudo", "apt-get", "install", "-y", *missing], quiet=False)
    again = _system_requirements(change, names)
    if again is None:
        # The second answer did not come; sudo's own status tells
        again = answer if status != 0 else {"missing": []}
    if again["missing"]:
        fail(f"Ask an administrator to run: {again['command']}")


# NOTE: OS-specific
def _system_requirements(change, names):
    """R's answer: ravemanager:::cli_system_requirements() prints it as JSON on the last
    line of its output, with the Ubuntu packages that are missing, the command that
    installs them, the R packages that need each, whether pak names the Rust installer,
    and a note, such as why pak could not answer. None when R gave no such answer, for
    example when the build's ravemanager is older than the helper. The names reach R as
    arguments, after a word that stops Rscript from reading one as its own option."""
    lines = system.output_of(change.r(
        "invisible(ravemanager:::cli_system_requirements(commandArgs(TRUE)[-1]))", "packages", *names),
        RETICULATE_USE_MANAGED_VENV="no")[1]
    found = [line for line in lines if line.startswith("{")]
    try:
        answer = json.loads(found[-1]) if found else None
    except ValueError:
        return None
    if not isinstance(answer, dict):
        return None

    def names_in(value):
        # A list of names, also when R wrote a single name without the list
        value = [value] if isinstance(value, str) else value
        return value if isinstance(value, list) and all(isinstance(name, str) for name in value) else None

    missing = names_in(answer.get("missing", []))
    by_package = answer.get("by_package") or {}
    if missing is None or not isinstance(by_package, dict):
        return None
    command = answer.get("command")
    rust = answer.get("rust")
    note = answer.get("note")
    return {
        "missing": missing,
        "command": (command if isinstance(command, str) and command else
                    " ".join(["sudo", "apt-get", "install", "-y", *missing])),
        "by_package": {name: names_in(needed_by) or [] for name, needed_by in by_package.items()},
        "rust": rust is True or rust == [True],
        "note": note if isinstance(note, str) else "",
    }


# NOTE: OS-specific
def refresh_r_library_copy(rave):
    """R has a copy of ravemanager, for R without RAVE: on macOS in R's own library, and
    on Linux in <root>/site-library, where the link /usr/lib/R/site-library/ravemanager
    points. One with the installer's marker file is replaced by the build's; any other
    is left alone."""
    copy = f"{rave.r_library}/ravemanager"
    if not os.path.isfile(f"{copy}/RAVE-INSTALLER"):
        return
    new, old = (f"{rave.r_library}/.ravemanager-{which}-{os.getpid()}" for which in ("new", "old"))
    try:
        shutil.copytree(f"{rave.library}/ravemanager", new, symlinks=True)
        with open(f"{new}/RAVE-INSTALLER", "w", encoding="utf-8") as marker:
            marker.write(f"{rave.build_id}\n")
        # The administrators' group may replace it too
        for folder, _, files in os.walk(new):
            for path in (folder, *(os.path.join(folder, name) for name in files)):
                if not os.path.islink(path):
                    os.chmod(path, os.stat(path).st_mode | 0o020)
        os.rename(copy, old)
        try:
            os.rename(new, copy)
        except OSError:
            os.rename(old, copy)
            raise
        shutil.rmtree(old, ignore_errors=True)
    except (OSError, shutil.Error):
        shutil.rmtree(new, ignore_errors=True)
        warn(f"RAVE is updated, but the copy of ravemanager in R's library could not be replaced: {copy}")
