"""Stage r of the RAVE installer build for Windows: roots/r, the R that ships and that
builds the packages.

Downloads CRAN's R for the build's version into cran/. The pinned version (RVersion in
pins.dcf) must have the pinned SHA-256; the installer of another one must have a valid
signature. Then the installer runs without windows, for this account only, into roots/r: R
and its 64-bit files, without translations, shortcuts or registry entries. The one thing it
always leaves, its line in this account's Settings > Apps, is put back as it was, and its
uninstaller goes. Another R on this computer stays as it is.

Records RVersion, RMinor, RInstaller, RSHA256 and RSigner in state/r.dcf."""

import os
import sys
import winreg

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import download, fail, folder_size, output_of, pin, remove_tree, run, say, signer, step, write_state  # noqa: E402

UNINSTALL = r"Software\Microsoft\Windows\CurrentVersion\Uninstall"
HIVES = [(winreg.HKEY_CURRENT_USER, "HKCU"), (winreg.HKEY_LOCAL_MACHINE, "HKLM")]


def read_key(hive, path):
    """The values of a registry key, or None when there is no such key."""
    try:
        with winreg.OpenKey(hive, path, access=winreg.KEY_READ | winreg.KEY_WOW64_64KEY) as key:
            count = winreg.QueryInfoKey(key)[1]
            return [winreg.EnumValue(key, i) for i in range(count)]
    except FileNotFoundError:
        return None


def restore_key(hive, path, values):
    """Makes the key what read_key() gave before: these values, or no key."""
    access = winreg.KEY_ALL_ACCESS | winreg.KEY_WOW64_64KEY
    winreg.DeleteKeyEx(hive, path, access=winreg.KEY_WOW64_64KEY)
    if values is not None:
        with winreg.CreateKeyEx(hive, path, access=access) as key:
            for name, value, kind in values:
                winreg.SetValueEx(key, name, 0, kind, value)


build = step()
version = build.r_version
pinned = pin(build, "RSHA256") if version == pin(build, "RVersion") else None
# CRAN keeps every version in old/, the current one too
name = f"R-{version}-win.exe"
installer = build.dir / "cran" / name
sha = download(f"https://cloud.r-project.org/bin/windows/base/old/{version}/{name}", installer, pinned)
by = signer(installer)
say(f"{name} is signed by: {by or 'nobody'}")
if not pinned and not by:
    fail(f"{name} has no valid signature, and pins.dcf has the SHA-256 of R {pin(build, 'RVersion')} only. "
         "To build for this R, set RVersion and RSHA256 there.")

root = build.roots / "r"
remove_tree(root)
entry = UNINSTALL + rf"\R for Windows {version}_is1"
before = {label: read_key(hive, entry) for hive, label in HIVES}
log = build.logs / "r-setup.log"
say(f"== {name} into {root}; its own log: {log}")
status = run([installer, "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/SP-", "/CURRENTUSER", "/NOICONS", "/TASKS=",
              "/COMPONENTS=main,x64", f"/DIR={root}", f"/LOG={log}"])
for hive, label in HIVES:
    if read_key(hive, entry) != before[label]:
        restore_key(hive, entry, before[label])
        say(f"Put back in the registry: {label}\\{entry}")
rscript = root / "bin" / "x64" / "Rscript.exe"
if status or not rscript.is_file():
    fail(f"The installer of R failed (exit status {status}).")
for left in root.glob("unins*"):
    remove_tree(left)

code = "cat(as.character(getRversion()), R.version$arch, normalizePath(.Library, '/'))"
reported = output_of([rscript, "--vanilla", "-e", code])
say("R reports:", reported)
if not reported.startswith(f"{version} x86_64 "):
    fail(f"{rscript} is not R {version} for x86_64.")
write_state(build.dir, "r", RVersion=version, RMinor=build.r_minor, RInstaller=f"cran/{name}", RSHA256=sha,
            RSigner=by or "none")
say(f"roots/r: {folder_size(root)}")
