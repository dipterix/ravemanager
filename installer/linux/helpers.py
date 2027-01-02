# NOTE: OS-specific
# Every function in this file serves the Linux build only.
"""What build.py and the Python steps of the Linux build share. Standard library only, with
Ubuntu's python3 (3.12 on Ubuntu 24.04). The R steps have installer/common/R/helpers.R, and
both keep the same state files.

The names and arguments are those of installer/windows/helpers.py, so that a step reads the
same on both systems. What differs: the Linux build makes its files at their final paths
under /opt/rave (final_folders()), not in <build folder>/roots, and it sets up Ubuntu itself
(prepare_ubuntu(): CRAN's apt repository and the Ubuntu packages in
steps/ubuntu-packages.txt, which docker/Dockerfile.build installs too)."""

import hashlib
import http.client
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import time
import urllib.error
import urllib.request
from base64 import b64decode
from pathlib import Path
from types import SimpleNamespace
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit

# Ends a step with a message on stderr and status 1
fail = sys.exit

# The Ubuntu packages that the build needs, one per line ("#" starts a comment)
UBUNTU_PACKAGES = Path(__file__).resolve().parent / "steps" / "ubuntu-packages.txt"
# CRAN's apt repository, in the form of installer/linux/INSTALL.md
CRAN_KEY_URL = "https://cloud.r-project.org/bin/linux/ubuntu/marutter_pubkey.asc"
CRAN_KEY = Path("/etc/apt/keyrings/cran.asc")
CRAN_SOURCES = Path("/etc/apt/sources.list.d/cran.sources")
CRAN_URI = "https://cloud.r-project.org/bin/linux/ubuntu"


def say(*words, sep=" "):
    """A line in the step's log, right away: the programs a step runs write there too."""
    print(*words, sep=sep, flush=True)


def read_dcf(path):
    """The one record of a DCF file whose values take one line each (pins, state). Lines
    that start with # are comments, which R's read.dcf() skips too."""
    record = {}
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        name, colon, value = line.partition(":")
        if not colon or not name or name != name.strip():
            fail(f"{path} must hold one record with a line for each field; this line is not one: {line}")
        record[name] = value.strip()
    return record


def write_state(build, stage, **facts):
    """Writes <build>/state/<stage>.dcf, replacing the stage's earlier facts."""
    path = Path(build, "state", stage + ".dcf")
    part = path.with_suffix(".dcf.part")
    text = "".join(f"{name}: {value}\n" for name, value in facts.items())
    part.write_text(text, encoding="utf-8", newline="\n")
    os.replace(part, path)


def read_state(build):
    """Every fact the stages recorded in <build>/state."""
    facts = {}
    for path in sorted(Path(build, "state").glob("*.dcf")):
        facts.update(read_dcf(path))
    return facts


def final_folders(root, r_minor):
    """Where the build puts each part: at its final path under `root` (/opt/rave), in the
    layout that macOS has in /Applications/rave, without pandoc and Node.js, which are Ubuntu's
    programs in /usr/bin. build_context() in installer/common/R/helpers.R gives the R steps the
    same folders."""
    root = Path(root)
    extern = root / "ExternBin"
    build = root / f"r{r_minor}"
    return SimpleNamespace(
        build=build, library=build / "library", current=root / "current", bin=root / "bin",
        shared=root / "UserPreferences" / "shared" / "data", conda=extern / "conda",
        environment=extern / "conda" / "envs" / "rave-rpymat-conda-env", r=extern / "R", site_library=root / "site-library", profiles=root / "profiles", data=root / "data")


def step():
    """The build as a step sees it: its facts (from build.py) and its folders. `roots` holds
    the final folders (final_folders()), `root` is /opt/rave and `arch` the processor type in
    Debian's words (amd64 or arm64)."""
    try:
        folder = Path(os.environ["RAVE_BUILD_DIR"])
        root = Path(os.environ["RAVE_BUILD_ROOT"])
        minor = os.environ["RAVE_BUILD_R_MINOR"]
        return SimpleNamespace(
            dir=folder, id=os.environ["RAVE_BUILD_ID"], r_version=os.environ["RAVE_BUILD_R_VERSION"],
            r_minor=minor, arch=os.environ["RAVE_BUILD_ARCH"], installer=Path(os.environ["RAVE_BUILD_INSTALLER"]),
            checkout=Path(os.environ["RAVE_BUILD_CHECKOUT"]), rscript=Path(os.environ["RAVE_BUILD_RSCRIPT"]),
            pins=read_dcf(os.environ["RAVE_BUILD_PINS"]), downloads=folder / "downloads", logs=folder / "logs",
            tmp=folder / "tmp", out=folder / "out", root=root, roots=final_folders(root, minor))
    except KeyError as missing:
        fail(f"{missing.args[0]} is not set: run this step through installer/linux/build.py.")


def pin(build, name):
    if not build.pins.get(name):
        fail(f"{os.environ['RAVE_BUILD_PINS']} lacks {name}.")
    return build.pins[name]


def debian_arch():
    """The processor type in Debian's words (amd64, arm64), as dpkg and the .deb name it."""
    machine = os.uname().machine
    return {"x86_64": "amd64", "aarch64": "arm64"}.get(machine, machine)


def os_release(path="/etc/os-release"):
    """The fields of /etc/os-release, such as {"ID": "ubuntu", "VERSION_ID": "24.04",
    "VERSION_CODENAME": "noble"}; empty without the file."""
    try:
        lines = Path(path).read_text(encoding="utf-8").splitlines()
    except OSError:
        return {}
    values = {}
    for line in lines:
        name, equals, value = line.strip().partition("=")
        if equals and re.fullmatch(r"[A-Za-z0-9_]+", name):
            values[name] = value.strip().strip("\"'")
    return values


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as file:
        while block := file.read(1 << 20):
            digest.update(block)
    return digest.hexdigest()


class _HttpsOnly(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, file, code, message, headers, url):
        if urlsplit(url).scheme != "https":
            raise URLError(f"redirected to {url}, which is not https")
        return super().redirect_request(request, file, code, message, headers, url)


def fetch(url, tries=3):
    """What the https address gives, as a response to read. Tries again when a server or
    the connection fails; an address that does not exist (404) is an error at once."""
    if not url.startswith("https://"):
        fail(f"Only https downloads: {url}")
    request = urllib.request.Request(url, headers={"User-Agent": "installer-build"})
    for left in reversed(range(tries)):
        try:
            return urllib.request.build_opener(_HttpsOnly).open(request, timeout=60)
        except (URLError, OSError) as error:
            if not left or (isinstance(error, HTTPError) and error.code < 500):
                fail(f"Download failed ({error}): {url}")
            time.sleep(5)


def download(url, path, pinned=None):
    """Downloads into `path` (through <path>.part, so a file there is always whole; one that
    is there already is used again), logs its SHA-256, and ends the step when that is not
    `pinned`, after it renamed the file to <path>.bad, so that the next build downloads it
    again. Returns the SHA-256."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        say("Using the earlier download", path)
    else:
        part = path.with_name(path.name + ".part")
        with fetch(url) as response, open(part, "wb") as file:
            shutil.copyfileobj(response, file, 1 << 20)
            expected = response.headers.get("Content-Length")
        if expected and part.stat().st_size != int(expected):
            fail(f"Download incomplete ({part.stat().st_size} of {expected} bytes): {url}")
        os.replace(part, path)
    got = sha256(path)
    say(f"SHA-256 {got}  {path.name}  from {url}")
    if pinned and got != pinned:
        bad = path.with_name(path.name + ".bad")
        os.replace(path, bad)
        fail(f"The SHA-256 of {path.name} is {got}, but the pin is {pinned}. The file is now {bad}, so that "
             "the next build downloads it again.")
    return got


def unpack_tar(archive, folder):
    """Unpacks a tar archive (.tar.gz, .tar.xz) into the new folder `folder`. Python's "data"
    filter keeps every entry and link inside the folder, drops modes such as setuid, and
    leaves the files owned by the account that runs the build, not by the ids in the archive."""
    remove_tree(folder)
    os.makedirs(folder)
    with tarfile.open(archive) as file:
        file.extractall(folder, filter="data")


def only_folder(folder):
    """The one folder that an unpacked archive holds."""
    found = list(Path(folder).iterdir())
    if len(found) != 1 or not found[0].is_dir():
        fail(f"Expected one folder in the archive, found: {', '.join(sorted(p.name for p in found))}")
    return found[0]


def move(source, target):
    """Moves a folder to `target`, replacing what is there, across file systems too: the
    build folder and /opt/rave may be on different volumes."""
    remove_tree(target)
    Path(target).parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(source), str(target))


def run(words, **options):
    """Runs a program, with its output in the log. Returns its exit status."""
    return subprocess.run([str(word) for word in words], stdin=subprocess.DEVNULL, **options).returncode


def output_of(words, **options):
    """The first line that a program prints; ends the step when the program fails."""
    done = subprocess.run([str(word) for word in words], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace", **options)
    if done.returncode:
        fail(f"{words[0]} failed (exit status {done.returncode}): {done.stdout.strip()}")
    return (done.stdout.strip().splitlines() or [""])[0].strip()


def rcall(build, code, *arguments, **options):
    """Runs R code in the build's R (Rscript --vanilla) with installer/common/R/helpers.R
    loaded; `arguments` are its commandArgs(TRUE). Returns the exit status."""
    return run([build.rscript, "--vanilla", "-e", 'source(Sys.getenv("RAVE_BUILD_HELPERS"))', "-e", code,
                *arguments], **options)


def remove_tree(path):
    """Removes a file, a link or a folder; a link is removed, never followed."""
    path = Path(path)
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        path.unlink()
    elif path.is_dir():
        shutil.rmtree(path)


def files_below(folder):
    """The path of every file and link below a folder (links are not followed)."""
    found = []
    for place, folders, names in os.walk(folder):
        found += [os.path.join(place, name) for name in names]
        found += [os.path.join(place, name) for name in folders if os.path.islink(os.path.join(place, name))]
    return found


def folder_size(folder):
    """How many files a folder has and what they take, for the log."""
    sizes = [os.lstat(file).st_size for file in files_below(folder)]
    return f"{len(sizes)} files, {sum(sizes) / 2**20:.0f} MiB"


def snapshot(folder, skip=()):
    """Every path below `folder`, links not followed: {path relative to the folder: (kind,
    mode, link target or size and time)}. The inside of the folders `skip` (relative paths)
    is left out, and so is a folder's own time, which changes with its contents."""
    folder = Path(folder)
    found = {}
    if not folder.is_dir():
        return found
    for place, folders, names in os.walk(folder):
        here = Path(place)
        relative = here.relative_to(folder)
        for name in folders + names:
            path, key = here / name, str(relative / name)
            info = os.lstat(path)
            if stat.S_ISLNK(info.st_mode):
                found[key] = ("link", os.readlink(path))
            elif stat.S_ISDIR(info.st_mode):
                found[key] = ("folder", stat.S_IMODE(info.st_mode))
            else:
                found[key] = ("file", stat.S_IMODE(info.st_mode), info.st_size, info.st_mtime_ns)
        folders[:] = [name for name in folders if str(relative / name) not in skip]
    return found


def answer(address):
    """The HTTP status that a page on this computer answers with, 0 for none."""
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(address, timeout=5) as page:
            return page.status
    except urllib.error.HTTPError as error:
        return error.code
    except (OSError, ValueError, http.client.HTTPException):
        return 0


def group_members(group):
    """The processes in the process group `group`, from /proc."""
    found = []
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            fields = Path("/proc", entry, "stat").read_text(encoding="utf-8", errors="replace").rsplit(")", 1)[1].split()
        except (OSError, IndexError):
            continue
        # After the name: state, parent, process group
        if len(fields) > 2 and fields[2] == str(group):
            found.append(int(entry))
    return sorted(found)


def try_page(words, log, address, seconds=180, meanwhile=None, **options):
    """Runs a `rave` command until its page answers, then stops it with SIGINT, as systemd
    stops the launcher service, and waits up to 20 s for it to end; what it started must end
    with it. `address` finds the page in what the command printed so far, which goes into
    the file `log`; `meanwhile` is called while the page answers. The command runs in a
    process group of its own, and whatever is left of that group is killed at the end.
    Returns what was wrong ("" for nothing), and after how many seconds the page answered."""
    started = time.monotonic()
    status, page, took, ended, stopped, left = 0, None, 0, None, None, []
    with open(log, "w", encoding="utf-8") as out:
        process = subprocess.Popen([str(word) for word in words], stdin=subprocess.DEVNULL, stdout=out,
                                   stderr=subprocess.STDOUT, start_new_session=True, **options)
        try:
            while status != 200 and process.poll() is None and time.monotonic() - started < seconds:
                time.sleep(1)
                page = address(Path(log).read_text(encoding="utf-8", errors="replace"))
                status = answer(page) if page else 0
            took, ended = round(time.monotonic() - started), process.poll()
            if status == 200 and meanwhile:
                meanwhile()
            if ended is None:
                process.send_signal(signal.SIGINT)
                try:
                    stopped = process.wait(20)
                except subprocess.TimeoutExpired:
                    stopped = None
        finally:
            if process.poll() is None:
                process.kill()
            process.wait()
            left = group_members(process.pid)
            for pid in left:
                try:
                    os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass
    if status != 200:
        return f"HTTP {status or 'nothing'}; " + (f"gave up after {took} s" if ended is None else
                                                  f"rave ended after {took} s (exit status {ended})"), took
    if ended is None and stopped is None:
        return "it did not end within 20 s of SIGINT", took
    if left:
        return f"processes it started were still running after it ended: {', '.join(map(str, left))}", took
    until = time.monotonic() + 15
    while answer(page) and time.monotonic() < until:
        time.sleep(0.5)
    return f"it still answers after rave ended (HTTP {answer(page)})" if answer(page) else "", took


# ---- Ubuntu ------------------------------------------------------------------------


def ubuntu_packages(path=UBUNTU_PACKAGES):
    """The Ubuntu packages that the build needs: the words of steps/ubuntu-packages.txt."""
    names = []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        names += line.partition("#")[0].split()
    return names


def apt(*words):
    """Runs apt-get without questions; ends the step when it fails."""
    status = run(["apt-get", *words], env={**os.environ, "DEBIAN_FRONTEND": "noninteractive"})
    if status:
        fail(f"apt-get {' '.join(words)} failed (exit status {status}).")


def apt_candidate(package):
    """The version that apt would install of `package` and where it comes from: (version,
    [the repository lines of that version]); ("", []) for none."""
    done = subprocess.run(["apt-cache", "policy", package], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
    found = re.search(r"^\s*Candidate:\s*(\S+)", done.stdout, re.MULTILINE)
    if not found or found[1] == "(none)":
        return "", []
    # The version table: " *** <version> <priority>" (the installed one) or "     <version>
    # <priority>", each followed by lines "        <priority> <repository or dpkg status>"
    sources, current = {}, None
    for line in done.stdout.splitlines():
        source = re.fullmatch(r"\s{8,}-?\d+\s+(\S.*)", line)
        version = re.fullmatch(r"\s*(?:\*{3}\s+)?(\S+)\s+-?\d+", line)
        if source and current:
            sources[current].append(source[1])
        elif version:
            current = version[1]
            sources[current] = []
    return found[1], sources.get(found[1], [])


def installed_version(package):
    """The version of an installed Ubuntu package, "" when it is not installed."""
    done = subprocess.run(["dpkg-query", "-W", "-f=${db:Status-Abbrev} ${Version}", package],
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    # "ii  4.6.2-3.2404.0": the status takes three letters, the last one often a space
    words = done.stdout.split()
    return words[-1] if not done.returncode and len(words) >= 2 and words[0].startswith("ii") else ""


def openpgp_fingerprint(armored):
    """The fingerprint (40 hexadecimal digits, as gpg prints it) of the first key in an
    ASCII-armored OpenPGP key file: the SHA-1 of its version 4 public key packet."""
    lines = [line.strip() for line in armored.strip().splitlines()]
    try:
        at = next(i for i, line in enumerate(lines) if line.startswith("-----BEGIN PGP PUBLIC KEY BLOCK"))
    except StopIteration:
        fail("The key file is not an ASCII-armored OpenPGP public key.")
    at += 1
    # Armor headers such as "Version: ...", then an empty line
    while at < len(lines) and lines[at] and ": " in lines[at]:
        at += 1
    body = []
    for line in lines[at:]:
        if line.startswith(("=", "-----END")):
            break
        body.append(line)
    data = b64decode("".join(body))
    first = data[0] if data else 0
    if not first & 0x80:
        fail("The key file does not hold an OpenPGP packet.")
    if first & 0x40:
        tag, size = first & 0x3F, data[1]
        if size < 192:
            length, start = size, 2
        elif size < 224:
            length, start = ((size - 192) << 8) + data[2] + 192, 3
        elif size == 255:
            length, start = int.from_bytes(data[2:6], "big"), 6
        else:
            fail("The key file's first packet has a partial length, which a key never has.")
    else:
        tag, kind = (first >> 2) & 0x0F, first & 0x03
        size = {0: 1, 1: 2, 2: 4}.get(kind) or fail("The key file's first packet has no length.")
        length, start = int.from_bytes(data[1:1 + size], "big"), 1 + size
    key = data[start:start + length]
    if tag != 6 or not key or key[0] != 4:
        fail("The key file does not start with a version 4 public key.")
    return hashlib.sha1(b"\x99" + len(key).to_bytes(2, "big") + key).hexdigest().upper()


def add_cran_repository(fingerprint):
    """CRAN's apt repository for this Ubuntu release, as installer/linux/INSTALL.md adds it:
    its key in /etc/apt/keyrings/cran.asc and /etc/apt/sources.list.d/cran.sources. The key
    must have the fingerprint `fingerprint`. Needs Ubuntu's ca-certificates."""
    codename = os_release().get("VERSION_CODENAME") or fail("/etc/os-release names no VERSION_CODENAME.")
    with fetch(CRAN_KEY_URL) as response:
        key = response.read()
    got = openpgp_fingerprint(key.decode("ascii", errors="replace"))
    want = fingerprint.replace(" ", "").upper()
    if got != want:
        fail(f"CRAN's key from {CRAN_KEY_URL} has the fingerprint {got}, but the pin is {want}.")
    CRAN_KEY.parent.mkdir(parents=True, exist_ok=True)
    CRAN_KEY.parent.chmod(0o755)
    CRAN_KEY.write_bytes(key)
    CRAN_KEY.chmod(0o644)
    lines = ["Types: deb", f"URIs: {CRAN_URI}", f"Suites: {codename}-cran40/", f"Signed-By: {CRAN_KEY}"]
    CRAN_SOURCES.write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")
    CRAN_SOURCES.chmod(0o644)
    say(f"CRAN's repository: {CRAN_SOURCES} ({codename}-cran40/), key {CRAN_KEY} (fingerprint {got})")


def cran_r_candidate():
    """The version of r-base-core that apt would install, which must come from CRAN's
    repository: Ubuntu's own R is older (4.3.3 on 24.04) and is never installed."""
    version, sources = apt_candidate("r-base-core")
    if not version:
        fail("apt offers no r-base-core.")
    if not any("cloud.r-project.org" in line for line in sources):
        fail(f"apt would install r-base-core {version}, which is not CRAN's (from: {'; '.join(sources) or 'unknown'}). "
             f"Is {CRAN_SOURCES} there?")
    return version


def r_minor_of(debian_version):
    """"4.6" for the Debian version "4.6.2-3.2404.0" of R."""
    found = re.match(r"(\d+)\.(\d+)\.", debian_version)
    return f"{found[1]}.{found[2]}" if found else ""


def prepare_ubuntu(fingerprint, r_minor=None, packages=None):
    """What docker/Dockerfile.build and stage r do: Ubuntu's ca-certificates (for https),
    CRAN's repository (add_cran_repository()), then every package of ubuntu_packages() with
    apt's default Recommends: r-base-core and r-base-dev from CRAN. With `r_minor`, it stops
    before installing anything of R unless CRAN offers that minor version of R."""
    apt("update")
    apt("install", "-y", "--no-install-recommends", "ca-certificates")
    add_cran_repository(fingerprint)
    apt("update")
    candidate = cran_r_candidate()
    say(f"CRAN's r-base-core: {candidate}")
    if r_minor and r_minor_of(candidate) != r_minor:
        fail(f"CRAN's repository offers R {r_minor_of(candidate)} (r-base-core {candidate}), but this build is for "
             f"R {r_minor}. Build for R {r_minor_of(candidate)} with --r-minor {r_minor_of(candidate)}.")
    apt("install", "-y", *(packages or ubuntu_packages()))
    for name in ("r-base-core", "r-base-dev"):
        version = installed_version(name)
        if not version or (r_minor and r_minor_of(version) != r_minor):
            fail(f"{name} {version or 'is not installed'}; this build needs CRAN's R {r_minor or ''}.")
        say(f"Installed: {name} {version}")
