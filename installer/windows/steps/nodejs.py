"""Stage nodejs of the RAVE installer build for Windows: roots/nodejs, the official Node.js
release as it is (node.exe, npm.cmd, npx.cmd, node_modules, LICENSE, ...).

Downloads the pinned version's zip for x64 from nodejs.org, checks its SHA-256 against the
pin, and checks that node.exe reports the pin. Records NodeVersion, NodeSHA256 and
NodeSigner (who signed node.exe) in state/nodejs.dcf."""

import os
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (download, fail, folder_size, move, only_folder, output_of, pin, remove_tree, say, signer,  # noqa: E402
                     step, unzip, write_state)

build = step()
version = pin(build, "NodeVersion")
name = f"node-v{version}-win-x64.zip"
sha = download(f"https://nodejs.org/dist/v{version}/{name}", build.downloads / name, pin(build, "NodeSHA256"))
work = build.tmp / "nodejs"
unzip(build.downloads / name, work)
unpacked = only_folder(work)
node = unpacked / "node.exe"
for needed in (node, unpacked / "npm.cmd", unpacked / "LICENSE"):
    if not needed.is_file():
        fail(f"{name} has no {needed.name}.")
reported = output_of([node, "--version"])
say("node --version:", reported)
if reported != f"v{version}":
    fail(f"node.exe reports {reported}, but the pin is {version}.")
by = signer(node)
say("node.exe is signed by:", by or "nobody")
move(unpacked, build.roots / "nodejs")
write_state(build.dir, "nodejs", NodeVersion=version, NodeSHA256=sha, NodeSigner=by or "none")
remove_tree(work)
say(f"roots/nodejs: {folder_size(build.roots / 'nodejs')}")
