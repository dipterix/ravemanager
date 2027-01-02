"""Everything in the `rave` front that differs between macOS, Linux and Windows.

Each helper checks the system inside, so the code that calls it never asks which
system it runs on. The macOS side was ported from the bash script that macOS ran
before this front, now soft-retired in installer/macos/retired/rave; the Windows side
follows installer/windows/windows-notes.md. Linux (Ubuntu, the RAVE .deb) has the
macOS layout under /opt/rave, with CRAN's Ubuntu R, and keeps the account's files
in ~/.local. The folders here are those of R/system-helpers.R (rave_paths(),
additions_file()), which has R's own helpers; the launcher's are in
inst/launcher2/launcher/system.py.
"""

import os
import re
import shutil
import signal
import subprocess
import sys
import time

# NOTE: OS-specific
# The system: Windows, Linux, and every other system is taken to be macOS
WINDOWS = os.name == "nt"
LINUX = sys.platform.startswith("linux")

# How the messages name the computer
THIS_COMPUTER = "this computer" if WINDOWS or LINUX else "this Mac"
# What has the R that RAVE runs with: CRAN's on macOS and on Linux, RAVE's own copy
# on Windows
HAS_THE_R = "its folder" if WINDOWS else THIS_COMPUTER
# What to do when R's minor version is not the build's ({found} is R's, {minor} the
# build's), when R is missing, and when it does not run. On Linux R is CRAN's Ubuntu
# package, which the RAVE .deb needs but does not hold, and each RAVE .deb is built
# for one minor version of R; elsewhere the RAVE installer installs R.
FIX_THE_R = ("Install the RAVE .deb built for R {found}." if LINUX
             else "Run the RAVE installer again; it installs R {minor}.")
R_MISSING = "R is not installed. " + ("Install the RAVE .deb again." if LINUX else FIX_THE_R)
R_BROKEN = "R could not run. " + (
    "Reinstall it with `sudo apt install --reinstall r-base-core`." if LINUX else FIX_THE_R)
# Whether one installation serves every account of the computer, so that a change
# of its packages needs an administrator. On Windows each account has its own.
SHARED_BY_ACCOUNTS = not WINDOWS
# Whether packages may change under a running RAVE. macOS and Linux let a library
# file be replaced while a process has it loaded, so the RAVE keeps what it has
# loaded; Windows locks the file, and the change would fail part way.
CAN_IGNORE_RUNNING = not WINDOWS
# What install and update say when the look for running RAVEs failed
# (running_pids() gave None). macOS and Linux look with pgrep, which Ubuntu has in
# its package procps; on Windows R looks, and says itself what failed.
RUNNING_UNKNOWN = "could not find out whether RAVE is running" + (
    "." if WINDOWS else ", because pgrep did not work." + (
        " pgrep comes with the Ubuntu package procps; install it with `sudo apt install procps`."
        if LINUX else ""))
# What install says about a package name without a prefix that it knows ({name} is
# the name). Linux's Python has no conda, so there Python packages come only with pip
# (pip-), and R refuses py-.
PACKAGE_PREFIXES = ("Package names start with r- or pip-, as in r-{name} or pip-{name}." if LINUX
                    else "Package names start with r-, py- or pip-, as in r-{name}, py-{name} or pip-{name}.")
# Whether an update takes ready-made packages only: on Windows building one needs
# Rtools (R's update_package_type())
BINARY_PACKAGES_ONLY = WINDOWS


# ---- Paths ----------------------------------------------------------------------

# NOTE: OS-specific
def plain_path(path):
    """`path` as RAVE writes paths: with "/" on Windows too, as R does."""
    return path.replace("\\", "/") if WINDOWS else path


# NOTE: OS-specific
def path_key(path):
    """What two spellings of one path have in common, to compare them. On Windows,
    paths that differ only in case or in the kind of slash are the same."""
    return plain_path(path).lower() if WINDOWS else path


# NOTE: OS-specific
def home():
    """The account's home folder, which a leading "~" stands for; "" when not known.
    It is %USERPROFILE% on Windows and $HOME on macOS and Linux."""
    return plain_path(os.environ.get("USERPROFILE" if WINDOWS else "HOME", ""))


# NOTE: OS-specific
def full_path(path):
    """`path` as a full path: "~/" is the home folder, and any other path that is
    not full starts at the working folder. A full path starts with "/" on macOS and
    Linux, and with a drive and a slash on Windows, where "~" and either slash is the
    home folder too."""
    if path.startswith(("~/", "~\\") if WINDOWS else "~/"):
        return f"{home()}/{plain_path(path[2:])}"
    if WINDOWS:
        drive, rest = os.path.splitdrive(path)
        full = bool(drive) and rest.startswith(("/", "\\"))
        return plain_path(path if full else os.path.abspath(path))
    return path if path.startswith("/") else f"{os.getcwd()}/{path}"


# NOTE: OS-specific
def read_record(path):
    """The text of a record that R may be replacing at this moment, when Windows refuses
    to open it: there it is tried again for up to a second (R's read_record_lines())."""
    end = time.monotonic() + (1 if WINDOWS else 0)
    while True:
        try:
            with open(path, encoding="utf-8", errors="surrogateescape") as file:
                return file.read()
        except PermissionError:
            if time.monotonic() >= end:
                raise
        time.sleep(0.01)


# NOTE: OS-specific
def _app_folder(variable, name):
    """Windows only: %LOCALAPPDATA% or %APPDATA%, or its usual place."""
    return plain_path(os.environ.get(variable, "")) or f"{home()}/AppData/{name}"


# ---- The installation -----------------------------------------------------------

# NOTE: OS-specific
def command_path(file):
    """The `rave` that was run, links resolved, for R and the launcher to call it
    again. `file` is the Python file that runs. In an installation it is
    rave-script.py, and the program beside it runs it: rave.exe on Windows, the
    launcher file rave on macOS and Linux. In a checkout no such program is beside
    it, and the Python file is the command."""
    path = os.path.realpath(file)
    if path.lower().endswith("-script.py"):
        program = path[:-len("-script.py")] + (".exe" if WINDOWS else "")
        if is_program(program):
            path = program
    return plain_path(path)


# NOTE: OS-specific
def build_folder(command):
    """The build that the `rave` at `command` belongs to: macOS and Linux have the
    command in <build>/bin, Windows in <root>/bin, and the build in <root>/current."""
    above = os.path.dirname(os.path.dirname(command))
    return f"{above}/current" if WINDOWS else above


# NOTE: OS-specific
def r_program(root):
    """Rscript: CRAN's on macOS; on Linux CRAN's Ubuntu R, through the link
    <root>/ExternBin/R to its folder /usr/lib/R; on Windows the one of RAVE's own R.
    (There bin/Rscript.exe would go through cmd.exe; the one in bin/x64 is R itself.)"""
    if WINDOWS:
        return f"{root}/ExternBin/R/bin/x64/Rscript.exe"
    if LINUX:
        return f"{root}/ExternBin/R/bin/Rscript"
    return "/Library/Frameworks/R.framework/Resources/bin/Rscript"


# NOTE: OS-specific
def r_library(root):
    """The library where R that RAVE did not start finds the installer's copy of
    ravemanager: that of the packages that come with CRAN's R on macOS, and with
    RAVE's own R on Windows. On Linux it is <root>/site-library, which the
    administrators' group may change; R reaches the copy there through the link
    /usr/lib/R/site-library/ravemanager."""
    if WINDOWS:
        return f"{root}/ExternBin/R/library"
    if LINUX:
        return f"{root}/site-library"
    return "/Library/Frameworks/R.framework/Resources/library"


# NOTE: OS-specific
def python_program(root):
    """The Python of RAVE's environment, from the installer's item "Python for RAVE",
    which is required on macOS and optional on Windows. The program is python.exe in
    the environment's folder on Windows, and bin/python there on macOS. On Linux the
    folder of the same name holds RAVE's Python without conda, so the program is the
    same as on macOS."""
    environment = f"{root}/ExternBin/conda/envs/rave-rpymat-conda-env"
    return f"{environment}/python.exe" if WINDOWS else f"{environment}/bin/python"


# NOTE: OS-specific
def node_program(root):
    """Node.js, an optional item of the installer: node.exe on Windows, bin/node on
    macOS. On Linux, Ubuntu's node (the package nodejs, a Recommends of the .deb); `root` is
    not used there."""
    if LINUX:
        return "/usr/bin/node"
    return f"{root}/ExternBin/nodejs/node.exe" if WINDOWS else f"{root}/ExternBin/nodejs/bin/node"


# NOTE: OS-specific
def launcher_python(root):
    """The Python that runs the launcher. On Windows it is the one that runs this
    front: RAVE's small Python, which has the launcher's packages. On macOS and Linux
    it is the Python of RAVE's environment (python_program())."""
    return plain_path(sys.executable) if WINDOWS else python_program(root)


# NOTE: OS-specific
def caddy_program(root):
    """Caddy, which serves the launcher over HTTPS; "" without it, as on Windows."""
    program = f"{root}/ExternBin/caddy/caddy"
    return program if not WINDOWS and is_program(program) else ""


# NOTE: OS-specific
def default_profile(root):
    """The profile the installer made: <root>/profiles/rave.dcf on macOS and Linux,
    one in %APPDATA% on Windows."""
    if WINDOWS:
        return f"{_app_folder('APPDATA', 'Roaming')}/RAVE/profiles/default.dcf"
    return f"{root}/profiles/rave.dcf"


# NOTE: OS-specific
def additions_file(root):
    """The file that records the packages `rave install` added: in <root>/profiles on
    macOS and Linux, in %LOCALAPPDATA% on Windows."""
    if WINDOWS:
        return f"{_app_folder('LOCALAPPDATA', 'Local')}/RAVE/additions.dcf"
    return f"{root}/profiles/additions.dcf"


# NOTE: OS-specific
def support_folder():
    """The account's RAVE folder (R's rave_paths()$support): RAVE in
    "~/Library/Application Support" on macOS, in ~/.local/share on Linux, in
    %LOCALAPPDATA% on Windows. Linux ignores XDG_DATA_HOME, which the launcher
    service does not get."""
    if WINDOWS:
        return f"{_app_folder('LOCALAPPDATA', 'Local')}/RAVE"
    if LINUX:
        return f"{home()}/.local/share/RAVE"
    return f"{home()}/Library/Application Support/RAVE"


# NOTE: OS-specific
def logs_folder():
    """The account's RAVE logs (R's rave_paths()$logs): ~/Library/Logs/RAVE on macOS,
    ~/.local/state/RAVE/Logs on Linux, Logs in the RAVE folder of %LOCALAPPDATA% on
    Windows. Linux ignores XDG_STATE_HOME, as support_folder() does XDG_DATA_HOME."""
    if WINDOWS:
        return f"{_app_folder('LOCALAPPDATA', 'Local')}/RAVE/Logs"
    if LINUX:
        return f"{home()}/.local/state/RAVE/Logs"
    return f"{home()}/Library/Logs/RAVE"


# NOTE: OS-specific
def jobs_folder():
    """The folder of the jobs' folders, Jobs in the logs (logs_folder())."""
    return f"{logs_folder()}/Jobs"


# NOTE: OS-specific
def launcher_settings_file():
    """The settings of the account's launcher 2: settings.dcf in its data folder,
    launcher2 in the RAVE folder (R's launcher2_home()). The variable
    RAVE_LAUNCHER2_HOME, which may name another folder, does not count here: the
    launcher service of `rave service` never gets it."""
    return f"{support_folder()}/launcher2/settings.dcf"


# NOTE: OS-specific
def launcher_record_file():
    """The record a running launcher 2 writes, with its Pid (that of its R), Port and
    URL: Launcher/launcher.dcf in the logs (R's pkg_start_launcher())."""
    return f"{logs_folder()}/Launcher/launcher.dcf"


# NOTE: OS-specific
def installed_r_minor(rscript):
    """The version of the R of `rscript` ("4.6"), read from its files: starting R to
    ask it takes a second. "" when they do not say, and on macOS and Linux, where R
    is not RAVE's own and is always asked."""
    if not WINDOWS:
        return ""
    folder = os.path.dirname(os.path.dirname(os.path.dirname(rscript)))
    try:
        with open(f"{folder}/library/base/DESCRIPTION", encoding="utf-8", errors="replace") as file:
            found = re.search(r"^Version: *([0-9]+\.[0-9]+)\.", file.read(), re.MULTILINE)
    except OSError:
        return ""
    return found.group(1) if found else ""


# ---- The account ----------------------------------------------------------------

# NOTE: OS-specific
def account_name():
    """The name of this account: Windows tells it, macOS and Linux have it in their
    account records."""
    if WINDOWS:
        return os.getlogin()
    import pwd
    return pwd.getpwuid(os.geteuid()).pw_name


# NOTE: OS-specific
def can_write(folder):
    """Whether this account can make files in `folder`. Windows is asked by making
    one: os.access() knows nothing of its permissions."""
    if not WINDOWS:
        return os.access(folder, os.W_OK)
    path = f"{folder}/.rave-{os.getpid()}-{time.time_ns()}"
    try:
        with open(path, "xb"):
            pass
        os.remove(path)
    except OSError:
        return False
    return True


# ---- Programs -------------------------------------------------------------------

# NOTE: OS-specific
def is_program(path):
    """Whether `path` is a program that program_words() can start. On Windows any
    file counts; on macOS and Linux it must be executable."""
    return os.path.isfile(path) and (WINDOWS or os.access(path, os.X_OK))


def program_words(path):
    """The words that start the program `path`: a Python file (a stand-in of the
    tests) starts with this Python, since Windows starts only programs."""
    return [sys.executable, path] if path.lower().endswith(".py") else [path]


# NOTE: OS-specific
def find_program(name):
    """The full path of the program `name`, looked for on PATH unless it names a
    folder; None when there is none. Windows would look in the working folder
    first, so that a file there could stand in for one of RAVE's programs."""
    if not WINDOWS:
        return shutil.which(name)
    endings = (".com", ".exe", ".bat", ".cmd")
    names = [name] if name.lower().endswith(endings) else [name + ending for ending in endings]
    folders = [""]
    if not re.search(r"[/\\:]", name):
        folders = [folder.strip('"') for folder in os.environ.get("PATH", "").split(os.pathsep)]
        folders = [os.path.join(folder, "") for folder in folders if folder]
    for folder in folders:
        for each in names:
            if os.path.isfile(folder + each):
                return os.path.abspath(folder + each)
    return None


# NOTE: OS-specific
def program_command(program, arguments):
    """What starts `program` with `arguments`, for subprocess: a list, or for a
    batch file on Windows (npm.cmd, conda.bat) a command line that cmd.exe gives to
    it unchanged. In quotes, cmd.exe would still end the quoting at a quote and
    replace %NAME%: a quote is doubled, and an empty piece of the variable `cd`
    after each % leaves no name to replace."""
    if not (WINDOWS and program.lower().endswith((".bat", ".cmd"))):
        return [program, *arguments]

    def quoted(word):
        word = re.sub(r'(\\*)"', r'\1\1""', word)
        word = re.sub(r"(\\+)\Z", r"\1\1", word)
        return '"' + word.replace("%", "%%cd:~,%") + '"'

    words = " ".join([f'"{program}"', *map(quoted, arguments)])
    cmd = f'"{os.environ.get("SystemRoot", "C:/Windows")}\\System32\\cmd.exe"'
    return f'{cmd} /e:ON /v:OFF /d /c "{words}"'


# ---- Running a program ----------------------------------------------------------

def _start(words, quiet=True, **options):
    """Starts a program, with nothing to read when `quiet`. Its output goes where this
    process's goes, after what this process has printed so far."""
    sys.stdout.flush()
    sys.stderr.flush()
    return subprocess.Popen(words, stdin=subprocess.DEVNULL if quiet else None, **options)


def _cannot_start(program, error):
    """Says why a program did not start (Windows may block one that it does not know).
    Returns the exit status that a shell has for that."""
    print(f"{program}: {error.strerror}", file=sys.stderr)
    return 126


# NOTE: OS-specific
def _wait(child):
    """The exit status of `child`, and whether Ctrl+C was pressed meanwhile. The
    child gets that too, and decides what to do about it. On Windows the status is a
    signed number; on macOS and Linux a child ended by a signal has 128 plus its
    number."""
    interrupted = False
    while True:
        try:
            status = child.wait()
        except KeyboardInterrupt:
            interrupted = True
            continue
        break
    if WINDOWS:
        # A status as C has it, a signed number
        return (status - (1 << 32) if status >= 1 << 31 else status), interrupted
    return (status if status >= 0 else 128 - status), interrupted


def run(words, quiet=True, **variables):
    """Runs a program to its end and returns its exit status. `variables` are
    environment variables that only this program gets. Unless `quiet`, the program
    reads this process's standard input, such as the terminal where sudo asks for a
    password. Ctrl+C ends the command that runs it, once the program has ended."""
    try:
        child = _start(words, quiet, env={**os.environ, **variables})
    except OSError as error:
        return _cannot_start(words[0], error)
    status, interrupted = _wait(child)
    if interrupted and status != 0:
        raise SystemExit(130)
    return status


def output_of(words, errors=True, **variables):
    """Runs a program and returns its exit status and the lines it printed. What it
    prints on standard error shows, unless not `errors`. `variables` are environment
    variables that only this program gets."""
    options = {"env": {**os.environ, **variables}} if variables else {}
    try:
        child = _start(words, stdout=subprocess.PIPE, stderr=None if errors else subprocess.DEVNULL, **options)
    except OSError as error:
        return (_cannot_start(words[0], error) if errors else 126), []
    output = child.communicate()[0]
    return child.returncode, output.decode("utf-8", "surrogateescape").splitlines()


# NOTE: OS-specific
def hand_over(words, quiet=True, whole_tree=False, stay=False, name=""):
    """The last thing a command does: the program takes its place, and the program's
    exit status is the command's. `name` is what a program that cannot start is called.

    macOS and Linux replace this process by the program, which so gets its process
    id. That is not to be when something follows (`stay`: the footer of `rave
    --log`). Windows cannot do it: this process waits for the program. With
    `whole_tree`, killing this process then ends the program too, and what the
    program started."""
    if WINDOWS or stay:
        tied = WINDOWS and whole_tree
        try:
            child = _start(words, quiet, creationflags=_CREATE_SUSPENDED if tied else 0)
        except OSError as error:
            raise SystemExit(_cannot_start(name or words[0], error))
        release = _tie_to_this_process(child) if tied else None
        status = _wait(child)[0]
        if release:
            release()
        raise SystemExit(status)
    sys.stdout.flush()
    sys.stderr.flush()
    if quiet:
        os.dup2(os.open(os.devnull, os.O_RDONLY), 0)
    # Python ignores these signals, and a program would inherit that
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    if hasattr(signal, "SIGXFSZ"):
        signal.signal(signal.SIGXFSZ, signal.SIG_DFL)
    try:
        os.execv(words[0], words)
    except OSError as error:
        raise SystemExit(_cannot_start(name or words[0], error))


# NOTE: OS-specific
# Windows only: the flag that starts a process suspended
_CREATE_SUSPENDED = 0x00000004


# NOTE: OS-specific
def _tie_to_this_process(child):
    """Puts `child`, a program started suspended, into a Windows job object that only
    this process holds, and lets it run. When this process is killed, the job goes,
    and with it every process in it. A program that asks for it may leave the job
    (the launcher starts sessions so). Returns a function that lets what is left of
    the job live on, for when the child has ended by itself."""
    import ctypes
    from ctypes import wintypes

    class Limits(ctypes.Structure):  # JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        _fields_ = [
            ("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
            ("LimitFlags", wintypes.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
            ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wintypes.DWORD),
            ("Affinity", ctypes.c_size_t), ("PriorityClass", wintypes.DWORD),
            ("SchedulingClass", wintypes.DWORD), ("IoInfo", ctypes.c_uint64 * 6),
            ("ProcessMemoryLimit", ctypes.c_size_t), ("JobMemoryLimit", ctypes.c_size_t),
            ("PeakProcessMemoryUsed", ctypes.c_size_t), ("PeakJobMemoryUsed", ctypes.c_size_t),
        ]

    KILL_ON_JOB_CLOSE, BREAKAWAY_OK, EXTENDED_LIMITS = 0x2000, 0x0800, 9
    kernel32 = ctypes.WinDLL("kernel32")
    kernel32.CreateJobObjectW.restype = wintypes.HANDLE
    kernel32.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
    kernel32.SetInformationJobObject.argtypes = [
        wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    kernel32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    job = kernel32.CreateJobObjectW(None, None)

    def limit(flags):
        limits = Limits(LimitFlags=flags)
        kernel32.SetInformationJobObject(job, EXTENDED_LIMITS, ctypes.byref(limits), ctypes.sizeof(limits))

    handle = int(child._handle)
    limit(KILL_ON_JOB_CLOSE | BREAKAWAY_OK)
    kernel32.AssignProcessToJobObject(job, handle)
    resume = ctypes.WinDLL("ntdll").NtResumeProcess
    resume.argtypes = [wintypes.HANDLE]
    if resume(handle) != 0:
        child.kill()
    return lambda: limit(0)


# NOTE: OS-specific
def awake(words):
    """The words that run a long command so that the computer stays awake meanwhile,
    when the variable RAVE_KEEP_AWAKE is 1; without it, `words` as they are. Windows
    keeps awake from here until this process ends; macOS runs the command with
    caffeinate; Linux with systemd-inhibit, when a test call shows that the system
    allows it. Linux refuses it to a program that has no login session, such as the
    launcher service and the jobs it starts: the command then runs as it is, and says
    once that the computer may sleep."""
    if os.environ.get("RAVE_KEEP_AWAKE") != "1":
        return words
    if WINDOWS:
        import ctypes
        CONTINUOUS, SYSTEM_REQUIRED = 0x80000000, 0x00000001
        ctypes.WinDLL("kernel32").SetThreadExecutionState(ctypes.c_uint(CONTINUOUS | SYSTEM_REQUIRED))
        return words
    if LINUX:
        inhibit = _inhibit_program()
        return [inhibit, "--what=idle:sleep", *words] if inhibit else words
    return ["/usr/bin/caffeinate", "-i", *words]


# NOTE: OS-specific
# Linux only: systemd-inhibit, once the test call has run ("" when it was refused)
_inhibit = {}


# NOTE: OS-specific
def _inhibit_program():
    """Linux only: systemd-inhibit when the test call `systemd-inhibit
    --what=idle:sleep true` succeeds, else ""; asked once. A refusal is said once."""
    if "program" not in _inhibit:
        program = find_program("systemd-inhibit") or ""
        try:
            allowed = bool(program) and subprocess.run(
                [program, "--what=idle:sleep", "true"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, timeout=10).returncode == 0
        except (OSError, subprocess.SubprocessError):
            allowed = False
        _inhibit["program"] = program if allowed else ""
        if not allowed:
            print("The system refused keep-awake (it needs a login session), so the computer may sleep.",
                  file=sys.stderr)
    return _inhibit["program"]


# NOTE: OS-specific
def running_pids(rave, everyone):
    """The RAVEs of this build that run, as "<pid>, <pid>", or "" when none runs:
    every `rave start` has rave-pkg-start:<BuildId> on its command line. With
    `everyone` those of every account, otherwise this account's. macOS and Linux
    have pgrep (on PATH; Ubuntu has it in the package procps); on Windows R looks.
    None is the answer when the look failed: R could not look, or pgrep could not
    start or ended with an error."""
    if WINDOWS:
        scope = "TRUE" if everyone else "FALSE"
        status, lines = output_of(rave.r(
            f"{rave.code_library}\n"
            f"quit(save = 'no', status = ravemanager:::list_build_sessions({rave.quoted_build_id}, everyone = {scope}))",
            options=["--no-init-file"]))
        return ", ".join(lines) if status == 0 else None
    words = ["pgrep", "-d", ", "]
    if not everyone:
        words += ["-U", str(os.geteuid())]
    status, lines = output_of([*words, "-f", f"rave-pkg-start:{rave.build_id}"])
    # pgrep exits with 0 when it found some, and with 1 when it found none. Any other
    # status is a failure: 2 and 3 are pgrep's errors, and 126 is output_of()'s for a
    # program that could not start, such as a pgrep that is not installed.
    return "\n".join(lines) if status in (0, 1) else None


# ---- This process ---------------------------------------------------------------

# NOTE: OS-specific
def prepare_process():
    """What this process prints is UTF-8, as R's output is; Windows would give a file
    or a pipe the characters of its old code page. On macOS and Linux a reader that
    has gone (`rave --help | head`) ends this process quietly, and LANG is set when
    missing: C.UTF-8 on Linux, which every Ubuntu has (en_US.UTF-8 is often not
    installed there, and R would then fall back to C), en_US.UTF-8 on macOS."""
    # A process started without output has none
    sys.stdout = sys.stdout or open(os.devnull, "w")
    sys.stderr = sys.stderr or open(os.devnull, "w")
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="surrogateescape")
    if not WINDOWS:
        signal.signal(signal.SIGPIPE, signal.SIG_DFL)
        # RAVE.app and the launcher service may start `rave` without it
        os.environ["LANG"] = os.environ.get("LANG") or ("C.UTF-8" if LINUX else "en_US.UTF-8")
