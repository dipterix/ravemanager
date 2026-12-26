"""Everything in the launcher that differs between macOS and Windows.

Each helper checks the system inside, so the code that calls it never asks
which system it runs on. The macOS side is the launcher's code as it was.
Each Windows side is marked "FIXME: To be implemented on windows", names the
way proposed in installer/windows/windows-notes.md, and raises NotOnWindowsYet
until it is written; a few give their Windows answer already (HTTPS is off on
Windows for now, a loaded package cannot be replaced there).

Pure Python: nothing from Django at module level, because launcher/dcf.py,
launcher/rave.py and launcher2/settings.py use this module before Django is
set up. Modules that exist on one system only are imported inside their
branch.
"""
import os
import shlex
import signal
import subprocess
import threading
import zoneinfo
from pathlib import Path

# os.name on Windows
WINDOWS = "nt"

# the zone R passes when it starts the launcher (start_launcher2(), from
# base R's Sys.timezone())
TIME_ZONE_VARIABLE = "RAVE_LAUNCHER2_TIME_ZONE"

# the About page's uninstall line when the build's uninstall script is not known
UNINSTALL_EXAMPLE = "sudo /Applications/rave/r<x.y>/uninstall.sh"


class NotOnWindowsYet(NotImplementedError):
    """A helper whose Windows side is not written yet."""

    def __init__(self, helper: str) -> None:
        super().__init__(f"not on Windows yet: {helper}()")


def _windows(system=None) -> bool:
    """Whether this is Windows (`system`: an os.name to use instead)."""
    return (os.name if system is None else system) == WINDOWS


def owner_username() -> str:
    """The name of the account that runs the launcher."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: os.getlogin() (GetUserNameW: the account that runs this process)
        raise NotOnWindowsYet("owner_username")
    import pwd
    return pwd.getpwuid(os.getuid()).pw_name


def lock_file(stream) -> bool:
    """Take the lock on the open file `stream` without waiting: True when it
    is taken, False when another process holds it. The lock lasts while the
    file stays open. Readers can still read the file (the record in it)."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1) after seeking one byte
        # far past the record (Windows locks also block reading), then seek back
        raise NotOnWindowsYet("lock_file")
    import fcntl
    try:
        fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return False
    return True


def catch_stop():
    """Turn the system's request to stop (SIGTERM, as RAVE.app and R send it)
    into KeyboardInterrupt on the main thread, so the launcher stops its
    poller and Caddy. Gives the function that puts the earlier handling
    back; None off the main thread, where nothing changes."""
    if threading.current_thread() is not threading.main_thread():
        return None
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: the same handler on signal.SIGBREAK (R sends Ctrl+Break: processx interrupt())
        raise NotOnWindowsYet("catch_stop")

    def handle(_signum, _frame):
        raise KeyboardInterrupt()

    previous = signal.signal(signal.SIGTERM, handle)

    def restore():
        if previous is not None:
            signal.signal(signal.SIGTERM, previous)

    return restore


def _known_zone(name: str) -> bool:
    if not name:
        return False
    try:
        zoneinfo.ZoneInfo(name)
    except (ValueError, OSError, zoneinfo.ZoneInfoNotFoundError):
        return False
    return True


def local_time_zone(environ=None, localtime: str = "/etc/localtime") -> str:
    """The zone the launcher shows times in, such as America/New_York: the one
    R passes (RAVE_LAUNCHER2_TIME_ZONE in `environ`, os.environ by default),
    else the zone `localtime` links to (macOS: .../zoneinfo/<zone>), else
    UTC."""
    environ = os.environ if environ is None else environ
    name = environ.get(TIME_ZONE_VARIABLE, "").strip()
    if _known_zone(name):
        return name
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: nothing more when R passes the zone (Sys.timezone() maps "Eastern Standard
        # Time" to America/New_York itself); without R, the registry name and CLDR's table
        raise NotOnWindowsYet("local_time_zone")
    path = os.path.realpath(localtime)
    name = path.rsplit("zoneinfo/", 1)[1] if "zoneinfo/" in path else ""
    return name if _known_zone(name) else "UTC"


def https_supported(system=None) -> bool:
    """Whether the launcher serves HTTPS here (Caddy, a certificate from the
    broker): not on Windows for now, where hosting RAVE is not a goal
    (`system`: an os.name to use instead)."""
    if _windows(system):
        # FIXME: To be implemented on windows
        # Proposed: HTTPS stays off on Windows in the near term; later caddy.exe, and the key,
        # request and default route found without /usr/bin/openssl and /sbin/route (tls.py)
        return False
    return True


def openssl_program() -> str:
    """The openssl program that encrypts the saved servers' tokens."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: the openssl.exe of the installer's conda Python:
        # Path(sys.prefix) / "Library" / "bin" / "openssl.exe"
        raise NotOnWindowsYet("openssl_program")
    return "/usr/bin/openssl"


def open_folder(path) -> None:
    """Show the folder `path` in the system's file browser, without waiting."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: os.startfile(path)
        raise NotOnWindowsYet("open_folder")
    subprocess.Popen(["/usr/bin/open", str(path)], stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run_with_time_limit(argv, timeout=None, **options):
    """subprocess.run(argv, timeout=timeout, **options): the ended process,
    or subprocess.TimeoutExpired when it is still running after `timeout`
    seconds (None: no limit). Stopping it at the limit must stop everything
    it runs: on macOS `rave` hands over to R with exec, so the process is R."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: Popen + communicate(timeout); at the limit stop the whole tree with psutil
        # (rave.exe starts Rscript.exe, which may start R as a separate child)
        raise NotOnWindowsYet("run_with_time_limit")
    return subprocess.run(argv, timeout=timeout, **options)


def uninstall_hint(uninstall: str = "") -> str:
    """The command that removes RAVE, for the About page; `uninstall` is the
    build's uninstall script ("" when it is not known)."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: the uninstaller the .exe installer registers (Settings > Apps > RAVE)
        return "not on Windows yet: uninstall_hint()"
    return f"sudo {shlex.quote(uninstall)}" if uninstall else UNINSTALL_EXAMPLE


def support_dir() -> Path:
    """The account's RAVE folder, the same as R's rave_paths()$support: the
    launcher's data folder and the comments are in it."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: Path(os.environ["APPDATA"]) / "RAVE" (never Documents)
        raise NotOnWindowsYet("support_dir")
    return Path.home() / "Library" / "Application Support" / "RAVE"


def replace_file(temp, target) -> None:
    """Rename the file or folder `temp` to `target` in one step, replacing a
    file `target` (os.replace): a reader sees the old or the new, never half."""
    if _windows():
        # FIXME: To be implemented on windows
        # Proposed: os.replace, retried for about a second on PermissionError (another
        # program, such as the poller or an antivirus, has the file open)
        raise NotOnWindowsYet("replace_file")
    os.replace(temp, target)


def can_replace_loaded_packages(system=None) -> bool:
    """Whether a package that a running RAVE has loaded can be replaced, so a
    job that changes packages may go on while RAVE runs: not on Windows
    (`system`: an os.name to use instead)."""
    if _windows(system):
        # FIXME: To be implemented on windows
        # Proposed: stays False (Windows keeps a loaded package's files locked); to verify
        return False
    return True
