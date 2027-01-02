"""`rave service`, Linux only: launcher 2 as a service of this account, which systemd
runs also while nobody is logged in, and starts again when the computer starts.

The RAVE .deb installs the unit file rave-launcher.service
(installer/linux/payload/systemd) into systemd's folder of user units. It runs `rave
launcher --no-browser --exit-on-restart` through /opt/rave/current, as the account,
never as root. Each account turns it on for itself with `rave service enable`, which
also turns on lingering: without it, systemd runs an account's services only while the
account is logged in. The commands run loginctl, `systemctl --user` and `journalctl
--user`.
"""

import ipaddress
import os
import re
import socket
import time
import urllib.parse

from . import system
from .messages import fail, misused, show_usage

# NOTE: OS-specific
# systemd's name of the service, and the name of its program's lines in the journal
# (SyslogIdentifier in the unit file): only these lines are the launcher's own
UNIT = "rave-launcher.service"
IDENTIFIER = "rave-launcher"
# The seconds `enable` waits for the account's service manager, for the launcher's
# record, and then until the launcher answers at the record's address
MANAGER_WAIT = 10
LAUNCHER_WAIT = 60
ANSWER_WAIT = 30


# NOTE: OS-specific
def main(rave, *arguments):
    """`rave service enable [--port <number>] [--host <address>] | disable | restart |
    status | log`. It runs as the account itself, never as root or under sudo, because
    the service is the account's own and runs as the account."""
    if not system.LINUX:
        fail("rave service is for Linux.")
    if "-h" in arguments or "--help" in arguments:
        show_usage()
    if rave.profile:
        fail("rave service does not take --profile; choose profiles inside the launcher.")
    if os.geteuid() == 0 or os.environ.get("SUDO_USER"):
        fail("rave service turns on the RAVE launcher of your own account, so it doesn't run as root or under "
             f"sudo. Run it without sudo: rave {rave.given}\n"
             "An administrator turns the service on for another account with:\n"
             "  sudo loginctl enable-linger <account>\n"
             f"  sudo systemctl --user -M <account>@ enable --now {UNIT}")
    word, rest = (arguments or ("",))[0], arguments[1:]
    commands = {"disable": disable, "restart": restart, "status": status, "log": log}
    if word == "enable":
        enable(rave, _settings_changes(rest))
    elif word in commands and not rest:
        commands[word](rave)
    else:
        misused()


# NOTE: OS-specific
def _settings_changes(words):
    """The launcher settings that `enable` writes, from --port and --host (also as
    --port=<number> and --host=<address>). The launcher would quietly use its default
    instead of a value it cannot use, so such a value stops the command here."""
    changes = {}
    words = list(words)
    while words:
        word = words.pop(0)
        option, equals, value = word.partition("=")
        if option not in ("--port", "--host"):
            misused()
        if not equals:
            if not words:
                fail(f"rave service: {option} needs {'a number' if option == '--port' else 'an address'} after it.")
            value = words.pop(0)
        if option == "--port":
            if not (re.fullmatch(r"[0-9]+", value) and 1024 <= int(value) <= 65535):
                fail("rave service: --port must be a number from 1024 to 65535.")
            changes["Port"] = str(int(value))
        else:
            try:
                changes["Host"] = str(ipaddress.ip_address(value))
            except ValueError:
                fail("rave service: --host must be an IP address, such as 127.0.0.1 or 0.0.0.0.")
    return changes


# ---- The commands -----------------------------------------------------------------

# NOTE: OS-specific
def enable(rave, changes):
    """Turns on lingering for the account, writes `changes` into the launcher's
    settings, and starts the service, now and whenever the computer starts. A service
    that runs already starts again when its settings changed. Prints the launcher's
    address once the launcher answers there."""
    rave.check()
    account = system.account_name()
    # Asked first: where an account may not change lingering (no polkit), it may not
    # turn it on even when an administrator has done that already
    if not _lingering(account) and system.run([_program("loginctl"), "enable-linger", account]) != 0:
        fail("Your account may not turn on lingering, which lets the service run while you are not logged in. "
             f"Ask an administrator to run: sudo loginctl enable-linger {account}\n"
             "Then run rave service enable again.")
    _wait_for_manager()
    before = _state()
    changed = _write_settings(changes)
    if _systemctl("daemon-reload") != 0:
        fail("rave service: the service manager of your account does not answer, so the service cannot start.")
    _systemctl_quietly("reset-failed", UNIT)
    if _systemctl("enable", "--now", UNIT) != 0:
        fail(f"rave service: systemd could not start {UNIT}. rave service status shows why.")
    if changed and before.get("ActiveState") == "active" and _systemctl("restart", UNIT) != 0:
        fail(f"rave service: systemd could not restart {UNIT}. rave service status shows why.")
    _say_address(_wait_for_launcher())


# NOTE: OS-specific
def disable(rave):
    """Stops the service, and it no longer starts by itself. RAVE sessions keep
    running: each runs in a scope of its own, not in the service. Lingering stays on."""
    if _systemctl("disable", "--now", UNIT) != 0:
        fail(f"rave service: systemd could not stop {UNIT}.")
    print("The RAVE launcher service has stopped, and no longer starts by itself. "
          "RAVE sessions that it started keep running.")
    account = system.account_name()
    if _lingering(account):
        print("Lingering stays on, so that what your account runs keeps running while you are not logged in. "
              f"loginctl disable-linger {account} turns it off; when nobody is logged in to your account, "
              "this also stops your RAVE sessions.")


# NOTE: OS-specific
def restart(rave):
    """Starts the service again, also one that has failed, and prints the address once
    the launcher answers there. systemd first reads the unit file again, as for
    `enable`, because a new RAVE .deb may have changed it."""
    rave.check()
    if _systemctl("daemon-reload") != 0:
        fail("rave service: the service manager of your account does not answer, so the service cannot restart.")
    _systemctl_quietly("reset-failed", UNIT)
    if _systemctl("restart", UNIT) != 0:
        fail(f"rave service: systemd could not restart {UNIT}. rave service status shows why.")
    _say_address(_wait_for_launcher())


# NOTE: OS-specific
def status(rave):
    """Whether the service runs and is enabled, the launcher's address, and whether
    lingering is on. For a service that failed, the last lines its program printed,
    such as the message about R's version."""
    state = _state()
    active = state.get("ActiveState", "")
    running = {"active": "yes", "reloading": "yes", "activating": "starting", "deactivating": "stopping",
               "failed": "no, it failed"}.get(active, "no")
    if not state:
        running = "no (the service manager of your account does not answer)"
    print(f"Running: {running}")
    print(f"Enabled: {'yes' if state.get('UnitFileState') == 'enabled' else 'no'}")
    record = _record()
    if _is_running_launcher(state, record):
        print(f"Address: {record.get('URL', '')}")
        other = _other_address(record)
        if other:
            print(f"Other computers: {other}")
    print(f"Lingering: {'yes' if _lingering(system.account_name()) else 'no'}")
    if active == "failed":
        lines = _last_lines()
        if lines:
            print("What it printed last:")
            print("".join(f"  {line}\n" for line in lines), end="")
        print(f"rave service enable and rave service restart first clear the failed state "
              f"(systemctl --user reset-failed {UNIT}).")


# NOTE: OS-specific
def log(rave):
    """The lines the service's program printed, from systemd's journal."""
    system.hand_over([_program("journalctl"), "--user", "-u", UNIT, "-t", IDENTIFIER, "-o", "cat"],
                     quiet=False, stay=rave.footer_follows)


# ---- systemd ----------------------------------------------------------------------

# NOTE: OS-specific
def _program(name):
    """The full path of one of systemd's programs."""
    program = system.find_program(name)
    if not program:
        fail(f"rave service needs systemd's {name}, which is not installed.")
    return program


# NOTE: OS-specific
def _runtime_folder():
    """The account's runtime folder, where `systemctl --user` reaches the account's
    service manager. A shell without a login session (after su, or in a script) may
    lack XDG_RUNTIME_DIR, which names it."""
    return os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"


# NOTE: OS-specific
def _systemctl(*words):
    """Runs `systemctl --user` with `words`, and returns its exit status."""
    return system.run([_program("systemctl"), "--user", *words], XDG_RUNTIME_DIR=_runtime_folder())


# NOTE: OS-specific
def _systemctl_quietly(*words):
    """As _systemctl(), but what systemctl prints does not show."""
    return system.output_of([_program("systemctl"), "--user", *words], errors=False,
                            XDG_RUNTIME_DIR=_runtime_folder())[0]


# NOTE: OS-specific
def _state():
    """The service's ActiveState ("active", "failed" ...), UnitFileState ("enabled"
    ...) and MainPID, the process id of R, which the front became; {} when systemd
    does not answer."""
    code, lines = system.output_of(
        [_program("systemctl"), "--user", "show", UNIT, "--property=ActiveState", "--property=UnitFileState",
         "--property=MainPID"], errors=False, XDG_RUNTIME_DIR=_runtime_folder())
    return dict(line.partition("=")[::2] for line in lines if "=" in line) if code == 0 else {}


# NOTE: OS-specific
def _lingering(account):
    """Whether lingering is on for `account`. loginctl knows no account that neither
    lingers nor is logged in, and then says so with an error."""
    code, lines = system.output_of([_program("loginctl"), "show-user", account, "--property=Linger", "--value"],
                                   errors=False)
    return code == 0 and lines[-1:] == ["yes"]


# NOTE: OS-specific
def _wait_for_manager():
    """Waits up to MANAGER_WAIT seconds for the account's service manager, which
    systemd starts once lingering is on. `systemctl --user` reaches it through the
    file bus (the account's message bus) or systemd/private in the runtime folder."""
    folder = _runtime_folder()
    end = time.monotonic() + MANAGER_WAIT
    while not any(os.path.exists(f"{folder}/{name}") for name in ("bus", "systemd/private")):
        if time.monotonic() >= end:
            return
        time.sleep(0.2)


# NOTE: OS-specific
def _last_lines(count=10):
    """The last lines that the service's program printed, from the journal."""
    journalctl = system.find_program("journalctl")
    if not journalctl:
        return []
    code, lines = system.output_of([journalctl, "--user", "-u", UNIT, "-t", IDENTIFIER, "-o", "cat", "--no-pager",
                                    "-n", str(count)], errors=False)
    return lines if code == 0 else []


# ---- The launcher -----------------------------------------------------------------

# NOTE: OS-specific
def _read_fields(path):
    """The fields of the launcher's settings or record, read as the launcher reads them
    (DcfFile.read() in inst/launcher2/launcher/dcf.py); {} without the file. A line that
    starts with a space or a tab continues the value before it, joined with a line
    break, so a value with such a line is one that the launcher cannot use. Blank lines,
    lines that start with "#" and lines without a colon are skipped, and of two lines of
    one field the last counts."""
    try:
        text = system.read_record(path)
    except OSError:
        return {}
    fields, field = {}, None
    for line in text.lstrip("\ufeff").split("\n"):
        line = line.rstrip("\r")
        if not line.strip() or line.startswith("#"):
            continue
        if line[0] in " \t":
            if field is not None:
                fields[field] += "\n" + line.strip()
            continue
        name, colon, value = line.partition(":")
        name = name.strip()
        if not colon or not name:
            field = None
            continue
        field = name
        fields[field] = value.strip()
    return fields


# NOTE: OS-specific
def _record():
    """The record of the account's running launcher: Pid (that of its R), Port, URL."""
    return _read_fields(system.launcher_record_file())


# NOTE: OS-specific
def _is_running_launcher(state, record):
    """Whether `record` is that of the launcher the service runs: the service is active
    and its main process, R, wrote the record. A record of an earlier run, or of a
    launcher started in a terminal, has another process id."""
    return state.get("ActiveState") == "active" and bool(record.get("Pid")) and record["Pid"] == state.get("MainPID")


# NOTE: OS-specific
def _wait_for_launcher():
    """The record of the launcher the service runs, once the launcher answers at the
    record's address. Launcher 2 writes its record just before it opens its port
    (runlauncher.py), so the record is waited for up to LAUNCHER_WAIT seconds, and then
    the address up to ANSWER_WAIT seconds: a browser that opens the printed address
    finds the launcher. Stops the command, with the last lines the program printed,
    when the service fails or ends, or a wait is over."""
    end = time.monotonic() + LAUNCHER_WAIT
    while True:
        state = _state()
        record = _record()
        if _is_running_launcher(state, record):
            break
        _fail_when_stopped(state)
        if time.monotonic() >= end:
            _fail_with_lines(f"The RAVE launcher did not start within {LAUNCHER_WAIT} seconds.")
        time.sleep(0.5)
    url = record.get("URL", "")
    end = time.monotonic() + ANSWER_WAIT
    while not _answers(url):
        _fail_when_stopped(_state())
        if time.monotonic() >= end:
            _fail_with_lines(f"The RAVE launcher did not answer at {url} within {ANSWER_WAIT} seconds.")
        time.sleep(0.5)
    return record


# NOTE: OS-specific
def _fail_when_stopped(state):
    """Stops the command, with the last lines the program printed, when the service
    failed or ended."""
    if state.get("ActiveState") in ("failed", "inactive"):
        _fail_with_lines("The RAVE launcher service failed." if state["ActiveState"] == "failed"
                         else "The RAVE launcher service ended.")


# NOTE: OS-specific
def _answers(url):
    """Whether a program accepts connections at the host and port of `url`. The
    launcher's record names a loopback address, where the launcher always listens."""
    try:
        parts = urllib.parse.urlsplit(url)
        address = (parts.hostname, parts.port)
    except ValueError:
        return False
    if not all(address):
        return False
    try:
        with socket.create_connection(address, timeout=1):
            return True
    except OSError:
        return False


# NOTE: OS-specific
def _fail_with_lines(message):
    lines = _last_lines()
    if lines:
        message += " What it printed last:\n" + "".join(f"  {line}\n" for line in lines)
    else:
        message += "\n"
    fail(message + "rave service log shows all it printed.")


# NOTE: OS-specific
def _say_address(record):
    print(f"The RAVE launcher runs at {record.get('URL', '')}")
    other = _other_address(record)
    if other:
        print(f"Other computers reach it at {other}")


# NOTE: OS-specific
def _other_address(record):
    """http://<host name>:<port>/ when the launcher also listens on addresses that
    other computers reach: Host in its settings is not a loopback address, as 0.0.0.0
    is not; else "". The launcher uses 127.0.0.1 instead of a Host that is not an IP
    address. The record's URL is always a loopback address."""
    host = _read_fields(system.launcher_settings_file()).get("Host", "")
    try:
        loopback = ipaddress.ip_address(host).is_loopback
    except ValueError:
        loopback = True
    port = record.get("Port", "")
    if loopback or not port:
        return ""
    return f"http://{socket.getfqdn() or socket.gethostname()}:{port}/"


# NOTE: OS-specific
def _write_settings(changes):
    """Writes `changes` into the launcher's settings, settings.dcf, as R's
    launcher2_home() finds it, and keeps everything else in it: a field's line is
    replaced where it is (its continuation lines and later lines of the field go), and
    a field that is not there is added at the end. Returns whether a value changed."""
    path = system.launcher_settings_file()
    if not changes or all(_read_fields(path).get(name) == value for name, value in changes.items()):
        return False
    try:
        with open(path, encoding="utf-8-sig", errors="surrogateescape") as file:
            lines = file.read().split("\n")
    except FileNotFoundError:
        lines = []
    except OSError as error:
        fail(f"rave service: could not read {path}: {error.strerror}")
    if lines[-1:] == [""]:
        lines.pop()
    kept, written, replacing = [], set(), False
    for line in lines:
        bare = line.rstrip("\r")
        # Blank lines and comments, which the launcher skips
        if not bare.strip() or bare.startswith("#"):
            kept.append(line)
            continue
        # A continuation line, of the field before it
        if bare[0] in " \t":
            if not replacing:
                kept.append(line)
            continue
        name, colon, _ = bare.partition(":")
        name = name.strip()
        replacing = bool(colon) and name in changes
        if not replacing:
            kept.append(line)
        elif name not in written:
            kept.append(f"{name}: {changes[name]}")
            written.add(name)
    kept += [f"{name}: {value}" for name, value in changes.items() if name not in written]
    folder = os.path.dirname(path)
    temporary = f"{folder}/.settings.dcf.{os.getpid()}-{time.time_ns()}.tmp"
    try:
        os.makedirs(folder, exist_ok=True)
        with open(temporary, "x", encoding="utf-8", errors="surrogateescape", newline="\n") as file:
            file.write("".join(f"{line}\n" for line in kept))
        os.replace(temporary, path)
    except OSError as error:
        if os.path.exists(temporary):
            os.remove(temporary)
        fail(f"rave service: could not write {path}: {error.strerror}")
    return True
