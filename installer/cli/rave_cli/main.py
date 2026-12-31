"""The options before the command, --log, and which function runs a command."""

import os
import sys
import time
import traceback
from datetime import datetime

from . import content, packages, service, sessions, system
from .installation import Rave
from .messages import fail, show_usage

# Every other word is a command of R's (sessions.r_command())
COMMANDS = {
    "start": sessions.start,
    "launcher": sessions.launcher,
    "run": sessions.run,
    "session": sessions.session,
    "job": sessions.job,
    "remote": sessions.remote,
    "--version": sessions.version,
    "install": packages.install,
    "update": packages.update,
    "template": content.template,
    "snippets": content.snippets,
    "subject": content.subject,
    "configure": content.configure,
    "service": service.main,
}


def main(file):
    """Runs the command that sys.argv holds, and ends this process with its exit
    status. `file` is the Python file that runs."""
    system.prepare_process()
    try:
        rave = Rave(file)
        words, log = take_global_options(rave, sys.argv[1:])
        if log:
            run_logged(rave, words, log)
        else:
            run_command(rave, words)
    except KeyboardInterrupt:
        raise SystemExit(130)


def run_command(rave, words):
    if not words or words[0] in ("", "-h", "--help"):
        show_usage()
    command, *arguments = words
    if command in COMMANDS:
        COMMANDS[command](rave, *arguments)
    else:
        sessions.r_command(rave, *words)


def take_global_options(rave, words):
    """Takes the options that come before the command, and --profile also from among
    the command's own arguments. Returns the other words, and the file of --log or "".

    --profile <file> or --profile=<file>: the profile to use instead of the installer's.
    What follows `remote`, and the program of `run`, is theirs. The file becomes
    RAVE_PROFILE_PATH, which every R process and the program of `run` get, with
    RAVE_PROFILE_STRICT=true: a profile with problems then stops the command instead of
    falling back to the installer's (ravemanager:::pkg_profile_path()).

    --log <file> or --log=<file>: only before the command. Of two, the last one counts.
    """
    needed = {"--log": "a file", "--profile": "a profile file"}
    files = {}
    given, rest = [], []
    words = list(words)
    while words:
        word = words.pop(0)
        option, equals, value = word.partition("=")
        theirs = rest[:1] == ["remote"] or (rest[:1] == ["run"] and len(rest) > 1)
        if (option == "--log" and not rest) or (option == "--profile" and not theirs):
            if not equals:
                if not words:
                    fail(f"rave: {option} needs {needed[option]} after it.")
                value = words.pop(0)
            files[option] = value
            if option == "--profile":
                given += [word] if equals else [word, value]
        else:
            given.append(word)
            rest.append(word)
    rave.given = " ".join(given)
    for option in needed:
        if option in files:
            if not files[option] or files[option].startswith("-"):
                fail(f"rave: {option} needs {needed[option]} after it.")
            files[option] = system.full_path(files[option])
    if "--profile" in files:
        rave.profile = files["--profile"]
        if not os.path.isfile(rave.profile):
            fail(f"rave: no profile file at {rave.profile}.")
        os.environ["RAVE_PROFILE_PATH"] = rave.profile
        os.environ["RAVE_PROFILE_STRICT"] = "true"
    return rest, files.get("--log", "")


def run_logged(rave, words, path):
    """`rave --log <file> <command>`: adds what the command prints to the file, between a
    header and a footer with the exit status and the duration. `start` is the exception:
    on macOS and Linux R takes this process's id, which the launcher records, so
    nothing can follow its output. R/cli-jobs.R and R/cli-job-session.R read these
    lines."""
    def now():
        return datetime.now().astimezone().isoformat(timespec="seconds")

    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        log = open(path, "a", encoding="utf-8", errors="surrogateescape", newline="\n", buffering=1)
        log.write(f"# command: rave {rave.given}\n"
                  f"# profile: {rave.profile or 'installer'}\n"
                  f"# account: {system.account_name()}\n"
                  f"# build: {rave.build_id}\n"
                  f"# pid: {os.getpid()}\n"
                  f"# started: {now()}\n")
        log.flush()
    except OSError:
        fail(f"rave: cannot write to {path}.")
    # From here on, all that this process and the programs it starts print
    os.dup2(log.fileno(), 1)
    os.dup2(log.fileno(), 2)
    sys.stdout = sys.stderr = log
    if words[:1] == ["start"]:
        run_command(rave, words)  # and nothing after it

    rave.footer_follows = True
    began = time.monotonic()
    status = 0
    try:
        run_command(rave, words)
    except SystemExit as end:
        status = end.code or 0
    except KeyboardInterrupt:
        status = 130
    except Exception:
        traceback.print_exc()
        status = 1
    log.flush()
    # Some commands end their output without a newline; the footer is a line
    with open(path, "rb") as written:
        written.seek(-1, os.SEEK_END)
        if written.read() != b"\n":
            log.write("\n")
    log.write(f"# finished {now()}, exit status {status}, {int(time.monotonic() - began)} s\n")
    log.flush()
    raise SystemExit(status)
