# NOTE: OS-specific
"""Stage info of the RAVE .deb build, after info.R: the `rave` command, and the links and the copy
of ravemanager that /opt/rave holds. The .deb ships each where the build makes it:

  roots/build/bin/rave            installer/macos/payload/bin/rave, the launcher file that macOS
                                  and Linux share, mode 755
  roots/build/bin/rave-script.py  installer/cli/rave-script.py, mode 644
  roots/build/cli/rave_cli        the front in Python that they run, installer/cli/rave_cli/*.py,
                                  mode 644 (emptied first)
  <root>/current                  a link to the build, r<x.y>
  <root>/bin                      links to RAVE's programs, as step 6 of the macOS postinstall makes
                                  them in /Applications/rave/bin: rave, R and Rscript (CRAN's R,
                                  through <root>/ExternBin/R), pandoc and node (Ubuntu's, in
                                  /usr/bin; no npm or npx, which Ubuntu's nodejs does not bring),
                                  and Python's programs. A link is made only when its target
                                  exists, and anything else in the folder is removed. Where nodejs
                                  is left out (a Recommends), the .deb's link node leads nowhere,
                                  and a search of PATH skips it.
  <root>/site-library/ravemanager a copy of the build's ravemanager with the marker file
                                  RAVE-INSTALLER (the build id), for R that RAVE does not start
                                  (Decision 19); `rave update` replaces it as
                                  installer/cli/rave_cli/packages.py does

The links outside <root> (/usr/bin/rave and /usr/lib/R/site-library/ravemanager) and the unit file
of the launcher service are stage deb's. Records BinLinks in state/info.dcf."""

import os
import shutil
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import fail, remove_tree, say, step, write_state  # noqa: E402

ENVIRONMENT = "../ExternBin/conda/envs/rave-rpymat-conda-env/bin"
# <root>/bin/<name> -> target, relative to <root>/bin (Ubuntu's programs by their full path), in the
# order of the macOS postinstall
LINKS = [("rave", "../current/bin/rave"), ("R", "../ExternBin/R/bin/R"), ("Rscript", "../ExternBin/R/bin/Rscript"),
         ("pandoc", "/usr/bin/pandoc"), ("node", "/usr/bin/node"),
         ("conda", "../ExternBin/conda/condabin/conda"),
         *((name, f"{ENVIRONMENT}/{name}") for name in ("python", "python3", "pip", "jupyter", "dcm2niix"))]

build = step()
roots = build.roots
if not (roots.build / "BUILD").is_file():
    fail(f"{roots.build} has no BUILD: info.R did not finish.")
if not (roots.library / "ravemanager" / "DESCRIPTION").is_file():
    fail(f"{roots.library} has no ravemanager: run stage library first.")

# The rave command: the launcher file, and the front in Python that it runs
cli = build.checkout / "installer" / "cli"
bin_folder = roots.build / "bin"
bin_folder.mkdir(parents=True, exist_ok=True)
shutil.copyfile(build.checkout / "installer" / "macos" / "payload" / "bin" / "rave", bin_folder / "rave")
os.chmod(bin_folder / "rave", 0o755)
shutil.copyfile(cli / "rave-script.py", bin_folder / "rave-script.py")
os.chmod(bin_folder / "rave-script.py", 0o644)
front = roots.build / "cli" / "rave_cli"
remove_tree(front)
front.mkdir(parents=True)
modules = sorted((cli / "rave_cli").glob("*.py"))
if not modules:
    fail(f"{cli / 'rave_cli'} has no Python files.")
for module in modules:
    shutil.copyfile(module, front / module.name)
    os.chmod(front / module.name, 0o644)
say(f"Copied installer/macos/payload/bin/rave and installer/cli/rave-script.py to {bin_folder}, "
    f"and installer/cli/rave_cli ({len(modules)} files) to {front}")

# <root>/current
current = roots.current
if os.path.islink(current) or current.exists():
    remove_tree(current)
current.symlink_to(roots.build.name)
say(f"{current} -> {roots.build.name}")

# <root>/bin
if os.path.islink(roots.bin) or (roots.bin.exists() and not roots.bin.is_dir()):
    roots.bin.unlink()
roots.bin.mkdir(parents=True, exist_ok=True)
made = []
for name, target in LINKS:
    link = roots.bin / name
    if os.path.lexists(link):
        remove_tree(link)
    if (roots.bin / target).exists():
        link.symlink_to(target)
        made.append(name)
        say(f"{link} -> {target}")
    else:
        say(f"No {link}: {target} does not exist in this build")
for entry in sorted(roots.bin.iterdir()):
    if entry.name not in made:
        remove_tree(entry)
        say(f"Removed {entry}, which is not one of RAVE's links")

# <root>/site-library/ravemanager, with the installer's marker
copy = roots.site_library / "ravemanager"
roots.site_library.mkdir(parents=True, exist_ok=True)
remove_tree(copy)
shutil.copytree(roots.library / "ravemanager", copy, symlinks=True)
(copy / "RAVE-INSTALLER").write_text(f"{build.id}\n", encoding="utf-8")
say(f"Copied {roots.library / 'ravemanager'} to {copy}, with RAVE-INSTALLER: {build.id}")
write_state(build.dir, "info", BinLinks=",".join(made))
