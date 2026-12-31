# Windows installer: the macOS-only parts of launcher 2

Notes for building and testing the RAVE installer for Windows. The items were written on
2026-12-25 on macOS by reading the code at commit 9128e94. Later that day every macOS-only part
was put behind one helper per part (see "Helpers"); the line numbers in the items are still those
of 9128e94. Then the open questions were tried on Windows 11 (see "Results on Windows"). Where an
item's Fix and a result differ, the result counts. What came out of it, the installer, is described
in [README.md](README.md).

Scope: launcher 2 (`inst/launcher2/`) and what it cannot run without: the R function that starts
it (`R/launcher2.R`), the `rave` command (`installer/macos/payload/bin/rave`), the R code behind
`rave` (`R/cli-*.R`, `R/profile*.R`), Caddy, RAVE.app (`installer/macos/app/`) and the pkg
(`installer/macos/`). Paths are relative to the repository root; launcher files are in
`inst/launcher2/launcher/`. Line numbers are those of commit 9128e94.

Each item: Now (what the code does), Windows (what happens), Fix (builtin Python or base R
first), Where (file and line). Tags: [no start] the launcher cannot start; [off] a feature
fails; [folder] files go to a wrong place; [text] wording only; [verify] needs a Windows run.

## The maintainer's rules (2026-12-25)

- Builtin Python (the standard library) as much as possible; Python solutions rather than
  external programs such as `/usr/bin/openssl`.
- Open folder and Open logs: one helper that picks the command per system.
- Windows data folders: `%APPDATA%` (roaming), as `tools::R_user_dir()` uses. Documents is never
  touched. The exact layout is still to be discussed.
- Programs: `C:\Program Files\RAVE` (x64) when an administrator installs, `AppData\Local`
  otherwise.
- Goal: a RAVE installer for Windows (.exe).
- HTTPS (Caddy) is skipped on Windows in the near term: hosting RAVE on a Windows server is not
  a goal (item 5).
- One helper per macOS-only part, with the system check inside, so callers never ask which
  system they run on; on Windows only the helpers need work (see "Helpers").
- Windows keeps a `rave` command: `rave.exe`, typed in cmd or PowerShell, with the same commands
  and output as on macOS (item 15).

## Decisions (2026-12-25)

The items call these "Open decisions"; the numbers are the same.

1. HTTPS key and certificate request (item 5): on hold while HTTPS is skipped on Windows.
   Python's standard library cannot make them. Ways, for later: the `cryptography` package; the
   openssl program of the conda environment; our own key math in builtin Python.
2. Logs, job folders and caches (item 11): everything is local except the profiles (see
   "Folders").
3. Install root (item 13): `%LOCALAPPDATA%\Programs\RAVE`. One account first, without an
   administrator; an install for all accounts comes later. x64 only.
4. Token store (item 6): format v2, with builtin Python and the R package openssl.
5. What runs behind `rave.exe` (item 15): neither route. A Python program ("the front",
   `installer/cli/`, standard library only) does what the bash script does, run by a small
   Python that ships with RAVE. It calls R only for the commands that need R, so a later
   client-only release can use it without R. Since 2026-12-29 macOS runs the same front:
   its `<build>/bin/rave` is a launcher file that runs it with the pkg's Python, which is
   now required there, and the bash script is soft-retired in `installer/macos/retired/rave`
   (see "The `rave` command" in `installer/macos/README.md`).
6. RAVE.app's counterpart (item 20): `RAVE-launcher.exe`, the launcher in a window of its own, with a
   Start-menu shortcut to it. (Until 2026-12-26: a shortcut to `rave launcher`, whose console window
   ended the launcher.)
7. R: RAVE's own copy inside RAVE's folder. The PC's own R, its library and its RAVE settings
   are not touched.
8. Profiles: `default.dcf` is the default one, and `user.dcf` uses the account's existing
   `rave_data`, when there is one. macOS keeps its names, `rave.dcf` and `local.dcf`.

## Folders

```
%APPDATA%\RAVE\profiles\             default.dcf, user.dcf, the account's other profiles

%LOCALAPPDATA%\Programs\RAVE\        programs: replaced by a new build, removed by the uninstaller
  bin\rave.exe, rave-script.py       on the account's PATH
  current\                           the build: library, front, BUILD, LOCK, UPDATED, profile.dcf
  ExternBin\                         R, python (small), conda, nodejs, pandoc

%LOCALAPPDATA%\RAVE\                 the account's files
  data\                              data_dir, raw_dir, bids_dir (can be moved in the profile)
  UserPreferences\shared\            pipelines, template brains, snippets, RAVE's settings
  comments\  Logs\  Logs\Jobs\  launcher2\
  additions.dcf                      packages added with `rave install`

%LOCALAPPDATA%\Temp\tmp-rave-cache-{user_md5}\     runtime cache
```

- `current` is a real folder, not a link as on macOS.
- `default.dcf` is never overwritten: a new build only adds the fields it lacks.
- `user.dcf` is a copy of `default.dcf` with only the three data folders changed. It is made at
  install when the account has a `rave_data` folder, and by `rave profile vanilla`. The library
  stays RAVE's own, because the account's packages are built for the PC's own R, which is often
  another version.
- The install folder may hold a space. With a non-ASCII letter in its path, or a longest path
  over 259 characters, the programs go to `C:\ProgramData\RAVE-<user_md5>` instead, closed to
  other accounts.

## Results on Windows (2026-12-25 and 2026-12-26)

Tried on Windows 11 with R 4.5.2 and 4.6.2, Python 3.14.11 and Inno Setup 6.7.1.

**The questions this file asked**

1. `Rscript.exe` (item 17): `bin\x64\Rscript.exe` runs R in its own process; only
   `bin\Rscript.exe` goes through cmd.exe. RAVE uses `file.path(R.home("bin"), "Rscript.exe")`,
   which is the x64 one.
2. Detached job runners (item 17) outlive the R that started them, but keep that R's output pipe
   open, so `rave job new` would look stuck until the job ends.
   `processx::conn_disable_inheritance()` before the start closes it.
3. Ctrl+Break (item 3) never reached the launcher's Python. Closing the launcher's standard input
   does the job: it is a pipe already, and Python stops in about a second.
4. `msvcrt.locking()` far past the end of the file (item 2) works: a second launcher sees the
   lock and can read the record.
5. tzdata (item 4) comes with django, but R's zone name makes the registry table unnecessary.
6. openssl.exe is in the conda environment, but the small Python and the client-only release have
   none: format v2 needs no program (item 6).
7. Replacing an open file (item 19): with two readers at 20 reads a second 1% of the renames
   failed at first, and all worked within 18 ms; with four readers that never pause, within one
   second. `replace_file()` tries for up to 3 seconds. A reader can be refused too, at the moment of
   the rename: one that never paused was, 21 times in 216 renames, and R then took the record for an
   empty one. `read_record_lines()` tries for up to a second, as `read_record()` of `rave` does.
8. Folder links (item 18): `Sys.junction()` works without an administrator, `file.symlink()` does
   not. `Sys.readlink()` gives "" for a junction; `normalizePath()` gives its target. On an
   existing link `Sys.junction()` makes a new link inside the old target and returns TRUE. So:
   make a link under a temporary name, `unlink()` the old one, rename.
9. curl.exe comes with Windows 10 and later (item 6).

**Trials for the installer**

| Trial | Result |
|---|---|
| Small Python: python.org's embeddable 3.14 (x64) with django, waitress, whitenoise, psutil, tzdata | 48 MB, 4,500 files, starts in 0.1 to 0.3 s (R: 0.9 s), runs all launcher tests. It ignores `PYTHONPATH` and does not put a script's folder on `sys.path`, so `manage.py` adds its own |
| Conda environment moved to another folder (63,700 files, 2.5 GB) | Its old path is in about 260 text files and in 15 programs made by pip. Rewriting takes under a second. Works in a folder with a space. With a non-ASCII letter only `conda install` fails |
| Trial setup with conda, R, 251 R packages and the small Python | 895 MiB, compiled in 2.5 minutes, installed in 6 minutes, removed in 1 minute with nothing left; every file arrived with its size and time |
| Folder links in the install folder | The uninstaller removes a link and keeps the files it points to. Programs that the setup runs can follow the account's links only with `RedirectionGuard=no` |
| Replacing ps while another R has it loaded | `install.packages()` only warns and puts the old package back, so an update would silently keep it. pak moves the old package aside and puts the new one in its place; the R that has the old one loaded goes on with it |

**Found on the way** (not in the items)

- **Shared ports.** On Windows waitress lets a second server listen on the same port, so a port
  in use was not noticed, and the other program could take the launcher's requests. The launcher
  binds its own sockets now (`own_ports()` in `system.py`).
- **Junctions are links too.** Any account can make one, and Python's `is_symlink()` says no to
  them, so the comment folders' "never follow links" rule missed them. `is_link()` knows both.
- **Consoles.** A program started without a console opens a window of its own: every start needs
  the "hidden" flag. processx's plain start gives a program an invisible console, which the
  programs it starts share. A detached start gives it none, so each program it starts opens a
  window: job runners are not started detached.
- **R's `~`** is Documents or the user folder, depending on where R was started. Windows code
  uses `USERPROFILE`, `APPDATA` and `LOCALAPPDATA`, never `HOME` or `~`.
- **Paths** come with `\` or `/`, in any case, and some with a `\` at the end (existing RAVE
  settings have such folders). RAVE stores and shows them with `/` (`real_path()`) and compares
  them in lower case (`path_key()`).
- **Process groups:** a Windows job object does the same. When the program that holds it is
  killed, everything it started ends too.
- **Process lists:** `ps::ps()` takes 2.2 s. The package's single calls take under 0.2 s for all
  processes, except parent ids (about 1 s). Command lines can only be read for the account's own
  processes.
- **Closed ports:** connecting to a port where nothing listens takes 2 s (on macOS no time), so
  every stopped session made the lists that much slower. `port_is_closed()` asks `netstat` first
  (0.3 s for all ports). On the way: R counts the time limits of its connections in whole seconds,
  so the 0.3 s that `port_accepts()` asked for meant R's default of 60 s, on macOS too. It is 1 s
  now.
- **Dead links:** a junction whose folder is gone looks like nothing at all to R
  (`is_dead_link()` finds it). Deleting a folder that has junctions in it keeps the folders they
  point to.
- **R on Windows** has no binary standard output, so `write_env_records()` can write to a file. It
  reads no `R_BROWSER`, and `system2(env = )` does nothing for programs. A temporary folder whose
  path has a space gets its short name (such as `JANEDO~1`); a non-ASCII letter stays as it is.
- **Long paths:** a path over 259 characters cannot be imported by Python (one of RAVE's modules
  failed that way in a deep trial folder) or packed by Inno Setup. The build checks the longest
  path and works in a short folder.
- **Smart App Control.** Windows 11 can block an unsigned program or DLL that Microsoft's cloud
  does not know, and offers no way to allow it. It let the unsigned trial setup run, but blocked
  a program made by pip, and a DLL that R had just built from source. Signing the setup and every
  unsigned program and DLL in it avoids this; packages added later with `rave install` or
  `rave update` stay a risk.
- **`rave.exe`** is conda's own wrapper, the program behind every command of a conda environment
  (`conda\shell\cli-64.exe`, 54 KB, signed by Anaconda). It runs `rave-script.py`, next to it,
  with the Python named in that file's first line, which must be a full path, so the setup
  writes it. Arguments arrive unchanged (quotes, `&`, `%`, `^`, line breaks, Unicode), exit
  statuses and standard input pass through, Ctrl+C waits for the clean-up, and killing it ends
  its Python. So there is no program of our own to build and sign.
- **What a `rave` command runs:** `rave.exe`, then Python (the front), then `Rscript.exe` (R
  itself). Ctrl+C or killing `rave.exe` ends `rave start`, `rave run` and `rave launcher` with
  everything they started, and so does closing the console window they run in. Jobs, and the
  sessions that jobs and the launcher start, go on.
- **docopt**, which reads the options of `rave start`, breaks words with a space on Windows when
  it takes them from the command line itself. `launcher.R` hands them to it.
- **New sessions** take 31 s on Windows, and 6 s without a bug in the package ravepipeline
  (0.2.0.18): `pipeline_find()` copies all of a pipeline's files once for each file
  (`for (f in fs) file.copy(fs, ...)`; it should be `f`). To be fixed there.
- **Updates while the launcher is open.** The launcher's R keeps ps and processx loaded, and each
  look at the sessions and jobs loads ravemanager, jsonlite and ps for a moment. With pak
  (`pak_install()`), `rave update` and `rave install` replace such packages, so the launcher
  neither stops nor pauses. Tried with the launcher's page open and another R that had two of the
  outdated packages loaded: all were replaced.
- **pak and ready-made packages.** pak takes a newer source over a ready-made package and compiles
  it, which fails without Rtools; CRAN's ready-made ones come days after the source.
  `pak_install()` gives pak ready-made packages only, and sources just for a package that has
  nothing else. pak also looks for new versions once a day only, so an update makes it look.
- **ravemanager itself** is replaced by `install.packages()`, in the first step of an update. This
  worked in 13 rounds with up to twelve `rave status` calls running all the time. When a file of
  the package is held open, R puts the old package back whole, and the update stops with an error.
- **Stopping an update:** `rave job stop --force` ends every process of it, and the next update
  works.
- **Long account names:** in the account's folders the longest path is a session's, in the Temp
  folder: 239 characters with an account name of 8 letters. With a name of more than 28 letters
  it passes 259, and those files would be missing.

**The build and the setup program** (steps 6 and 7)

- **conda in a short folder.** conda unpacks its packages into paths of up to 190 characters below
  its own folder, and failed on JupyterLab (261 characters) in the build folder. The build makes
  the environment in `%TEMP%\c` and moves it.
- **The longest path** in the installed programs has 198 characters below RAVE's folder (a file of
  JupyterLab), so that folder may have 60. With an account name of more than 23 letters the
  programs go to ProgramData.
- **Files that hold their folder.** conda and pip write it into about 450 files, some of them in its short
  form (`JANEDO~1`). The build puts `C:\RAVE-INSTALL-ROOT` there.
- **`.pyc` files** hold the folder they were made in too, as the name of their source. Otherwise they
  depend on the version of Python only, not on Windows or the computer. The build leaves them out, which
  makes the setup program 60 MiB smaller, and the setup makes them where RAVE is installed. That took
  78 s for the 14,500 files with 4 at the same time, as the virus scanner holds up each new file, and
  51 s with 12.
- **`%TEMP%` is a short name** for an account whose name has more than 8 letters or a space
  (`C:\Users\RUNNER~1\...` on GitHub's runner), while R and conda write the long one. The build gives
  its steps the long name, or the paths above would not be found.
- **numpy's linear algebra** is OpenBLAS, as on macOS: `configure_python()` asks for it
  (`conda_blas()`). conda-forge's choice on Windows is Intel's MKL, which takes 563 MiB, was the only
  proprietary part of RAVE besides Microsoft's own runtime DLLs, and made numpy crash (0xC06D007F) when
  the environment's `Library\bin` was not on `PATH`. rpymat's lines on BLAS look for `.dylib` and `.so`
  files only. In one process with R 4.6.2 and its own `Rblas.dll`, both libraries passed the same
  check: 224 kinds of conversion between R and numpy, linear algebra in R and numpy in turn, and the
  packages RAVE uses. OpenBLAS is as fast as MKL or faster for products, covariances and linear systems.
  The SVD and eigenvalues take 2.5 times as long (SVD of 1500 x 1500: 1.2 s, not 0.5 s) and least
  squares 3 to 5 times. With one thread per core instead of two (`OPENBLAS_NUM_THREADS`) these take 15
  to 50% less time, and products of matrices 25% more.
- **Qt** (590 MiB) came with conda's package `matplotlib`, on Windows and Linux only. RAVE opens none
  of its windows, so `configure_python()` installs `matplotlib-base`, which is the same without Qt.
  `plt.show()` still opens a window, with Tk, which comes with Python.
- **numpy and scipy** were replaced by pip's while it installed antspyx, as on macOS before.
  `configure_python()` keeps conda's on both systems now.
- **DLLs that are missing** show only when a program needs them, so stage check reads which DLLs each
  program and DLL asks for (`dlls.py`): none is missing.
- **The virus scanner** holds up the first read of each file by about 10 ms, that is 18 minutes for
  the 109,000 that RAVE had then. Many files read at the same time wait together, which takes a
  twelfth of that. It remembers which files it has seen, but about 100,000 at most: reading all of
  them before Inno Setup runs did not help much, reading them just ahead of it did (`read_ahead()`:
  6 minutes instead of 22).
- **ProgramData:** any account can make a folder `C:\ProgramData\RAVE` and then owns it, with a say
  in what is below it. So the programs get a folder of their own there, which the setup makes new
  and closes to others before it copies anything. It stays open to the account by name, not to its
  owner: what a setup makes after "Run as administrator" belongs to the administrators.
- **Renaming a folder** works while a program in it runs, so that alone would not protect a running
  RAVE. The setup opens RAVE's programs for writing, which Windows refuses while they run.
- **Inno Setup** takes nothing back when something fails after the files are copied. setup.iss puts
  the RAVE that was there before back itself, after a failure or Cancel at any point.
- **The window** (item 20). The C# compiler that is a part of Windows knows C# 5 only. The web view's
  own programs end a moment after the window, and hold their folder until then: RAVE-launcher.exe
  waits for them. To stop the launcher in order it joins the launcher's console and sends Ctrl+C there;
  a program that was started with Ctrl+C turned off hands that on, so it turns it on first. Windows
  gives a program small windows of its own, so RAVE's window is looked up by its title.
- **ravepipeline again:** `pipeline_install_local(set_default = TRUE)` also copies the folder that
  holds the archive's, a second copy of every pipeline (`R/raveio/rave-pipelines-<commit>`), which
  the macOS pkg has shipped, too. The build removes it. To be fixed in ravepipeline.

## Helpers

Each macOS-only part is behind one helper that checks the system inside. Python:
`inst/launcher2/launcher/system.py`; R: `R/system-helpers.R`. The macOS side of each is the code
as it was. The Windows sides were written on 2026-12-26, all but HTTPS, which is still marked
`# FIXME: To be implemented on windows` (`launcher2_default_caddy()`).

| Item | Python, `system.py` | R, `system-helpers.R` |
|---|---|---|
| 1 Owner's name | `owner_username()` | |
| 2 One launcher per account | `lock_file()`, `own_ports()` | |
| 3 Stopping the launcher | `catch_stop()` | `stop_launcher()`, `stop_launcher_env()` |
| 4 Time zone | `local_time_zone()` | (R passes `RAVE_LAUNCHER2_TIME_ZONE`) |
| 5 HTTPS | `https_supported()` | `launcher2_default_caddy()` |
| 6 Saved servers | `openssl_program()`, `token_format()` | `openssl_program()`, `remote_token_format()`, `curl_program()` |
| 7 Open folder, Open logs | `open_folder()` | |
| 8 Calling `rave` | `run_with_time_limit()` | |
| 9 Wording | `uninstall_hint()` | `uninstall_program()` |
| 11 RAVE's folders | `support_dir()` | `account_home()`, `rave_paths()`, `profile_default_comments()`, `shared_files_root()`, `additions_file()`, `account_temp_dir()`, `vanilla_rave_data()`, `vanilla_profile_file()`, `vanilla_takes_library()` |
| 12 Comment folders | `is_link()`; reads what R passes | (R passes both folders) |
| 13 Program paths | | `conda_env_python()`, `site_packages_glob()`, `conda_programs()`, `rave_install_roots()`, `launcher2_default_rave()`, `search_path_entry()`, `own_addresses()` |
| 14 Full path or not | | `is_full_path()`, `is_path_text()`, `real_path()`, `path_key()` |
| 16 Processes | | `ps_value()`, `ps_lines()`, `process_table()`, `process_command_table()`, `port_owner()`, `port_is_closed()`, `send_signal()`, `session_process_pid()` |
| 17 Starting R | | `rscript_program()`, `keep_output_private()` |
| 18 Profile tools | | `read_folder_link()`, `is_dead_link()`, `link_folder()`, `copy_tree()`, `run_plain_r()` |
| 19 State files | `replace_file()` | `replace_file()`, `read_record_lines()`, `remove_folder()` |
| Replacing packages in use | `can_replace_loaded_packages()` | `can_replace_loaded_packages()`, `update_package_type()`, `pak_install()` |

Done on macOS with the helpers, nothing more needed there:
- 4: `start_launcher2()` passes R's zone (`Sys.timezone()`, which maps Windows zone names itself)
  as `RAVE_LAUNCHER2_TIME_ZONE`; the launcher takes it first, then `/etc/localtime`, then UTC.
- 9: the pages' own text says "this computer" and "Open folder" on every system (one message
  from R is left, see below).
- 12: `start_launcher2()` passes both comment folders (`RAVE_LAUNCHER2_COMMENTS`: `comments` in
  `rave_paths()$support`; `RAVE_LAUNCHER2_VANILLA_COMMENTS`: `~/rave_data/comment_dir` in R's
  home, ravepipeline's default); a folder already named in those variables is kept.

Item 15, the front, has helpers of its own, in `installer/cli/rave_cli/system.py`: the folders
and programs of an installation, handing over to R (`exec` on macOS; on Windows a job object that
ends R with the front), starting batch files such as `npm.cmd`, finding running RAVEs, keeping the
computer awake (only when `RAVE_KEEP_AWAKE=1` is set, since 2026-12-30, on every system), and
UTF-8 output.

The builds share their steps `library` and `assets` and most helpers (`installer/common/`), with the
system check in the helpers (`build_on_windows()`).

No helper: 20 and 21 (RAVE.app and the pkg). `tls.py` keeps `/usr/bin/openssl` and
`/sbin/route`: it runs only where `https_supported()` is true.

Done with the Windows sides (2026-12-26):
- 6: format v2 for the saved servers' tokens, with HMAC-SHA256 only, the same bytes from R
  (`R/cli-remote.R`) and Python (`tokens.py`). macOS keeps v1.
- 9: a session's job message says "this computer" on every system. The Launcher settings hide
  the HTTPS fields where `https_supported()` is false. `?start_launcher2` names the Windows
  defaults.
- 10: Python stand-ins for `rave` in both test suites (`fake_rave.py`).
- 15: the front, `installer/cli/`: the bash script's commands, R code and exit statuses, and the
  same messages but for a few words. Tried in a trial installation with the real `rave.exe`:
  sessions, jobs, the launcher and `rave remote`.
- 18: `rave profile vanilla` writes `user.dcf`.

## Tests on Windows

- `Rscript installer/tests/starter.R` runs `installer/tests/common/` (without the few tests that
  are about macOS alone), `installer/tests/cli/`, `installer/tests/launcher/` (and launcher 2's
  Django tests when `RAVE_TEST_PYTHON` has the launcher's packages), and `installer/tests/windows/`
  (the tests of the build and the setup program, in Python; see [README.md](README.md), "Tests").
  With names of parts (`common`, `cli`, `launcher`, `windows`), it runs only those. The R tests
  need a Python for their stand-ins: `RAVE_TEST_PYTHON`, else the one on `PATH`.
- The tests' home, `%LOCALAPPDATA%` and `%APPDATA%` are scratch folders (`part.R`,
  `home_vars()`), so the account's RAVE is neither read nor changed. A test of the default home
  replaces `windows_documents()`, because the registry names the real Documents folder.
- `chmod` does nothing on Windows: `lock_folder()` closes a folder with `icacls`. That keeps files
  from being written, for every account. It may not keep folders from being made, renamed or
  deleted: when an administrator's Git Bash starts a program, as on GitHub's runner, it switches on
  the right to restore files (`SeRestorePrivilege`), and Windows then does not ask the rules of a
  folder for these. RAVE is right to say "Deleted <session>" there, because the folder is gone; only
  a test that expects a refusal fails, as it would for root on a Mac. So a test in which a folder
  must stay uses `keep_folder()`, which holds a file in it open, and one in which a folder cannot be
  made uses a path inside a file.
- R's `system2()` waits for more than the program it starts: also for every program below that one
  which was started with processx and `cleanup = FALSE`, as RAVE starts its jobs and sessions. When
  a test fails and leaves such a stand-in running, `system2()` comes back only when that one ends.
  So `starter.R` starts each part with processx, waits for that program alone, and then ends what
  its tests left (found with `ps::ps_mark_tree()`) and names it.
- `installer/tests/cli/` tests both `rave`s with the same tests. `RAVE_TEST_COMMAND` names the
  one to test: `python` (the front) or `bash` (the script, on macOS only).
- The tests' dead proxy is a small server on Windows, which closes every connection at once: a
  closed port takes 2 s to fail, and pak tries it dozens of times.
- On GitHub's runner `Rscript` is `bin\Rscript.exe`, which goes through cmd.exe and crashes (exit
  status 139) on `-e` with code of more than one line. `bin\x64\Rscript.exe` runs it. So R code in
  the workflow is a step of its own, with `shell: Rscript {0}`.

## Components

### Launcher web app (Python)

1. Owner's account name [no start]
   - Now: the `pwd` module (Python's Unix account database) gives the account that owns the
     launcher process, by its user id.
   - Windows: `pwd` does not exist; importing `auth.py` fails, so the launcher does not start.
   - Fix: on Windows `os.getlogin()` (builtin; Windows names the account that runs the
     process). Keep `pwd` on macOS and Linux: there `os.getlogin()` gives the account that
     logged in to the session, which is another account after `su` or `sudo -u`, and on Linux
     it fails without a terminal.
   - Where: `auth.py:9,22` (`owner_username()`).

2. One launcher per account [no start]
   - Now: one file is locked: `launcher.lock` in the launcher's data folder (`fcntl.flock()`,
     exclusive, non-blocking). The running launcher holds the lock as long as it runs and writes
     its record into that same file (Pid, URL, Started, HttpsURL). A second start of the same
     account fails the lock, reads the record, prints "A launcher runs already for this
     account. URL: ..." and opens that page. After a Restart, the new run reads the last run's
     URL from the file to decide whether to open the browser. R's own locks are lock folders
     made with `dir.create()` (`with_file_lock()`, `R/cli-state.R:274`); those work on Windows
     as they are.
   - Windows: `fcntl` does not exist; the launcher does not start.
   - Fix (builtin): `msvcrt.locking()` on one byte far past the record (Windows allows locking
     past the end of a file). Windows locks also block reading of the locked bytes, so the
     record's bytes must stay unlocked. [verify]
   - Where: `management/commands/runlauncher.py:20,55-84` (`take_lock()`, `write_record()`),
     `172-190` (`handle()`).

3. Stopping the launcher [off: Caddy left running]
   - Now: RAVE.app on quit, or the R function on Ctrl+C or Esc in R, sends the launcher's
     Python process SIGTERM, Unix's "please stop" signal. The launcher turns it into
     KeyboardInterrupt and shuts down in order: stops the poller and the comment indexer, stops
     Caddy (the separate program that serves HTTPS), deletes `caddy.pid` and RAVE.app's
     `launcher.dcf`, releases the lock, exits.
   - Windows: one program cannot send another that signal. processx's `signal(15)` becomes
     TerminateProcess, an immediate kill, so none of those steps run. Caddy keeps the HTTPS
     port (8443) busy until the next launcher start, which already finds and stops a left-over
     Caddy (`frontend.py:347-365`). When the R function started the launcher, its
     `kill_tree()` also kills Caddy. `caddy.pid` and `launcher.dcf` stay until the next start
     rewrites them.
   - Fix (builtin): on Windows the R function sends Ctrl+Break instead (processx's
     `interrupt()`), and the launcher handles `signal.SIGBREAK` the way it handles SIGTERM now.
     [verify: does the launcher's Python get Ctrl+Break when R runs in RGui, without a console?]
   - Where: `runlauncher.py:121-129,254-262`; `frontend.py:347-386`; `R/launcher2.R:186-229`
     (`signal(15L)` at 220, `kill_tree()` at 210 and 226);
     `installer/macos/app/Launcher.swift:1299-1302`.

4. Time zone [off: times shown in UTC]
   - Now: Django stores times in UTC (USE_TZ = True). To show them in local time, daylight
     saving included, it needs the zone's name, such as America/New_York, in TIME_ZONE. The
     launcher reads the name from where `/etc/localtime` points (macOS and Linux).
   - Windows: there is no `/etc/localtime`, so TIME_ZONE falls back to UTC and every time on the
     pages is off by the local offset (4 or 5 hours in New York). The builtin
     `datetime.now().astimezone()` gives only today's fixed offset, an hour off for half the
     year.
   - Fix (builtin): read Windows' zone name from the registry with `winreg`
     (`HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation`, value TimeZoneKeyName, such
     as "Eastern Standard Time") and map it with a small table shipped with the launcher
     (Unicode CLDR's windowsZones list, about 140 entries). `zoneinfo` (builtin) then needs the
     `tzdata` package on Windows, which Django already requires there. [verify that `tzdata` is
     in the installer's Python]
   - Where: `launcher2/settings.py:28-36` (`_time_zone()`), `183`.

5. HTTPS [off]
   - Now: the launcher makes its private key and certificate request with macOS's
     `/usr/bin/openssl` (`ecparam`, `req`), sends the request to the certificate broker and gets
     back the certificate Caddy serves. It finds the address to register with
     `/sbin/route -n get default` (which network interface carries the default route), then
     psutil.
   - Windows: neither program exists: the request fails ("/usr/bin/openssl could not run"), no
     address is found ("This Mac has no network IPv4 address on its default route ..."), and
     HTTPS stays off.
   - Fix, address (builtin): connect a UDP socket to a public address and read
     `getsockname()`: the local address the system would use; no packet is sent.
   - Fix, key and request: no builtin way; see Open decisions 1. The conda environment on the
     Mac has `bin/openssl` (OpenSSL 3.6.5); on Windows conda's `openssl.exe` should be in
     `Library\bin`. [verify]
   - Where: `tls.py:41-42` (OPENSSL, ROUTE), `239-262` (`make_key()`, `make_csr()`), `357-377`
     (`default_route_address()`); `frontend.py:535-562` (`first_start()`).
   - Decision (2026-12-25): skipped on Windows in the near term. `https_supported()` is False
     there: R gives the launcher no Caddy, the launcher skips the certificate broker lookup at
     its first start, the poller skips its HTTPS chores, the start message says HTTPS is not
     available, and Admin Tools hides its HTTPS card and dialog (its HTTPS actions answer 404).
     The fixes above wait until HTTPS comes back to Windows.

6. Saved remote servers [off]
   - Now: each person's remote servers are in `<launcher data>/tokens/<user>.dcf`. Each token
     is encrypted with `/usr/bin/openssl enc` (AES-256-CBC, key from PBKDF2 with 10000 rounds)
     and has an HMAC-SHA256 check (format v1); the key file `.key` is in the same folder. The
     launcher (Python) and `rave remote` (R) read and write the same files.
   - Windows: no `/usr/bin/openssl`: Tools > Remote Server cannot save a server, and the
     Comments page's Server menu and `rave remote` cannot use saved ones. (curl, which
     `rave remote` also uses, ships with Windows 10 and later.)
   - Fix (builtin): format v2: PBKDF2 from `hashlib.pbkdf2_hmac()`, a key stream from
     HMAC-SHA256 in counter mode XORed with the token in place of AES, the same HMAC check. On
     macOS, v1 files are converted once with the openssl that is there. `rave remote` does the
     same with the R package openssl (installed with RAVE; it has HMAC), so it needs no
     program.
   - Where: `tokens.py:1-14,26,142-200`; `R/cli-remote.R:5-13,62-250`.

7. Open folder and Open logs [off]
   - Now: `subprocess.Popen(["/usr/bin/open", folder])`.
   - Windows: no `/usr/bin/open`; the FileNotFoundError is not caught, so the page gets a
     server error.
   - Fix: one helper that picks the command per system: macOS `open`, Windows
     `os.startfile()` (builtin), Linux `xdg-open`; both views call it.
   - Where: `about_views.py:203-220` (`open_logs()`); `views.py:896-912` (`reveal()`).

8. Calling `rave` [off: left-over R processes, garbled arguments]
   - Now: every page action runs `rave <words>` with `subprocess.run()` (a list of words, no
     shell) and waits: the status poll every few seconds, profiles, jobs, sessions, comments.
     `rave` ends with `exec Rscript`, so the process the launcher started becomes R itself. One
     call has a time limit: `rave comment settings` (300 s, run by the comment indexer); at the
     limit Python kills that process, which is R.
   - Windows: there is no exec. A `rave` front stays, then `Rscript.exe`, then R itself
     (`Rterm.exe`, see item 17). The time-limit kill stops only the front; R keeps running.
     If the front is a batch file (.cmd), cmd.exe reads the arguments again: in an argument
     without spaces (Python quotes only arguments with spaces) `& | < >` start other commands
     and `^` disappears; `%NAME%` becomes a variable's value even inside quotes; a `"` inside an
     argument flips cmd's quoting. Example: `--to=C:\R&D\profiles` runs rave with
     `--to=C:\R`, then tries a command named `D\profiles`. Arguments that can carry such text:
     profile names and folders (`--name`, `--to`), Add subject paths and URLs, OpenNeuro
     subjects and tags, template names, comment and session folders (`rave comment settings`),
     remote server names, user names (`--by`, `--owner`). Comment texts go through a file
     (`--input`), so they are safe.
   - Fix: at the time limit, stop the whole process tree (psutil, already a launcher package).
     The `rave` the launcher calls on Windows must be a real program (`rave.exe`) or Rscript
     called directly, never a batch file (item 15).
   - Where: `rave.py:58-79`; `comments.py:65,610-630`; `tests/fake_rave.sh:1-5` (`--input`
     files).

9. Wording [text]
   - Now: "This Mac" (Start dialog, Comments' Server menu, HTTPS dialog and status, "Archive on
     this Mac", the Switch user dialog), "Open folder in Finder", About's
     `sudo /Applications/rave/r<x.y>/uninstall.sh`, the HTTPS note "on macOS, port 443 requires
     Host 0.0.0.0 or ::", and many Python messages that say "this Mac".
   - Fix: "this computer"; the uninstall line from `rave info`, per system.
   - Where: `templates/launcher/apps.html:45,91,194`; `comments.html:11`;
     `_https_dialog.html:4-12`; `_https_status.html:8,21`; `_sessions.html:37`; `base.html:97`;
     `about_views.py:34,149`; `frontend.py:343-344`.

10. Launcher tests [off on Windows]
    - Now: the tests (Django's test runner, with a scratch `RAVE_LAUNCHER2_HOME`) use a bash
      stand-in for `rave` (`tests/fake_rave.sh`); the HTTPS and token tests call
      `/usr/bin/openssl`; some comment tests use chmod and symbolic links.
    - Windows: Windows cannot start a `.sh` file, so every test that calls `rave` fails.
    - Fix: a Python stand-in run by the tests' own Python (`sys.executable`). Git for Windows is
      not needed: GitHub's Windows runners have Git Bash, but users do not.
    - Where: `tests/fake_rave.sh`; `tests/test_tls.py`, `test_runlauncher.py`,
      `test_comments.py`.

### Folders and program paths (R and Python)

11. RAVE's folders in R [folder]
    - Now: `rave_paths()` puts logs, jobs, profiles and support under `HOME/Library/Logs/RAVE`
      and `HOME/Library/Application Support/RAVE`; the default comments folder is
      `~/Library/Application Support/RAVE/comments`.
    - Windows: R's HOME (and `~`) is the Documents folder, so these would land in
      `Documents\Library\...`, often synced by OneDrive.
    - Fix: the maintainer's rule: `%APPDATA%`, as `tools::R_user_dir()` uses (data and config in
      `%APPDATA%\R\...`, cache in `%LOCALAPPDATA%\R\cache`); Documents is never touched. No R
      code may build RAVE folders from HOME or `~` on Windows. Layout to be discussed (Open
      decisions 2).
    - Where: `R/cli-state.R:12-21`; `R/cli-logs.R:1`; `R/profile-pkg.R:302`;
      `R/launcher2.R:231-247,303-309`.

12. Comment folders in Python [folder]
    - Now: the launcher builds its default comment folders from Python's home:
      `<home>/Library/Application Support/RAVE/comments` and `<home>/rave_data/comment_dir`. Its
      own data folder comes from R (`RAVE_LAUNCHER2_HOME`), so that one agrees.
    - Windows: Python's home is the user folder (`C:\Users\<name>`) while R's is Documents, so
      the Comments page would read other folders than RAVE writes to.
    - Fix: R passes both comment folders to the launcher (`RAVE_LAUNCHER2_COMMENTS` and
      `RAVE_LAUNCHER2_VANILLA_COMMENTS`, which the launcher already reads), as it passes the
      data folder.
    - Where: `launcher2/settings.py:86-107`; `dcf.py:17-27`; `R/launcher2.R:116-123`.

13. Default program paths [no start]
    - Now: `rave` at `/Applications/rave/current/bin/rave` (or `RAVE_CLI`), Caddy at
      `/Applications/rave/ExternBin/caddy/caddy` (or on PATH), Python at `<env>/bin/python`. The
      bash `rave` uses `<root>/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python`,
      `.../nodejs/bin/node` and `.../caddy/caddy`.
    - Windows: none of these exist, and a conda environment's Python is `<env>\python.exe`. The
      R function refuses to start ("Launcher 2 needs rpymat's Python, which is not at ...").
    - Fix: the maintainer's rule: the install root is `C:\Program Files\RAVE` (admin, x64) or
      `AppData\Local` (otherwise), and every program is found from that root, as the bash
      `rave` finds its build from its own place; `python.exe` at the environment's top on
      Windows.
    - Where: `R/launcher2.R:286-313`; `installer/macos/payload/bin/rave:195-197`.

14. "Is this a full path?" tests in R [no start, off]
    - Now: five places take a path as full only when it starts with "/" (or `~`): the R function
      that starts the launcher (`launcher2_path()`: otherwise the working folder is put in
      front); Add subject with `--method=native` (a folder or `.zip`, versus a sample name or
      URL); profile checks (folder fields must start with `/` or `~/`); the vanilla profile
      (RAVE's data folders); job delete (the session folder is deleted only when its path starts
      with `/`).
    - Windows: full paths start with a drive (`C:\` or `C:/`) or `\\server\share`. So the
      launcher refuses to start; Add subject takes `C:\data\s1.zip` for a sample name and fails;
      every Windows folder in a profile is a "problem" (the Profile page cannot save; commands
      with a strict profile stop); the vanilla profile ignores the data folders; job delete
      leaves the session folder.
    - Fix: one base R test that also knows drive letters and `\\server` paths, used in all five
      places.
    - Where: `R/launcher2.R:320-326`; `R/cli-job-types.R:224`; `R/profile-pkg.R:243`;
      `R/profile-vanilla.R:159`; `R/cli-job-commands.R:611`.

### The `rave` command

15. The script [nothing runs]
    - Now: 1,276 lines of bash 3.2, the only way into R for the launcher, RAVE.app and Terminal
      users. It finds its build from its own place (following links); sets `R_LIBS` and the
      profile (`RAVE_PKG_PROFILE`); refuses sudo; before install and update it checks that the
      account can write the build's library (administrators) and finds running RAVEs of the
      build (pgrep, id), stopping them on `--stop-running`; keeps the Mac awake during install
      and update (caffeinate); `--log <file>` writes a header (`id -un`, date) and a footer with
      the exit status; `rave job log` follows a log (`tail -f`) under `~/Library/Logs/RAVE/Jobs`;
      at the end it hands over to R (`exec Rscript -e <R code>`). R is CRAN's macOS R
      (`/Library/Frameworks/R.framework/Resources/bin/Rscript`).
    - Windows: no bash and none of those tools; nothing runs.
    - Decision (2026-12-25): Windows keeps the command as `rave.exe`, typed in cmd or
      PowerShell, with the same commands and output as on macOS. What runs behind it is a later
      plan (Open decisions 5), one of two routes:
      (1) Git for Windows inside the installer runs this same script. The script still needs
          Windows branches: where R is; finding running RAVEs (Git bash has no pgrep, and its ps
          does not show Windows programs' command lines [verify]), so R does that; keeping the
          PC awake; the admin check; switching off Git bash's rewriting of arguments that look
          like /paths (MSYS_NO_PATHCONV). The chain becomes rave.exe -> bash -> Rscript -> R,
          which the launcher must stop as a whole tree. The installer carries Git for Windows.
          Less work up front.
      (2) The script's own work moves into R (ravemanager), where most commands already go;
          each system's front then only starts Rscript with the arguments (macOS a few lines of
          bash, Windows a small `rave.exe`). One implementation, tested on macOS; the Windows
          differences stay in the R helpers. Cost: porting most of the script's 1,276 lines to R
          once. Windows parts: `Rscript.exe` of the installer's R; "keep awake" with
          SetThreadExecutionState, or skipped; the admin check stays "can write the library".
    - Where: `installer/macos/payload/bin/rave:24-27,161-197,297-390,482-610,618-650`;
      caffeinate at 786, 848, 1025, 1035, 1054; `1158-1200` (`run_logged()`).
    - Done (2026-12-26): neither route; see Decisions 5. Since 2026-12-30 the front keeps the
      computer awake only when `RAVE_KEEP_AWAKE=1` is set (Windows: SetThreadExecutionState).

### R code behind `rave`

16. Finding and stopping sessions and jobs [off]
    - Now: `rave` lists every process with `/bin/ps -axww` (pid, parent, process group, user id,
      start time; command lines for the session marker), finds a port's owner with
      `/usr/sbin/lsof`, and stops a session with `/bin/kill`: TERM, then KILL after a wait, to the
      session, its child processes and the Unix process groups they lead (a group is a process
      and what it started, signalled at once).
    - Windows: no ps, lsof or kill; the code reads "no such process". So every session and job
      reads as stopped (`rave status`, the Apps page); Stop, Delete, the 2-day sweep and
      `--stop-running` stop nothing, and RAVE's R processes keep running unseen.
    - Fix: the R package ps (installed with RAVE as a dependency of processx; works on Windows;
      called through `asNamespace()` like processx): process list with command lines and start
      times, children, port owners (`ps_connections()`), kill. Windows has no process groups:
      stop the process tree (children by parent id).
    - Where: `R/cli-sessions.R:96-118` (`ps_value()`), `207-228` (`port_owner()`), `455-500`
      (`ps_lines()`, `process_table()`), `585-660` (`send_signal()`,
      `stop_session_processes()`).

17. How R runs on Windows [verify]
    - Now: the process id a job records is R itself (bash `exec`), and the session marker
      (`rave-pkg-start:<BuildId>`, inside the `-e` code) is on that process's command line.
    - Windows: `Rscript.exe` is a small starter that runs R's console program (`Rterm.exe`) as a
      separate child and waits for it, so the recorded process and the marker would part ways.
      Job runners are started detached (processx, `cleanup = FALSE`); whether they outlive the
      launcher depends on how the launcher was started (Windows can tie child processes to
      their parent's life).
    - Fix: start `Rterm.exe` directly on Windows (callr does that) or record the child; check
      both on Windows.
    - Where: `R/cli-job-runner.R:30-41,164-172`; `R/cli-job-session.R:376-530`;
      `R/cli-sessions.R:16-22`.

18. Profile tools [off]
    - Now: "use shared snippets" makes the account's snippet folder a symbolic link to the
      build's shared one (`file.symlink()`); `rave` checks a profile's Python at
      `<env>/bin/python`; `rave profile vanilla` copies template models with macOS's `cp -c`
      (clone copy), fixes permissions with `/bin/chmod`, and asks a plain R for its folders
      through `/usr/bin/env -u`.
    - Windows: symbolic links need administrator rights or Developer Mode, so the snippet link
      fails for normal users; the Python check reports a missing Python (it is
      `<env>\python.exe`); cp, chmod and env are not there, so `rave profile vanilla` fails.
    - Fix: folder junctions on Windows (base R `Sys.junction()`, no admin needed); `python.exe`
      per system; base R `file.copy()` and `Sys.unsetenv()` in place of cp, chmod and env.
    - Where: `R/profile-pkg.R:645,720-760,782-870`; `R/profile-vanilla.R:55-70,400-440`.

19. Writing state files [off now and then]
    - Now: R (`write_lines_atomic()`) and the launcher (`DcfFile.write()`, the token files) write
      a record to a temporary file in the same folder, then rename it over the old one, so a
      reader never sees half a file.
    - Windows: that rename fails ("access denied") while another program has the file open: the
      poller's `rave status` reads every job and session record every few seconds, and
      antivirus scanners open new files. Writes then fail now and then: `rave` stops with
      "cannot write <file>", and a save on the launcher's pages shows an error.
    - Fix: on Windows, retry the rename for a short while (R and Python).
    - Where: `R/cli-state.R:78-90`; `dcf.py:68-92`; `tokens.py:79-97`.

### macOS by nature (needs a Windows counterpart)

20. RAVE.app [RAVE-launcher.exe]
    - Now: a Swift window app: starts `rave launcher --no-browser --exit-on-restart`, shows the
      page, starts it again on exit status 75, stops it on quit (SIGTERM to its process group),
      and reads its record (`~/Library/Logs/RAVE/Launcher/launcher.dcf`); `rave-app.sh` starts
      RAVE without the launcher.
    - Windows: a program of our own does the same (`installer/windows/app/RAVE-launcher.cs`;
      [README.md](README.md), "The window"). It is one C# file for the .NET Framework that is a
      part of Windows, so the build needs no compiler and RAVE brings no runtime. It shows the page
      with WebView2, and it asks Windows for running sessions, where RAVE.app reads records.
    - Where: `installer/macos/app/Launcher.swift`, `RAVE.swift`, `rave-app.sh`.

21. The pkg [no counterpart]
    - Now: `installer/macos` builds a .pkg: CRAN's macOS R, the R library, conda Python with
      RAVE's Python packages and the launcher's (django, waitress, whitenoise, psutil), Node.js,
      Caddy's macOS build; signed and notarized; the postinstall makes profiles.
    - Windows: the .exe installer, with the same parts in Windows builds (see below).
    - Where: `installer/macos/` (`build.sh`, `steps/`, `scripts/`, `pins.dcf`,
      `Distribution.xml.in`, `README.md`).

### Already fine on Windows

Django, waitress, whitenoise, psutil (`net.py`), the remote client (`remote_client.py`, urllib),
the log reader (`logs.py`), opening the browser (`webbrowser`), Caddy itself (it has a Windows
build), R's lock folders (`with_file_lock()`). `--ignore-running` is already refused on Windows
in the launcher (`config_views.py:300`), in R (`R/cli-job-types.R:82-100`) and in the bash
`rave` (`installer/macos/payload/bin/rave:348-354`). The session limit of launcher 2
(`SessionLimit`, `SessionLimitAction`, 2026-12-30; `inst/launcher2/launcher/limits.py`) has no
system-specific code; `installer/macos/README.md` ("Session limit in the launcher") describes it.

## To verify on Windows

All answered: see "The questions this file asked", with the same numbers.

1. `Rscript.exe` runs R as a separate `Rterm.exe` child (item 17): watch
   `Rscript -e "Sys.sleep(30)"` in Task Manager, or with `ps::ps()`.
2. Detached job runners (processx, `cleanup = FALSE`) keep running after the R that started them
   and the launcher exit (item 17).
3. The launcher's Python receives Ctrl+Break from processx's `interrupt()` (item 3), with R in
   RGui and in Rterm.
4. `msvcrt.locking()` on a byte past the end of the file: a second launcher sees the lock and can
   still read the record (item 2).
5. The installer's Python has tzdata: `python -c "import tzdata"` (item 4).
6. The conda environment has `Library\bin\openssl.exe`: both `openssl_program()` helpers propose
   it for the saved servers (item 6), and HTTPS might use it later (item 5).
7. How often a rename over an open file fails while the poller runs (item 19).
8. `file.symlink()` without administrator rights, and `Sys.junction()` for the snippet folder
   (item 18).
9. `curl.exe` is on PATH (`where curl`) for `rave remote` (item 6).

## What the Windows installer must provide

- RAVE's own R for Windows (x64) and the R library of RAVE's packages (Windows binaries).
- The small Python with the launcher's packages (django, waitress, whitenoise, psutil, tzdata),
  which runs the launcher and the `rave` front.
- A conda Python environment with RAVE's Python packages, and Node.js: both optional, both
  ticked. pandoc. No Caddy while HTTPS is skipped on Windows.
- `rave.exe` on the account's PATH (item 15), and `RAVE-launcher.exe` in the Start menu (item 20).
- The folders and the profiles in "Folders".
- An uninstaller, which the About page names (item 9).

Not in the first version: a firewall rule for a launcher or session that listens on 0.0.0.0. Only
an administrator can add one. Windows Defender Firewall asks at the first start, and only an
administrator can allow it.

## Order of work

1. The trials above. Done.
2. The launcher in Python (items 1 to 10, 12). Done.
3. ravemanager in R (items 11, 13, 14, 16 to 19). Done.
4. The `rave` front in Python and `rave.exe` (item 15). Done.
5. Jobs, sessions and updates with that front. Done.
6. The build: `installer/windows/build.py`. Done.
7. The setup program (items 20 and 21). Done.
8. CI, and `installer/windows/README.md`. Written. The tests' workflow has not passed yet. On the
   pull request it first stopped before the first test, because of a mistake in the workflow. Then a
   test that locks a folder failed (see "Tests on Windows"), and the run still went on at its limit
   of 90 minutes, while all the tests take 25 minutes on a developer's computer. What it waited for
   is not known; most likely for a program that a failed test had left running. Now the starter ends
   such programs, stops a part after 40 minutes and names the test that ran, and each part has a
   runner of its own. The build's workflow has not run yet.
