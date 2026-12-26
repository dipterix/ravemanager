"""Builds the RAVE installer for Windows (x64) in stages. Run it from anywhere, with any
Python 3.9 or newer: python installer/windows/build.py --help. installer/windows/README.md
("The build") describes the stages, the build folder and the checks.

The options are checked before anything is written or downloaded. Then every stage runs its
steps, steps/<stage>.R and after it steps/<stage>.py (one of them is enough), in a clean
environment (clean_environment()), with their output in <build folder>/logs/<stage>.log.
installer/macos/build.sh does the same on a Mac.

For tests: RAVE_BUILD_RSCRIPT replaces the build's own Rscript, RAVE_BUILD_STEPS the steps
folder, and RAVE_BUILD_PINS the pins file."""

import getpass
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from helpers import fail, fetch, read_dcf, remove_tree  # noqa: E402

STAGES = ["r", "library", "assets", "pandoc", "nodejs", "python", "conda", "app", "info", "sign", "check", "setup"]
R_RELEASE_URL = "https://cloud.r-project.org/src/base/VERSION-INFO.dcf"
# Windows' own programs stop at paths over 259 characters. The longest one in a build (a
# font of jupyterlab, in roots/conda) takes 197 after the build folder.
LONGEST_FOLDER = 62
# Miniforge's installer takes no other path, and R would use the short form of one with a space
PLAIN_FOLDER = re.compile(r"[A-Za-z]:[\w.~\\-]+", re.ASCII)
# Passed from this shell into the steps when set: proxies, and the commits to ship
PASSTHROUGH = ["http_proxy", "https_proxy", "all_proxy", "no_proxy", "RAVE_PIPELINES_COMMIT", "RAVE_GISTS_COMMIT"]

USAGE = """\
Builds the RAVE installer for Windows (x64), stage by stage.

Usage:
  python installer/windows/build.py [options]

Options:
  --r-version <version>  The R the installer brings: a full version such as
                         4.6.2, or release (CRAN's current release, read from
                         cloud.r-project.org). Default: RVersion in pins.dcf,
                         the one whose SHA-256 is pinned; the installer of
                         another version must have a valid signature.
  --build-id <id>        The build id, which is the installer's version:
                         YYYY.MM.N. Default: this month's YYYY.MM.0.
  --build-dir <folder>   The build folder; it must be outside this checkout, and
                         its path may have {longest} characters.
                         Default: %TEMP%\\rave-installer\\<build id>
  --stages <list>        The stages to run, comma separated. They run in the
                         order below, whatever order the list has. Default:
                         every stage.
  --no-sign              Do not sign; recorded for the sign and setup stages.
  --quick                Make a setup program for tests only: larger, in half
                         the time, and without asking for stage check.
  -h, --help             Show this screen.

Stages, in order:
  {stages}

Environment:
  RAVE_PIPELINES_COMMIT, RAVE_GISTS_COMMIT
                         The commits of rave-pipelines and rave-gists to ship
                         (default: the HEAD of each repository)
  RAVE_BUILD_RSCRIPT     Rscript to use instead of the one stage r makes (for
                         tests)
  RAVE_BUILD_STEPS       A folder of steps to use instead of steps/ (for tests)
  RAVE_BUILD_PINS        A pins file to use instead of installer/windows/pins.dcf
                         (for tests)

installer/windows/README.md ("The build") describes the stages.""".format(
    longest=LONGEST_FOLDER, stages=", ".join(STAGES))


def usage_fail(message):
    print(message, USAGE, sep="\n", file=sys.stderr)
    sys.exit(1)


def read_options(words):
    """The options as a dict; ends this program for --help and for what it does not know."""
    options = {"--r-version": "", "--build-id": "", "--build-dir": "", "--stages": None, "--no-sign": False,
               "--quick": False}
    words = list(words)
    while words:
        word = words.pop(0)
        name, equals, value = word.partition("=")
        if word in ("-h", "--help"):
            print(USAGE)
            sys.exit(0)
        if word in ("--no-sign", "--quick"):
            options[word] = True
        elif name not in options or name in ("--no-sign", "--quick"):
            usage_fail(f"Unknown option: {word}")
        elif equals:
            options[name] = value
        elif not words or words[0].startswith("-"):
            usage_fail(f"Option {name} needs a value.")
        else:
            options[name] = words.pop(0)
    return options


def chosen_stages(text):
    """The stages in their own order, each once."""
    if text is None:
        return STAGES
    wanted = [part.strip() for part in text.split(",") if part.strip()]
    for part in wanted:
        if part not in STAGES:
            fail(f"Unknown stage: {part}. Valid stages: {', '.join(STAGES)}.")
    return [stage for stage in STAGES if stage in wanted] or fail("--stages needs at least one stage.")


class Build:
    def __init__(self, options):
        # YYYY.MM.N (or test id 0000.0.N)
        self.id = options["--build-id"] or time.strftime("%Y.%m.0")
        if not re.fullmatch(r"\d{4}[.](0[1-9]|1[0-2])[.](0|[1-9]\d*)|0000[.]0[.](0|[1-9]\d*)", self.id):
            fail(f"--build-id must be YYYY.MM.N, for example 2026.12.0 (got: {self.id}).")
        self.stages = chosen_stages(options["--stages"])
        self.sign, self.quick = not options["--no-sign"], options["--quick"]
        self.installer = Path(__file__).resolve().parent
        self.checkout = self.installer.parent.parent
        self.steps = Path(os.environ.get("RAVE_BUILD_STEPS") or self.installer / "steps").resolve()
        self.pins = Path(os.environ.get("RAVE_BUILD_PINS") or self.installer / "pins.dcf").resolve()
        if not self.pins.is_file():
            fail(f"No pins file: {self.pins}")
        given = options["--build-dir"] or os.path.join(tempfile.gettempdir(), "rave-installer", self.id)
        # Long names in place of 8.3 ones (RUNNER~1), as programs write the path themselves
        self.dir = Path(given).resolve()
        if self.checkout in (self.dir, *self.dir.parents):
            fail("The build folder must be outside the ravemanager checkout, because R CMD build copies the "
                 f"checkout: {given}")
        if not PLAIN_FOLDER.fullmatch(str(self.dir)):
            fail(f"The path of the build folder may have only the letters A to Z, digits and - _ . ~ in it. Name "
                 f"another one with --build-dir: {self.dir}")
        if len(str(self.dir)) > LONGEST_FOLDER:
            fail(f"The path of the build folder has {len(str(self.dir))} characters, and may have {LONGEST_FOLDER}: "
                 f"files deep inside it would have longer paths than Windows' programs can use. Name a shorter "
                 f"one with --build-dir: {self.dir}")
        if sys.platform != "win32" or os.environ.get("PROCESSOR_ARCHITECTURE", "").upper() != "AMD64":
            fail("The RAVE installer for Windows builds on 64-bit Windows (x64) only.")
        self.r_version = self.find_r_version(options["--r-version"])
        self.rscript = os.environ.get("RAVE_BUILD_RSCRIPT") or self.dir / "roots" / "r" / "bin" / "x64" / "Rscript.exe"
        for stage in self.stages:
            if not self.steps_of(stage):
                fail(f"Stage {stage} is not built yet: no {stage}.py or {stage}.R in {self.steps}.")

    def find_r_version(self, given):
        if given not in ("", "release") and not re.fullmatch(r"\d+[.]\d+[.]\d+", given):
            fail(f"--r-version must be a full R version such as 4.6.2, or release (got: {given}).")
        if given != "release":
            return given or read_dcf(self.pins)["RVersion"]
        with fetch(R_RELEASE_URL) as page:
            found = re.search(r"^Release:\s*(\d+[.]\d+[.]\d+)\s*$", page.read().decode(), re.M)
        return found[1] if found else fail(f"Cannot read R's release version from {R_RELEASE_URL}.")

    def steps_of(self, stage):
        return [step for step in (self.steps / f"{stage}.R", self.steps / f"{stage}.py") if step.is_file()]

    def clean_environment(self, stage, temporary):
        """What the steps of `stage` get: Windows' own variables, a home folder in the build
        folder, the build's facts, and the PASSTHROUGH variables that are set."""
        windows, home = os.environ["SystemRoot"], self.dir / "home"
        nothing = self.dir / "no-such-library"
        system = Path(windows, "System32")
        path = [system, windows, system / "Wbem", system / "WindowsPowerShell" / "v1.0"]
        git = shutil.which("git")
        variables = {
            **{name: os.environ[name] for name in ("SystemDrive", "ComSpec", "ProgramData", "ProgramFiles", "OS",
                                                   "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE")
               if name in os.environ},
            "SystemRoot": windows, "windir": windows, "PATHEXT": ".COM;.EXE;.BAT;.CMD",
            "PATH": os.pathsep.join(str(folder) for folder in [*path, *([os.path.dirname(git)] if git else [])]),
            "TEMP": temporary, "TMP": temporary, "TMPDIR": temporary,
            # R's "~" is R_USER
            "USERPROFILE": home, "HOME": home, "R_USER": home, "USERNAME": getpass.getuser(),
            "APPDATA": home / "AppData" / "Roaming", "LOCALAPPDATA": home / "AppData" / "Local",
            # The setup makes the .pyc files, as they name the folder that they were made in
            "LANGUAGE": "en", "PYTHONUTF8": "1", "PYTHONDONTWRITEBYTECODE": "1",
            "R_LIBS_USER": nothing, "R_LIBS_SITE": nothing, "R_PKG_CACHE_DIR": self.dir / "cache",
            "PKG_USE_BIOCONDUCTOR": "false", "PKG_SYSREQS": "false", "PKG_SYSREQS_DB_UPDATE": "false",
            "GIT_TERMINAL_PROMPT": "0",
            "RAVE_BUILD_DIR": self.dir, "RAVE_BUILD_ID": self.id, "RAVE_BUILD_R_VERSION": self.r_version,
            "RAVE_BUILD_R_MINOR": self.r_version.rpartition(".")[0], "RAVE_BUILD_INSTALLER": self.installer,
            "RAVE_BUILD_PINS": self.pins, "RAVE_BUILD_CHECKOUT": self.checkout,
            "RAVE_BUILD_HELPERS": self.checkout / "installer" / "common" / "R" / "helpers.R",
            "RAVE_BUILD_RSCRIPT": self.rscript, "RAVE_BUILD_SIGN": str(self.sign).lower(),
            "RAVE_BUILD_QUICK": str(self.quick).lower(),
            "RAVE_BUILD_STAGE": stage, "RAVE_BUILD_LOG": self.dir / "logs" / f"{stage}.log",
        }
        library = self.dir / "roots" / "build" / "library"
        if stage == "library":
            variables["R_LIBS"] = self.dir / "tools-lib"
        elif stage in ("assets", "conda"):
            variables["R_LIBS"] = library
        if stage == "assets":
            variables["R_USER_DATA_DIR"] = self.dir / "roots" / "shared"
        # Paths have "/", which every program here takes, except in Windows' own variables
        plain = ("RAVE_BUILD_", "R_")
        variables = {name: str(value).replace("\\", "/") if name.startswith(plain) else str(value)
                     for name, value in variables.items()}
        return {**variables, **{name: os.environ[name] for name in PASSTHROUGH if name in os.environ}}

    def make_folders(self):
        roots = [f"roots/{name}" for name in ("build/library", "shared", "pandoc", "conda", "nodejs", "r", "python", "bin",
                                              "app")]
        for name in ("logs", "state", "cran", "downloads", "cache", "tools-lib", "smoke", "out", "tmp",
                     "home/AppData/Roaming", "home/AppData/Local", *roots):
            (self.dir / name).mkdir(parents=True, exist_ok=True)
        # For the sign and setup stages
        (self.dir / "state" / "run.dcf").write_text(f"Sign: {str(self.sign).lower()}\n", encoding="utf-8")

    def run_stage(self, stage, temporary):
        """Runs one stage: one line on stdout; when it fails, the end of its log on stderr."""
        log = self.dir / "logs" / f"{stage}.log"
        environment = self.clean_environment(stage, temporary)
        print(f"{stage} ... ", end="", flush=True)
        started = time.time()
        with open(log, "w", encoding="utf-8") as out:
            print(f"== Stage {stage} of build {self.id}, started {time.strftime('%Y-%m-%d %H:%M:%S %z')}", file=out)
            for step in self.steps_of(stage):
                print(f"== Step: {step}", file=out, flush=True)
                program = [self.rscript, "--vanilla"] if step.suffix == ".R" else [sys.executable, "-I", "-B", "-X", "utf8"]
                try:
                    status = subprocess.run([*map(str, program), str(step)], cwd=self.dir, env=environment,
                                            stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT).returncode
                except FileNotFoundError:
                    status = 1
                    print(f"No {program[0]}: run stage r first.", file=out, flush=True)
                if status:
                    break
        seconds = round(time.time() - started)
        print(f"{'failed' if status else 'done'} ({seconds} s)", flush=True)
        if status:
            lines = log.read_text(encoding="utf-8", errors="replace").splitlines()[-20:]
            print(f"Stage {stage} failed (exit status {status}). The end of its log:", *("  " + line for line in lines),
                  f"Log: {log}", sep="\n", file=sys.stderr)
        return not status

    def run(self):
        print(f"RAVE installer build {self.id} for R {self.r_version}")
        print(f"Build folder: {self.dir}")
        if not self.sign:
            print("Sign: false")
        self.make_folders()
        # Outside the build folder: what is left in here never ships. With long names too: stage conda
        # looks for this path in the files it makes here
        temporary = Path(tempfile.mkdtemp(prefix="rave-")).resolve()
        try:
            for stage in self.stages:
                if not self.run_stage(stage, temporary):
                    sys.exit(1)
        finally:
            remove_tree(temporary)
        print(f"Build {self.id}: the stages ran ({' '.join(self.stages)}). Logs: {self.dir / 'logs'}")


if __name__ == "__main__":
    # What a stage prints may have letters the console's own code page lacks
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(errors="replace")
    Build(read_options(sys.argv[1:])).run()
