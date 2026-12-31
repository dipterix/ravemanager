"""Everything in the launcher that differs between macOS, Windows and Linux.

Each helper checks the system inside, so the code that calls it never asks
which system it runs on. The macOS side is the launcher's code as it was; what
the Windows side rests on was tested on Windows 11
(installer/windows/windows-notes.md). Linux is Ubuntu, where each account runs
the launcher as its own systemd user service and opens it in a browser. HTTPS
is off on Windows and Linux for now.

Pure Python: nothing from Django at module level, because launcher/dcf.py,
launcher/rave.py and launcher2/settings.py use this module before Django is
set up. Modules that exist on one system only are imported inside their
branch.
"""
import _thread
import os
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import threading
import time
import zoneinfo
from pathlib import Path

# NOTE: OS-specific
# os.name on Windows
WINDOWS = "nt"
# sys.platform on Linux starts with this
LINUX = "linux"

# the zone R passes when it starts the launcher (start_launcher2(), from
# base R's Sys.timezone())
TIME_ZONE_VARIABLE = "RAVE_LAUNCHER2_TIME_ZONE"

# NOTE: OS-specific
# "yes" when whoever started the launcher keeps its standard input open while
# it should run, and closes it to stop it (R's stop_launcher() on Windows)
STOP_VARIABLE = "RAVE_LAUNCHER2_STOP_ON_EOF"

# NOTE: OS-specific
# the About page's uninstall line when the build's uninstall script is not
# known (macOS), and on Linux, where RAVE is the .deb package "rave"
UNINSTALL_EXAMPLE = "sudo /Applications/rave/r<x.y>/uninstall.sh"
LINUX_UNINSTALL = "sudo apt remove rave"

# NOTE: OS-specific
# the program that shows a folder in the file browser of a Linux desktop, and
# the variables of which one is set when a desktop is there
XDG_OPEN = "xdg-open"
DISPLAY_VARIABLES = ("DISPLAY", "WAYLAND_DISPLAY")
# What Open folder (Apps) and Open of Logs (About) say when open_folder()
# gives the path back
NO_FILE_BROWSER = "No file browser can open folders here. {what} is {path}."

# NOTE: OS-specific
# The byte of the launcher's lock file that is locked on Windows. A lock there
# also keeps others from reading what is locked, so it is far past the record
# (Windows locks bytes past a file's end).
LOCKED_BYTE = 1 << 40

# NOTE: OS-specific
# How long, in seconds, a rename is tried again on Windows while another
# program has the file open
REPLACE_WITHIN = 3.0


# NOTE: OS-specific
def _windows(system=None) -> bool:
    """Whether this is Windows (`system`: an os.name to use instead)."""
    return (os.name if system is None else system) == WINDOWS


# NOTE: OS-specific
def _linux(platform=None) -> bool:
    """Whether this is Linux (`platform`: a sys.platform to use instead)."""
    return (sys.platform if platform is None else platform).startswith(LINUX)


# NOTE: OS-specific
def owner_username() -> str:
    """The name of the account that runs the launcher."""
    if _windows():
        # the account that runs this process (GetUserNameW)
        return os.getlogin()
    import pwd
    return pwd.getpwuid(os.getuid()).pw_name


# NOTE: OS-specific
def lock_file(stream) -> bool:
    """Take the lock on the open file `stream` without waiting: True when it
    is taken, False when another process holds it. The lock lasts while the
    file stays open. Readers can still read the file (the record in it)."""
    if _windows():
        import msvcrt
        descriptor = stream.fileno()
        position = os.lseek(descriptor, 0, os.SEEK_CUR)
        os.lseek(descriptor, LOCKED_BYTE, os.SEEK_SET)
        try:
            msvcrt.locking(descriptor, msvcrt.LK_NBLCK, 1)
        except OSError:
            return False
        finally:
            os.lseek(descriptor, position, os.SEEK_SET)
        return True
    import fcntl
    try:
        fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return False
    return True


# NOTE: OS-specific
def _interrupt_at_end_of(descriptor: int) -> None:
    """Raise KeyboardInterrupt on the main thread once the input `descriptor`
    ends (Windows' way to stop the launcher, catch_stop()). os.read(), not
    sys.stdin: a thread left waiting in sys.stdin would hold its lock while
    Python exits. An input that cannot be read stops nothing."""
    try:
        while os.read(descriptor, 4096):
            pass
    except OSError:
        return
    _thread.interrupt_main()


# NOTE: OS-specific
def catch_stop():
    """Turn the system's request to stop into KeyboardInterrupt on the main
    thread, so the launcher stops its poller and Caddy. On macOS and Linux
    that is SIGTERM, as RAVE.app and R send it. Windows has no such signal:
    there it is the end of the launcher's standard input (STOP_VARIABLE), or
    Ctrl+Break. Gives the function that puts the earlier handling back; None
    off the main thread, where nothing changes."""
    if threading.current_thread() is not threading.main_thread():
        return None

    def handle(_signum, _frame):
        raise KeyboardInterrupt()

    if _windows():
        asked = signal.SIGBREAK
        if os.environ.get(STOP_VARIABLE, "").strip().lower() == "yes":
            threading.Thread(target=_interrupt_at_end_of, args=(0,),
                             name="launcher-stop", daemon=True).start()
    else:
        asked = signal.SIGTERM
    previous = signal.signal(asked, handle)

    def restore():
        if previous is not None:
            signal.signal(asked, previous)

    return restore


def _known_zone(name: str) -> bool:
    if not name:
        return False
    try:
        zoneinfo.ZoneInfo(name)
    except (ValueError, OSError, zoneinfo.ZoneInfoNotFoundError):
        return False
    return True


# NOTE: OS-specific
def local_time_zone(environ=None, localtime: str = "/etc/localtime") -> str:
    """The zone the launcher shows times in, such as America/New_York: the one
    R passes (RAVE_LAUNCHER2_TIME_ZONE in `environ`, os.environ by default),
    else the zone `localtime` links to (macOS and Linux: .../zoneinfo/<zone>;
    Windows has no such link), else UTC."""
    environ = os.environ if environ is None else environ
    name = environ.get(TIME_ZONE_VARIABLE, "").strip()
    if _known_zone(name):
        return name
    if _windows():
        return "UTC"
    path = os.path.realpath(localtime)
    name = path.rsplit("zoneinfo/", 1)[1] if "zoneinfo/" in path else ""
    return name if _known_zone(name) else "UTC"


# NOTE: OS-specific
def https_supported(system=None, platform=None) -> bool:
    """Whether the launcher serves HTTPS here (Caddy, a certificate from the
    broker): not on Windows, where hosting RAVE is not a goal, and not on
    Linux until HTTPS is ported there (`system`: an os.name, `platform`: a
    sys.platform to use instead). To add it: Caddy for the system, and the
    key, request and default route found without /usr/bin/openssl and
    /sbin/route (tls.py); on Linux also a hint for port 443 and one HttpsPort
    for each account."""
    return not (_windows(system) or _linux(platform))


# NOTE: OS-specific
def python_sources(platform=None) -> tuple:
    """Where the Configure page installs Python packages from, the default
    first: "conda" (conda-forge) and "pip" (PyPI). On Linux "pip" alone:
    RAVE's Python there is not a conda environment, and RAVE has no conda
    (`platform`: a sys.platform to use instead)."""
    return ("pip",) if _linux(platform) else ("conda", "pip")


# NOTE: OS-specific
def own_ports(options: dict) -> dict:
    """waitress.serve()'s `options` (launcher/management/commands/
    runlauncher.py) with ports that no other program can share: OSError when
    one is in use. On macOS and Linux they are as they were: a port in use is
    refused there. On Windows waitress shares it (SO_REUSEADDR lets two
    programs listen on one port, and either may get a request), so the
    sockets are bound here, for the launcher alone (SO_EXCLUSIVEADDRUSE)."""
    if not _windows():
        return options
    import socket
    from waitress.adjustments import Adjustments
    sockets = []
    try:
        for family, kind, protocol, address in Adjustments(**options).listen:
            own = socket.socket(family, kind, protocol)
            sockets.append(own)
            own.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
            own.bind(address)
    except OSError:
        for own in sockets:
            own.close()
        raise
    rest = {name: value for name, value in options.items()
            if name not in ("host", "port", "listen")}
    return {**rest, "sockets": sockets}


# NOTE: OS-specific
def openssl_program() -> str:
    """The openssl program of the saved servers' tokens in format v1; "" on
    Windows, where they are in format v2 (token_format())."""
    if _windows():
        return ""
    return "/usr/bin/openssl"


# NOTE: OS-specific
def token_format() -> str:
    """The format a saved server's token is written in (launcher/tokens.py):
    "v1", which needs the openssl program, or "v2", which needs none."""
    return "v2" if _windows() else "v1"


# NOTE: OS-specific
def open_folder(path):
    """Show the folder `path` in the system's file browser, without waiting:
    None when it was handed to the file browser. On Linux that needs a
    desktop (DISPLAY or WAYLAND_DISPLAY set) and the program xdg-open; without
    them, as on a server or in the launcher's systemd service, nothing is
    started and the path is given back, for the page to show instead."""
    if _windows():
        # "explore" opens a folder only, never a program
        os.startfile(os.path.normpath(path), "explore")
        return None
    if _linux():
        program = shutil.which(XDG_OPEN)
        desktop = any(os.environ.get(name, "").strip() for name in DISPLAY_VARIABLES)
        if not (program and desktop):
            return str(path)
        argv = [program, str(path)]
    else:
        argv = ["/usr/bin/open", str(path)]
    subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL)
    return None


# NOTE: OS-specific
def _start_apart(argv, **options):
    """subprocess.Popen(argv) on Windows, with no console window and outside
    the job object the launcher runs in. Windows ends every process of a job
    object together, and what `rave` starts (a RAVE session, a job) outlives
    the launcher. Where the job object lets nothing out, inside it."""
    try:
        return subprocess.Popen(argv, creationflags=(
            subprocess.CREATE_NO_WINDOW | subprocess.CREATE_BREAKAWAY_FROM_JOB), **options)
    except PermissionError:
        return subprocess.Popen(argv, creationflags=subprocess.CREATE_NO_WINDOW, **options)


# NOTE: OS-specific
def _stop_tree(pid: int) -> None:
    """End the process `pid` and everything under it at once (Windows)."""
    import psutil
    try:
        top = psutil.Process(pid)
        processes = [top, *top.children(recursive=True)]
    except psutil.Error:
        return
    for process in processes:
        try:
            process.kill()
        except psutil.Error:
            pass


# NOTE: OS-specific
def run_with_time_limit(argv, timeout=None, **options):
    """subprocess.run(argv, timeout=timeout, **options): the ended process,
    or subprocess.TimeoutExpired when it is still running after `timeout`
    seconds (None: no limit). Stopping it at the limit must stop everything
    it runs: on macOS and Linux `rave` hands over to R with exec, so the
    process is R; on Windows R is a process under rave.exe."""
    if not _windows():
        return subprocess.run(argv, timeout=timeout, **options)
    if options.pop("capture_output", False):
        options.update(stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    process = _start_apart(argv, **options)
    try:
        out, err = process.communicate(timeout=timeout)
    except BaseException as error:
        _stop_tree(process.pid)
        try:
            out, err = process.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        else:
            if isinstance(error, subprocess.TimeoutExpired):
                error.stdout, error.stderr = out, err
        raise
    return subprocess.CompletedProcess(process.args, process.returncode, out, err)


# NOTE: OS-specific
def uninstall_hint(uninstall: str = "") -> dict:
    """How to remove RAVE, for the About page: `how`, `command` (a line to
    run, "" when there is none) and `keeps`. `uninstall` is the build's
    uninstall script ("" when it is not known); on Linux the command is
    always LINUX_UNINSTALL, as RAVE is the .deb package "rave" there."""
    if _windows():
        return {
            "how": "To remove RAVE, open Windows' Settings, then Apps and Installed apps, find "
                   "RAVE and choose Uninstall.",
            "command": "",
            "keeps": "It keeps the subject data, the comments, the logs and the profiles.",
        }
    if _linux():
        return {
            "how": "To remove RAVE, an administrator runs this in a terminal:",
            "command": LINUX_UNINSTALL,
            "keeps": "It keeps R, the subject data, the comments, the logs and the profiles. "
                     "sudo apt purge rave also removes what RAVE added in /opt/rave, except the "
                     "shared data folders.",
        }
    return {
        "how": "To remove RAVE, an administrator runs this in Terminal:",
        "command": f"sudo {shlex.quote(uninstall)}" if uninstall else UNINSTALL_EXAMPLE,
        "keeps": "It lists what it removes and asks first; --dry-run only lists. It keeps R, the "
                 "subject data and the profiles. The installer's README says more, under "
                 "\u201cInstall, replace and uninstall\u201d, \u201cUninstall\u201d.",
    }


# NOTE: OS-specific
def support_dir() -> Path:
    """The account's RAVE folder, the same as R's rave_paths()$support: the
    launcher's data folder and the comments are in it. On Linux it is
    ~/.local/share/RAVE whatever XDG_DATA_HOME says: the launcher's systemd
    service does not see what a login shell sets, so the two would differ."""
    if _windows():
        local = os.environ.get("LOCALAPPDATA", "").strip()
        return (Path(local) if local else Path.home() / "AppData" / "Local") / "RAVE"
    if _linux():
        return Path.home() / ".local" / "share" / "RAVE"
    return Path.home() / "Library" / "Application Support" / "RAVE"


# NOTE: OS-specific
def replace_file(temp, target) -> None:
    """Rename the file or folder `temp` to `target` in one step, replacing a
    file `target` (os.replace): a reader sees the old or the new, never half.
    Windows refuses while another program has either file open (the poller, an
    antivirus), so there it is tried again for REPLACE_WITHIN seconds."""
    if _windows():
        end = time.monotonic() + REPLACE_WITHIN
        while not os.path.isdir(target):
            try:
                os.replace(temp, target)
                return
            except PermissionError:
                if time.monotonic() >= end:
                    raise
            time.sleep(0.01)
    os.replace(temp, target)


# NOTE: OS-specific
def is_link(path) -> bool:
    """Whether `path` is a link to another place: a symbolic link, on Windows
    also a folder junction, which any account can make and which Python does
    not count as a symbolic link."""
    if os.path.islink(path):
        return True
    if not _windows():
        return False
    try:
        return os.lstat(path).st_reparse_tag == stat.IO_REPARSE_TAG_MOUNT_POINT
    except OSError:
        return False


# NOTE: OS-specific
def can_replace_loaded_packages(system=None) -> bool:
    """Whether a package that a running RAVE has loaded can be replaced, so a
    job that changes packages may go on while RAVE runs: not on Windows, where
    R then only warns and puts the old package back (`system`: an os.name to
    use instead)."""
    return not _windows(system)
