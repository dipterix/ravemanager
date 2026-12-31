"""The installation this `rave` belongs to: its build, its R, and the R code that every
R process begins with."""

import os
import re
import sys

from . import system
from .messages import fail


def r_string(value):
    """`value` as an R string literal."""
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


class Rave:
    """`file` is the Python file that runs. Sets the variables every R process and
    every program gets: R_LIBS, RAVE_PKG_PROFILE and RAVE_PYTHON.

    For tests, and to run a checkout on another build: RAVE_BUILD_DIR replaces the
    build this command is in, RAVE_RSCRIPT its Rscript, RAVE_RLIB the library of its
    R, and RAVE_PKG_PROFILE the installer's profile."""

    def __init__(self, file):
        self.command = system.command_path(file)
        self.build = system.plain_path(
            os.environ.get("RAVE_BUILD_DIR") or system.build_folder(self.command)).rstrip("/")
        self.root = os.path.dirname(self.build)
        self.library = f"{self.build}/library"
        self.rscript = system.plain_path(os.environ.get("RAVE_RSCRIPT") or system.r_program(self.root))
        self.r_library = system.plain_path(os.environ.get("RAVE_RLIB") or system.r_library(self.root))
        self.python = system.python_program(self.root)
        self.node = system.node_program(self.root)
        try:
            with open(f"{self.build}/BUILD", encoding="utf-8", errors="replace") as file:
                build = dict(re.findall(r"^(\w+):[ \t]*(.*?)[ \t]*$", file.read(), re.MULTILINE))
        except OSError:
            build = {}
        self.build_id, self.r_version, self.r_minor = (
            build.get(field, "") for field in ("BuildId", "RVersion", "RMinor"))
        # The command as it was given, without --log, for messages and records; the
        # file given with --profile, or ""; and whether the footer of --log follows
        # the command. main() sets them.
        self.given = ""
        self.profile = ""
        self.footer_follows = False

        os.environ["R_LIBS"] = self.library
        os.environ["RAVE_PKG_PROFILE"] = (
            os.environ.get("RAVE_PKG_PROFILE") or system.default_profile(self.root))
        # For R, which runs a `rave` that is a Python file with it (rave_program())
        os.environ["RAVE_PYTHON"] = system.plain_path(sys.executable)

        self.quoted_library = r_string(self.library)
        self.quoted_build_id = r_string(self.build_id)
        launcher = r_string(f"{self.library}/ravemanager/shell/launcher.R")
        # The first line of every R process. ~/.Renviron can override R_LIBS, so the
        # library is written into the code.
        self.code_library = f".libPaths(c({self.quoted_library}, .libPaths()))"
        self.code_launcher = f"source({launcher})"
        # The comment that names the R processes which change packages
        self.code_change = f"# rave-pkg-change:{self.build_id}"
        # Applies the profile. Separate top-level calls, so each warning shows before
        # what comes next. When RAVE_WARNING_FILE names a file, each warning is also
        # added to it.
        self.code_profile = f"""\
.rave_warn <- function(w) {{ f <- Sys.getenv('RAVE_WARNING_FILE'); if (nzchar(f)) try(cat(conditionMessage(w), '\\n', sep = '', file = f, append = TRUE), silent = TRUE) }}
.rave_profile <- withCallingHandlers(ravemanager:::pkg_profile_path(), warning = .rave_warn)
invisible(withCallingHandlers(ravemanager::use_profile(.rave_profile, auto_install = FALSE, set_config_dir = FALSE, set_cache_dir = FALSE), warning = .rave_warn))
rm(.rave_profile)
withCallingHandlers(ravemanager:::warn_foreign_namespaces({self.quoted_library}), warning = .rave_warn)
rm(.rave_warn)"""

    # ---- Checks before a command ------------------------------------------------

    # NOTE: OS-specific
    def check(self):
        """Before every command but --help: the build is complete, R is there, and R's
        minor version is the build's. The message names what has that R: this Mac
        (CRAN's R) on macOS, this computer (CRAN's Ubuntu R) on Linux, RAVE's folder
        (its own R) on Windows; and what to do (system.FIX_THE_R, R_MISSING and
        R_BROKEN): on Linux install the RAVE .deb built for that R, elsewhere run the
        RAVE installer again."""
        if not self.build_id or not self.r_minor:
            fail(f"RAVE build {self.build_id or os.path.basename(self.build)} is incomplete. "
                 "Run the RAVE installer again.")
        if not system.is_program(self.rscript):
            fail(system.R_MISSING.format(minor=self.r_minor))
        found = system.installed_r_minor(self.rscript) or self._ask_r_minor()
        if not re.match(r"[0-9].*\.[0-9]", found):
            fail(system.R_BROKEN.format(minor=self.r_minor))
        if found != self.r_minor:
            fail(f"RAVE build {self.build_id} needs R {self.r_minor}, but {system.HAS_THE_R} has R {found}. "
                 + system.FIX_THE_R.format(found=found, minor=self.r_minor))
        for package in ("ravemanager", "rave", "docopt"):
            if not os.path.isfile(f"{self.library}/{package}/DESCRIPTION"):
                fail(f"RAVE build {self.build_id} is incomplete. Run the RAVE installer again.")

    def _ask_r_minor(self):
        """R's own answer, from an R that reads no ~/.Rprofile, so that nothing one
        prints gets into it."""
        lines = system.output_of(self.r(
            'cat(R.version$major, ".", strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]], "\\n", sep = "")',
            options=["--vanilla"]))[1]
        return lines[-1] if lines else ""

    def refuse_sudo(self):
        """Commands that write into the account's folders refuse sudo: R would run as
        another account and may keep this account's home folder, so the files would
        belong to that account, and this account's own RAVE could not change them."""
        if os.environ.get("SUDO_USER"):
            fail("RAVE doesn't run under sudo: files it saves in your home folder would belong to another account, "
                 f"and your own RAVE could not change them. Run it without sudo: rave {self.given}")

    # ---- R ----------------------------------------------------------------------

    def r(self, code, *arguments, options=()):
        """The words that start an R which runs `code` with `arguments`."""
        return [*system.program_words(self.rscript), *options, "-e", code, *arguments]

    def hand_over_to_r(self, code, *arguments, options=(), quiet=True, whole_tree=False):
        """The last thing a command does: R takes its place (system.hand_over())."""
        system.hand_over(self.r(code, *arguments, options=options), quiet=quiet,
                         whole_tree=whole_tree, stay=self.footer_follows)
