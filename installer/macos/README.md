# RAVE macOS installer

Status (2026-12-14): phase 1 works in CI; phase 2 is written and tested offline, but not
yet built into a pkg.

- Phase 1, R and a prebuilt RAVE: every part is written with offline tests (ravemanager's
  profile support, the build helpers, the build script and its stages, the `rave` command,
  the install scripts, the uninstaller and the app). Build 2026.12.0 for R 4.6.2, made on a
  Mac, passed every check of stage `check`, and its unsigned pkg was 1.21 GiB (see "Size").
  In CI, run 49161971127 signed and notarized a pkg, but three install tests failed (a
  `.gitignore` line had kept the build component's scripts out of git; fixed, and stage
  `pkg` now stops when a component's script is missing). Run 49227240096 (commit 5140c9c)
  then passed the build, the unit tests and the four install tests on fresh runners; its
  notarize and release jobs were skipped. CI notarizes only once every test passed (see
  "CI").
- Phase 2, Python for RAVE, Node.js, `rave run`, RAVE's bin folder and the CI cache:
  written, with offline tests. Stages `python` and `nodejs` ran for real once (build
  2026.12.1 in a scratch folder, with the network), and stage `check` passed on their roots
  (Python 3.11.18 with 7 modules importing and `pip check` passing, Node.js 26.15.0; the
  entitlements gate runs only on signed roots). Not yet: a pkg that holds them, signed and
  installed. The next CI run makes and tests one.
- Not tried yet: a real install outside CI. The install scripts, the app and the
  uninstaller have run in tests against temporary folders, and in CI's install tests.

This folder holds the macOS installer for RAVE. This README is the reference for how the
installer is put together: what it installs where, how RAVE finds its files at run time,
how the build works, and why it is built this way. When you change something described
here, update this README in the same change. The folder is not part of the R package:
`.Rbuildignore` excludes it (`^installer$`).

## What it is

A double-click installer for RAVE on Apple silicon Macs: a signed, notarized macOS
installer package (below, "the pkg"), one per R minor version, arm64 only, named
`RAVE-<BuildId>-R<x.y>-arm64.pkg`. It installs:

- CRAN's R `<x.y.z>`, which becomes the Mac's R;
- a prebuilt RAVE under `/Applications/rave`: about 235 R packages as binaries, with their
  C libraries (HDF5, FFTW, ...) built in, plus RAVE's pipelines, one 3D brain template
  (`cvs_avg35_inMNI152`, the default template brain) and pandoc;
- Python for RAVE (Miniforge's conda and RAVE's Python environment, with every package
  `ravemanager::configure_python()` installs), which the `rave` command also runs with;
- two optional items, ticked by default: Node.js (for the RAVE agents' MCP servers and
  threeBrain's viewer hub) and Caddy (which serves the launcher over HTTPS);
- `/Applications/RAVE.app` and the `rave` command (`/usr/local/bin/rave`), with `rave run
  <program>` to run a program with RAVE's resources, for example `rave run python` or
  `rave run node`.

RAVE then starts offline and without Terminal, and its Python works offline too.
Standard (non-admin) accounts can use RAVE and share subject data. An admin can upgrade
RAVE in place with `rave update`, or install a newer pkg, which replaces the old build. A
silent install works: `sudo installer -pkg RAVE-<BuildId>-R<x.y>-arm64.pkg -target /`.

Why it exists (all four apply):

1. Users who avoid Terminal: double-click to install, double-click to start.
2. Offline or locked-down networks: everything needed to start RAVE is in the file.
3. Same versions everywhere: every Mac that installs build X starts with the same packages.
4. IT deploys (Jamf / MDM): silent `installer -pkg`, no logged-in user, no questions.

Other ways to install RAVE on a Mac:

- `ravemanager::install()`, the official, online way. A RAVE installed this way keeps
  working: installing the pkg doesn't touch its user library, `~/rave_data` or its
  settings. One account can use both: the pkg's profile keeps RAVE's settings and cache
  in the account's folder inside `/Applications/rave`, and R's own folders stay that
  RAVE's (decision 13). The account also gets a profile for it, `local`, so the pkg's
  `rave` and the launcher can start it (see "A profile for the account's own RAVE").
- The Homebrew cask `rave-ieeg`. Never install it and the pkg on the same Mac. The two are
  not built to be compatible, and the pkg doesn't check for it (decisions S2 and 1).

Not in this version:

- rave-ants (ANTsPyNet), which `configure_antspynet()` would add to Python: a later phase.
- A newer pkg replaces the Python environment (P11), and with it the Python packages
  `rave install py-<name>` added (phase 3 revised this: see below).
- Intel Macs; demo data; several builds installed at once.
- Switching profiles inside one running R session.
- A sources archive.

Each of these makes the installer a failure, even if it installs:

- Installing the pkg changes something that a RAVE installed the official way uses: its
  user library, `~/rave_data`, or its settings. (Starting that RAVE through its profile
  `local` does save the profile's folders into its settings file, as a start with any
  profile does: accepted and documented, decision 13.)
- Changing R beyond what CRAN's own R installer does, other than adding ravemanager to R's
  library.
- A shipped binary that links Homebrew or other non-system libraries.
- Network access during install or first start.
- Deleting subject data or the profile on install, upgrade or uninstall.
- A standard account being able to change RAVE's packages, pipelines or profile.
- RAVE starting with a profile other than the one asked for, without a warning.

Names used in this README:

| Name | Meaning |
| --- | --- |
| `<x.y>`, `<x.y.z>` | the build's R minor (`4.6`) and full R version (`4.6.2`) |
| `<a.b>` | another R minor |
| `<BuildId>` | the build id, `YYYY.MM.N`, for example `2026.12.0` |
| `<root>` | the root folder, `/Applications/rave` (a temporary folder in tests) |
| `<build>` | the build folder, `/Applications/rave/r<x.y>` |
| `<share_root>`, `<runtime_root>`, `<build/root>` | the values of the profile fields `paths/share_root`, `paths/runtime_root` and `build/root` |
| `<R>` | CRAN R's framework, `/Library/Frameworks/R.framework` |
| `<user_md5>` | the first 8 hex characters of the MD5 of the account name (see The profile) |
| `$BUILD` | the folder a build writes to (see The build) |
| admins, every account | who can write where (see Access) |

## Installed layout

Example: build 2026.12.0 for R 4.6. The build folder is named by R minor: `r4.6` holds
whichever R 4.6.x build is installed.

| Path | What | Who can write | Made by |
| --- | --- | --- | --- |
| `/Applications/rave/` | root folder | admins | postinstall |
| `/Applications/rave/r4.6/` | the build for R 4.6.x | admins | build component |
| `.../r4.6/library/` | the one RAVE library (225 packages in build 2026.12.0, including ravemanager, pak, docopt) | admins | build component |
| `.../r4.6/bin/rave` | the pkg's `rave` command: a launcher file that runs the front in Python (see "The `rave` command") | admins | build component |
| `.../r4.6/bin/rave-script.py`, `.../r4.6/cli/rave_cli/` | the front in Python, from `installer/cli` | admins | build component |
| `.../r4.6/share/rave-gists.zip` | the snippets again, as an archive; an account's first start unpacks it when the shared snippet folder is missing, or when the profile's cache folder is R's own, where no link is made | admins | build component |
| `.../r4.6/UPDATED` | the build's record of who changed it last, when and how (`write_updated_record()`; the postinstall writes `root`, `RAVE installer <BuildId>`; `rave install` and `rave update` rewrite it) | admins | postinstall |
| `.../r4.6/{BUILD,LOCK,profile.dcf,uninstall.sh}` | build facts, shipped versions, profile template, uninstaller | admins | build component |
| `/Applications/rave/current` | link to `r4.6` | admins | postinstall |
| `/Applications/rave/UserPreferences/shared/data/` | the pkg profile's `R_USER_DATA_DIR` (`paths/r_user_data`): pipelines (`R/raveio/...`), snippets (`R/raveio/rave-gists-main`) and YAEL's templates (`R/rpyANTs`), shared by builds; and the template brains (`R/threeBrain/<name>`), which every profile reads from here | every account (all of `UserPreferences/shared`) | shared-data component; the postinstall sets access |
| `/Applications/rave/UserPreferences/shared/users/<user>/` | one account's `config/` and `cache/`: the pkg profile's `R_USER_CONFIG_DIR` and `R_USER_CACHE_DIR` (`paths/r_user_config`, `paths/r_user_cache`), with RAVE's settings and the account's snippet folder | every account | the postinstall makes `users/`; the account's first start makes its folder |
| `/Applications/rave/ExternBin/pandoc/` | pandoc | admins | pandoc component |
| `/Applications/rave/ExternBin/conda/` | Python for RAVE: Miniforge's conda (the base), whose `bin/python` runs the `rave` command | admins | python component (required) |
| `.../conda/envs/rave-rpymat-conda-env/` | RAVE's Python environment | admins | python component |
| `.../conda/LOCK` | every package in it, conda's and pip's: version, source, license | admins | python component |
| `/Applications/rave/ExternBin/nodejs/` | Node.js: `bin/node`, `npm`, `npx` | admins | nodejs component (optional) |
| `/Applications/rave/ExternBin/caddy/` | Caddy: `caddy`, which serves the launcher's pages over HTTPS (see "HTTPS for the launcher") | admins | caddy component (optional) |
| `/Applications/rave/bin/` | links to RAVE's programs; the one folder `rave run` puts on `PATH` | admins | postinstall, at every install |
| `/Applications/rave/data/{data_dir,raw_dir,bids_dir}` | default subject folders | every account | postinstall, if missing |
| `/Applications/rave/profiles/rave.dcf` | the pkg's profile | admins | postinstall (made if missing, else missing fields added) |
| `/Applications/rave/profiles/additions.dcf` | the packages admins added with `rave install` (`record_additions()`); the postinstall never touches it, so it survives a new build | admins | `rave install` |
| `/Applications/RAVE.app` | the app | admins | app component |
| `/usr/local/bin/rave` | link to `/Applications/rave/current/bin/rave` | - | postinstall |
| `<R>/Resources/library/ravemanager` | copy for plain R, with the marker file `RAVE-INSTALLER` | admins (as CRAN sets R) | postinstall |
| `/opt/R/arm64`, `/opt/gfortran` | libraries for compiling | - | buildtools component (optional, unticked) |
| `/tmp/tmp-rave-cache-<user_md5>/` | RAVE's runtime folder: `cache/` (the tensor cache) and `sessions/` (a folder per session); `<user_md5>` is 8 characters | that user (made with mode 0775) | first start |
| `~/Library/Logs/RAVE/` | RAVE.app's log, the sessions' and the jobs' logs (see Per-user folders) | that user | `rave job` (the jobs and the sessions they start) and RAVE.app |
| `~/Library/Application Support/RAVE/profiles/local.dcf` | the profile for the account's own RAVE, when it has one (see "A profile for the account's own RAVE") | that user | the postinstall, for the account at the screen, or `rave profile vanilla` |

With placeholders: the build is `/Applications/rave/r<x.y>`, and inside it are the library
`<build>/library`, the command `<build>/bin/rave`, the snippets
`<build>/share/rave-gists.zip`, the profile template `<build>/profile.dcf` and the
record `<build>/UPDATED`. The profile,
the command link and the app reach the build through the link `/Applications/rave/current`,
so none of them change when the build changes.

### Access

- "Admins" means: owner `root`, group `admin`, group-writable, plus an inherited ACL entry
  for `admin`. Files that one admin makes (for example through `rave update`) stay
  changeable by the other admins.
- "Every account" means: group `staff`, with the same kind of inherited ACL entry.
- The inherited ACL entries are needed because macOS's default umask (022) leaves a file
  that one account makes read-only to the others.
- Writable by every account: the subject data folders
  (`/Applications/rave/data/{data_dir,raw_dir,bids_dir}`) and all of
  `/Applications/rave/UserPreferences/shared` (in `data/`: pipelines, shidashi's modules
  and template, template brains and snippets; in `users/<user>/`: each account's RAVE
  settings and cache). Everything else under `/Applications/rave` is
  admin-controlled, including the build and its library, the rest of `UserPreferences`,
  `ExternBin` and `profiles/` (decisions 14 and 17).
- The reason for the shared folder: RAVE's pipeline, module and template updates, and
  `rave snippets update` (through the account's snippet folder, normally a link to the
  shared one), write into it when a standard account runs them (the launcher
  offers them to every account). What one account writes there stays changeable by the
  others because of the inherited `staff` entry.
- The accounts' own folders, `UserPreferences/shared/users/<user>/`, are inside the shared
  folder because it is the one part of `/Applications/rave` in which a standard account
  can make a folder, and because each install hands the rest of `UserPreferences` back to
  the administrators. So they have the shared folder's access: every account can read
  and change another account's RAVE settings and cache there, and each install sets
  `root:staff` and group write on them again. Access between the accounts of one Mac is
  out of scope (decision 13b). An administrator who wants them apart points
  `paths/r_user_config` and `paths/r_user_cache` at a folder in the home folder
  (`~/...`).
- A pkg install treats the shared folder like this: the shared-data component, which has no
  install scripts, writes every file its payload holds over the file already in
  `UserPreferences/shared/data` (the pipelines, the shipped templates and the unpacked
  snippets in `R/raveio/rave-gists-main`), and removes none. So a lab's edit to a shipped
  file is undone at the next install, and files that accounts added stay. The postinstall
  then sets access again on all of `UserPreferences/shared`.
- The postinstall never changes `profiles/additions.dcf` (admins write it) and never
  deletes the old RAVE.app's files in `~/Library/Logs/RAVE`: it runs as root while an old
  RAVE.app may be running a session in some account, and the launcher removes those files
  itself at its first start, when no session of the old app is alive.
- Data folders that already exist keep their owner and mode.
- The ACL entries, which the postinstall puts on every folder (`chmod +a`) of an
  admin-controlled tree, or of a tree every account can write in:

  ```
  group:admin allow list,add_file,search,delete,add_subdirectory,delete_child,readattr,writeattr,readextattr,writeextattr,readsecurity,file_inherit,directory_inherit
  group:staff allow list,add_file,search,delete,add_subdirectory,delete_child,readattr,writeattr,readextattr,writeextattr,readsecurity,file_inherit,directory_inherit
  ```

  `file_inherit` and `directory_inherit` pass the entry on to what is made in the folder
  later. On a file, `list`, `add_file` and `search` mean read, write and execute. Files
  already in the tree get group write (`chmod -R g+w`) instead of an entry. `ls -le` shows
  the entries.

### Per-user folders

- With the pkg's profile, each account's RAVE settings and cache are in a folder of its
  own inside the shared one: `/Applications/rave/UserPreferences/shared/users/<user>/config`
  (`R_USER_CONFIG_DIR`) and `.../users/<user>/cache` (`R_USER_CACHE_DIR`). The profile
  names them (`paths/r_user_config`, `paths/r_user_cache`; decision 13), and the account's
  first start makes them. RAVE's settings file (`settings.yaml` in
  `tools::R_user_dir("raveio", "config")`), its saved preferences and its module
  registries are in the first; the account's snippet folder (`R/raveio/rave-gists-main`)
  is in the second. That folder is a symbolic link
  to the shared one, `/Applications/rave/UserPreferences/shared/data/R/raveio/rave-gists-main`,
  made at the account's first start (`seed_build_profile()`); a folder or link the account
  already has is kept. An account with a snippet folder of its own (unpacked from the zip
  while the shared folder was missing, or in a profile with another cache folder)
  switches to the shared one
  with `rave snippets use-shared`: its own folder is kept as
  `rave-gists-main.own-<YYYYMMDD-HHMMSS>` next to the link, never deleted.
- R's own folders in the home folder (`~/Library/Application Support/org.R-project.R`,
  `~/Library/Preferences/org.R-project.R` and `~/Library/Caches/org.R-project.R`) are left
  to a RAVE installed without the pkg: the pkg's profile reads and writes nothing in
  them, and no link is ever made there. A profile uses one of them only when a line of
  its own names it, as the account's `local.dcf` does (see "A profile for the account's
  own RAVE"), or when it leaves `paths/r_user_config` or `paths/r_user_cache` empty.
- An account that used a build made before this (2026-12-23) has its RAVE settings in
  `~/Library/Preferences/org.R-project.R` and, in `~/Library/Caches/org.R-project.R`, a
  snippet folder that links to the shared one. Nothing moves or deletes them. With the
  pkg's profile the account starts from new, empty RAVE settings in its folder inside
  `/Applications/rave` (the subject and runtime folders come from the profile at every
  start, as always); a RAVE installed without the pkg goes on using the old ones, the
  link included (Uninstall says how to remove that link).
- The account's own profiles are in `~/Library/Application Support/RAVE/profiles/`.
- The runtime folder `/tmp/tmp-rave-cache-<user_md5>/` is made by its account's first
  start, with mode 0775 (decision 13b).
- Logs are in `~/Library/Logs/RAVE/`, one set per account:

  ```
  Launcher/
    launcher.log     RAVE.app's log: what the `rave launcher` and the `rave session stop
                     --all` it runs print, and its own lines, which start with `# RAVE.app`
    launcher.log.1   launcher.log as it was when RAVE.app last rotated it, past 10 MB
    launcher.dcf     the running launcher's record (owner pid, port, URL and build id),
                     written while the account's launcher runs and removed on exit
  Session-<id>/
    server.dcf       the session's record: pid, host, port, status
    console.log      what the session printed
    warnings.txt     the warnings of its start (made by the job's runner for each start; empty when there were none)
  Jobs/<job>/        one folder per `rave job`: job.dcf, args, runner.log, start.log, output.log
                     (see The `rave job` command)
  ```

  RAVE.app's "Start RAVE without the launcher" (`rave-app.sh`) writes `rave.log` (the one
  before is `rave.log.1`), `rave.pid`, `rave.port` and `rave-warnings.txt` here. Nothing
  removes them, nor the logs an earlier build of the launcher wrote (`Launcher/commands/`,
  `Launcher/console.log` and `console.log.1`); they are small.

### Other layout rules

- The library folder is named `library`. A profile that sets `paths/library` points
  `RAVE_LIB_PATH` at that folder, so `use_profile()` never creates `<share_root>/Library`
  for it (for other profiles, `use_profile()` puts `RAVE_LIB_PATH` under
  `<share_root>/Library`). Mac system volumes are case-insensitive: `library` and `Library`
  in one folder are the same folder. The name is an implementation choice (open to
  change).
- `/Applications/rave` has no spaces, which conda needs. The path
  `/Applications/rave/ExternBin/conda` is written into the environment's files at build
  time (see stage `python`), so the environment works only there.
- Nothing named node, npm, npx, python or conda goes into `/usr/local/bin`: RAVE's Node.js
  and Python are reached through `rave run`, or through `/Applications/rave/bin` for those
  who put it on their `PATH` (P6, P7).
- Deleting `/Applications/rave` by hand also deletes the default subject folders in
  `data/`.

## Installer components

The pkg is a product archive made with `productbuild` from `Distribution.xml`. Its
choices, in `choices-outline` order:

| Order | Component | Package id | Installs to | Required |
| --- | --- | --- | --- | --- |
| 1 | R framework (CRAN's `R-fw`) | `org.R-project.R.fw.pkg` | `/Library/Frameworks` | yes |
| 1 | R GUI (CRAN's `R-app`) | `org.R-project.R.GUI.pkg` | `/Applications` | no; selected by default |
| 1 | Tcl/Tk (CRAN's `tcltk`) | `org.r-project.arm64.tcltk` | `/` (all of it in `/opt/R/arm64`) | no; unticked |
| 1 | Texinfo (CRAN's `texinfo`) | `org.r-project.arm64.texinfo` | `/` (all of it in `/opt/R/arm64`) | no; unticked |
| 2 | shared data | `org.rave-ieeg.rave.shared-data` | `/Applications/rave/UserPreferences/shared/data` | yes |
| 3 | pandoc | `org.rave-ieeg.rave.pandoc` | `/Applications/rave/ExternBin/pandoc` | yes |
| 4 | "Python for RAVE (Python `<x.y.z>`)" | `org.rave-ieeg.rave.python` | `/Applications/rave/ExternBin/conda` | yes: the `rave` command runs with it (decision 21) |
| 5 | "Node.js `<version>`" | `org.rave-ieeg.rave.nodejs` | `/Applications/rave/ExternBin/nodejs` | no; ticked |
| 6 | "Caddy `<version>`" | `org.rave-ieeg.rave.caddy` | `/Applications/rave/ExternBin/caddy` | no; ticked |
| 7 | the build | `org.rave-ieeg.rave.r<x.y>` | `/Applications/rave/r<x.y>` | yes |
| 8 | the app | `org.rave-ieeg.rave.app` | `/Applications/RAVE.app` | yes |
| 9 | "Libraries for compiling" | `org.rave-ieeg.rave.buildtools`, and gfortran's `org.r-project.universal.gfortran` when the build includes it | `/opt/R/arm64`; gfortran: `/` (all of it in `/opt/gfortran`) | no; unticked (`start_selected="false"`) |

- Of RAVE's components, the build has a `preinstall` and a `postinstall`, the app a
  `preinstall`, and Python, Node.js and Caddy a `preinstall` and a `postinstall` each (see
  Install, replace and uninstall). CRAN's `R-fw` keeps its own `postflight`.
- Node.js and Caddy are optional and ticked by default, so a silent `installer -pkg`
  installs both. Each can be unticked under Customize, or in a silent install with a choice
  changes file (`installer -applyChoiceChangesXML <file>`; `man installer`, CHOICE CHANGES
  FILE), which test-other-r uses:

  ```xml
  <array>
    <dict>
      <key>choiceIdentifier</key><string>org.rave-ieeg.rave.nodejs</string>
      <key>choiceAttribute</key><string>selected</string>
      <key>attributeSetting</key><integer>0</integer>
    </dict>
  </array>
  ```

  (inside the usual plist header, `<plist version="1.0">`).
- Python for RAVE is required (ticked and greyed out, as the build is), because the
  `rave` command, and so RAVE.app and the launcher, runs with its base Python (decision
  21). Before 2026-12-29 it was optional, and without it RAVE used each account's own
  Python (`~/Library/r-rpymat`, made online by `configure_python()`), as a
  `ravemanager::install()` RAVE does (P8); the R code still handles a profile without it.
- Each RAVE component's version is the build id. CRAN's four components, and gfortran's,
  are wrapped again unchanged: their `Bom`, `PackageInfo` and `Payload` stay byte for byte.
- Of CRAN's choices, the framework is required, R GUI stays as CRAN made it (selected by
  default), and Tcl/Tk and Texinfo start unticked, because they install into
  `/opt/R/arm64` and a default install writes nothing to `/opt` (decision 3). Each can be
  ticked or unticked under Customize. In CRAN's own installer all four are selected by
  default. This is an implementation choice (open to change). It costs RAVE nothing: no
  package in build 2026.12.0's library names `tcltk`, and R's own `tcltk` package also
  needs XQuartz (`/opt/X11`), which CRAN's installer doesn't include either. Texinfo only
  matters for building R documentation from source.
- "Libraries for compiling" holds mac.r-project.org's static libraries for building
  packages from source: the libraries pinned in `pins.dcf` (`BuildtoolsLibraries`: hdf5,
  fftw and pkgconfig) and the libraries they were built with, as mac.r-project.org's
  `install.libs()` resolves them (for build 2026.12.0: hdf5-1.14.5, fftw-3.3.10,
  pkgconfig-0.29.2, szip-2.1.1, jpeg-9f and sys-stubs-1.0). Its folders and files that
  already exist in `/opt/R/arm64` keep their owner and mode (`overwrite-permissions` is
  `false`).
- GNU Fortran: mac.r-project.org's `gfortran-14.2-universal.pkg` (`GfortranPkg` in
  `pins.dcf`) joins the same choice, its component unchanged, when that pkg is signed by a
  Developer ID Installer certificate and Gatekeeper accepts it (`spctl --assess --type
  install`). Otherwise the build leaves it out, and the choice's description and the
  License screen say GNU Fortran is not included. Build 2026.12.0 includes it: the pkg is
  signed by "Developer ID Installer: Simon Urbanek (VZLD955F6P)" and notarized. It is
  universal (arm64 and x86_64) and adds 287 MiB to the pkg (847 MiB once installed).
- Compiling also needs Apple's Command Line Tools (`xcode-select --install`), which can't
  be redistributed; the choice's description says so.

### CRAN's R components

As read from CRAN's R 4.6.2 arm64 installer:

- Components: `R-fw` (`org.R-project.R.fw.pkg`, to `/Library/Frameworks`), `R-app`
  (`org.R-project.R.GUI.pkg`, to `/Applications`), `tcltk` (`org.r-project.arm64.tcltk`,
  to `/`) and `texinfo` (`org.r-project.arm64.texinfo`, to `/`).
- Choices: `org.R-project.arm64.R.fw.pkg`, `org.R-project.arm64.R.GUI.pkg`,
  `org.r-project.arm64.tcltk.x11` and `org.r-project.arm64.texinfo`. In CRAN's installer
  all four are visible and selected by default, with `customize="allow"` and
  `hostArchitectures="arm64"`.
- The `R-fw` payload holds `R.framework/Versions/4.6` and `Versions/Current`, so
  installing it makes 4.6 the Mac's R.
- Only `R-fw` has a script, `postflight`. It links `R` and `Rscript` into `/usr/local/bin`,
  creating the folder; runs `fc-cache` if present; and then runs `chown -Rh root:admin` and
  `chmod -R g+w` on `R.framework`, so admin accounts can write R's own library.

### Screens

- Title: `RAVE <BuildId> (R <x.y.z>)`.
- Welcome: what gets installed (R, the number of RAVE's packages, the pipelines and the
  templates by name, pandoc, the app and the `rave` command; Python for RAVE, with its
  version, which the `rave` command runs with; the two optional items, Node.js and Caddy,
  with their versions, ticked unless unticked under Customize); it works offline, and only the launcher, with Caddy, asks
  `cert.dipterix.org` when HTTPS is enabled in Admin Tools; quit RAVE
  in every account first, since a build for the same R minor is replaced, while `data/`
  and `profiles/` stay; R `<x.y>` becomes the Mac's R.
- ReadMe: starting RAVE; where things are (Python's, Node.js's, Caddy's and the bin
  folder included); Python and Node.js (`rave run <program>`, `rave configure python`, and
  how to remove either); HTTPS for the launcher (off by default with `HTTPS: no`, what becomes
  public when enabled, and how to remove Caddy); using other folders for subject data (admins
  edit `paths/data`, `paths/raw` and `paths/bids` in `rave.dcf`; one account copies the
  file and sets `RAVE_PROFILE_PATH`, for example in `~/.Renviron`); who can change what;
  updating RAVE (`rave update`, `rave install r-<name>`); other RAVEs on this Mac (don't
  mix with a `ravemanager::install()` RAVE in one account, or with the Homebrew RAVE on
  one Mac; the plain-R `use_profile()` line); removing RAVE (`uninstall.sh`); for IT, the
  silent `installer` command.
- License: that the pkg as a whole is released under the GPL, version 3 (its text comes
  last), then ravemanager's license (the checkout's `LICENSE.md`), R (GPL 2 or 3; some
  files LGPL 2.1; source on CRAN and mac.r-project.org), a table of every package in the
  library with its version, license and repository (from its `DESCRIPTION`), the
  pipelines' and snippets' commits, the templates with FreeSurfer's license in full,
  pandoc (GPL-2.0-or-later, GitHub),
  Python for RAVE (Miniforge, BSD-3-Clause; Python, PSF License; then a table of every
  package in its `LOCK`, conda's and pip's, with version, license and source), Node.js
  (MIT, followed by its whole `LICENSE` file, which lists the code it includes), Caddy
  (Apache-2.0, followed by its `LICENSE` file; source on GitHub), the
  compile libraries (mac.r-project.org and `R-macos/recipes`) and GNU Fortran (included or
  not).
- Conclusion: RAVE is installed; `rave start` in Terminal opens RAVE in the web browser,
  `rave job start --type=rave_session` runs it in the background (`rave job list` and
  `rave job stop` follow and stop it), and `rave --help` lists the other commands; where
  subject data goes; the logs, in `~/Library/Logs/RAVE` (`Session-*/` and `Jobs/`), if
  RAVE does not start. The Read Me says the same.

The screens are HTML templates, `installer/macos/resources/{welcome,readme,license,conclusion}.html`.
Their `@NAME@` placeholders are filled by `build_resources()` in stage `pkg`: the build's
facts, escaped as HTML (`@BUILD_ID@`, `@R_VERSION@`, `@R_MINOR@`, `@TEMPLATES@`,
`@PANDOC_VERSION@`, `@PACKAGE_COUNT@`, `@RAVEMANAGER_VERSION@`, `@PIPELINES_COMMIT@`,
`@GISTS_COMMIT@`, `@BUILDTOOLS_REPO@`, `@BUILDTOOLS_LIBRARIES@`, `@PYTHON_VERSION@`,
`@MINIFORGE_VERSION@`, `@NODE_VERSION@`, `@CADDY_VERSION@`, `@PYTHON_PACKAGE_COUNT@`), and
HTML made by the
build (`@PACKAGE_ROWS@`, `@RAVEMANAGER_LICENSE@`, `@GFORTRAN_HTML@`,
`@PYTHON_PACKAGE_ROWS@` from the Python `LOCK`, `@NODE_LICENSE@` from Node.js's
`LICENSE`, `@CADDY_LICENSE@` from Caddy's, `@FREESURFER_LICENSE@` and `@GPL_LICENSE@` from
`installer/common/licenses/`). A placeholder without a value stops the stage. They use the system font and
follow the Mac's light or dark appearance.

### Checks before installing

`installation-check` in `Distribution.xml` runs the JavaScript function
`rave_installation_check()`:

- A Mac that isn't Apple silicon (`system.sysctl('hw.optional.arm64')` is not 1) stops the
  install. Title `This Mac does not have Apple silicon`, message
  `RAVE <BuildId> is for Macs with Apple silicon (M1 or later).`
- A macOS older than R's minimum (`MinMacOS`, 14.0 for R 4.6) stops the install. Title
  `This Mac needs a newer macOS`, message
  `RAVE <BuildId> installs R <x.y.z>, which needs macOS <MinMacOS> or later.`
- R of another minor only warns (decision 2): the minor of `CFBundleVersion` in
  `/Library/Frameworks/R.framework/Resources/Info.plist`, when that file exists. The user
  continues or cancels; a silent `installer -pkg` goes ahead. Title
  `This Mac uses R <a.b>`, message:

  ```
  This Mac uses R <a.b>. Installing RAVE makes R <x.y> the Mac's R; packages installed for R <a.b> must be installed again for R <x.y>.
  ```

- `hostArchitectures="arm64"` and `enable_localSystem` only (no install into a home
  folder); nothing needs a logged-in user. `test-build.R` runs the function with
  `osascript -l JavaScript` and stand-ins for Installer's `system` and `my`.

`Distribution.xml` is made by `build_distribution()` in stage `pkg` from
`Distribution.xml.in`. Its placeholders are the build's facts, escaped (`@BUILD_ID@`,
`@R_VERSION@`, `@R_MINOR@`, `@MIN_MACOS@`, `@TEMPLATES@`, `@PANDOC_VERSION@`,
`@PACKAGE_COUNT@`, `@BUILDTOOLS_DESCRIPTION@`, `@PYTHON_VERSION@`, `@NODE_VERSION@`), and
parts of other Distributions, as they are:

- `@CRAN_LINES@`, `@CRAN_CHOICES@` and `@CRAN_PKG_REFS@`: CRAN's own outline lines,
  choices and pkg-refs (`distribution_parts()`), with the framework's choice made
  required and the choices of components that install into `/opt` made unticked
  (`set_choice_attributes()`). The build stops if CRAN's outline has nested lines, which
  it cannot copy line by line.
- `@BUILDTOOLS_EXTRA_REFS@` and `@BUILDTOOLS_EXTRA_PKG_REFS@`: gfortran's components, put
  in the libraries' choice, and gfortran's pkg-refs (`distribution_pkg_refs()`). Its
  outline and choices are dropped: `productbuild` makes it with a `default` line around
  its component's line.

Two components with the same file name stop the stage. `xmllint --noout` checks the
result, and the stage log shows it whole.

## The profile

The pkg's RAVE is a ravemanager profile: `/Applications/rave/profiles/rave.dcf`. The `rave`
command applies it with `ravemanager::use_profile()` at every start. Plain R (R.app,
RStudio, Positron) can apply it too:

```r
ravemanager::use_profile("/Applications/rave/profiles/rave.dcf")
```

A pkg profile never installs anything, and R's folders are the ones its own lines name,
so no other arguments are needed.

### Fields

The file a first install makes:

```
paths/share_root: /Applications/rave
paths/library: /Applications/rave/current/library
paths/r_user_data: /Applications/rave/UserPreferences/shared/data
paths/r_user_config: /Applications/rave/UserPreferences/shared/users/{user}/config
paths/r_user_cache: /Applications/rave/UserPreferences/shared/users/{user}/cache
paths/data: /Applications/rave/data/data_dir
paths/raw: /Applications/rave/data/raw_dir
paths/bids: /Applications/rave/data/bids_dir
paths/runtime_root: /tmp/tmp-rave-cache-{user_md5}
paths/comments: ~/Library/Application Support/RAVE/comments
paths/pandoc: /Applications/rave/ExternBin/pandoc
paths/conda: /Applications/rave/ExternBin/conda
paths/bin: /Applications/rave/bin
conda/env_prefix: rave
threeBrain/template_subject: cvs_avg35_inMNI152
build/root: /Applications/rave/current
```

| Field | Effect |
| --- | --- |
| `paths/share_root` | The root that every profile under it shares. The template brains are always in `<share_root>/UserPreferences/shared/data/R/threeBrain`, here `/Applications/rave/UserPreferences/shared/data/R/threeBrain`, whatever R's data folder is; and `R_USER_DATA_DIR` is `<share_root>/UserPreferences/shared/data` when `paths/r_user_data` is empty or missing. Must exist. |
| `paths/library` | The only RAVE library (decision 6b). Must exist and hold `ravemanager` and `rave`. |
| `paths/r_user_data` | `R_USER_DATA_DIR`, the folder R keeps its packages' data in (`tools::R_user_dir(<package>, "data")` is `<folder>/R/<package>`): RAVE's pipelines and modules (`R/raveio`), shidashi's template and YAEL's templates (`R/rpyANTs`). The pkg writes the shared folder, which is also what an empty or missing line means: `<share_root>/UserPreferences/shared/data`. |
| `paths/r_user_config` | `R_USER_CONFIG_DIR`: RAVE's settings file (`R/raveio/settings.yaml`), its saved preferences and its module registries. The pkg writes a folder per account, `<share_root>/UserPreferences/shared/users/{user}/config`. Empty or missing: R's own folder, `~/Library/Preferences/org.R-project.R` unless the account set the variable itself. |
| `paths/r_user_cache` | `R_USER_CACHE_DIR`: the snippets (`R/raveio/rave-gists-main`). The pkg writes a folder per account, `<share_root>/UserPreferences/shared/users/{user}/cache`. Empty or missing: R's own folder, `~/Library/Caches/org.R-project.R` unless the account set the variable itself. |
| `paths/data` | RAVE's `data_dir` setting. |
| `paths/raw` | RAVE's `raw_data_dir` setting. |
| `paths/bids` | RAVE's `bids_data_dir` setting, for a pkg profile. (For other profiles `use_profile()` only checks the path, as before.) |
| `paths/runtime_root` | RAVE's `tensor_temp_path` (`<runtime_root>/cache`) and session folder (`<runtime_root>/sessions`): the folder is one account's own (decision 13b). Profiles without `build/root` keep `<runtime_root>/shared` and `<runtime_root>/sessions/<user>`, because accounts may share their runtime folder (`make_profile()` puts it under `share_root`). |
| `paths/comments` | Where the comments made in RAVE's modules are saved, each session's in a folder of its own, `<comments>/<session id>/comment-.../` (RAVE's `comment_dir` setting, for this R only). A leading `~` is the account's home folder, so each account has its own folder: `~/Library/Application Support/RAVE/comments` is where launcher 2 looks for the comments of its sessions (its Comments page). A pkg profile without the field (one made before it) uses that folder too; a profile without `build/root` and without the field leaves RAVE's own folder (`~/rave_data/comment_dir`) alone. It must start with `/` or `~/`. No command changes it (`rave profile set` refuses), and launcher 2 shows it read-only. |
| `paths/pandoc` | `RSTUDIO_PANDOC`. |
| `paths/conda` | The Python item's conda: its folder (as here) or its program, `<folder>/condabin/conda` (as `paths/conda` is in the profiles `make_profile()` writes). When that program exists, `R_RPYMAT_CONDA_EXE` is the program and `R_RPYMAT_CONDA_PREFIX` is `<folder>/envs/<conda/env_prefix>`, so rpymat uses `<folder>/envs/rave-rpymat-conda-env`. Otherwise (no Python for RAVE: a pkg before 2026-12-29 could leave it out) both are unset, and rpymat uses the account's own conda, as with `ravemanager::install()`. Not used when the profile has `paths/conda_env`. |
| `paths/conda_env` | Not written by the pkg. The folder of a conda environment for RAVE's Python, such as the account's own `~/Library/r-rpymat/miniconda/envs/rpymat-conda-env` (what `rpymat::env_path()` gives without a profile). Any profile may have it, and it wins over `paths/conda` and `conda/env_prefix`. It must be `<conda>/envs/rpymat-conda-env` or `<conda>/envs/<name>-rpymat-conda-env`, the names rpymat uses; the folder may be missing. `R_RPYMAT_CONDA_EXE` is `<conda>/condabin/conda` (`<conda>/bin/conda` when only that one is there), and `R_RPYMAT_CONDA_PREFIX` is unset for `rpymat-conda-env` and `<conda>/envs/<name>` otherwise, so `rpymat::env_path()` is this folder. The folder itself can't go into `R_RPYMAT_CONDA_PREFIX`: rpymat (0.1.9) reads that variable as `<folder>/<name>` and uses `<folder>/<name>-rpymat-conda-env`. |
| `paths/bin` | The folder of links to RAVE's programs. When it exists, it goes first on `PATH`, once, however often the profile is applied. |
| `conda/env_prefix` | The prefix of the conda environment's name, `rave` for `rave-rpymat-conda-env`. Without it the prefix comes from the profile's file name (`lab.dcf` gives `lab`), as for every other profile. |
| `threeBrain/ensure_templates` | Not written by the pkg: templates the build lacks (such as `fsaverage` and `N27`) are not looked for, since getting them needs the internet. A `rave.dcf` from an earlier install may still list them, since the merge adds fields but never changes or removes one; for a pkg profile the field changes nothing, because `use_profile()` never downloads for a pkg profile. |
| `threeBrain/template_subject` | The template brain RAVE uses by default, one the pkg ships. `use_profile()` makes it the account's (RAVE's setting `threeBrain_template_subject`) at the first start with a new settings folder (one without `settings.yaml`: new settings say `N27`, which nobody chose), and whenever the account's own isn't installed in the template folder, `<share_root>/UserPreferences/shared/data/R/threeBrain`; an account that chose another installed template keeps it. RAVE's own fallback is `N27`, which the pkg doesn't ship. Any profile may have this field. |
| `build/root` | Marks a pkg profile (see below). Points at the build through `current`. |

R's three folders (`paths/r_user_data`, `paths/r_user_config` and `paths/r_user_cache`; the
maintainer's request, 2026-12-23). Any profile may have them:

- A value starts with `/` or `~/`. A leading `~` is the account's home folder and `{user}`
  the account name (see Tokens), so one file gives each account a folder of its own.
- `use_profile()` makes a named folder when it is missing (`ensure_profile_r_dirs()`). One
  that can't be made or written to is not used: RAVE warns, and goes on as it does for an
  empty line (`written to` in place of `created` for a folder that is there):

  ```
  paths/r_user_config names <folder> for R's config files, which cannot be created. RAVE goes on as if the line were empty.
  ```

- What changes with RAVE belongs to the profile: its R packages (`paths/library`), its
  pipelines and modules (`paths/r_user_data`), its settings and module registries
  (`paths/r_user_config`) and its snippets (`paths/r_user_cache`). `rave update` with the
  profile brings its packages, its pipelines and its snippets up to date together, in
  those folders. What hardly ever changes is the pkg's, for every profile: the template
  brains, always the ones under `share_root`, and the programs (`paths/pandoc`,
  `paths/conda`, `paths/bin`).
- Nothing checks that a library and its folders belong together. Ideally a profile's
  library and its three folders are a set of their own, so that updating one profile
  can't break another; when profiles share a folder and an update breaks one of them,
  the administrator sorts it out (the maintainer's rule, 2026-12-23).
- The account's own profiles may change them (`rave profile set`, and the Profile card
  of the launcher's Admin Tools, where an empty box shows in grey what empty means). In
  an application profile they are shown and not changed.

### DCF rules

- A DCF profile is one record. A field `<section>/<key>` becomes `config[[section]][[key]]`;
  `true` and `false` (any case) become logical; `*/ensure_templates` is split on commas
  and trimmed. A field without `/` is an error that names the field.
- Reading needs only base R: `read.dcf()`. Every `write.dcf()` passes
  `width = 10000` and `keep.white` set to every field. Without that, `write.dcf()` wraps
  long values and squeezes spaces, and paths with spaces don't read back unchanged.
- Lines starting with `#` are comments, in every R: ravemanager drops them before calling
  `read.dcf()`, as `read.dcf()` itself does from R 4.6.0 on. (An older `read.dcf()`, called
  directly, stops at them.)
- Finding the file: an existing path is used as given. A name without `.yaml` or `.dcf`
  tries `.yaml` and then `.dcf`, each as a path and then in `profile_root()` (ravemanager's
  profile folder). YAML profiles without the new fields, used without the new arguments,
  behave as before.

### Tokens

In `paths/*` values (other sections are left as they are):

- `{user}` is the account name.
- `{user_md5}` is the first 8 hex characters of the MD5 of the account name, for example
  `6384e2b2` for `alice`. In a shell: `md5 -q -s "$USER" | cut -c1-8`. In R, `user_md5()`
  writes the name with `writeBin(charToRaw(user), f)`, calls `tools::md5sum(f)`, and keeps
  the first 8 characters; this works in every R version ravemanager supports
  (`md5sum(bytes =)` is newer). Both give the same value.

The tokens let one file, shared by every account, give each account its own runtime
folder. They are an implementation choice (open to change). Two names share their first 8
characters with odds of about 1 in 4 billion per pair; if it happens, both accounts use the
same folder, unless the second can't write to it and so falls back to a folder of its own
(below).

### How the file is made and merged

- The build ships a template, `<build>/profile.dcf`, written at build time by
  `write_installer_profile()`.
- At the first install, the postinstall copies it to `/Applications/rave/profiles/rave.dcf`.
  That file is never overwritten.
- A later install only adds fields the file lacks: CRAN R's `Rscript --vanilla` runs
  `ravemanager:::merge_profile_fields()` from the build's library. It appends the missing
  fields at the end of the file, so existing lines, values and `#` comments stay as they
  are and in their order. Rewriting the file drops blank lines at its end and writes Unix
  line endings (a file saved with Windows line endings gets LF). It then reads the file
  back and restores the original bytes if the result isn't one record or a value changed.
  The file isn't written when nothing is missing. If the merge fails, the file stays as it
  was and the install goes on.
- The profile reaches the build through `current` (`paths/library` and `build/root`), so no
  build needs to edit it.
- Admins edit it to move subject folders for everyone. RAVE resets its folder settings from
  it at every start (decision 11), so a folder changed inside RAVE lasts until the next
  start.
- A standard account that wants other folders copies the file, edits the copy, and sets
  `RAVE_PROFILE_PATH` to the copy, in the shell or in `~/.Renviron`, or names the copy for
  one command with `rave <command> --profile <copy>`.
- In a personal copy, change `paths/data`, `paths/raw`, `paths/bids` and, if needed,
  `paths/runtime_root` (it must be a folder only that account can open; see the
  runtime-folder check). `paths/library` and `paths/pandoc` may name the account's own
  library and pandoc, and `paths/conda_env` the account's own conda environment for
  RAVE's Python.
  The library must exist and hold `ravemanager` and `rave`; without `paths/library` the
  copy is refused (see below). RAVE started with the copy loads its packages from that
  library, and `rave install` and `rave update` with the copy change that library and that
  Python environment, without an administrator (see "The `rave` command").
- For pipelines, settings and snippets of its own, a copy names its own folders in
  `paths/r_user_data`, `paths/r_user_config` and `paths/r_user_cache`; with a library of
  its own they make a set that no other profile's update touches. A data folder that is
  new has no pipelines yet, and a session job is refused until it has:

  ```
  <profile> has no RAVE pipelines in its R data folder, <folder>, so RAVE cannot start with it.
  Choose it on the Profile page and run Update RAVE, which installs them.
  ```

  `rave update --profile <copy>`, or Update RAVE in the launcher with the profile chosen,
  installs them there, along with the profile's packages and snippets. Until a line is
  changed, the copy uses the pkg's folders, so an update through the copy also changes
  the pipelines of every profile that uses the shared data folder.
- Keep the other fields as shipped:
  - `paths/share_root`: the template brains are in
    `<share_root>/UserPreferences/shared/data/R/threeBrain` for every profile, and a pkg
    profile never downloads them. With another `share_root` RAVE would start without its
    template brains (and, while `paths/r_user_data` is empty, without its modules).
  - `build/root`: it ties the profile to the build. Without it the copy is no longer a pkg
    profile, so the R-minor check, the runtime-folder check, `bids_data_dir` and the
    snippets are skipped.
  - `paths/bin` and `conda/env_prefix`: the folder of RAVE's programs, and the name of
    RAVE's Python environment. A copy made before the installer shipped Python lacks them
    and `paths/conda`: RAVE then uses the account's own Python and leaves `PATH` alone.
    Copy the three lines from `rave.dcf`.
  Later installs merge new fields only into `/Applications/rave/profiles/rave.dcf`, never
  into a copy: a field that a later build adds must be copied by hand.

### Choosing the profile: `RAVE_PROFILE_PATH`

`pkg_profile_path()` decides which profile the `rave` command uses (decision 10). The
`rave` command sets `RAVE_PKG_PROFILE` to the pkg's profile.

- `rave <command> --profile <file>` names the profile for one command: the front sets
  `RAVE_PROFILE_PATH` to the file (as an absolute path) and `RAVE_PROFILE_STRICT=true`
  (see `--profile` in "The `rave` command"). The rules below apply, except that a
  profile with problems stops the command.
- `RAVE_PROFILE_PATH` unset: the pkg's profile.
- Set, and the profile has no problems: that profile.
- Set, and the profile has problems: a warning, then the pkg's profile:

  ```
  RAVE_PROFILE_PATH is invalid: <value>
    - <problem>
  Using the RAVE installer's profile instead: /Applications/rave/profiles/rave.dcf
  ```

- Given with `--profile` (`RAVE_PROFILE_STRICT=true`), and the profile has problems: RAVE
  stops, without falling back to the pkg's profile:

  ```
  The profile given with --profile has problems: <path>
    - <problem>
  Fix it, or leave --profile out to use the RAVE installer's profile.
  ```

- The pkg's own profile has problems: RAVE stops, because there is nothing left to fall
  back to. Stopping is an implementation choice (open to change).

  ```
  The RAVE installer's profile has problems: /Applications/rave/profiles/rave.dcf
    - <problem>
  Ask an administrator to fix it. Deleting it and running the RAVE installer again makes a new one.
  ```

Problems that `check_profile()` and `profile_problems()` report:

- `profile not found`;
- `profile cannot be read: <error>`, for example for a DCF file with two records; a YAML
  profile when `yaml` isn't installed gives
  `profile cannot be read: the yaml package is not installed` (checking never installs
  anything);
- the existing checks and messages for `paths/share_root`, `paths/runtime_root`,
  `paths/data`, `paths/raw` and `paths/bids` (each must be a non-empty absolute path), and
  that `share_root` exists;
- `paths/library <p> does not exist`;
- `paths/library <p> has no <pkg> package`;
- `build/root <p> has no BUILD file`;
- `build/root <p> has a BUILD file that cannot be read: <error>`, and
  `build/root <p> has a BUILD file without RMinor`;
- `this RAVE build is for R <RMinor>, but this is R <x.y>`;
- in a pkg profile only, the shape of the Python and bin fields: `paths/conda` and
  `paths/bin` get the path checks the other paths get, and a `conda/env_prefix` other
  than letters, digits, `.`, `_` and `-` gives
  ``Configuration `config.conda.env_prefix` is invalid: use only letters, digits, `.`, `_` and `-` ``.
  Their folders may be missing, since Node.js is optional (and a pkg before 2026-12-29
  could leave out Python). Other profiles keep
  their own conda values unchecked, as before;
- in any profile, `paths/conda_env`, when it is not empty: the path checks, then
  `paths/conda_env <p> is not an environment rpymat can use: it must be <conda>/envs/rpymat-conda-env or <conda>/envs/<name>-rpymat-conda-env`
  for any other folder name, or a folder that isn't in an `envs` folder. The folder may
  be missing;
- in any profile, `paths/r_user_data`, `paths/r_user_config` and `paths/r_user_cache`, when
  not empty: the path checks, then `paths/r_user_data <p> must start with / or ~/`. The
  folders may be missing, since a start makes them;
- from `pkg_profile_path()` only (both for `RAVE_PROFILE_PATH` and the pkg's profile):
  `paths/library is missing; a profile for the RAVE installer must name its library`.
  Without `paths/library`, `use_profile()` would switch to `<share_root>/Library/...` and
  drop the build's library (decision 6b). Other profiles may lack the field, as before.

The check covers the file's fields only. It doesn't check whether the data or raw folders
exist or can be written (decision 16).

### What `use_profile()` does with a pkg profile

The `rave` command calls
`use_profile(p, auto_install = FALSE, set_config_dir = FALSE, set_cache_dir = FALSE)`.
A profile with `build/root` is a pkg profile: it never installs or downloads anything,
whatever `auto_install` says, and R's config and cache folders are the ones its own lines
name (`paths/r_user_config`, `paths/r_user_cache`), whatever `set_config_dir` and
`set_cache_dir` say. It reads `<build/root>/BUILD` and checks that the
running R minor equals `RMinor` there.

It sets:

| What | Value |
| --- | --- |
| `.libPaths()` | `paths/library`, then R's own library |
| `RAVE_LIB_PATH`, `R_LIBS`, `R_LIBS_USER` | `paths/library`, so child R processes and `rave install` use the same single library |
| `R_USER_DATA_DIR` | `paths/r_user_data`; `<share_root>/UserPreferences/shared/data` when that line is empty or missing |
| `R_USER_CONFIG_DIR`, `R_USER_CACHE_DIR` | `paths/r_user_config` and `paths/r_user_cache` (in the pkg's profile, `<share_root>/UserPreferences/shared/users/<user>/config` and `.../cache`), each made when missing. For an empty or missing line the variable is left as the account has it, and one that another applied profile set (in this R, or in the shell of `rave run`) is unset, so R's own folder is back |
| `RAVE_PROFILE_R_USER_DATA_DIR`, `RAVE_PROFILE_R_USER_CONFIG_DIR`, `RAVE_PROFILE_R_USER_CACHE_DIR` | the folder the profile gave R for each of the three, unset when the account has that folder anyway. With them, R's own folders of the account can still be told once a profile is applied (`account_r_dir()`): no link is put there, and `rave profile vanilla` finds them |
| `RSTUDIO_PANDOC` | `paths/pandoc` |
| `R_RPYMAT_CONDA_EXE`, `R_RPYMAT_CONDA_PREFIX` | from `paths/conda_env` when the profile has it, otherwise from `paths/conda` and `conda/env_prefix` (see Fields), or unset without the shipped conda, even when they were set before |
| `PATH` | `paths/bin` first, once, when that folder exists; otherwise unchanged |
| `TAR_ASK` | `false`, for now. targets 1.12.1 reads no target saved with `tar_format()` (RAVE saves most of its targets so) in a non-interactive R, such as RAVE.app's sessions, unless `TAR_ASK` is `false`; `ravepipeline::pipeline_read()` turns that error into "not found", so modules never see the data they loaded. To be removed once ravepipeline sets it while reading its own stores. Profiles without `build/root` leave it alone: `use_profile()` may run from a person's `.Rprofile`, where it would reach every targets project. |
| option `threeBrain.template_dir` | `<share_root>/UserPreferences/shared/data/R/threeBrain`, here `/Applications/rave/UserPreferences/shared/data/R/threeBrain`, whatever R's data folder is: the template brains hardly ever change, so no profile keeps or downloads its own. It is set before any RAVE setting is saved: saving one checks the account's template brain in that folder, and resets it to `N27` when it isn't there |
| RAVE setting `threeBrain_template_subject` (and the option `threeBrain.template_subject`) | `threeBrain/template_subject`, at the first start with a new settings folder, and when the account's own template brain isn't installed (see Fields) |
| RAVE settings `tensor_temp_path`, `ravedash_session_root` | `<runtime_root>/cache`, `<runtime_root>/sessions` |
| RAVE settings `data_dir`, `raw_data_dir`, `bids_data_dir` | `paths/data`, `paths/raw`, `paths/bids` |
| RAVE setting `comment_dir`, for this R only | `paths/comments`, made when missing (`profile_comment_dir()`). It is set with `raveio_setopt(.save = FALSE)`, so it is not in the saved settings file: RAVE started without the profile keeps `~/rave_data/comment_dir`. A ravepipeline that has no `comment_dir` setting yet (before 0.2.0.18) is left alone, since there the value would be saved with the next setting. A folder that cannot be made is a warning, and RAVE's own folder stays. |
| RAVE setting `max_worker` | as before: the number of cores, at most 12 |

RAVE's settings are saved to its settings file (`settings.yaml` in
`tools::R_user_dir("raveio", "config")`), because RAVE's pipelines run in separate R
processes, which read the saved file. Environment variables reach child R processes too.

The environment variables come from one internal function, `profile_env()`, for every
profile. `pkg_profile_env()` gives what it returns with the arguments the `rave` command
passes, and `rave run` sets exactly those for its program, so `rave run` and `rave start`
can't drift apart. Profiles without `build/root` keep their earlier values: conda from
`paths/conda` (the program), `PATH` or the usual places, the environment under
`<share_root>/UserPreferences/shared/data/r-rpymat`, the prefix from the file name, and
`PATH` unchanged. A profile with `paths/conda_env`, of either kind, gets rpymat's
variables from that field (see Fields).

For a pkg profile, `set_config_dir` and `set_cache_dir` never move R's config and cache
folders, even when they are `TRUE` (the default): only the profile's own lines do (decision
13), and where a line is empty or missing, that folder stays R's own. A named folder that
can't be made or written to is left out with a warning, and RAVE goes on as for an empty
line (see Fields). For other profiles a line wins too, and without one the defaults set
the folders under `<share_root>/UserPreferences/<user>/` as before. The `rave` command
passes `FALSE` anyway, for a profile from `RAVE_PROFILE_PATH` that has no `build/root`.

At every start, for a pkg profile:

- Runtime folder (`ensure_runtime_dir()`): the runtime folder is made with mode 0775 (less
  the umask) when missing. When it can't be made or written to, RAVE warns and uses
  `$TMPDIR/rave-runtime` instead. Nothing else is checked: not who owns the folder, not its
  mode, and not whether it is a link, because the maintainer ruled local data-leak and
  security checks out of scope (decision 13b). The warnings:

  ```
  RAVE's runtime folder <path> cannot be created; using <fallback> instead.
  RAVE's runtime folder <path> cannot be written to; using <fallback> instead.
  ```

- Snippets (`seed_build_profile()`): when the account's `rave-gists-main` folder is missing
  from the profile's R cache folder, it becomes a link to the shared folder
  (`UserPreferences/shared/data/R/raveio/rave-gists-main`, next to the build); the zip is
  the fallback: when the shared folder is missing, `ravepipeline::install_snippet()`
  unpacks `<build/root>/share/rave-gists.zip` there. A folder or link already there is
  kept, a link to a folder that is gone included. The link is made under a temporary name
  and renamed into place (`link_shared_dir()`), so two first starts at once leave one
  link, and never a link inside the shared folder. No link is made when the profile's
  cache folder is R's own for the account (`~/Library/Caches/org.R-project.R`: a profile
  that names it, or leaves the line empty). Plain R uses that folder too, so the zip is
  unpacked there instead, and those snippets are that profile's to update.
- YAEL's templates (`link_shared_ants()`): rpyANTs keeps them in `R/rpyANTs` of R's data
  folder and has no setting for another folder. So when the profile's data folder is
  neither the shared one nor R's own for the account, and has no `R/rpyANTs` yet, that
  becomes a link to the shared `UserPreferences/shared/data/R/rpyANTs`, when there is one.
  A folder, file or link already there is kept, and a link that can't be made is a
  warning. A RAVE installed without the pkg keeps the templates it has in R's own data
  folder: nothing is linked there.

Nothing else is written outside the user's own folders and RAVE's settings.
`use_profile()` returns the applied profile's path invisibly, or `NULL` with the warning
`Unable to find the profile: <name>` when the profile isn't found.

### How RAVE finds its files at run time

1. `/usr/local/bin/rave` and the app run `/Applications/rave/current/bin/rave`, which
   resolves to `<build>/bin/rave`, the launcher file, which runs the front in Python
   (`<build>/bin/rave-script.py`) with `<root>/ExternBin/conda/bin/python`. The front reads
   `<build>/BUILD`.
2. The front puts `<build>/library` first in `.libPaths()` and sets `RAVE_PKG_PROFILE`.
3. `pkg_profile_path()` picks the profile, and `use_profile()` applies it.
4. Packages load from `paths/library`. Pipelines are found under `R_USER_DATA_DIR`
   (`R/raveio/...`), RAVE's settings under `R_USER_CONFIG_DIR`, the snippets under
   `R_USER_CACHE_DIR`, the template brains through `threeBrain.template_dir`
   (`R/threeBrain/<name>` in the shared folder),
   pandoc through `RSTUDIO_PANDOC`, Python through rpymat's `R_RPYMAT_CONDA_EXE` and
   `R_RPYMAT_CONDA_PREFIX`, programs such as `node` through `paths/bin` on `PATH`, and the
   subject and runtime folders through RAVE's saved settings.
5. Child R processes inherit the environment variables and read the saved settings.

### A profile for the account's own RAVE

An account may have a RAVE of its own, installed with `ravemanager::install()`: R packages
in its own R library, with pipelines, settings and snippets in R's own folders. Such an
account gets the profile `local`, the file
`~/Library/Application Support/RAVE/profiles/local.dcf` among its own profiles, so that
the pkg's `rave` and the launcher can start that RAVE with the pkg's programs and template
brains (the maintainer's request, 2026-12-23). The build's postinstall makes it for the
account at the screen (step 10), and any account makes it with `rave profile vanilla`.
Both call `vanilla_setup()`.

- Finding that RAVE: CRAN's R is asked for its library paths and R's three folders, in a
  process of its own without `~/.Rprofile` and without what `rave` or an applied profile
  set (`plain_r_facts()`); `~/.Renviron` counts. The library is the first of those paths,
  the build's left out, that holds the `rave` package (`vanilla_library()`): the
  account's own library, then any other, then R's own. It must hold `ravemanager` too, as
  every profile's library must: when it doesn't, no file is written, and the answer says
  to install ravemanager into it.
- The file is the pkg's profile as it is written (its `{user}` tokens stay) with seven
  lines changed (`make_vanilla_profile()`), for example:

  ```
  paths/library: /Users/<user>/Library/R/arm64/<x.y>/library
  paths/r_user_data: /Users/<user>/Library/Application Support/org.R-project.R
  paths/r_user_config: /Users/<user>/Library/Preferences/org.R-project.R
  paths/r_user_cache: /Users/<user>/Library/Caches/org.R-project.R
  paths/data: /Users/<user>/rave_data/data_dir
  paths/raw: /Users/<user>/rave_data/raw_dir
  paths/bids: /Users/<user>/rave_data/bids_dir
  ```

  The three subject folders are the ones that RAVE's settings file
  (`R/raveio/settings.yaml` in that config folder) names. `~/rave_data/...` stands in for
  one the file doesn't name, and for one that is the pkg profile's own folder: RAVE saves
  the folders of the profile it starts with, so that value came from a start with the
  pkg's profile. pandoc, conda and its environment, `paths/bin`, the runtime folder, the
  template brain and `build/root` stay the pkg's.
- A `local.dcf` that is there is kept, since it may have been edited;
  `rave profile vanilla --overwrite` writes it anew.
- The file is written even when it has other problems (a subject folder on a disk that
  isn't connected, say): the answer lists them, and the profile shows them until they
  are fixed.
- Template models: every profile reads the template brains from the shared folder (see
  Fields), so what the account has and the shared folder lacks is copied there
  (`copy_vanilla_templates()`), whether the file was written or kept:

  | From the account | To `UserPreferences/shared/data` |
  | --- | --- |
  | template brains: the folders with `mri` or `surf` in its brain folder | `R/threeBrain/<name>` |
  | MNI template data: the folders in `templates/` of its brain folder | `R/threeBrain/templates/<name>` |
  | electrode prototypes: the `.json` files in `prototypes/` of its brain folder | `R/threeBrain/prototypes/<file>` |
  | YAEL templates that RAVE offers by name: `R/rpyANTs/templates/<name>` in R's own data folder | `R/rpyANTs/templates/<name>` |

  The brain folder is `~/rave_data/others/three_brain` when that older folder is there,
  else `R/threeBrain/templates` in R's own data folder, as threeBrain picks it. Nothing is
  replaced, and nothing is removed from the account's folders. Hidden entries, `__MACOSX`,
  `<name>_src` folders and archives are left out. Each item is copied under a temporary
  name (`.<name>.copy-<pid>`) and renamed when it is complete, with `cp -c` (on one disk
  an APFS clone, which takes no space) and a plain copy when that fails; what a stopped
  copy left is removed by a later run, once it is an hour old.
- `rave profile vanilla --dry-run` only says what it would write and copy. The exit
  status is 0 when the account has its profile (written or kept), and 1 when no RAVE of
  its own was found or its library can't be a profile's.
- The postinstall covers one account, the one at the screen. Any other account runs
  `rave profile vanilla` once.
- What starting RAVE with `local` means: the pkg's `rave` runs that library's packages
  with that RAVE's own pipelines, settings and snippets, and saves the profile's folders
  into its settings file at every start, the runtime folder
  (`/tmp/tmp-rave-cache-<user_md5>`) included, as a start with any profile does.
  `rave update` with it updates that library, those pipelines and those snippets.

### ravemanager functions involved

In `R/profiles.R`, `R/profile-pkg.R` and `R/profile-vanilla.R`. The `rave` command and the
postinstall call some of them by name, so renaming one means changing those scripts too.
What differs between macOS and Windows is in `R/system-helpers.R` (for the launcher, in
`inst/launcher2/launcher/system.py`); this README tells the macOS side, and
`installer/windows/README.md` and `installer/windows/windows-notes.md` the Windows one.

| Function | Role |
| --- | --- |
| `use_profile(profile_name = "default", auto_install = TRUE, set_config_dir = TRUE, set_cache_dir = TRUE)` | Exported. Applies a profile. |
| `resolve_profile_path()` | Finds the profile file. |
| `read_profile()` | Reads a DCF or YAML profile into a nested list. |
| `user_md5()`, `expand_profile_paths()` | Compute the `{user_md5}` value, and expand `{user}` and `{user_md5}` in `paths` values. |
| `profile_problems()`, `check_profile()` | List the problems; empty when the profile is fine. |
| `validate_profile()` | Stops with the problems, one per line. |
| `pkg_profile_path()` | Picks the profile for the `rave` command. |
| `profile_env()`, `apply_env()` | The environment variables a profile sets, and setting them (`NA` unsets). |
| `profile_r_dirs()`, `ensure_profile_r_dirs()` | The folders a profile names for R's own files, and making them (one that can't be used is left out, with a warning). |
| `current_r_dir()`, `account_r_dir()` | R's folder of one kind as it is now, and as the account has it without a profile. |
| `pkg_profile_env()` | The variables the `rave` command gets from a profile; `rave run` sets them. |
| `write_env_records()` | Writes those variables for `rave run`, as NUL-terminated records, to standard output or a file. |
| `check_pkg_python()` | The check behind `rave configure python`. |
| `merge_profile_fields()` | Adds missing fields at install time. |
| `ensure_runtime_dir()` | Makes the runtime folder, or picks the fallback. |
| `seed_build_profile()` | Links the account's snippet folder to the shared one; the zip is the fallback, and the only way for a snippet folder in R's own cache folder. |
| `link_shared_ants()` | Links `R/rpyANTs` of a profile's own data folder to the shared YAEL templates. |
| `vanilla_setup()`, `vanilla_report()` | Write the account's `local.dcf` and copy its template models into the shared folder (`make_vanilla_profile()`, `copy_vanilla_templates()`), and the lines that say what was done. The postinstall calls both by name. |
| `shared_snippet_dir()`, `link_shared_dir()` | The shared snippet folder of a build, and the link to it, made under a temporary name and renamed into place. |
| `use_shared_snippets()` | The step behind `rave snippets use-shared`: keeps the account's own snippet folder as `rave-gists-main.own-<YYYYMMDD-HHMMSS>`, then links. |
| `foreign_namespaces()`, `warn_foreign_namespaces()` | The warning about packages loaded before the profile. |

## The `rave` command and the app

### The `rave` command

The front in Python, `installer/cli/` in this repository (Python's standard library only;
Python 3.9 or newer), the same code that the Windows installer ships (see
`installer/windows/windows-notes.md`). The pkg installs it as `<build>/bin/rave-script.py`
and `<build>/cli/rave_cli/`. `<build>/bin/rave`, reached from `/usr/local/bin/rave` through
`/Applications/rave/current/bin/rave`, is a launcher file
(`installer/macos/payload/bin/rave`, bash 3.2) with no commands of its own. It resolves
its own path, links included (a `readlink` loop, without `-f`), and runs

```sh
exec <root>/ExternBin/conda/bin/python -I -S -B <build>/bin/rave-script.py "$@"
```

so the front keeps the process id that RAVE.app, launcher 2 and R record, as `rave.exe`
does on Windows. `-I` ignores the `PYTHON*` variables and the account's own site folder,
`-S` skips the packages installed into that Python, and `-B` writes no compiled (`.pyc`)
files into the build. Miniforge's base Python runs the front, not RAVE's environment,
because RAVE's commands change and rebuild the environment (decision 21). When that Python
is missing, every command prints `Python for RAVE isn't installed:
<root>/ExternBin/conda/bin/python is missing. Run the RAVE installer again.` and exits with
status 1, before any R starts.

The command ships only in the pkg; Homebrew's `inst/shell/rave` doesn't change (decision
5); `inst/shell/launcher.R` gains only `--session=<id>` (below), and hands docopt its
words, because on Windows docopt breaks the ones with a space when it reads them itself.

Until 2026-12-29 the macOS command was a bash script with the same commands, R code, exit
statuses and messages. It is soft-retired in `installer/macos/retired/rave` (decision 21):
kept for reference, but not installed, not tested by CI and not kept in step with
`installer/cli`. `RAVE_TEST_COMMAND=bash` runs `installer/tests/cli/test-rave.R` against it
by hand, with no promise that it passes. The front's macOS side was ported from it, and
Windows differs only in a few words of its messages. Code that differs between systems has
the comment line `# NOTE: OS-specific` directly above it: in the front, the launcher file, R
(`R/`, every function in `R/system-helpers.R`) and launcher 2 (`inst/launcher2/launcher`). A
search for that line lists what a new system has to handle; Linux (2026-12-30) is the third.
What follows is about the front. It:

- finds its build from its own path, links resolved (`<build>/bin/rave-script.py`, or the
  launcher file beside it), and reads `BUILD`; `RAVE_BUILD_DIR` names another build
  instead, so the front can run from a checkout (`rave-debug.sh`, for debugging on a
  vanilla RAVE install);
- uses CRAN R's `Rscript`; `RAVE_RSCRIPT` overrides it, for tests.

Around every command:

- `--profile <file>` or `--profile=<file>` names the profile for this command (the
  maintainer's request, 2026-12-14). It comes before the command or among the command's own
  arguments; for `rave run`, only before the program, since what follows the program is
  the program's. The front takes it out of the arguments and makes the path absolute (a
  relative path is taken from the working folder, and a leading `~/` is the home folder).
  The commands R's `ravemanager:::cli_command()` runs (below) get it back as their last
  argument, `--profile=<absolute path>`; no other R process gets it as an argument. The file must exist. The front then exports
  `RAVE_PROFILE_PATH=<path>` and `RAVE_PROFILE_STRICT=true`, so every R process it starts,
  and the program under `rave run` with its children, use that profile, and a profile with
  problems stops the command instead of falling back to the pkg's profile (see "Choosing
  the profile"). Given twice, the last one counts. `--version` and `--help` take it too,
  and apply no profile.
- Before any command except `--help` and `rave job log` (which runs no R),
  it checks that R exists, that R's minor equals
  `RMinor` (a probe with `Rscript --vanilla`), and that the library holds `ravemanager`,
  `rave` and `docopt`.
- `start`, `run`, `install`, `update`, `configure python`, `session new`,
  `session stop`, `template add`, `snippets update`, `snippets use-shared` and `subject`
  refuse to run under `sudo` (when `SUDO_USER` is set), and so do the commands R's
  `cli_command()` runs: `job` (but `job log`), `status`, `profile`, `info`, `package`,
  `module`, `template list`, `subject samples`, `snippets status`, `session list` with
  `--all` or `--json`, `session delete`, and any word the front does not know. Of these,
  `start`, `install`,
  `update`, `configure python`, `session new`, `template add`, `snippets update`,
  `snippets use-shared`, `subject install` and `subject openneuro` apply the profile, which
  saves RAVE's settings and
  links or unpacks snippets into the account's R folders; the program `run` starts may do
  the same. `session list`, `session stop` and the commands `cli_command()` runs read the
  profile and apply nothing. Under `sudo`, R runs as another
  account (usually root) and may keep the caller's
  `HOME`, so those files would belong to that account, and the caller's own RAVE could not
  change them afterwards. Root without `sudo` (MDM scripts) is not refused, and
  administrators don't need `sudo`: they can write the library. `--version` and `--help`
  still run under `sudo`, because they apply no profile. The maintainer's decision
  (decision 6, and answer M5 for `run` and `configure python`).
- Every R process it starts reads `~/.Rprofile` as usual (decision 15), except the R-minor
  probe and the one that gives `rave run` its variables, which run with `--vanilla`, and
  `session list` and `session stop`, which run with `--no-init-file`, as do the commands
  `cli_command()` runs and a job's runner (`R/cli-job-runner.R`):
  they apply no profile, their output is read by programs, and quitting RAVE.app must not depend on
  `~/.Rprofile`. So a `~/.Rprofile` that fails
  makes the other commands fail. A job's command is this `rave` run again (`rave --log
  <log> <words>`), so it reads `~/.Rprofile` as that command does: `rave job start` works,
  and the job fails, with R's error in its log. No R process it starts reads its standard input, which under `rave run`
  belongs to the program.
- It exports `R_LIBS=<build>/library` and `RAVE_PKG_PROFILE=<root>/profiles/rave.dcf`
  (`/Applications/rave/profiles/rave.dcf` when installed); a `RAVE_PKG_PROFILE` already
  set is kept (`rave-debug.sh` sets it). Its R code starts with
  `.libPaths(c("<build>/library", .libPaths()))`, with the path written into the code,
  because `~/.Renviron` overrides variables the shell set, `R_LIBS` included.
- The commands that apply the profile (`start`, `install`, `update`, `configure python`,
  `session new`, and the content commands `template add`, `snippets update`, `snippets
  use-shared`, `subject install` and `subject openneuro`) run `pkg_profile_path()`, then
  `use_profile(p, auto_install = FALSE, set_config_dir = FALSE, set_cache_dir = FALSE)`,
  then `warn_foreign_namespaces("<build>/library")`. When `RAVE_WARNING_FILE` names a
  file, each warning of these three calls is also appended to it, one per line; RAVE.app
  sets it and shows the warnings in a dialog (see The app).
- `warn_foreign_namespaces()` warns when a package was loaded, before the profile, from a
  folder that is neither RAVE's library nor R's own library. The warning is an
  implementation choice (open to change); see decision 15.
- The commands R's `cli_command()` runs (`r_command()` in the front's `sessions.py`: the commands listed
  under `sudo` above) refuse `sudo`, check the build, then `exec` `Rscript --no-init-file`
  with `ravemanager:::cli_command(<words>, <root>, <script>)`, the profile, when one was
  given, as `--profile=<absolute path>` last, and standard input from `/dev/null`. They
  read the profile (`pkg_profile_path()`) and never apply it. `rave launcher` runs
  `Rscript --vanilla` pinned to the build's library, Python and Caddy (no `--profile`);
  `rave job log` is plain Python.

  ```
  Loaded before RAVE's profile, from outside RAVE's library (a line in ~/.Rprofile?): <pkg> (<library>), ...
  ```

Commands:

| Command | What it does |
| --- | --- |
| `rave start [launcher options]` | Applies the profile, then sources `<build>/library/ravemanager/shell/launcher.R` (the options are those of `inst/shell/launcher.R`, such as `--port` and `--no-browser`). It `exec`s Rscript, so the process id stays the same (the app keeps it). The options reach R as trailing arguments, exactly as given (without `--profile`). The R code has the comment line `# rave-pkg-start:<BuildId>`, so `pgrep -f` finds running RAVEs. `rave start --help` applies the profile, then the launcher prints its usage. When `RAVE_SESSION_OWNER` is set and not empty (a session job's runner sets it to the job's owner, `--owner`), `launcher.R` makes it the author of the comments made in the session (`shidashi::template_settings$set(username = )`), in place of the account that runs R. |
| `rave run <program> [args...]` | Any account; writes nothing. Gets the variables the profile sets (`pkg_profile_env()`, from one `Rscript --vanilla` call, as NUL-terminated records: `NAME=value` sets, a bare `NAME` unsets, and a last `RAVE_RUN_END` record shows the list is complete), sets them (`PATH` with `paths/bin` first, once), then `exec`s the program. So `rave run node`, `python`, `jupyter`, `pandoc` or `Rscript` use RAVE's copies when they are installed, and the Mac's own otherwise. Standard input, output and error go straight to the program, and its exit status is the command's; `rave run` itself never writes to standard output, so an MCP server can run under it. `rave run -h` prints the usage. |
| `rave --version` | Prints `RAVE installer build <BuildId> (R <RVersion>)`, then `Python <x.y.z> (RAVE's environment)` and `Node.js <version>` when those items are installed (from `ExternBin/conda/envs/rave-rpymat-conda-env/bin/python` and `ExternBin/nodejs/bin/node`), then the launcher's version line. Doesn't apply the profile. |
| `rave --help`, `rave -h`, `rave` | Prints the pkg's usage; exit status 0; no checks. |
| `rave install r-<name> ...` | Admins only for what every account shares; any account for a profile's own library or Python environment that it can write to (see "Shared and own targets" below). Applies the profile, then runs `ravemanager::add_r_package()` into the profile's library (`paths/library`; the installer's profile names `<build>/library`) for each name, in place (decision 6b). `py-<name>` (conda) and `pip-<name>` (pip) add Python packages to the profile's Python environment (the installer's is `<root>/ExternBin/conda/envs/rave-rpymat-conda-env`) through `ravemanager:::install_py_packages()`, in the same R process, after the R packages; without that environment the command exits 1 with the `configure python` message and installs nothing. numpy and scipy never change: conda gets `numpy=<v>` and `scipy=<v>` from the file names in the environment's `conda-meta`, pip a constraints file (`-c`) from `python -m pip list --format=freeze`, so a package that needs other versions fails to install (revised in phase 3). Other names are refused. Refuses while a RAVE of this build runs, like `update`: `add_r_package()` runs `pak::pkg_install(upgrade = TRUE)`, which also upgrades the package's dependencies in the library, so it can replace packages a running RAVE has loaded. `--stop-running` and `--ignore-running`, anywhere among the names, say what to do about a RAVE that runs (see "While RAVE runs" below); they are not recorded. |
| `rave update` | Needs the network; admins only for `<build>/library`, any account for a profile's own library that it can write to (see "Shared and own targets" below). First, in an R process of its own, installs a newer ravemanager from r-universe into the profile's library when there is one; it stops when r-universe can't be reached (offline, `install()` would only warn, and the update would report success without changing anything). Then applies the profile and runs `ravemanager::update_rave(lib_path = "<the profile's library>", python = FALSE)`, which upgrades RAVE's packages and, through `finalize_installation()`, its pipelines, in the profile's R data folder (decision 6c). Then, for `<build>/library` only, refreshes the ravemanager in R's library if that copy still has its marker. For a profile's own library the build's ravemanager runs the update, since R loads it first; the first step keeps that library's own copy current. The ravemanager step is an implementation choice: `update_rave()` never changes ravemanager, and `upgrade_manager = TRUE` would remove ravemanager from every library, R's own included. Last, in an R process of its own with the profile applied, it refreshes the profile's snippets as `rave snippets update` does (`ravepipeline::update_local_snippet(force = TRUE)`): `update_rave()` downloads them into the folder of its own downloads, which it clears when it ends, so they never reach the folder RAVE reads. So an update brings the whole profile up to date: its R packages (`paths/library`), its pipelines (in `paths/r_user_data`) and its snippets (in `paths/r_user_cache`), for every profile that uses those folders. When the snippet step fails the update still counts, with the warning `RAVE is updated, but its snippets could not be refreshed. Run rave snippets update to try again.` Refuses while a RAVE of this build runs, unless `--stop-running` or `--ignore-running` is given (see "While RAVE runs" below); any other argument gets the usage. |
| `rave configure python` | Any account. Applies the profile, then checks the installer's Python offline (`check_pkg_python()`): without it, says so and exits 1, never calling `validate_python()`, which would try to make an environment online; with it, runs `validate_python()`. A package missing other than `nipy` and `antspynet` (which `validate_python()` checks but `configure_python()` never installs) makes it exit 1; otherwise it ends with `Python for RAVE works: Python <x.y.z> in <environment folder>` on standard output and exits 0. |
| `rave template add <name>...` | Any account; refuses `sudo`; needs the internet. Applies the profile, then downloads each template: `threeBrain::download_template_subject(<name>)` for a threeBrain template such as `N27`, into the shared template folder whatever the profile's folders are, and `rpyANTs::ensure_template(<name>)` for `ants-<name>`, into `R/rpyANTs` of the profile's R data folder (the shared one with the pkg's profile, or through the link `link_shared_ants()` makes). A failure gives `rave template add <names> failed. Check the names and your internet connection.` and exit status 1. |
| `rave snippets update` | Any account; refuses `sudo`; needs the internet. Applies the profile, then `ravepipeline::update_local_snippet(force = TRUE)`, which writes into the profile's snippet folder (`R/raveio/rave-gists-main` in its R cache folder): with the pkg's profile the account's, normally a link to the shared one (so the update reaches every account whose folder links there); with a profile that names another cache folder, the snippets of that folder alone. `rave update` ends with the same step. |
| `rave snippets use-shared` | Any account; refuses `sudo`; no internet needed. Applies the profile, then `ravemanager:::use_shared_snippets("<build>")`: the profile's snippet folder (with the pkg's profile, the one in the account's folder inside the shared one) becomes a link to the shared one, `UserPreferences/shared/data/R/raveio/rave-gists-main` in the root next to the build (where `seed_build_profile()` links a first start). A folder of the account's own (or a file, or a link to another folder) is first renamed `rave-gists-main.own-<YYYYMMDD-HHMMSS>` in the same folder, never deleted; a missing folder, or a link to a folder that is gone, is just replaced. A link to the shared folder already: it says so and changes nothing. Without the shared folder it changes nothing and fails: `The shared snippet folder <path> is not there, so your snippet folder <path> is left as it is. Running the RAVE installer again puts the shared folder back.` A job runs it: `rave job start --type=use_shared_snippets`, titled "Use the shared snippets". |
| `rave subject install <name\|zip\|folder\|url>` | Any account; refuses `sudo`. Applies the profile, then `ravecore::install_subject(<argument>, ask = FALSE)`. |
| `rave subject openneuro <accession> [--subjects a,b] [--tag <tag>]` | Any account; refuses `sudo`; needs the internet. Applies the profile, then `ravecore::install_openneuro()` with the accession, and the subject codes and the tag when they are given. The options are read by the script: an unknown one gives `rave: unknown option <option> for subject openneuro.`, a second accession `rave: subject openneuro takes one accession number.`, and a missing value `rave: --subjects needs a comma separated list after it.` or `rave: --tag needs a tag after it.` |
| `rave launcher [--no-browser]` | Any account; refuses `sudo` and `--profile`. Runs launcher 2 (`ravemanager:::pkg_start_launcher()`, via `Rscript --vanilla`) strictly from this installation's bundle: `.libPaths(<build>/library, include.site = FALSE)`, `<root>/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python` (failing with `Python for RAVE isn't installed. Run the RAVE installer again.` when missing), `<root>/ExternBin/caddy/caddy` when installed (else none, never `PATH`), and this build's `rave`, clearing shell variables (`R_LIBS_USER`, `R_LIBS_SITE`, `RAVE_CLI`, `RAVE_PROFILE_PATH`, `RAVE_PROFILE_STRICT`, `DJANGO_SETTINGS_MODULE`, `R_RPYMAT_*`, `RETICULATE_*`) and pinning `RAVE_PKG_PROFILE` to `<root>/profiles/rave.dcf`. Writes `# rave-pkg-launcher:<BuildId>` on R's command line and `~/Library/Logs/RAVE/Launcher/launcher.dcf` with R's pid while running. `--exit-on-restart` (used by `RAVE.app`) exits with status 75 on Restart instead of looping inside R. |
| `rave session new` | Applies the profile (`ravedash::new_session()` needs the session root it sets) and prints the new session's id as the last line of standard output. When `RAVE_SESSION_ID_FILE` names a file, it also writes the id to that file: the runner of a session job made from a comment sets it and reads the id there (other session jobs make the id themselves and run `rave start --new-session --session=<id>`), since the command's output goes to the job's `start.log`, between the header and the footer of `rave --log` and with R's other output. |
| `rave session list [--all] [--json]` | One line per session of the profile, newest first: `<id>`, `<status>` and `<port>`, tab-separated (`list_profile_sessions()`). `rave session list --all` lists the sessions of every profile, and `--json` gives an array of objects, one per session, with every column. The profile is read, not applied. Problems with the profile go to standard error. A session recorded running stays `running` while its process (with `rave-pkg-start:<BuildId>` of any build, so a session an older build started counts) lives and its port takes a connection or is that process's, even when R is too busy to answer HTTP; a starting one becomes `running` only once its port answers HTTP (`session_status()`). The work is `ravemanager:::session_list_command()`. |
| `rave session stop <id>` or `--all` | Stops the session, or with `--all` the sessions recorded in the account, of any RAVE build, and the sessions this installation started that have no record (`ravemanager:::session_stop_command()`, given the id or `--all` and the root). The recorded sessions are those of `~/Library/Logs/RAVE/Session-<id>/server.dcf`, and those without `server.dcf` that the profile's `server-info.log` shows as running, whose process has `rave-pkg-start:` (the marker of any build) on its command line; a record does not say which installation or profile started the session, so `--all` stops another installation's recorded sessions as well. The unrecorded ones are the account's processes whose command line has both `rave-pkg-start:` and `"<root>/` (the start of the library line `rave start` writes, a space shown as `~+~`), such as a session started in Terminal, less those with such a process or a recorded session among their parents: a worker that a session forks (`parallel::mcparallel()`, future's multicore) keeps its command line, and goes with its session. Each unrecorded session is reported as `Stopped RAVE (process <pid>)`, or `Could not stop RAVE (process <pid>)` (exit status 1). A session is stopped with the processes it started (`stop_session_processes()`): from one `ps` snapshot taken before any signal, the session, its descendants, and every process group one of them leads, with the processes in it (a callr job leads a group of its own; a parallel worker whose parent has ended stays in the session's group), never the command itself or its parents. TERM goes to all of them and to those groups at once; after one wait of up to 10 s for the sessions to end, KILL goes to each of those processes that still runs with the same pid and start time. A group that none of them leads (a shell's, a terminal's, RAVE.app's) is never signalled. Afterwards `server.dcf` has `Status: stopped`, `Stopped: <iso>` and `ExitStatus:` (empty: unknown). An id that doesn't match `session-<yymmdd>-<HHMMSS>-<zone>-<4 characters>` is refused. The profile is read, not applied. |
| `rave job start --type=<type> [options]` | Makes a job: detached work that goes on after the command returns, with an id such as `job-261215-063751-AB12`. Prints the id (with `--json` the job's record). `--wait` then waits as `rave job wait` does: for `rave_session` until the session answers, for the other types until the job has ended, then prints one line: `<job> runs at <url>` or `<job> is done` (exit status 0), `<job> failed: <why>` or `<job> was stopped` (exit status 1). The types, with the words and options each takes: `rave_session` (a RAVE session; `--port`, `--host`, `--session=<id>`, `--open`, and `--from-comment=<comment folder>` for a new session that starts with the settings a comment was made with: once the session has its id, the runner runs `rave comment apply` on it, and the address it reports is that module's, `<url>?module=<module>`; when the settings cannot be loaded the job fails and its session is an ordinary one from then on, so a later start of it does not name the module); `install` (the names `rave install` takes: `r-<name>`, `py-<name>`, `pip-<name>`); `update` (none); both take `--stop-running` and `--ignore-running`, which the job's `rave install` or `rave update` gets (`--ignore-running` is refused on Windows); `add_template` (template names, as `rave template add` takes them, each one RAVE offers); `add_subject` with `--method=native` (one sample subject that `rave subject samples` lists, a URL, or the full path of a folder or a `.zip` file) or `--method=openneuro` (one accession number, with `--subjects=a,b` and `--tag=<tag>`); `update_snippets` and `use_shared_snippets` (none). Every type takes `--owner`, `--client`, `--wait` and `--json`. The work is R's (`ravemanager:::cli_job_start()`); see The `rave job` command below. |
| `rave job list [--type=<type>] [--owner=<name>] [--status=<status>] [--json]` | One line per job, ended ones too, newest first: the job, type, status, owner, creation time, and a session's id and address or the title. With `--json`, an array of objects with the keys `job`, `type`, `title`, `status`, `owner`, `client`, `created`, `started`, `finished`, `profile`, `command`, `method`, `session_id`, `session_path`, `host`, `port`, `url`, `log`, `start_log`, `pid`, `exit_status`, `error`, `stopped_by`, `message` and `warnings`. |
| `rave job show <job> [--json]` | The record of one job: its `job.dcf` fields as `Name: value` lines, with `Status:` after `Job` and `Type`, and `Error:` last for a failure the record does not explain; with `--json` the object `rave job list --json` gives for it. |
| `rave job wait <job> [--timeout=<seconds>]` | Waits until the job has got as far as `rave job start --wait` waits for, and prints the same line. |
| `rave job log <job> [--follow]` | Prints the runner's output (`runner.log`, when it is not empty), the job's `start.log` and its log; with `--follow` it goes on printing the log, until the log is deleted. Plain Python, with no R. |
| `rave job stop [--force] [--by=<name>] <job>...` or `--all [--owner=<name>]` | Stops the jobs (`--all`: every job that waits or runs, of `--owner` when given) and prints `Stopped <job>`. A running install or update stops only with `--force`, since stopping it halfway can leave a library broken. `--by=<name>` is recorded as who stopped it (`stopped_by`). |
| `rave job restart <job> [--owner=<name>] [--client=<address>] [--stop-running] [--ignore-running] [--json]` | Runs the work of a job that failed again, as a new job with the failed job's type, title, profile and words (its `args`), and prints the new id (with `--json` its record). The failed job stays, with its log. An install or update takes `--stop-running` or `--ignore-running` anew, as `rave job start` does; the failed job's own choice is not kept. A session's job is refused (`rave job start --type=rave_session --session=<id>` starts its session again), and so is a job that has not failed. |
| `rave job delete <job>...` | Deletes the job's folder and, for a session job, the session's folder and its `Session-<id>/` log folder. A job that is queued, starting, running or stopping is refused: stop it first. |
| `rave job sweep [--max-days=<n>] [--keep-days=<n>]` | Stops sessions that ran more than `--max-days` days (2 by default) and deletes the folders of ended jobs, and the old `Session-*` log folders no job owns, whose newest change is more than `--keep-days` days old (30 by default). 0 means never. |
| `rave status [--json]` | The RAVE sessions and the jobs in one call: two lines (`Sessions:` and `Jobs:`, each with its counts), or with `--json` an object with `sessions` and `jobs`, all of them. The Django launcher (launcher 2: `inst/launcher2/` of ravemanager, started by `ravemanager::start_launcher2()`) polls it. |
| `rave profile list [--json]` | Lists the application's profiles and the account's own: name, kind, whether the account can write it, and its path. |
| `rave profile show <profile> [--json]` | Prints the profile's label, its path and each field; an editable field is marked, with its description and, for R's three folders, what an empty line means (`When empty: <folder>`; in JSON each field has `default`, `""` for a field without one). With `--json`, also `templates` (the template brains installed with RAVE, which `threeBrain/template_subject` may name) and `folders` (`user` and `application`: where a copy may go, each with `path` and `writable`). |
| `rave profile check <profile> [<field>=<value>...] [--json]` | Says what problems the profile has with those changes applied, saving nothing; exit status 1 when there are any. |
| `rave profile set <profile> <field>=<value>... [--as=<name> [--to=user\|application] [--overwrite]] [--json]` | Saves the changes in the profile's own file, an application profile's in `/Applications/rave/profiles` too, when the account can write it (else it says to save a copy). With `--as=<name>` (Save As) it saves a copy with the changes instead, even with none: a new profile among the account's own, or with `--to=application` among the application's (written with mode 0664, as the installer's, so the administrators can change it). A name taken in that folder (case ignored; the installer's is `default`) is refused unless `--overwrite` is given, and a file there that is not a profile (`additions.dcf`) is never replaced. Writes nothing when problems remain; a replaced file keeps its mode. The fields that can change: `paths/data`, `paths/raw`, `paths/bids` and `threeBrain/template_subject` in every profile, and in the account's own also `paths/library`, `paths/pandoc`, `paths/conda_env`, `paths/r_user_data`, `paths/r_user_config` and `paths/r_user_cache`; a field that is emptied stays in the file as an empty line. The launcher's "New profile" saves a copy of the pkg's profile this way (`rave profile set <the pkg's profile> --as=<name>`), so a new profile starts as the administrator's version, or imports a profile file (below). |
| `rave profile import <file> [--name=<name>] [--to=user\|application] [<field>=<value>...] [--json]` | Saves a profile file, with the changes, as a new profile among the account's own, or with `--to=application` among the application's; the name is the file's (letters, digits, `.`, `_` and `-`) unless `--name` gives one. Writes nothing when the name is taken in that folder or problems remain. |
| `rave profile vanilla [--overwrite] [--dry-run] [--json]` | Any account; refuses `sudo`. For an account that has a RAVE installed without the pkg: writes the profile `local.dcf` among the account's own (a file that is there is kept, unless `--overwrite`) and copies the template models that the account has and the shared folder lacks into `UserPreferences/shared/data` (see "A profile for the account's own RAVE"). `--dry-run` only says what it would write and copy. With `--json`: `found`, `library`, `searched`, `path`, `saved`, `kept`, `dry_run`, `problems`, `fields` (the profile's record), `shared_data`, `copies` (an array of `kind`, `name`, `from`, `to` and `state`) and `notes`. Exit status 0 when the account has its profile (written or kept, or a dry run would write it), 1 when no such RAVE was found or its library can't be a profile's. The pkg's profile is read, not applied. |
| `rave info [--json]` | Shows this installation: the account, the build (`BUILD`: its id, R version and date, and the versions of Python, Node.js, pandoc and Miniforge in it; `UPDATED`: when, by whom and how it last changed), its age, the Python of the profile in use, the folders with the profile in use and the installer's, this Mac's addresses and the build's sessions in every account. A value that is not known is empty (`""` in JSON). |
| `rave package list [--python]` | Lists the R packages installed in the profile's library, or with `--python` the Python packages of its Python environment, with the installer of each (conda, pip). |
| `rave package missing` | Lists the R packages that are missing, so they can be installed again after a change. |
| `rave module list` | Lists the RAVE modules. |
| `rave module show <module>` | Shows one module. |
| `rave template list` | Lists the brain templates RAVE offers and the installed ones: threeBrain's template brains in the shared template folder (its folders that hold `mri` or `surf`, so not `__MACOSX`, `templates` or `prototypes`), with the profile's default, and the ANTs templates (`ants-<name>`) in `R/rpyANTs/templates` of the profile's R data folder. |
| `rave subject samples` | Lists the sample subjects. |
| `rave snippets status` | Shows the state of the RAVE snippets: the profile's snippet folder (in the R cache folder the profile has, `profile_targets()`), and whether it links to the shared one. |
| `rave session delete <id> [--json]` | Deletes one session that neither runs nor starts: its folder in the runtime folder, its `Session-<id>/` log folder and the job that owns it. A session that runs or starts, or whose job is queued, starting, running or stopping, is refused (`<id> is <status>: stop it before you delete it.`), as is an id no session list shows (`rave session delete: no session <id>`): the text on standard error, exit status 1. With `--json` a deleted session prints `{"session": "<id>", "deleted": true}`. |
| `rave comment edit <comment folder> --input=<json file> [--json]` | Changes the text (`comment`) and the tags (`tags`, an array) of a comment a RAVE module saved; what the input leaves out stays. shidashi's own store writes it (`shidashi::comment_store()`: `meta.json`, `context.md` and the session's `tags.json`), so the build needs shidashi 0.3.1.3 or newer; an older one is told to update RAVE. What a person typed comes in a JSON file, never on the command line. The work is R's (`R/cli-comments.R`); the profile is read, not applied. |
| `rave comment reply <comment folder> --input=<json file> [--json]` | Adds a reply (`author`, `text`) to a comment, or with `id` changes the text of that reply, which only its author may. The replies are in `replies.json` in the comment's folder: `{"replies": [{id, author, created_at, updated_at, text}]}`, oldest first, written under a lock through a temporary file. |
| `rave comment settings --session-path=<session folder> <comment folder>... [--json]` | Saves beside each comment the settings of the pipeline of the module it was made in, as the pipeline gives them: `ravepipeline::pipeline_from_path(<session folder>/modules/<module>)$get_settings()`, which also reads the values the module keeps in its `data/` folder (a placeholder such as `${EXTDATA-SETTINGS\|localization_list\|json}` in `settings.yaml`). They go to `pipeline-settings.rds`, with the pipeline's name and version (its `DESCRIPTION`) as the attributes `pipeline_name` and `pipeline_version`; a comment without `pipeline-settings.yaml` also gets the module's `settings.yaml` there. A module has a pipeline when its folder has `make-main.R` and `make-<pipeline>.R`, the pipeline being the comment's `pipeline_name`, else the module's id; a module without one (epoch_generator, say) gets nothing. A comment that fails never stops the others; the exit status is then 1. With `--json`: `{"comments": [{folder, id, module, pipeline, version, error}]}` (`pipeline` and `version` are null without a pipeline). The launcher runs it for its comments (see Comments in the launcher). |
| `rave comment apply --session-path=<session folder> <comment folder> [--json]` | Loads the settings the comment was made with (`pipeline-settings.rds` when it is there, as it is; else `pipeline-settings.yaml`, else the copy in `meta.json`, both without the values that only point at a file of the module's `data/` folder: `${EXTDATA-SETTINGS\|...}` and `$extdata...`) into `<session folder>/modules/<module>` with the pipeline's own `set_settings()`. It refuses when ravepipeline did not open that very folder (it opens the installed pipeline of the same name for a folder that is not a pipeline). A session job with `--from-comment` runs it. |
| `rave comment report --output=<folder> --input=<json file> [--json]` | One report of several comments (`comments`, an array of comment folders, in order; `title` and `by` are optional): `<folder>/report.md`, the pictures it shows in `<folder>/report_images/`, and `<folder>/report.html`, one file that needs no other (rmarkdown with the profile's pandoc). Every text a person typed is escaped, so none of it is read as Markdown or HTML. |
| `rave --log <file> <command> [args]` | `--log` comes before the command and may be combined with `--profile`. Appends to `<file>` (its folder is made) the lines `# command: rave <args>`, `# profile: <path or installer>`, `# account: <user>`, `# build: <BuildId>`, `# pid: <the wrapper's pid>` and `# started: <iso>`; runs the same script without `--log` as a child, with standard output and error appended; then `# finished <iso>, exit status <n>, <s> s`. The exit status is the command's. `start` is the exception: it `exec`s after the header (no footer), so the logged pid is R's, which carries `rave-pkg-start:<BuildId>`. |
| anything else | Prints the usage; exit status 1. |

Commands that list or show things take `--json`: `--json` gives the output for programs, which
read it instead of the lines made for people (`rave job list --json`, `rave session list --json`,
`rave status --json`, `rave profile list --json`, and so on).

### The `rave job` command

A job is detached work with an id, `job-<yymmdd>-<HHMMSS>-<4 of A-Z and 0-9>`, that runs
after the command that started it returns. Nothing runs in the background to keep a job's
status up to date: every read works the status out again, from the job's record, the
process table and, for a session, the session's own record and port.

- `rave job start --type=rave_session --wait` prints the job's id, then `<job> runs at <url>`
  once the session answers (exit status 0); `rave job list --json` then has the job with
  the status `running`.
- The job's folder is `~/Library/Logs/RAVE/Jobs/<job>/`: `job.dcf` (its record), `args`
  (the `rave` words it runs, one per line), `runner.log` (the runner that waits for the
  queue and starts the work: its own output), `start.log` (a queued job's "Waiting for
  <job> to end." lines; for a session job made from a comment, the log of its `rave session new` and
  `rave comment apply`) and `output.log` (what the
  work printed, between a header and a footer). A session job's session lives in its own
  `Session-<id>/` folders; `rave job delete` removes those too.
- The status is one of:

  | Status | Meaning |
  | --- | --- |
  | `queued` | waits for the jobs ahead of it (see the queue below) |
  | `starting` | a session's runner has begun, until the session answers (the other types never show it: they are `queued` until their command starts) |
  | `running` | the work runs; for a session, the session answers on its port |
  | `stopping` | a stop was asked, and a process of the job still lives |
  | `stopped` | it was stopped |
  | `done` | it ended with exit status 0 |
  | `failed` | it ended with another exit status, or never got to run; `error` says why: for a command that ended with another exit status, its last message and the status, `<message> (exit status <n>)` |

- The queue: every type but `rave_session` changes the library, the Python environment,
  the subjects or the snippets, so such a job waits (`queued`) until every live job of
  those types made before it has ended, and they run one at a time in the order they were
  made. Sessions never wait.
- `rave job stop` stops a job's own processes only (found by the texts of their command
  lines, never by the id alone); a running `install` or `update` needs `--force`.
- `rave job sweep` has two limits, in days: `--max-days` (2) stops a session that has run
  longer, and `--keep-days` (30) deletes the folders of jobs that ended longer ago.
  0 turns a limit off. The Django launcher runs it; it can also be run by hand.
- The commands read and write the account's own `~/Library/Logs/RAVE`, and the session
  folders in the profile's runtime folder (`/tmp/tmp-rave-cache-<user_md5>/sessions/`): a
  session job's `rave start --new-session` (for a session made from a comment, its `rave session new`)
  makes one, and `rave job delete` and `rave session
  delete` remove it.

Shared and own targets: `install` and `update` first ask, in an R process of their own,
where the profile installs: `ravemanager:::pkg_install_targets()` prints
`RAVE_TARGET_LIBRARY=<path>`, `RAVE_TARGET_PYTHON=<path, or nothing>` and
`RAVE_TARGET_END`, with links resolved. A profile with problems stops the command there
(R's error, then `rave <command>: RAVE's profile could not be read.`), and so does, for
`install` with `py-` or `pip-` names, a profile without a Python environment (the
`configure python` message). The library is shared when it is `<build>/library`, the Python
environment when it is under `<root>/ExternBin/conda`: every account uses them. A command
that changes a shared target needs write access to `<build>/library` (admins), refuses while a RAVE of this build runs in any account, and
records the change afterwards (below). A profile's own library or Python environment needs
only an account that can write to it, and the command refuses only while a RAVE of this
build runs in this account (`pgrep -U <uid>`); it records nothing, and R's-library copy of
ravemanager is not refreshed. `install` with names for both kinds gets the checks of both.
Installing into the profile's own targets is the maintainer's decision; the checks for
them are implementation choices (open to change).

While RAVE runs: the check for a running RAVE comes last, after the administrator and
write checks, so nothing is stopped for a command that is refused anyway
(`check_running()`). Two options of `install` and `update` change what it does (the
maintainer's decision, 2026-12-23):

- `--stop-running` stops the RAVEs the check found, each with the processes it started,
  then goes on. The work is `ravemanager:::stop_build_sessions(<BuildId>, everyone = )`
  in an R process of its own (`--no-init-file`): it finds the processes with
  `rave-pkg-start:<BuildId>` (every account's for a shared target, this account's for a
  profile's own), leaves out the workers a session forked (they go with their session),
  and stops them as `rave session stop` does (`stop_session_processes()`: TERM to the
  session's processes and the groups they lead, one wait of up to 10 s, then KILL). It
  prints `Stopped RAVE (process <pid>)` for each. A session job stopped this way reads
  `stopped`. A RAVE in another account is not signalled unless the command runs as root
  (no one else can); R says `Could not stop RAVE (process <pid>, account <user>)`, and
  the command then fails, since the check still finds it.
- `--ignore-running` goes on while RAVE runs. On macOS and Linux a library file can be
  replaced while a process has it loaded, so the running RAVE keeps what it has loaded;
  the done message says that open sessions keep the old packages until restarted. On
  Windows the file is locked and the change would fail part way, so the option is
  refused there: by the front on Windows (`CAN_IGNORE_RUNNING` in its `system.py`), and by
  `rave job start` when R's `.Platform$OS.type` is `windows`.
- With both, the RAVEs that can be stopped are stopped, and what still runs is ignored.

The launcher asks the same question: a job that changes packages (Update RAVE, the two
install forms and Reinstall of Configuration, and those types of New job) posts to
`/configuration/run/`; while any session of any person is running or starting, the
answer without the field `running` is 409 `{error, running, choices}` and nothing
starts. The page then shows the dialog "RAVE is running" (Stop them and go on, Go on
without stopping, Cancel) and posts again with `running=stop` or `running=ignore`,
which become `--stop-running` or `--ignore-running` of `rave job start`. On Windows the
choices leave out `ignore`.

`install` and `update` also carry `# rave-pkg-change:<BuildId>` in their R code. After a
success, a separate R call writes `<build>/UPDATED` (`write_updated_record()`, change
`rave install r-foo ...` with the names that went to shared targets, or `rave update`) and,
for `install`, adds those names as given to `<root>/profiles/additions.dcf`
(`record_additions()`). A failure there is a warning
(`RAVE is updated, but the change could not be recorded ...`), not a failure.

`rave start` accepts `--session=<id>` (a session id; `rave start --session <id>` too): the
launcher passes `session = <id>, new = FALSE` to `rave::start_rave()`. With `--new-session`
as well, it first makes a new session with that id, `ravedash::new_session(session_id = <id>)`,
which refuses an id that a session has already, and then opens it the same way. A session
job's runner makes the id and starts a new session so, which starts R once. A session made
from a comment is made by `rave session new` instead, because `rave comment apply` writes
into its folder before RAVE starts.

Messages:

- `--profile` with no file after it, an empty one, or an option in its place (as in
  `rave start --profile --no-browser`):
  `rave: --profile needs a profile file after it.`
- `--profile` naming something that isn't a file (`<path>` is the absolute path):
  `rave: no profile file at <path>.`
- R's minor isn't `RMinor`:
  `RAVE build <BuildId> needs R <RMinor>, but this Mac has R <x.y>. Run the RAVE installer again; it installs R <RMinor>.`
- No R: `R is not installed. Run the RAVE installer again; it installs R <RMinor>.`
- The library lacks `ravemanager`, `rave` or `docopt`:
  `RAVE build <BuildId> is incomplete. Run the RAVE installer again.`
- `start`, `run`, `install`, `update`, `configure python`, `session new`,
  `session stop`, `template add`, `snippets update`, `snippets use-shared`, `subject` or a
  command R's `cli_command()` runs (see "Around every command") under `sudo`:
  `RAVE doesn't run under sudo: files it saves in your home folder would belong to another account, and your own RAVE could not change them. Run it without sudo: rave <command>`
  `<command>` is the command as given, as in the other messages (for example
  `rave start --no-browser`).
- `install` or `update` of a shared target when `<build>/library` isn't writable:
  `Changing RAVE's packages changes RAVE for every account on this Mac, so it needs an administrator. Ask an administrator to run: rave <command>`
  `<command>` is `update`, or `install` followed by its arguments as given, joined by
  single spaces (for example `rave install r-praise r-foo`), here and in the messages
  below.
- `install` or `update` while a RAVE of this build runs (a process with
  `rave-pkg-start:<BuildId>` among its arguments: in any account for a shared target, in
  this account for a profile's own library or Python environment), without
  `--stop-running` or `--ignore-running`:
  `RAVE is running (process <pids>). Add --stop-running to stop it first, or --ignore-running to go on while it runs (open sessions keep the old packages until restarted): rave <command> --stop-running`
- `install` or `update` with `--stop-running` (and no `--ignore-running`) when a RAVE
  still runs after the stop:
  `Could not stop RAVE (process <pids>): it may run in another account. Quit RAVE there, or add --ignore-running: rave <command> --ignore-running`
- `install` or `update` with `--ignore-running` on Windows:
  `--ignore-running is not available on Windows: a package that a running RAVE has loaded cannot be replaced there. Use --stop-running.`
- `install` or `update` of a profile's own library or Python environment that the account
  can't write to (`Python environment` in place of `R library` for the environment):
  `This account cannot write to the profile's R library, <path>. Use a profile whose R library is your own, or ask whoever owns it to run: rave <command>`
- `install` or `update` when the profile can't be used (after R's error):
  `rave install: RAVE's profile could not be read.` (`rave update:` for update)
- `install py-<name>` or `pip-<name>` when the profile has no Python environment: the
  message of `configure python` below, and nothing is installed or recorded.
- `configure python` without the installer's Python (`ExternBin/conda` holds no
  `condabin/conda`, or the environment folder is missing):
  `Python for RAVE isn't installed. Run the RAVE installer again and keep "Python for RAVE" ticked.`
- `configure python` when a package the installer's Python ships can't be imported
  (`<packages>` as `validate_python()` names them, joined by `, `):
  `Python for RAVE is incomplete: <packages> cannot be imported. Run the RAVE installer again.`
- `run` when R stops before the end of the variables (R's own error comes first, for
  example the profile's problems):
  `rave run: RAVE's profile could not be applied.`
- `run` when no program of that name is on `PATH` (with `paths/bin` first); exit status
  127, as in shells:
  `rave run: <program>: command not found`
- After `install` or `update` of a shared target:
  `Done. Every account on this Mac now uses the updated packages; RAVE sessions already open keep the old ones until restarted.`
- After `install` or `update` of a profile's own targets only:
  `Done. RAVE started with this profile now uses the updated packages; RAVE sessions already open keep the old ones until restarted.`

The refusals change nothing. Refusing while RAVE runs and requiring write access to the
library (which means admins for `<build>/library`) are implementation choices (open to
change); see decisions 6 and 14. Refusing `sudo` is the maintainer's decision (decision 6).

Other messages:

- `R could not run. Run the RAVE installer again; it installs R <RMinor>.` (the R-minor
  probe printed no version);
- `Could not install the R packages. Check the names and your internet connection.`;
- `rave install` with `py-` or `pip-` names that fail:
  `rave install <names> failed. Check the package names and your internet connection.`;
- `rave template add`, `snippets update`, `snippets use-shared`, `subject install` and
  `subject openneuro` that fail: `rave <command and its names> failed. Check the names and
  your internet connection.` (after R's own error; for `snippets use-shared`, which needs
  no internet, that error is the one that says what is wrong);
- `rave launcher` with `--profile`: `rave launcher does not take --profile; choose profiles inside the launcher.` (exit status 1); without the environment's Python (`<root>/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python`): `Python for RAVE isn't installed. Run the RAVE installer again.` (exit status 1);
- `rave session stop`: `rave session stop: \`<text>\` is not a session id.` (exit status 1),
  `rave session stop: no session <id>` (no record of it; exit status 1),
  `<id> is not running` (the session has ended; exit status 0) and
  `Could not stop <id> (process <pid>)` (exit status 1); `--all` prints
  `No running sessions.` when there is none, and for a session that no record names
  `Stopped RAVE (process <pid>)` or `Could not stop RAVE (process <pid>)` (exit status 1);
- `rave: --log needs a file after it.` and `rave: cannot write to <file>.`;
- `RAVE did not finish updating. Check your internet connection and run rave update again.`;
- `` `r-` needs a package name after it. `` and `Package names start with r-, py- or pip-, as in r-<name>, py-<name> or pip-<name>.` (`py-` and `pip-` are refused alike when empty);
- `Python for RAVE isn't installed: <root>/ExternBin/conda/bin/python is missing. Run the RAVE installer again.`
  (the launcher file, before the front starts);
- `Could not find the RAVE build of <path>.` (the launcher file's own path can't be resolved);
- a missing `BUILD`, or one without `BuildId` or `RMinor`, gives the "incomplete" message
  with the build folder's name (for example `r4.6`) in place of the id;
- `RAVE is updated, but the copy of ravemanager in R's library could not be replaced: <path>`
  (a warning: the update still counts as done).

Every message is printed alone on its line, on stderr, and the command exits with status 1
(except that last warning, and `rave run`'s "command not found", which exits 127).

Order of checks: `--profile` and `--log` first (a profile that is not a file stops the
command; with `--log`, the header is written and the command runs as a child, which does
the rest); then usage and name errors, so `rave install --help`, `rave run --help`, a bare
`rave run` and `rave session stop <not an id>` need no R; then,
for `start`, `run`, `install`, `update`, `configure python`, `session new`,
`session stop`, `template add`, `snippets update`, `snippets use-shared` and `subject`, the
`sudo` check (for the commands R's `cli_command()` runs too); then
the R checks; then, for `install` and `update`, the targets probe, then for a shared target the
writable-library check and
the running check, and for a profile's own target the writable check and this account's
running check. `rave run` then reads the
profile's variables, and only then looks for the program. An unknown command goes to
`cli_command()`, after the `sudo` check and the R checks, and gets the usage (exit status
1). `rave launcher` refuses `--profile` and unknown options before `sudo` and the R checks; `rave job log` skips the checks.

Keep-awake is off by default (2026-12-30, on every system). With `RAVE_KEEP_AWAKE=1` set,
`install`, `update` and the content commands (`template add`, `snippets update`, `snippets
use-shared`, `subject install` and `subject openneuro`) run their R under
`/usr/bin/caffeinate -i`, so the Mac doesn't sleep during a long install or download
(Windows: `SetThreadExecutionState`; Linux: `systemd-inhibit --what=idle:sleep`, which
works only in a login session). All but the first R process of `update` (the ravemanager
check) also set `RETICULATE_USE_MANAGED_VENV=no`, as Homebrew's script does. `start` and
the `session` commands never keep the computer awake: the Mac may sleep while RAVE runs.

Refreshing R's-library copy: the build's ravemanager is copied to
`<R library>/.ravemanager-new-<pid>`, the marker `RAVE-INSTALLER` gets this build's id, the
copy is made group-writable, and it replaces the old copy with `mv` (the old copy is put
back if that fails). The copy belongs to the admin who ran `rave update`, not to root.

Known limits:

- The running check is `pgrep -f "rave-pkg-start:<BuildId>"`. macOS `pgrep` skips its own
  ancestors, so a RAVE that itself runs `rave install` or `rave update` (for example
  through `system()`) isn't found. The build id is matched as a pattern, so `2026.12.1`
  also matches `2026.12.10`; that is harmless while only one build is installed. Run by
  an admin who isn't root, `pgrep -f` still sees other accounts' processes.
- When `pgrep` fails or is missing (on Linux it comes with the Ubuntu package procps),
  `install` and `update` stop with `rave <command>: could not find out whether RAVE is
  running, because pgrep did not work.`, because going on could change packages under a
  running RAVE. With `--ignore-running` and without `--stop-running`, they go on whether
  RAVE runs or not, so a failed check only prints these words as a warning (followed by
  `rave <command> goes on, as --ignore-running asks.`).
- The running check finds only RAVEs started by `rave start` or the app. An R session
  that uses RAVE's library without them (plain R or RStudio after
  `ravemanager::use_profile(...)`, then `rave::start_rave()` or any script that loads
  RAVE's packages) carries no marker, so `rave install` and `rave update` go ahead while it
  runs and can replace packages it has loaded; it may then fail or crash until restarted.
  Quit such sessions before installing or updating. `--stop-running` does not stop them
  either.
- A RAVE that keeps running through an install or update (`--ignore-running`, or one
  without the marker) keeps the compiled code and the R objects it has loaded. What it
  has not loaded yet comes from the changed library: a package it attaches later, or a
  function of a loaded package that R reads from the package's lazy-load file at first
  use. Such a call can fail (for example "lazy-load database is corrupt") until the
  session is restarted. This was not reproduced with a live session.
- The launcher asks about running sessions from its own table (the sessions of `rave
  status`), not from the processes: a RAVE it does not list (for example one in another
  account) is found only by the job's own `rave install` or `rave update`, and the job
  then fails with the refusal above.
- `--stop-running` stops the RAVEs that run when the check looks. A session that is
  still starting then (its job's runner has not spawned `rave start` yet), or one started
  while the packages change, is not stopped: nothing keeps RAVE from starting during an
  install or update, except RAVE.app's own wait for `rave-pkg-change:<BuildId>`.
- The `sudo` check looks only at `SUDO_USER`. A script that runs `rave` through
  `sudo -u <user>` (a common way for MDM scripts to act as the logged-in user) is refused
  too; such a script can use `su -l <user> -c '...'`, whose login environment has no
  `SUDO_USER`. Root without `sudo` is not refused.
- An account whose `~/.Renviron` sets `R_LIBS` and whose `~/.Rprofile` loads an older
  ravemanager (as the `use_profile()` example in `R/profiles.R` suggests) gets an R error
  ("object 'pkg_profile_path' not found") instead of the warning about packages loaded
  before the profile: the older namespace is already loaded, and the front's `.libPaths()`
  line can't replace it.
- Under `rave run`, a plain `R` or `Rscript` reads `~/.Renviron`, which overrides the
  variables `rave run` set. An account whose `~/.Renviron` sets `R_LIBS` gets its own
  library before RAVE's, and one that also sets `R_LIBS_USER` loses RAVE's library, so
  that R may load other copies of RAVE's packages, or none. `rave start` doesn't have
  this limit: it writes RAVE's library into its R code. `rave run Rscript --no-environ ...`
  skips `~/.Renviron` (checked with R 4.6).

### The app: `/Applications/RAVE.app`

- The same name for every build (decision 8). Bundle id `org.rave-ieeg.RAVE`; its version
  (`CFBundleShortVersionString` and `CFBundleVersion`) is the build id, and
  `LSMinimumSystemVersion` is the R pkg's minimum macOS. Stage `sign` signs it with
  Developer ID Application (hardened runtime); it is notarized with the pkg.
- It is a Swift app (`installer/macos/app/RAVE.swift` for the window, menus and dialogs,
  `installer/macos/app/Launcher.swift` for starting and stopping the launcher), compiled
  by `swiftc` in stage `app`. It starts `rave launcher --no-browser --exit-on-restart`,
  and shows launcher 2's page in a window of its own (a `WKWebView`) instead of in the
  browser. Links to other sites and to a session open in the default browser.
- When the user opens it, the window says "Starting RAVE" until the launcher's page
  answers (up to 180 s), then shows the page. The launcher's output goes to its log,
  `~/Library/Logs/RAVE/Launcher/launcher.log`, where the app adds its own lines, which
  start with `# RAVE.app`. The page's address is the `URL: ` line the launcher prints
  there (or its `launcher.dcf`); as the commands the launcher runs write into that log
  too, the app takes only a loopback address (`127.0.0.1`, `localhost` or `::1`).
- `rave launcher` writes R's pid into `launcher.dcf` with `# rave-pkg-launcher:<BuildId>` on R's command line, so RAVE.app owns the launcher it starts, adopts an already-running one of this build, stops it (with its Python and Caddy children) on quit, and leaves detached RAVE sessions running across a launcher restart.
- With the window open, closing it or quitting (Cmd+Q, or Quit in the Dock menu) while
  sessions run asks: "Shut down RAVE", "Keep RAVE running in the background" or Cancel.
  The sessions counted are those recorded in the account, of any build, and those this
  installation started without a record, such as one started in Terminal (found as `rave
  session stop --all` finds them, not counting the workers they forked; when `rave` is
  missing the app cannot tell the root and counts only the recorded ones); the number in
  the dialog counts both. "Keep ..." closes the window; the app stays in the Dock. With
  neither kind running, it shuts down at once.
- In the background (the window closed), Quit in the Dock menu stops every session and the
  launcher without asking. Logging out, restarting and shutting down the Mac do the same,
  window or not.
- Shut down waits while an install or update of RAVE runs (`rave-pkg-change:<BuildId>` on
  a process), then stops the sessions (`rave session stop --all`, for up to 2 minutes:
  those recorded in the account, of any build, and those this installation started
  without a record, such as one started in Terminal, each with the processes it
  started), then the launcher, which stops the downloads it runs, and
  quits. Sessions that RAVE did not start (from an R console) are left alone. When that
  command fails, does not end in time, or `rave` is missing, the app stops the account's
  sessions of any build itself (those of the `Session-<id>/server.dcf` records whose
  process has `rave-pkg-start:`, and those this installation started without a record,
  which the app finds by the rule of `rave session stop --all`: the account's processes
  whose command line has `rave-pkg-start:` and `"<root>/`, less the workers they forked;
  when `rave` is missing the app cannot tell the root, so it finds only the recorded ones),
  each with the processes it started, taken as `rave session stop` takes them from one
  snapshot of the processes (never the app, its parents or its process group): TERM to
  each of them and to the process groups they lead, then, once the sessions have ended or
  after 10 s, KILL to those that still run with the same pid and start time; `launcher.log` gets a line for each session
  with how many processes and groups it took (a session without a record is named
  `session without a record (process <pid>)`). The "Shutting down RAVE" window says which
  step runs ("Waiting for an install or update of RAVE to finish.", "Stopping the RAVE
  sessions.", "Stopping the launcher."), also when it opens late, after a Dock Quit in the
  background.
- The Dock menu lists the recorded sessions that run, of every build (a click opens one in
  the browser; a session without a record has no address to open), then "Open RAVE
  Window".
- When the user clicks Restart in Admin Tools (or after an install or update), the
  launcher exits with status 75; the app shows "Starting RAVE again", starts the launcher
  again and reloads the page (including when `Port` changed).
- When the launcher fails or ends, an alert shows the end of `launcher.log`, with the
  buttons "Try Again", "Start RAVE without the launcher" and "Quit". "Start RAVE without
  the launcher" runs the helper `Contents/Resources/rave-app.sh`
  (`installer/macos/app/rave-app.sh`): it starts `rave start --no-browser` on the first
  free port from 8788, waits until the port answers, opens the browser, shows the start's
  warnings, and quits the app once that RAVE has stopped. That RAVE leads a process group
  of its own (the helper starts it with bash job control, `set -m`), as a session the
  launcher starts does, so a stop takes what it leaves in that group, such as a parallel
  worker whose parent has ended: `rave session stop`, and the helper's `stop` that Shut
  down runs (TERM to the R process, its descendants and the process groups they lead;
  then, once they have ended or after 10 s, KILL to those that still run and to what is
  left of those groups).
- The window's size (`WindowWidth`, `WindowHeight`) is read from
  `~/Library/Application Support/RAVE/LauncherApp/user-settings.dcf`, which the old
  launcher wrote; the app only reads it.
  The window offers folder and file pickers to the launcher's page (a bridge for the
  choose-folder and choose-file buttons).
- The `Info.plist` is written by stage `app`, with `NSAllowsLocalNetworking` so the window
  can load the launcher's page over HTTP on `127.0.0.1`. The icon is RAVE's logo,
  `installer/rave-logo.icns`.
- The log files and the helper's files are implementation choices (open to change). For
  tests, `RAVE_APP_RAVE` replaces the `rave` command and `RAVE_APP_PORT` the first port
  tried by the helper.

### Session limit in the launcher

Admin Tools, Launcher settings, has two settings (2026-12-30, on every system), read from
`settings.dcf` at each start, so a change needs no restart:

- `SessionLimit`: how many sessions each launcher user may run at once; default 4, and 0
  means no limit. It counts the user's running and starting sessions that have a job; a
  session counts for the owner of its job.
- `SessionLimitAction`: `stop-oldest` (default) or `refuse`. With `stop-oldest`, the new
  session starts first; then the launcher stops the user's sessions with the earliest
  launch time (the `Started` field that R writes at every start, not the creation time)
  until the user is back at the limit, and tells that user "<session> was stopped by the
  session limit." A session that is still starting is never stopped. With `refuse`, a
  start at the limit is refused, and nothing is stopped (the remote API answers 409).

The limit applies to New session, start again, Reproduce on the Comments page and the
remote API (`inst/launcher2/launcher/limits.py`). A lowered limit applies at the user's next
start; it stops nothing by itself.

### HTTPS for the launcher

Caddy (the optional component `org.rave-ieeg.rave.caddy`, ticked by default) lets each
account's launcher (launcher 2, `inst/launcher2/`) serve its pages and RAVE sessions over
HTTPS beside HTTP. Caddy, a child of the launcher, ends TLS on `HttpsPort` (`8443` by
default; `443` is also allowed so the URL omits the port, requiring `Host: 0.0.0.0` or `::`
on macOS, as well as `1024`-`65535`) and passes requests to the launcher's own port on
`127.0.0.1` (or, for `/s/<session-id>/`, straight to that session's loopback port after
checking `/_session-auth/<session-id>/` with Django, with no Caddy reload). The launcher
trusts the forwarded headers only from `127.0.0.1`.

- Off by default: `settings.dcf` defaults to `HTTPS: no`, so a first start makes no network
  request (some browsers' Secure DNS blocks private-network DNS names). Turning `HTTPS` on
  in Admin Tools (or setting `HTTPS: auto` in `settings.dcf`) asks `https://cert.dipterix.org`
  for a certificate. The launcher makes an ECDSA P-256 key with macOS's
  `/usr/bin/openssl`, and the key never leaves the Mac. It sends a certificate request,
  its install id and secret (from `<launcher home>/tls/identity.dcf`), and the private IPv4
  address of the default route's interface (or `Host`, when that is a private address).
  The service points `<id>.local.dipterix.org` at that address (Cloudflare DNS) and gets a
  Let's Encrypt certificate for the name, through a DNS-01 challenge.
- When it works, the launcher writes `HTTPS: yes`, starts Caddy, and gives the HTTPS
  address on its console and in a notification. When it fails (no internet, no private
  address, a refusal), it writes `HTTPS: no` and keeps the reason in `identity.dcf`;
  Admin Tools, Launcher settings, shows the reason and can request a certificate again.
  The launcher never retries by itself. Without Caddy, it asks nothing, and `HTTPS` stays
  `auto` until a start that has Caddy.
- What becomes public (only when enabled): the name `<id>.local.dipterix.org` and the Mac's
  private network address, in public DNS, and the name in Certificate Transparency logs.
  Leaving `HTTPS: no` (the default) or leaving Caddy out of the install avoids this.
- Caddy follows the launcher's `Host`: with `127.0.0.1` (the default) the launcher serves
  only this Mac, Caddy does not start, and Admin Tools says so; with `0.0.0.0` or one of
  the Mac's addresses, Caddy listens there on `HttpsPort`.
- HTTP goes to HTTPS: while Caddy runs and the name resolves to the Mac, a page that a
  browser on another computer opens at the HTTP address is sent to the same page at
  `https://<id>.local.dipterix.org:<HttpsPort>/` (302). The Mac's own `127.0.0.1` stays on
  HTTP (that traffic never leaves the Mac, and RAVE's app window loads it); the launcher
  opens its HTTPS address in the browser at start when the name resolves.
- Renewal: the launcher's 10-minute sweep renews a certificate with less than a third of
  its lifetime left, with a new key and the same name. A failure keeps the working
  certificate, and the next try is 6 hours later. When the Mac's address changes, the
  sweep points the name at the new one (`/update-ip`).
- Limits: Let's Encrypt issues at most 50 new certificates a week for all of
  `dipterix.org` (renewals of the same name don't count), and at most 5 a week for one
  name. Past them, new launchers serve HTTP only until someone requests again from Admin
  Tools.
- DNS rebinding protection: some routers and DNS resolvers drop answers that point at a
  private address. There the name doesn't resolve; the launcher's console and Admin
  Tools say so, and the HTTP address keeps working.
- Files, in `<launcher home>/tls/`: `identity.dcf` (`Secret`, `InstallId`, `Name`,
  `Address`, `LastError`, `LastTry`), `key.pem`, `cert.pem`, `caddy.json`, `caddy.log`,
  `caddy.pid`, and Caddy's own folders under `caddy/`.
- The launcher runs the Caddy that `RAVE_LAUNCHER2_CADDY` names, which
  `ravemanager::start_launcher2()` sets to `/Applications/rave/ExternBin/caddy/caddy` when
  it exists, else to the `caddy` on `PATH`.

### Comments in the launcher

The launcher's Comments page lists the comments that RAVE's modules save (shidashi's
commenting), so they can be read, answered and reused after the session that made them is
gone.

- Where it looks: `~/Library/Application Support/RAVE/comments`, where a pkg profile's
  `paths/comments` sends the comments of the launcher's sessions, and
  `~/rave_data/comment_dir`, where RAVE started outside the launcher saves them. The
  environment variables `RAVE_LAUNCHER2_COMMENTS` and `RAVE_LAUNCHER2_VANILLA_COMMENTS`
  name other folders (for tests and checks). A profile whose `paths/comments` was changed
  by hand saves elsewhere, and those comments are not listed.
- The index: one row a comment in the launcher's database (`Comment`: which of the two
  folders, `<session id>/<comment id>` below it, owner, group, author, time, tags, subject,
  module, the first 300 characters of the text, counts, and the name and version of the
  module's pipeline, which the page does not show). A worker reads the folders when
  the launcher starts and every minute, and Update on the page reads them at once; it
  opens a comment's record only when the record or its replies changed. The table, its
  filters and "Select all" read the index only; a comment's files are opened for the
  panel of that one comment. A folder that cannot be listed keeps its rows.
- Comments saved in a session's folder: a RAVE session that was given no comment folder
  (with an older ravedash) saves its comments in `<session folder>/comments/`, which may
  be a temporary folder that a restart clears. The worker copies those of the sessions in
  the RAVE Sessions table whose folder is there to
  `~/Library/Application Support/RAVE/comments/<session id>/<comment id>`: when the
  launcher starts, every minute, at Update, after the launcher stops a session and before
  it deletes one. A comment without a copy is copied whole (into a hidden folder first, so
  that half a copy is never listed). One whose record (`meta.json`) changed in the session
  since its last copy is copied over its copy, which keeps its own files (`replies.json`,
  `pipeline-settings.rds`). The record in the session is compared with a fingerprint
  (sha256) of it taken at the last copy and kept in the database (`CommentCopy`), not with
  the copy: an edit made on the page changes only the copy and stays; when both changed,
  RAVE's wins. From then on the copy is the comment: the table lists it once, and replies
  and edits go to it. Copies are never deleted, also not when the comment is deleted in
  RAVE or its session goes. The comments of `~/rave_data/comment_dir` are not copied.
- Pipeline settings: the first time the worker indexes a comment of the launcher's folder
  while its session's folder is there, it runs `rave comment settings` (one run a session,
  stopped after 5 minutes), which saves `pipeline-settings.rds` beside the comment when
  the module has a pipeline; the index keeps the pipeline's name and version (empty
  without a pipeline, or when the session was gone first). A comment whose settings could
  not be saved is tried again at Update, at a stop or delete, and after the launcher
  restarts, not every minute.
- Who sees a comment: the owner of the session it was made in and, when the session
  belongs to a group, the members of that group while it is enabled: the rule of the RAVE
  Sessions table. The owner and the group are copied from the session the first time the
  comment is seen, and stay after the session is deleted. Administrators see every comment
  of the launcher's folder, also those of sessions the launcher never knew; the comments of
  `~/rave_data/comment_dir` show only to the account that runs the launcher.
- Author: the launcher gives the name of the person who started the session to RAVE
  (`RAVE_SESSION_OWNER`), so every comment made in a session carries the starter's name,
  also one that a group member typed there.
- Subject: the subject code that RAVE's subject modules give `shidashi::enable_comments()`
  as the comments' state. Comments of group modules have none.
- The table: 25 rows a page, newest first; filters by day (from, to), tags (a comment must
  carry all the ticked ones) and one subject. The open page draws its table again only at
  Update, a filter or a page change; with no filter set it also does so every minute.
- Archive hides a comment from one person's table (`CommentArchive`, in the database:
  nothing changes on disk or for anyone else); "Show archived" shows them again.
- Edit (the session's owner and the launcher's owner, the account that runs it; no other
  administrator) and replies (anyone who sees the comment; a reply's writer may change it)
  go through `rave comment edit` and
  `rave comment reply`, so shidashi's own code writes the comment's files. A RAVE session
  that is already open shows an edit after it is reloaded.
- Export is a zip of the comments' folders as they are, `<session id>/<comment id>/`
  (those of `~/rave_data/comment_dir` under `vanilla/`). Report runs `rave comment report`
  in the background, one report at a time on a worker of its own (a long report never
  holds up starting or stopping a session), and keeps its files for a day in
  `<launcher home>/comment-reports/<action id>/`; only the person who asked can download
  them.
- Reproduce starts a session job with `--from-comment=<comment folder>` for the person who
  clicked, in the comment's group when they belong to it, else private. The job writes the
  comment's saved pipeline settings (`pipeline-settings.rds` when it is there) into the new
  session's copy of the module, and its
  "runs at" message links to that module. A comment without saved settings cannot be
  reproduced. When the settings cannot be loaded, the job fails and says why; started
  again, its session is an ordinary one.

## Install, replace and uninstall

### Preinstall and postinstall

The build component (`org.rave-ieeg.rave.r<x.y>`) carries a preinstall and a postinstall
(`installer/macos/scripts/build/`), the app component (`org.rave-ieeg.rave.app`) a
preinstall (`installer/macos/scripts/app/preinstall`), and the Python, Node.js and Caddy
components (`org.rave-ieeg.rave.python`, `org.rave-ieeg.rave.nodejs`,
`org.rave-ieeg.rave.caddy`) share a preinstall
and a postinstall (`installer/macos/scripts/externbin/`). Installer runs them as root with
the install location as `$2`, and logs their output to `/var/log/install.log`, one line per
line, as `package_script_service[<pid>]: ./postinstall: RAVE postinstall: ...`. They are
bash 3.2 scripts (the bash macOS ships), with `PATH=/usr/bin:/bin:/usr/sbin:/sbin`. A
full install runs nine of them; the shared data, pandoc and the libraries for compiling
have none.

The components install in `choices-outline` order, so the shared data, pandoc, Python,
Node.js and Caddy are in place before the build's postinstall runs, and the app comes after
it.

Each script ends by logging how long it took (`RAVE postinstall: took 12 s`, `RAVE conda
preinstall: took 0 s`, and so on), from an `EXIT` trap, so the line is there however the
script ends. The reason is Installer's time limit: since macOS 15, Installer kills a
package script that runs longer than its limit (`SIGKILL`; pkgbuild(1),
`BundleInstallScriptTimeout`), 10 minutes unless the package sets another, and the whole
install then fails. RAVE's scripts only move, link and delete files, and set access,
except the last step of the build's postinstall, which may copy an account's template
models and has a time budget of its own (step 10). The
longest is the build's postinstall, whose access step now also walks `ExternBin/conda`
(1.3 GiB in 56,389 files, measured at STOP H). test-install fails when any of the nine
took 5 minutes or more, and so does test-replace for a newer build installed over an older
one, which moves the old Python and Node.js aside and deletes them (see "CI").

Python, Node.js and Caddy preinstall: if `ExternBin/conda` (or `ExternBin/nodejs`, or
`ExternBin/caddy`) exists, it is moved to `ExternBin/.replaced-conda` (or
`.replaced-nodejs`, or `.replaced-caddy`); a leftover from an earlier
failed install is removed first. So the payload lands in an empty folder, as the build's
does: packages an admin added by hand are gone after a newer pkg installs (P13). It stops
the install when the install location isn't `<root>/ExternBin/conda`,
`<root>/ExternBin/nodejs` or `<root>/ExternBin/caddy`, or when it can't remove the leftover
or move the folder aside.
Their postinstall removes the folder moved aside; a failure is logged, and the install
goes on.

Build preinstall: if `/Applications/rave/r<x.y>` exists, it is moved to
`/Applications/rave/.replaced-r<x.y>`; a leftover from an earlier failed install is removed
first. The new payload then lands in an empty folder, so it never mixes with packages that
`rave update` changed. This is an implementation choice (open to change). It stops the
install when the install location isn't `<root>/r<x.y>`, or when it can't remove the
leftover or move the build aside.

App preinstall: Installer adds and replaces files but never removes any, and a signed app
with a file too many fails its signature check. So an app already at
`/Applications/RAVE.app` whose bundle id is `org.rave-ieeg.RAVE` is removed first. Any
other app there stops the install:
`Another app is at /Applications/RAVE.app (bundle id: <id>). Move or rename it, then run the RAVE installer again.`

Build postinstall, in order. Only what RAVE cannot start without stops the install (exit
1): an install location other than `<root>/r<x.y>`; a `BUILD` file that is missing or
lacks `BuildId` or `FrameworkDir`; `/Applications/rave` or `profiles/` that can't be set
up; `current` (a folder there, or a link that can't be made); and `profile.dcf` missing or
`rave.dcf` that can't be made when there is none. Every other step that goes wrong is
logged, and the install goes on.

1. Makes `/Applications/rave` and `profiles/` admin-controlled (the folder itself:
   `root:admin`, mode 775, the `admin` entry). Makes `data/` (admin-controlled) and
   `data/{data_dir,raw_dir,bids_dir}` (writable by every account) when they are missing.
   Existing folders keep their owner, mode and contents.
2. Sets access, recursively, links not followed: `r<x.y>`, `UserPreferences` and
   `ExternBin` are admin-controlled (`chown -R root:admin`, `chmod -R g+w`, the `admin`
   entry on every folder). Then `UserPreferences/shared/users`, where each account's
   own RAVE settings and cache folders go (the profile's `paths/r_user_config` and
   `paths/r_user_cache`), is made when missing, and all of `UserPreferences/shared` is
   writable by every
   account (`root:staff`, `chmod -R g+w`, the `staff` entry on every folder; decision 17),
   so the rest of `UserPreferences` stays admin-controlled. `profiles/` is not walked, so
   `profiles/additions.dcf` stays as it is.
3. Points `current` at `r<x.y>`: a relative link, made under a temporary name and moved
   into place (`mv -fh`), so it is replaced in one step.
4. Profile: copies `r<x.y>/profile.dcf` to `profiles/rave.dcf` (mode 664, `root:admin`) if
   that file is missing. Otherwise CRAN R's `Rscript --vanilla` loads ravemanager from the
   build's library and runs its `merge_profile_fields()` to add the missing fields; the log
   says which. If that fails, the file stays as it was, and the log has R's output.
5. Links `/usr/local/bin/rave` to `/Applications/rave/current/bin/rave` if it is missing or
   already a link into `/Applications/rave/` (making `/usr/local/bin` if needed). Any
   other file or link there is left alone and logged. This is the only thing the pkg puts
   in `/usr/local/bin` (CRAN's `postflight` adds `R` and `Rscript`).
6. Makes `/Applications/rave/bin` (admin-controlled; a link or file of that name is removed
   first) and fills it with links to RAVE's programs (see "RAVE's bin folder"). Each link
   is made only when its target exists, under a temporary name, then moved into place
   (`mv -fh`), and only when it doesn't already point there. Anything else in the folder
   is removed, so an item that isn't installed leaves no link. The log lists the links.
   A failure here is logged, and the install goes on.
7. Replaces `ravemanager` in the R library of the build's R,
   `/Library/Frameworks/R.framework/Versions/<FrameworkDir>/Resources/library`, with the
   build's copy plus the marker file `RAVE-INSTALLER`, which holds the build id. The copy
   is made next to it under a temporary name, owned `root:admin` and group-writable like
   the rest of R, and then swapped in; if the swap fails, the old copy is put back. A
   missing R library is logged.
8. Writes `r<x.y>/UPDATED`: CRAN R's `Rscript --vanilla`, with the build's library as the
   only library (`.libPaths("<build>/library", include.site = FALSE)`), calls
   `ravemanager:::write_updated_record(<build>, "RAVE installer <BuildId>", user =
   "root")`. The file is made group-writable (`root:admin`, mode 664), because
   `rave install` and `rave update` rewrite it as an admin. A failure is logged with R's
   output, and the install goes on.
9. Removes `.replaced-r<x.y>` (and any other `.replaced-r*`), and every other
   `/Applications/rave/r<a.b>` that is a folder holding a `BUILD` file, forgetting that
   build's receipt (`pkgutil --forget org.rave-ieeg.rave.r<a.b>`).
10. The account's own RAVE: for the account at the screen (the owner of `/dev/console`;
    under MDM, over ssh or at the login window there is none, and the step is skipped),
    CRAN R's `Rscript --no-init-file` runs as that account (`sudo -u <account> -H`), never
    as root, from `/`, with the build's library first, and calls ravemanager's
    `vanilla_setup()` and `vanilla_report()`. An account that has a RAVE installed
    without the pkg gets `local.dcf` among its own profiles, and its template models are
    copied into `UserPreferences/shared` (see "A profile for the account's own RAVE"); a
    `local.dcf` that is there is kept. The log gets what was found and done, line by
    line; for an account without such a RAVE, that none was found and nothing was
    written. The step has 5 minutes, or what is left of 9 when the earlier steps took
    long, and is skipped with less than 1 minute left: no new copy starts after four
    fifths of that time, a copy that still runs is stopped 10 s before its end, and R is
    stopped at its end. Nothing in this step fails the install: what goes wrong is
    logged, with `<account> can run: rave profile vanilla`.

For tests, `RAVE_ROOT`, `RAVE_LINK_DIR`, `RAVE_RLIB` and `RAVE_RSCRIPT` override the paths
(`/Applications/rave`, `/usr/local/bin`, R's library and CRAN R's `Rscript`);
`RAVE_CONSOLE_USER` replaces the account at the screen (empty: none), and
`RAVE_VANILLA_SECONDS` the 5 minutes of step 10. Owner
changes are skipped, no receipt is forgotten, and step 10 runs as the account that runs
the script, when not run as root.
`installer/tests/macos/test-scripts.R` runs the five scripts against temporary folders.

### RAVE's bin folder

`/Applications/rave/bin` holds links to RAVE's programs, so one folder on `PATH` reaches all
of them. `rave run` and RAVE's own processes put it first on `PATH`, once (the profile's
`paths/bin`). Nobody's own `PATH` gets it unless they add it (see "For users").

| Link | Points to | Present when |
| --- | --- | --- |
| `rave` | `../current/bin/rave` | always |
| `R`, `Rscript` | the R that `rave` uses: CRAN's R framework (`RAVE_RSCRIPT` in tests) | always |
| `pandoc` | `../ExternBin/pandoc/pandoc` | always |
| `node`, `npm`, `npx` | `../ExternBin/nodejs/bin/<name>` | Node.js is installed |
| `conda` | `../ExternBin/conda/condabin/conda` | Python for RAVE is installed (always, since it is required) |
| `python`, `python3`, `pip`, `jupyter`, `dcm2niix` | `../ExternBin/conda/envs/rave-rpymat-conda-env/bin/<name>` | Python for RAVE is installed (always, since it is required) |

- Links to RAVE's own files are relative (`../current/...`, `../ExternBin/...`), as
  `current` is.
- `python` through the link still uses its environment: CPython resolves the link to find
  its prefix (test-install checks `sys.prefix`).
- `npm` and `npx` start with `#!/usr/bin/env node`, so under `rave run` they run on RAVE's
  node.
- When Node.js isn't installed (or Python for RAVE was removed by hand), its programs have
  no link, and `rave run` finds the Mac's own program, if there is one (P22).

### What a new build replaces

| Installing | What happens |
| --- | --- |
| a build of the same R minor | The old `r<x.y>` is moved aside and deleted once the new one is in place, so packages that `rave install` or `rave update` changed are gone. `rave.dcf` keeps its edits and gains only missing fields. `data/` is untouched. |
| a build of another R minor | Installer warns first (decision 2). CRAN's R of the new minor becomes the Mac's R. `current` points at the new build; the old `r<a.b>` (it holds a `BUILD` file) is deleted and its receipt forgotten. `data/` and `profiles/` stay. |

- Python for RAVE (always), and Node.js and Caddy when ticked, are replaced whole, whatever the R minor: the
  old folder is moved aside and deleted, so packages an admin added to them by hand are
  gone (P13).
- An item unticked in a later install keeps its earlier folder: Installer never removes
  what an unticked choice installed before. To remove Node.js, as the ReadMe screen says:
  `sudo rm -rf /Applications/rave/ExternBin/nodejs /Applications/rave/bin/{node,npm,npx}`;
  for Caddy, `sudo rm -rf /Applications/rave/ExternBin/caddy` (it has no link in `bin`).
  `sudo pkgutil --forget org.rave-ieeg.rave.nodejs` (or `.caddy`) then forgets its
  receipt. Links left behind lead nowhere, so `rave run` looks further along `PATH`, and
  the next install removes them. Python for RAVE cannot be removed on its own: the `rave`
  command, and so RAVE.app, runs with it (decision 21).
- Only one build is installed at a time. A folder `r<a.b>` without a `BUILD` file is left
  alone.
- Reinstalling the pkg is the way back to the shipped package versions.
- Nothing is killed: the Welcome screen asks users to quit RAVE first. This is an
  implementation choice (open to change).

### Uninstall

```
sudo /Applications/rave/r<x.y>/uninstall.sh
```

It lists what it removes and asks first (`Type yes to remove them:`); `--yes` skips the
question, and `--dry-run` only lists, without `sudo`. Without `sudo` (and without
`--dry-run`) it stops with `Removing RAVE needs an administrator. Run it with sudo: sudo
<path>`.

It removes:

- everything in `/Applications/rave` except `data/` and `profiles/`, hidden entries
  included: the build folders, `current`, `bin`, `UserPreferences` and `ExternBin` (pandoc,
  and Python for RAVE, Node.js and Caddy when installed). `UserPreferences` holds the
  pipelines and templates and, in `shared/users`, each account's RAVE settings and cache for the pkg's
  profile: when an account has any, the script says so before it asks (`It removes each
  account's RAVE settings and cache for the installer's profile too: they are in <path>.`);
- `/Applications/RAVE.app`, if its bundle id is `org.rave-ieeg.RAVE`;
- `/usr/local/bin/rave`, if it links into `/Applications/rave/`;
- ravemanager in the library of every installed R
  (`/Library/Frameworks/R.framework/Versions/*/Resources/library`), where it still has its
  marker file `RAVE-INSTALLER`;
- then the receipts `org.rave-ieeg.rave.*` (`pkgutil --forget`), Python's, Node.js's and
  Caddy's included: afterwards `pkgutil --pkgs | grep rave-ieeg` prints nothing. That
  includes the receipt of the libraries for compiling, although their files stay.
  (`RAVE_PKGUTIL` replaces `pkgutil` in tests.)

It keeps R, `data/`, `profiles/`, the libraries for compiling and GNU Fortran, and what
each account has in its home folder: R's own settings and caches, its profiles and its
logs. What it keeps is an implementation choice (open to
change). To remove those too:

- The subject data and the profile: `sudo rm -rf /Applications/rave` (after
  `uninstall.sh`, only `data/` and `profiles/` are left there). This deletes the subject
  data in the default folders.
- R: the framework, R.app, and the links that CRAN's `postflight` made, `sudo rm -rf
  /Library/Frameworks/R.framework /Applications/R.app /usr/local/bin/R
  /usr/local/bin/Rscript` (see also the R for macOS FAQ on CRAN). `pkgutil --pkgs | grep
  -i r-project` then lists CRAN's receipts; `sudo pkgutil --forget <id>` forgets each.
- The libraries for compiling: `/opt/R/arm64` is shared with CRAN's Tcl/Tk and Texinfo and
  with anything else installed from mac.r-project.org, so remove it only when nothing else
  needs it: `sudo rm -rf /opt/R/arm64`. GNU Fortran: `sudo rm -rf /opt/gfortran`, then
  `sudo pkgutil --forget org.r-project.universal.gfortran`.
- Each account's files: `~/Library/Logs/RAVE`; `~/Library/Application Support/RAVE` (the
  launcher's copy and settings, and the account's own profiles, `local.dcf` among them,
  which is of no use without the pkg); the runtime folder
  `/tmp/tmp-rave-cache-<user_md5>` (`md5 -q -s "$USER" | cut -c1-8` gives `<user_md5>`).
  R's own folders, `~/Library/Preferences/org.R-project.R/R` and
  `~/Library/Caches/org.R-project.R/R`, hold RAVE's settings and snippets only for a
  `ravemanager::install()` RAVE in the account, and for an account that used a build
  made before the pkg's profile named its own folders (2026-12-23).
- In an account that used such a build, or that ran `rave snippets use-shared` with a
  profile whose cache folder is R's own, the snippet folder
  `~/Library/Caches/org.R-project.R/R/raveio/rave-gists-main`
  is a link into `UserPreferences`, which `uninstall.sh` removes, so it then points
  at nothing. Delete that link (`rm` on the link; a `rave-gists-main.own-<time>` folder next
  to it is the account's own) before RAVE is used again from a `ravemanager::install()`:
  ravepipeline cannot write its snippets through a link to a folder that is gone. (After
  the pkg is installed again, the link reaches the new shared folder.)

## The build

`installer/macos/build.sh` builds the pkg, locally or in CI (the workflow
`.github/workflows/installer.yaml`, runner `macos-15`, arm64; see "CI"). Run
`bash installer/macos/build.sh --help` for its usage. Every stage is written. Stages
`sign` and `notarize` have run for real in CI; stages `python` and `nodejs` have run for
real once, on a Mac (STOP H), not yet in CI.

The build is staged: every component is assembled under `$BUILD/roots/<component>/`, and
stage `pkg` makes each root a component whose install location is its real path. Nothing
is written to system paths while building; a build writes only inside `$BUILD`, except
R's temporary files and the stages' work folders, which go
to a temporary folder that the build removes when it ends (see "The hermetic
environment"). A local build only works for the
installed R minor; other minors build in CI. For another minor, `build.sh` stops before
any download with:

```
R <x.y> is not the R installed here (<a.b>); build it in CI.
```

### Inputs

| Option | Meaning |
| --- | --- |
| `--r-version` | the R version the pkg installs: a full version such as `4.6.2`, or `release` (the `Release:` field of `https://cloud.r-project.org/src/base/VERSION-INFO.dcf`); default: the installed R's full version |
| `--build-id` | `YYYY.MM.N` (month `01` to `12`, `N` without leading zeros), for example `2026.12.0`; default: this month's `YYYY.MM.0` |
| `--build-dir` | `$BUILD`; default `${TMPDIR:-/tmp}/rave-installer/<BuildId>`; it must be outside the checkout |
| `--stages` | the stages to run, comma-separated, for example `r,library,assets,pandoc,info,check`; they run in the order of Stages, in order, whatever order the list has, except that a run that signs and makes the pkg runs `check` after `sign` (see Stage runner, logs and state); default: every stage |
| `--no-sign`, `--no-notarize` | skip signing, or notarizing; recorded for the stages that sign and notarize |
| `-h`, `--help` | prints usage |

Signing and notarizing take their identities and credentials from environment variables.
`--no-sign` needs none of them, and `--no-notarize` none of the notary ones.

| Variable | Meaning |
| --- | --- |
| `RAVE_SIGN_APP` | the Developer ID Application identity, as `Developer ID Application: <name> (<team id>)`; stage `sign` signs the roots' code and RAVE.app with it |
| `RAVE_SIGN_INSTALLER` | the Developer ID Installer identity; stage `pkg` signs the product with it |
| `RAVE_SIGN_KEYCHAIN` | the keychain that holds both identities, and the notary profile; default: the login keychain, `~/Library/Keychains/login.keychain-db`, of the account that runs `build.sh` |
| `RAVE_NOTARY_PROFILE` | a `notarytool` profile in that keychain (made once with `xcrun notarytool store-credentials <profile>`), for stage `notarize` |
| `RAVE_NOTARY_KEY`, `RAVE_NOTARY_KEY_ID`, `RAVE_NOTARY_ISSUER` | instead of the profile, as in CI: an App Store Connect API key's `.p8` file, its key id and its issuer id |

Why `RAVE_SIGN_KEYCHAIN`, and why Apple's tools get the account's `HOME`: Apple's tools
(`codesign`, `productbuild`, `notarytool`) find keychains through `HOME`, and the steps
run with `HOME=$BUILD/home`, where `security list-keychains` lists none. Naming the
keychain lets them find the identity, but `codesign` looks up the certificates between
the identity and Apple's root (the Developer ID intermediate certificate) only in the
keychains on the search list of `HOME`: codesign(1) says the `--keychain` file is not
searched for the chain unless it is also on that list. So `build.sh` names the keychain,
and also hands the steps its own `HOME` as `RAVE_BUILD_USER_HOME`. Stages `sign`, `pkg`
(when it signs) and `notarize` run `codesign`, `productbuild` and `xcrun` with it, so
those tools see the keychains that `security find-identity -v` checks for the account
that runs `build.sh`. Everything else in the steps keeps `HOME=$BUILD/home`.

`RAVE_BUILD_RETRY_WAIT` is the pause, in seconds, before `codesign`, `productbuild` (when
it signs) or `stapler staple` is tried again after a failure, times the tries so far
(default 30; the tests set 0). Each asks an Apple service (the timestamp service, or the
ticket of a notarization), which can fail for a moment.

`RAVE_PIPELINES_COMMIT` and `RAVE_GISTS_COMMIT` choose the commits of the pipelines and
the snippets to ship (default: the `HEAD` of each repository). For tests only:
`RAVE_BUILD_RSCRIPT` replaces CRAN's Rscript
(`/Library/Frameworks/R.framework/Resources/bin/Rscript`), `RAVE_BUILD_STEPS` replaces
the steps folder `installer/macos/steps`, `RAVE_BUILD_XCRUN` and `RAVE_BUILD_SPCTL`
replace `xcrun` and `spctl` in stage `notarize`, and `RAVE_BUILD_PRODUCTBUILD` replaces
`productbuild` in stage `pkg`.

Before any stage runs, `build.sh` checks, in this order, and stops at the first problem
with one line on stderr (exit status 1); nothing is written or downloaded before the guard
passes:

1. The options. An unknown option prints `Unknown option: <option>` and then the usage; an
   option without its value prints `Option <option> needs a value.` and then the usage.
2. The build id: `--build-id must be YYYY.MM.N, for example 2026.12.0 (got: <id>).`
3. The stages: `Unknown stage: <name>. Valid stages: r, library, assets, pandoc, python,
   nodejs, caddy, info, check, app, buildtools, sign, pkg, notarize.`, or `--stages needs at
   least one stage.`
4. The build folder, compared without regard to case after resolving links: `The build
   folder must be outside the ravemanager checkout, because R CMD build copies the
   checkout: <folder>`
5. The R version: `--r-version must be a full R version such as 4.6.2, or release (got:
   <version>).`
6. The Mac: arm64 only.
7. CRAN's R: `CRAN's R is not installed here (<path>); install it, or build in CI.` Its
   version is read with `Rscript --vanilla` in a clean environment.
8. `release` is read from cloud.r-project.org (the one download before the guard).
9. The guard (above): the minor of the target R against the minor of the installed R.
10. Every chosen stage has its step, `steps/<stage>.sh` or `steps/<stage>.R` (not both):
    `Stage <stage> is not built yet: no <stage>.sh or <stage>.R in <steps folder>.`

### Pins

`installer/macos/pins.dcf` holds what the build ships at fixed versions, as one DCF record
without comment lines (`read.dcf()` skips `#` lines only from R 4.6.0, and CI builds older
R too):

| Field | Value |
| --- | --- |
| `PandocVersion` | `3.7.0.2`: the asset `pandoc-<v>-arm64-macOS.zip` of `https://github.com/jgm/pandoc/releases/download/<v>/` |
| `PythonVersion` | `3.11`: the Python minor of RAVE's environment, `configure_python()`'s default (P2) |
| `MiniforgeVersion` | `26.9.4-2`: the asset `Miniforge3-<v>-MacOSX-arm64.sh` of `https://github.com/conda-forge/miniforge/releases/download/<v>/` |
| `MiniforgeSHA256` | that installer's SHA-256 |
| `NodeVersion` | `26.15.0`, the newest Node.js LTS when it was pinned (2026-12-14): `https://nodejs.org/dist/v<v>/node-v<v>-darwin-arm64.tar.gz` |
| `NodeSHA256` | that tarball's SHA-256, from the release's `SHASUMS256.txt` |
| `CaddyVersion` | `2.11.9`, pinned 2026-12-17: the asset `caddy_<v>_mac_arm64.tar.gz` of `https://github.com/caddyserver/caddy/releases/download/v<v>/` |
| `CaddySHA256` | that tarball's SHA-256, GitHub's digest of the asset |
| `PipelinesRepo` | `rave-ieeg/rave-pipelines` |
| `GistsRepo` | `rave-ieeg/rave-gists` |
| `Templates` | `cvs_avg35_inMNI152`, the template brain the profile makes RAVE's default (`threeBrain/template_subject`). `fsaverage` and `N27` (431M unpacked, build 2026.12.0) are left out to save space, the maintainer's call (2026-12-14). Online, an account can add one with `threeBrain::download_template_subject("fsaverage")`: the template folder is writable by every account. |
| `BuildtoolsLibraries` | `hdf5, fftw, pkgconfig`: mac.r-project.org libraries for "Libraries for compiling", by name; the versions, and the libraries they were built with, come from the repository's `PACKAGES` at build time |
| `GfortranPkg` | `gfortran-14.2-universal.pkg`: GNU Fortran's installer, in `https://mac.r-project.org/tools/` |

The pipelines' and snippets' commits are resolved at build time (see the `assets` stage)
and recorded in the state and in `BUILD`.

### The build folder and roots

| In `$BUILD` | What |
| --- | --- |
| `logs/<stage>.log` | each stage's output; `logs/check-smoke.log` is the smoke start's |
| `state/<stage>.dcf` | the facts each stage records for later stages (below) |
| `cran/` | CRAN's R pkg, expanded, and its R-fw `Bom` listing |
| `downloads/` | every other download: pak, the pipelines and snippets archives, the template zips (`templates/`), pandoc's zip, Miniforge's installer, Node.js's and Caddy's tarballs; `macos-libs/` holds mac.r-project.org's `REPOS`, the chosen repository's `PACKAGES` and the library tarballs, and `tools/` gfortran's pkg |
| `cache/` | pak's cache (`R_PKG_CACHE_DIR`), so a rerun downloads nothing again |
| `tools-lib/` | pak, for the build only |
| `roots/` | the components (below) |
| `smoke/` | the smoke root of the `check` stage |
| `out/` | the pkg, `RAVE-<BuildId>-R<x.y>-arm64.pkg` |
| `home/` | the steps' `HOME` |
| `tmp/` | the steps' work folder: the unpacked pipelines archive, pandoc's unpacked zip, the ravemanager tarball. Not `TMPDIR` (below) |

| Root | Component | Installs to |
| --- | --- | --- |
| `roots/build` | `org.rave-ieeg.rave.r<x.y>` | `/Applications/rave/r<x.y>` |
| `roots/shared` | `org.rave-ieeg.rave.shared-data` | `/Applications/rave/UserPreferences/shared/data` |
| `roots/pandoc` | `org.rave-ieeg.rave.pandoc` | `/Applications/rave/ExternBin/pandoc` |
| `roots/conda` | `org.rave-ieeg.rave.python` | `/Applications/rave/ExternBin/conda` |
| `roots/nodejs` | `org.rave-ieeg.rave.nodejs` | `/Applications/rave/ExternBin/nodejs` |
| `roots/caddy` | `org.rave-ieeg.rave.caddy` | `/Applications/rave/ExternBin/caddy` |
| `roots/app` | `org.rave-ieeg.rave.app` | `/Applications/RAVE.app` (the payload is rooted at the bundle) |
| `roots/buildtools` | `org.rave-ieeg.rave.buildtools` | `/opt/R/arm64` (gfortran, when kept, is its own pkg's component, not a root) |

### The hermetic environment

Every step runs through one `build.sh` function, `hermetic`, with `/usr/bin/env -i` and
only these variables: `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, `HOME=$BUILD/home`,
`TMPDIR` (R's temporary folder, below), `LANG=en_US.UTF-8`, `USER` and `LOGNAME`;
`R_LIBS_USER` and `R_LIBS_SITE` pointing at `$BUILD/no-such-library`, which doesn't exist;
`R_PKG_CACHE_DIR=$BUILD/cache`, `PKG_USE_BIOCONDUCTOR=false`, `PKG_SYSREQS=false`,
`PKG_SYSREQS_DB_UPDATE=false`, `GIT_TERMINAL_PROMPT=0`; and the build's facts,
`RAVE_BUILD_DIR`, `RAVE_BUILD_ID`, `RAVE_BUILD_R_VERSION`, `RAVE_BUILD_R_MINOR`,
`RAVE_BUILD_INSTALLER`, `RAVE_BUILD_CHECKOUT`, `RAVE_BUILD_HELPERS` (`R/helpers.R`),
`RAVE_BUILD_RSCRIPT`, `RAVE_BUILD_SIGN`, `RAVE_BUILD_NOTARIZE`, `RAVE_BUILD_STAGE`,
`RAVE_BUILD_LOG`, `RAVE_BUILD_PINS` (the pins file: `installer/macos/pins.dcf`, or
`RAVE_BUILD_PINS` when tests set it) and `RAVE_BUILD_USER_HOME` (the `HOME` that
`build.sh` was given, for Apple's signing tools; see Inputs). The `library` stage adds
`R_LIBS=$BUILD/tools-lib`; the `assets` stage adds `R_LIBS=$BUILD/roots/build/library` and
`R_USER_DATA_DIR=$BUILD/roots/shared`, and the `python` stage
`R_LIBS=$BUILD/roots/build/library`. Passed on when set: the proxy variables
(`http_proxy`, `https_proxy`, `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `all_proxy`,
`no_proxy`, `NO_PROXY`), `RAVE_PIPELINES_COMMIT`, `RAVE_GISTS_COMMIT`, the signing and
notary variables of Inputs (`build.sh` gives `RAVE_SIGN_KEYCHAIN` its default when it is
not set), `RAVE_BUILD_RETRY_WAIT`, `RAVE_BUILD_XCRUN`, `RAVE_BUILD_SPCTL` and
`RAVE_BUILD_PRODUCTBUILD`. R steps run as `<CRAN's Rscript> --vanilla steps/<stage>.R`,
shell steps as `/bin/bash steps/<stage>.sh`, both in `$BUILD`; R steps `source()` the
helpers. Steps `library` and `assets` are the ones in `installer/common/steps/`, which the
Windows build runs too: those in `steps/` only `source()` them.

R's temporary folder, the steps' `TMPDIR`, is not in the build folder. R refuses to start
when that folder's path has a space or a tab (`Fatal error: 'R_TempDir' contains space`),
and a build folder can have one, as in `~/Dropbox (Personal)/...`. So `build.sh` makes a
new folder, `rave-build.XXXXXX`, in the `TMPDIR` it was started with (else `/tmp`) before
the first stage, and removes it when the build ends, failed or not. The R-minor guard's R
started with that same `TMPDIR`, so the new folder's path has neither. Only a build killed
with `kill -9` leaves the folder behind; it can then be deleted. Stages `app` and `pkg`
assemble their work in that folder too (`rave-app/`, `rave-pkg/`), so only finished
results land in the build folder.

CRAN and r-universe Mac binaries carry their C libraries statically, but a package built
from source on a Mac with Homebrew can link Homebrew's libraries; the hermetic environment
and the link check keep that out.

### Stage runner, logs and state

`build.sh` prints one line per stage, `<stage> ... done (<n> s)`. A stage that fails
prints `<stage> ... failed (<n> s)`, and on stderr `Stage <stage> failed (exit status
<n>). The end of its log:`, the log's last 20 lines indented by two spaces, and
`Log: <path>`; later stages don't run, and `build.sh` exits with status 1. Each run of a
stage rewrites its log, which starts with two lines naming the stage, the build and the
step.

A run that signs (no `--no-sign`) and runs both `sign` and `pkg` runs `check` right after
`sign`, and only there, whether or not `--stages` names it, and says so: `Stage check runs
after stage sign, on the signed roots.` Stage `pkg` signs only roots that passed stage
`check` after stage `sign` signed them (stage 12), and `check` comes before `sign` in the
order. So a full signed build runs `r` to `info`, then `app`, `buildtools`, `sign`,
`check`, `pkg` and `notarize`. A run of `sign` without `pkg` leaves `check` to a later
run, and stage `pkg` says so.

Stages pass facts to later stages through `$BUILD/state/<stage>.dcf`, one DCF record per
stage, rewritten whole each time the stage runs; a step reads all of them. A step that
needs a fact no stage has recorded stops with `The build has no <field> yet: run stage
<stage> first.` So a stage can run on its own in a later `build.sh` run, for example
`--stages info,check` after a full build.

| File | Fields | Written by |
| --- | --- | --- |
| `r.dcf` | `RVersion`, `RMinor`, `FrameworkDir`, `MinMacOS`, `RPkg` (in `$BUILD`), `RPkgSHA256`, `RPkgSigner` | `r` |
| `library.dcf` | `RavemanagerCommit`, `RavemanagerVersion`, `Packages` | `library` |
| `assets.dcf` | `PipelinesCommit`, `GistsCommit`, `Templates` | `assets` |
| `pandoc.dcf` | `PandocVersion`, `PandocSHA256` (of the zip) | `pandoc` |
| `check.dcf` | `CheckedAt` (when every check passed, in seconds since 1970); a check that fails leaves no file | `check` |
| `buildtools.dcf` | `BuildtoolsRepo` (for example `darwin23/arm64`), `BuildtoolsLibraries` (`<name>-<version>`, comma-separated), `Gfortran` (the pkg's name, or `none`), `GfortranFile` (in `$BUILD`, or `none`), `GfortranSigner` | `buildtools` |
| `sign.dcf` | `Signed` (`true` or `false`); when signed, `SignIdentity`, `SignedFiles`, `KeptFiles` and `RemovedDebugFolders` (counts), and `SignedAt` (seconds since 1970) | `sign` |
| `pkg.dcf` | `Pkg` (in `$BUILD`), `PkgSHA256`, `PkgBytes`, `PkgSigned` (`true` or `false`) | `pkg` |
| `notarize.dcf` | `Notarized` (`true` or `false`); when notarized, `NotaryId` (Apple's submission id), `StapledSHA256` and `StapledBytes` (the pkg after stapling) | `notarize` |
| `run.dcf` | `Sign`, `Notarize` (`true` or `false`) | `build.sh`, at every run |

Downloads go through `download_https()`: `/usr/bin/curl --fail --location --retry 3
--proto =https --proto-redir =https` into `<file>.part`, renamed when complete; a file
already there is used again. The log has every downloaded file's SHA-256.

### Stages, in order

1. `r`: downloads CRAN's `R-<v>-arm64.pkg` (`sonoma-arm64/base` for R 4.6 and later,
   `big-sur-arm64/base` for R 4.3 to 4.5) into `cran/`. It requires that
   `pkgutil --check-signature` reports `Status: signed by a developer certificate issued by
   Apple` with a `Developer ID Installer` certificate first in the chain (logged and
   recorded as `RPkgSigner`), and that `spctl --assess --type install` accepts the pkg.
   Then it expands the pkg (`pkgutil --expand`), finds the R framework component (the
   `PackageInfo` identifier ending in `.R.fw.pkg`, else the folder `R-fw.pkg`), reads
   `FrameworkDir` from its `Bom` (`lsbom -s`, `framework_dir_from_payload()`) and `MinMacOS`
   from the `Distribution` (`os-version min="..."`; without one, `14.0` for
   `sonoma-arm64` and `11.0` for `big-sur-arm64`), and checks that the R running the build
   is arm64 and installed in `R.framework/Versions/<FrameworkDir>`, which the packages
   link. It never installs R; CI installs it on the runner beforehand.
2. `library`: needs `FrameworkDir` from `r`, and checks the installed R as `r` does. It
   installs pak from CRAN (binary) into `tools-lib/` when it is not there yet. Then it
   takes the `roots/build/library` an earlier run left (the CI cache restores one; see
   "CI cache"), without its packages built for another R minor, or starts a new one; and
   pak, with the repositories
   `rave = https://rave-ieeg.r-universe.dev` and `CRAN = https://cloud.r-project.org`,
   installs into it the same packages `ravemanager::install()` installs (`rave_depends`,
   `rave`, `rave_packages` and `rave_suggests`, read from the checkout's `R/aaa.R`, which
   include `docopt`; not `rave_devops`), plus `pak` and `docopt`, with their hard
   dependencies, binaries when there are, as `install()` does (`upgrade = FALSE`,
   `dependencies = NA`): the packages named get their newest versions, and other packages
   are upgraded only when a package needs a newer one. When the newest version of a
   package named has no binary yet (CRAN builds them days after a release), pak builds
   it from source. If it has compiled code, it then links this Mac's own tools, such
   as CRAN's gfortran in `/opt/gfortran`, which users' Macs lack and stage `check`
   refuses: the stage replaces each such package (`library_source_builds()`: pak's
   `RemotePkgPlatform: source` and `NeedsCompilation: yes`) by its newest binary,
   through `install.packages(type = "binary")`, and names any without one. Then
   ravemanager from this
   checkout: `R CMD build --no-build-vignettes --no-manual` in `$BUILD/tmp`, and
   `R CMD INSTALL` of that tarball into the library. Then it removes the packages outside
   the hard-dependency closure (`Depends`, `Imports`, `LinkingTo`) of what ships
   (`library_extras()`), so a kept library ships the packages a new one would. It checks
   that every package asked for is there, writes `roots/build/LOCK` (below) and records
   `RavemanagerCommit`: the checkout's `git rev-parse HEAD`, with `-dirty` when
   `git status --porcelain` lists anything (the tarball holds the working tree as it is).
3. `assets`: empties `roots/shared` and, with `R_USER_DATA_DIR=$BUILD/roots/shared` and
   `options(threeBrain.template_dir = <roots/shared>/R/threeBrain)`, does its downloads
   first:
   - the pipelines' and the snippets' commits: `RAVE_PIPELINES_COMMIT` and
     `RAVE_GISTS_COMMIT` when set, else `git ls-remote https://github.com/<repo> HEAD`;
     each must be a full 40-character commit;
   - their archives from codeload.github.com at that commit (`tar.gz/<commit>` for the
     pipelines, `zip/<commit>` for the snippets), not through api.github.com;
   - the template zips, from the release URLs threeBrain knows
     (`threeBrain:::DEFAULT_TEMPLATES`), because `download_template_subject()` without a
     URL asks api.github.com. Each is kept as
     `downloads/templates/<name>-<first 12 hex characters of the URL's MD5>.zip`
     (`template_zip_path()`), so a zip an earlier run left is used again only for the same
     URL: a new template release is downloaded, not shipped from an older zip. The other
     zips in `downloads/templates`, of templates the pins no longer name or of older
     releases, are removed (`remove_stale_template_zips()`), so a build folder that the CI
     cache keeps doesn't carry them along.

   Then it goes offline (every proxy variable set to `http://127.0.0.1:9`) and:
   - checks, with `pipeline_missing_packages()`, that every package the pipelines declare
     (`Depends`, `Imports` and `LinkingTo` of the archive's `RAVE-CONFIG`, and of each
     `SubPipelines` and `InteractiveModules` entry that has a `RAVE-CONFIG` or
     `DESCRIPTION`, entries of entries included) is in the build's library or R's own. A
     missing one stops the stage with
     `The pipelines need packages the library lacks: <names>. Add them to rave_suggests in R/aaa.R, then run stage library again.`
     It is needed because of the next step: a module whose package is missing would fail
     when an account opens it, with no network to install it;
   - installs the pipelines with
     `ravepipeline::pipeline_install_local(<unpacked archive>, to = "default", set_default = TRUE)`,
     with `RAVE_TESTING=TRUE` so ravepipeline doesn't install the pipelines' R
     dependencies (it would install them from the internet, through `remotes`, which
     ravepipeline imports; `rave update` relies on that). A file that cannot be copied stops
     the stage. ravepipeline copies the folder that holds the archive's too, so the second
     copy of the pipelines this leaves in `R/raveio` is removed;
   - unpacks each template with `threeBrain::download_template_subject()` from its
     downloaded zip (a `file://` URL), deletes the `<name>_fs.zip` it leaves behind, puts
     FreeSurfer's license into it (`LICENSE.txt`, see "Licenses and sources"), and loads
     each once with `threeBrain::merge_brain()`, which makes what a first load would
     make: `surf/{lh,rh}.pial-outer-smoothed`, when the zip lacks them. (`threeBrain()`
     reads a template folder directly; the old `RAVE/common.digest` cache, which only the
     unused `import_from_freesurfer()` writes, is not made.)
   - creates what RAVE would otherwise create in the shared data at its first start:
     shidashi's `R/shidashi/bslib-bare` (`shidashi::template_root()`), and whatever loading
     `rave` writes there; the postinstall makes all of `UserPreferences/shared` writable by
     every account;
   - unpacks the snippets into `R/raveio/rave-gists-main` (`install_shared_snippets()`:
     the archive's one folder, renamed), and copies the zip into
     `roots/build/share/rave-gists.zip`, which an account's first start unpacks only when
     the shared folder is missing.

   It checks that `R/raveio/rave-pipelines/last_updated.txt`, a pipeline under
   `R/raveio/pipelines`, `R/shidashi/bslib-bare`, `R/raveio/rave-gists-main` and every
   template folder exist, logs the
   folders and the size, and records the commits and `Templates`.
4. `pandoc`: downloads the pinned zip, puts its `pandoc` program at `roots/pandoc/pandoc`
   (mode 755) with the zip's license files (`COPYING*`, `COPYRIGHT*`, `LICENSE*`) if it has
   any, checks that `roots/pandoc/pandoc --version` reports the pin, and records
   `PandocVersion`.
5. `python`: makes `roots/conda`, which the pkg installs as
   `/Applications/rave/ExternBin/conda`: Miniforge's conda (the base) and RAVE's Python
   environment, `envs/rave-rpymat-conda-env`, made by the build library's
   `ravemanager::configure_python()` as for `ravemanager::install()` users (nothing of
   rave-ants). It runs with `R_LIBS=$BUILD/roots/build/library`, so stage `library` comes
   first.

   conda writes its folder's path into scripts and binaries, and a signed file can't
   change. So the stage works in a folder whose path is exactly as long as
   `/Applications/rave/ExternBin/conda` (34 characters),
   `/private/tmp/rave-conda-<10 random letters and digits>` (`same_length_stage()`). At
   the end it writes the final path in place of that one, byte for byte, in every file
   and link target (`rewrite_prefix()`, which keeps each file's mode and modification
   time; binaries keep their layout because the two paths have the same length), and
   signs the programs and libraries it changed again, ad hoc (`adhoc_resign()`), as conda
   does after its own path rewrite: Apple silicon refuses to run a Mach-O file whose
   signature no longer matches. This folder is the one place a build writes outside
   `$BUILD`: it becomes `roots/conda`, or is removed when the stage fails (P14).

   1. Before anything is made or downloaded, it checks the pins `MiniforgeVersion`,
      `MiniforgeSHA256` and `PythonVersion`, and that the build library has ravemanager,
      rpymat and jsonlite.
   2. The base: when `roots/conda` from an earlier run (the CI cache) matches the pinned
      Miniforge and Python minor, its `PythonInputsSHA256` fingerprint in `state/python.dcf`
      (pins, `R/python.R`, `steps/python.R`, `rpymat` and `IRkernel` versions, and the final
      install path) matches, and its `conda`, environment `python`, Jupyter R kernel and
      `LOCK` are present, the stage keeps `roots/conda` completely untouched (skipping both
      prefix rewrites and `configure_python()` so cached Developer ID signatures stay intact;
      stage `check` still validates it offline). Otherwise, if its Miniforge and Python minor
      are the pinned ones, it moves `roots/conda` back to a stage folder with that folder's
      path in place of the final one; else it runs
      `Miniforge3-<MiniforgeVersion>-MacOSX-arm64.sh` from github.com/conda-forge/miniforge,
      checked against `MiniforgeSHA256` and installed into the stage folder.
   3. In a new R, online: `ravemanager::configure_python(python_ver = <PythonVersion>)`,
      with `R_RPYMAT_CONDA_EXE=<stage>/condabin/conda`,
      `R_RPYMAT_CONDA_PREFIX=<stage>/envs/rave` and a scratch `HOME`; it installs what is
      missing. Then `validate_python()` must import everything but nipy and antspynet
      (not in this installer), and Jupyter's R kernel is registered inside the environment
      (`rpymat::jupyter_register_R(sys_prefix = TRUE)`; `configure_python()` registers it
      only for the account that runs it). Launcher 2's packages, django, waitress,
      whitenoise and psutil (`ravemanager::start_launcher2()` checks them), come from
      conda-forge (`rpymat::add_packages()`), with numpy and scipy held at the versions
      `configure_python()` installed, and must import, also in the offline run.
   4. The same again, offline (every proxy variable on a closed port): it must succeed and
      change nothing outside `pkgs/`, which shows that the environment is complete, so
      nothing needs the internet after the install.
   5. Every package must come from conda-forge or PyPI, none from Anaconda's own channels,
      which `configure_python()`'s fallback (Miniconda) would use. None may be proprietary
      (`python_lock_problems()`), as the pkg is released under the GPL.
   6. `conda clean --all`, then `pkgs/` (conda's package cache) is removed: nothing needs
      it, and it would push the pkg past 2 GiB.
   7. `LOCK` (`write_python_lock()`): one DCF record per conda and pip package of the base
      and the environment, with `Environment`, `Package`, `Version`, `Repository`
      (`conda-forge`, `PyPI`, or where else it came from) and `License`.
   8. The final path in place of the stage folder's; then no file or link may hold the
      stage folder's name, the build folder or the scratch `HOME` (`prefix_leftovers()`).

   It records `PythonVersion` (`x.y.z`), `MiniforgeVersion`, `MiniforgeSHA256` and
   `PythonInputsSHA256`.
6. `nodejs`: downloads the Node.js project's release for Apple silicon,
   `https://nodejs.org/dist/v<NodeVersion>/node-v<NodeVersion>-darwin-arm64.tar.gz`,
   checks its SHA-256 against `NodeSHA256`, unpacks it, and checks that its `bin/node`
   reports the pin. Only then does it make `roots/nodejs`: the release's folder as it is
   (`bin/node`, `npm` and `npx` with their links, `lib/node_modules`, `include`, `share`,
   `LICENSE`, ...). It records `NodeVersion`, `NodeSHA256` (of the tarball) and
   `NodeSigner` (the first `Authority` of `bin/node`'s signature, or `none`); whether that
   signature is kept is stage `sign`'s call.
7. `caddy`: downloads the Caddy project's release for Apple silicon,
   `https://github.com/caddyserver/caddy/releases/download/v<CaddyVersion>/caddy_<CaddyVersion>_mac_arm64.tar.gz`,
   checks its SHA-256 against `CaddySHA256`, unpacks it, and checks that `caddy version`
   reports the pin. Only then does it make `roots/caddy`: the release's files as they are
   (`caddy`, `LICENSE`, `README.md`). It records `CaddyVersion`, `CaddySHA256` (of the
   tarball) and `CaddySigner` (the first `Authority` of `caddy`'s signature, or `none`).
   Stage `sign` signs `caddy` as it signs the other programs, without entitlements. Stage
   `check` has no gate for Caddy yet.
8. `info`: writes `roots/build/BUILD` with `write_build()` from the state (`BuildId` from
   the run, `Date` today, `Arch` `arm64`); it stops with `stage r recorded R <x>, but this
   build is for R <y>; run stage r again.` when the state is from another R version.
   Writes `roots/build/profile.dcf` with `write_installer_profile()` (the default root,
   `/Applications/rave`), copies
   `payload/bin/rave` (the launcher file) to `roots/build/bin/rave` (mode 755), the front
   in Python, `installer/cli/rave-script.py`, to `roots/build/bin/rave-script.py` and the
   `*.py` files of `installer/cli/rave_cli` into an emptied `roots/build/cli/rave_cli`
   (mode 644, so a module removed from the checkout doesn't stay),
   and copies `payload/uninstall.sh` to `roots/build/uninstall.sh` when it exists (until
   then the log says the build has none). It downloads nothing.
9. `check`: each of these fails the build if it fails:
   - (a) the link allowlist (below) holds for every Mach-O under `roots/build`,
     `roots/pandoc`, `roots/nodejs` and `roots/conda`, for the `FrameworkDir` of stage `r`;
     under `roots/conda`, links into `/Applications/rave/ExternBin/conda/` are allowed too
     (conda's own libraries, as stage `python` wrote them); Mach-O files are found by their
     first bytes, not their names;
   - (b) every package folder in `roots/build/library` loads (`loadNamespace()`) in one
     fresh `Rscript --vanilla` whose only libraries are that library and R's own; then
     every loaded namespace must come from that library, or be a base or recommended
     package from R's own library;
   - (c) the library's ravemanager has the checkout's `DESCRIPTION` version;
   - (d) `roots/pandoc/pandoc --version` runs and reports `PandocVersion`;
   - (e) the smoke start answers, run only when (a) to (d) pass ((f) to (h) don't decide
     it: the smoke start uses no Node.js, and of Python only the base `bin/python`, which
     runs the front).
     `$BUILD/smoke/rave` is
     laid out like `/Applications/rave` from clones (`cp -c`) of the roots: `r<x.y>` (a
     real folder), `current` linking to it, `UserPreferences/shared/data`, an empty
     `UserPreferences/shared/users` (the folder postinstall step 2 makes),
     `ExternBin/pandoc`, `ExternBin/conda` (a link to `roots/conda`, whose `bin/python`
     runs the launcher file's front; the stage stops with `roots/conda has no bin/python:
     run stage python first.` without it), `data/{data_dir,raw_dir,bids_dir}`, and `profiles/rave.dcf` from
     `write_installer_profile()` with the smoke root and a runtime folder in
     `$BUILD/smoke/runtime`. `<smoke root>/r<x.y>/bin/rave start --no-browser --port 8799`
     runs in the background with a clean environment, `HOME=$BUILD/smoke/home dir` (with a
     space), `TMPDIR` a new folder in the check stage's own temporary folder (not in the
     smoke folder, whose path has the build folder's spaces, if any) and a dead proxy, and
     `http://127.0.0.1:8799/` must answer HTTP 200 within
     180 s (polled every 2 s with `curl --noproxy '*'`; the port must be free first). The
     process, its children and anything with the smoke root on its command line are
     always stopped afterwards.

     The start must also change nothing that a standard account could not change in a
     real install. `smoke_snapshot()` records the smoke root before the start and again
     after its processes are stopped: every path, links not followed (so `ExternBin/conda`
     is one entry), except the inside
     of the subject data folders, of `UserPreferences/shared/data/R/threeBrain` and of
     `UserPreferences/shared/users` (the profile keeps each account's settings and cache
     there, so a start writes there, as any account may in a real install), and except
     `.DS_Store` files. A folder is compared by its mode and link target, a file
     also by its size and modification time. Any path added, changed or removed fails the
     check; the check log lists up to 40 of them. The smoke root is not made read-only
     instead: RAVE copies files out of the shared data with `file.copy()`, which keeps
     their permission bits, and then writes into its copies (a new session's app folder
     gets `R/zzz.R`). In a real install those copies belong to the account and are
     writable; copies of read-only files would not be, and the start would fail for a
     reason a real install does not have.
   - (f) Python: the environment's `bin/python`, run isolated and offline (`python -I -B`:
     it writes no `.pyc` files into what ships), imports numpy, scipy.optimize, h5py,
     nibabel, mne, pynwb and ants (`python_check_modules`); `pip check` passes, so no
     package lacks a dependency; and Jupyter's R kernel is registered inside the environment
     (`python_env_problems()`);
   - (g) Node.js: `roots/nodejs/bin/node --version` reports `NodeVersion`
     (`node_version_problem()`);
   - (h) entitlements, only when the roots are signed (state `Signed: true`): every program
     under `roots/conda` and `roots/nodejs` carries the JIT and library-validation
     entitlements (`entitlement_problems()`, reading `codesign -d --entitlements`). It is a
     static check, because GitHub's runners may not enforce those rules when the programs
     run.

   The check log ends with one line per check:

   ```
   ravemanager: <version> (checkout <version>)
   links: 0 violations
   loaded: <n>/<n>
   pandoc: <version>
   smoke: HTTP 200
   python: <x.y.z>, <n> modules import, pip check passes, R kernel registered
   node: v<version>
   entitlements: <n> programs
   ```

   (`entitlements: skipped, the roots are not signed` for unsigned roots.)

   When every check passes, it records `CheckedAt`. It deletes `state/check.dcf` first, so
   a check that fails leaves none, and a stage `pkg` that signs then stops (stage 12).

10. `app`: needs `MinMacOS` from `r`, and Xcode's command line tools (`xcode-select -p` and
   `xcrun --find swiftc` must work, or the stage says so). In its work folder, `swiftc`
   compiles `app/RAVE.swift` and `app/Launcher.swift` into the app's executable (arm64,
   targeting `MinMacOS`), and the stage writes the `Info.plist`: `CFBundleIdentifier`
   (`org.rave-ieeg.RAVE`), `CFBundleName` and `CFBundleDisplayName` (`RAVE`),
   `CFBundleShortVersionString` and `CFBundleVersion` (the build id),
   `LSMinimumSystemVersion` (`MinMacOS`) and `NSAllowsLocalNetworking`. `app/rave-app.sh`
   goes into `Contents/Resources` (mode 755). RAVE's logo, `installer/rave-logo.icns`,
   becomes `Contents/Resources/RAVE.icns`, and `CFBundleIconFile` names it (`RAVE`). The app
   is signed ad hoc (`codesign --sign -`), so it runs as built, and must pass `codesign
   --verify --strict`; stage `sign` signs it again with the Developer ID. Only the finished
   app replaces `roots/app/RAVE.app`. The log shows the `Info.plist` and the app's files. It
   downloads nothing and records nothing.
11. `buildtools`: needs `MinMacOS` from `r`. From `https://mac.r-project.org`:
    - `bin/REPOS` lists the repositories. `buildtools_repo()` picks the newest
      `darwin<N>/arm64` whose Darwin version is at most that of `MinMacOS`, as
      mac.r-project.org's `install.libs()` does: `darwin23/arm64` for macOS 14.0. macOS
      versions map to Darwin versions by a table in `macos_darwin_major()` (10.x to x + 4,
      11 to 15 to 20 to 24, 26 to 25); a macOS the table lacks stops the stage.
    - That repository's `PACKAGES` index gives the libraries named in
      `BuildtoolsLibraries`, and `buildtools_resolve()` adds what each was built with
      (`BuiltWith`, followed until nothing new comes), as `install.libs()` does. Bundles
      are followed but not installed. A name the index lacks, or a library without
      `Binary-SHA256`, stops the stage. `REPOS` and `PACKAGES` are downloaded again at
      every run.
    - Each library's tarball must have the index's SHA-256. A tarball already downloaded
      is used again when it matches; otherwise it is downloaded again, and a second
      mismatch stops the stage.
    - `buildtools_unpack()` lists every tarball first, and stops if any entry is outside
      `opt/R/arm64` (or has a `..` part or a leading `/`). Then it unpacks them all with
      `tar` (bsdtar) without extended attributes, ACLs, file flags, Mac metadata or owners,
      deletes `._*` files, and puts the unpacked `opt/R/arm64` in place of
      `roots/buildtools`.
    - gfortran's pkg (`GfortranPkg`, from `https://mac.r-project.org/tools/`) goes into
      `downloads/tools/` and is kept when it passes the checks stage `r` applies to CRAN's
      R pkg (`pkg_signature_check()`): `pkgutil --check-signature` reports `signed by a
      developer certificate issued by Apple` with a `Developer ID Installer` certificate
      first in the chain, and then `spctl --assess --type install` accepts it. Otherwise it
      is left out, and the log says why.

    It records `BuildtoolsRepo`, `BuildtoolsLibraries`, `Gfortran`, `GfortranFile` and
    `GfortranSigner`.
12. `sign`: with `--no-sign`, records `Signed: false` and signs nothing. Otherwise it needs
    `RAVE_SIGN_APP` (`Set RAVE_SIGN_APP to the Developer ID Application identity, or build
    with --no-sign.`), and signs the code of `roots/build`, `roots/shared`, `roots/pandoc`,
    `roots/buildtools`, `roots/conda`, `roots/nodejs` and `roots/caddy` (every Mach-O file,
    found by its
    first bytes, except object files, Mach-O type 1, which `codesign` doesn't sign; the
    STOP H environment had none, so this is a guard) and, last, `roots/app/RAVE.app` as a
    bundle (`sign_roots()`):
    - It stops first if those roots hold any other bundle (`.app`, `.framework`,
      `.bundle`, `.plugin`, `.xpc`, `.appex` or `.kext`), which it would leave unsigned:
      `Stage sign signs RAVE.app as a bundle, but no other bundle; these would be left
      unsigned: <paths>`.
    - It deletes every `*.dSYM` folder (debug symbols; build 2026.12.0's library had 104,
      350 MiB). Their DWARF files are Mach-O files that `codesign` signs only as plain
      files, with the signature in extended attributes, which the pkg's payload leaves out
      (stage 12), so they would ship unsigned. R and RAVE don't use them.
    - Programs (Mach-O type 2) under `roots/conda` get the entitlements in
      `installer/macos/entitlements/conda.plist`: `allow-jit`,
      `allow-unsigned-executable-memory`, `disable-library-validation` and
      `allow-dyld-environment-variables` (`com.apple.security.cs.*`), which are R's own set
      plus unsigned executable memory for JIT code such as numba's (P15). Under the
      hardened runtime without them, Python could load only libraries signed by the same
      team (not those of packages an admin adds later), and could not run JIT code.
      Libraries get none.
    - A file keeps its signature when it already has what Apple notarizes: a Developer ID
      Application signature with a secure timestamp and the hardened runtime, as pandoc's
      and Node.js's own releases have (P16), and, for a program that gets entitlements,
      every one of them. A `node` not signed as the Node.js project signs it is signed with
      `entitlements/node.plist`, Node's own set. Every other file is signed with
      `codesign --force --sign <identity> --options runtime --timestamp --keychain <RAVE_SIGN_KEYCHAIN>`,
      50 files a call, with `HOME=$RAVE_BUILD_USER_HOME` (see Inputs). A call that fails
      is made again, up to 3 times in all, `RAVE_BUILD_RETRY_WAIT` seconds times the tries
      so far apart (`--force` makes that safe; the timestamp service can fail for a
      moment); the log says `codesign failed; trying again (<n> of 3).` After the third
      failure the stage stops with `codesign could not sign with <identity> (keychain
      <keychain>; ...) (tried 3 times):` and `codesign`'s output. In build 2026.12.0, 153
      files outside the `.dSYM` folders carried only the linker's ad hoc signature, among
      them the 25 programs in `roots/buildtools/bin` (`h5*`, `pkg-config`, `cjpeg`,
      `fftw-wisdom`, ...).
    - Then every file and the app must pass `codesign --verify --strict` and carry such a
      signature; otherwise it stops and lists them.
    - It writes `roots/build/LOCK` again, because the signatures change the package
      folders' tree hashes (`SHA256`).

    It records `Signed`, `SignIdentity`, `SignedFiles`, `KeptFiles`, `RemovedDebugFolders`
    and `SignedAt`. `RAVE_SIGN_APP=-` signs ad hoc, without a timestamp, for tests: Apple
    doesn't notarize that, and stage `notarize` refuses it. CRAN's R has the entitlement
    `com.apple.security.cs.disable-library-validation`, so it loads libraries whatever
    team signed them.
13. `pkg`: first checks that the roots are this build's: `roots/build/BUILD` has this
    run's build id, `roots/build/bin/rave` and `roots/build/uninstall.sh` equal the
    files in `payload/`, `roots/build/bin/rave-script.py` equals `installer/cli/rave-script.py`,
    and `roots/build/cli/rave_cli` holds exactly the `*.py` files of `installer/cli/rave_cli`,
    each equal (else `... run stage info again.`); every root must be there.
    Signing (without `--no-sign`) needs `RAVE_SIGN_INSTALLER` (`Set RAVE_SIGN_INSTALLER
    to the Developer ID Installer identity, or build with --no-sign.`), and roots that
    stage `sign` signed and stage `check` passed since (`pkg_signing_problem()`, which
    compares `SignedAt` with `CheckedAt` and checks every signature again). Otherwise it
    stops with one of:

    ```
    The roots are not signed: run stage sign (without --no-sign), then stage check again.
    <n> of the roots' Mach-O files and bundles are not signed as stage sign signs them, for example <path>: run stage sign again, then stage check again.
    Stage check has not passed since stage sign: run stage check again.
    ```

    Then, in its work folder:
    - RAVE's eight components are made by hand, not with `pkgbuild`. `pkgbuild` stores
      every extended attribute of a root as an AppleDouble `._` entry in the payload, and
      every file made on this Mac has `com.apple.provenance` (a build folder in Dropbox
      adds Dropbox's). Here `mkbom` writes the `Bom`, with every entry owned by
      `root:admin` (0/80) and `.DS_Store` files left out. The `Payload` is a gzip'd odc
      `cpio` archive of the same entries, written with `COPYFILE_DISABLE=1` (so no `._`
      entries) and the same owner. `PackageInfo` follows CRAN's components: `auth="root"`,
      `relocatable="false"`, an empty `<relocate/>` (so RAVE.app stays where it is
      installed), the build id as version, and `overwrite-permissions` `true` (`false`
      for the libraries for compiling). The build component gets the scripts of
      `scripts/build/`, the app those of `scripts/app/`, and the Python, Node.js and Caddy
      components those of `scripts/externbin/`; a script a component must carry that is
      missing stops the stage. `pkgutil --flatten` makes each
      component.
    - CRAN's R pkg, and gfortran's when kept, are expanded (`pkgutil --expand`), and each
      component is flattened again unchanged. Two components with the same file name stop
      the stage.
    - `write_pkg_documents()` writes the Distribution and the screens (see Installer
      components), and `xmllint --noout` checks the Distribution.
    - `productbuild --distribution ... --resources ... --package-path ...`, with
      `--sign "$RAVE_SIGN_INSTALLER" --timestamp --keychain "$RAVE_SIGN_KEYCHAIN"` when
      signing, makes the product. When it signs, it runs with
      `HOME=$RAVE_BUILD_USER_HOME` (see Inputs) and is tried up to 3 times,
      `RAVE_BUILD_RETRY_WAIT` seconds times the tries so far apart, as it asks Apple's
      timestamp service (`productbuild failed; trying again (<n> of 3).`); unsigned, it
      runs once with the steps' `HOME`. Then it stops with `productbuild failed.` The
      product must be under 2 GiB (2147483648 bytes), the largest file a GitHub release
      takes. It moves to `$BUILD/out/RAVE-<BuildId>-R<x.y>-arm64.pkg`, and the log ends
      with its `pkgutil --check-signature`.

    It records `Pkg`, `PkgSHA256`, `PkgBytes` and `PkgSigned`, and downloads nothing.
14. `notarize`: with `--no-notarize` or `--no-sign`, records `Notarized: false` and sends
    nothing. Otherwise it needs the pkg of stage `pkg`, signed (`PkgSigned: true`), roots
    signed with a Developer ID rather than ad hoc, and notary credentials:
    `RAVE_NOTARY_PROFILE` (with `--keychain "$RAVE_SIGN_KEYCHAIN"`), or `RAVE_NOTARY_KEY`,
    `RAVE_NOTARY_KEY_ID` and `RAVE_NOTARY_ISSUER`. When one is missing it stops with a line
    that says what to do. `xcrun` runs with `HOME=$RAVE_BUILD_USER_HOME` (see Inputs).
    Then:
    - `xcrun notarytool submit <pkg> --output-format json` uploads the pkg to Apple's notary
      service and prints the submission id immediately, then `notarytool info <id> --output-format json`
      polls until Apple answers (up to 2 hours, `RAVE_BUILD_RETRY_WAIT` seconds apart, default 30,
      tolerating up to 10 consecutive transient errors so a brief network drop does not discard
      the submission);
    - `notarytool log <id>` saves Apple's log of the submission as
      `logs/notary-<id>.json`, and prints it;
    - an answer other than `Accepted` stops the stage: `Apple's notary service answered
      <status> for submission <id>; Apple's log of it: <file>`;
    - `xcrun stapler staple` attaches Apple's ticket to the pkg, so Gatekeeper accepts it
      offline, and `stapler validate` checks it. The ticket can take a while to be ready
      after Apple accepts the submission, so `stapler staple` is tried up to 5 times,
      `RAVE_BUILD_RETRY_WAIT` seconds times the tries so far apart (5 minutes of waiting
      in all by default; `stapler staple failed; trying again (<n> of 5).`), and then the stage
      stops with `stapler staple failed 5 times on <pkg>, although Apple accepted
      submission <id>; Apple's ticket may not be ready yet: run stage notarize again
      later.` Running the stage again sends the pkg to Apple again;
    - `spctl --assess --type install -vv` must say `accepted`, with
      `source=Notarized Developer ID`.

    It records `Notarized`, `NotaryId`, `StapledSHA256` and `StapledBytes`. Stapling
    changes the pkg, so these, not `PkgSHA256` and `PkgBytes`, describe the file to ship.

Notarizing a pkg requires every Mach-O inside to be signed with a Developer ID and a
secure timestamp, executables with hardened runtime. The pkg itself is signed with
Developer ID Installer. CRAN's components and gfortran's come from pkgs that Apple
notarized, and are wrapped unchanged.

### R versions

- CRAN's R pkg: for R 4.6.0 or later,
  `<mirror>/bin/macosx/sonoma-arm64/base/R-<v>-arm64.pkg`; for R 4.3.0 to 4.5.x,
  `<mirror>/bin/macosx/big-sur-arm64/base/R-<v>-arm64.pkg`; older versions give
  `R <v> has no arm64 build on CRAN that this script knows.` The mirror defaults to
  `https://cloud.r-project.org`.
- r-universe builds Mac binaries only for R release and oldrel. Only R release is tested.
- R can't be moved out of its framework folder: package binaries hard-code
  `/Library/Frameworks/R.framework/Versions/<x.y>/Resources/lib/libR.dylib`. The folder
  name under `Versions/` is the `FrameworkDir` field, for example `4.6`, or `4.5-arm64` for
  R 4.5.

### `BUILD` and `LOCK`

`BUILD` is DCF, one record:

| Field | Value |
| --- | --- |
| `BuildId` | the build id, `YYYY.MM.N` |
| `Date` | the build date |
| `RVersion` | R's full version, for example `4.6.2` |
| `RMinor` | R's minor, for example `4.6` |
| `FrameworkDir` | the folder under `R.framework/Versions/`, for example `4.6` |
| `Arch` | `arm64` |
| `MinMacOS` | the oldest macOS the pkg installs on, for example `14.0` |
| `RavemanagerCommit` | the ravemanager checkout's commit, with `-dirty` when the checkout had changes |
| `PipelinesCommit` | the pipelines' commit |
| `GistsCommit` | the snippets' commit |
| `PandocVersion` | the shipped pandoc version |
| `Templates` | the shipped templates, comma-separated |
| `PythonVersion` | the Python of RAVE's environment, `x.y.z` (stage `python`) |
| `MiniforgeVersion` | the Miniforge the base came from |
| `NodeVersion` | the shipped Node.js version |

`LOCK` is DCF, one record per package folder of the library, sorted by name, with fields
`Package`, `Version`, `Repository` (the `DESCRIPTION`'s `RemoteRepos`, else its
`Repository`, else `local`) and `SHA256`. `SHA256` is the package folder's tree hash: the
SHA-256 of the text made of one line `<SHA-256 of the file>  <path relative to the package
folder>` (shasum's own output line) per regular file, hidden files included and links left
out, sorted by path in byte order, each line ending with a newline
(`package_tree_sha256()`). The same, in a shell:

```
cd <package folder> && find . -type f | sed 's|^\./||' | LC_ALL=C sort |
  tr '\n' '\0' | xargs -0 shasum -a 256 | shasum -a 256
```

### Link allowlist

Every Mach-O may link only to:

- `/usr/lib/`;
- `/System/Library/`;
- `/Library/Frameworks/R.framework/Versions/<FrameworkDir>/Resources/lib/`;
- `@rpath/`, `@loader_path/` and `@executable_path/`;
- the file's own install name;
- under `roots/conda` only, `/Applications/rave/ExternBin/conda/`: conda's libraries name
  each other by their installed path, as stage `python` wrote it
  (`check_links(..., extra = )`).

`link_violations()` reads `otool -L` output and lists every other dependency; on its own
it takes a dependency with the file's own base name for the file's install name.
`check_links()` also reads each file's install name (`LC_ID_DYLIB`) with `otool -D` and
drops it first, because a renamed library's install name differs from its file name: for
example ravepipeline's node add-on `crc32.darwin-arm64.node`, whose install name is a path
on the machine that built it.

### Build helpers

In `installer/macos/R/helpers.R`, and, for what the Windows build uses too, in
`installer/common/R/helpers.R`, which the first one loads. Where the two systems need a way
of their own, a helper in `common` checks for it (`build_on_windows()`); the steps never ask.

- `cran_r_pkg_url(r_version, mirror = "https://cloud.r-project.org")`: the URL of CRAN's R
  pkg (see R versions).
- `framework_dir_from_payload(paths)`: the one `Versions/<dir>` in a CRAN `R-fw` payload
  listing (`"4.6"`, `"4.5-arm64"`); an error on zero or several.
- `link_violations(otool_text, framework_dir)`: a data frame (`file`, `dependency`) of
  dependencies outside the allowlist.
- `write_build(path, fields)` and `write_lock(path, lock)`.
- `write_installer_profile(path, root = "/Applications/rave", runtime_root = "/tmp/tmp-rave-cache-{user_md5}")`:
  writes the profile fields shown in The profile, with `root` substituted.

For the steps:

- the build and its state: `build_context()` (the `RAVE_BUILD_*` variables and the folders
  of `$BUILD`), `build_state_write()`, `build_state_read()`, `build_state_need()`,
  `read_pins()`;
- stage `r`: `r_pkg_min_macos()`, `record_r_pkg_facts()`, `check_installed_r()`;
- stage `library`: `rave_package_sets()` (the package sets of `R/aaa.R`, without running
  the rest of it), `shipped_packages()`, `package_tree_sha256()`, `library_lock()`,
  `checkout_commit()`;
- stage `library`, with the CI cache: `library_extras(lib, keep)` (the packages in `lib`
  outside the hard-dependency closure of `keep`);
- stage `assets`: `pipeline_missing_packages()`, `template_zip_path()`,
  `remove_stale_template_zips()`, `check_template_licenses()`, `common_license()`;
- stage `python`: `same_length_stage(final)`, `rewrite_prefix(dir, from, to)` (returns the
  files it changed), `adhoc_resign()`, `prefix_leftovers(dir, strings)`,
  `python_lock()` and `write_python_lock(conda_root, path)`;
- downloads: `download_https()`, `build_go_offline()`, `file_url()`;
- stage `check`: `is_macho_file()`, `macho_files()`, `otool_ids()`, `check_links()`,
  `check_loads()`, `smoke_layout()`, `smoke_snapshot()`, `snapshot_changes()`,
  `smoke_start()`, `http_status()`, `stop_process_tree()`, and for gates (f) to (h)
  `python_env_problems()` (with `python_check_modules`), `node_version_problem()` and
  `entitlement_problems()`; gates (b), (c), (d), (f) and (g) are `check_library_loads()`,
  `check_ravemanager()`, `check_pandoc()`, `check_python_env()` and `check_node()`, each of
  which returns whether it passed and its line of the summary;
- stage `buildtools`: `macos_darwin_major()`, `buildtools_repo()`, `buildtools_resolve()`,
  `tar_entries_outside()`, `buildtools_unpack()`, `pkg_signature_check()`;
- stage `pkg`: `write_pkg_documents()` (the Distribution and the screens, from the state;
  it returns `cran_components()`), `build_distribution()`, `distribution_parts()`,
  `distribution_pkg_refs()`, `set_choice_attributes()`, `cran_components()` (CRAN's
  components, which of them write under `/opt`, and which is the framework),
  `fill_template()`, `html_escape()`, `build_resources()`, `package_licenses()`,
  `license_rows_html()`, `buildtools_description()`, `gfortran_license_html()`; and,
  before it signs, `pkg_signing_problem()`;
- stage `sign`: `codesign_details()` (the parts of `codesign -dvvv` it needs),
  `signature_ready()` (a signature Apple notarizes: Developer ID Application, a secure
  timestamp, the hardened runtime), `codesign_sign_args()`, `code_bundles()`,
  `debug_symbol_folders()`, `signing_targets()`, `roots_needing_signature()`,
  `sign_roots()`; stages `check` and `sign` record their times with `build_now()`.

### Network destinations of a build

By stage:

- the options, with `--r-version release` only: `cloud.r-project.org`;
- `r`: `cloud.r-project.org`; `pkgutil` and `spctl` may also ask Apple's certificate and
  notarization services;
- `library`: `cloud.r-project.org` and `rave-ieeg.r-universe.dev`, plus the hosts
  r-universe redirects to (not listed yet);
- `assets`: `github.com` (`git ls-remote`, unless both commits are given, and the template
  release URLs), `codeload.github.com`, and the hosts GitHub release downloads redirect to
  (`objects.githubusercontent.com` or `release-assets.githubusercontent.com`);
- `pandoc`: `github.com` and the same release download hosts;
- `python`: `github.com` and its release download hosts (Miniforge's installer), unless
  the cached base is used; `conda.anaconda.org` (conda-forge's packages); `pypi.org` and
  `files.pythonhosted.org` (pip's packages). Its second `configure_python()` runs offline;
- `nodejs`: `nodejs.org`;
- `caddy`: `github.com` and its release download hosts;
- `info` and `check`: none (`check` uses `127.0.0.1:8799` only, with a dead proxy);
- `app`: none;
- `buildtools`: `mac.r-project.org`; `pkgutil` and `spctl` may also ask Apple's
  certificate and notarization services about gfortran's pkg;
- `pkg`: none (when signing, `productbuild --timestamp` asks Apple's timestamp service);
- `sign`: Apple's timestamp service (`timestamp.apple.com`), for every file it signs;
- `notarize`: Apple's notary service, which receives the whole pkg, and the services
  `stapler` and `spctl` ask about the ticket.

### Size

Measured with `du -sh` (binary units: 1M is 1 MiB) for build 2026.12.0, R 4.6.2:

| Folder | Size | What |
| --- | --- | --- |
| `roots/build` | 957M | the library, 225 packages (955M); the snippets zip (1.5M) |
| `roots/shared` | 726M | the templates (690M: `fsaverage` 362M, `cvs_avg35_inMNI152` 259M, `N27` 69M), unpacked, without their zips; the pipelines (35M); shidashi's `bslib-bare` (616K). With `cvs_avg35_inMNI152` alone (2026-12-14) it would be about 295M (computed from these sizes, not measured) |
| `roots/pandoc` | 180M | pandoc 3.7.0.2 |
| `cran/` | 202M | CRAN's R pkg, wrapped into the product unchanged |

And for phase 2's roots, from STOP H (build 2026.12.1, measured before signing):

| Folder | Size | What |
| --- | --- | --- |
| `roots/conda` | 1309M | Python for RAVE: 56,389 files; the environment is 1034M; 387M as `gzip -6` |
| `roots/nodejs` | 222M | Node.js 26.15.0: 4,744 files; 56M as `gzip -6` |
| `downloads/` (theirs) | 152M | Miniforge's installer and Node.js's tarball |

The whole build folder was 4.8G before stages `app` to `pkg`, with pak for the build
(`tools-lib/`, 13M) and the smoke root (`smoke/`, 1.8G as `du` counts it: it counts APFS
clones in full, though they share their blocks with the roots). `roots/buildtools` is 81M,
`roots/app` 576K, and gfortran's pkg in `downloads/tools/` 287M.

The unsigned pkg of build 2026.12.0 is 1294743309 bytes (1.21 GiB); a GitHub release file
must be under 2 GiB, which is why stage `pkg` fails above that. Its components, as the
expanded pkg shows them (the compressed `Payload`, and `installKBytes` from
`PackageInfo`):

| Component | In the pkg | Installed | Ticked by default |
| --- | --- | --- | --- |
| `rave-shared-data.pkg` | 463.8 MiB | 725.7 MiB | yes (required) |
| `rave-r4.6.pkg` | 316.3 MiB | 957.1 MiB | yes (required) |
| `rave-pandoc.pkg` | 39.8 MiB | 179.7 MiB | yes (required) |
| `rave-app.pkg` | 0.4 MiB | 0.6 MiB | yes (required) |
| `rave-buildtools.pkg` | 27.0 MiB | 80.6 MiB | no |
| `gfortran.pkg` (gfortran's, unchanged) | 286.7 MiB | 846.8 MiB | no |
| `R-fw.pkg` (CRAN's) | 87.5 MiB | 153.5 MiB | yes (required) |
| `R-app.pkg` (CRAN's) | 1.8 MiB | 5.2 MiB | yes |
| `tcltk.pkg` (CRAN's) | 8.1 MiB | 15.3 MiB | no |
| `texinfo.pkg` (CRAN's) | 1.9 MiB | 9.8 MiB | no |

A default install wrote about 2.0 GiB, and with every choice ticked about 2.9 GiB, before
phase 2. Python for RAVE (required since 2026-12-29) and Node.js (ticked by default) add about 1.5 GiB installed (1309
and 222 MiB), and about 0.43 GiB to the pkg (387 and 56 MiB gzip'd, as stage `pkg`
compresses), which puts the pkg at about 1.64 GiB, under the 2 GiB limit. These are
estimates from the roots; the first CI build that holds both gives the real numbers.

### Building on a Mac

- Build in a folder outside the checkout (`build.sh` refuses one inside), and preferably
  outside Dropbox, which would sync gigabytes; the default is
  `${TMPDIR}/rave-installer/<BuildId>`.
- A local build is for the R minor installed on the Mac (the guard in Inputs); CI builds
  any minor.
- Unsigned, to try the pkg: `bash installer/macos/build.sh --build-id <id> --no-sign`.
- Signed and notarized: the two Developer ID identities in the login keychain
  (`security find-identity -v` lists them), and a notary profile made once with
  `xcrun notarytool store-credentials <profile>`. Then:

  ```
  RAVE_SIGN_APP="Developer ID Application: <name> (<team id>)" \
  RAVE_SIGN_INSTALLER="Developer ID Installer: <name> (<team id>)" \
  RAVE_NOTARY_PROFILE=<profile> \
  bash installer/macos/build.sh --build-id <id>
  ```

  A build folder that already has the unsigned roots and pkg is signed and notarized
  with the same variables and `--build-id <id> --build-dir <folder> --stages
  sign,pkg,notarize`; `check` runs after `sign` by itself.
- `--stages` runs part of a build again; each stage reads what earlier stages recorded in
  `state/`. A stage uses again what an earlier run left in the build folder (downloads,
  the R library, the Python base; see "CI cache"); a new folder gives a fresh build.
- Stage `python` reaches the internet from a Python that conda just installed in
  `/private/tmp/rave-conda-<random>`. An outgoing firewall such as LuLu blocks that new
  program until it is allowed, and the stage then fails at `configure_python()`.

### CI

Two workflows, which this installer shares with the one for Windows
(`installer/windows/README.md`, "CI"). This section describes their macOS jobs, which run
on GitHub's `macos-15` runners (Apple silicon):

- `.github/workflows/installer-tests.yaml` runs the installer's offline tests and
  ravemanager's own tests (see "Tests") on pushes and pull requests that change
  `installer/`, ravemanager's `R/`, `inst/shell/` or `inst/launcher2/`, `DESCRIPTION`,
  `.Rbuildignore` or these workflows, and when started by hand. Its job `macos` runs them
  on macOS, and its job `windows` on Windows. The installer workflow also calls it, once
  for each system (input `system`; its job `macos-unit-tests` runs job `macos` only),
  because the pkg ships this checkout's ravemanager. Both `macos` (`common`, `cli`,
  `launcher`, `macos`) and `windows` (`common`, `cli`, `launcher`, `windows`) give each
  part a runner of its own, so they run in parallel and one that stops does not hold up
  the others. Job `macos` installs testthat, withr, httpuv, yaml, docopt and rave first,
  and fails if one of them or Python 3 is missing, because the tests would skip without
  them. Each runner runs `installer/tests/starter.R "$TEST_PART"` (the `launcher` runner
  has no Python with Django, so it skips launcher 2's Django tests, and also runs
  ravemanager's own tests). The starter installs the checkout into
  a temporary library: some tests start R processes of their own (`test-launcher.R` runs
  `inst/shell/launcher.R`, which calls `packageVersion("ravemanager")`, and
  `test-rave-cli.R` skips without it), and those find ravemanager only in a library. The
  test step runs offline: the dead proxy is in the
  step's `env:` as `http_proxy`, `https_proxy` and `all_proxy`, and the step exports the
  upper-case names from them. GitHub takes `env:` names case-insensitively, and refuses the
  whole workflow when one block has both `http_proxy` and `HTTP_PROXY` ("'HTTP_PROXY' is
  already defined"). A push cancels the run of an earlier push to the same branch, but
  never a called run: its concurrency group has the caller's run id (input `caller_run`)
  and its system.
- `.github/workflows/installer.yaml` builds the pkg and the setup program for Windows in
  one run. The names of its macOS jobs start with `macos-`; they need nothing from the
  Windows jobs, so a failure there does not hold back the pkg. It builds a pkg and tests
  it on fresh runners; when asked to publish, it also signs the pkg, notarizes it only
  once every macOS test passed, and puts it on a draft release. It runs only when started
  by hand (Actions, installer, Run workflow; GitHub offers that once the file is on the
  default branch), with these inputs:

  | Input | Default | Meaning |
  | --- | --- | --- |
  | `r_version` | `release` | the R version, for every installer: `release` (the `Release:` field of CRAN's `VERSION-INFO.dcf`) or a full version such as `4.6.2` |
  | `build_id` | (required) | the RAVE installer version, which is the build id: `YYYY.MM.N`. A test id, `0000.0.N`, is taken only without `publish` |
  | `use_cache` | true | start from the build cache. Unchecked, the build downloads and installs everything again, and its result becomes the newest cache entry (see "CI cache") |
  | `publish` | false | sign the pkg with the Developer ID certificates, notarize it with Apple once every macOS test passed, and put it on a draft GitHub release. Unchecked, the pkg is built unsigned and tested, and nothing goes to Apple or to the Releases page |

  Without `publish` the pkg is not signed. macOS does not open an unsigned pkg that a
  browser downloaded until its user allows it (System Settings, Privacy & Security), and
  what needs a signature (stage `sign`, and the signature check of `macos-test-install`)
  runs only in a run that publishes, still before Apple gets the pkg.

  Its secrets (Settings, Secrets and variables, Actions), all read only with `publish`:
  the first three by job `macos-build`, the last three by job `macos-notarize`:

  | Secret | What |
  | --- | --- |
  | `MACOS_DEVID_APP_P12` | the Developer ID Application certificate with its private key, exported from Keychain Access as a `.p12` file, in base64 (`base64 -i <file>.p12` prints one line) |
  | `MACOS_DEVID_INSTALLER_P12` | the same for the Developer ID Installer certificate |
  | `MACOS_P12_PASSWORD` | the password of both `.p12` files |
  | `NOTARY_KEY_P8` | the text of an App Store Connect API key's `.p8` file (App Store Connect, Users and Access, Integrations, Team Keys; Developer access is enough) |
  | `NOTARY_KEY_ID` | that key's id |
  | `NOTARY_ISSUER_ID` | the issuer id shown above the team keys |

  Its jobs for macOS (those for Windows are in `installer/windows/README.md`, "CI", and those
  for Ubuntu in `installer/linux/README.md`, "CI"):

  1. `inputs`, on `ubuntu-latest`, for every system, before any build runner starts:
     checks `build_id` (a test id with `publish` stops the run here), turns `release`
     into CRAN's current version, so that every installer gets the same R, and works out
     the other R of `macos-test-other-r` and the build id of B+1.
  2. `macos-build`: installs that R with `r-lib/actions/setup-r`. With `publish`, it runs
     `ci/setup-signing.sh sign`, which puts both certificates in a temporary keychain
     (first in the search list; deleted at the end of the job), checks that they give
     valid identities, and hands `RAVE_SIGN_APP`, `RAVE_SIGN_INSTALLER` and
     `RAVE_SIGN_KEYCHAIN` to the next steps. With `use_cache`, it restores the newest
     build cache of its R version into `$RUNNER_TEMP/rave-installer` (see "CI cache").
     It runs `build.sh` with every stage in `$RUNNER_TEMP/rave-installer`, always with
     `--no-notarize` (stage `notarize` records `Notarized: false`; job `macos-notarize`
     runs it later) and, without `publish`, with `--no-sign`, and moves the pkg aside with
     its SHA-256. Right after `build.sh` it uploads `macos-build-logs` (`logs/`, also when
     the build fails), before B+1 writes its own `info`, `app` and `pkg` logs over the
     build's, and then, when the build passed, saves a new cache entry.
     Then it builds B+1 (the build id with `N + 1`) unsigned from the same roots
     (`--stages info,app,pkg --no-sign`), for `macos-test-replace`; when B+1 fails, it
     uploads `logs/` again as `macos-build-logs-next`. It uploads the artifacts
     `macos-pkg` (the pkg and its `.sha256`, kept 14 days), `macos-pkg-next` (B+1, for
     `macos-test-replace` only; see job 5) and `macos-facts` (`BUILD`, `LOCK` and
     `state/*.dcf`).
  3. `macos-unit-tests`, beside `macos-build`: job `macos` of the workflow
     `installer-tests.yaml` (above), called with this run's id.
  4. Four test jobs after `macos-build`, each on a fresh runner, where it runs a script of
     `installer/macos/ci/` as the runner's account (an administrator with `sudo` and no
     password). They install the pkg before it is notarized: `installer -pkg` doesn't ask
     Gatekeeper.
     - `macos-test-install`: with `publish`, `pkgutil --check-signature` must find a
       Developer ID
       Installer signature. It adds
       a standard account, `ravetest`, and cuts the network of `root` (which runs the
       installer) and `ravetest` with a `pf` rule: their TCP and UDP to every interface
       but `lo0` is refused. The runner's own account keeps its network, which the
       runner needs to report to GitHub. Both accounts must fail to reach
       `cloud.r-project.org`. Then `sudo installer -pkg`, offline, with every item: it
       must add `rave` to `/usr/local/bin` and nothing else there but `R` and `Rscript`
       (CRAN's `postflight` links them on a runner without R), and each of RAVE's seven
       install scripts must have taken under 5 minutes, by the lines they log in this
       install's part of `/var/log/install.log` (Installer stops a script at 10).
       `rave --version` must name the build, Python's version (`(RAVE's environment)`)
       and Node.js's; the profile, the app and `current -> r<x.y>` must be there; and
       `/Applications/rave/bin` must hold exactly the 13 links of "RAVE's bin folder",
       each resolving.

       Then Python, Node.js and `rave run`, first for the runner's account (with every
       proxy variable on a closed port, since `pf` can't cut its network), then for
       `ravetest` (offline, through `sudo su -l ravetest`, a login shell: `sudo -u` would
       set `SUDO_USER`, which `rave` refuses): `rave configure python` must say Python
       works in RAVE's environment; `rave run python` must import ants and mne, with
       `sys.prefix` the environment; `rave run jupyter --version` must run (pip's scripts
       name the real path), and `rave run jupyter kernelspec list` must list the
       environment's `ir` kernel; `rave run node --version` must report the pin, and
       `rave run npx --version` must run; `rave run node -e
       'process.stdout.write("x")'` must write exactly `x` (so an MCP server can run under
       `rave run`); `rave run Rscript` must find `rave` in `<build>/library`; and
       `rave run printenv PATH` must start with `/Applications/rave/bin`, once. Between the
       two, the runner's account runs `ravemanager::configure_python()` under `rave run`,
       offline: it must succeed and change no file or link under `ExternBin/conda` (size,
       modification time and path, leaving out `pkgs/` and `__pycache__`), which shows
       that the shipped environment is complete. `ravetest`'s checks must write nothing
       into `ExternBin` or `bin` (no file there newer than a stamp made just before them).

       `rave start` must answer HTTP 200 for the runner's account (port 8799), and then,
       offline, for `ravetest` (port 8798); `ravetest`'s start must change nothing under
       `/Applications/rave` outside `data/`, `R/threeBrain` and the accounts' own folders
       (`UserPreferences/shared/users`).

       Right after the install, `UserPreferences/shared`,
       `UserPreferences/shared/data` and `UserPreferences/shared/users` must be owned by
       `root:staff`, group writable, with the
       inherited `staff` entry (`ls -led`); `<build>/UPDATED` must be `root:admin`, mode
       664, with `Change: RAVE installer <BuildId>`. Each
       account's snippet folder
       (`UserPreferences/shared/users/<account>/cache/R/raveio/rave-gists-main`)
       must link to `UserPreferences/shared/data/R/raveio/rave-gists-main`, and nothing may
       be at `~/Library/Caches/org.R-project.R/R/raveio/rave-gists-main`, which belongs to
       a RAVE installed without the pkg. `ravetest` adds
       files under `shared/data/R/rpyANTs` and `R/raveio`, and the runner's account must be
       able to change and delete them (the inherited `staff` entry).

       Then the changes `rave` makes, with the network for the runner's account: `ravetest`'s
       `rave update`, `rave install r-...`, `py-...` and `pip-...` must say it needs an
       administrator, and `sudo rave update` and `sudo rave install` that RAVE doesn't run
       under sudo. The runner's `rave install r-fortunes`: `UPDATED` must
       differ, say `Change: rave install r-fortunes` and `UpdatedBy: <the runner's
       account>`, and stay group writable. `rave install pip-pyfiglet` and `rave install
       py-humanize` (small pure Python packages that are not in `LOCK`, so the install adds
       them) must leave numpy's and scipy's versions as they were, and the packages must
       import. Plain R must have no `/Applications/rave`
       path in `.libPaths()`, load ravemanager from R's own library, and be the pkg's R
       minor. Last, `uninstall.sh --yes`: R still runs, `data/` and `profiles/` stay, and
       the build, `current`, `ExternBin`, `bin`, the app, the link and the receipts
       (Python's and Node.js's included) are gone.
     - `macos-test-other-r`: R of another minor first (`oldrel` when the pkg's R has the
       release's minor, otherwise `release`). The install unticks the two optional items,
       Node.js and Caddy, with a choice changes file (`ci_untick`; `installer
       -applyChoiceChangesXML`). A silent install goes ahead; R is then the pkg's minor, and
       `rave --version` names the build, but not Node.js. There must be no
       `ExternBin/nodejs` or `ExternBin/caddy`, and `/Applications/rave/bin` must hold only
       `R`, `Rscript`, `pandoc`, `rave` and the links of Python for RAVE (`conda`,
       `dcm2niix`, `jupyter`, `pip`, `python`, `python3`), which is required. `rave run node`
       must run the runner's own node, outside `/Applications/rave` (on a runner without
       node, `rave run` must say `command not found`); and `rave start` must answer.
     - `macos-test-replace`: installs B; sets `paths/data` in `rave.dcf`, and adds a file to the
       build's library, one to the environment's `site-packages` and one to
       `ExternBin/nodejs`; installs B+1, whose seven RAVE install scripts must each have
       taken under 5 minutes, by this install's part of `/var/log/install.log` (the
       heaviest install: the old Python and Node.js are moved aside and deleted). `BUILD`
       must then say B+1; the three added files must be gone, and so must every folder
       moved aside (`.replaced-r<x.y>`, `ExternBin/.replaced-conda`,
       `ExternBin/.replaced-nodejs`); `rave configure python` and `rave run node
       --version` must work; `rave.dcf` must keep the edit, and RAVE must start.
     - `macos-test-official-rave`: R of the pkg's version, with ravemanager and praise in R's
       default personal library, a RAVE settings file under
       `~/Library/Preferences/org.R-project.R` and a file in `~/rave_data`. After the
       install those files must be unchanged, `.libPaths()[1]` must still be the personal
       library, and praise must still load from it.
  5. `macos-remove-next`, on `ubuntu-latest`, once `macos-test-replace` passed: deletes
     the artifact `macos-pkg-next`, so the run offers build B only (B+1 is never
     released). When `macos-test-replace` fails, `macos-pkg-next` stays, 3 days, to look
     into. It may change the run's artifacts (`actions: write`), and it runs nothing from
     the checkout; when the deletion fails, it warns and the artifact expires on its own.
  6. `macos-purge-cache`, on `ubuntu-latest`, once `macos-build` passed (which saved this
     run's cache entry): removes the older build caches of the same R version on the same
     branch (keys `macos-installer-<R version>-*` other than this run's), through GitHub's
     REST API (`gh api`, `repos/<repo>/actions/caches`), since no run restores them again
     (see "CI cache"). It may change the repository's caches (`actions: write`) and runs
     nothing from the checkout. When it can't list the caches, doesn't find this run's
     entry, or can't delete one, it warns and leaves the rest; GitHub still drops the least
     recently used entries past the repository's limit.
  7. `macos-notarize`, only with `publish`, and only once `macos-build`,
     `macos-unit-tests` and the four test jobs passed, so Apple sees only a pkg that
     passed every macOS test. It
     installs the pkg's R, checks the pkg against its `.sha256`, puts the build's
     `state/*.dcf` (from `macos-facts`) and the pkg into a new build folder, runs
     `ci/setup-signing.sh notarize` (the API key, removed at the end of the job), and
     runs `build.sh --stages notarize`: Apple's notary service, the ticket stapled to the
     pkg, `stapler validate`, and Gatekeeper, which must accept the pkg as notarized.
     Stapling adds the ticket to the pkg file only; the signed contents stay the ones the
     tests installed. It uploads `macos-notarize-logs` (`logs/`, also when it fails) and
     `macos-pkg-notarized` (the stapled pkg and its `.sha256`, kept 14 days).
  8. `macos-release`, on `ubuntu-latest`, only with `publish`, and only when
     `macos-notarize` passed: a draft GitHub release, `macos-installer-<BuildId>`, of the
     workflow's commit, with the notarized pkg, its `.sha256` and `LOCK` (as
     `RAVE-<BuildId>-R<x.y>-arm64-LOCK.dcf`), and the SHA-256 and `BUILD` in its notes. A
     maintainer publishes the draft. A GitHub release takes files under 2 GiB only, which
     is why stage `pkg` stops above that. Only this job and the one that releases the
     setup program for Windows may write to the repository (`contents: write`); the others
     can only read it.

  Every workflow uses `actions/checkout@v7`, `actions/upload-artifact@v7`,
  `actions/download-artifact@v8` and `actions/cache@v6` (its sub-actions
  `actions/cache/restore` and `actions/cache/save`); their older majors run on Node.js 20,
  which GitHub's runners warn is deprecated.

  The scripts in `ci/` stop at once anywhere but on GitHub's own runners
  (`ci_require_runner`: `GITHUB_ACTIONS=true` and `RUNNER_ENVIRONMENT=github-hosted`),
  because they install the pkg, add an account and change the firewall. Don't run them on
  your own Mac.

### CI cache

The build job keeps a cache per R version (`actions/cache/restore@v6` and
`actions/cache/save@v6`), so a run doesn't download and install everything again. Stage
`python`'s conda and pip installs are what it is mostly for; phase 1's downloads took
seconds.

- Key `macos-installer-<R version>-<run id>`, restore key `macos-installer-<R version>-`.
  The R version is the input `r_version`, or for `release` the version job `inputs`
  reads from CRAN's `VERSION-INFO.dcf`. Each run restores the newest entry of its R
  version and, when the build passes, saves a new one: an entry can't change, which is
  why the run id is in the key. Job `macos-purge-cache` then removes the older entries of that
  R version on the same branch, so one entry per R version and branch stays (the
  maintainer's request, 2026-12-14); other R versions' entries stay until GitHub drops the
  least recently used entries past the repository's cache limit. A rerun of the same run has the same run id, so when the first
  attempt saved, the rerun's save finds the key taken and saves nothing (actions/cache
  logs that, and the step passes).
- What it holds, in `$RUNNER_TEMP/rave-installer`, which is the build folder of every run
  (actions/cache needs the same paths in the restore and the save):
  - the downloads that `download_https()` uses again when they are there: CRAN's R pkg
    (`cran/*.pkg`), pandoc's zip, Node.js's and Caddy's tarballs, Miniforge's installer, the template
    zips (`downloads/templates`, named by URL), and `downloads/macos-libs` and
    `downloads/tools` (the libraries for compiling, and gfortran's pkg);
  - the build tool library (`tools-lib/`, holding `pak`) and the R library (`roots/build/library`);
  - the Python base and environment, `roots/conda`, with `state/python.dcf`, whose facts
    and `PythonInputsSHA256` fingerprint stage `python` checks before it reuses or rebuilds
    them.

  Not the pipelines' and snippets' archives (named by commit, they would pile up) or pak's
  cache.
- How the stages use it: stage `library` keeps `pak` in `tools-lib/` and the R library and
  makes the call
  `ravemanager::install()` makes, so RAVE's packages update from r-universe, other
  packages are upgraded only when a package needs a newer version, and packages nothing
  shipped needs are removed. Stage `python` skips rebuilding and prefix rewriting completely
  when `PythonInputsSHA256` matches and the cached `roots/conda` is intact (keeping its
  Developer ID signatures; stage `check` still tests it offline, and a run without
  `use_cache` skips the cache). When only the inputs changed (not the Miniforge or Python minor pins), it uses the
  base again, `configure_python()` installs only what is missing, and its gates and the
  offline completeness check run as in a fresh build. A template
  zip is used again only for the same URL, and stage `assets` removes the zips the pins
  no longer name, so an entry doesn't carry them.
- The cached roots were saved after stage `sign`, so their files can carry the
  signatures of an earlier run with `publish`. Stage `sign` keeps a signature that is
  already what it makes and signs every other file again, so the pkg is signed as a fresh
  build's would be.
- A run without `use_cache` skips the restore: the build downloads and installs
  everything, and its result is saved as the newest entry.
- Side effect: with the cache, the shipped library's CRAN packages are upgraded only when
  something needs a newer version, until a run without `use_cache`. A cached build can so
  ship older CRAN packages than a fresh build would; run without `use_cache` now and then,
  for example for a release.
- Local builds follow the same rule: a stage uses what an earlier run left in the build
  folder, and deleting the folder (as `smoke-test.sh` does) gives a fresh build.

### Files

In `installer/macos/`:

| File | Role |
| --- | --- |
| `build.sh` | options, stage runner, hermetic environment, R-minor guard |
| `pins.dcf` | the pinned pandoc, Python, Miniforge, Node.js and Caddy versions (with the SHA-256 of Miniforge's installer and of Node.js's and Caddy's tarballs), repositories, templates, libraries for compiling and gfortran pkg |
| `steps/r.sh`, `steps/library.R`, `steps/assets.R`, `steps/pandoc.sh`, `steps/python.R`, `steps/nodejs.sh`, `steps/caddy.sh`, `steps/info.R`, `steps/check.R` | stages 1 to 9 (`library.R` and `assets.R` run the ones in `installer/common/steps/`) |
| `steps/app.sh`, `steps/buildtools.R`, `steps/pkg.sh` | stages 10, 11 and 13 |
| `steps/sign.R`, `steps/notarize.sh` | stages 12 and 14 |
| `entitlements/conda.plist`, `entitlements/node.plist` | the entitlements stage `sign` gives the programs under `roots/conda`, and a `node` it signs itself |
| `ci/lib.sh` | functions the CI scripts share; `ci_require_runner` stops them anywhere but on GitHub's own runners |
| `ci/setup-signing.sh` | CI jobs `macos-build` (`sign`: the certificates) and `macos-notarize` (`notarize`: the notary key), from the repository's secrets |
| `ci/test-install.sh`, `ci/test-other-r.sh`, `ci/test-replace.sh`, `ci/test-official-rave.sh` | the CI test jobs of the same names, with `macos-` in front |
| `R/helpers.R` | build helpers; those that the Windows build uses too are in `installer/common/R/helpers.R` |
| `payload/bin/rave` | the pkg's `rave` command: the launcher file that runs the front in Python, `installer/cli/`, which Windows ships too (see "The `rave` command") |
| `retired/rave` | the bash script that was the pkg's `rave` command until 2026-12-29; soft-retired: kept for reference, not installed, not tested by CI, not kept in step (decision 21) |
| `rave-debug.sh` | for debugging: runs this checkout's front, `installer/cli/rave-script.py`, on a vanilla RAVE install (R, `ravemanager::install()`, `configure_python()`), with no build, with `/Applications/rave/ExternBin/conda/bin/python` when there is one, else the `python3` on `PATH` (`RAVE_SCRIPT` may name the retired bash script instead); its values to fill in, and what it keeps in `~/Library/Caches/org.R-project.R/R/ravemanager/debug`, are at its top |
| `payload/uninstall.sh` | the uninstaller |
| `scripts/build/preinstall`, `scripts/build/postinstall` | the build component's scripts |
| `scripts/app/preinstall` | the app component's script |
| `scripts/externbin/preinstall`, `scripts/externbin/postinstall` | the Python, Node.js and Caddy components' scripts (they share them) |
| `app/RAVE.swift`, `app/Launcher.swift`, `app/rave-app.sh` | the app: its window and menus, its launcher logic, and the helper for starting RAVE without the launcher |
| `Distribution.xml.in` | the product definition |
| `resources/{welcome,readme,license,conclusion}.html` | Installer screens |
| `.gitignore` | ignores `/build/`, the folder `installer/macos/build/` only; a plain `build/` also hid `scripts/build/`, so CI's checkout lacked the build component's scripts |

Outside this folder: ravemanager's `R/profiles.R` and `R/profile-pkg.R` (the profile
support), with tests in `installer/tests/common/test-profile-dcf.R` and
`installer/tests/common/test-profile-pkg.R`; `installer/common/`, the steps, helpers and
license texts of the build that the Windows installer (`installer/windows/`) uses too; `installer/cli/`, the
`rave` command in Python, which Windows has; the tests of the installer and the launchers,
`installer/tests/` (see "Tests"); RAVE's logo, `installer/rave-logo.icns` (the app's
icon); and the workflows `.github/workflows/installer.yaml` and
`.github/workflows/installer-tests.yaml` (see "CI").

### Tests

- The tests of the installer, the `rave` command and the launchers are in
  `installer/tests/`, which R CMD check never reads (`installer/` is in `.Rbuildignore`),
  split into five parts: `common/` (`helper-cli.R`, `helper-build.R`,
  `test-build-helpers.R` for the helpers that both builds share, the profiles,
  `install()`, Python and system helpers), `cli/` (`test-cli*.R` for the R code behind
  `rave`, `test-rave.R` with `helper-fake-root.R`, `fake_rave.py` and `fake_rscript.py`,
  and `test-rave-cli.R` for Homebrew's `rave` on macOS), `launcher/` (`test-launcher.R`
  and `test-launcher2.R`), `macos/` (macOS only: `test-helpers.R`, `test-build.R`,
  `test-scripts.R`, `test-ci.R` and their `helper-fake-root.R` and `swift/`), and
  `windows/` (Windows only: Python tests of the Windows installer; see
  `installer/windows/README.md`). From the repository root: `npm test` (or
  `Rscript installer/tests/starter.R`) runs the parts for the current system in order:
  `common`, `cli`, `launcher`, then `macos` (on macOS) or `windows` (on Windows); with
  names of parts (e.g. `Rscript installer/tests/starter.R cli launcher`, or
  `npm run test:cli`, `npm run test:launcher`, ...), only those run. `common/`,
  `cli/test-cli*.R` and `launcher/` each run in one R with this checkout loaded;
  `cli/test-rave.R` (for the front in Python; on macOS in the installed layout, through the
  launcher file; first for the soft-retired bash script too when `RAVE_TEST_COMMAND` is
  `bash`), `cli/test-rave-cli.R` (on macOS) and each file of `macos/` run
  in an R of their own (see `installer/windows/windows-notes.md`, "Tests on Windows").
  The R tests' stand-ins need Python 3: `RAVE_TEST_PYTHON`, else the `python3` on
  `PATH`; without it their tests are skipped. `launcher` also runs launcher 2's Django
  tests (`manage.py test launcher` in `inst/launcher2`, with a scratch
  `RAVE_LAUNCHER2_HOME` and no other `RAVE_LAUNCHER2_*` variables) with the Python
  in `RAVE_TEST_PYTHON`, else `/Applications/rave/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python`
  (skipped when neither exists). The starter runs the R tests offline (dead proxy), with
  `NOT_CRAN=true` and without `TEST_INSTALLATION`, after installing this checkout into a
  temporary library that comes first in `R_LIBS` and that `RAVE_TEST_LIBRARY` names, for the
  tests that start R processes of their own; R's library is not touched. Every part runs to
  its end, the R tests through `part.R`, whatever fails (testthat alone would stop after the
  file with the 10th failure). Then the starter names the tests that failed, with the first
  lines of what each says, and ends with status 1. It also ends the programs that the tests of
  a part left running, and names them. On GitHub it stops a part after 40 minutes, and writes an
  annotation of the run for each part that failed, with the test that ran when it was stopped:
  everyone can read those, while a job's log needs a sign-in.
  One file: `testthat::test_file("installer/tests/macos/<file>")`.
- ravemanager's own tests (`tests/testthat`, the ones R CMD check runs):
  `Rscript -e 'testthat::test_local(stop_on_failure = TRUE)'`. The workflow
  `installer-tests.yaml` runs all parts and these, on GitHub, offline (see "CI").
- Tests use temporary roots, a scratch `HOME` and the dead proxy `http://127.0.0.1:9`.
  They never touch the real `~/rave_data`, `/Applications/rave`, `/usr/local/bin`, R's
  library, or `/tmp/tmp-rave-cache-*`.
- `test-build.R` is offline. It runs `build.sh` in a clean environment for the options,
  the guard (with a stand-in Rscript), the stage runner and the hermetic environment (with
  stand-in steps from `RAVE_BUILD_STEPS`, in a build folder whose path has a space and
  parentheses), and the real `info`, `app` and `pkg` stages on prepared state. For `pkg`
  the state has small roots (with extended attributes and a `.DS_Store`), a stand-in for
  CRAN's R pkg made with `pkgbuild` and `productbuild` in CRAN's shape, and, in one test,
  a stand-in for gfortran's pkg made with `productbuild --package`, which writes the
  Distribution in the real one's shape. It expands the product and checks the components,
  `PackageInfo`, `Bom` owners, payloads, scripts and Distribution. It runs the
  Distribution's installation check with `osascript -l JavaScript`. It
  tests the helpers of the other stages without running those stages: the link check on
  copies of jsonlite's library (one changed with `install_name_tool`), the load check on
  tiny packages it installs into temporary libraries, the pipelines' package check on a
  made-up pipelines folder, the smoke layout and its before-and-after comparison (with
  writes made by the test), and the smoke start with a stand-in `rave`
  that serves HTTP 200 on `127.0.0.1` with httpuv (skipped when httpuv is not installed),
  and the libraries for compiling: the repository choice and the `BuiltWith` closure on
  a made-up index, and unpacking on tarballs it makes. It never runs the `r`, `library`,
  `assets`, `pandoc` or `buildtools` stages, or the real smoke start. It runs the real
  `sign` stage with the ad hoc identity (`RAVE_SIGN_APP=-`) on a program and a library it
  compiles with `cc` (skipped without Apple's developer tools), and `sign_roots()` with a
  stand-in `codesign` that records its `HOME` and fails the first tries; the `pkg`
  stage's signing checks (with a made-up Installer identity, which `productbuild` then
  cannot find), and its tries and `HOME` with a stand-in `productbuild`
  (`RAVE_BUILD_PRODUCTBUILD`); and the real `notarize` stage with stand-ins for `xcrun`
  and `spctl` (`RAVE_BUILD_XCRUN`, `RAVE_BUILD_SPCTL`) that answer as Apple's tools do,
  record `xcrun`'s `HOME`, and fail the first staples when told to. The tests set
  `RAVE_BUILD_RETRY_WAIT=0`. Nothing signs with a Developer ID or reaches Apple.
- For phase 2, `test-build.R` runs, offline: stage `nodejs` on stand-in tarballs (a wrong
  SHA-256 is refused, a version mismatch fails); stage `python`'s refusal to start without
  its pins or the build library, before any download; the conda stage folder's length;
  `rewrite_prefix()` on a text file, a binary with the path in a NUL-padded string, a link
  and a `.pyc`-like file (modes and times kept), `prefix_leftovers()`, `adhoc_resign()`
  and the object-file check (`macho_filetype()`); the Python `LOCK` from a made-up
  `conda-meta` and pip `dist-info`; the completeness check on a stand-in second
  `configure_python()`; stage `library` keeping a library it finds, with a stand-in pak,
  and `library_extras()`; template zip names; stage `sign` with conda's and Node.js's
  roots (entitlements through a stand-in `codesign`'s arguments, a kept `node`, a skipped
  object file); and gates (f) to (h) and the link check's extra prefix on stand-ins.
  Stages `python` and `nodejs` themselves ran for real only at STOP H.
- `test-scripts.R` runs the build's preinstall and postinstall, the app's preinstall, the
  Python and Node.js scripts and `uninstall.sh` against temporary roots (not as root, so
  no owners change and no receipt is forgotten), and the app's helper `rave-app.sh` with a
  stand-in `rave` that serves HTTP with httpuv. For phase 2 it checks that the Python and
  Node.js scripts move the old folder aside and remove it, and refuse another install
  location; that every script logs how long it took, also when it fails; that the build
  postinstall makes `bin/` with links only to what is installed, relative inside the
  root, and removes anything else, the same on a second run; that only the `rave` link
  goes into `/usr/local/bin`; and that the uninstaller forgets Python's and Node.js's
  receipts (with a stand-in `pkgutil`, `RAVE_PKGUTIL`). For the postinstall's last step
  it stands in for the account at the screen (`RAVE_CONSOLE_USER`), with a scratch home
  and a made-up R library that holds `rave`: the step must write `local.dcf` and copy
  the template models; be skipped without an account; and, when R fails or runs past
  its time (`RAVE_VANILLA_SECONDS`), log it and let the install go on. The uninstaller
  must say when it removes accounts' RAVE settings with `UserPreferences`.
- `test-ci.R` checks the CI scripts without running them (they change the Mac): every
  script in `ci/` passes `bash -n` and calls `ci_require_runner` before anything else;
  the functions of `ci/lib.sh` that only read text (`ci_require_runner`,
  `ci_identity_name`, `ci_expect_refusal`, `ci_build_fact`), in an environment with only
  `PATH` and `HOME`; the functions of `ci/lib.sh` that need no `sudo` (`ci_untick`,
  whose file must pass `plutil -lint`; `ci_list`; `ci_bin_links`; `ci_only_added`;
  `ci_tree_snapshot`; `ci_check_durations`) on temporary folders; and that the job and
  session id patterns in `ci/test-install.sh` and `bin/rave` are ravemanager's. In a git
  checkout, git must ignore nothing under `installer/` but `installer/macos/build/` and
  what is in `installer/cert-broker/` (its private files, such as `allowed_ips.txt`, stay
  out of git, and the pkg build reads nothing there). No test checks what the workflows,
  the install test scripts or this README say.
- `test-build.R` also runs stage `pkg` from a copy of `installer/macos` that lacks one of
  the components' install scripts, which must stop the stage and name the file, and stage
  `notarize` alone on the records of a build made with `--no-notarize`, as CI's job
  `macos-notarize` does.
- `test_file()` leaves an empty `installer/tests/macos/_snaps` folder behind; git doesn't
  track empty folders, so it can be deleted.
- A real install of a new build is tested on a clean Mac or a macOS VM, because the pkg
  always installs R, replaces ravemanager in R's library, and must never share a Mac with
  the Homebrew RAVE. This is an implementation choice (open to change).

### Not decided yet

- Whether to wrap the pkg in a DMG.

## For users

- Install: open the pkg and follow the Installer. It installs R too, and needs no
  network. When a build replaces an older one, quit RAVE in every account first.
- Start RAVE: run `rave start` in Terminal (it opens RAVE in the web browser), or
  `rave job start --type=rave_session` to run it in the background (`rave job list` shows
  it, `rave job stop <job>` stops it); `rave --help` lists the commands. RAVE.app waits
  for the rebuilt launcher: until then it reports that the launcher stopped before it
  was ready.
- RAVE's Python and Node.js (when installed): `rave run python`, `rave run jupyter lab`,
  `rave run node`, `rave run npx ...` run them with RAVE's setup, offline; `rave configure
  python` checks the Python. Nothing named python or node goes into `/usr/local/bin`.
- To have RAVE's programs on your own `PATH` without `rave run` (an optional choice; it
  puts RAVE's `python`, `node`, `R` and `pandoc` ahead of any others you have), add this
  line to `~/.zprofile`, then open a new Terminal window:

  ```
  export PATH="/Applications/rave/bin:$PATH"
  ```

  Remove the line to undo it. RAVE itself doesn't need it.
- Subject data goes to `/Applications/rave/data/` by default (`data_dir`, `raw_dir`,
  `bids_dir`), shared by every account on the Mac. An administrator moves the folders for
  everyone in `/Applications/rave/profiles/rave.dcf` (`paths/data`, `paths/raw`,
  `paths/bids`); RAVE reads that file at every start. To use other folders in one
  account, copy the file, edit the copy, and set `RAVE_PROFILE_PATH` to it, in the shell
  or in `~/.Renviron`, or name it for one command with `--profile`, as in
  `rave start --profile ~/my-rave.dcf` (see "Choosing the profile").
- Deleting `/Applications/rave` by hand deletes the default subject folders too; the
  uninstaller keeps them.
- Plain R (R.app, RStudio, Positron) uses this RAVE after
  `ravemanager::use_profile("/Applications/rave/profiles/rave.dcf")`.
- RAVE's runtime folder (its tensor cache and sessions) is `/tmp/tmp-rave-cache-<id>`,
  where `<id>` is what `md5 -q -s "$USER" | cut -c1-8` prints.
- Updates: an administrator runs `rave update` (it needs the network) or installs a newer
  pkg; `rave install r-<name>` adds a package to RAVE's library. Both change RAVE for
  every account, so standard accounts are refused. With a personal profile that names a
  library of the account's own, `rave update --profile <file>` and `rave install
  --profile <file> ...` change only that library, from any account; `rave update` also
  updates the pipelines and the snippets in the folders the profile names, which are the
  shared ones until the profile names its own (see "The profile").
- A RAVE installed with `ravemanager::install()` in the same account keeps working, and
  the two don't share RAVE's settings file: this RAVE keeps its settings in the account's
  folder inside `/Applications/rave` (decision 13). The installer gives the account at
  the screen a profile for that RAVE, `local`, which the launcher lists; any other
  account runs `rave profile vanilla` once (see "A profile for the account's own RAVE").
  Don't install the pkg on a Mac that has the Homebrew RAVE (`rave-ieeg`).

## For IT

- Silent install, also with no one logged in (MDM, Jamf):
  `sudo installer -pkg RAVE-<BuildId>-R<x.y>-arm64.pkg -target /`. It goes ahead when the
  Mac's R is another minor, and R `<x.y>` then becomes the Mac's R (the Installer app
  warns first).
- Choices: R GUI, Node.js and Caddy are ticked; Tcl/Tk, Texinfo and "Libraries for
  compiling" are not; Python for RAVE is required, as the build and the app are (see
  "Installer components"). To change them (for example to leave out Node.js,
  `org.rave-ieeg.rave.nodejs`, or Caddy, `org.rave-ieeg.rave.caddy`), list the choices with
  `installer -showChoiceChangesXML -pkg <pkg>`, keep the entries to change in a file with
  `attributeSetting` 1 (ticked) or 0, and install with
  `sudo installer -applyChoiceChangesXML <file> -pkg <pkg> -target /`.
- HTTPS: off by default (`HTTPS: no`). Only when enabled in Admin Tools (or set to
  `HTTPS: auto`) with Caddy installed does the launcher ask `https://cert.dipterix.org` for
  a certificate and publish its name and the Mac's private address in DNS (see "HTTPS for
  the launcher").
- Uninstall: `sudo /Applications/rave/r<x.y>/uninstall.sh --yes` (`--dry-run` lists what
  it would remove). It keeps R, `/Applications/rave/data`, `/Applications/rave/profiles`,
  the libraries for compiling, and what each account has in its home folder (R's own
  settings and caches, its profiles and its logs); Uninstall says how to remove each. It
  removes `/Applications/rave/UserPreferences`, and with it each account's RAVE settings
  and cache for the pkg's profile.
- An install with no one at the screen (MDM, ssh) makes no `local.dcf`: an account that
  has a RAVE of its own, installed with `ravemanager::install()`, runs
  `rave profile vanilla` once to get a profile for it.
- One pkg per R minor, for Apple silicon only. Every account on the Mac uses the same
  RAVE, and only administrators can change its packages (a personal profile may name a
  library of its own; see "The profile").
- Before deploying a pkg: `pkgutil --check-signature <pkg>` shows its Developer ID
  Installer signature, and `spctl --assess --type install -vv <pkg>` must say
  `source=Notarized Developer ID`. The release lists its SHA-256.

## Licenses and sources

The pkg as a whole is released under the GNU General Public License, version 3, because
RAVE uses R packages that are under it. ravemanager itself stays under the MIT License, and
every part keeps its own license.

FreeSurfer's license, for the templates, allows copies and changes, but asks for its whole
text, after a sentence of its own, in every copy, and for a mark on changed ones. So the
License screen shows it, and stage `assets` puts it into each template's folder. It is not
compatible with the GPL, and need not be: a template is data beside the programs (the GPL's
section 5 calls this an aggregate). A template of another origin stops the stage
(`check_template_licenses()`): add its license to `installer/common/licenses/` and to both
installers' license texts first.

The License screen (see "Screens") lists every component with its license and where its
source is: ravemanager (`LICENSE.md`); R (GPL 2 or 3; CRAN and mac.r-project.org); each
package of the build's library with its version, license and repository (CRAN and its
archive, r-universe, GitHub); the pipelines' and snippets' commits on GitHub, and the
templates; pandoc (GPL-2.0-or-later, `jgm/pandoc` on GitHub); Python for RAVE: Miniforge
and conda (BSD-3-Clause, `conda-forge/miniforge` on GitHub), Python (PSF License), and
every package of its `LOCK` with its version, license and source (conda-forge, whose
recipes are its feedstocks on GitHub, and PyPI); Node.js (MIT, with the licenses of the
code it includes, from its `LICENSE` file; nodejs.org); Caddy (Apache-2.0,
`caddyserver/caddy` on GitHub); and the libraries for compiling
(mac.r-project.org, `R-macos/recipes`) and GNU Fortran, when included. The pkg ships no
sources archive (decision 20).

## Why it is built this way

Each entry is a requirement from the maintainer, except the parts labeled "implementation
choice (open to change)". S1 and S2 are two settled ground rules; decisions 1 to 20 cover
the rest, and P1 to P24 the choices of phase 2 (Python, Node.js and `rave run`).

Earlier requirements:

- **RAVE comes already installed in the pkg.** Rejected: installing RAVE at install time,
  with R running as root (slow, half-installed on failure, and hard to debug under MDM);
  shipping a separate copy of R inside `/Applications/rave` so the Mac's R stays as it is
  (R can't be moved out of its framework folder); an online bootstrapper (fails offline).
- **Signed and notarized.** Developer ID Application and Installer certificates exist. The
  secrets may live in this repository's GitHub Actions.
- **Notarized only after every test passed.** CI's job `macos-notarize` runs only once the unit
  tests and the four install tests passed on the signed pkg, so a run that fails a test
  sends nothing to Apple.
- **R release by default.** The build accepts any R version; only release is tested.
- **The pkg's RAVE is a ravemanager profile** that base R can read (DCF, `read.dcf()`). The
  pkg's `rave` calls `use_profile()` on `Sys.getenv("RAVE_PROFILE_PATH", <pkg profile>)`,
  always with the pkg's own ravemanager and never with `auto_install`.
- **Everything goes under `/Applications/rave`**, with `/Applications/rave/data` (the pkg's
  `~/rave_data`) and `/Applications/rave/profiles`. Subject paths can't be hard-coded:
  about 90% of users move them.
- **A RAVE installed the official way keeps working**: installing the pkg doesn't touch its
  user library, settings or data.

Decisions:

- **S1. The pkg always installs its own R version** (CRAN's R `<x.y.z>` components).
  Why: the maintainer requires it. Package binaries are built for one R minor and link to
  that R's `libR.dylib` by its full path, so a RAVE library works only with the R it was
  built for, and R can't be moved out of its framework folder.
  - Implementation choice (open to change): CRAN's own choices for its four components,
    with only the framework required. CRAN's installer selects all four by default; here
    Tcl/Tk and Texinfo start unticked, because they install into `/opt/R/arm64` and
    decision 3 says a default install writes nothing to `/opt` (see Installer
    components).
- **S2. The pkg and the Homebrew RAVE (cask `rave-ieeg`) are never installed together**
  and don't need to be compatible. Decisions made for the Homebrew version don't carry
  over, and neither does the state of the maintainer's own Mac.
  Why: users never install the Homebrew RAVE together with the pkg. Nothing here
  accommodates the Homebrew cask.
- **1. No check for a Homebrew RAVE.** Only this README says not to mix the two.
  Why: follows from S2.
- **2. When the Mac's R is another minor, Installer warns first.** The user continues or
  cancels; a silent `installer -pkg` goes ahead.
  Why: installing another R minor makes it the Mac's R, and packages installed for the old
  minor must be installed again. People at the screen can cancel; a silent MDM install
  can't answer, so it continues.
- **3. "Libraries for compiling" is optional and unticked.** A default install writes
  nothing to `/opt`.
  Why: the compile libraries only matter for building packages from source.
  - Implementation choice (open to change): the libraries are hdf5, fftw and pkgconfig
    with what they were built with, and GNU Fortran joins the same choice when its pkg is
    Developer ID signed and Gatekeeper accepts it.
- **4. The build's ravemanager also goes into R's own library**, replacing a copy already
  there.
  Why: so plain R (R.app, RStudio, Positron) can apply the profile with
  `ravemanager::use_profile(...)`.
  - Accepted limit: R's own library comes last in `.libPaths()`, so a ravemanager in a
    personal library loads first, and an older one can't read the profile.
  - Accepted limit: admins who keep packages in R's library (CRAN makes it admin-writable)
    get their copy replaced.
  - Implementation choice (open to change): the postinstall makes the copy and adds the
    marker file `RAVE-INSTALLER`, holding the build id. `rave update` refreshes the copy,
    and uninstall removes it, only while the marker is there.
- **5. The pkg's `rave` is a separate script that ships only in the pkg.** Homebrew's
  `inst/shell/rave` doesn't change.
  Why: keeps Homebrew's script untouched (S2).
- **6. Commands: `start`, `run`, `--version`, `--help`, `install r-<name>`, `update`,
  `configure python`.**
  Why: the maintainer's choice. `start`, `--version` and `--help` are the commands that
  `inst/shell/launcher.R` already handles, so the `rave` command runs that launcher unchanged.
  `rave run <program>` runs a program with RAVE's resources and "the full RAVE setup"
  (the maintainer's idea and answer, 2026-12-13): RAVE's Node.js and Python are reached
  through it, not through links in `/usr/local/bin` ("no breaking userspace except for
  R.app"), and the processes the program starts get RAVE's packages too.
  - Implementation choice (open to change): `configure python` only checks the
    installer's Python, offline (the phase 2 plan's picks P10 (a) and P11 (a), left as
    proposed). Revised in phase 3: `rave install py-<name>` and `pip-<name>` now add
    Python packages, and never change the numpy and scipy already in the environment.
  - `rave update` and `rave install` refuse while any RAVE of the build is running,
    because replacing packages under a running RAVE can make it fail (`install` upgrades
    the dependencies of what it installs). The maintainer's decision (2026-12-23): the
    refusal stays the default, `--stop-running` stops the running RAVEs first, and
    `--ignore-running` goes on while they run, on macOS and Linux only (Windows locks a
    loaded library); the launcher asks which it is to be.
  - The maintainer's decision (2026-12-12, answer M5): `start`, `install` and `update`
    refuse under `sudo` (when `SUDO_USER` is set), so that no files owned by another
    account end up in the caller's home folder. Root without `sudo` (MDM) still works.
    The phase 2 plan, which the maintainer approved, adds `run` and `configure python`.
- **6b. One RAVE library per build.** The shipped library is the only RAVE library on
  `.libPaths()`, and `rave install` and `rave update` install into it in place. Going back
  to the shipped versions means reinstalling the pkg.
  Why: there should be only one RAVE library for the pkg's version. Upgrades happen in
  place, so nobody reinstalls the pkg to upgrade.
- **6c. `rave update` upgrades all of RAVE in that library** (it needs the network).
  Why: the maintainer chose upgrading all of RAVE.
- **7. A new build replaces the old one.** `/Applications/rave/data` and
  `/Applications/rave/profiles` stay.
  Why: the maintainer's choice: new replaces old.
  - Implementation choice (open to change): a build of the same R minor is moved aside
    before the payload and deleted afterwards, so the new payload never mixes with
    packages that `rave update` changed. Older R minors' folders are deleted. The Welcome
    screen asks users to quit RAVE first; nothing is killed.
- **8. The app is `/Applications/RAVE.app`, the same name for every build.**
  Why: the maintainer's choice.
  - Implementation choice (open to change): the app keeps its log and pid file in
    `~/Library/Logs/RAVE/`, and shows start warnings in a dialog, because app users never
    see Terminal output otherwise.
- **9. `/usr/local/bin/rave` always links to the installed build's `rave`.** A file there
  that isn't our link is left alone.
  Why: the maintainer's choice: always link.
- **10. A bad `RAVE_PROFILE_PATH`: warn, list the problems, and start with the pkg's
  profile.**
  Why: a typo must not stop RAVE, but the user must see it.
  - Implementation choice (open to change): a broken `rave.dcf` stops RAVE, because there
    is nothing left to fall back to.
  - Implementation choice (open to change): a profile given with `--profile` (the
    maintainer's request, 2026-12-14) stops the command when it has problems, instead of
    falling back: it was named for that one command, while `RAVE_PROFILE_PATH` may sit
    forgotten in `~/.Renviron`.
- **11. Subject folders change in the profile file, which wins at every start**, as
  `use_profile()` does today.
  Why: that is what `use_profile()` already does, and admins change folders in one place.
- **12. One stable profile file, `/Applications/rave/profiles/rave.dcf`.** It is made at
  the first install and never overwritten; a new build only adds fields it lacks.
  Why: admin edits survive upgrades.
  - Implementation choice (open to change): the profile reaches the build through the link
    `/Applications/rave/current`. The profile, the command link and the app all go through
    it, so none of them change when the build changes.
- **13. Folders.**
  - The build folder is named by R minor, `/Applications/rave/r<x.y>` (`r4.6` for every
    4.6.x). Why: packages need recompiling between R minors but not between patch
    releases.
  - RAVE's shared data (`R_USER_DATA_DIR`) is
    `/Applications/rave/UserPreferences/shared/data`, shared by builds, so `share_root` is
    `/Applications/rave`. Why: its files don't depend on the build, so `UserPreferences`
    carries no version.
  - External programs other than R go under `/Applications/rave/ExternBin/<name>`.
  - R's user config and cache folders are the profile's to name (`paths/r_user_config`,
    `paths/r_user_cache`), as R's data folder is (`paths/r_user_data`), and the pkg's
    profile names a folder per account inside `/Applications/rave`:
    `UserPreferences/shared/users/<user>/config` and `.../cache`.
    The maintainer's decision (2026-12-23): the app's default locations are inside
    `/Applications/rave`. What changes with RAVE (pipelines, snippets, settings and module
    registries) belongs to the profile and is updated with its R packages. What hardly
    ever changes (the programs and the template brains) is the pkg's and shared by every
    profile, so no profile downloads the template brains again. Nothing enforces that a
    library and its folders go together: ideally they are a set, and profiles that share
    a folder are the administrator's to keep working. This replaces the decision of
    2026-12-12, which kept both folders at R's defaults (there was no reason to redirect
    them then, and it said this might change later). What stays of it: `use_profile()`
    has `set_config_dir = TRUE` and `set_cache_dir = TRUE`, the pkg passes `FALSE` for
    both, and a pkg profile ignores them, so plain R needs no extra arguments.
    - Implementation choice (open to change): the two folders are inside
      `UserPreferences/shared`, the one part of `/Applications/rave` in which a standard
      account can make a folder; each install hands the rest of `UserPreferences` back to
      the administrators. So accounts can read and change each other's RAVE settings
      there, which decision 13b leaves out of scope.
    - Implementation choice (open to change): an empty or missing line means R's own
      folder for config and cache, so a profile from before these fields behaves as it
      did.
    - Implementation choice (open to change): a session job is refused for a profile
      whose R data folder has no pipelines yet, since RAVE would start without a module;
      `rave update` with the profile installs them.
  - An account that also uses a `ravemanager::install()` RAVE no longer shares RAVE's
    settings file with the pkg's profile, so one account can use both, and the pkg gives
    it the profile `local` for that RAVE (see "A profile for the account's own RAVE").
    Accepted, and documented here: starting RAVE with `local` saves the profile's
    folders into that RAVE's settings file, the runtime folder included. That is what
    running it with a profile means, and saving the settings for the session only is no
    way around it: RAVE's pipelines run in separate R processes, which read the saved
    file.
- **13b. RAVE's runtime folder** (`tensor_temp_path` and sessions, through the profile's
  `paths/runtime_root`) is `/tmp/tmp-rave-cache-<user_md5>/`, one per account, where
  `<user_md5>` is the first 8 characters of the MD5 of the user name. The maintainer set
  the limit of 8 characters.
  Why: one folder per user under `/tmp`, so no shared sticky folder is needed and users can
  always delete it.
  - The maintainer's decision (2026-12-12): no ownership, mode or link checks, because
    local data-leak and security concerns are out of scope. RAVE makes the folder with
    mode 0775 (less the umask) when it is missing, and warns and uses
    `$TMPDIR/rave-runtime` only when the folder can't be made or written to. (An earlier
    version required the user's own folder with mode 700, because the name is predictable
    and another account could create the folder first.)
  - Implementation choice (open to change): the profile tokens `{user}` and `{user_md5}`,
    so one shared profile file gives each account its own runtime folder.
  - The maintainer's decision (2026-12-15): the folder belongs wholly to its account, and
    RAVE's cache is not shared between accounts. Inside it, the cache is `cache/` and the
    sessions are `sessions/<id>`, with no folder named after the account. Profiles without
    `build/root` keep `shared/` and `sessions/<user>/`, because accounts may share their
    runtime folder (`make_profile()` puts it under `share_root`).
- **14. Only subject data (`data_dir`, `raw_dir`, `bids_dir`) and the shared folder
  `UserPreferences/shared` are writable by every account.** RAVE's library,
  `ExternBin`, the profiles folder and the rest of `UserPreferences` are admin-controlled.
  Why: the libraries are admin-controlled, so no standard account can change RAVE's
  packages or profile for everyone. (The shared folder, with the pipelines, the module
  templates, the template brains, the snippets and each account's own settings and cache
  folders, is the exception; see decisions 13 and 17.)
  What follows from it:
  - the runtime folder is per account, as decision 13b sets out;
  - implementation choice (open to change): standard accounts that want other folders use
    a personal copy of the profile through `RAVE_PROFILE_PATH`;
  - implementation choice (open to change): `rave install` and `rave update` need write
    access to the library, which means admins for the build's library; from a standard
    account they say to ask an administrator. A personal profile's own library or Python
    environment is the account's to change (the maintainer's decision, 2026-12).
- **15. R processes started by the pkg read `~/.Rprofile` as usual.**
  Why: R behaves as users expect.
  - Implementation choice (open to change): a warning when a package was loaded from
    outside RAVE's library before the profile was applied. The app shows it too.
  - Except `rave session list` and `rave session stop`, which run R with
    `--no-init-file`: they apply no profile, their output is read by programs, and
    quitting RAVE.app must not depend on `~/.Rprofile` (fix wave of phase 3). The same
    holds for the commands `ravemanager:::cli_command()` runs (`job`, `status`, `profile`,
    `info` and the other lists; phase 0 of the `rave` command), whose `--json` output the
    Django launcher reads, and for a job's runner. Every
    other command reads it, so a `~/.Rprofile` that fails makes those commands fail; a
    job's command is one of them, so its job fails, with R's error in the job's log.
- **16. The profile check covers the file's fields only**, not whether the data folders
  exist.
  Why: the maintainer chose to check fields only.
- **17. Pipelines, the template brain and the snippets come ready in the pkg, in a shared
  folder every account can write in.** All of `UserPreferences/shared` (the pkg profile's
  `R_USER_DATA_DIR` in `data/`, and the accounts' own folders in `users/`) is
  writable by every account: owner `root:staff`, group-writable, with the inherited
  `staff` entry. Phase 1 made only the template folders writable. Phase 1 shipped three
  templates; since 2026-12-14 the pkg ships `cvs_avg35_inMNI152` only, as RAVE's default
  template brain, and leaves out `fsaverage` and `N27` to save space (the maintainer's
  call). The snippets are unpacked in the pkg, at `R/raveio/rave-gists-main`, and each
  account's snippet folder for the pkg's profile (in its cache folder inside
  `UserPreferences/shared/users`) is a link to it, made at the account's first start.
  Why: the first start must work offline, so pipelines, templates and snippets ship ready.
  The folder is writable because threeBrain writes cache files inside a template's own
  folder (`RAVE/*.json`, `*.digest`) when they are missing or out of date, and creates
  `mri/transforms`, `surf` and `RAVE` there; and because the launcher lets every account
  add templates and update the snippets (and RAVE's pipeline and module updates write
  there), which a read-only folder would refuse.
- **18. External programs.** Quarto isn't needed and never ships. pandoc ships, in
  `ExternBin/pandoc`; RAVE and rmarkdown find it through `RSTUDIO_PANDOC`. Python for RAVE
  and Node.js ship as optional items, ticked by default, in `ExternBin/conda` and
  `ExternBin/nodejs` (the maintainer's call, 2026-12-13; phase 1 had planned them as
  unticked items for later). Since 2026-12-29 Python for RAVE is required (decision 21).
  RAVE's programs are linked in `/Applications/rave/bin`, the
  one folder RAVE puts on `PATH` (the maintainer's comment). Demo data stays out.
  Why: Quarto is not required, because reports use rmarkdown, which finds pandoc through
  `RSTUDIO_PANDOC`. pandoc is required. Python is RAVE's Python side (ANTsPy, MNE, NWB,
  nibabel, mat73, dcm2niix, Jupyter, through rpymat), and must work offline after one
  double-click like the rest of RAVE, so every conda and pip package is bundled and
  nothing needs the internet (the maintainer's comment). Node.js runs the RAVE agents' MCP
  servers and threeBrain's viewer hub. ravepipeline's `register_pandoc()` looks at
  `RSTUDIO_PANDOC` first, then its `pandoc_dir` setting, then `PATH`, and saves what it
  finds as `pandoc_dir`.
- **19. `add_shortcuts()` stays as it is.** On macOS it prints how to start RAVE with the
  Homebrew `rave` command.
  Why: the maintainer chose to leave it as it is.
- **20. No sources archive.** The license screen points to CRAN, r-universe and the
  upstream projects.
  Why: the license screen links to the upstream sources instead.
- **21. One `rave` command for macOS and Windows: the front in Python, run by Python for
  RAVE** (the maintainer's decisions, 2026-12-29). `<build>/bin/rave` is a launcher file
  that runs the front, `installer/cli`, the code that Windows runs too, with Miniforge's
  base Python (see "The `rave` command"). The bash script that was the command until then
  is soft-retired in `installer/macos/retired/rave`: kept for reference, but not installed,
  not tested by CI and not kept in step. Python for RAVE is required. No bash fallback
  ships.
  Why: one command to maintain instead of two that had to match (both had the same
  commands, usage, R code, messages and exit statuses, and `installer/tests/cli/test-rave.R`
  passed for both). The front needs only Python's standard library, Python 3.9 or newer.
  macOS has no dependable Python of its own (`/usr/bin/python3` asks to install the Command
  Line Tools), so the pkg's Python runs it, which makes that item required. The base
  Python is the one that RAVE's commands never change: `rave install py-<name>` changes
  the environment and `configure_python()` rebuilds it, and the front is the tool that
  repairs the environment. The repair for a broken Python is to run the installer again,
  so a fallback would only be one more command to keep working.

Phase 2 (the plan's questions P1 to P24). The maintainer answered P1, P5, P6, P7 and P20
on 2026-12-13, and gave the calls marked as theirs; the questions left unanswered took the
plan's picks, which are implementation choices (open to change):

- **P1. The default environment only**: what `configure_python()` installs, without
  rave-ants (the maintainer's answer; rave-ants is a later phase).
- **P2. Python 3.11**, `configure_python()`'s default (implementation choice).
- **P3. Miniforge, conda-forge packages only** (implementation choice). rpymat's Miniconda
  pulls from Anaconda's own channels, whose terms, as the plan read them (not checked by
  a lawyer), need a paid license for organizations of 200 or more people and limit
  redistribution; conda-forge's packages carry only their own licenses. Stage `python`
  refuses any package from Anaconda's channels.
- **P4. conda ships with the environment** (implementation choice): rpymat expects
  `<root>/condabin/conda`, and admins can use it to add packages.
- **P5. Node.js: the newest LTS, pinned** (the maintainer's answer).
- **P6 and P7. No links to node or python in `/usr/local/bin`**: RAVE's Node.js and Python
  are reached through `rave run` (the maintainer's answer, "no breaking userspace except
  for R.app").
- **P8. Without the Python item, RAVE uses each account's own Python**, as a
  `ravemanager::install()` RAVE does (implementation choice). Revised on 2026-12-29: the
  Python item is required (decision 21).
- **P9. With the Python item, RAVE uses it even when the account has its own**
  `~/Library/r-rpymat`, as decision 6b keeps one RAVE library per build (implementation
  choice).
- **P10 and P11. `rave configure python` only checks, offline; no `rave install
  py-<name>`** (implementation choices; see decision 6). Revised in phase 3: `rave install
  py-<name>` and `pip-<name>` exist, with numpy and scipy pinned to the versions already in
  the environment.
- **P12. `rave update` leaves Python and Node.js alone** (implementation choice): a newer
  pkg replaces them.
- **P13. A newer pkg replaces Python and Node.js whole** (moved aside, then deleted), so
  they match the build (implementation choice).
- **P14. The environment is built in a stage folder whose path is as long as the final
  one, then rewritten** (implementation choice; see stage `python`). It works on any Mac
  and in CI, and writes nothing to `/Applications`. Building at the real path would need
  `/Applications/rave` on the build Mac; conda-pack's `--dest-prefix` has open bugs for
  folder output.
- **P15. Programs under conda get R's entitlements plus unsigned executable memory**
  (implementation choice; see stage `sign`).
- **P16. Node.js keeps the Node.js project's own signature** (implementation choice).
- **P17. `ExternBin/conda/LOCK` lists every package, and the License screen shows them**
  (implementation choice).
- **P18. Stages `python` and `nodejs` ran on a Mac before CI** (STOP H; implementation
  choice).
- **P19. The CI fixes came first**, so phase 1's workflow could run again before phase 2
  (implementation choice).
- **P20. The newest majors of GitHub's actions** (the maintainer's answer; see "CI").
- **P21. The other workflows moved to `actions/checkout@v7` too** (implementation choice).
- **P22. A missing item gets no link in `/Applications/rave/bin`**, so `rave run` finds the
  Mac's own program (implementation choice).
- **P23. Notarizing waits for the installer's tests, ravemanager's own tests and the four
  install tests** (implementation choice), because the pkg ships this checkout's
  ravemanager.
- **P24. What `/Applications/rave/bin` links**: the table in "RAVE's bin folder"
  (implementation choice). Besides node, pandoc and conda, which the maintainer named, it
  links npm and npx; `rave`, `R` and `Rscript`, so a program started without
  `/usr/local/bin` on its `PATH` still finds them; and the environment's `python`,
  `python3`, `pip`, `jupyter` and `dcm2niix`, which "the full RAVE setup" needs.
- **The CI cache, one per R version, with input `rebuild`** (the maintainer's request,
  2026-12-14; see "CI cache"). Since 2026-12-27 the input is `use_cache`, with the opposite
  meaning.

Other implementation choices (open to change):

- The library folder is named `library` (see Other layout rules).
- Uninstall removes everything under `/Applications/rave` except `data/` and `profiles/`,
  and keeps R and the compile libraries. It forgets every `org.rave-ieeg.rave.*` receipt,
  that of the compile libraries included.
- The app is a Swift app that shows the launcher in a window, with a bash helper for starting RAVE without the launcher (see The app). Its
  preinstall removes an earlier RAVE.app, because Installer never removes files and a
  signed app with an extra file fails its signature check.
- RAVE's components are made by hand (`mkbom`, `cpio`, `pkgutil --flatten`) rather than
  with `pkgbuild`, so no extended attribute of the build Mac reaches a payload as a `._`
  entry (see stage `pkg`).
- The build id is `YYYY.MM.N`, kept in `BUILD` and in the receipts. The build is staged,
  and a local build only works for the installed R minor.
- A real install of a new build is tested on a clean Mac or a macOS VM.
