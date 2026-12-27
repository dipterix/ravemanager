"""The program of `rave`: on Windows <root>/bin/rave.exe runs this file beside it, with
the Python its first line names (the setup program writes that line). It runs the front
of the build in <root>/current/cli, or the one beside this file, as in a checkout."""

import os
import sys

here = os.path.dirname(os.path.realpath(__file__))
for folder in (here, os.path.join(os.path.dirname(here), "current", "cli")):
    if os.path.isdir(os.path.join(folder, "rave_cli")):
        sys.path.insert(0, folder)
        break
else:
    sys.exit("RAVE is incomplete. Run the RAVE installer again.")

from rave_cli.main import main  # noqa: E402

main(__file__)
