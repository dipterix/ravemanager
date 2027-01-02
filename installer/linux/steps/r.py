# NOTE: OS-specific
"""Stage r of the RAVE .deb build (installer/linux/build.py runs it, as root): CRAN's R and the
Ubuntu packages that the build needs (steps/ubuntu-packages.txt), with apt's default
Recommends, through prepare_ubuntu() of installer/linux/helpers.py. Ubuntu's own R (4.3.3 on
Ubuntu 24.04) is never installed: CRAN's repository is added first, in the form of
installer/linux/INSTALL.md, and the stage stops before it installs anything of R unless CRAN
offers the R minor version that the build is for (--r-minor). In the container of
docker/Dockerfile.build everything is there already, and apt installs only updates.

Then it links <root>/ExternBin/R to R's home folder, /usr/lib/R, where the front and RAVE's
profile find R, and checks that R runs through the link. It also checks that Ubuntu's pandoc and
Node.js (the packages pandoc and nodejs, in /usr/bin), which RAVE uses on Linux instead of copies
of its own, report the versions PandocVersion and NodeVersion of pins.dcf. Records RVersion,
RMinor, RPackage (the version of the Ubuntu package r-base-core), Arch (amd64 or arm64),
UbuntuVersion, UbuntuCodename, PandocVersion and NodeVersion in state/r.dcf."""

import os
import re
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (fail, installed_version, os_release, output_of, pin, prepare_ubuntu, remove_tree,  # noqa: E402
                     say, step, write_state)

R_HOME = "/usr/lib/R"
# The fact in state/r.dcf (and its pin), Ubuntu's package, and its program
UBUNTU_PROGRAMS = (("PandocVersion", "pandoc", "/usr/bin/pandoc"), ("NodeVersion", "nodejs", "/usr/bin/node"))

build = step()
prepare_ubuntu(pin(build, "CranKeyFingerprint"), r_minor=build.r_minor)
link = build.roots.r
link.parent.mkdir(parents=True, exist_ok=True)
if not (link.is_symlink() and os.readlink(link) == R_HOME):
    remove_tree(link)
    link.symlink_to(R_HOME)
say(f"{link} -> {R_HOME}")
version = output_of([link / "bin" / "Rscript", "--vanilla", "-e", "cat(format(getRversion()), '\\n')"])
minor = ".".join(version.split(".")[:2])
say(f"R {version} runs through {link}")
if minor != build.r_minor:
    fail(f"R {version} is installed, but this build is for R {build.r_minor}.")
# Ubuntu's pandoc ("pandoc 3.1.3") and Node.js ("v18.19.1"), each at its pin
programs = {}
for name, package, program in UBUNTU_PROGRAMS:
    if not os.path.exists(program):
        fail(f"{program} is missing: Ubuntu's package {package} is not installed.")
    line = output_of([program, "--version"])
    found = re.search(r"\d+(?:[.]\d+)+", line)
    programs[name] = found[0] if found else ""
    if programs[name] != pin(build, name):
        fail(f"{program} --version reports {line!r}, but pins.dcf has {name}: {pin(build, name)}. Check that RAVE "
             f"works with Ubuntu's {package} {programs[name] or '(version unknown)'}, then change the pin.")
    say(f"Ubuntu's {package}: {program} {programs[name]}")
release = os_release()
write_state(build.dir, "r", RVersion=version, RMinor=minor, RPackage=installed_version("r-base-core"),
            Arch=build.arch, UbuntuVersion=release.get("VERSION_ID", ""),
            UbuntuCodename=release.get("VERSION_CODENAME", ""), **programs)
