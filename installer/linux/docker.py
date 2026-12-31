"""Runs RAVE's Linux tests and the build of the RAVE .deb in Docker containers of Ubuntu
24.04, on a developer's computer. Run it from anywhere, with any Python 3.9 or newer
(standard library only, like installer/windows/build.py), while Docker runs:
python3 installer/linux/docker.py --help.

The subcommand image builds the test image from installer/linux/docker/Dockerfile. The
subcommand test runs installer/tests/starter.R in a new container of that image, as the
account tester, with this checkout mounted read-only, and removes the container at the
end.

The subcommand build builds the image BUILD_IMAGE:<arch> from
installer/linux/docker/Dockerfile.build (with the folder installer/linux as its context)
and runs installer/linux/build.py as root in a new container of it. /opt/rave and the
build folder are Docker volumes (<BUILD_IMAGE>-opt-<arch> and <BUILD_IMAGE>-dir-<arch>),
because a folder of the Mac mounted into the container keeps neither Linux owners nor
access lists; they stay after the run, so that a later run can go on from any stage. The
.deb files that the build made are copied out of the container into a folder of this
computer (--out), and the container is removed.

The subcommand install-test builds the image INSTALL_IMAGE:<arch> from
installer/linux/docker/Dockerfile.install (with the folder installer/linux as its context),
starts a container of it that runs systemd, copies a .deb into it, and runs
installer/linux/install_test.py there as root; the container is removed at the end.

Every image, container and volume that this script makes has a name that starts with
PREFIX."""

import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True

# The names of what this script makes: the image <IMAGE>:<processor type>, for example
# rave-linux-test:arm64, and the container <IMAGE>-<processor type>
PREFIX = "rave-linux"
IMAGE = f"{PREFIX}-test"
BUILD_IMAGE = f"{PREFIX}-build"
INSTALL_IMAGE = f"{PREFIX}-install"
HERE = Path(__file__).resolve().parent
CHECKOUT = HERE.parent.parent
PLATFORMS = ("linux/arm64", "linux/amd64")
# The parts of starter.R that test runs, in this order
PARTS = ("common", "cli", "launcher", "linux")
# In the container: the account that runs the tests, the checkout, and the Python with
# RAVE's packages (Dockerfile)
ACCOUNT = "tester"
# The ordinary account of the install image, outside the group sudo (Dockerfile.install),
# which install-test gives install_test.py as --other-account
OTHER_ACCOUNT = "ordinary"
MOUNT = "/ravemanager"
TEST_PYTHON = "/opt/rave-test-python/bin/python"
# In the build container: the folder of RAVE and the volume of the build folders
# (<BUILD_FOLDERS>/<build id>)
RAVE_ROOT = "/opt/rave"
BUILD_FOLDERS = "/rave-build"
# Where build copies the .deb files to by default, in a folder named by the build id
DEFAULT_OUT = Path(tempfile.gettempdir()) / f"{PREFIX}-build"

USAGE = f"""\
Runs RAVE's Linux tests and the build of the RAVE .deb in Docker containers of Ubuntu 24.04.

Usage:
  python3 installer/linux/docker.py image [--platform <platform>]
  python3 installer/linux/docker.py test [--platform <platform>] [<part> ...]
  python3 installer/linux/docker.py build [--platform <platform>] [--stages <list>]
                                          [--build-id <id>] [--out <folder>]
  python3 installer/linux/docker.py install-test [--deb <file>]

Subcommands:
  image   Build the test image {IMAGE}:<arch> from installer/linux/docker/Dockerfile:
          Ubuntu 24.04 with systemd, CRAN's R, the R packages of the tests
          (installer/linux/docker/packages.R), and python-build-standalone 3.11 with
          RAVE's Python packages from PyPI (without antspyx on arm64). It downloads from
          Docker Hub, Ubuntu's package servers, cloud.r-project.org,
          packagemanager.posit.co, rave-ieeg.r-universe.dev, github.com, pypi.org and
          files.pythonhosted.org.
  test    Run installer/tests/starter.R with the parts named, by default
          {", ".join(PARTS)}, in a new container of the test image, as the account
          {ACCOUNT}, with this checkout mounted read-only at {MOUNT}. The container runs
          systemd, and the account's systemd user manager runs (lingering is on), as the
          part linux needs. The container is removed at the end, and the exit status is
          the starter's.
  build   Build the image {BUILD_IMAGE}:<arch> from installer/linux/docker/Dockerfile.build
          (Ubuntu 24.04 with CRAN's R and the Ubuntu packages of
          installer/linux/steps/ubuntu-packages.txt), then run installer/linux/build.py
          as root in a new container of it, with this checkout mounted read-only at
          {MOUNT}. {RAVE_ROOT} is the Docker volume {BUILD_IMAGE}-opt-<arch>, and the
          build folder is {BUILD_FOLDERS}/<build id> in the volume {BUILD_IMAGE}-dir-<arch>;
          both stay, so that a later run can go on from any stage. The .deb files in the
          build folder's out/ are copied to --out, and the container is removed. The
          exit status is build.py's. Default platform: linux/arm64 (amd64 runs under
          emulation on a Mac with Apple silicon).
  install-test
          Build the image {INSTALL_IMAGE}:<arch> from
          installer/linux/docker/Dockerfile.install, start a container of it that runs
          systemd, copy the .deb into it, and run, as root:
            python3 {MOUNT}/installer/linux/install_test.py --deb <the .deb>
                --account {ACCOUNT} --other-account {OTHER_ACCOUNT}
          with this checkout mounted read-only at {MOUNT}. The container is removed at
          the end, and the exit status is install_test.py's. arm64 only on a Mac with
          Apple silicon, where systemd does not run in an amd64 container.

Options:
  --platform <platform>  linux/arm64 or linux/amd64. Default: the processor type of
                         the computer that runs Docker (build: linux/arm64). test runs
                         the part linux only on linux/arm64: with linux/amd64 it starts
                         no systemd and skips that part, on every computer, also where
                         Docker runs on amd64.
  --stages <list>        build: the stages that build.py runs, comma separated
                         (default: every stage; see build.py --help).
  --build-id <id>        build: the build id, YYYY.MM.N (default: this month's
                         YYYY.MM.0).
  --out <folder>         build: where the .deb files go (default:
                         {DEFAULT_OUT}/<build id>).
  --deb <file>           install-test: the .deb to install (default: the newest .deb
                         in {DEFAULT_OUT}).
  -h, --help             Show this screen."""


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def usage_fail(message):
    print(message, USAGE, sep="\n\n", file=sys.stderr)
    sys.exit(2)


def say(text):
    print(f"\n==> {text}", flush=True)


def docker(*words, quiet=False):
    """Runs `docker <words>` and gives its exit status. Its output goes to this terminal,
    or nowhere when `quiet`."""
    sys.stdout.flush()
    try:
        return subprocess.run(["docker", *words], stdout=subprocess.DEVNULL if quiet else None,
                              stderr=subprocess.DEVNULL if quiet else None).returncode
    except FileNotFoundError:
        fail("This script runs the program docker, which is not on PATH. Install Docker and start it.")


def docker_output(*words):
    """Runs `docker <words>` and gives what it printed, stripped. A failure ends this
    script with docker's message."""
    try:
        done = subprocess.run(["docker", *words], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except FileNotFoundError:
        fail("This script runs the program docker, which is not on PATH. Install Docker and start it.")
    if done.returncode != 0:
        fail(f"docker {' '.join(words[:2])} failed (exit status {done.returncode}): {done.stderr.strip()}")
    return done.stdout.strip()


# The options that each subcommand takes, besides --platform; a value of True takes a value
COMMANDS = {"image": {}, "test": {}, "build": {"--stages": True, "--build-id": True, "--out": True},
            "install-test": {"--deb": True}}


def read_options(words):
    """The subcommand, the platform, the parts (test) and the options of build and
    install-test; ends this program for --help and for what it does not know."""
    words = list(words)
    if not words or words[0] in ("-h", "--help"):
        print(USAGE)
        sys.exit(0 if words else 2)
    command, words = words[0], words[1:]
    if command not in COMMANDS:
        usage_fail(f"Unknown subcommand: {command}")
    platform, parts, options = "", [], {}
    while words:
        word = words.pop(0)
        name, equals, value = word.partition("=")
        if word in ("-h", "--help"):
            print(USAGE)
            sys.exit(0)
        elif name == "--platform" or name in COMMANDS[command]:
            if not equals:
                if not words or words[0].startswith("-"):
                    usage_fail(f"Option {name} needs a value.")
                value = words.pop(0)
            if name == "--platform":
                platform = value
            else:
                options[name] = value
        elif word.startswith("-"):
            usage_fail(f"Unknown option: {word}")
        elif command == "test" and word in PARTS:
            parts.append(word)
        else:
            usage_fail(f"Unknown part: {word}" if command == "test" else f"Unexpected word: {word}")
    if platform and platform not in PLATFORMS:
        usage_fail(f"--platform must be {' or '.join(PLATFORMS)} (got: {platform}).")
    if not platform:
        platform = "linux/arm64" if command == "build" else native_platform()
    return command, platform, [part for part in PARTS if part in parts] or list(PARTS), options


def native_platform():
    """linux/<the processor type of the computer that runs Docker>."""
    arch = docker_output("version", "--format", "{{.Server.Arch}}")
    platform = f"linux/{arch}"
    if platform not in PLATFORMS:
        fail(f"Docker runs on {arch}; this script knows {' and '.join(PLATFORMS)}. Give --platform.")
    return platform


def image_name(platform, image=IMAGE):
    return f"{image}:{platform.split('/')[1]}"


def build_image(platform, image=IMAGE, dockerfile="Dockerfile", context=HERE / "docker", arguments=()):
    """Builds <image>:<arch> from installer/linux/docker/<dockerfile>, with the folder
    `context` and the build arguments `arguments` (NAME=value)."""
    name = image_name(platform, image)
    say(f"Building {name} from {HERE / 'docker' / dockerfile}")
    started = time.monotonic()
    words = ["build", "--platform", platform, "--progress=plain", "--tag", name, "--file",
             str(HERE / "docker" / dockerfile)]
    for argument in arguments:
        words += ["--build-arg", argument]
    status = docker(*words, str(context))
    if status != 0:
        fail(f"Building {name} failed (exit status {status}).")
    # The size on disk, as `docker image ls` shows it (inspect gives the packed size)
    size = docker_output("image", "ls", "--format", "{{.Size}}", name)
    say(f"Built {name} in {(time.monotonic() - started) / 60:.0f} minutes; it takes {size} on disk.")
    return name


def mount_option():
    """The --mount value that mounts this checkout read-only at MOUNT. The source is in
    quotes, as Docker reads the value as one line of CSV."""
    source = str(CHECKOUT).replace('"', '""')
    return f'type=bind,"source={source}",target={MOUNT},readonly'


def wait_for_systemd(container):
    """Waits until systemd has started the container's services."""
    # systemctl cannot reach systemd before systemd has made its socket
    end = time.monotonic() + 60
    while docker("exec", container, "test", "-S", "/run/systemd/private", quiet=True) != 0:
        if time.monotonic() >= end:
            fail("systemd did not start in the container within 60 seconds.")
        time.sleep(1)
    done = subprocess.run(["docker", "exec", container, "timeout", "120", "systemctl", "is-system-running",
                           "--wait"], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    state = done.stdout.strip()
    if state not in ("running", "degraded"):
        fail(f"systemd did not start in the container (state: {state or 'none'}).")
    if state == "degraded":
        print("systemd started; these units failed:")
        docker("exec", container, "systemctl", "--failed", "--no-legend", "--no-pager")


def start_systemd(container):
    """Waits until systemd has started the container's services, then turns on lingering
    for ACCOUNT, as an administrator would (and as the linux job on GitHub does), and
    waits until the account's user manager has its message bus. Gives the account's user
    id."""
    wait_for_systemd(container)
    uid = docker_output("exec", container, "id", "-u", ACCOUNT)
    docker_output("exec", container, "loginctl", "enable-linger", ACCOUNT)
    end = time.monotonic() + 30
    while docker("exec", container, "test", "-S", f"/run/user/{uid}/bus", quiet=True) != 0:
        if time.monotonic() >= end:
            fail(f"The systemd user manager of {ACCOUNT} did not start within 30 seconds of turning on lingering.")
        time.sleep(1)
    return uid


def systemd_run_words(container, platform, image):
    """The `docker run` words that start a detached container of `image` that runs systemd
    (it needs a private cgroup namespace and its own /run)."""
    return ["run", "--detach", "--name", container, "--platform", platform, "--mount", mount_option(),
            "--privileged", "--cgroupns=private", "--tmpfs", "/run", "--tmpfs", "/run/lock", image]


# NOTE: OS-specific
def run_tests(platform, parts):
    image = image_name(platform)
    if docker("image", "inspect", image, quiet=True) != 0:
        fail(f"There is no image {image}. Build it first: python3 installer/linux/docker.py image "
             f"--platform {platform}")
    container = f"{IMAGE}-{platform.split('/')[1]}"
    with_systemd = platform == "linux/arm64"
    if not with_systemd and "linux" in parts:
        parts = [part for part in parts if part != "linux"]
        say(f"Skipping the part linux: test runs it only on linux/arm64, not on {platform}.")
        if not parts:
            fail("No part is left to run.")

    # A container of this name is one that an earlier run of this script left
    docker("rm", "--force", container, quiet=True)
    say(f"Starting the container {container} ({image}{', with systemd' if with_systemd else ''})")
    if with_systemd:
        run = systemd_run_words(container, platform, image)
    else:
        run = ["run", "--detach", "--name", container, "--platform", platform, "--mount", mount_option(),
               "--entrypoint", "sleep", image, "infinity"]
    docker_output(*run)
    started = time.monotonic()
    status = 1
    try:
        variables = {"HOME": f"/home/{ACCOUNT}", "RAVE_TEST_PYTHON": TEST_PYTHON}
        if with_systemd:
            uid = start_systemd(container)
            variables["XDG_RUNTIME_DIR"] = f"/run/user/{uid}"
            variables["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path=/run/user/{uid}/bus"
        say(f"Rscript installer/tests/starter.R {' '.join(parts)} (as {ACCOUNT})")
        exec_words = ["exec", "--user", ACCOUNT, "--workdir", MOUNT]
        for name, value in variables.items():
            exec_words += ["--env", f"{name}={value}"]
        status = docker(*exec_words, container, "Rscript", "installer/tests/starter.R", *parts)
    finally:
        docker("rm", "--force", container, quiet=True)
    say(f"The tests took {(time.monotonic() - started) / 60:.0f} minutes and ended with exit status {status}; "
        f"the container {container} is removed.")
    return status


def cran_key_fingerprint():
    """CranKeyFingerprint of installer/linux/pins.dcf, which Dockerfile.build checks CRAN's
    key against."""
    for line in (HERE / "pins.dcf").read_text(encoding="utf-8").splitlines():
        name, colon, value = line.partition(":")
        if colon and name == "CranKeyFingerprint" and value.strip():
            return value.strip()
    fail(f"{HERE / 'pins.dcf'} lacks CranKeyFingerprint.")


def run_build(platform, options):
    """`build`: the build image, then build.py in a new container of it; the .deb files
    that it made are copied out. Gives build.py's exit status."""
    arch = platform.split("/")[1]
    build_id = options.get("--build-id") or time.strftime("%Y.%m.0")
    out = Path(options.get("--out") or DEFAULT_OUT / build_id).expanduser().resolve()
    if CHECKOUT in (out, *out.parents):
        fail(f"--out must be outside this checkout: {out}")
    image = build_image(platform, BUILD_IMAGE, "Dockerfile.build", HERE,
                        [f"CRAN_FINGERPRINT={cran_key_fingerprint()}"])
    container = f"{BUILD_IMAGE}-{arch}"
    volumes = {f"{BUILD_IMAGE}-opt-{arch}": RAVE_ROOT, f"{BUILD_IMAGE}-dir-{arch}": BUILD_FOLDERS}
    folder = f"{BUILD_FOLDERS}/{build_id}"
    command = ["python3", f"{MOUNT}/installer/linux/build.py", "--build-id", build_id, "--build-dir", folder]
    if options.get("--stages"):
        command += ["--stages", options["--stages"]]

    # A container of this name is one that an earlier run of this script left
    docker("rm", "--force", container, quiet=True)
    run = ["run", "--name", container, "--platform", platform, "--mount", mount_option(), "--workdir", "/"]
    for volume, target in volumes.items():
        run += ["--mount", f"type=volume,source={volume},target={target}"]
    say(f"Running build.py in the container {container}: {' '.join(command[1:])}")
    say(f"Volumes: {', '.join(f'{volume} at {target}' for volume, target in volumes.items())}")
    started = time.monotonic()
    status, copied = 1, []
    try:
        status = docker(*run, image, *command)
        # The stopped container still has the volume: its out/ (build.py makes it) is copied
        # into a scratch folder, and the .deb files from there into `out`
        with tempfile.TemporaryDirectory(prefix=f"{PREFIX}-out-") as scratch:
            if docker("cp", f"{container}:{folder}/out/.", scratch, quiet=True) == 0:
                for deb in sorted(Path(scratch).glob("*.deb")):
                    out.mkdir(parents=True, exist_ok=True)
                    shutil.move(str(deb), str(out / deb.name))
                    copied.append(out / deb.name)
    finally:
        docker("rm", "--force", container, quiet=True)
    say(f"build.py ended with exit status {status} after {(time.monotonic() - started) / 60:.0f} minutes; the "
        f"container {container} is removed. The volumes stay.")
    if copied:
        say("The .deb files: " + ", ".join(str(path) for path in copied))
    else:
        say(f"The build folder has no .deb in {folder}/out (stage deb did not run, or failed).")
    print(f"Build folder in the volume {BUILD_IMAGE}-dir-{arch}: {folder}", flush=True)
    return status


def newest_deb():
    """The newest .deb that build copied to DEFAULT_OUT."""
    found = sorted(DEFAULT_OUT.glob("*/*.deb"), key=lambda path: path.stat().st_mtime)
    return found[-1] if found else fail(f"No .deb in {DEFAULT_OUT}: give one with --deb.")


# NOTE: OS-specific
def run_install_test(platform, options):
    """`install-test`: the install image, a container of it with systemd, the .deb copied
    in, and install_test.py run there as root, with the accounts ACCOUNT and
    OTHER_ACCOUNT. Gives install_test.py's exit status. Nothing here turns lingering on:
    no user manager of the accounts may run before install_test.py installs the .deb,
    which brings dbus-user-session back into the image, because a user manager that
    started before has no user bus."""
    deb = Path(options.get("--deb") or newest_deb()).expanduser().resolve()
    if not deb.is_file() or deb.suffix != ".deb":
        fail(f"Not a .deb file: {deb}")
    if platform != "linux/arm64" and native_platform() != platform:
        fail("install-test needs systemd, which does not run in an amd64 container under emulation.")
    image = build_image(platform, INSTALL_IMAGE, "Dockerfile.install", HERE)
    container = f"{INSTALL_IMAGE}-{platform.split('/')[1]}"
    inside = f"/tmp/{deb.name}"
    docker("rm", "--force", container, quiet=True)
    say(f"Starting the container {container} ({image}, with systemd)")
    docker_output(*systemd_run_words(container, platform, image))
    started = time.monotonic()
    status = 1
    try:
        wait_for_systemd(container)
        docker_output("cp", str(deb), f"{container}:{inside}")
        command = ["python3", f"{MOUNT}/installer/linux/install_test.py", "--deb", inside, "--account", ACCOUNT,
                   "--other-account", OTHER_ACCOUNT]
        say(f"{' '.join(command)} (as root)")
        status = docker("exec", "--workdir", "/", container, *command)
    finally:
        docker("rm", "--force", container, quiet=True)
    say(f"The install test took {(time.monotonic() - started) / 60:.0f} minutes and ended with exit status "
        f"{status}; the container {container} is removed.")
    return status


def main(words):
    command, platform, parts, options = read_options(words)
    if command == "image":
        build_image(platform)
        return 0
    if command == "build":
        return run_build(platform, options)
    if command == "install-test":
        return run_install_test(platform, options)
    return run_tests(platform, parts)


if __name__ == "__main__":
    os.chdir(CHECKOUT)
    sys.exit(main(sys.argv[1:]))
