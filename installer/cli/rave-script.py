"""The program of `rave`. On Windows <root>/bin/rave.exe runs this file beside it, with
the Python its first line names (the setup program writes that line). On macOS and
Linux <build>/bin/rave, a bash launcher file, runs this file beside it with the Python of
the installer. It runs the front beside this file, as in a checkout, or else the one of the
build: <root>/current/cli on Windows, <build>/cli on macOS and Linux."""

import os
import sys

# NOTE: OS-specific
# Windows has this file in <root>/bin and the front in <root>/current/cli; macOS and
# Linux have this file in <build>/bin and the front in <build>/cli
here = os.path.dirname(os.path.realpath(__file__))
above = os.path.dirname(here)
for folder in (here, os.path.join(above, "current", "cli"), os.path.join(above, "cli")):
    if os.path.isdir(os.path.join(folder, "rave_cli")):
        sys.path.insert(0, folder)
        break
else:
    sys.exit("RAVE is incomplete. Run the RAVE installer again.")

from rave_cli.main import main  # noqa: E402

main(__file__)
