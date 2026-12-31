# NOTE: OS-specific
"""Stage pandoc of the RAVE .deb build (installer/linux/build.py runs it): <root>/ExternBin/pandoc,
with the pandoc program and the archive's license files when it has any, as on macOS.

Downloads pandoc's Linux archive for this processor (amd64 or arm64) at the pinned version
from its GitHub releases, checks its SHA-256 against the pin (PandocSHA256-<arch>), and
checks that `pandoc --version` reports the pin, as the Windows build does. Records
PandocVersion and PandocSHA256 in state/pandoc.dcf."""

import os
import shutil
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (download, fail, folder_size, output_of, pin, remove_tree, say, step, unpack_tar,  # noqa: E402
                     write_state)

build = step()
version = pin(build, "PandocVersion")
name = f"pandoc-{version}-linux-{build.arch}.tar.gz"
sha = download(f"https://github.com/jgm/pandoc/releases/download/{version}/{name}", build.downloads / name,
               pin(build, f"PandocSHA256-{build.arch}"))
work = build.tmp / "pandoc-unpack"
unpack_tar(build.downloads / name, work)
entries = sorted(path for path in work.rglob("*") if path.is_file() or path.is_symlink())
say("== The archive's files", *(f"{path.relative_to(work)}{' (link)' if path.is_symlink() else ''}"
                                for path in entries), sep="\n  ")
programs = [path for path in entries if path.name == "pandoc" and path.parent.name == "bin"
            and not path.is_symlink()]
if len(programs) != 1:
    fail(f"Expected one bin/pandoc in {name}, found {len(programs)}.")

root = build.roots.pandoc
remove_tree(root)
root.mkdir(parents=True)
shutil.copy2(programs[0], root / "pandoc")
(root / "pandoc").chmod(0o755)
licenses = [path for path in entries if path.name.upper().startswith(("COPYING", "COPYRIGHT", "LICENSE"))
            and not path.is_symlink()]
for path in licenses:
    shutil.copy2(path, root / path.name)
say("License files:", ", ".join(path.name for path in licenses) or "none in the archive")
reported = output_of([root / "pandoc", "--version"])
say("pandoc --version:", reported)
if reported.split()[1:2] != [version]:
    fail(f"{root / 'pandoc'} reports {reported}, but the pin is {version}.")
write_state(build.dir, "pandoc", PandocVersion=version, PandocSHA256=sha)
remove_tree(work)
say(f"{root}: {folder_size(root)}")
