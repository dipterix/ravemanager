# NOTE: OS-specific
"""Stage nodejs of the RAVE .deb build (installer/linux/build.py runs it): <root>/ExternBin/nodejs,
the official Node.js release as it is (bin/node, npm and npx with their links, lib/node_modules,
include, share, LICENSE, ...), as the macOS build has it.

Downloads the pinned version's archive for this processor (x64 for amd64, arm64) from
nodejs.org, checks its SHA-256 against the pin (NodeSHA256-<arch>), and checks that bin/node
reports the pin. Records NodeVersion and NodeSHA256 in state/nodejs.dcf.

The Linux SHA-256 pins stay empty until downloads from nodejs.org are approved; while they are
empty, this stage stops before it downloads anything. A build without this stage has no
Node.js: stage info writes NodeVersion "none" into BUILD, stage check says that the build has
no Node.js, and <root>/bin gets no links to node, npm and npx."""

import os
import re
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (download, fail, folder_size, move, only_folder, output_of, pin, remove_tree, say,  # noqa: E402
                     step, unpack_tar, write_state)

build = step()
version = pin(build, "NodeVersion")
field = f"NodeSHA256-{build.arch}"
pinned = build.pins.get(field, "")
if not re.fullmatch(r"[0-9a-f]{64}", pinned):
    fail(f"{field} in {os.environ['RAVE_BUILD_PINS']} is empty: the Linux SHA-256 values of Node.js are filled "
         "after downloads from nodejs.org are approved. Until then, build without stage nodejs (leave it out "
         "of --stages); stages info, check and deb then make a build that has no Node.js.")
machine = {"amd64": "x64", "arm64": "arm64"}.get(build.arch) or fail(f"Node.js has no Linux release for {build.arch}.")
top = f"node-v{version}-linux-{machine}"
name = f"{top}.tar.gz"
sha = download(f"https://nodejs.org/dist/v{version}/{name}", build.downloads / name, pinned)
work = build.tmp / "nodejs-unpack"
unpack_tar(build.downloads / name, work)
unpacked = only_folder(work)
if unpacked.name != top:
    fail(f"Expected the one folder {top} in {name}, found {unpacked.name}.")
node = unpacked / "bin" / "node"
for needed in (node, unpacked / "bin" / "npm", unpacked / "LICENSE"):
    if not needed.is_file():
        fail(f"{name} has no {needed.relative_to(unpacked)}.")
reported = output_of([node, "--version"])
say("bin/node --version:", reported)
if reported != f"v{version}":
    fail(f"bin/node reports {reported}, but the pin is {version}.")
move(unpacked, build.roots.nodejs)
write_state(build.dir, "nodejs", NodeVersion=version, NodeSHA256=sha)
remove_tree(work)
say(f"{build.roots.nodejs}: {folder_size(build.roots.nodejs)}")
