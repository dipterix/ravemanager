"""Stage conda of the RAVE installer build for Windows, after conda.R: makes the conda folder
fit for a place that only the setup will know, and moves it to roots/conda.

conda and pip write the path of their own folder into some of the files they install. Here
PLACEHOLDER (postinstall.py) takes the place of the build's folders, and at the end of the
setup postinstall.py puts the real folder in its place:

1. Miniforge's uninstaller and what it runs go: they would remove this folder alone.
2. A program that pip made (Scripts/tqdm.exe) has the path inside, and nobody signed it, so
   Windows' Smart App Control may block it. conda's own wrapper, which Anaconda signed, takes
   its place, with the program's code in <name>-script.py next to it, as in conda's packages.
3. Every other file that names the build's folders gets the placeholder and a line in
   PATH_LIST. A compiled file (.pyc) is compiled again instead, as if from the placeholder:
   Python puts the real path in when it loads it. One whose source is in the list goes, as
   that source is not complete yet.
4. After that no file may name the build's folders, in any case of letters."""

import base64
import csv
import hashlib
import io
import os
import shutil
import sys
import zipfile
from importlib.util import source_from_cache
from pathlib import Path

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (fail, files_below, folder_size, mentioning, mentions, move, remove_tree, run, say,  # noqa: E402
                     short_path, signer, step, written_forms)
from postinstall import PATH_LIST, PLACEHOLDER, replace_path  # noqa: E402

build = step()
root = Path(os.environ["TEMP"], "c")
if not root.is_dir():
    sys.exit()  # conda.R kept the one of an earlier run
prefixes = [root, root / "envs" / "rave-rpymat-conda-env"]
own_folders = written_forms(build.dir, os.environ["TEMP"])

# 1. Miniforge's uninstaller
for name in ("Uninstall-Miniforge3.exe", "_conda.exe", "pre_uninstall.bat"):
    remove_tree(root / name)

# 2. pip's programs
wrapper = root / "Lib" / "site-packages" / "conda" / "shell" / "cli-64.exe"
if signer(wrapper) != "Anaconda, Inc.":
    fail(f"{wrapper} should have Anaconda's signature, but is signed by: {signer(wrapper) or 'nobody'}")
hashed = "sha256=" + base64.urlsafe_b64encode(hashlib.sha256(wrapper.read_bytes()).digest()).decode().rstrip("=")
wrapped = []
for prefix in prefixes:
    records = list((prefix / "Lib" / "site-packages").glob("*.dist-info/RECORD"))
    for program in sorted((prefix / "Scripts").glob("*.exe")):
        if not zipfile.is_zipfile(program) or not mentions(program, own_folders):
            continue
        with zipfile.ZipFile(program) as archive:
            code = archive.read("__main__.py").decode("utf-8")
        if b"pythonw.exe" in program.read_bytes():
            fail(f"{program} opens windows of its own, which this step does not know.")
        script = program.with_name(program.stem + "-script.py")
        script.write_text(f"#!{prefix / 'python.exe'}\n{code}", encoding="utf-8", newline="\n")
        shutil.copyfile(wrapper, program)
        # pip removes what RECORD lists; the script has no hash there, as its first line changes
        entry = f"../../Scripts/{program.name}"
        for record in records:
            rows = list(csv.reader(io.StringIO(record.read_text(encoding="utf-8"))))
            if entry in (row[0] for row in rows if row):
                rows = [[entry, hashed, wrapper.stat().st_size] if row[0] == entry else row for row in rows]
                rows.append([f"../../Scripts/{script.name}", "", ""])
                with open(record, "w", encoding="utf-8", newline="") as file:
                    csv.writer(file, lineterminator="\n").writerows(rows)
                break
        else:
            fail(f"No package of {prefix} lists {program.name} in its RECORD.")
        wrapped.append(program.stem)
say(f"== {len(wrapped)} programs that pip made have conda's wrapper now:", ", ".join(wrapped))

# 3. The placeholder
conda, r = PLACEHOLDER + r"\ExternBin\conda", PLACEHOLDER + r"\ExternBin\R"
moves = [(root, conda), (short_path(root), conda), (build.roots / "r", r), (short_path(build.roots / "r"), r)]
wanted = own_folders + written_forms(PLACEHOLDER)
listed, compiled, left = [], [], []
for file in mentioning(files_below(root), wanted):
    if file.endswith(".pyc"):
        compiled.append(file)
        continue
    for old, new in moves:
        replace_path(file, old, new)
    (left if mentions(file, own_folders) else listed).append(file[4:])
again = {prefix: [] for prefix in reversed(prefixes)}  # the environment is in a folder of the base
for file in compiled:
    os.unlink(file)
    if source_from_cache(file[4:]) not in listed:
        next(found for prefix, found in again.items() if prefix in Path(file[4:]).parents).append(file)
for prefix, found in again.items():
    if not found:
        continue  # compileall takes an empty list for all of Python's library
    sources = build.tmp / "sources.txt"
    sources.write_text("\n".join(source_from_cache(file[4:]) for file in found), encoding="utf-8")
    status = run([prefix / "python.exe", "-I", "-X", "utf8", "-m", "compileall", "-q", "-f", "-j", "0", "-s", root,
                  "-p", conda, "-i", sources])
    if status:
        fail(f"Cannot compile Python files in {prefix} (exit status {status}).")
    say(f"== Compiled again in {prefix.name}: {len(found)} files")
    left += [file[4:] for file in mentioning(found, own_folders)]

# 4. Nothing names the build
if left:
    fail("\n  ".join([f"{len(left)} files still name the build's folders:", *left[:50]]))
lines = sorted(os.path.relpath(file, root).replace("\\", "/") for file in listed)
(root / PATH_LIST).write_text("".join(line + "\n" for line in lines), encoding="utf-8", newline="\n")
say(f"== {len(lines)} files name the folder of the installation ({PATH_LIST})")
move(root, build.roots / "conda")
say(f"roots/conda: {folder_size(build.roots / 'conda')}")
