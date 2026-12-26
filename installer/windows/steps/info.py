"""Stage info of the RAVE installer build for Windows, after info.R: the `rave` command.

  roots/build/cli             the front (installer/cli/rave_cli), compiled
  roots/build/postinstall.py  what the setup runs after it copied the files
  roots/bin/rave.exe          conda's own wrapper program, from roots/conda: Anaconda signed it,
                              so Windows' Smart App Control lets it run
  roots/bin/rave-script.py    what rave.exe runs, with the Python in its first line, below
                              PLACEHOLDER until postinstall.py puts the real folder in
Records RaveSigner in state/info.dcf.
"""

import os
import shutil
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import fail, remove_tree, run, say, signer, step, write_state  # noqa: E402
from postinstall import PLACEHOLDER  # noqa: E402

build = step()
python = build.roots / "python" / "python.exe"
wrapper = build.roots / "conda" / "Lib" / "site-packages" / "conda" / "shell" / "cli-64.exe"
for path, stage in ((python, "python"), (wrapper, "conda")):
    if not path.is_file():
        fail(f"No {path}: run stage {stage} first.")

front = build.roots / "build" / "cli"
remove_tree(front)
(front / "rave_cli").mkdir(parents=True)
for source in sorted((build.checkout / "installer" / "cli" / "rave_cli").glob("*.py")):
    shutil.copy2(source, front / "rave_cli")
status = run([python, "-I", "-m", "compileall", "-q", "-s", front, "-p", PLACEHOLDER + r"\current\cli", front])
if status:
    fail(f"Cannot compile the front (exit status {status}).")
shutil.copy2(build.installer / "postinstall.py", build.roots / "build")
say("Copied installer/cli and postinstall.py to", build.roots / "build")

signed_by = signer(wrapper)
if signed_by != "Anaconda, Inc.":
    fail(f"{wrapper} should have Anaconda's signature, but is signed by: {signed_by or 'nobody'}")
bin_folder = build.roots / "bin"
remove_tree(bin_folder)
bin_folder.mkdir()
shutil.copyfile(wrapper, bin_folder / "rave.exe")
code = (build.checkout / "installer" / "cli" / "rave-script.py").read_text(encoding="utf-8")
(bin_folder / "rave-script.py").write_text(f"#!{PLACEHOLDER}\\ExternBin\\python\\python.exe\n{code}",
                                           encoding="utf-8", newline="\n")
say("Made", bin_folder / "rave.exe")
write_state(build.dir, "info", RaveSigner=signed_by)
