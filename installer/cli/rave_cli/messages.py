"""What `rave` says itself: the usage, and why a command fails."""

import sys

from . import system

_USAGE = """\
RAVE command-line interface (RAVE installer)

Usage:
  rave start [options]          Open RAVE
{launcher}
  rave run <program> [args...]  Run a program with RAVE's settings: RAVE's
                                R, Python, Node.js and pandoc come first
  rave update                   Update the profile's RAVE: its R packages,
                                pipelines and snippets (needs the internet)
{install}
{running}
  rave template add <name>...   Download brain templates: a threeBrain
                                template such as N27, or ants-<name> for an
                                ANTs template (needs the internet)
  rave snippets update          Download the latest RAVE snippets
{snippets}
  rave subject install <name|zip|folder|url>
                                Install a RAVE subject
  rave subject openneuro <accession> [--subjects a,b] [--tag <tag>]
                                Install a subject from OpenNeuro
  rave configure python         Check RAVE's Python (no internet needed)
  rave job start|list|show|wait|log|stop|restart|delete|sweep
                                Start, follow and stop work that runs in the
                                background, such as a RAVE session
  rave job restart <job>        Run the work of a failed job again, as a new
                                job
  rave job stop [--force] [--by=<name>] <job>... | --all [--owner=<name>]
                                Stop jobs, or with --all every job that waits
                                or runs; a running install or update stops
                                only with --force
  rave status [--json]          Count the RAVE sessions and jobs; with --json,
                                list them all
  rave profile list|show|check|set|import|vanilla
                                List, show, check, change or import profiles
  rave profile vanilla [--overwrite] [--dry-run]
{vanilla}
  rave info                     Show this installation and its profile
  rave package list [--python]  List the R packages installed in the
                                profile's library, or with --python the
                                Python packages of its Python environment
  rave package missing          List the packages added with rave install
                                that are missing
  rave template list            List the brain templates RAVE offers and the
                                installed ones
  rave subject samples          List the sample subjects
  rave snippets status          Show the state of the RAVE snippets
  rave module list|show         List the RAVE modules, or show one
  rave session new              Make a RAVE session and print its id
  rave session list [--all] [--json]
                                List the sessions of the profile: id, status
                                and port, separated by tabs
  rave session delete <id>      Delete a session that neither runs nor
                                starts: its folder, its Session-<id> log
                                folder and the job that owns it
  rave session stop <id> | --all
                                Stop one session, or with --all the sessions
                                recorded in your account (any RAVE build) and
                                this installation's unrecorded ones
  rave comment edit|reply|settings|apply|report
                                Change the text and tags of a comment a RAVE
                                module saved, reply to it, save its module's
                                pipeline settings beside it, load its settings
                                into a session, or write a report of several
  rave remote add|list|show|test|remove ...
                                Manage saved remote RAVE launcher connections
  rave remote --remote=<name> status|whoami|profile|session|job|comment ...
                                Query and control a remote RAVE launcher via
                                its REST API (non-blocking job start; use
                                job show/wait --timeout=<sec> to wait); comment
                                lists, shows, edits, replies to, archives,
                                exports, reports and reproduces its comments
  rave --log <file> <command> [args...]
                                Run the command and append what it prints to
                                <file>, with a header and a footer
  rave -h | --help              Show this screen
  rave --version                Show version

Commands that list or show things take --json, for output that programs read.

Every command takes --profile <file> (or --profile=<file>): a RAVE profile to
use instead of the installer's, as RAVE_PROFILE_PATH does, except that a
profile with problems stops the command. For `rave run`, it comes before the
program. --log comes before the command, and may be combined with --profile.

{permission}

Run `rave start --help` to see the options for `rave start`.
"""

# NOTE: OS-specific
# The parts of the usage that differ between macOS (_MACOS), Windows (_WINDOWS) and
# Linux (_LINUX)
_LAUNCHER = "  rave launcher [--no-browser]  Open the RAVE launcher"
# macOS and Windows install Python packages with conda (py-) or pip (pip-)
_INSTALL = """\
  rave install r-<name> | py-<name> | pip-<name>...
                                Add R packages to the profile's library, or
                                Python packages (py- with conda, pip- with
                                pip) to its Python environment; numpy and
                                scipy stay as they are (needs the internet)"""

_MACOS = {
    "launcher": _LAUNCHER,
    "install": _INSTALL,
    "running": """\
  rave update|install [--stop-running] [--ignore-running]
                                While RAVE runs, both refuse, unless told to
                                stop it first (--stop-running) or to go on
                                (--ignore-running: open RAVE sessions keep
                                the old packages until restarted)""",
    "snippets": """\
  rave snippets use-shared      Link your snippet folder to the shared one
                                that every account uses; a folder of your
                                own is kept as rave-gists-main.own-<time>""",
    "vanilla": """\
                                For a RAVE installed without the RAVE
                                installer: make the profile local.dcf for it
                                (one that is there is kept, unless
                                --overwrite), and copy its brain templates
                                into the folder every account shares""",
    "permission": """\
update and install change the library and the Python environment of the
profile. The installer's, which every account on this Mac uses, need an
administrator; a profile's own need an account that can write to them.""",
}

_WINDOWS = {
    "launcher": _LAUNCHER,
    "install": _INSTALL,
    "running": """\
  rave update|install [--stop-running]
                                While RAVE runs, both refuse, unless told to
                                stop it first (--stop-running)""",
    "snippets": """\
  rave snippets use-shared      Link your snippet folder to the one RAVE
                                came with; a folder of your own is kept as
                                rave-gists-main.own-<time>""",
    "vanilla": """\
                                For a RAVE installed without the RAVE
                                installer: make the profile user.dcf, which
                                uses that RAVE's data folders (one that is
                                there is kept, unless --overwrite), and copy
                                its brain templates into this RAVE""",
    "permission": """\
update and install change the library and the Python environment of the
profile, so this account must be able to write to them.""",
}


# NOTE: OS-specific
# Linux has the layout of macOS, with `rave service` for the launcher. Its Python has
# no conda, so Python packages come only with pip (pip-).
_LINUX = dict(_MACOS, launcher=_LAUNCHER + """
  rave service enable [--port <number>] [--host <address>]
                                Keep the RAVE launcher running for your
                                account, also after the computer restarts,
                                and print its address; --port and --host
                                change where it listens
  rave service disable|restart|status|log
                                Stop that service, restart it, show its
                                state and address, or show what it printed""", install="""\
  rave install r-<name> | pip-<name>...
                                Add R packages to the profile's library, or
                                Python packages (with pip) to its Python
                                environment; numpy and scipy stay as they
                                are (needs the internet)""", permission="""\
update and install change the library and the Python environment of the
profile. The installer's, which every account on this computer uses, need an
administrator; a profile's own need an account that can write to them.""")


# NOTE: OS-specific
def usage(windows=system.WINDOWS, linux=system.LINUX):
    """The usage, with the parts for Windows, for Linux, or else those for macOS."""
    return _USAGE.format(**(_WINDOWS if windows else _LINUX if linux else _MACOS))


def show_usage():
    """For -h and --help: prints the usage, and the command ends well."""
    sys.stdout.write(usage())
    raise SystemExit(0)


def misused():
    """For words a command does not take: the usage on standard error, and exit status 1."""
    sys.stderr.write(usage())
    raise SystemExit(1)


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


def warn(message):
    print(message, file=sys.stderr)
