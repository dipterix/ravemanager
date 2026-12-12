# RAVE macOS installer

Status: partly built. Done, with tests: profile support in ravemanager (`R/profile-pkg.R`,
`use_profile()`), the build helpers (`installer/macos/R/helpers.R`) and the pkg's `rave`
command (`installer/macos/payload/bin/rave`). Written, with offline tests, and run for
real: the build script (`installer/macos/build.sh`) and its stages 1 to 6 (`r`,
`library`, `assets`, `pandoc`, `info`, `check`); build 2026.12.0 for R 4.6.2 passed every
check of stage `check` (links, loads, ravemanager's version, pandoc, the smoke start), and
the sizes it measured are under "Size". Not built yet:
stages 7 to 11 (the app, the compile libraries, signing, the pkg, notarizing), the install
and uninstall scripts, and CI.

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
  C libraries (HDF5, FFTW, ...) built in, plus RAVE's pipelines, three 3D brain templates
  and pandoc;
- `/Applications/RAVE.app` and the `rave` command (`/usr/local/bin/rave`).

RAVE then starts offline and without Terminal. Standard (non-admin) accounts can use RAVE
and share subject data. An admin can upgrade RAVE in place with `rave update`, or install a
newer pkg, which replaces the old build. A silent install works:
`sudo installer -pkg RAVE-<BuildId>-R<x.y>-arm64.pkg -target /`.

Why it exists (all four apply):

1. Users who avoid Terminal: double-click to install, double-click to start.
2. Offline or locked-down networks: everything needed to start RAVE is in the file.
3. Same versions everywhere: every Mac that installs build X starts with the same packages.
4. IT deploys (Jamf / MDM): silent `installer -pkg`, no logged-in user, no questions.

Other ways to install RAVE on a Mac:

- `ravemanager::install()`, the official, online way. A RAVE installed this way keeps
  working: installing the pkg doesn't touch its user library, `~/rave_data` or its
  settings. One account shouldn't use both, because both use the same RAVE settings file
  (decision 13).
- The Homebrew cask `rave-ieeg`. Never install it and the pkg on the same Mac. The two are
  not built to be compatible, and the pkg doesn't check for it (decisions S2 and 1).

Not in this version:

- Node.js (for MCP) and Python. They come later, as optional, unticked items under
  `/Applications/rave/ExternBin`.
- Quarto: not needed.
- Intel Macs; demo data; several builds installed at once.
- Switching profiles inside one running R session.
- A sources archive.
- Keeping RAVE settings separate when one account uses both this RAVE and a
  `ravemanager::install()` RAVE.

Each of these makes the installer a failure, even if it installs:

- Installing the pkg changes something that a RAVE installed the official way uses: its
  user library, `~/rave_data`, or its settings. (Starting the pkg's RAVE in an account that
  also uses one does switch that account's RAVE folders: accepted and documented, decision
  13.)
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
| `.../r4.6/bin/rave` | the pkg's `rave` command | admins | build component |
| `.../r4.6/share/rave-gists.zip` | snippets, unpacked per user | admins | build component |
| `.../r4.6/{BUILD,LOCK,profile.dcf,uninstall.sh}` | build facts, shipped versions, profile template, uninstaller | admins | build component |
| `/Applications/rave/current` | link to `r4.6` | admins | postinstall |
| `/Applications/rave/UserPreferences/shared/data/` | `R_USER_DATA_DIR`: pipelines (`R/raveio/...`), templates (`R/threeBrain/<name>`), shared by builds | admins; `R/threeBrain` every account | shared-data component |
| `/Applications/rave/ExternBin/pandoc/` | pandoc | admins | pandoc component |
| `/Applications/rave/data/{data_dir,raw_dir,bids_dir}` | default subject folders | every account | postinstall, if missing |
| `/Applications/rave/profiles/rave.dcf` | the pkg's profile | admins | postinstall (made if missing, else missing fields added) |
| `/Applications/RAVE.app` | the app | admins | app component |
| `/usr/local/bin/rave` | link to `/Applications/rave/current/bin/rave` | - | postinstall |
| `<R>/Resources/library/ravemanager` | copy for plain R, with the marker file `RAVE-INSTALLER` | admins (as CRAN sets R) | postinstall |
| `/opt/R/arm64`, `/opt/gfortran` | libraries for compiling | - | buildtools component (optional, unticked) |
| `/tmp/tmp-rave-cache-<user_md5>/` | RAVE's runtime folder (tensor cache, sessions); `<user_md5>` is 8 characters | that user (made with mode 0775) | first start |
| `~/Library/Logs/RAVE/` | the app's log and pid file | that user | the app |

With placeholders: the build is `/Applications/rave/r<x.y>`, and inside it are the library
`<build>/library`, the command `<build>/bin/rave`, the snippets
`<build>/share/rave-gists.zip` and the profile template `<build>/profile.dcf`. The profile,
the command link and the app reach the build through the link `/Applications/rave/current`,
so none of them change when the build changes.

### Access

- "Admins" means: owner `root`, group `admin`, group-writable, plus an inherited ACL entry
  for `admin`. Files that one admin makes (for example through `rave update`) stay
  changeable by the other admins.
- "Every account" means: group `staff`, with the same kind of inherited ACL entry.
- The inherited ACL entries are needed because macOS's default umask (022) leaves a file
  that one account makes read-only to the others.
- Writable by every account: only the subject data folders
  (`/Applications/rave/data/{data_dir,raw_dir,bids_dir}`) and the template folders
  (`/Applications/rave/UserPreferences/shared/data/R/threeBrain`). Everything else under
  `/Applications/rave` is admin-controlled, including the build and its library, the
  pipelines, `ExternBin` and `profiles/` (decision 14).
- Data folders that already exist keep their owner and mode.
- Not decided yet: the exact ACL strings.

### Per-user folders

- Each account's R settings and caches stay in R's default folders,
  `~/Library/Preferences/org.R-project.R` and `~/Library/Caches/org.R-project.R`. The pkg
  never redirects them (decision 13). RAVE's settings file (`settings.yaml` in
  `tools::R_user_dir("raveio", "config")`) and the unpacked snippets (`rave-gists-main`, in
  R's default cache folder) are there.
- The runtime folder `/tmp/tmp-rave-cache-<user_md5>/` is made by its account's first
  start, with mode 0775 (decision 13b).
- The app keeps its log and pid file in `~/Library/Logs/RAVE/`.

### Other layout rules

- The library folder is named `library`. A profile that sets `paths/library` points
  `RAVE_LIB_PATH` at that folder, so `use_profile()` never creates `<share_root>/Library`
  for it (for other profiles, `use_profile()` puts `RAVE_LIB_PATH` under
  `<share_root>/Library`). Mac system volumes are case-insensitive: `library` and `Library`
  in one folder are the same folder. The name is an implementation choice (open to
  change).
- `/Applications/rave` has no spaces, which conda needs. Node.js and conda will go into
  `ExternBin/nodejs` and `ExternBin/conda`, as optional items.
- Deleting `/Applications/rave` by hand also deletes the default subject folders in
  `data/`.

## Installer components

The pkg is a product archive made with `productbuild` from `Distribution.xml`. Its
choices, in `choices-outline` order:

| Order | Component | Package id | Installs to | Required |
| --- | --- | --- | --- | --- |
| 1 | R framework (CRAN's `R-fw`) | `org.R-project.R.fw.pkg` | `/Library/Frameworks` | yes |
| 1 | R GUI (CRAN's `R-app`) | `org.R-project.R.GUI.pkg` | `/Applications` | no; selected by default |
| 1 | Tcl/Tk (CRAN's `tcltk`) | `org.r-project.arm64.tcltk` | `/` | no; selected by default |
| 1 | Texinfo (CRAN's `texinfo`) | `org.r-project.arm64.texinfo` | `/` | no; selected by default |
| 2 | shared data | `org.rave-ieeg.rave.shared-data` | `/Applications/rave/UserPreferences/shared/data` | yes |
| 3 | pandoc | `org.rave-ieeg.rave.pandoc` | `/Applications/rave/ExternBin/pandoc` | yes |
| 4 | the build | `org.rave-ieeg.rave.r<x.y>` | `/Applications/rave/r<x.y>` | yes |
| 5 | the app | `org.rave-ieeg.rave.app` | `/Applications/RAVE.app` | yes |
| 6 | "Libraries for compiling" | `org.rave-ieeg.rave.buildtools` | `/opt/R/arm64` | no; unticked (`start_selected="false"`) |

- Of RAVE's components, only the build has scripts: `preinstall` and `postinstall` (see
  Install, replace and uninstall). CRAN's `R-fw` keeps its own `postflight`.
- Each RAVE component's version is the build id. CRAN's four components are re-wrapped
  unchanged.
- CRAN's optional three can be unticked under Customize. Keeping CRAN's own defaults, with
  only the framework required, is an implementation choice (open to change).
- "Libraries for compiling" holds static libraries from mac.r-project.org (at least HDF5
  and FFTW), which only matter for building packages from source. gfortran
  (`/opt/gfortran`) is added, as its own pkg's components unchanged, only if that pkg is
  Developer ID signed and notarized; otherwise gfortran is left out and this README will
  say so. Not decided yet: the exact library list.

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
- Welcome: what gets installed; quit RAVE first, since a new build replaces the old one;
  the warning about another R minor; works offline.
- ReadMe: where things are; the data folders and how to change them (admins edit
  `rave.dcf`, others use `RAVE_PROFILE_PATH`); who can change what; `rave update`; one
  account shouldn't use both this RAVE and a `ravemanager::install()` RAVE; uninstall.
- License: ravemanager's license, then each bundled component with its license and where
  its source is: CRAN and its archive for R and CRAN packages; r-universe and GitHub for
  RAVE's packages; GitHub for pandoc; mac.r-project.org for the compile libraries.
- Conclusion: content not decided yet.

The screens are `installer/macos/resources/{welcome,readme,license,conclusion}.html`.

### Checks before installing

`installation-check` in `Distribution.xml`:

- A Mac that isn't Apple silicon, or a macOS older than R's minimum (14.0 for R 4.6),
  stops the install.
- R of another minor only warns (decision 2). The user continues or cancels; a silent
  `installer -pkg` goes ahead. The warning:

  ```
  This Mac uses R <a.b>. Installing RAVE makes R <x.y> the Mac's R; packages installed for R <a.b> must be installed again for R <x.y>.
  ```

- `hostArchitectures="arm64"` and `enable_localSystem`; nothing needs a logged-in user.

`Distribution.xml` is filled in from `Distribution.xml.in`, whose placeholders are
`@BUILD_ID@`, `@R_VERSION@`, `@R_MINOR@` and `@MIN_MACOS@`. Not decided yet: the exact
`Distribution.xml` JavaScript.

## The profile

The pkg's RAVE is a ravemanager profile: `/Applications/rave/profiles/rave.dcf`. The `rave`
command applies it with `ravemanager::use_profile()` at every start. Plain R (R.app,
RStudio, Positron) can apply it too:

```r
ravemanager::use_profile("/Applications/rave/profiles/rave.dcf")
```

A pkg profile never installs anything and never moves R's config and cache folders, so no
other arguments are needed.

### Fields

The file a first install makes:

```
paths/share_root: /Applications/rave
paths/library: /Applications/rave/current/library
paths/data: /Applications/rave/data/data_dir
paths/raw: /Applications/rave/data/raw_dir
paths/bids: /Applications/rave/data/bids_dir
paths/runtime_root: /tmp/tmp-rave-cache-{user_md5}
paths/pandoc: /Applications/rave/ExternBin/pandoc
threeBrain/ensure_templates: cvs_avg35_inMNI152, fsaverage, N27
build/root: /Applications/rave/current
```

| Field | Effect |
| --- | --- |
| `paths/share_root` | `R_USER_DATA_DIR` becomes `<share_root>/UserPreferences/shared/data`, here `/Applications/rave/UserPreferences/shared/data`. Must exist. |
| `paths/library` | The only RAVE library (decision 6b). Must exist and hold `ravemanager` and `rave`. |
| `paths/data` | RAVE's `data_dir` setting. |
| `paths/raw` | RAVE's `raw_data_dir` setting. |
| `paths/bids` | RAVE's `bids_data_dir` setting, for a pkg profile. (For other profiles `use_profile()` only checks the path, as before.) |
| `paths/runtime_root` | RAVE's `tensor_temp_path` (`<runtime_root>/shared`) and session folder (`<runtime_root>/sessions/<user>`). |
| `paths/pandoc` | `RSTUDIO_PANDOC`. |
| `threeBrain/ensure_templates` | The templates RAVE expects. The pkg ships all three; a pkg profile never downloads them. |
| `build/root` | Marks a pkg profile (see below). Points at the build through `current`. |

### DCF rules

- A DCF profile is one record. A field `<section>/<key>` becomes `config[[section]][[key]]`;
  `true` and `false` (any case) become logical; `*/ensure_templates` is split on commas
  and trimmed. A field without `/` is an error that names the field.
- Reading needs only base R: a plain `read.dcf()`. Every `write.dcf()` passes
  `width = 10000` and `keep.white` set to every field. Without that, `write.dcf()` wraps
  long values and squeezes spaces, and paths with spaces don't read back unchanged.
- Comment lines (starting with `#`) are read as comments only from R 4.6.0 on, the first R
  whose `read.dcf()` skips them. In a build for an older R, a comment line makes the profile
  unreadable, so `rave` stops with the profile's problems.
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
  `RAVE_PROFILE_PATH` to the copy, in the shell or in `~/.Renviron`.
- In a personal copy, change only `paths/data`, `paths/raw`, `paths/bids` and, if needed,
  `paths/runtime_root` (it must be a folder only that account can open; see the
  runtime-folder check). Keep the other fields as shipped:
  - `paths/share_root`: the pipelines and templates live in
    `<share_root>/UserPreferences/shared/data`. Another `share_root` has none, and a pkg
    profile never downloads them, so RAVE would start without its modules and templates.
  - `paths/library` and `build/root`: they tie the profile to the build. Without
    `paths/library` the copy is refused (see below). Without `build/root` it is no longer
    a pkg profile, so the R-minor check, the runtime-folder check, `bids_data_dir` and the
    snippets are skipped.
  - `paths/pandoc`: the shipped pandoc.
  Later installs merge new fields only into `/Applications/rave/profiles/rave.dcf`, never
  into a copy: a field that a later build adds must be copied by hand.

### Choosing the profile: `RAVE_PROFILE_PATH`

`pkg_profile_path()` decides which profile the `rave` command uses (decision 10). The
`rave` command sets `RAVE_PKG_PROFILE` to the pkg's profile.

- `RAVE_PROFILE_PATH` unset: the pkg's profile.
- Set, and the profile has no problems: that profile.
- Set, and the profile has problems: a warning, then the pkg's profile:

  ```
  RAVE_PROFILE_PATH is invalid: <value>
    - <problem>
  Using the RAVE installer's profile instead: /Applications/rave/profiles/rave.dcf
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
whatever `auto_install` says, and never moves R's config and cache folders, whatever
`set_config_dir` and `set_cache_dir` say. It reads `<build/root>/BUILD` and checks that the
running R minor equals `RMinor` there.

It sets:

| What | Value |
| --- | --- |
| `.libPaths()` | `paths/library`, then R's own library |
| `RAVE_LIB_PATH`, `R_LIBS`, `R_LIBS_USER` | `paths/library`, so child R processes and `rave install` use the same single library |
| `R_USER_DATA_DIR` | `<share_root>/UserPreferences/shared/data` |
| `RSTUDIO_PANDOC` | `paths/pandoc` |
| option `threeBrain.template_dir` | `tools::R_user_dir("threeBrain", "data")`, which is `/Applications/rave/UserPreferences/shared/data/R/threeBrain` |
| RAVE settings `tensor_temp_path`, `ravedash_session_root` | `<runtime_root>/shared`, `<runtime_root>/sessions/<user>` |
| RAVE settings `data_dir`, `raw_data_dir`, `bids_data_dir` | `paths/data`, `paths/raw`, `paths/bids` |
| RAVE setting `max_worker` | as before: the number of cores, at most 12 |

RAVE's settings are saved to its settings file (`settings.yaml` in
`tools::R_user_dir("raveio", "config")`), because RAVE's pipelines run in separate R
processes, which read the saved file. Environment variables reach child R processes too.

It leaves `R_USER_CONFIG_DIR` and `R_USER_CACHE_DIR` alone, so R's config and cache folders
stay at R's defaults (decision 13), even when `set_config_dir` or `set_cache_dir` is `TRUE`
(the default): a standard account can't create folders under the admin-controlled
`/Applications/rave`. For other profiles, the defaults set them under
`<share_root>/UserPreferences/<user>/` as before. The `rave` command passes `FALSE` anyway,
for a profile from `RAVE_PROFILE_PATH` that has no `build/root`.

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

- Snippets (`seed_build_profile()`): when the user's `rave-gists-main` folder is missing
  from R's default cache folder, `ravepipeline::install_snippet()` unpacks
  `<build/root>/share/rave-gists.zip` there.

Nothing else is written outside the user's own folders and RAVE's settings.
`use_profile()` returns the applied profile's path invisibly, or `NULL` with the warning
`Unable to find the profile: <name>` when the profile isn't found.

### How RAVE finds its files at run time

1. `/usr/local/bin/rave` and the app run `/Applications/rave/current/bin/rave`, which
   resolves to `<build>/bin/rave`. The script reads `<build>/BUILD`.
2. The script puts `<build>/library` first in `.libPaths()` and sets `RAVE_PKG_PROFILE`.
3. `pkg_profile_path()` picks the profile, and `use_profile()` applies it.
4. Packages load from `paths/library`. Pipelines are found under `R_USER_DATA_DIR`
   (`R/raveio/...`), templates through `threeBrain.template_dir` (`R/threeBrain/<name>`),
   pandoc through `RSTUDIO_PANDOC`, and the subject and runtime folders through RAVE's
   saved settings.
5. Child R processes inherit the environment variables and read the saved settings.

### ravemanager functions involved

In `R/profiles.R` and `R/profile-pkg.R`. The `rave` command and the postinstall call some
of them by name, so renaming one means changing those scripts too.

| Function | Role |
| --- | --- |
| `use_profile(profile_name = "default", auto_install = TRUE, set_config_dir = TRUE, set_cache_dir = TRUE)` | Exported. Applies a profile. |
| `resolve_profile_path()` | Finds the profile file. |
| `read_profile()` | Reads a DCF or YAML profile into a nested list. |
| `user_md5()`, `expand_profile_paths()` | Compute the `{user_md5}` value, and expand `{user}` and `{user_md5}` in `paths` values. |
| `profile_problems()`, `check_profile()` | List the problems; empty when the profile is fine. |
| `validate_profile()` | Stops with the problems, one per line. |
| `pkg_profile_path()` | Picks the profile for the `rave` command. |
| `merge_profile_fields()` | Adds missing fields at install time. |
| `ensure_runtime_dir()` | Makes the runtime folder, or picks the fallback. |
| `seed_build_profile()` | Unpacks the snippets. |
| `foreign_namespaces()`, `warn_foreign_namespaces()` | The warning about packages loaded before the profile. |

## The `rave` command and the app

### The `rave` command

A standalone bash script: `installer/macos/payload/bin/rave` in this repository, installed
as `<build>/bin/rave`, and reached from `/usr/local/bin/rave` through
`/Applications/rave/current/bin/rave`. It ships only in the pkg; Homebrew's
`inst/shell/rave` and `inst/shell/launcher.R` don't change (decision 5). The script:

- finds its build by resolving its own path, links included (a `readlink` loop, without
  `-f`), and reads `BUILD`;
- uses CRAN R's `Rscript`; `RAVE_RSCRIPT` overrides it, for tests.

Around every command:

- Before any command except `--help`, it checks that R exists, that R's minor equals
  `RMinor` (a probe with `Rscript --vanilla`), and that the library holds `ravemanager`,
  `rave` and `docopt`.
- `start`, `install` and `update` refuse to run under `sudo` (when `SUDO_USER` is set).
  They apply the profile, which saves RAVE's settings and unpacks snippets into the
  account's R folders. Under `sudo`, R runs as another account (usually root) and may keep
  the caller's `HOME`, so those files would belong to that account, and the caller's own
  RAVE could not change them afterwards. Root without `sudo` (MDM scripts) is not refused,
  and administrators don't need `sudo`: they can write the library. `--version`, `--help`
  and `configure python` still run under `sudo`, because they apply no profile. The
  maintainer's decision (decision 6).
- Every R process it starts reads `~/.Rprofile` as usual (decision 15).
- It exports `R_LIBS=<build>/library` and `RAVE_PKG_PROFILE=<root>/profiles/rave.dcf`
  (`/Applications/rave/profiles/rave.dcf` when installed). Its R code starts with
  `.libPaths(c("<build>/library", .libPaths()))`, with the path written into the code,
  because `~/.Renviron` overrides variables the shell set, `R_LIBS` included.
- The commands that apply the profile (`start`, `install`, `update`) run
  `pkg_profile_path()`, then
  `use_profile(p, auto_install = FALSE, set_config_dir = FALSE, set_cache_dir = FALSE)`,
  then `warn_foreign_namespaces("<build>/library")`.
- `warn_foreign_namespaces()` warns when a package was loaded, before the profile, from a
  folder that is neither RAVE's library nor R's own library. The warning is an
  implementation choice (open to change); see decision 15.

  ```
  Loaded before RAVE's profile, from outside RAVE's library (a line in ~/.Rprofile?): <pkg> (<library>), ...
  ```

Commands:

| Command | What it does |
| --- | --- |
| `rave start [launcher options]` | Applies the profile, then sources `<build>/library/ravemanager/shell/launcher.R` (the options are those of `inst/shell/launcher.R`, such as `--port` and `--no-browser`). It `exec`s Rscript, so the process id stays the same (the app keeps it). The options reach R as trailing arguments, exactly as given. The R code has the comment line `# rave-pkg-start:<BuildId>`, so `pgrep -f` finds running RAVEs. `rave start --help` applies the profile, then the launcher prints its usage. |
| `rave --version` | Prints `RAVE installer build <BuildId> (R <RVersion>)`, then the launcher's version line. Doesn't apply the profile. |
| `rave --help`, `rave -h`, `rave` | Prints the pkg's usage; exit status 0; no checks. |
| `rave install r-<name> ...` | Admins only. Applies the profile, then runs `ravemanager::add_r_package()` into `<build>/library` for each name, in place (decision 6b). `py-<name>` gives the Python message; other names are refused. Refuses while a RAVE of this build runs, like `update`: `add_r_package()` runs `pak::pkg_install(upgrade = TRUE)`, which also upgrades the package's dependencies in the one shared library, so it can replace packages a running RAVE has loaded. |
| `rave update` | Admins only; needs the network. First, in an R process of its own, installs a newer ravemanager from r-universe into `<build>/library` when there is one; it stops when r-universe can't be reached (offline, `install()` would only warn, and the update would report success without changing anything). Then applies the profile and runs `ravemanager::update_rave(lib_path = "<build>/library", python = FALSE)`, which upgrades RAVE's packages and, through `finalize_installation()`, its pipelines (decision 6c). Then refreshes the ravemanager in R's library if that copy still has its marker. The ravemanager step is an implementation choice: `update_rave()` never changes ravemanager, and `upgrade_manager = TRUE` would remove ravemanager from every library, R's own included. |
| `rave configure python` | Prints the Python message; exit status 1. |
| anything else | Prints the usage; exit status 1. |

Messages:

- R's minor isn't `RMinor`:
  `RAVE build <BuildId> needs R <RMinor>, but this Mac has R <x.y>. Run the RAVE installer again; it installs R <RMinor>.`
- No R: `R is not installed. Run the RAVE installer again; it installs R <RMinor>.`
- The library lacks `ravemanager`, `rave` or `docopt`:
  `RAVE build <BuildId> is incomplete. Run the RAVE installer again.`
- `start`, `install` or `update` under `sudo`:
  `RAVE doesn't run under sudo: files it saves in your home folder would belong to another account, and your own RAVE could not change them. Run it without sudo: rave <command>`
  `<command>` is the command as given, as in the other messages (for example
  `rave start --no-browser`).
- `install` or `update` when the library isn't writable:
  `Changing RAVE's packages changes RAVE for every account on this Mac, so it needs an administrator. Ask an administrator to run: rave <command>`
- `install` or `update` while a RAVE of this build runs (a process with
  `rave-pkg-start:<BuildId>` among its arguments):
  `RAVE is running (process <pids>). Quit RAVE in every account, then run rave <command> again.`
  `<command>` is `update`, or `install` followed by the names as given, joined by single
  spaces (for example `rave install r-praise r-foo`), as in the administrator message.
- `configure python`:
  `Python isn't part of this RAVE installer yet; a later RAVE installer will add it.`
- After `install` or `update`:
  `Done. Every account on this Mac now uses the updated packages; RAVE sessions already open keep the old ones until restarted.`

The refusals change nothing. Refusing while RAVE runs and requiring write access to the
library (which means admins) are implementation choices (open to change); see decisions 6
and 14. Refusing `sudo` is the maintainer's decision (decision 6).

Other messages:

- `R could not run. Run the RAVE installer again; it installs R <RMinor>.` (the R-minor
  probe printed no version);
- `Could not install the R packages. Check the names and your internet connection.`;
- `RAVE did not finish updating. Check your internet connection and run rave update again.`;
- `` `r-` needs a package name after it. `` and `Package names start with r-, as in r-<name>.`;
- `Could not find the RAVE build of <path>.` (the script's own path can't be resolved);
- a missing `BUILD`, or one without `BuildId` or `RMinor`, gives the "incomplete" message
  with the build folder's name (for example `r4.6`) in place of the id;
- `RAVE is updated, but the copy of ravemanager in R's library could not be replaced: <path>`
  (a warning: the update still counts as done).

Every message is printed alone on its line, on stderr, and the command exits with status 1
(except that last warning).

Order of checks: usage and name errors first, so `rave install --help` needs no R; then,
for `start`, `install` and `update`, the `sudo` check; then the R checks; then the
writable-library check; then, for `install` and `update`, the running check.
`configure python` runs the R checks before its message. Unknown commands skip the checks.

`install` and `update` run under `/usr/bin/caffeinate -i`, so the Mac doesn't sleep during
a long install, with `RETICULATE_USE_MANAGED_VENV=no`, as Homebrew's script does.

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
- The running check finds only RAVEs started by `rave start` or the app. An R session
  that uses RAVE's library without them (plain R or RStudio after
  `ravemanager::use_profile(...)`, then `rave::start_rave()` or any script that loads
  RAVE's packages) carries no marker, so `rave install` and `rave update` go ahead while it
  runs and can replace packages it has loaded; it may then fail or crash until restarted.
  Quit such sessions before installing or updating.
- The `sudo` check looks only at `SUDO_USER`. A script that runs `rave` through
  `sudo -u <user>` (a common way for MDM scripts to act as the logged-in user) is refused
  too; such a script can use `su -l <user> -c '...'`, whose login environment has no
  `SUDO_USER`. Root without `sudo` is not refused.
- An account whose `~/.Renviron` sets `R_LIBS` and whose `~/.Rprofile` loads an older
  ravemanager (as the `use_profile()` example in `R/profiles.R` suggests) gets an R error
  ("object 'pkg_profile_path' not found") instead of the warning about packages loaded
  before the profile: the older namespace is already loaded, and the script's `.libPaths()`
  line can't replace it.

### The app: `/Applications/RAVE.app`

- The same name for every build (decision 8). Bundle id `org.rave-ieeg.RAVE`; its version
  is the build id. Signed with Developer ID Application (hardened runtime) and notarized
  with the pkg.
- When the user double-clicks it:
  - If this user's RAVE is already running (its pid file exists and the port answers), the
    app opens the browser to it.
  - Otherwise it runs
    `/Applications/rave/current/bin/rave start --no-browser --port <first free port from 8788>`
    in the background, logging to `~/Library/Logs/RAVE/rave.log`. It waits up to 180 s for
    the port, then opens the default browser.
  - Warnings from the start (about the profile or `~/.Rprofile`) appear in a dialog,
    because app users never see Terminal output otherwise.
  - If the start fails, the app shows the last lines of the log and the log's path.
- The app stays in the Dock while RAVE runs; Quit stops that R process.
- The log and pid file in `~/Library/Logs/RAVE/`, and the warning dialog, are
  implementation choices (open to change).
- Source: `installer/macos/app/` (`RAVE.applescript` or a small Swift app, and
  `Info.plist.in`).
- Not decided yet: the app technology, an AppleScript stay-open applet built with
  `osacompile` or a small Swift app, as long as the behavior above holds and it notarizes.

## Install, replace and uninstall

### Preinstall and postinstall

The build component (`org.rave-ieeg.rave.r<x.y>`) carries both scripts
(`installer/macos/scripts/build/`). They run as root, never fail the install over an
optional step, and log to the install log (`/var/log/install.log`).

Preinstall: if `/Applications/rave/r<x.y>` exists, it is moved to
`/Applications/rave/.replaced-r<x.y>`; a leftover from an earlier failed install is removed
first. The new payload then lands in an empty folder, so it never mixes with packages that
`rave update` changed. This is an implementation choice (open to change).

Postinstall, in order:

1. Makes `/Applications/rave` and `profiles/` admin-controlled. Makes
   `data/{data_dir,raw_dir,bids_dir}` writable by every account if they are missing.
   Existing folders keep their owner and mode.
2. Sets access: `r<x.y>`, `UserPreferences` and `ExternBin` are admin-controlled, and
   `UserPreferences/shared/data/R/threeBrain` is writable by every account (decision 17).
3. Points `current` at `r<x.y>`: a relative link, replaced in one step.
4. Profile: copies `r<x.y>/profile.dcf` to `profiles/rave.dcf` if that file is missing.
   Otherwise CRAN R's `Rscript --vanilla` runs `ravemanager:::merge_profile_fields()` from
   the build's library to add the missing fields; if that fails, the file stays as it was.
5. Links `/usr/local/bin/rave` to `/Applications/rave/current/bin/rave` if it is missing or
   already a link into `/Applications/rave/`. Any other file there is left alone and
   logged.
6. Replaces `ravemanager` in R's library (`<R>/Resources/library/ravemanager`) with the
   build's copy plus the marker file `RAVE-INSTALLER`, which holds the build id. The copy
   is owned `root:admin` and group-writable, like the rest of R.
7. Removes `.replaced-r<x.y>`, and every other `/Applications/rave/r<a.b>` that holds a
   `BUILD` file, forgetting that build's receipt
   (`pkgutil --forget org.rave-ieeg.rave.r<a.b>`).

For tests, `RAVE_ROOT`, `RAVE_LINK_DIR`, `RAVE_RLIB` and `RAVE_RSCRIPT` override the paths
(`/Applications/rave`, `/usr/local/bin`, R's library and CRAN R's `Rscript`). Owner
changes are skipped when not run as root, and the build folder comes from `$2`.

### What a new build replaces

| Installing | What happens |
| --- | --- |
| a build of the same R minor | The old `r<x.y>` is moved aside and deleted once the new one is in place, so packages that `rave install` or `rave update` changed are gone. `rave.dcf` keeps its edits and gains only missing fields. `data/` is untouched. |
| a build of another R minor | Installer warns first (decision 2). CRAN's R of the new minor becomes the Mac's R. `current` points at the new build; the old `r<a.b>` (it holds a `BUILD` file) is deleted and its receipt forgotten. `data/` and `profiles/` stay. |

- Only one build is installed at a time. A folder `r<a.b>` without a `BUILD` file is left
  alone.
- Reinstalling the pkg is the way back to the shipped package versions.
- Nothing is killed: the Welcome screen asks users to quit RAVE first. This is an
  implementation choice (open to change).

### Uninstall

```
sudo /Applications/rave/r<x.y>/uninstall.sh
```

`--dry-run` lists what would be removed and removes nothing; `--yes` skips the question.

It removes:

- everything under `/Applications/rave` except `data/` and `profiles/`: the build folder,
  `current`, `UserPreferences` and `ExternBin`;
- `/Applications/RAVE.app`;
- `/usr/local/bin/rave`, if it points into `/Applications/rave/`;
- the ravemanager in R's library, if it still has its marker;
- then the receipts: afterwards `pkgutil --pkgs | grep rave-ieeg` prints nothing.

It keeps R, `data/`, `profiles/`, each account's R settings, caches and logs, and the
compile libraries. What it keeps is an implementation choice (open to change). How to
remove each kept item is not written yet.

## The build

`installer/macos/build.sh` builds the pkg, locally or in CI (the workflow
`.github/workflows/macos-installer.yaml`, runner `macos-15`, arm64). Run
`bash installer/macos/build.sh --help` for its usage. Stages 1 to 6 (`r` to `check`) are
written; stages 7 to 11 (`app` to `notarize`) are not yet.

The build is staged: every component is assembled under `$BUILD/roots/<component>/`, and
`pkgbuild --install-location` maps it to its real path. Nothing is written to system paths
while building; a build writes only inside `$BUILD`, except R's temporary files, which go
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
| `--stages` | the stages to run, comma-separated, for example `r,library,assets,pandoc,info,check`; they run in the order of Stages, in order, whatever order the list has; default: every stage |
| `--no-sign`, `--no-notarize` | skip signing, or notarizing; recorded for the stages that sign and notarize |
| `-h`, `--help` | prints usage |

Signing identities and the notary profile come from environment variables: locally
`RAVE_SIGN_APP`, `RAVE_SIGN_INSTALLER` and `RAVE_NOTARY_PROFILE`; in CI `RAVE_NOTARY_KEY`,
`RAVE_NOTARY_KEY_ID` and `RAVE_NOTARY_ISSUER`. The `sign` and `notarize` stages must add
them to the variables the hermetic environment passes on (see below).
`RAVE_PIPELINES_COMMIT` and `RAVE_GISTS_COMMIT` choose the commits of the pipelines and
the snippets to ship (default: the `HEAD` of each repository). For tests only:
`RAVE_BUILD_RSCRIPT` replaces CRAN's Rscript
(`/Library/Frameworks/R.framework/Resources/bin/Rscript`), and `RAVE_BUILD_STEPS` replaces
the steps folder `installer/macos/steps`.

Before any stage runs, `build.sh` checks, in this order, and stops at the first problem
with one line on stderr (exit status 1); nothing is written or downloaded before the guard
passes:

1. The options. An unknown option prints `Unknown option: <option>` and then the usage; an
   option without its value prints `Option <option> needs a value.` and then the usage.
2. The build id: `--build-id must be YYYY.MM.N, for example 2026.12.0 (got: <id>).`
3. The stages: `Unknown stage: <name>. Valid stages: r, library, assets, pandoc, info,
   check, app, buildtools, sign, pkg, notarize.`, or `--stages needs at least one stage.`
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
    `Stage <stage> is not built yet: no <stage>.sh or <stage>.R in <steps folder>.` With
    every stage (the default), a build stops here until stages 7 to 11 are written; run
    `--stages r,library,assets,pandoc,info,check` until then.

### Pins

`installer/macos/pins.dcf` holds what the build ships at fixed versions, as one DCF record
without comment lines (`read.dcf()` skips `#` lines only from R 4.6.0, and CI builds older
R too):

| Field | Value |
| --- | --- |
| `PandocVersion` | `3.7.0.2`: the asset `pandoc-<v>-arm64-macOS.zip` of `https://github.com/jgm/pandoc/releases/download/<v>/` |
| `PipelinesRepo` | `rave-ieeg/rave-pipelines` |
| `GistsRepo` | `rave-ieeg/rave-gists` |
| `Templates` | `cvs_avg35_inMNI152, fsaverage, N27` |

The pipelines' and snippets' commits are resolved at build time (see the `assets` stage)
and recorded in the state and in `BUILD`.

### The build folder and roots

| In `$BUILD` | What |
| --- | --- |
| `logs/<stage>.log` | each stage's output; `logs/check-smoke.log` is the smoke start's |
| `state/<stage>.dcf` | the facts each stage records for later stages (below) |
| `cran/` | CRAN's R pkg, expanded, and its R-fw `Bom` listing |
| `downloads/` | every other download: pak, the pipelines and snippets archives, the template zips, pandoc's zip |
| `cache/` | pak's cache (`R_PKG_CACHE_DIR`), so a rerun downloads nothing again |
| `tools-lib/` | pak, for the build only |
| `roots/` | the components (below) |
| `smoke/` | the smoke root of the `check` stage |
| `out/` | the pkg |
| `home/` | the steps' `HOME` |
| `tmp/` | the steps' work folder: the unpacked pipelines archive, pandoc's unpacked zip, the ravemanager tarball. Not `TMPDIR` (below) |

| Root | Component | Installs to |
| --- | --- | --- |
| `roots/build` | `org.rave-ieeg.rave.r<x.y>` | `/Applications/rave/r<x.y>` |
| `roots/shared` | `org.rave-ieeg.rave.shared-data` | `/Applications/rave/UserPreferences/shared/data` |
| `roots/pandoc` | `org.rave-ieeg.rave.pandoc` | `/Applications/rave/ExternBin/pandoc` |
| `roots/app` | `org.rave-ieeg.rave.app` | `/Applications/RAVE.app` (the payload is rooted at the bundle) |
| `roots/buildtools` | `org.rave-ieeg.rave.buildtools` | `/opt/R/arm64` |

### The hermetic environment

Every step runs through one `build.sh` function, `hermetic`, with `/usr/bin/env -i` and
only these variables: `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, `HOME=$BUILD/home`,
`TMPDIR` (R's temporary folder, below), `LANG=en_US.UTF-8`, `USER` and `LOGNAME`;
`R_LIBS_USER` and `R_LIBS_SITE` pointing at `$BUILD/no-such-library`, which doesn't exist;
`R_PKG_CACHE_DIR=$BUILD/cache`, `PKG_USE_BIOCONDUCTOR=false`, `PKG_SYSREQS=false`,
`PKG_SYSREQS_DB_UPDATE=false`, `GIT_TERMINAL_PROMPT=0`; and the build's facts,
`RAVE_BUILD_DIR`, `RAVE_BUILD_ID`, `RAVE_BUILD_R_VERSION`, `RAVE_BUILD_R_MINOR`,
`RAVE_BUILD_INSTALLER`, `RAVE_BUILD_CHECKOUT`, `RAVE_BUILD_HELPERS` (`R/helpers.R`),
`RAVE_BUILD_RSCRIPT`, `RAVE_BUILD_SIGN`, `RAVE_BUILD_NOTARIZE`, `RAVE_BUILD_STAGE` and
`RAVE_BUILD_LOG`. The `library` stage adds `R_LIBS=$BUILD/tools-lib`; the `assets` stage
adds `R_LIBS=$BUILD/roots/build/library` and `R_USER_DATA_DIR=$BUILD/roots/shared`. Passed
on when set: the proxy variables (`http_proxy`, `https_proxy`, `HTTP_PROXY`,
`HTTPS_PROXY`, `ALL_PROXY`, `all_proxy`, `no_proxy`, `NO_PROXY`), `RAVE_PIPELINES_COMMIT`
and `RAVE_GISTS_COMMIT`. R steps run as `<CRAN's Rscript> --vanilla steps/<stage>.R`,
shell steps as `/bin/bash steps/<stage>.sh`, both in `$BUILD`; R steps `source()` the
helpers.

R's temporary folder, the steps' `TMPDIR`, is not in the build folder. R refuses to start
when that folder's path has a space or a tab (`Fatal error: 'R_TempDir' contains space`),
and a build folder can have one, as in `~/Dropbox (Personal)/...`. So `build.sh` makes a
new folder, `rave-build.XXXXXX`, in the `TMPDIR` it was started with (else `/tmp`) before
the first stage, and removes it when the build ends, failed or not. The R-minor guard's R
started with that same `TMPDIR`, so the new folder's path has neither. Only a build killed
with `kill -9` leaves the folder behind; it can then be deleted.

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
   empties `roots/build/library`, and pak, with the repositories
   `rave = https://rave-ieeg.r-universe.dev` and `CRAN = https://cloud.r-project.org`,
   installs into it the same packages `ravemanager::install()` installs (`rave_depends`,
   `rave`, `rave_packages` and `rave_suggests`, read from the checkout's `R/aaa.R`, which
   include `docopt`; not `rave_devops`), plus `pak` and `docopt`, with their hard
   dependencies (`dependencies = NA`), binaries when there are. Then ravemanager from this
   checkout: `R CMD build --no-build-vignettes --no-manual` in `$BUILD/tmp`, and
   `R CMD INSTALL` of that tarball into the library. It checks that every package asked for
   is there, writes `roots/build/LOCK` (below) and records `RavemanagerCommit`: the
   checkout's `git rev-parse HEAD`, with `-dirty` when `git status --porcelain` lists
   anything (the tarball holds the working tree as it is).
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
     URL asks api.github.com.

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
     ravepipeline imports; `rave update` relies on that);
   - unpacks each template with `threeBrain::download_template_subject()` from its
     downloaded zip (a `file://` URL), deletes the `<name>_fs.zip` it leaves behind, and
     loads each once with `threeBrain::merge_brain()`, which makes what a first load would
     make: `surf/{lh,rh}.pial-outer-smoothed`, when the zip lacks them. (`threeBrain()`
     reads a template folder directly; the old `RAVE/common.digest` cache, which only the
     unused `import_from_freesurfer()` writes, is not made.)
   - creates what RAVE would otherwise create in the shared data at its first start:
     shidashi's `R/shidashi/bslib-bare` (`shidashi::template_root()`), and whatever loading
     `rave` writes there; at run time only `R/threeBrain` is writable by every account;
   - copies the snippets zip into `roots/build/share/rave-gists.zip`.

   It checks that `R/raveio/rave-pipelines/last_updated.txt`, a pipeline under
   `R/raveio/pipelines`, `R/shidashi/bslib-bare` and every template folder exist, logs the
   folders and the size, and records the commits and `Templates`.
4. `pandoc`: downloads the pinned zip, puts its `pandoc` program at `roots/pandoc/pandoc`
   (mode 755) with the zip's license files (`COPYING*`, `COPYRIGHT*`, `LICENSE*`) if it has
   any, checks that `roots/pandoc/pandoc --version` reports the pin, and records
   `PandocVersion`.
5. `info`: writes `roots/build/BUILD` with `write_build()` from the state (`BuildId` from
   the run, `Date` today, `Arch` `arm64`); it stops with `stage r recorded R <x>, but this
   build is for R <y>; run stage r again.` when the state is from another R version.
   Writes `roots/build/profile.dcf` with `write_installer_profile()` (the default root,
   `/Applications/rave`), copies `payload/bin/rave` to `roots/build/bin/rave` (mode 755),
   and copies `payload/uninstall.sh` to `roots/build/uninstall.sh` when it exists (until
   then the log says the build has none). It downloads nothing.
6. `check`: each of these fails the build if it fails:
   - (a) the link allowlist (below) holds for every Mach-O under `roots/build` and
     `roots/pandoc`, for the `FrameworkDir` of stage `r`; Mach-O files are found by their
     first bytes, not their names;
   - (b) every package folder in `roots/build/library` loads (`loadNamespace()`) in one
     fresh `Rscript --vanilla` whose only libraries are that library and R's own; then
     every loaded namespace must come from that library, or be a base or recommended
     package from R's own library;
   - (c) the library's ravemanager has the checkout's `DESCRIPTION` version;
   - (d) `roots/pandoc/pandoc --version` runs and reports `PandocVersion`;
   - (e) the smoke start answers, run only when (a) to (d) pass. `$BUILD/smoke/rave` is
     laid out like `/Applications/rave` from clones (`cp -c`) of the roots: `r<x.y>` (a
     real folder), `current` linking to it, `UserPreferences/shared/data`,
     `ExternBin/pandoc`, `data/{data_dir,raw_dir,bids_dir}`, and `profiles/rave.dcf` from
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
     after its processes are stopped: every path, links not followed, except the inside
     of the subject data folders and of `UserPreferences/shared/data/R/threeBrain`, and
     except `.DS_Store` files. A folder is compared by its mode and link target, a file
     also by its size and modification time. Any path added, changed or removed fails the
     check; the check log lists up to 40 of them. The smoke root is not made read-only
     instead: RAVE copies files out of the shared data with `file.copy()`, which keeps
     their permission bits, and then writes into its copies (a new session's app folder
     gets `R/zzz.R`). In a real install those copies belong to the account and are
     writable; copies of read-only files would not be, and the start would fail for a
     reason a real install does not have.

   The check log ends with one line per check:

   ```
   ravemanager: <version> (checkout <version>)
   links: 0 violations
   loaded: <n>/<n>
   pandoc: <version>
   smoke: HTTP 200
   ```

7. `app`: builds `roots/app/RAVE.app`.
8. `buildtools`: puts mac.r-project.org static libraries (at least hdf5 and fftw) into
   `roots/buildtools`. gfortran's pkg components are added unchanged only if that pkg is
   Developer ID signed and notarized.
9. `sign`: signs every Mach-O that lacks a valid Developer ID signature
   (`--timestamp --options runtime`), then runs `codesign --verify --strict` on all of
   them.
10. `pkg`: runs `pkgbuild` on the components (the build component gets
    `scripts/build/`; the app gets `BundleIsRelocatable=false`), re-wraps CRAN's four
    unchanged, fills in `Distribution.xml`, and runs `productbuild` to make
    `$BUILD/out/RAVE-<BuildId>-R<x.y>-arm64.pkg`. The stage fails if the pkg is over
    2 GiB.
11. `notarize`: `notarytool submit --wait`, then prints the notary log, runs
    `stapler staple`, and runs `spctl --assess --type install`.

Notarizing a pkg requires every Mach-O inside to be signed with a Developer ID and a
secure timestamp, executables with hardened runtime. The pkg itself is signed with
Developer ID Installer.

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
- the file's own install name.

`link_violations()` reads `otool -L` output and lists every other dependency; on its own
it takes a dependency with the file's own base name for the file's install name.
`check_links()` also reads each file's install name (`LC_ID_DYLIB`) with `otool -D` and
drops it first, because a renamed library's install name differs from its file name: for
example ravepipeline's node add-on `crc32.darwin-arm64.node`, whose install name is a path
on the machine that built it.

### Build helpers

In `installer/macos/R/helpers.R`:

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
- stage `assets`: `pipeline_missing_packages()`;
- downloads: `download_https()`, `build_go_offline()`, `file_url()`;
- stage `check`: `is_macho_file()`, `macho_files()`, `otool_ids()`, `check_links()`,
  `check_loads()`, `smoke_layout()`, `smoke_snapshot()`, `snapshot_changes()`,
  `smoke_start()`, `http_status()`, `stop_process_tree()`.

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
- `info` and `check`: none (`check` uses `127.0.0.1:8799` only, with a dead proxy);
- `buildtools`: `mac.r-project.org`;
- `sign` and `notarize`: Apple's timestamp and notary services.

### Size

Measured with `du -sh` (binary units: 1M is 1 MiB) for build 2026.12.0, R 4.6.2:

| Folder | Size | What |
| --- | --- | --- |
| `roots/build` | 957M | the library, 225 packages (955M); the snippets zip (1.5M) |
| `roots/shared` | 726M | the templates (690M: `fsaverage` 362M, `cvs_avg35_inMNI152` 259M, `N27` 69M), unpacked, without their zips; the pipelines (35M); shidashi's `bslib-bare` (616K) |
| `roots/pandoc` | 180M | pandoc 3.7.0.2 |
| `cran/` | 202M | CRAN's R pkg, wrapped into the product unchanged |

The roots plus CRAN's R pkg are about 2.0 GiB before the pkg compresses its payloads; the
`pkg` stage measures the pkg itself. A GitHub release file must be under 2 GiB, which is
why the `pkg` stage fails above that. The whole build folder was 4.8G, with pak for the
build (`tools-lib/`, 13M) and the smoke root (`smoke/`, 1.8G as `du` counts it: it counts
APFS clones in full, though they share their blocks with the roots).

### Files

In `installer/macos/`:

| File | Role |
| --- | --- |
| `build.sh` | options, stage runner, hermetic environment, R-minor guard |
| `pins.dcf` | the pinned pandoc version, repositories and templates |
| `steps/r.sh`, `steps/library.R`, `steps/assets.R`, `steps/pandoc.sh`, `steps/info.R`, `steps/check.R` | stages 1 to 6 |
| `steps/app.sh`, `steps/buildtools.sh`, `steps/sign.sh`, `steps/pkg.sh`, `steps/notarize.sh` | stages 7 to 11 (not written yet) |
| `R/helpers.R` | build helpers |
| `payload/bin/rave` | the pkg's `rave` command |
| `payload/uninstall.sh` | the uninstaller |
| `scripts/build/preinstall`, `scripts/build/postinstall` | the build component's scripts |
| `app/RAVE.applescript` (or a small Swift app), `app/Info.plist.in` | the app |
| `Distribution.xml.in`, `components-app.plist` | the product definition; the app component's settings |
| `resources/{welcome,readme,license,conclusion}.html` | Installer screens |
| `tests/` | `test-helpers.R`, `helper-fake-root.R`, `test-rave-script.R`, `test-build.R`, `test-scripts.R` |
| `.gitignore` | ignores `build/` |

Outside this folder: ravemanager's `R/profiles.R` and `R/profile-pkg.R` (the profile
support), with tests in `tests/testthat/test-profile-dcf.R` and
`tests/testthat/test-profile-pkg.R`; and the workflow
`.github/workflows/macos-installer.yaml`.

### Tests

- ravemanager: `Rscript -e 'testthat::test_local(stop_on_failure = TRUE)'`.
- Installer: `env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/macos/tests/<file>", stop_on_failure = TRUE)'`
  for each of `test-helpers.R`, `test-rave-script.R`, `test-build.R` and `test-scripts.R`.
- Tests use temporary roots, a scratch `HOME` and the dead proxy `http://127.0.0.1:9`.
  They never touch the real `~/rave_data`, `/Applications/rave`, `/usr/local/bin`, R's
  library, or `/tmp/tmp-rave-cache-*`.
- `test-build.R` is offline. It runs `build.sh` in a clean environment for the options,
  the guard (with a stand-in Rscript), the stage runner and the hermetic environment (with
  stand-in steps from `RAVE_BUILD_STEPS`, in a build folder whose path has a space and
  parentheses), and the real `info` stage on prepared state. It
  tests the helpers of the other stages without running those stages: the link check on
  copies of jsonlite's library (one changed with `install_name_tool`), the load check on
  tiny packages it installs into temporary libraries, the pipelines' package check on a
  made-up pipelines folder, the smoke layout and its before-and-after comparison (with
  writes made by the test), and the smoke start with a stand-in `rave`
  that serves HTTP 200 on `127.0.0.1` with httpuv (skipped when httpuv is not installed).
  It never runs the `r`, `library`, `assets` or `pandoc` stages, or the real smoke start.
- `test_file()` leaves an empty `installer/macos/tests/_snaps` folder behind; git doesn't
  track empty folders, so it can be deleted.
- A real install of a new build is tested on a clean Mac or a macOS VM, because the pkg
  always installs R, replaces ravemanager in R's library, and must never share a Mac with
  the Homebrew RAVE. This is an implementation choice (open to change).

### Not decided yet

- The app technology: an AppleScript stay-open applet built with `osacompile`, or a small
  Swift app, as long as the app behaves as described and notarizes.
- The exact `Distribution.xml` JavaScript and ACL strings.
- The exact library list for "Libraries for compiling".
- How CI blocks the network for the offline test, and how it handles the App Store Connect
  key.
- Whether to wrap the pkg in a DMG.

## Why it is built this way

Each entry is a requirement from the maintainer, except the parts labeled "implementation
choice (open to change)". S1 and S2 are two settled ground rules; decisions 1 to 20 cover
the rest.

Earlier requirements:

- **RAVE comes already installed in the pkg.** Rejected: installing RAVE at install time,
  with R running as root (slow, half-installed on failure, and hard to debug under MDM);
  shipping a separate copy of R inside `/Applications/rave` so the Mac's R stays as it is
  (R can't be moved out of its framework folder); an online bootstrapper (fails offline).
- **Signed and notarized.** Developer ID Application and Installer certificates exist. The
  secrets may live in this repository's GitHub Actions.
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
  - Implementation choice (open to change): CRAN's own defaults for its four components,
    with only the framework required, the same as CRAN's installer.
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
- **6. Commands: `start`, `--version`, `--help`, `install r-<name>`, `update`.**
  `configure python` says Python comes later.
  Why: the maintainer's choice. `start`, `--version` and `--help` are the commands that
  `inst/shell/launcher.R` already handles, so the script runs that launcher unchanged;
  Python comes later (decision 18).
  - Implementation choice (open to change): `rave update` and `rave install` refuse while
    any RAVE of the build is running, because replacing packages under a running RAVE can
    crash it (`install` upgrades the dependencies of what it installs).
  - The maintainer's decision (2026-12-12): `start`, `install` and `update` refuse under
    `sudo` (when `SUDO_USER` is set), so that no files owned by another account end up in
    the caller's home folder. Root without `sudo` (MDM) still works.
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
  - R's user config and cache folders stay at R's defaults. `use_profile()` gains
    `set_config_dir = TRUE` and `set_cache_dir = TRUE`, and the pkg passes `FALSE` for
    both. Why: there is no reason to redirect them now. This may change later. The
    maintainer's decision (2026-12-12): a pkg profile always keeps them, whatever the two
    arguments say, so plain R needs no extra arguments, and a standard account never tries
    to create folders under `/Applications/rave`.
  - Accepted, and documented here: an account that also uses a `ravemanager::install()`
    RAVE shares RAVE's settings file with it, so starting the pkg's RAVE switches that
    account's RAVE folders. Saving the settings for the session only is no way around it:
    RAVE's pipelines run in separate R processes, which read the saved file.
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
- **14. Only subject data (`data_dir`, `raw_dir`, `bids_dir`) is writable by every
  account.** RAVE's library, pipelines, `ExternBin` and the profiles folder are
  admin-controlled.
  Why: the libraries are admin-controlled, so no standard account can change RAVE's
  packages, pipelines or profile for everyone. (The template folders are the one
  exception; see decision 17.) What follows from it:
  - the runtime folder is per account, as decision 13b sets out;
  - implementation choice (open to change): standard accounts that want other folders use
    a personal copy of the profile through `RAVE_PROFILE_PATH`;
  - implementation choice (open to change): `rave install` and `rave update` need write
    access to the library, which means admins; from a standard account they say to ask an
    administrator.
- **15. R processes started by the pkg read `~/.Rprofile` as usual.**
  Why: R behaves as users expect.
  - Implementation choice (open to change): a warning when a package was loaded from
    outside RAVE's library before the profile was applied. The app shows it too.
- **16. The profile check covers the file's fields only**, not whether the data folders
  exist.
  Why: the maintainer chose to check fields only.
- **17. Pipelines and the three templates come ready in the pkg.** Template folders are
  writable by every account. Snippets are unpacked per user at first start.
  Why: the first start must work offline, so pipelines and templates ship ready. Template
  folders are writable because threeBrain writes cache files inside a template's own
  folder (`RAVE/*.json`, `*.digest`) when they are missing or out of date, and creates
  `mri/transforms`, `surf` and `RAVE` there.
- **18. External programs.** Quarto isn't needed and never ships. pandoc ships, in
  `ExternBin/pandoc`; RAVE and rmarkdown find it through `RSTUDIO_PANDOC`. Node.js (for
  MCP) and Python come later, as optional, unticked items under `ExternBin`. Demo data
  stays out.
  Why: Quarto is not required, because reports use rmarkdown, which finds pandoc through
  `RSTUDIO_PANDOC`. pandoc is required. Node.js is only for MCP. Python comes later.
  ravepipeline's `register_pandoc()` looks at `RSTUDIO_PANDOC` first, then its
  `pandoc_dir` setting, then `PATH`, and saves what it finds as `pandoc_dir`.
- **19. `add_shortcuts()` stays as it is.** On macOS it prints how to start RAVE with the
  Homebrew `rave` command.
  Why: the maintainer chose to leave it as it is.
- **20. No sources archive.** The license screen points to CRAN, r-universe and the
  upstream projects.
  Why: the license screen links to the upstream sources instead.

Other implementation choices (open to change):

- The library folder is named `library` (see Other layout rules).
- Uninstall removes everything under `/Applications/rave` except `data/` and `profiles/`,
  and keeps R and the compile libraries.
- The build id is `YYYY.MM.N`, kept in `BUILD` and in the receipts. The build is staged,
  and a local build only works for the installed R minor.
- A real install of a new build is tested on a clean Mac or a macOS VM.
