# NOTE: OS-specific
# Every function in this file serves the Linux build only.
"""Stage deb of the RAVE build for Linux, the last stage (P2.3): the .deb.

1. Stage check must have passed, and no other stage may have run since: it tried what ships.
2. The package root, in tmp/deb/debian/rave (the folder in which dpkg-shlibdeps expects the
   files of a package):
   - From /opt/rave as the stages made it (helpers.final_folders()): the build r<x.y>
     without its UPDATED, the link current, ExternBin, bin, site-library, and
     UserPreferences/shared/data (the pipelines, template brains and snippets of stage
     assets, which a session needs). Files are hard links where the file system allows.
   - Not from there: what RAVE makes after the installation, which the postinst makes: the
     profile (profiles/), the data folders (data/), the accounts' folders
     (UserPreferences/shared/users) and the build's UPDATED.
   - /usr/bin/rave, a link to /opt/rave/current/bin/rave; the launcher's unit file in
     /usr/lib/systemd/user; the link /usr/lib/R/site-library/ravemanager to
     /opt/rave/site-library/ravemanager (Decision 19); /usr/share/doc/rave/copyright, from
     debian/copyright.in: the licenses of RAVE and of its parts.
   - DEBIAN/control from debian/control.in. Version: the build id. Maintainer: that of the
     DESCRIPTION of the build's ravemanager. Depends (Decision 14, and D4 and D5 of revision
     5): r-base-core (>= <x.y>.0), DEPENDS below, and the libraries that dpkg-shlibdeps finds
     for the compiled R packages (the libs/ folders of the build's library; not Python's,
     whose few libraries every Ubuntu installation has). installer/linux/README.md, section
     "Ubuntu packages", says why RAVE needs each package.
   - The maintainer scripts preinst, prerm, postinst and postrm of debian/, each with
     debian/common.sh in place of its line "# @COMMON@".
3. dpkg-deb --build --root-owner-group -Zzstd makes
   out/RAVE-<BuildId>-R<x.y>-ubuntu<VERSION_ID>-<arch>.deb; -Zxz when that file is 2 GiB or
   larger (a GitHub release takes only files under 2 GiB), and the step fails when it still is.
Records Deb, DebSHA256 and DebBytes in state/deb.dcf.
"""

import importlib.metadata
import os
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (fail, folder_size, os_release, pin, read_dcf, read_state, remove_tree, run, say,  # noqa: E402
                     sha256, step, write_state)

# Where the .deb installs RAVE, whatever folder the build used (RAVE_BUILD_ROOT, for tests)
INSTALL_ROOT = "/opt/rave"
# A GitHub release takes only files smaller than this (2 GiB)
LIMIT = 2 * 2**30
# The scripts that dpkg runs, in debian/
SCRIPTS = ("preinst", "prerm", "postinst", "postrm")
# The line of each script that debian/common.sh replaces
COMMON_LINE = "# @COMMON@"
# Decision 14, and D4 and D5 of revision 5, before the libraries of the compiled R packages
DEPENDS = ("r-recommended", "pandoc", "procps", "openssl", "ca-certificates", "systemd", "curl", "acl",
           "dbus-user-session")


def check_order(build):
    """Stage check must have passed, and no stage but this one may have run since."""
    state = build.dir / "state"
    checked = state / "check.dcf"
    if not checked.is_file():
        fail("Stage check has not passed: run it first.")
    newer = sorted(path.stem for path in state.glob("*.dcf")
                   if path.stem not in ("check", "deb") and path.stat().st_mtime > checked.stat().st_mtime)
    if newer:
        fail(f"Stage {', '.join(newer)} ran after stage check: run stage check again.")


def check_inputs(build):
    """What the .deb ships must be there, from the stages that make it."""
    roots = build.roots
    needed = [
        (roots.build / "BUILD", "info"), (roots.build / "profile.dcf", "info"), (roots.library, "library"),
        (roots.build / "bin" / "rave", "info"), (roots.site_library / "ravemanager" / "RAVE-INSTALLER", "info"),
        (roots.shared, "assets"), (roots.r.parent, "r"), (roots.bin, "info"),
    ]
    for path, stage in needed:
        if not os.path.lexists(path):
            fail(f"{path} is missing: run stage {stage} first.")
    if not roots.current.is_symlink() or Path(os.path.realpath(roots.current)) != roots.build.resolve():
        fail(f"{roots.current} must be a link to {roots.build}: run stage info first.")
    shipped = read_dcf(roots.build / "BUILD").get("BuildId")
    if shipped != build.id:
        fail(f"{roots.build / 'BUILD'} is of build {shipped}, not {build.id}: run stage info again.")
    if str(build.root) != INSTALL_ROOT:
        say(f"The build's files are in {build.root}; the .deb installs them into {INSTALL_ROOT}.")


def place_file(source, target):
    """A file of the package root: a link as it is (never followed), a file as a hard link,
    or as a copy where the file system allows no hard link. Anything else is left out."""
    info = os.lstat(source)
    if stat.S_ISLNK(info.st_mode):
        os.symlink(os.readlink(source), target)
    elif stat.S_ISREG(info.st_mode):
        try:
            os.link(source, target)
        except OSError:
            shutil.copy2(source, target)
    else:
        say(f"Left out {source}: it is not a file, a folder or a link.")


def place_tree(source, target, skip=()):
    """Puts the folder `source` at `target` in the package root, with the modes of its
    folders; the paths in `skip` are left out."""
    source, target = Path(source), Path(target)
    for here, folders, names in os.walk(source):
        here = Path(here)
        there = target / here.relative_to(source)
        there.mkdir(parents=True, exist_ok=True)
        there.chmod(stat.S_IMODE(os.lstat(here).st_mode))
        links = [name for name in folders if (here / name).is_symlink()]
        folders[:] = sorted(name for name in folders if name not in links and here / name not in skip)
        for name in sorted(names + links):
            if here / name not in skip:
                place_file(here / name, there / name)


def folder(path):
    """A folder of the package root, made with its parents (mode 755)."""
    Path(path).mkdir(mode=0o755, parents=True, exist_ok=True)
    return Path(path)


def stage_files(build, package):
    """The files of the package root, but DEBIAN: from the build's folders, then the links,
    the unit file and the copyright file outside /opt/rave."""
    roots = build.roots
    root = Path(build.root)
    target = folder(package / INSTALL_ROOT.lstrip("/"))
    trees = [roots.build.name, roots.r.parent.name, roots.bin.name, roots.site_library.name]
    for name in trees:
        place_tree(root / name, target / name, skip={roots.build / "UPDATED"})
    # current, relative as the postinst expects it
    os.symlink(roots.build.name, target / roots.current.name)
    shipped = {*trees, roots.current.name}
    data = roots.shared.relative_to(root)
    place_tree(roots.shared, target / data)
    for part in reversed(data.parents[:-1]):
        (target / part).chmod(0o755)
    left = sorted(set(os.listdir(root)) - shipped - {data.parts[0]})
    if left:
        say(f"Not in the .deb, from {root}: {', '.join(left)} (what RAVE makes after the installation).")

    os.symlink(f"{INSTALL_ROOT}/current/bin/rave", folder(package / "usr" / "bin") / "rave")
    unit = build.installer / "payload" / "systemd" / "rave-launcher.service"
    copied = folder(package / "usr" / "lib" / "systemd" / "user") / unit.name
    shutil.copyfile(unit, copied)
    copied.chmod(0o644)
    os.symlink(f"{INSTALL_ROOT}/site-library/ravemanager",
               folder(package / "usr" / "lib" / "R" / "site-library") / "ravemanager")


def description_field(path, name):
    """A field of a DESCRIPTION file, whose value may go on in lines that start with white
    space (joined with one space); "" when the file has no such field."""
    value, found = [], False
    for line in Path(path).read_text(encoding="utf-8", errors="replace").splitlines():
        if found and line[:1] in (" ", "\t"):
            value.append(line.strip())
            continue
        if found:
            break
        key, colon, rest = line.partition(":")
        if colon and key == name:
            found = True
            value.append(rest.strip())
    return " ".join(part for part in value if part)


def r_packages(library):
    """A line "<package> <version>: <license> (<repository>)" for each package of the library,
    in the order of their folders' names. The repository is DESCRIPTION's RemoteRepos, else
    Repository, else "local", as installer/common/R/helpers.R has it."""
    names = sorted(os.listdir(library))
    unfinished = [name for name in names if name.startswith("00LOCK")]
    if unfinished:
        fail(f"The library has unfinished installs: {', '.join(unfinished)}")
    lines = []
    for name in names:
        description = Path(library, name, "DESCRIPTION")
        if not description.is_file():
            continue
        field = lambda key: description_field(description, key)  # noqa: E731
        lines.append(f"{field('Package') or name} {field('Version')}: {field('License') or 'not stated'} "
                     f"({field('RemoteRepos') or field('Repository') or 'local'})")
    return lines


def python_license(meta):
    """The license that a Python package states, in one line."""
    stated = [(meta.get(key) or "").strip() for key in ("License-Expression", "License")]
    stated = [text for text in stated if text and text.upper() != "UNKNOWN"]
    if stated and "\n" not in stated[0] and len(stated[0]) <= 80:
        return stated[0]
    kinds = [text.split(" :: ")[-1] for text in (meta.get_all("Classifier") or []) if text.startswith("License ::")]
    if kinds:
        return ", ".join(kinds)
    return "in its files" if stated else "not stated"


def python_packages(environment):
    """A line "<package> <version>: <license>" for each package in the site-packages of
    RAVE's Python, by name."""
    found = sorted(Path(environment).glob("lib/python3*/site-packages"))
    if not found:
        fail(f"{environment} has no lib/python3.x/site-packages: run stage python first.")
    rows = {}
    for dist in importlib.metadata.distributions(path=[str(found[0])]):
        name = dist.metadata.get("Name")
        if name:
            rows[name.lower()] = f"{name} {dist.version}: {python_license(dist.metadata)}"
    return [rows[key] for key in sorted(rows)]


def fill(template, values):
    """The text of `template` with each @NAME@ replaced by values[NAME]."""
    text = Path(template).read_text(encoding="utf-8")
    missing = sorted(set(re.findall(r"@([A-Z][A-Z0-9_]*)@", text)) - set(values))
    if missing:
        fail(f"{template} has placeholders without a value: {', '.join(missing)}")
    return re.sub(r"@([A-Z][A-Z0-9_]*)@", lambda found: str(values[found[1]]), text)


def copyright_text(build):
    """debian/copyright.in filled with the facts of the build, the licenses of the library's
    packages and of the Python packages, and the license texts. pandoc and Node.js are
    Ubuntu's packages, which the file names but does not include."""
    roots = build.roots
    facts = {**read_state(build.dir), **read_dcf(roots.build / "BUILD")}
    needed = ["PipelinesCommit", "GistsCommit", "Templates", "PandocVersion", "PythonVersion", "NodeVersion"]
    missing = [name for name in needed if not facts.get(name)]
    if missing:
        fail(f"{roots.build / 'BUILD'} and the state files lack {', '.join(missing)}: run the stages that record them.")
    packages = r_packages(roots.library)
    python = python_packages(roots.environment)
    text = lambda path: Path(path).read_text(encoding="utf-8", errors="replace").rstrip()  # noqa: E731
    values = {
        "BUILD_ID": build.id, "R_VERSION": facts.get("RVersion") or build.r_version, "R_MINOR": build.r_minor,
        "RAVEMANAGER_VERSION": description_field(roots.library / "ravemanager" / "DESCRIPTION", "Version"),
        "RAVEMANAGER_LICENSE": text(build.checkout / "LICENSE.md"),
        "PACKAGE_COUNT": len(packages), "PACKAGES": "\n".join(packages),
        "PIPELINES_COMMIT": facts["PipelinesCommit"], "GISTS_COMMIT": facts["GistsCommit"],
        "TEMPLATES": facts["Templates"],
        "FREESURFER_LICENSE": text(build.checkout / "installer" / "common" / "licenses" / "FreeSurfer.txt"),
        "PANDOC_VERSION": facts["PandocVersion"], "PYTHON_VERSION": facts["PythonVersion"],
        "PYTHON_RELEASE": pin(build, "PythonStandaloneRelease"),
        "PYTHON_PACKAGE_COUNT": len(python), "PYTHON_PACKAGES": "\n".join(python),
        "NODE_VERSION": facts["NodeVersion"],
    }
    return fill(build.installer / "debian" / "copyright.in", values)


def compiled_objects(library):
    """The shared objects of the compiled R packages: ELF files in the libs/ folders."""
    found = []
    for path in sorted(Path(library).glob("*/libs/**/*.so*")):
        if path.is_file() and not path.is_symlink():
            with open(path, "rb") as file:
                if file.read(4) == b"\x7fELF":
                    found.append(str(path))
    return found


def depends(build, work, library):
    """The Depends field: r-base-core (>= <x.y>.0), DEPENDS, and what dpkg-shlibdeps gives for
    the compiled R packages, without its own r-base-core (libR.so, through /usr/lib/R/lib),
    which has no upper limit here."""
    objects = compiled_objects(library)
    found = []
    if objects:
        # dpkg-shlibdeps reads the package names from debian/control
        (work / "debian" / "control").write_text("Source: rave\n\nPackage: rave\nArchitecture: any\n",
                                                 encoding="utf-8")
        done = subprocess.run(["dpkg-shlibdeps", "-O", "-l/usr/lib/R/lib", *objects], cwd=work,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        for line in done.stderr.splitlines():
            if "should already be installed in their package's directory" not in line:
                say(line)
        if done.returncode:
            fail(f"dpkg-shlibdeps failed (exit status {done.returncode}).")
        given = next((line for line in done.stdout.splitlines() if line.startswith("shlibs:Depends=")), "")
        found = [part.strip() for part in given.partition("=")[2].split(",") if part.strip()]
    say(f"dpkg-shlibdeps, for {len(objects)} shared objects of R packages: {', '.join(found) or 'nothing'}")
    names = lambda entry: [part.split()[0] for part in entry.split("|")]  # noqa: E731
    found = [entry for entry in found if "r-base-core" not in names(entry)]
    result = [f"r-base-core (>= {build.r_minor}.0)", *DEPENDS]
    return result + [entry for entry in found if entry not in result]


def installed_size(package):
    """What the package takes when installed, in KiB, as dpkg counts it: each file rounded up
    to whole KiB, and one for each folder and link."""
    total, seen = 0, set()
    for here, folders, names in os.walk(package):
        for name in folders + names:
            info = os.lstat(os.path.join(here, name))
            if not stat.S_ISREG(info.st_mode):
                total += 1
            elif (info.st_dev, info.st_ino) not in seen:
                seen.add((info.st_dev, info.st_ino))
                total += (info.st_size + 1023) // 1024
    return total


def control_files(build, package, values):
    """DEBIAN: control, and the maintainer scripts with debian/common.sh in them."""
    debian = build.installer / "debian"
    control = folder(package / "DEBIAN")
    (control / "control").write_text(fill(debian / "control.in", values), encoding="utf-8")
    (control / "control").chmod(0o644)
    common = (debian / "common.sh").read_text(encoding="utf-8").rstrip("\n")
    for name in SCRIPTS:
        lines = (debian / name).read_text(encoding="utf-8").split("\n")
        if lines.count(COMMON_LINE) != 1:
            fail(f"{debian / name} must have the line {COMMON_LINE!r} once.")
        lines[lines.index(COMMON_LINE)] = common
        (control / name).write_text("\n".join(lines), encoding="utf-8")
        (control / name).chmod(0o755)


# NOTE: OS-specific
def make_deb(package, out):
    """dpkg-deb with zstd, or with xz when that file is LIMIT or larger; returns the file."""
    for compression in ("zstd", "xz"):
        say(f"== dpkg-deb, compressed with {compression}")
        remove_tree(out)
        status = run(["dpkg-deb", "--build", "--root-owner-group", f"-Z{compression}", package, out])
        if status or not out.is_file():
            fail(f"dpkg-deb failed (exit status {status}).")
        size = out.stat().st_size
        say(f"{out.name}: {size / 2**20:.0f} MiB with {compression}")
        if size < LIMIT:
            return out
    remove_tree(out)
    fail(f"The .deb is {LIMIT // 2**30} GiB or larger even with xz ({size / 2**30:.2f} GiB): a GitHub release "
         "takes only smaller files.")


def main():
    os.umask(0o022)
    build = step()
    check_order(build)
    check_inputs(build)
    release = os_release().get("VERSION_ID") or fail("/etc/os-release names no VERSION_ID.")
    maintainer = description_field(build.roots.library / "ravemanager" / "DESCRIPTION", "Maintainer")
    if not re.fullmatch(r"[^<>]+ <[^<>\s]+@[^<>\s]+>", maintainer):
        fail(f"The DESCRIPTION of ravemanager in {build.roots.library} has no Maintainer \"Name <address>\" "
             f"(it has: {maintainer or 'none'}).")

    work = build.tmp / "deb"
    remove_tree(work)
    package = folder(work / "debian" / "rave")
    say(f"== The package root: {package}")
    stage_files(build, package)
    doc = folder(package / "usr" / "share" / "doc" / "rave")
    (doc / "copyright").write_text(copyright_text(build), encoding="utf-8")
    (doc / "copyright").chmod(0o644)
    say(f"Package root: {folder_size(package)}")

    library = package / INSTALL_ROOT.lstrip("/") / build.roots.build.name / "library"
    values = {
        "VERSION": build.id, "ARCH": build.arch, "MAINTAINER": maintainer, "R_MINOR": build.r_minor,
        "INSTALLED_SIZE": installed_size(package), "DEPENDS": ", ".join(depends(build, work, library)),
    }
    control_files(build, package, values)
    say("DEBIAN/control:", (package / "DEBIAN" / "control").read_text(encoding="utf-8"), sep="\n")

    build.out.mkdir(parents=True, exist_ok=True)
    deb = make_deb(package, build.out / f"RAVE-{build.id}-R{build.r_minor}-ubuntu{release}-{build.arch}.deb")
    remove_tree(work)
    size, digest = deb.stat().st_size, sha256(deb)
    say(f"{deb}: {size / 2**20:.0f} MiB, SHA-256 {digest}")
    write_state(build.dir, "deb", Deb=deb.name, DebSHA256=digest, DebBytes=size)


main()
