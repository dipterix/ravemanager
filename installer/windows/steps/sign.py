"""Stage sign of the RAVE installer build for Windows. RAVE has no certificate for Windows
programs yet, so this only records that nothing was signed. A step that signs belongs before
stage check, which tries what ships, and before stage setup: it would sign every program and
DLL without a valid signature, RAVE's own RAVE-launcher.exe among them, then write
roots/build/LOCK again."""

import os
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import fail, say, step, write_state  # noqa: E402

build = step()
if build.sign:
    fail("There is no certificate for signing on Windows yet: build with --no-sign.")
say("Not signing: the build runs with --no-sign.")
write_state(build.dir, "sign", Signed="false")
