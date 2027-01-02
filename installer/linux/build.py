# NOTE: OS-specific
# Every function in this file serves the Linux build only.
"""Builds the RAVE .deb for Ubuntu in stages. Run it as root in an Ubuntu 24.04 container,
with Ubuntu's python3: python3 installer/linux/build.py --help.
`python3 installer/linux/docker.py build` makes such a container on a developer's
computer and runs this program in it.

The options are checked before anything is written or downloaded. Then every stage runs its
steps, steps/<stage>.R and after it steps/<stage>.py (one of them is enough), as separate
programs in a clean environment (clean_environment()), with their output in
<build folder>/logs/<stage>.log and their facts in <build folder>/state/<stage>.dcf.
installer/windows/build.py does the same on Windows. Unlike there, the files of RAVE are made
at their final paths, in the macOS layout under /opt/rave (helpers.final_folders()), because
the .deb ships them from there; the build folder holds only logs, state, downloads and caches.

For tests: RAVE_BUILD_ROOT replaces /opt/rave, RAVE_BUILD_RSCRIPT the build's own Rscript,
RAVE_BUILD_STEPS the steps folder, and RAVE_BUILD_PINS the pins file."""

import os
import pwd
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from helpers import debian_arch, fail, final_folders, os_release, read_dcf, remove_tree  # noqa: E402

# No stages pandoc and nodejs: RAVE uses Ubuntu's pandoc and Node.js, which stage r installs
STAGES = ["r", "library", "assets", "python", "info", "check", "deb"]
# The Ubuntu releases that this build has been made for
UBUNTU_RELEASES = ["24.04"]
ROOT = "/opt/rave"
# Passed from this shell into the steps when set: proxies, the time zone, and the commits to ship
PASSTHROUGH = ["http_proxy", "https_proxy", "all_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "TZ",
               "RAVE_PIPELINES_COMMIT", "RAVE_GISTS_COMMIT"]

USAGE = """\
Builds the RAVE .deb for Ubuntu, stage by stage, as root in an Ubuntu {ubuntu} container.

Usage:
  python3 installer/linux/build.py [options]

Options:
  --r-minor <x.y>        The minor version of R that the build is for, such as
                         4.6; stage r stops unless CRAN's repository offers it.
                         Default: the minor version of RVersion in pins.dcf.
  --build-id <id>        The build id, which is the .deb's version: YYYY.MM.N.
                         Default: this month's YYYY.MM.0.
  --build-dir <folder>   The build folder (logs, state, downloads, caches); it
                         must be outside this checkout and outside {root}.
                         Default: {temp}/rave-installer/<build id>
  --stages <list>        The stages to run, comma separated. They run in the
                         order below, whatever order the list has. Default:
                         every stage.
  -h, --help             Show this screen.

Stages, in order:
  {stages}

The files of RAVE are made at their final paths under {root}.

Environment:
  RAVE_PIPELINES_COMMIT, RAVE_GISTS_COMMIT
                         The commits of rave-pipelines and rave-gists to ship
                         (default: the HEAD of each repository)
  RAVE_BUILD_ROOT        A folder to use instead of {root} (for tests)
  RAVE_BUILD_RSCRIPT     Rscript to use instead of the one stage r links (for
                         tests)
  RAVE_BUILD_STEPS       A folder of steps to use instead of steps/ (for tests)
  RAVE_BUILD_PINS        A pins file to use instead of installer/linux/pins.dcf
                         (for tests)""".format(ubuntu=" or ".join(UBUNTU_RELEASES), root=ROOT,
                                               temp=tempfile.gettempdir(), stages=", ".join(STAGES))


def usage_fail(message):
    print(message, USAGE, sep="\n", file=sys.stderr)
    sys.exit(1)


def read_options(words):
    """The options as a dict; ends this program for --help and for what it does not know."""
    options = {"--r-minor": "", "--build-id": "", "--build-dir": "", "--stages": None}
    words = list(words)
    while words:
        word = words.pop(0)
        name, equals, value = word.partition("=")
        if word in ("-h", "--help"):
            print(USAGE)
            sys.exit(0)
        if name not in options:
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
        self.installer = Path(__file__).resolve().parent
        self.checkout = self.installer.parent.parent
        self.steps = Path(os.environ.get("RAVE_BUILD_STEPS") or self.installer / "steps").resolve()
        self.pins = Path(os.environ.get("RAVE_BUILD_PINS") or self.installer / "pins.dcf").resolve()
        if not self.pins.is_file():
            fail(f"No pins file: {self.pins}")
        self.pinned_r = read_dcf(self.pins).get("RVersion", "")
        self.r_minor = options["--r-minor"] or ".".join(self.pinned_r.split(".")[:2])
        if not re.fullmatch(r"\d+[.]\d+", self.r_minor):
            fail(f"--r-minor must be a minor version of R such as 4.6 (got: {self.r_minor or 'nothing'}; "
                 f"RVersion in {self.pins}: {self.pinned_r or 'none'}).")
        self.root = Path(os.environ.get("RAVE_BUILD_ROOT") or ROOT).resolve()
        given = options["--build-dir"] or os.path.join(tempfile.gettempdir(), "rave-installer", self.id)
        self.dir = Path(given).resolve()
        for folder, name in ((self.checkout, "the ravemanager checkout, because R CMD build copies the checkout"),
                             (self.root, f"{self.root}, because the .deb ships what is there")):
            if folder in (self.dir, *self.dir.parents) or self.dir in folder.parents:
                fail(f"The build folder must be outside {name}: {given}")
        self.check_system()
        self.rscript = Path(os.environ.get("RAVE_BUILD_RSCRIPT") or self.root / "ExternBin" / "R" / "bin" / "Rscript")
        for stage in self.stages:
            if not self.steps_of(stage):
                fail(f"Stage {stage} is not built yet: no {stage}.py or {stage}.R in {self.steps}.")

    def check_system(self):
        """The build runs as root on the Ubuntu releases it was made for."""
        release = os_release()
        if not sys.platform.startswith("linux") or release.get("ID") != "ubuntu":
            fail("The RAVE .deb builds on Ubuntu only, in a container (installer/linux/docker.py build).")
        if release.get("VERSION_ID") not in UBUNTU_RELEASES:
            fail(f"The RAVE .deb builds on Ubuntu {' or '.join(UBUNTU_RELEASES)}, not on Ubuntu "
                 f"{release.get('VERSION_ID', '(unknown)')}.")
        if os.geteuid() != 0:
            fail("The build runs as root (it installs Ubuntu packages and writes /opt/rave): run it in a container.")

    def steps_of(self, stage):
        return [step for step in (self.steps / f"{stage}.R", self.steps / f"{stage}.py") if step.is_file()]

    def r_version(self):
        """The version of the R that stage r installed, read from its files; until then the
        pinned RVersion."""
        description = self.root / "ExternBin" / "R" / "library" / "base" / "DESCRIPTION"
        try:
            found = re.search(r"^Version:\s*(\d+[.]\d+[.]\d+)\s*$", description.read_text(encoding="utf-8"), re.M)
        except OSError:
            found = None
        return found[1] if found else self.pinned_r

    def clean_environment(self, stage, temporary):
        """What the steps of `stage` get: a plain PATH, a home folder in the build folder, the
        build's facts, and the PASSTHROUGH variables that are set."""
        home, nothing = self.dir / "home", self.dir / "no-such-library"
        account = pwd.getpwuid(os.geteuid()).pw_name
        variables = {
            "PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "HOME": home, "USER": account, "LOGNAME": account,
            # R refuses a TMPDIR with spaces; outside the build folder, what is left there never ships
            "TMPDIR": temporary, "LANG": "C.UTF-8", "DEBIAN_FRONTEND": "noninteractive",
            "PYTHONDONTWRITEBYTECODE": "1",
            "R_LIBS_USER": nothing, "R_LIBS_SITE": nothing, "R_PKG_CACHE_DIR": self.dir / "cache",
            "PKG_USE_BIOCONDUCTOR": "false", "PKG_SYSREQS": "false", "PKG_SYSREQS_DB_UPDATE": "false",
            # git reads the read-only checkout, which another account owns in a container
            "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "safe.directory",
            "GIT_CONFIG_VALUE_0": "*",
            "RAVE_BUILD_DIR": self.dir, "RAVE_BUILD_ID": self.id, "RAVE_BUILD_R_VERSION": self.r_version(),
            "RAVE_BUILD_R_MINOR": self.r_minor, "RAVE_BUILD_ARCH": debian_arch(), "RAVE_BUILD_ROOT": self.root,
            "RAVE_BUILD_INSTALLER": self.installer, "RAVE_BUILD_PINS": self.pins, "RAVE_BUILD_CHECKOUT": self.checkout,
            "RAVE_BUILD_HELPERS": self.checkout / "installer" / "common" / "R" / "helpers.R",
            "RAVE_BUILD_RSCRIPT": self.rscript, "RAVE_BUILD_STAGE": stage,
            "RAVE_BUILD_LOG": self.dir / "logs" / f"{stage}.log",
        }
        folders = final_folders(self.root, self.r_minor)
        if stage == "library":
            variables["R_LIBS"] = self.dir / "tools-lib"
        elif stage in ("assets", "python"):
            variables["R_LIBS"] = folders.library
        if stage == "assets":
            variables["R_USER_DATA_DIR"] = folders.shared
        variables = {name: str(value) for name, value in variables.items()}
        return {**variables, **{name: os.environ[name] for name in PASSTHROUGH if name in os.environ}}

    def make_folders(self):
        for name in ("logs", "state", "downloads", "cache", "tools-lib", "out", "tmp", "home"):
            (self.dir / name).mkdir(parents=True, exist_ok=True)
        self.root.mkdir(parents=True, exist_ok=True)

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
        print(f"RAVE .deb build {self.id} for R {self.r_minor} on {debian_arch()}")
        print(f"Build folder: {self.dir}")
        print(f"Files of RAVE: {self.root}")
        self.make_folders()
        temporary = Path(tempfile.mkdtemp(prefix="rave-")).resolve()
        try:
            for stage in self.stages:
                if not self.run_stage(stage, temporary):
                    sys.exit(1)
        finally:
            remove_tree(temporary)
        print(f"Build {self.id}: the stages ran ({' '.join(self.stages)}). Logs: {self.dir / 'logs'}")


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(errors="replace")
    Build(read_options(sys.argv[1:])).run()
