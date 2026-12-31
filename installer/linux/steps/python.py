# NOTE: OS-specific
"""Stage python of the RAVE .deb build (installer/linux/build.py runs it): RAVE's Python, without
Miniforge or conda. It is python-build-standalone's CPython (PythonFullVersion, of the release
PythonStandaloneRelease: its install_only archive for this processor), unpacked at
<root>/ExternBin/conda/envs/rave-rpymat-conda-env, where macOS keeps its conda environment, so
that the launcher file, the front and rpymat find it as on macOS. <root>/ExternBin/conda is
made from scratch and holds only this environment, the link bin/python and LOCK.

1. Downloads the archive from GitHub and checks its SHA-256 against the pin
   (PythonSHA256-<arch>), unpacks it into the environment's folder, removes
   lib/python3.11/EXTERNALLY-MANAGED when the archive has it, and adds bin/python (a link to
   python3.11) when the archive lacks it.
2. Links <root>/ExternBin/conda/bin/python to ../envs/rave-rpymat-conda-env/bin/python3.11, the
   Python of the launcher file (installer/macos/payload/bin/rave).
3. With the environment's own pip (--no-cache-dir): first the archive's own pip and setuptools
   again, the same versions from PyPI (the archive installed them from files of the machine that
   built it); then the packages of configure_python() under their PyPI names, within
   PythonLimits of pins.dcf (numpy<2.4, scipy<1.16: antspyx's own limits), and launcher 2's
   packages (django, waitress, whitenoise, psutil); then `pip check`. On arm64 antspyx is left
   out, because PyPI has no Linux wheel of it for arm64; the log says so, and stage check skips
   ants.
4. In R, with the build's library: Jupyter's R kernel registered inside the environment, as the
   macOS stage does (rpymat::jupyter_register_R(sys_prefix = TRUE)), with rpymat's variables
   set as RAVE's profile sets them (paths/conda_env); and <root>/ExternBin/conda/LOCK
   (write_python_lock(): pip's records, as there are no conda records), after the check that
   macOS and Windows make too: every package comes from PyPI, and none is proprietary
   (python_lock_problems()).

Records PythonVersion (the full version that bin/python3.11 reports), PythonStandaloneRelease,
PythonSHA256 and PythonLeftOut (antspyx, or none) in state/python.dcf."""

import json
import os
import re
import sys

sys.path.insert(0, os.environ.get("RAVE_BUILD_INSTALLER", ""))

from helpers import (download, fail, folder_size, move, only_folder, output_of, pin, rcall, remove_tree, run,  # noqa: E402
                     say, step, unpack_tar, write_state)

# The packages of configure_python() (R/python.R) under their PyPI names; conda's fftw and
# pkg-config have none, and Ubuntu's libfftw3-dev and pkg-config take their place
PACKAGES = ["numpy", "scipy", "h5py", "mat73", "pandas", "cython", "cmake", "dcm2niix", "notebook", "jupyterlab",
            "matplotlib", "mne", "pynwb", "nibabel", "antspyx"]
# Launcher 2's packages (ravemanager::start_launcher2() checks them)
LAUNCHER = ["django", "waitress", "whitenoise", "psutil"]
# The packages that PyPI has no Linux wheel of, by processor type
NO_WHEEL = {"arm64": ["antspyx"]}

build = step()
minor = pin(build, "PythonVersion")
full = pin(build, "PythonFullVersion")
release = pin(build, "PythonStandaloneRelease")
if not full.startswith(minor + "."):
    fail(f"PythonFullVersion {full} is not a version of Python {minor} (PythonVersion).")
machine = {"amd64": "x86_64", "arm64": "aarch64"}.get(build.arch) or fail(
    f"python-build-standalone has no Linux build for {build.arch} here.")
name = f"cpython-{full}+{release}-{machine}-unknown-linux-gnu-install_only.tar.gz"
sha = download(f"https://github.com/astral-sh/python-build-standalone/releases/download/{release}/{name}",
               build.downloads / name, pin(build, f"PythonSHA256-{build.arch}"))

# 1. The environment, in a conda folder made from scratch
conda, environment = build.roots.conda, build.roots.environment
remove_tree(conda)
work = build.tmp / "python-unpack"
unpack_tar(build.downloads / name, work)
unpacked = only_folder(work)
program = f"python{minor}"
if not (unpacked / "bin" / program).is_file():
    fail(f"{name} has no bin/{program}.")
move(unpacked, environment)
remove_tree(work)
managed = environment / "lib" / program / "EXTERNALLY-MANAGED"
if managed.exists():
    managed.unlink()
    say(f"Removed {managed}: pip installs into this Python")
else:
    say(f"The archive has no lib/{program}/EXTERNALLY-MANAGED")
if not os.path.lexists(environment / "bin" / "python"):
    (environment / "bin" / "python").symlink_to(program)
    say(f"Added {environment / 'bin' / 'python'} -> {program}")
python = environment / "bin" / program
reported = output_of([python, "--version"])
say(f"{python} --version: {reported}")
if reported != f"Python {full}":
    fail(f"{python} reports {reported}, but the pin is {full}.")

# 2. The Python of the launcher file
(conda / "bin").mkdir(parents=True, exist_ok=True)
(conda / "bin" / "python").symlink_to(f"../envs/{environment.name}/bin/{program}")
say(f"{conda / 'bin' / 'python'} -> ../envs/{environment.name}/bin/{program}")

# 3. RAVE's packages from PyPI
limits = {}
for limit in pin(build, "PythonLimits").split(","):
    found = re.match(r"\s*([A-Za-z0-9._-]+)", limit)
    if found:
        limits[found[1].lower()] = limit.strip()
left_out = NO_WHEEL.get(build.arch, [])
for package in left_out:
    say(f"{package} is left out on {build.arch}: PyPI has no Linux wheel of it for this processor, so this build "
        "has no ANTsPy (ants), and stage check skips it.")
wanted = [limits.get(package, package) for package in PACKAGES if package not in left_out] + LAUNCHER
pip = [python, "-I", "-m", "pip"]
install = [*pip, "install", "--no-cache-dir", "--no-input", "--disable-pip-version-check", "--root-user-action=ignore",
           "--no-warn-script-location"]
# The archive's own pip and setuptools were installed from wheels on the machine that built
# it (their direct_url.json names a file:// address). The same versions from PyPI replace them,
# so that LOCK, and the check that every package comes from PyPI, can tell where each came from.
bundled = []
for info in sorted((environment / "lib" / program / "site-packages").glob("*.dist-info")):
    direct = info / "direct_url.json"
    if direct.is_file() and json.loads(direct.read_text(encoding="utf-8")).get("url", "").startswith("file:"):
        name, _, version = info.name[:-len(".dist-info")].partition("-")
        bundled.append(f"{name}=={version}")
if bundled:
    say("== pip install --force-reinstall --no-deps", *bundled, "(from PyPI, in place of the archive's own)")
    status = run([*install, "--force-reinstall", "--no-deps", *bundled])
    if status:
        fail(f"pip install of {', '.join(bundled)} from PyPI failed (exit status {status}).")
say("== pip install", *wanted)
status = run([*install, *wanted])
if status:
    fail(f"pip install failed (exit status {status}).")
say("== pip check")
if run([*pip, "check", "--disable-pip-version-check"]):
    fail("pip check found packages that lack what they need.")

# 4. Jupyter's R kernel and LOCK, in R
code = """
args <- commandArgs(TRUE)
environment <- args[[1]]
conda <- args[[2]]
Sys.setenv(RETICULATE_USE_MANAGED_VENV = "no", R_RPYMAT_CONDA_EXE = file.path(conda, "condabin", "conda"),
           R_RPYMAT_CONDA_PREFIX = file.path(conda, "envs", "rave"))
if (!identical(normalizePath(rpymat::env_path(), mustWork = FALSE), normalizePath(environment))) {
  stop("rpymat's environment is ", rpymat::env_path(), ", not ", environment, call. = FALSE)
}
build_say("== Jupyter's R kernel, inside ", environment)
rpymat::jupyter_register_R(sys_prefix = TRUE)
kernel <- file.path(environment, "share", "jupyter", "kernels", "ir", "kernel.json")
if (!file.exists(kernel)) {
  stop("Jupyter's R kernel is not registered: ", kernel, " is missing.", call. = FALSE)
}
writeLines(paste0("  ", readLines(kernel)))
lock <- write_python_lock(conda, file.path(conda, "LOCK"))
build_say("== LOCK: ", nrow(lock), " Python packages in ", file.path(conda, "LOCK"))
problems <- python_lock_problems(lock)
if (length(problems)) {
  stop("This Python cannot ship:\\n", paste(problems, collapse = "\\n"), call. = FALSE)
}
"""
if rcall(build, code, environment, conda):
    fail("Registering Jupyter's R kernel or writing LOCK failed.")
write_state(build.dir, "python", PythonVersion=full, PythonStandaloneRelease=release, PythonSHA256=sha,
            PythonLeftOut=",".join(left_out) or "none")
say(f"{conda}: {folder_size(conda)}")
