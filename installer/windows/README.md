# RAVE Windows installer

This folder holds the RAVE installer for Windows: a setup program that installs RAVE for one
account, without an administrator and without the internet. This README is the reference for
what it installs, how the build works, and how both are tested. When you change something
described here, update this README in the same change.

Two other files have the rest:

- [installer/macos/README.md](../macos/README.md) is the reference for what both systems share:
  the profile and its fields, the `rave` command, jobs, the launcher.
- [windows-notes.md](windows-notes.md) lists what had to change in the code for Windows, the
  helper behind each difference, and what was found out by trying.

Status (2026-12-26): the build, the setup program and the tests work on a Windows 11 PC. The
workflows on GitHub have not passed yet. The setup program is not signed (see "Not in this version").

## What it is

`RAVE-<BuildId>-R<x.y>-x64.exe`, made with [Inno Setup](https://jrsoftware.org/isinfo.php), about
0.8 GiB, for 64-bit Windows 10 (version 1903) or later. In about five minutes it installs 2.7 GiB:

- R `<x.y.z>`, RAVE's own: another R on the computer, and its packages, stay as they are;
- RAVE's R packages (228 in build 2026.12.3) as binaries, its pipelines and snippets, one template
  brain (`cvs_avg35_inMNI152`) and pandoc;
- a small Python that runs the `rave` command and the launcher;
- `RAVE-launcher.exe`, the launcher in a window of its own, which is in the Start menu;
- two optional parts, ticked: Python for RAVE (conda with RAVE's environment) and Node.js;
- `rave` on the account's `PATH`.

These differ from macOS:

| | macOS | Windows |
| --- | --- | --- |
| Installs for | every account, by an administrator | one account, by itself |
| R | CRAN's, for the whole Mac | RAVE's own copy, inside RAVE's folder |
| Behind `rave` | the front in Python ([installer/cli](../cli)), run by a launcher file with the base Python of Python for RAVE | the same front, run by `rave.exe` with the small Python |
| Default profile | `rave.dcf` | `default.dcf` |
| Profile for another RAVE's data | `local.dcf` | `user.dcf` |
| Window for the launcher | `RAVE.app` | `RAVE-launcher.exe` |
| HTTPS for the launcher | with Caddy | not available |

## Folders

```
%LOCALAPPDATA%\Programs\RAVE\       the programs: a new build replaces them, the uninstaller removes them
  RAVE-launcher.exe                 the launcher in its window
  bin\rave.exe, rave-script.py      the `rave` command, on the account's PATH
  current\                          the build: library, cli, postinstall.py, BUILD, LOCK, UPDATED, profile.dcf
  ExternBin\                        R, python (the small one), pandoc, conda, nodejs, webview2

%LOCALAPPDATA%\RAVE\                the account's files
  data\                             data_dir, raw_dir and bids_dir; the profile can name other folders
  UserPreferences\shared\           pipelines, snippets, template brains, RAVE's settings and caches
  UserPreferences\RAVE-launcher\    what the window's web view keeps
  comments\  Logs\  launcher2\      as RAVE and the launcher make them
  additions.dcf                     the packages added with `rave install`

%APPDATA%\RAVE\profiles\            default.dcf, user.dcf, and the account's other profiles
%TEMP%\tmp-rave-cache-<user_md5>\   RAVE's cache while it runs
```

Programs and files are in separate folders, so that removing the programs cannot reach subject
data. Everything but the profiles stays on the computer (`AppData\Local`).

**Another folder for the programs.** conda cannot work in a folder with a letter outside ASCII, and
Windows' own programs stop at paths of 259 characters. When the account's folder has such a letter
or is too long for the longest path in RAVE (198 characters in build 2026.12.3), the programs go to
`C:\ProgramData\RAVE-<user_md5>` instead, which only the account itself, administrators and Windows
can open. `rave_install_roots()` in [R/system-helpers.R](../../R/system-helpers.R) knows both places.

## The setup program

[setup.iss](setup.iss) is its script. [postinstall.py](postinstall.py), run by the small Python, does
what is left after the files are copied; its header lists the steps.

**Install.** The wizard shows what it will install, the licenses, the two optional parts, and the
folder. After it copied the files, postinstall.py

1. puts the folder into the files that have to name it (the build cannot know it, see "Paths of the
   build");
2. makes the account's folders that are missing;
3. makes `default.dcf`, or keeps the one that is there and adds the fields it lacks;
4. writes the build's record of changes (`UPDATED`), and puts `rave` on the account's `PATH`;
5. compiles the modules of RAVE's Pythons (see "Compiled Python files");
6. looks for a `rave_data` folder of a RAVE that was installed without this program, makes the
   profile `user.dcf` for it, and copies its template brains.

Only what RAVE cannot start without fails the install (steps 1 to 3). The rest is said in the log.

**Update.** The setup refuses while a program of RAVE runs. Then it renames the folder of the
programs to `RAVE.old1`, installs the new build in its place, and removes the old folder at the end.
When anything fails before that, or the account cancels, the old programs come back. Data, comments,
logs and profiles are never touched. Packages that the account added with `rave install` are gone:
`rave package missing` names them. An optional part that is unticked now is removed.

**Uninstall** (Settings > Apps > RAVE) refuses while RAVE runs. It removes the programs, the `PATH`
entry, the Start menu entry, `UserPreferences` and the cache. It keeps subject data, comments, logs,
the launcher's data and the profiles, and says so first.

**Silent.** `RAVE-....exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART`, in the account that will use
RAVE. `/LOG=<file>` names the log, `/COMPONENTS=python,nodejs` the optional parts (`/COMPONENTS=`
for none). Exit status: 0 when RAVE is installed; 7 when the setup refused (RAVE runs, or the folder
is not RAVE's); 4 when RAVE could not be set up after the files were copied; 5 when copying failed.
After 4 and 5, the RAVE that was there before is back.

**A trial on a computer in use.** The setup can be compiled with an id and folders of its own (the
`/D` values at the top of setup.iss), so that a trial neither finds nor changes the account's RAVE.
postinstall.py takes the account's folders from `LOCALAPPDATA` and `APPDATA`, and the registry key of
the `PATH` from `RAVE_ENVIRONMENT_KEY`. `installer/tests/windows/test_setup.py` does this with small
files.

## The window

`RAVE-launcher.exe` does for Windows what `RAVE.app` does for macOS. All of it is in
[RAVE-launcher.cs](app/RAVE-launcher.cs). It runs `rave launcher --no-browser --exit-on-restart` without a
console window, says "Starting RAVE" until that answers, and then shows the launcher's page. Every other
address, those of RAVE's sessions among them, opens in the web browser.

**Closing it** ends the launcher. When RAVE sessions run, it asks: shut down RAVE, keep the sessions
running, or cancel. While RAVE's packages are being installed or updated, it waits for that first. Jobs
go on. When RAVE-launcher.exe is killed, Windows ends the launcher too, and sessions and jobs go on.

**A launcher that fails.** The window shows the end of its log, and offers to try again, or to start RAVE
without the launcher (`rave start`, in a console window). The log, with everything the launcher prints
and the lines of the window's own ("# RAVE-launcher"), is
`%LOCALAPPDATA%\RAVE\Logs\Launcher\launcher.log`.

**One at a time.** Starting it again brings its window to the front. When the account runs a launcher
elsewhere, such as `rave launcher` in a terminal, the window shows that one, and leaves it alone when it
is closed.

**WebView2.** The page is shown by the web view of Microsoft Edge, which is a part of Windows 11 and on
[nearly every Windows 10](https://learn.microsoft.com/microsoft-edge/webview2/concepts/distribution).
Without it, the launcher opens in the web browser, and the window says so and ends the launcher when it
is closed. RAVE brings only the three DLLs that a program needs to use it.

**Trying it.** [desktop.py](desktop.py) starts it on a Windows desktop that nobody sees, reads its windows
and presses their buttons. Stage check, the tests and the install test use that. When they run as an
administrator, as everything does on GitHub's runners, it is the account's own desktop: WebView2 gives
the program of an administrator no web view on a desktop that a program made. Compiled with
`/define:TRIAL`, as in the tests, it writes the addresses for the web browser into a file.

## The build

```
python installer/windows/build.py --no-sign                    every stage, for the pinned R
python installer/windows/build.py --stages conda,info,sign,check --no-sign
python installer/windows/build.py --help
```

It needs Windows x64, any Python 3.9 or newer, git, the internet, and about 15 GB. It leaves nothing
on the computer outside its build folder (`%TEMP%\rave-installer\<BuildId>`, `--build-dir`). A full
build takes about half an hour on a PC with 16 processors.

[build.py](build.py) runs the stages in order. Each has a step in R, in Python, or both
([steps](steps)), a log in `logs\<stage>.log`, and a file in `state\` with the facts that later
stages need. `roots\` has the files that ship, a folder per part.

| Stage | What it makes |
| --- | --- |
| r | `roots\r`: CRAN's R, unpacked by its own installer. The build uses this R, too |
| library | `roots\build\library`: RAVE's packages, ready-made ones only, and this checkout's ravemanager |
| assets | `roots\shared`: pipelines, snippets, the template brain with its license; `roots\build\share`: package data |
| pandoc, nodejs | `roots\pandoc`, `roots\nodejs`: from their zip files |
| python | `roots\python`: python.org's embeddable Python with the packages of [requirements.txt](requirements.txt) |
| conda | `roots\conda`: Miniforge, and RAVE's environment made by `ravemanager::configure_python()`, with OpenBLAS |
| app | `roots\app`: `RAVE-launcher.exe`, by the C# compiler that is a part of Windows, and Microsoft's DLLs for the web view |
| info | `BUILD`, `LOCK` and the profile's template; the front and postinstall.py; `roots\bin\rave.exe` |
| sign | nothing yet: `--no-sign` is required |
| check | nothing: tries what ships, see below |
| setup | `out\RAVE-<BuildId>-R<x.y>-x64.exe` |

The stages library and assets, most of the checks and the helpers of the R steps are the same code
as on macOS ([installer/common](../common)). [pins.dcf](pins.dcf) has the version and SHA-256 of
every download that is not an R package. The installer of an R version that is not pinned must have a
valid signature.

**Stage check** starts from the finished files and downloads nothing. Every R package loads, and none
is missing that a pipeline needs; R, pandoc, Node.js and Python are the pinned ones, and Python
imports RAVE's packages; every program and DLL finds the DLLs it asks for; no file names the build's
folders; `rave start` and `rave launcher` answer in a scratch installation without the internet,
`RAVE-launcher.exe` shows the launcher and ends it, and they change none of the files. The setup is made
only from files that passed.

**`rave.exe`** is the program that conda puts in front of every command of its environments
(`conda\shell\cli-64.exe`, signed by Anaconda). It runs `rave-script.py`, beside it, with the Python
that the first line of that file names. So the command needs no program of RAVE's own, which would not be
signed. The programs that pip made in RAVE's environment get the same program, for the same reason.

**Paths of the build.** conda and pip write the path of their folder into about 450 files. The build
writes `C:\RAVE-INSTALL-ROOT` in place of it and lists the files (`files-with-paths.txt` in the conda
folder); postinstall.py puts the real folder in. conda unpacks files with paths too long for Windows, so
its stage works in a folder with a short path and moves the result.

**Compiled Python files** (`.pyc`) are not in the setup program, which is 60 MiB smaller without them:
each names the folder it was made in. postinstall.py makes the 14,500 files on the computer, with RAVE's
own Pythons (42 s here). They have to be there after the install, as the launcher's Python runs with
`-B` and writes none: it would compile Django at every start.

**A virus scanner** holds up each file that it has not seen lately, by about 10 ms, and RAVE has
83,000. So stage check reads many files at the same time, and stage setup reads them just ahead of
Inno Setup, which takes them one by one (`read_ahead()` in [helpers.py](helpers.py)). Without that,
stage setup took 22 minutes instead of 6 in an earlier build, which had 109,000 files.

**Test builds.** `--quick` makes a larger setup program in less than half the time, and does not ask
for stage check. After a full build, `--stages app,info,sign,setup --build-id <next> --no-sign --quick`
makes one with another build id from the same files, to try an update.

## Licenses

The setup program as a whole is released under the GNU General Public License, version 3, because RAVE
uses R packages that are under it. ravemanager itself stays under the MIT License, and every part keeps
its own license. The setup shows [license.txt](resources/license.txt) and installs it: stage setup puts
in the name, version, license and source of each part. Stage conda stops at a proprietary Python package,
such as Intel's MKL; only Microsoft's runtime DLLs pass.

The template brain is under FreeSurfer's license, which wants its whole text in every copy. "Licenses and
sources" in the [macOS README](../macos/README.md) says why it can ship beside the GPL's programs, and
what to do for a template brain of another origin. The texts of both licenses are in
[installer/common/licenses](../common/licenses).

## CI

Two workflows, which this installer shares with the ones for macOS and Ubuntu. "CI" in the
[macOS README](../macos/README.md) describes their macOS jobs.

[installer.yaml](../../.github/workflows/installer.yaml) builds the installers for macOS, Windows and Ubuntu in one run. It is started
by hand (Actions > installer > Run workflow). GitHub offers this once the file is on `main`; from then on
it can build any branch. It asks four things:

| Input | Default | Meaning |
| --- | --- | --- |
| r_version | release | the R version, for every installer: release, or a full version such as 4.6.2 |
| build_id | (required) | the RAVE installer version, which is the build id: YYYY.MM.N. A test id, 0000.0.N, is taken only without publish |
| use_cache | true | start from the build cache. Unchecked, the build starts from nothing |
| publish | false | put the setup program on a draft GitHub release when every Windows test passed (and sign, notarize and release the macOS pkg) |

The setup program is not signed, with publish or without: RAVE has no certificate for Windows yet. The
names of the Windows jobs start with `windows-`. They need nothing from the macOS jobs, so a failure there
does not hold back the setup program.

| Job | What it does |
| --- | --- |
| inputs | for every system, before a build starts: checks the build id (a test id with publish stops the run), and turns release into CRAN's current R version |
| windows-build | every stage; then build B+1 with `--quick`, for windows-test-replace |
| windows-unit-tests | job windows of the workflow below |
| windows-test-install | [as_account.ps1](ci/as_account.ps1) makes a new account that is no administrator and has no network, with a space and an "ë" in its name. In it, [test_install.py](ci/test_install.py) installs RAVE silently, runs every part of it, and removes it |
| windows-test-replace | test_install.py, in an account with R and another RAVE: installs build B, changes it, adds packages, installs build B+1 over it, then without the optional parts, and removes it. The other RAVE must stay as it was |
| windows-remove-next, windows-purge-cache | remove build B+1 and the older build caches |
| windows-release | with input publish: a draft GitHub release, when every Windows test passed |

The build job keeps a cache for each R version, as on macOS: the downloads, the R library and the
conda folder. The stages use what is still right and update RAVE's packages. Without input use_cache the
build starts from nothing, and its result still becomes the newest cache.

[installer-tests.yaml](../../.github/workflows/installer-tests.yaml) runs the offline tests with each push
to `main` or to a pull request that changes the installer, ravemanager or the launcher. Both its job
`macos` (`common`, `cli`, `launcher` and `macos`) and its job `windows` (`common`, `cli`, `launcher` and
`windows`; see "Tests") give each part a runner of its own, so that they run at the same time and one that
stops does not keep the others from running. The build workflow calls it once for each system.

test_install.py also runs on a computer in use, with a trial setup (`--id=`); its header says how.

## Tests

```
Rscript installer/tests/starter.R                 (npm test)
Rscript installer/tests/starter.R cli launcher    (npm run test:cli, ...; RAVE_TEST_PYTHON for Django)
python -B -m unittest discover -s installer/tests/windows
```

Without names, the starter runs all four parts on Windows: `installer/tests/common` (ravemanager and the
build's R helpers), `installer/tests/cli` (the `rave` command and its R code), `installer/tests/launcher`
(and launcher 2's Django tests when `RAVE_TEST_PYTHON` names a Python with its packages) and
`installer/tests/windows`. With names of parts, it runs only those. In `windows`:

| File | What it tests |
| --- | --- |
| test_build.py | build.py: options, the order of stages, the environment of a step, logs, pins |
| test_steps.py | the helpers, the DLL check, and the steps conda, info and setup on small folders |
| test_postinstall.py | postinstall.py: paths, profile, `PATH`, records |
| test_setup.py | the setup program with small files: install, update, refusal, failure, parts, uninstall |
| test_app.py | stage app, and RAVE-launcher.exe with a stand-in for `rave`, on a desktop that nobody sees (for an administrator, on the account's own) |
| test_ci.py | what the workflows and the install test share with the rest |

At its end the starter names the tests that failed. It also ends the programs that a test left running,
and names them. On GitHub it stops a part after 40 minutes, and what it has to say about a part is an
annotation on the run's page, which can be read without signing in: the tests that failed, the one that
ran when the part was stopped, and the programs that ran on.

All are offline, in scratch folders below `%TEMP%`, and change nothing of the account. Those in
`windows` need a `%TEMP%` whose path has only plain letters and digits, as a build folder's has: when
your account's name has a space, set `TEMP` and `TMP` to another folder. Some need a conda (for its
signed program), Inno Setup, or WebView2 and its package from nuget.org, and are skipped without them;
[fixtures.py](../tests/windows/fixtures.py) says which variables name them.

## Not in this version

- **A signature.** Without one, Windows warns people who download the setup program, and Smart App
  Control, which is on in some new Windows 11 installations, may block it or an unsigned program in it,
  such as `RAVE-launcher.exe`, without a way to allow it. RAVE is applying for SignPath Foundation's
  free signing: "Code signing policy" in the repository's [README](../../README.md#code-signing-policy)
  says what it will sign. Their terms allow signing only what a project builds from its own source:
  for RAVE, the setup program, its uninstaller and `RAVE-launcher.exe`. The programs of other projects
  in it keep their makers' signatures, or have none, and those without one stay a risk with Smart App
  Control. Stage sign is where `RAVE-launcher.exe` gets signed, before stage check, which tries what
  ships. The uninstaller is made, and signed, while stage setup compiles the setup program, and the
  setup program is signed after that.
- An install for every account of a computer, and RAVE on Windows for ARM.
- Compilers: `rave install` can only add R packages that have a Windows binary or no compiled code,
  unless [Rtools](https://cran.r-project.org/bin/windows/Rtools/) is installed.
- A firewall rule. When a session or launcher should answer other computers, Windows asks, and an
  administrator has to allow it.
- HTTPS for the launcher.
