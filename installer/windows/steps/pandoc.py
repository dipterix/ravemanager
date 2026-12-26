"""Stage pandoc of the RAVE installer build for Windows: roots/pandoc, with pandoc.exe and
its license files.

Downloads pandoc's zip for Windows at the pinned version from its GitHub releases, checks
its SHA-256 against the pin, and checks that `pandoc --version` reports the pin. Records
PandocVersion and PandocSHA256 in state/pandoc.dcf."""

import os
import shutil
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import download, fail, folder_size, output_of, pin, remove_tree, say, step, unzip, write_state  # noqa: E402

build = step()
version = pin(build, "PandocVersion")
name = f"pandoc-{version}-windows-x86_64.zip"
sha = download(f"https://github.com/jgm/pandoc/releases/download/{version}/{name}", build.downloads / name,
               pin(build, "PandocSHA256"))
work = build.tmp / "pandoc-unzip"
unzip(build.downloads / name, work)
files = sorted(path for path in work.rglob("*") if path.is_file())
say("== The zip's files", *(path.relative_to(work) for path in files), sep="\n  ")
programs = [path for path in files if path.name.lower() == "pandoc.exe"]
if len(programs) != 1:
    fail(f"Expected one pandoc.exe in {name}, found {len(programs)}.")

root = build.roots / "pandoc"
remove_tree(root)
root.mkdir()
licenses = [path for path in files if path.name.upper().startswith(("COPYING", "COPYRIGHT", "LICENSE"))]
for path in [*programs, *licenses]:
    shutil.copy2(path, root / path.name)
say("License files:", ", ".join(path.name for path in licenses) or "none in the zip")
reported = output_of([root / "pandoc.exe", "--version"])
say("pandoc --version:", reported)
if reported.split()[1:2] != [version]:
    fail(f"{root / 'pandoc.exe'} reports {reported}, but the pin is {version}.")
write_state(build.dir, "pandoc", PandocVersion=version, PandocSHA256=sha)
remove_tree(work)
say(f"roots/pandoc: {folder_size(root)}")
