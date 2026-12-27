# A stand-in for `rave` on Windows, which runs no bash script. fake_rave()
# (helper-cli.R) says what it does with its words, copies it to <dir>/rave.py
# with the two texts below filled in, and the tests' R runs it with the Python
# that RAVE_PYTHON names. Python's standard library only.

import datetime
import os
import random
import string
import subprocess
import sys
import time

RSCRIPT = r"@RSCRIPT@"
SERVER = r"@SERVER@"
MARKER = "# rave-pkg-start:test"


def setting(name):
    return os.environ.get(name, "")


def append(path, text):
    with open(path, "ab") as file:
        file.write(text.encode("utf-8"))


def without_profile(words):
    return [word for word in words if not word.startswith("--profile=")]


def run_logged(log, words):
    """`rave --log <log> <words>`, for every command but `start`"""
    began = time.monotonic()
    with open(log, "ab") as output:
        status = subprocess.call([sys.executable, __file__, *words], stdout=output, stderr=subprocess.STDOUT)
    with open(log, "rb") as file:
        whole_lines = file.read()[-1:] in (b"", b"\n")
    finished = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    append(log, "%s# finished %s, exit status %d, %d s\n"
           % ("" if whole_lines else "\n", finished, status, time.monotonic() - began))
    return status


def session_new():
    now = datetime.datetime.now(datetime.timezone.utc)
    letters = "".join(random.choices(string.ascii_uppercase + string.digits, k=4))
    session = "session-%s-UTC-%s" % (now.strftime("%y%m%d-%H%M%S"), letters)
    print(session)
    if setting("RAVE_SESSION_ID_FILE"):
        with open(setting("RAVE_SESSION_ID_FILE"), "w", encoding="utf-8", newline="\n") as file:
            file.write(session + "\n")
    if setting("FAKE_RAVE_SESSION_ROOT"):
        os.makedirs(os.path.join(setting("FAKE_RAVE_SESSION_ROOT"), session), exist_ok=True)
    return int(setting("FAKE_RAVE_NEW_STATUS") or 0)


def start(words, output):
    """`rave start <words>`: R is a process below this one, which waits for it
    and ends with its status, as `rave` does on Windows"""
    given = {words[i]: words[i + 1] for i in range(len(words) - 1) if words[i] in ("--session", "--port")}
    session = given.get("--session", "")
    server = SERVER.replace("@PORT@", given.get("--port", ""))
    # --new-session makes the session's folder, as ravedash::new_session(session_id = ) does,
    # and fails for a session that is there already
    if "--new-session" in words:
        if setting("FAKE_RAVE_NEW_STATUS") not in ("", "0"):
            return int(setting("FAKE_RAVE_NEW_STATUS"))
        if setting("FAKE_RAVE_SESSION_ROOT"):
            folder = os.path.join(setting("FAKE_RAVE_SESSION_ROOT"), session)
            if os.path.exists(folder):
                if output is not None:
                    output.write(("Session [%s] already exists\n" % session).encode("utf-8"))
                return 1
            os.makedirs(folder)
    if setting("FAKE_RAVE_WARN") and setting("RAVE_WARNING_FILE"):
        append(setting("RAVE_WARNING_FILE"), setting("FAKE_RAVE_WARN") + "\n")
    if setting("FAKE_RAVE_ENV_FILE"):
        with open(setting("FAKE_RAVE_ENV_FILE"), "w", encoding="utf-8", newline="\n") as file:
            file.write(os.environ.get("RAVE_SESSION_OWNER", "<unset>") + "\n")
    how = setting("FAKE_RAVE_START")
    if how == "exit":
        return 3
    code = {"silent": ["-e", MARKER, "-e", "Sys.sleep(300)"], "nomarker": ["-e", server]}
    code = code.get(how, ["-e", MARKER, "-e", server])
    return subprocess.call([RSCRIPT, "--no-init-file", *code, "--args", "start", "--session", session],
                           stdout=output, stderr=None if output is None else subprocess.STDOUT)


def main(words):
    output = None
    if words[:1] == ["--log"]:
        log, words = words[1], words[2:]
        os.makedirs(os.path.dirname(log), exist_ok=True)
        append(log, "# command: rave %s\n" % " ".join(words))
        if without_profile(words)[:1] != ["start"]:
            return run_logged(log, words)
        output = open(log, "ab")
    words = without_profile(words)
    if words[:2] == ["session", "new"]:
        return session_new()
    if words[:1] == ["start"]:
        return start(words[1:], output)
    if setting("FAKE_RAVE_TRACE"):
        append(setting("FAKE_RAVE_TRACE"), " ".join(words) + "\n")
    print("ran " + " ".join(words), flush=True)
    seconds = setting("FAKE_RAVE_SLEEP")
    if seconds:
        subprocess.call([sys.executable, "-c", "import time; time.sleep(%s)" % seconds])
    return int(setting("FAKE_RAVE_STATUS") or 0)


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.exit(main(sys.argv[1:]))
