"""RAVE itself: start, launcher, run, session, job log and --version, and the commands
that are R's own."""

import os
import re
import shutil
import sys
import tempfile
import time

from . import system
from .installation import r_string
from .messages import fail, misused, show_usage

# ravemanager's session_id_pattern and job_id_pattern
SESSION_ID = r"session-[0-9]{6}-[0-9]{6}-[+-]?[^-]+-[A-Z0-9]{4}"
JOB_ID = r"job-[0-9]{6}-[0-9]{6}-[A-Z0-9]{4}"

# Every command that is R's runs ravemanager:::cli_command(args, root, script): R's
# arguments are `cli`, the root, this command, then the command's words and options.
# Neither it nor the session commands ever name the session marker: with the library's
# line, which puts the root on R's command line, such an R would look like a session.
CLI_CODE = ("quit(save = 'no', status = ravemanager:::cli_command("
            "commandArgs(TRUE)[-(1:3)], commandArgs(TRUE)[[2]], commandArgs(TRUE)[[3]]))")


def _cli(rave, words, quiet=True):
    rave.hand_over_to_r(f"{rave.code_library}\n{CLI_CODE}", "cli", rave.root, rave.command, *words,
                        options=["--no-init-file"], quiet=quiet)


def r_command(rave, *words):
    """The commands that are R's, and any word this command does not know. -h and
    --help anywhere print the usage, with no R."""
    if "-h" in words or "--help" in words:
        show_usage()
    rave.refuse_sudo()
    rave.check()
    if rave.profile:
        words = (*words, f"--profile={rave.profile}")
    _cli(rave, words)


def remote(rave, *words):
    """`rave remote`: everything after it is R's, --profile too, and R reads a token
    from standard input."""
    if "-h" in words or "--help" in words:
        show_usage()
    rave.refuse_sudo()
    rave.check()
    _cli(rave, ["remote", *words], quiet=False)


def start(rave, *arguments):
    """The marker in the code puts rave-pkg-start:<BuildId> on R's command line, by
    which running RAVEs are known. The launcher reads its options with
    commandArgs(TRUE), so they follow the code unchanged."""
    rave.refuse_sudo()
    rave.check()
    rave.hand_over_to_r(
        f"{rave.code_library}\n# rave-pkg-start:{rave.build_id}\n{rave.code_profile}\n{rave.code_launcher}",
        "start", *arguments, quiet=False, whole_tree=True)


# What could send the launcher to another R library, Python, `rave`, Django settings or
# record of who owns it
_REDIRECTIONS = (
    "R_LIBS_USER", "R_LIBS_SITE", "RAVE_CLI", "RAVE_PROFILE_PATH", "RAVE_PROFILE_STRICT",
    "DJANGO_SETTINGS_MODULE", "R_RPYMAT_CONDA_EXE", "R_RPYMAT_CONDA_PREFIX", "R_RPYMAT_CONDA_ENV",
    "R_RPYMAT_ROOT", "RETICULATE_PYTHON", "RETICULATE_PYTHON_FALLBACK", "RAVE_LAUNCHER2_RECORD",
    "RAVE_LAUNCHER2_OWNER_PID", "RAVE_LAUNCHER2_BUILD",
)


def launcher(rave, *arguments):
    """`rave launcher [--no-browser] [--exit-on-restart]`: runs the launcher from this
    installation alone (its R library, Python, Caddy and `rave`), whatever profile or
    variables the account has. With --exit-on-restart a restart asked for in the
    launcher ends it with status 75, for a program that starts it again."""
    for argument in arguments:
        if argument in ("-h", "--help"):
            show_usage()
        if argument not in ("--no-browser", "--exit-on-restart"):
            misused()
    if rave.profile:
        fail("rave launcher does not take --profile; choose profiles inside the launcher.")
    rave.refuse_sudo()
    rave.check()
    python = system.launcher_python(rave.root)
    if not system.is_program(python):
        fail("Python for RAVE isn't installed. Run the RAVE installer again and keep \"Python for RAVE\" ticked.")
    os.environ["RAVE_PKG_PROFILE"] = system.default_profile(rave.root)
    for name in _REDIRECTIONS:
        os.environ.pop(name, None)

    def logical(value):
        return "TRUE" if value else "FALSE"

    rave.hand_over_to_r(f"""\
.libPaths({rave.quoted_library}, include.site = FALSE)
# rave-pkg-launcher:{rave.build_id}
quit(save = 'no', status = ravemanager:::pkg_start_launcher(
  launch_browser = {logical("--no-browser" not in arguments)},
  rave = {r_string(rave.command)},
  python = {r_string(python)},
  caddy = {r_string(system.caddy_program(rave.root))},
  restart = {logical("--exit-on-restart" not in arguments)},
  build_id = {rave.quoted_build_id}
))""", options=["--vanilla"], whole_tree=True)


def session(rave, *arguments):
    """`rave session new | list | stop <id> | stop --all`, and what R knows besides."""
    word, rest = (arguments or ("",))[0], arguments[1:]
    if not word:
        misused()
    if word == "new":
        if rest:
            misused()
        rave.refuse_sudo()
        rave.check()
        # The profile is applied: ravedash::new_session() needs the session root it
        # sets. The id is the last line of standard output, and is also written to
        # the file RAVE_SESSION_ID_FILE names, when it is set.
        rave.hand_over_to_r(f"""\
{rave.code_library}
{rave.code_profile}
.rave_session_id <- ravedash::new_session()$session_id
.rave_id_file <- Sys.getenv('RAVE_SESSION_ID_FILE')
if (nzchar(.rave_id_file)) writeLines(.rave_session_id, .rave_id_file)
cat(.rave_session_id, '\\n', sep = '')""")
    # These two read the profile but never apply it, because use_profile() rewrites the
    # account's RAVE settings; and they read no ~/.Rprofile, since programs parse what
    # they print, also when it is broken
    if word == "list" and not rest:
        rave.check()
        rave.hand_over_to_r(
            f"{rave.code_library}\nquit(save = 'no', status = ravemanager:::session_list_command())",
            "session-list", options=["--no-init-file"])
    if word == "stop":
        if len(rest) != 1:
            misused()
        if rest[0] != "--all" and not re.fullmatch(SESSION_ID, rest[0]):
            fail(f"rave session stop: `{rest[0]}` is not a session id.")
        rave.refuse_sudo()
        rave.check()
        rave.hand_over_to_r(
            f"{rave.code_library}\nquit(save = 'no', status = ravemanager:::session_stop_command("
            "commandArgs(TRUE)[[2]], commandArgs(TRUE)[[3]]))",
            "session-stop", rest[0], rave.root, options=["--no-init-file"])
    r_command(rave, "session", *arguments)


def job(rave, *arguments):
    if arguments and arguments[0] == "log":
        job_log(*arguments[1:])
    else:
        r_command(rave, "job", *arguments)


def job_log(*arguments):
    """`rave job log <job> [--follow]`, with no R: prints the output of the job's runner
    (a runner that failed before it could record why says it there), then the job's start
    log, then its log. With --follow it goes on with what is added to the log until it is
    stopped; a job whose command has not begun has no log to follow yet."""
    follow, ids = False, []
    for argument in arguments:
        if argument in ("-h", "--help"):
            show_usage()
        elif argument == "--follow":
            follow = True
        elif argument.startswith("-") and len(argument) > 1:
            fail(f"rave: unknown option {argument.partition('=')[0]} for job log.")
        else:
            ids.append(argument)
    if len(ids) != 1:
        misused()
    job_id = ids[0]
    if not re.fullmatch(JOB_ID, job_id):
        fail(f"rave job log: `{job_id}` is not a job id.")
    # The names are those R/cli-jobs.R and R/cli-job-runner.R give the files
    folder = f"{system.jobs_folder()}/{job_id}"
    if not os.path.isfile(f"{folder}/job.dcf"):
        fail(f"rave job log: no job {job_id}")
    with open(f"{folder}/job.dcf", encoding="utf-8", errors="surrogateescape") as file:
        record = file.read()

    def field(name):
        found = re.search(rf"^{name}:[ \t]*(.*)$", record, re.MULTILINE)
        return found.group(1) if found else ""

    output = sys.stdout.buffer
    for path in (f"{folder}/runner.log", field("StartLog")):
        if os.path.isfile(path):
            with open(path, "rb") as file:
                shutil.copyfileobj(file, output)
    output.flush()
    log = field("Log")
    if not os.path.isfile(log):
        if follow:
            fail(f"rave job log: {job_id} has no log yet.")
        return
    # Opened anew each time: Windows would not delete a job whose log is open. The end of
    # a log that has gone is the end here too.
    place = 0
    while os.path.isfile(log):
        with open(log, "rb") as file:
            file.seek(place)
            shutil.copyfileobj(file, output)
            place = file.tell()
        output.flush()
        if not follow:
            return
        time.sleep(0.25)


def version(rave, *_):
    rave.check()
    print(f"RAVE installer build {rave.build_id} (R {rave.r_version or rave.r_minor})")
    # Python prints "Python <x.y.z>", Node.js "v<version>"
    for program, form in ((rave.python, "{} (RAVE's environment)"), (rave.node, "Node.js {}")):
        if system.is_program(program):
            status, lines = system.output_of([*system.program_words(program), "--version"])
            if status == 0 and lines:
                print(form.format(re.sub("^v", "", lines[0])))
    rave.hand_over_to_r(f"{rave.code_library}\n{rave.code_launcher}", "--version", quiet=False)


def run(rave, *arguments):
    """`rave run <program> [args...]`: the program gets R_LIBS, RAVE_PKG_PROFILE and the
    variables the profile sets, PATH included, with RAVE's programs first. Its standard
    input and output are this command's, and so is its exit status; nothing else is ever
    written to standard output, which a program may talk over."""
    if not arguments:
        misused()
    if arguments[0] in ("-h", "--help"):
        show_usage()
    rave.refuse_sudo()
    rave.check()
    for name, value in _profile_variables(rave).items():
        if value is None:
            os.environ.pop(name, None)
        else:
            os.environ[name] = value
    program = system.find_program(arguments[0])
    if program is None:
        print(f"rave run: {arguments[0]}: command not found", file=sys.stderr)
        raise SystemExit(127)
    system.hand_over(system.program_command(program, arguments[1:]), quiet=False, whole_tree=True,
                     stay=rave.footer_follows, name=f"rave run: {arguments[0]}")


def _profile_variables(rave):
    """The variables the profile sets, as `rave start` gets them: {name: value}, None
    for one it unsets. They come from an R that reads no ~/.Rprofile or ~/.Renviron,
    through a file (write_env_records(): records that end with a NUL byte). A list
    without its end means R stopped, which it has explained: the program doesn't run."""
    handle, path = tempfile.mkstemp(prefix="rave-run-")
    os.close(handle)
    # R changes PATH for itself on Windows; the program's PATH comes from this one
    os.environ["RAVE_RUN_PATH"] = os.environ.get("PATH", "")
    try:
        system.output_of(rave.r(f"""\
{rave.code_library}
Sys.setenv(PATH = Sys.getenv('RAVE_RUN_PATH'))
ravemanager:::write_env_records(ravemanager:::pkg_profile_env(ravemanager:::pkg_profile_path()), commandArgs(TRUE)[[1]])""",
                                system.plain_path(path), options=["--vanilla"]))
        with open(path, encoding="utf-8", errors="surrogateescape", newline="") as file:
            records = file.read().split("\0")
    finally:
        del os.environ["RAVE_RUN_PATH"]
        os.remove(path)
    # The last record is RAVE_RUN_END, and nothing follows its NUL byte
    variables = [record.partition("=") for record in records[:-2]]
    if records[-2:] != ["RAVE_RUN_END", ""] or not all(
            re.fullmatch("[A-Za-z_][A-Za-z0-9_]*", name) for name, _, _ in variables):
        fail("rave run: RAVE's profile could not be applied.")
    return {name: value if given else None for name, given, value in variables}
