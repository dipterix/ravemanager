"""Stage setup of the RAVE installer build for Windows, after setup.R: the setup program.

1. Stage check must have passed, and no other stage may have run since: it tried what ships.
   (build.py --quick makes a program for tests without that, and compresses less.)
2. Inno Setup: the pinned release from GitHub (jrsoftware/issrc), unpacked into tmp/inno. It
   leaves nothing outside that folder (/PORTABLE=1).
3. Compiles installer/windows/setup.iss with the facts of the build into
   out/RAVE-<BuildId>-R<x.y>-x64.exe.
Records Setup, SetupSHA256 and SetupBytes in state/setup.dcf.
"""

import os
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import compile_setup, download, fail, pin, remove_tree, run, say, sha256, step, write_state  # noqa: E402

build = step()
state = build.dir / "state"
checked = state / "check.dcf"
if not checked.is_file():
    fail("Stage check has not passed: run it first.")
newer = [path.stem for path in state.glob("*.dcf")
         if path.stem not in ("run", "check", "documents", "setup") and path.stat().st_mtime > checked.stat().st_mtime]
if newer and not build.quick:
    fail(f"Stage {', '.join(newer)} ran after stage check: run stage check again.")

version = pin(build, "InnoSetupVersion")
name = f"innosetup-{version}.exe"
download(f"https://github.com/jrsoftware/issrc/releases/download/is-{version.replace('.', '_')}/{name}",
         build.downloads / name, pin(build, "InnoSetupSHA256"))
inno = build.tmp / "inno"
remove_tree(inno)
status = run([build.downloads / name, "/PORTABLE=1", "/VERYSILENT", "/SUPPRESSMSGBOXES", "/CURRENTUSER", "/NORESTART",
              f"/DIR={inno}"])
if status or not (inno / "ISCC.exe").is_file():
    fail(f"Cannot unpack Inno Setup (exit status {status}).")

say("== Compiling setup.iss")
program = compile_setup(build, inno / "ISCC.exe", **({"Compression": "lzma2/fast"} if build.quick else {}))
remove_tree(inno)
size = program.stat().st_size
digest = sha256(program)
say(f"{program}: {size / 2**20:.0f} MiB, SHA-256 {digest}")
write_state(build.dir, "setup", Setup=program.name, SetupSHA256=digest, SetupBytes=size)
