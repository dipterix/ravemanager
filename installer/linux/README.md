# RAVE on Ubuntu: notes for developers

RAVE for Ubuntu is a .deb file for Ubuntu 24.04 on amd64 that runs on CRAN's R. Each Linux
account runs launcher 2 as its own systemd user service and opens it in a web browser. There
is no app wrapper. Users follow `INSTALL.md` in this folder; this file is for the people who
build and change RAVE.

Status (2027-01-01): the code that runs RAVE on Linux, the build of the .deb (`build.py`,
`pins.dcf`, `steps/`, `debian/`) and the install test (`install_test.py`) exist. In Docker on
a Mac with Apple silicon, arm64 test builds run every stage and pass the install test, and an
amd64 build under emulation (`docker.py build --platform linux/amd64`) runs every stage,
including the rpyANTs registration of stage check. The amd64 .deb for users is built and
install-tested only by the CI jobs ("CI" below); their first run (2026-12-31) stopped at the
former stage nodejs. pandoc and Node.js now come from Ubuntu ("Decisions").

## Files in this folder

- `INSTALL.md`: the guide for users.
- `build.py`, `helpers.py`, `pins.dcf` and `steps/`: the build of the .deb ("The build").
- `debian/`: the templates of the package's control file and copyright file, and the
  maintainer scripts ("The .deb").
- `install_test.py`: the install test of a .deb ("The install test").
- `docker.py` and `docker/`: the tests, the build and the install test in Docker ("Docker").
- `payload/systemd/rave-launcher.service`: the unit file of the launcher service. The .deb
  installs it as `/usr/lib/systemd/user/rave-launcher.service`.

## Layout of an installation

Linux uses the macOS layout, with `/opt/rave` in place of `/Applications/rave`, so that the
launcher file, the front and rpymat find their files as on macOS.

- `/opt/rave/r4.6`: the build. `bin/rave` is the launcher file
  (`installer/macos/payload/bin/rave`, shared with macOS), next to `bin/rave-script.py`,
  `cli/rave_cli` (the front, `installer/cli`), the R library, `BUILD`, `LOCK` (the R
  packages), `profile.dcf` (the template of the profile) and `share/rave-gists.zip`. `BUILD`
  records the minor version of R in the field RMinor. The postinst adds `UPDATED`, the
  record of changes, which `rave install` and `rave update` rewrite later.
- `/opt/rave/current`: a link to the build. `/usr/bin/rave` and the unit file reach the
  launcher file through it.
- `/opt/rave/bin`: links to RAVE's programs (`rave`, `R`, `Rscript`, `pandoc` and `node`,
  which lead to Ubuntu's programs in `/usr/bin`, and Python's programs), each only when its
  target exists at build time. There are no links `npm` and `npx`. Where nodejs (a
  Recommends) is left out, the link `node` leads nowhere, and a search of PATH skips it.
- `/opt/rave/ExternBin/R`: a link to `/usr/lib/R`, CRAN's R. A later R that RAVE builds
  itself would only change this link. The front runs `ExternBin/R/bin/Rscript`.
- `/opt/rave/ExternBin/conda/envs/rave-rpymat-conda-env`: RAVE's Python ("RAVE's Python"
  below). `/opt/rave/ExternBin/conda/bin/python` links to its `bin/python3.11`, for the
  launcher file. There is no conda program.
- pandoc and Node.js are Ubuntu's packages `pandoc` (a Depends of the .deb) and `nodejs` (a
  Recommends), in `/usr/bin`; the profile's `paths/pandoc` is `/usr/bin`. Ubuntu's nodejs
  brings no npm and npx ("Ubuntu packages").
- `/opt/rave/site-library/ravemanager`: the copy of ravemanager with the marker file
  `RAVE-INSTALLER`, for R that is started without `rave` (RStudio Server, Positron, `R` in a
  terminal). The .deb ships the link `/usr/lib/R/site-library/ravemanager` to it, and
  `rave update` refreshes the copy. The copy is not in `/usr/lib/R/site-library` itself,
  because that folder belongs to root and R's upgrades reset its permissions.
- `/opt/rave/profiles/rave.dcf`: the profile, which the postinst copies from the build's
  `profile.dcf` when it is missing.
- `/opt/rave/data` and `/opt/rave/UserPreferences/shared`: shared by every account and
  writable by every account, as on macOS. `UserPreferences/shared/data` holds the
  pipelines, the snippets and the template brain, which the .deb ships.

The postinst sets the permissions at every installation and upgrade, because dpkg resets the
owner and mode of each file that it replaces:

- `/opt/rave`, `profiles`, `data` (when the postinst makes it), the build, `ExternBin`,
  `site-library` and `UserPreferences` belong to root and the group `sudo` (Ubuntu's
  administrators) and are writable by the group. Their folders have a default ACL (an
  inherited permission) that gives the group write access to what is made in them later, as
  macOS does with the group `admin`. An account in the group `sudo` can then run
  `rave update` without sudo.
- `UserPreferences/shared` and the folders `data/data_dir`, `raw_dir` and `bids_dir` are
  writable by every account, with default ACLs that make what is made in them writable by
  every account too (Linux has no group of every account, as macOS has `staff`). The data
  folders are made only when they are missing; folders that are there keep their owner,
  mode and contents.

Each account's own RAVE files are in fixed folders under the home folder. These folders
ignore the `XDG_*` variables, because a user service does not see variables that a login
shell sets:

- `~/.local/share/RAVE`: launcher 2's data (`launcher2/settings.dcf`), `comments` and
  `profiles`.
- `~/.local/state/RAVE/Logs`: logs, the launcher record `Launcher/launcher.dcf` (Pid, Port
  and URL of the running launcher) and the job folders `Jobs`.

R (`rave_paths()`), the front (`support_folder()`, `logs_folder()`) and launcher 2
(`support_dir()`) must give the same folders.

One more folder of each account is outside the home folder, and only R computes it:
`/tmp/rave-<hash>/rave-runtime` (in `TMPDIR` when it is set; `<hash>` is the first 8
characters of the MD5 of the account's name), the runtime folder that RAVE uses when the
profile's runtime folder cannot be made or written to (`ensure_runtime_dir()`,
`account_temp_dir()`). Each account has its own, because the first account to make a folder
in `/tmp` owns it. Unlike the folders above, it follows `TMPDIR`: when a login shell sets
`TMPDIR`, commands typed there and the launcher service use different fallback folders.

One older folder follows `XDG_CONFIG_HOME`: `profile_root()` (`R/profiles.R`), where
`make_profile()` saves profiles and where a profile name is looked up. It is
`$XDG_CONFIG_HOME/R/ravemanager/profiles`, or `~/.config/R/ravemanager/profiles` when the
variable is not set. A launcher service does not find a profile there that a shell saved
with another `XDG_CONFIG_HOME`.

## The launcher service

`rave-launcher.service` runs `rave launcher --no-browser --exit-on-restart` as the account,
never as root. The parts of the unit file that matter:

- `KillMode=mixed` and `KillSignal=SIGINT`: on stop, systemd sends SIGINT (Ctrl+C) to R
  only. R stops Python, cleans up and exits; systemd then ends what is left. R has no handler
  for SIGTERM, systemd's default, and would end without its cleanup.
- `SuccessExitStatus=75` and `RestartForceExitStatus=75`: Restart in Admin Tools ends R
  with status 75, and systemd starts the whole service again, so a ravemanager that
  `rave update` changed is loaded.
- `Restart=on-failure` with at most 5 starts in 60 seconds: a failed version check of R
  (status 1) ends in the state "failed" instead of a loop.
- `SyslogIdentifier=rave-launcher`: `journalctl --user -u rave-launcher.service -t
  rave-launcher` shows only the program's lines, such as the R version message, without
  systemd's own lines.
- `Environment=RAVE_LAUNCHER_SERVICE=systemd`: tells R to start each session and job
  runner in its own scope (below).

**Sessions in scopes.** systemd stops every process of a service when the service stops,
children included. So that a restart of the launcher does not stop the sessions,
`job_spawn_runner()` (`R/cli-job-runner.R`) passes the runner's command through
`detached_command()` (`R/system-helpers.R`). On Linux, when `RAVE_LAUNCHER_SERVICE` is
`systemd` and `systemd-run` exists, it runs `systemd-run --user --scope --quiet --collect
[--expand-environment=no] -- <command>`; `--expand-environment=no` is added for systemd 254
or newer, because systemd 259 would otherwise replace `$` words in the R code. systemd-run
replaces itself with the command, so the process id and the command line stay the same, and
RAVE's records and `rave session stop` keep working. A scope is not a service: systemd does
not start, restart or watch the session. Sessions still end at shutdown.

**`rave service`** (`installer/cli/rave_cli/service.py`): `enable [--port <number>] [--host
<address>] | disable | restart | status | log`. It refuses to run as root or under sudo, and
says "rave service is for Linux." on macOS and Windows.

- `enable`: runs the R version check; turns on lingering with `loginctl enable-linger
  <account>` when it is off (when this is refused, as on minimal installations without
  polkit, it prints `sudo loginctl enable-linger <account>` and stops); waits up to 10
  seconds for the account's user manager. With `--port` (1024 to 65535) or `--host` (an IP
  address), it writes Port and Host into `settings.dcf`, unless the file already has these
  values as launcher 2 reads them (continuation lines joined): the line of each field is
  replaced where it is, its continuation lines are removed, and a missing field is added at
  the end. Then it runs `daemon-reload`, `reset-failed` and `enable --now`, and `restart`
  when the service was running and a value changed; waits up to 60 seconds for a launcher
  record whose Pid is the service's main process, then up to 30 seconds until the record's
  address accepts a connection, because launcher 2 writes its record just before it opens
  its port; prints the address.
- `restart`: runs the R version check, `daemon-reload` (a new .deb may have changed the
  unit file), `reset-failed` and `restart`; waits for the launcher as `enable` does; prints
  the address.
- `disable`: `disable --now`. Sessions keep running, and lingering stays on.
- `status`: running, enabled, address and lingering; for a failed service also the
  program's last 10 lines from the journal.
- `log`: the program's lines from the journal.

An administrator turns the service on for another account with `sudo loginctl enable-linger
<account>`, then `sudo systemctl --user -M <account>@ enable --now rave-launcher.service`.

## RAVE's Python

Linux has no Miniforge and no conda. RAVE's Python is python-build-standalone, CPython 3.11
built so that it runs from any folder and carries its own OpenSSL and other libraries, in
the folder where macOS keeps its conda environment. Every Python package comes from PyPI:
the packages of `configure_python()` (numpy below 2.4 and scipy below 1.16, as antspyx
requires) and launcher 2's packages (django, waitress, whitenoise, psutil). rpymat loads
this Python unchanged, and rpyANTs runs registrations with it.

Why not conda: Linux keeps one copy of each shared library (file of compiled code) per file
name in a process, and the copy that loads first serves everyone. Every RAVE session loads
R's packages curl and openssl, which load Ubuntu's OpenSSL, before any Python code runs, and
R's plots load Ubuntu's harfbuzz. conda-forge's Python and packages bring newer copies under
the same names. In Docker tests (2026-12-30, CRAN's R 4.6.2 on Ubuntu 24.04), conda's Python
inside such an R session failed: `import ssl` ("version `OPENSSL_3.3.0' not found"), HTTPS
through requests, h5py, and, after a plot, matplotlib and `import ants`.
python-build-standalone with PyPI packages passed every test in both orders, R first and
Python first. macOS does not have this problem, because each program there names every
library by its full path.

What follows from it:

- `rave install pip-<name>` runs the environment's own pip. `rave install py-<name>` (conda)
  stops with "This RAVE installation has no conda. Install Python packages from PyPI with
  rave install pip-<name>." Launcher 2's Configure page offers only PyPI on Linux. For a name
  without a prefix, `rave install` says "Package names start with r- or pip-", without the
  `py-` that macOS and Windows offer. `rave job start --type=install` takes the same names
  (`job_check_install()`, `R/cli-job-types.R`) and stops at a `py-` name with the same
  message, before it makes a job.
- On the Configure page and in New job, a Python package name that starts with the other
  way's prefix (`py-h5py` with pip) goes to the chosen installer under that name, as a
  real name such as `py-spy` must; the answer adds a note that names the package without
  the prefix (`_other_prefix_notes()`, `inst/launcher2/launcher/config_views.py`).
- R's checks for "is this a conda environment" look for the folder `conda-meta`
  (`install_py_packages()`, `add_py_package()`, `configure_python()`,
  `configure_antspynet()`).
- rpymat's functions that create environments or install packages (`configure_conda()`,
  `add_packages()`) and `rpyANTs::install_ants()` need conda and stop on Linux. RAVE calls
  them only when a module is missing, and the .deb ships those modules. Three optional
  features that install extras do not work: the configure_rave module's Python install,
  raveio's `rave_server_install()`, and `configure_antspynet()`.
- Python and its OpenSSL get security fixes only through a new RAVE .deb.

## Ubuntu packages

Every Ubuntu package that RAVE on Linux uses, in one list, for a one-line install script.
Which package ships each program, and which packages bring others, were checked on Ubuntu
24.04 in Docker on 2027-01-01.

**The .deb.** `DEPENDS` of `steps/deb.py` and `debian/control.in` name these packages; apt
installs the Depends, and the Recommends too unless an administrator passes
`--no-install-recommends`.

| Package | Field | What RAVE uses it for |
| --- | --- | --- |
| r-base-core (>= 4.6.0) | Depends | R, from CRAN's repository |
| r-recommended | Depends | R's recommended packages; without them 20 of the 228 R packages fail to load |
| pandoc | Depends | R Markdown reports, for example `rave comment report` |
| procps | Depends | `ps`, `kill` and `pgrep`: session and job status, stopping sessions, `rave install` and `rave update` (without them RAVE shows every session as stopped, and `rave install` and `rave update` refuse to run) |
| openssl | Depends | `rave remote` and launcher 2 encrypt saved server tokens with `openssl enc` (`R/cli-remote.R`, `inst/launcher2/launcher/tokens.py`) |
| ca-certificates | Depends | the certificates for HTTPS: `rave remote` (curl), launcher 2's saved servers (Python), the downloads of `rave install` and `rave update` |
| systemd | Depends | `rave service` (systemctl, loginctl, journalctl), job scopes (systemd-run), keep-awake (systemd-inhibit), the launcher's time zone (timedatectl, through R's `Sys.timezone()`) |
| curl | Depends | `rave remote` |
| acl | Depends | the postinst gives the group sudo write access (setfacl) |
| dbus-user-session | Depends | the maintainer scripts reach each account's launcher |
| the libraries of the compiled R packages | Depends | `dpkg-shlibdeps` finds them at build time |
| nodejs | Recommends | the rave-agents MCP servers and threeBrain's viewer hub (Node.js 18 or newer) |
| r-base-dev | Recommends | compilers, for R packages that `rave update` builds from source |
| libfftw3-dev, pkg-config | Recommends | compiling ravetools |
| lsof | Recommends | finding the program that holds a port |
| xdg-utils | Recommends | opening folders and the browser on a desktop; also comes with r-base-core |
| iproute2 | Recommends | `ip`: this computer's addresses in `rave info` |

The libraries that `dpkg-shlibdeps` found, the same in the arm64 test build and in an amd64
build under emulation (2027-01-01):
libblas3 or libblas.so.3, libc6, libcurl4t64, libfftw3-double3, libfontconfig1, libfreetype6,
libfribidi0, libgcc-s1, libgfortran5, libglpk40, libgomp1, libharfbuzz0b, libicu74, liblapack3
or liblapack.so.3, libpng16-16t64, libssl3t64, libstdc++6, libuv1t64, libxml2, libzmq5,
libzstd1 and zlib1g. RAVE's Python is not in that scan, because stage deb gives
`dpkg-shlibdeps` only the R packages. A readelf scan of the Python (368 compiled files on
arm64, without antspyx; 471 on amd64, with antspyx) found only libc6, libcrypt1, libgcc-s1,
libstdc++6 and zlib1g, which every Ubuntu installation has.

procps and iproute2 are part of ubuntu-minimal, the base package set of every Ubuntu
installation, so on a normal installation they install nothing new; they matter in minimal
containers (Docker's `ubuntu:24.04` image lacks iproute2). nodejs and pandoc come from Ubuntu's
universe section, which standard installations turn on (INSTALL.md).

Not listed, on purpose:

- npm (decision of 2027-01-01). Ubuntu's nodejs brings no npm and npx, so three uses need an
  administrator to run `sudo apt install npm` first: `rave run npx`, the rave-agents plugin's
  route `npx skills add rave-ieeg/agents`, and the fallback of ravepipeline's
  `install_vscode_extension()` that builds the VS Code extension with npm. That fallback also
  needs Node.js 20 or newer (vsce 3.9.2), so it fails with Ubuntu's Node.js 18 even with npm.
- polkitd. Without it, an ordinary account cannot turn on lingering itself, and
  `rave service enable` prints the administrator's command. With it, polkit would also decide
  the permission requests of other services on that computer.
- less: the pager of `rave service log`; optional; part of ubuntu-minimal.
- zip and unzip: they come with r-base-core. RAVE's packages run zip only through R's
  `utils::zip()`, for example threeBrain's `save_brain(as_zip = TRUE)`.
- Packages of every Ubuntu installation (Essential packages, or part of ubuntu-minimal) that
  RAVE uses: bash, dash, coreutils, grep, sed, findutils, debianutils (`which`), libc-bin
  (`getent`), base-files (`/etc/os-release`), base-passwd (the group sudo), dpkg (pak lists
  the installed packages with `dpkg-query`), libcrypt1 (RAVE's Python), tzdata (time zones for
  R, which does not depend on it; Docker's `ubuntu:24.04` image lacks it), apt, and sudo (only
  for the `[I/s/c]` question of `rave install` and `rave update`).

**Before the .deb.** INSTALL.md's steps need ca-certificates and curl (to download CRAN's key
in "1. Add CRAN's R repository"), gpg (only for the optional check of the key there), and
software-properties-common (its `add-apt-repository`, only in "3. Install RAVE", to turn on
Ubuntu's universe section when it is off). Docker's `ubuntu:24.04` image has none of the
four.

**Only when R packages must compile.** `rave install` and `rave update` offer these when pak
reports them missing ("Ubuntu packages that R packages need"); installing them ahead avoids
that question. pak's list for RAVE's packages (2026-12-30): cmake, make, libuv1-dev,
libicu-dev, libcurl4-openssl-dev, libssl-dev, python3, libzmq3-dev, libpng-dev, libxml2-dev,
libglpk-dev, pandoc, git, libfftw3-dev, pkg-config, libx11-dev, xz-utils, libfontconfig1-dev,
libfreetype6-dev, libfribidi-dev, libharfbuzz-dev and zlib1g-dev. r-base-dev brings make and
the compilers.

## Ubuntu packages that R packages need

pak keeps a table of the Ubuntu packages that each R package needs. On Linux, `rave install
r-<name>` and `rave update` ask R for the missing ones before pak installs anything:
`ravemanager:::cli_system_requirements()` prints a JSON line (missing, command, by_package,
rust, note), built by `pak_system_requirements()` from `pak::pkg_sysreqs()` minus
`pak::sysreqs_list_system_packages()`. In a terminal the front asks `[I/s/c]`: "I" runs
`sudo apt-get install -y <packages>`, "s" prints the command and stops, "c" continues. A job
without a terminal (launcher 2's Configure page) only prints the list and the command. R
used directly (`ravemanager::install()`, `update_rave()`) prints the list and never runs
sudo. "Ubuntu packages" lists what pak names for RAVE's packages.

pak itself never runs sudo: on Linux, ravemanager sets `pkg.sysreqs = FALSE`, because pak's
sudo cannot ask for a password and pak would also run the Rust installer as root. It also
sets `pkg.include_linkingto = TRUE`, because pak otherwise stops when P3M sends a source
package where pak planned a ready-made one. R's own `install.packages()` gets ready-made
packages from P3M only with P3M's user agent (`p3m_user_agent()`), which ravemanager sets on
Linux.

## R from CRAN

The .deb depends on `r-base-core (>= 4.6.0)` (the build's minor version of R) with no upper
limit, so `apt upgrade` moves the computer to each new minor version of R. A RAVE build works
only with the minor version of R that it was built for (compiled R packages can fail to load
in another). Before every command that uses R, the front compares R's minor version with
RMinor in `BUILD` (`Installation.check()`); on Linux the message is `RAVE build <BuildId>
needs R 4.6, but this computer has R 4.7. Install the RAVE .deb built for R 4.7.`
`get_mirror()` reads the Ubuntu codename from `/etc/os-release`, so pak gets P3M's ready-made
packages on every Ubuntu release that P3M serves (22.04, 24.04 and 26.04 today).

## The build

`installer/linux/build.py` makes the .deb in stages, as root on Ubuntu 24.04 (in a container:
`docker.py build`, or the CI job `linux-build`), with Ubuntu's `python3`. It makes the files
of RAVE at their final paths under `/opt/rave`, in the layout above, because the .deb ships
them from there. The build folder holds only logs, facts, downloads and caches.

```
python3 installer/linux/build.py [--r-minor <x.y>] [--build-id <id>] [--build-dir <folder>]
                                 [--stages <list>]
```

- `--r-minor`: the minor version of R that the build is for, such as 4.6. Default: the minor
  version of RVersion in `pins.dcf`.
- `--build-id`: the build id, which is the .deb's version: YYYY.MM.N, or 0000.0.N for a
  test build. Default: this month's YYYY.MM.0.
- `--build-dir`: the build folder, which must be outside the checkout and outside
  `/opt/rave`. Default: `<temporary folder>/rave-installer/<build id>`.
- `--stages`: the stages to run, comma separated; they run in their own order. Default:
  every stage. A later run can start at any stage, because the facts of the earlier stages
  stay in the build folder and the files stay in `/opt/rave`.

The options are checked before anything is written or downloaded. Each stage runs
`steps/<stage>.R` and then `steps/<stage>.py` (one of them is enough) as separate programs in
a clean environment: `PATH=/usr/sbin:/usr/bin:/sbin:/bin`, a home folder in the build
folder, no user or site R library, pak's system requirements off, git's `safe.directory`
open for the checkout (which another account owns in a container), and the proxy variables,
`TZ`, `RAVE_PIPELINES_COMMIT` and `RAVE_GISTS_COMMIT` when they are set. A stage writes its
output to `logs/<stage>.log` and its facts to `state/<stage>.dcf`. When a stage fails, the
build stops and prints the end of its log.

| Stage | What it makes |
| --- | --- |
| r | CRAN's repository, in the form of INSTALL.md (the key is checked against CranKeyFingerprint), and the Ubuntu packages of `steps/ubuntu-packages.txt`, through `prepare_ubuntu()` of `helpers.py`; stops before it installs R unless CRAN offers R `<r-minor>`. The link `ExternBin/R` to `/usr/lib/R`. Ubuntu's `pandoc --version` and `node --version` must report PandocVersion and NodeVersion of `pins.dcf`. Facts: RVersion, RMinor, RPackage, Arch, UbuntuVersion, UbuntuCodename, PandocVersion, NodeVersion |
| library | the step of every installer (`installer/common/steps/library.R`): pak in the build folder's `tools-lib`, then the R library at `/opt/rave/r<x.y>/library`, which keeps what an earlier run left. Packages come from rave-ieeg.r-universe.dev and from P3M's ready-made packages for the Ubuntu release; pak compiles what has no ready-made package. ravemanager is built from this checkout. Then `LOCK` |
| assets | the step of every installer: `/opt/rave/UserPreferences/shared/data` from scratch (rave-pipelines and rave-gists at one commit, the template brain of Templates, shidashi's template) and `r<x.y>/share/rave-gists.zip` |
| python | RAVE's Python: python-build-standalone from GitHub (SHA-256 checked), the PyPI packages within PythonLimits (antspyx is left out on arm64, where PyPI has no wheel of it), `pip check`, Jupyter's R kernel, and `ExternBin/conda/LOCK` |
| info | `BUILD`, `profile.dcf` (with `paths/pandoc` `/usr/bin`), `bin/rave`, `bin/rave-script.py`, `cli/rave_cli`, the link `current`, the links in `/opt/rave/bin`, and `site-library/ravemanager` |
| check | uses RAVE at `/opt/rave` as an account would, through `/opt/rave/bin/rave` (offline where it can): `rave --version`, `rave info`, `rave configure python`, `rave launcher`, a RAVE session with R and Python in both orders, every module of `validate_python()`, on amd64 SyN and Affine registrations through rpyANTs, and no change to the programs. It removes what it added below `/opt/rave`. Logs: `logs/check-*.log` |
| deb | the .deb in `out/` ("The .deb"); only when stage check passed and no other stage ran since |

The build folder holds `logs/`, `state/`, `downloads/` (each download is used again when it
is there), `cache/` (pak's package cache), `tools-lib/` (pak), `out/`, `tmp/` and `home/`.

For tests, `RAVE_BUILD_ROOT` replaces `/opt/rave`, `RAVE_BUILD_RSCRIPT` the build's Rscript,
`RAVE_BUILD_STEPS` the folder `steps/`, and `RAVE_BUILD_PINS` the file `pins.dcf`.

### pins.dcf

The versions and SHA-256 values of what the build downloads, and what it checks:

- RVersion: CRAN's R when the pins were written, for the record and as the default of
  `--r-minor`. CRAN's repository decides the R that the build gets.
- PythonVersion, PythonFullVersion, PythonStandaloneRelease and PythonSHA256-amd64 and
  -arm64: the archive of python-build-standalone. PythonLimits: the limits of pip (numpy<2.4,
  scipy<1.16).
- PandocVersion and NodeVersion: the versions of Ubuntu's pandoc and Node.js, which stage r
  checks; the build downloads neither. When Ubuntu updates one of them, stage r stops until
  someone has checked that RAVE works with the new version and changed the pin.
- CranKeyFingerprint: the fingerprint of CRAN's key for Ubuntu, which stage r, the build
  image (`docker.py build`) and the CI job `linux-install-test` check the key against.
  `docker/Dockerfile` and `docker/Dockerfile.install` hold the same value as a default.
- PipelinesRepo, GistsRepo and Templates: what stage assets ships.

## The .deb

Stage deb makes `out/RAVE-<BuildId>-R<x.y>-ubuntu<VERSION_ID>-<arch>.deb`, for example
`RAVE-2026.12.0-R4.6-ubuntu24.04-amd64.deb`, with `dpkg-deb --build --root-owner-group
-Zzstd`, or with `-Zxz` when that file is 2 GiB or larger, because a GitHub release takes
only files under 2 GiB (the stage fails when the file is still that large with xz). It does
not use debhelper, whose compat level 14 would enable and restart user units for every
account. It records Deb, DebSHA256 and DebBytes in `state/deb.dcf`.

The package `rave` has the build id as its version, and it holds:

- From `/opt/rave` as the stages made it (hard links where the file system allows): the
  build without `UPDATED`, `current`, `ExternBin`, `bin`, `site-library` and
  `UserPreferences/shared/data`.
- `/usr/bin/rave` (a link to `/opt/rave/current/bin/rave`), the unit file in
  `/usr/lib/systemd/user`, the link `/usr/lib/R/site-library/ravemanager`, and
  `/usr/share/doc/rave/copyright` (from `debian/copyright.in`): the licenses of RAVE and of
  its parts.
- Not what the postinst makes: the profile, the data folders,
  `UserPreferences/shared/users` and `UPDATED`.

Its control file (`debian/control.in`): Depends `r-base-core (>= <x.y>.0)`, the packages of
`DEPENDS` in `steps/deb.py`, and the libraries that `dpkg-shlibdeps` finds for the compiled R
packages; the Recommends; Conflicts r-cran-ravemanager; the Maintainer of the build's
ravemanager. "Ubuntu packages" lists each package and why RAVE needs it.

**The maintainer scripts** (`debian/preinst`, `prerm`, `postinst` and `postrm`): stage deb
puts `debian/common.sh` in place of the line `# @COMMON@` of each, so that each script stands
alone. dpkg runs them as root with `/bin/sh` (dash). They never ask questions, and they
append what they do to `/var/log/rave-install.log`, one line each:
`<YYYY-MM-DD HH:MM:SS> rave <script> <action>: <text>`. What the administrator must see
starts with "RAVE:", and apt shows it.

- `preinst` (install and upgrade): stops the launcher service of each account whose systemd
  user manager runs it (`systemctl --user -M <account>@ stop`) and writes the account into
  `/run/rave-launchers`. It does not look for running sessions and jobs ("Upgrades, removal
  and running RAVEs").
- `prerm` (remove): stops and disables the launcher service of
  every account that runs or enabled it, through the account's user manager when that runs,
  otherwise by removing the account's link in
  `~/.config/systemd/user/default.target.wants`. It finds the accounts of the second kind
  with `getent passwd`, which often does not list the accounts of a directory service (LDAP
  or SSSD); INSTALL.md asks those accounts to run `rave service disable` before a removal.
  Last, it removes `/run/rave-launchers`
  when that file is there, and logs `removed /run/rave-launchers: no later installation
  starts the launchers it lists`. The file is there only when the postinst of an earlier
  installation did not get as far as starting the launchers that its preinst stopped, for
  example after a failed configure; without this step, the postinst of a later
  installation would start the launchers that this removal turned off. On upgrade the
  prerm does nothing.
- An account whose user manager root cannot reach: `systemctl --user -M <account>@
  is-active` prints nothing (systemd says "Transport endpoint is not connected", for example
  when that manager started before dbus-user-session was installed and so has no message
  bus). The preinst and the prerm then log `could not reach the user manager of <account>`.
  The preinst leaves that account's launcher running; the prerm cannot stop it either, and
  removes the account's link in `~/.config/systemd/user/default.target.wants` when there is
  one, so that the launcher does not start again at the next boot. The account itself still
  reaches its manager (through `systemd/private` in its runtime folder), so after an
  installation it can restart its launcher with `rave service restart` (not tried with a
  real installation).
- `postinst` (configure): checks that `current` leads to a build with `BUILD`; sets the
  permissions ("Layout of an installation"); copies the profile when it is missing, or adds
  the fields that it lacks (`merge_profile_fields()`); writes the build's `UPDATED`
  (`write_updated_record()`: who root, change `RAVE installer <BuildId>`); removes the other
  builds `r<a.b>` that hold `BUILD` or `UPDATED`; makes every running user manager read the
  unit files again; starts the remembered launchers. Only what RAVE cannot start without
  fails the configure (the build, `/opt/rave` and `profiles`, and the profile when there is
  none); any other step that goes wrong is logged, and the configure goes on.
- `postrm` (purge): removes, with all that is in them, the entries that RAVE adds directly
  under `/opt/rave` (`added_by_rave()`): every build `r<digits>.<digits>` (also one of
  another R minor that an upgrade left), `current`, `bin`, `ExternBin`, `site-library` and
  `profiles` (with the profiles that administrators added). A link is removed, not
  followed. What RAVE writes later is inside these entries or inside `data/` and
  `UserPreferences/`, with one exception: a profile written by hand whose
  `paths/share_root` is `/opt/rave` and that has no `paths/library` makes RAVE use
  `/opt/rave/Library` (`profile_env()`), which purge keeps as an entry that RAVE did not
  add. It keeps `data/` and `UserPreferences/` (log line `kept
  /opt/rave/data`), and every other entry, hidden ones included, such as a folder that an
  administrator made there: for each of these it prints `RAVE: kept /opt/rave/<name>, which
  RAVE did not add`. Then it removes `/run/rave-launchers`. When `data/` or
  `UserPreferences/` is there, it prints a message that names the ones there; with both:
  "RAVE: kept /opt/rave/data and /opt/rave/UserPreferences, the subjects and shared
  settings of RAVE. When nobody needs them any more: sudo rm -rf /opt/rave". When it kept
  other entries too, the command at the end names these folders instead of `/opt/rave`
  (`sudo rm -rf /opt/rave/data /opt/rave/UserPreferences`). When neither is there, it
  removes `/opt/rave` if nothing is left in it. Every other action only logs.

## Upgrades, removal and running RAVEs

- dpkg owns every file that the .deb ships: the R library, and the pipelines, snippets and
  template brain in `UserPreferences/shared/data`. `rave update` changes them in place, so
  an upgrade puts back the .deb's version of each file that `rave update` changed, and files
  that `rave update` added stay beside them. Normally the new .deb is the newer build, so
  nothing older returns. `apt remove` removes the shipped files, also those in
  `UserPreferences/shared/data`.
- Before an upgrade or removal, the maintainer scripts stop the launchers ("The .deb"). The
  postinst starts the stopped launchers again. The scripts do not look for running sessions
  and jobs: on Linux the administrators close them first (INSTALL.md), and a session that
  runs through an upgrade can fail until it starts again ("Limits").
- `apt purge` removes what RAVE added under `/opt/rave`, except `data/` and
  `UserPreferences/`, and keeps every entry there that RAVE did not add ("The .deb").
- Maintainer scripts never ask questions and append their messages to
  `/var/log/rave-install.log`, because App Center does not show them.
- `rave install` and `rave update` look for running RAVEs of the build with `pgrep`, which
  comes with Ubuntu's package procps. When pgrep is missing or fails, they stop with a
  message that names procps; only `--ignore-running` without `--stop-running` warns and goes
  on.

## The install test

```
sudo python3 installer/linux/install_test.py --deb <file.deb> --account <name>
    [--other-account <name>] [--skip <step>,...]
```

It installs the .deb for real, as root, on an Ubuntu 24.04 with systemd that has CRAN's R
repository (step 1 of INSTALL.md), and uses only Python's standard library. `--account` is
an administrator; the test adds it to the group `sudo` when it is not there. The optional
`--other-account` is an ordinary account, outside the group `sudo`, that runs its own
launcher too; only with it does the test check Decision 12 and that an ordinary account
cannot write in the build's library (Decision 10). `docker.py install-test` and the CI job
`linux-install-test` pass `--other-account ordinary`. The accounts run their commands through
`runuser`, with a clean environment, in their home folders, with
`XDG_RUNTIME_DIR=/run/user/<uid>`, as after a login.

| Step | What it checks |
| --- | --- |
| install | as INSTALL.md says: the .deb is copied into `~/Downloads` of `--account` (the folder is made when missing; folder and copy belong to the account; the home folder keeps its mode), and root runs `apt install -y ./<file>` in that folder. apt's whole output goes into the test's output, followed by a line that says whether apt printed its note that the download "is performed unsandboxed as root" (apt prints that note only to a terminal, and the test reads apt's output through a pipe). Then: the .deb's Depends and Recommends name the packages of "Ubuntu packages"; dpkg has the .deb's version installed; curl, dbus-user-session and pandoc (Depends) and nodejs (a Recommends) are installed; CRAN's R, `/usr/bin/rave`, the profile, the data folders, `UPDATED`, the default ACL of the library; nothing of RAVE runs; the access of Decisions 10 and 12. Before apt runs, it prints whether these four packages are installed; when dbus-user-session is not, no user manager of the accounts may run, because such a manager would have no message bus |
| load | as the account, in one R that `rave run Rscript` starts (so that the profile applies), `loadNamespace()` of every package of `/opt/rave/r<x.y>/library`, as stage check loads them: every package loads, and every namespace that this R loaded comes from that library or is one of R's own base and recommended packages |
| version | `rave --version` names the .deb's build and Ubuntu's Node.js; `rave run node --version` prints the NodeVersion of `BUILD`; a program that `rave run` starts gets `RSTUDIO_PANDOC=/usr/bin`; plain `Rscript` of the account, without `rave` and without a change of `.libPaths()`, finds ravemanager at `/usr/lib/R/site-library/ravemanager` with its `RAVE-INSTALLER` (Decision 19) |
| service | for each account: lingering (root turns it on), then `rave service enable` as the account; the address that it prints answers |
| session | a real session (`rave job start --type=rave_session`, `rave job wait`) whose address answers. Then a second session, which the account's launcher starts inside its service, as the page's New session does: a POST of `apps/start/` from this computer (the launcher's owner, no password) with the profile `/opt/rave/profiles/rave.dcf` when `rave profile list` names it. It answers, and its R runs in a scope of its own under the account's user manager, outside `rave-launcher.service` (Expected results 6 and 17) |
| running | `apt-get install --reinstall` goes ahead while both sessions run, because the .deb does not look for running sessions; rave stays installed at its version, each launcher runs again as a new process and answers, and both sessions still answer. apt runs with `NEEDRESTART_SUSPEND=1` in every step, so that Ubuntu's needrestart restarts no service |
| restart | `rave service restart`: a new launcher process that answers; both sessions still answer, and the R of the launcher's session still runs, outside `rave-launcher.service` |
| stop | `rave job stop` ends both sessions |
| upgrade | `apt-get install --reinstall` while the launchers run: each is stopped and started again (a new process) and answers; the lines that this reinstall added to `/var/log/rave-install.log` say so |
| python | `rave install pip-tomli-w` puts tomli_w into RAVE's Python; `rave install py-tomli-w` stops with the message of "RAVE's Python" |
| sysreqs | with libxml2-dev removed: `rave install r-xml2` in a terminal (`script`) with the answer `s` prints the `sudo apt-get` command and stops; without a terminal it prints the list and installs xml2 |
| remove | `apt-get remove`: the launchers stopped and disabled, the programs gone, the accounts' files kept |
| purge | `apt-get purge`: `/opt/rave` holds only `data/` and `UserPreferences/`, and apt shows where they are |
| log | `/var/log/rave-install.log` has the lines of all four maintainer scripts |

Each step prints PASS and FAIL lines with the reason; after a failure the test goes on where
the later steps can still run. The exit status is 0 when every check passed, 1 when a check
failed, and 2 for wrong options. `--skip` leaves steps out, for example `load,python,sysreqs`
for a stand-in package without R packages. It runs in Docker (`docker.py install-test`, arm64
on a Mac) and on GitHub Actions (`linux-install-test`, amd64).

## Docker

`installer/linux/docker.py` runs the Linux tests, the build and the install test in Docker
containers of Ubuntu 24.04, with any Python 3.9 or newer, while Docker runs. Every image,
container and volume that it makes has a name that starts with `rave-linux`, and it mounts
this checkout read-only at `/ravemanager`.

| Subcommand | Image (from `docker/`) | Container | Volumes |
| --- | --- | --- | --- |
| `image`, `test` | `rave-linux-test:<arch>` (`Dockerfile`) | `rave-linux-test-<arch>`, removed at the end | none |
| `build` | `rave-linux-build:<arch>` (`Dockerfile.build`) | `rave-linux-build-<arch>`, removed at the end | `rave-linux-build-opt-<arch>` at `/opt/rave`, `rave-linux-build-dir-<arch>` at `/rave-build`; they stay |
| `install-test` | `rave-linux-install:<arch>` (`Dockerfile.install`) | `rave-linux-install-<arch>`, removed at the end | none |

- `image` builds the test image: Ubuntu 24.04 with systemd, CRAN's R, the R packages of the
  tests (`docker/packages.R`), Ubuntu's pandoc (rmarkdown writes HTML with it, as the test of
  `rave comment report` needs) and python-build-standalone with RAVE's PyPI packages.
- `test [<part> ...]` runs `installer/tests/starter.R` (parts `common`, `cli`, `launcher` and
  `linux` by default) in a new container of the test image, as the account `tester`, with
  systemd and the account's user manager running.
- `build [--stages <list>] [--build-id <id>] [--out <folder>]` builds the build image (CRAN's
  R and the packages of `steps/ubuntu-packages.txt`, installed with `prepare_ubuntu()`, so
  that stage r installs only updates) and runs `build.py` in it as root, with the build
  folder `/rave-build/<build id>`. `/opt/rave` and the build folder are volumes, because a
  folder of the Mac mounted into the container keeps neither Linux owners nor access lists;
  they stay, so that a later run can go on from any stage. The .deb files are copied to
  `--out` (default: `<temporary folder>/rave-linux-build/<build id>`).
- `install-test [--deb <file>]` builds the install image (systemd, polkitd, sudo, python3,
  procps, gpg and CRAN's repository, but no R; the account `tester` in the group `sudo` and
  the account `ordinary` outside it), starts a container of it with systemd, copies the .deb
  in, and runs `install_test.py --deb <the .deb> --account tester --other-account ordinary`
  as root. Default `--deb`: the newest .deb that `build` copied to its default folder. The
  image has no acl, lsof or xdg-utils on purpose, and its last layer removes curl (which the
  CRAN step used) and dbus-user-session (the message bus of each account) again: the .deb's
  Depends and Recommends must bring them. Nothing turns lingering on before the test, so no
  user manager of the accounts runs before the .deb brings dbus-user-session back.

`--platform linux/arm64` or `linux/amd64` chooses the processor type. The default is the
processor type of the computer that runs Docker; for `build` it is `linux/arm64`.

- Use arm64 on an Apple-silicon Mac: systemd does not start in an amd64 container that runs
  under Rosetta, so `install-test` refuses `linux/amd64` where Docker runs on another
  processor type.
- `test` starts systemd only with `linux/arm64`. With `linux/amd64` it skips the part `linux`
  and says so, on every computer, also where Docker runs on amd64 (where `linux/amd64` is the
  default).
- antspyx has no Linux arm64 package, so the ANTs checks and the registrations run only on
  amd64: on GitHub Actions, and in `build --platform linux/amd64`, which also runs on an
  Apple-silicon Mac under emulation (on 2027-01-01, 2 minutes for the build image and 11
  for build.py with new volumes).
- `installer/tests/linux/test-service.R` (part `linux`) needs a running user manager. It
  enables the service, checks that a session survives `rave service restart` and `disable`,
  and checks the "failed" state after a wrong R version.
- `installer/tests/common/test-linux-helpers.R` (part `common`, on macOS and Linux; it skips
  on Windows) runs functions of `helpers.py` offline, through `linux-helpers/call.py`:
  `r_minor_of()`; `openpgp_fingerprint()` with a copy of CRAN's key; `apt_candidate()` and
  `cran_r_candidate()` with recorded outputs of `apt-cache policy r-base-core`, with and
  without CRAN's repository; the pin check of `download()`, which takes the file from a
  stand-in for `fetch()`; and `fetch()`, which asks a stand-in for urllib's opener. Nothing
  is downloaded.
- GitHub Actions runs the same parts in the `linux` job of
  `.github/workflows/installer-tests.yaml`.

## CI

[installer.yaml](../../.github/workflows/installer.yaml) builds the three installers in one
run, which is started by hand (Actions > installer > Run workflow) with the inputs r_version,
build_id, use_cache and publish; "CI" in the [macOS README](../macos/README.md) describes
them. The names of the Linux jobs start with `linux-`. They need nothing of the macOS and
Windows jobs, so a failure there does not hold back the .deb. The .deb is not signed, with
publish or without: apt does not check a signature of a .deb file that it installs from a
folder.

| Job | What it does |
| --- | --- |
| linux-build | on `ubuntu-24.04` (`ubuntu-latest` is a newer Ubuntu), in a container of `ubuntu:24.04` as root: installs python3, git, zstd and ca-certificates, then runs `build.py --r-minor <x.y of r_version> --build-id <build_id> --build-dir /rave-installer` with every stage. Artifacts: `linux-build-logs` (also when the build fails), `linux-deb` (the .deb and its `.sha256`) and `linux-facts` (`BUILD`, `LOCK` and `state/*.dcf`) |
| linux-unit-tests | the job `linux` of installer-tests.yaml (parts common, cli, launcher and linux) |
| linux-install-test | on a fresh `ubuntu-24.04` runner, which has no R: CRAN's repository with the commands of INSTALL.md, and a check of the key against CranKeyFingerprint; then `sudo useradd -m ordinary` (an ordinary account, outside the group `sudo`) and `sudo python3 installer/linux/install_test.py --deb <the .deb> --account runner --other-account ordinary`, and the end of `/var/log/rave-install.log` |
| linux-purge-cache | removes the older build caches of this R version once linux-build saved a new one |
| linux-release | with input publish, when linux-build and every Linux test passed: the draft release `linux-installer-<BuildId>`, titled `RAVE installer <BuildId> for Ubuntu 24.04 (R 4.6, amd64)`, with the .deb, its `.sha256` and `<the .deb's name without .deb>-LOCK.dcf` |

There is no Linux job like `macos-remove-next`, because the Linux build makes no build B+1:
the install test checks an upgrade by installing the same .deb again (step upgrade).

- R: CRAN's Ubuntu repository gives its newest R, so the input r_version decides only the
  minor version (stage r stops when CRAN's minor version differs). `BUILD` records the R that
  the build got.
- Paths: the steps that use an action (checkout, cache, artifacts) run inside the container
  too, so linux-build uses fixed paths of the container (`/rave-installer`, `/opt/rave`,
  `/rave-artifacts`), not `runner.temp`. git is installed before the checkout, so that the
  checkout is a git repository whose commit stage library records.

**The build cache**, as on macOS: key `linux-installer-<R version>-<run id>`, restore key
`linux-installer-<R version>-`. A run restores the newest entry of its R version (unless
use_cache is unchecked) and, when the build passes, saves a new one; linux-purge-cache then
removes the older entries of that R version on the same branch. It holds:

- the downloads of Python and the template brains (`/rave-installer/downloads`);
- pak (`/rave-installer/tools-lib`) and the R library (`/opt/rave/r<x.y>/library`), which
  stage library updates.

Not RAVE's Python, which stage python makes from scratch, and not apt's downloads or pak's
package cache. zstd is installed before the restore, because a restore finds only entries
that were compressed the same way, and the save comes after stage r has installed zstd.

## Limits

- Sessions end at shutdown, and the launcher stops sessions older than SessionMaxDays
  (default 2 days).
- Ubuntu Desktop's systemd-oomd may stop a session when memory runs out.
- A lingering service starts at boot. For a home folder that is mounted only at login
  (encrypted or network home folders), the service starts before the folder is there (not
  tested).
- Keep-awake (`RAVE_KEEP_AWAKE=1`) uses `systemd-inhibit`, which Ubuntu allows only in a
  login session, not for the service or its sessions.
- HTTPS is off on Linux (`https_supported()` is false), as on Windows. Remote access is
  plain HTTP with `--host 0.0.0.0`; each session has its own port.
- Only amd64: antspyx has no Linux arm64 package, so arm64 builds are for tests.
- The .deb does not look for running sessions. A session that runs through an upgrade or
  removal can fail, for example with "lazy-load database is corrupt", until it starts again.

## Decisions (2026-12-30)

- A .deb file attached to the GitHub Release, not an apt repository; a PPA may follow.
- The `rave` command is the Python front (`installer/cli`), shared with macOS and Windows.
- One launcher per account, as a systemd user service; sessions in scopes.
- CRAN's R, with no upper limit on `r-base-core`, and the version check in the front.
- RAVE's Python is python-build-standalone with PyPI packages; no conda.
- R packages come from P3M and r-universe through pak, not from r2u.
- The session limit (`SessionLimit`, `SessionLimitAction`) and keep-awake off by default
  apply to every system; `installer/macos/README.md` describes them.

## Decisions (2027-01-01)

- pandoc and Node.js come from Ubuntu's packages pandoc (a Depends) and nodejs (a
  Recommends), without npm, because their versions suffice for RAVE; the build lost its
  stages pandoc and nodejs.
- The .deb does not look for running sessions, and never refuses an upgrade or removal:
  closing sessions first is the duty of the administrators on Linux.
- The .deb also depends on r-recommended, procps, openssl, ca-certificates and systemd, and
  recommends iproute2 ("Ubuntu packages").
