"""What build.py and the Python steps of the Windows build share. Standard library only,
Python 3.9 or newer. The R steps have installer/common/R/helpers.R, and both keep the same
state files."""

import ctypes
import hashlib
import http.client
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Thread
from types import SimpleNamespace
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit

from postinstall import long_path, path_forms, remove_tree

# Ends a step with a message on stderr and status 1
fail = sys.exit


def say(*words, sep=" "):
    """A line in the step's log, right away: the programs a step runs write there too."""
    print(*words, sep=sep, flush=True)


def read_dcf(path):
    """The one record of a DCF file whose values take one line each (pins, state)."""
    lines = Path(path).read_text(encoding="utf-8").splitlines()
    record = {}
    for line in lines:
        name, colon, value = line.partition(":")
        if colon:
            record[name] = value.strip()
        elif line.strip():
            fail(f"{path} must hold one record with a line for each field; this line is not one: {line}")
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


def step():
    """The build as a step sees it: its facts (from build.py) and its folders."""
    try:
        folder = Path(os.environ["RAVE_BUILD_DIR"])
        installer = Path(os.environ["RAVE_BUILD_INSTALLER"])
        return SimpleNamespace(
            dir=folder, id=os.environ["RAVE_BUILD_ID"], r_version=os.environ["RAVE_BUILD_R_VERSION"],
            r_minor=os.environ["RAVE_BUILD_R_MINOR"], installer=installer,
            checkout=Path(os.environ["RAVE_BUILD_CHECKOUT"]), sign=os.environ["RAVE_BUILD_SIGN"] == "true",
            pins=read_dcf(os.environ["RAVE_BUILD_PINS"]), downloads=folder / "downloads", logs=folder / "logs",
            tmp=folder / "tmp", out=folder / "out", roots=folder / "roots",
            quick=os.environ["RAVE_BUILD_QUICK"] == "true")
    except KeyError as missing:
        fail(f"{missing.args[0]} is not set: run this step through installer/windows/build.py.")


def pin(build, name):
    if not build.pins.get(name):
        fail(f"{os.environ['RAVE_BUILD_PINS']} lacks {name}.")
    return build.pins[name]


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


def unzip(archive, folder):
    """Unpacks a zip into the new folder `folder` (zipfile keeps every entry inside it)."""
    remove_tree(folder)
    os.makedirs(folder)
    with zipfile.ZipFile(archive) as file:
        file.extractall(long_path(folder))


def only_folder(folder):
    """The one folder that an unpacked archive holds."""
    found = list(Path(folder).iterdir())
    if len(found) != 1 or not found[0].is_dir():
        fail(f"Expected one folder in the archive, found: {', '.join(sorted(p.name for p in found))}")
    return found[0]


def move(source, target):
    """Moves a folder to `target`, replacing what is there."""
    remove_tree(target)
    if os.path.splitdrive(source)[0].lower() != os.path.splitdrive(target)[0].lower():
        shutil.copytree(long_path(source), long_path(target))
        remove_tree(source)
        return
    for wait in (0, 1, 2, 4, 8):
        time.sleep(wait)
        try:
            os.rename(source, target)
            return
        except OSError as error:
            problem = error
    fail(f"Cannot move {source} to {target}: {problem}")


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


def signer(path):
    """Who signed the program at `path`, as Windows checks it: the certificate's name, or ""
    when it has no valid signature."""
    code = ("$s = Get-AuthenticodeSignature -LiteralPath $env:RAVE_SIGNED_FILE; "
            "if ($s.Status -eq 'Valid') { $s.SignerCertificate.GetNameInfo('SimpleName', $false) } else { 'none' }")
    powershell = Path(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
    name = output_of([powershell, "-NoProfile", "-NonInteractive", "-Command", code],
                     env={**os.environ, "RAVE_SIGNED_FILE": str(path)})
    return "" if name == "none" else name


def compile_setup(build, compiler, **trial):
    """Makes the setup program from setup.iss with Inno Setup's `compiler` and what the stages
    recorded; returns its path. `trial` has the values that setup.iss takes for a trial."""
    facts = read_state(build.dir)
    program = build.out / f"RAVE-{build.id}-R{build.r_minor}-x64.exe"
    remove_tree(program)
    given = {"BuildId": build.id, "RVersion": build.r_version, "RMinor": build.r_minor,
             **{name: facts[name] for name in ("PythonVersion", "NodeVersion", "PackageCount", "Templates",
                                               "LongestProgram")},
             "Roots": build.roots, "Documents": build.tmp / "documents", "Output": build.out,
             "Icon": build.checkout / "installer" / "rave-logo.ico", **trial}
    script = build.installer / "setup.iss"
    roots = re.findall(r'^Source: "\{#Roots\}\\(\w+)\\\*"', script.read_text(encoding="utf-8"), re.MULTILINE)
    ahead = Thread(target=read_ahead, args=[[file for root in roots for file in files_below(build.roots / root)]])
    ahead.start()
    status = run([compiler, "/Q", *(f"/D{name}={value}" for name, value in given.items()), script])
    ahead.join()
    if status or not program.is_file():
        fail(f"Inno Setup could not compile setup.iss (exit status {status}).")
    return program


def compile_window(build, folder, *options):
    """Makes RAVE-launcher.exe from installer/windows/app in `folder`, which has WebView2's DLLs in
    ExternBin/webview2 already; returns its path. The compiler, which can have more `options`, is a
    part of Windows."""
    source, webview2 = build.installer / "app", Path(folder, "ExternBin", "webview2")
    icon, program = build.checkout / "installer" / "rave-logo.ico", Path(folder, "RAVE-launcher.exe")
    version = build.tmp / "window-version.cs"
    version.write_text("".join(f'[assembly: System.Reflection.Assembly{name}("{build.id}")]\n'
                               for name in ("Version", "FileVersion")), encoding="utf-8")
    compiler = Path(os.environ["SystemRoot"], "Microsoft.NET", "Framework64", "v4.0.30319", "csc.exe")
    status = run([compiler, "/nologo", "/warn:4", "/warnaserror", "/optimize", "/target:winexe", "/platform:x64",
                  f"/win32icon:{icon}", f"/resource:{icon},rave-logo.ico",
                  f"/win32manifest:{source / 'RAVE-launcher.manifest'}",
                  *(f"/reference:{dll}" for dll in sorted(webview2.glob("Microsoft.*.dll"))), *options,
                  f"/out:{program}", source / "RAVE-launcher.cs", version])
    if status or not program.is_file():
        fail(f"Cannot compile RAVE-launcher.cs (exit status {status}).")
    shutil.copy2(source / "RAVE-launcher.exe.config", folder)
    return program


def short_path(path):
    """The path with Windows' short names (C:\\RAVE-I~1), which some programs use."""
    buffer = ctypes.create_unicode_buffer(1024)
    length = ctypes.windll.kernel32.GetShortPathNameW(str(path), buffer, len(buffer))
    return buffer.value if 0 < length < len(buffer) else str(path)


def files_below(folder):
    """The path of every file below a folder, in the form of long_path()."""
    return [os.path.join(place, name) for place, _, names in os.walk(long_path(folder)) for name in names]


def read_ahead(files):
    """Reads files, many at the same time, ahead of a program that reads them one after the other:
    a virus scanner holds up each file that it has not seen lately. It seems to remember about
    100,000, fewer than RAVE has, so reading them all first would not do."""
    def read(file):
        with open(file, "rb") as data:
            while data.read(2**20):
                pass

    with ThreadPoolExecutor(16) as pool:
        for _ in pool.map(read, files):
            pass


def snapshot(folder, skip=()):
    """The size and time of each file below a folder, but below the folders `skip` in it."""
    outside = tuple(os.path.join(long_path(folder), name, "") for name in skip)
    return {file[4:]: (info.st_size, info.st_mtime_ns) for file in files_below(folder)
            if not file.startswith(outside) for info in [os.stat(file)]}


def answer(address):
    """The HTTP status that a page on this computer answers with, 0 for none."""
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(address, timeout=5) as page:
            return page.status
    except urllib.error.HTTPError as error:
        return error.code
    except (OSError, ValueError, http.client.HTTPException):
        return 0


def try_page(words, log, address, seconds=180, meanwhile=None, **options):
    """Runs a `rave` command until its page answers, then kills it: what it started must end too.
    `address` finds the page in what the command printed so far, which goes into the file `log`;
    `meanwhile` is called while the page answers. Returns what was wrong ("" for nothing), and
    after how many seconds the page answered."""
    started = time.monotonic()
    status, page = 0, None
    with open(log, "w", encoding="utf-8") as out:
        process = subprocess.Popen([str(word) for word in words], stdin=subprocess.DEVNULL, stdout=out,
                                   stderr=subprocess.STDOUT, creationflags=subprocess.CREATE_NO_WINDOW, **options)
        try:
            while status != 200 and process.poll() is None and time.monotonic() - started < seconds:
                time.sleep(1)
                page = address(Path(log).read_text(encoding="utf-8", errors="replace"))
                status = answer(page) if page else 0
            took, ended = round(time.monotonic() - started), process.poll()
            if status == 200 and meanwhile:
                meanwhile()
        finally:
            process.kill()
            process.wait()
    if status != 200:
        return f"HTTP {status or 'nothing'}; " + (f"gave up after {took} s" if ended is None else
                                                  f"rave.exe ended after {took} s (exit status {ended})"), took
    until = time.monotonic() + 15
    while answer(page) and time.monotonic() < until:
        time.sleep(0.5)
    return f"it still answers after rave.exe was killed (HTTP {answer(page)})" if answer(page) else "", took


def folder_size(folder):
    """How many files a folder has and what they take, for the log."""
    sizes = [os.stat(file).st_size for file in files_below(folder)]
    return f"{len(sizes)} files, {sum(sizes) / 2**20:.0f} MiB"


def written_forms(*folders):
    """What a file holds that names one of the folders, in lower case: each way to write its
    path (path_forms()), with long or short names, as 8-bit text and as UTF-16."""
    names = {str(name).lower() for folder in folders for name in (folder, short_path(folder))}
    forms = [form for name in sorted(names) for form in path_forms(name)]
    return [text for form in forms for text in (form, form.decode().encode("utf-16-le"))]


def mentions(file, forms):
    """Whether a file holds one of written_forms(), in any case of letters."""
    data = Path(file).read_bytes().lower()
    return any(form in data for form in forms)


def mentioning(files, forms):
    """Those of `files` that mentions() finds one of written_forms() in. Reads some at the same
    time: a virus scanner holds up each file that it has not seen yet."""
    with ThreadPoolExecutor(8) as pool:
        return [file for file, found in zip(files, pool.map(lambda file: mentions(file, forms), files)) if found]
