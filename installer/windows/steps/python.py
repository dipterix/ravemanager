"""Stage python of the RAVE installer build for Windows: roots/python, the small Python. It
runs the front (rave.exe), the launcher and what the setup does after copying.

It is python.org's embeddable package for x64 at the pinned version, plus the wheels of
requirements.txt in Lib/site-packages, each checked by its SHA-256. The ._pth file next to
python.exe names the only folders it takes modules from, so another Python on the computer,
or its variables, change nothing. The packages come compiled (.pyc), as the setup's checks
want no file to change when RAVE runs. Records SmallPythonVersion and SmallPythonSHA256 in
state/python.dcf."""

import json
import os
import re
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (download, fail, fetch, folder_size, output_of, pin, run, say, sha256, signer, step,  # noqa: E402
                     unzip, write_state)
from postinstall import PLACEHOLDER  # noqa: E402

build = step()
version = pin(build, "SmallPythonVersion")
name = f"python-{version}-embed-amd64.zip"
sha = download(f"https://www.python.org/ftp/python/{version}/{name}", build.downloads / name,
               pin(build, "SmallPythonSHA256"))

lines = (build.installer / "requirements.txt").read_text(encoding="utf-8").splitlines()
wanted = [re.fullmatch(r"([a-z0-9-]+)==([0-9.]+) --hash=sha256:([0-9a-f]{64})", line)
          for line in lines if line and not line.startswith("#")]
if not wanted or not all(wanted):
    fail("Each line of requirements.txt must be <package>==<version> --hash=sha256:<sha256>.")
folder = build.downloads / "wheels"
folder.mkdir(exist_ok=True)
known = {sha256(path): path for path in folder.glob("*.whl")}
wheels = []
for package, number, pinned in (match.groups() for match in wanted):
    if pinned not in known:
        with fetch(f"https://pypi.org/pypi/{package}/{number}/json") as page:
            files = [file for file in json.load(page)["urls"] if file["digests"]["sha256"] == pinned]
        if len(files) != 1 or not re.fullmatch(r"[\w.-]+[.]whl", files[0]["filename"]):
            fail(f"PyPI has no wheel of {package} {number} with the SHA-256 {pinned}.")
        known[pinned] = folder / files[0]["filename"]
        download(files[0]["url"], known[pinned], pinned)
    wheels.append(known[pinned])

root = build.roots / "python"
unzip(build.downloads / name, root)
site = root / "Lib" / "site-packages"
for wheel in wheels:
    say("==", wheel.name)
    unzip(wheel, build.tmp / "wheel")
    for part in (build.tmp / "wheel").iterdir():
        if part.name.endswith(".data"):
            fail(f"{wheel.name} has files for other folders ({part.name}), which this step does not know.")
        site.mkdir(parents=True, exist_ok=True)
        os.rename(part, site / part.name)
paths = list(root.glob("python3*._pth"))
if len(paths) != 1:
    fail(f"Expected one ._pth file in {name}, found {len(paths)}.")
paths[0].write_text(f"{paths[0].stem}.zip\n.\nLib\\site-packages\n", encoding="utf-8")

python = root / "python.exe"
# A .pyc names its source: where it will be, not where it was built
status = run([python, "-I", "-m", "compileall", "-q", "-s", root, "-p", PLACEHOLDER + r"\ExternBin\python", site])
if status:
    fail(f"Cannot compile the packages (exit status {status}).")
reported = output_of([python, "--version"])
say(reported + ", signed by:", signer(python) or "nobody")
if reported != f"Python {version}":
    fail(f"{python} reports {reported}, but the pin is {version}.")
code = ("import importlib.metadata as m, asgiref, django, psutil, sqlparse, tzdata, waitress, whitenoise; "
        "print(*sorted(d.name.lower() + '==' + d.version for d in m.distributions()))")
installed = output_of([python, "-I", "-B", "-c", code])
say("Packages:", installed)
if installed.split() != sorted(f"{match[1]}=={match[2]}" for match in wanted):
    fail("These are not the packages of requirements.txt.")
write_state(build.dir, "python", SmallPythonVersion=version, SmallPythonSHA256=sha)
say(f"roots/python: {folder_size(root)}")
