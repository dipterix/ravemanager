# Windows installer: the macOS-only parts of launcher 2

Notes for building and testing the RAVE installer for Windows. Written on 2026-12-25 on macOS by
reading the code at commit 9128e94; nothing was run on Windows. Items marked [verify] need a
Windows run to confirm. Later on 2026-12-25 every macOS-only part was put behind one helper per
part (see "Helpers" below); the line numbers in the items are still those of 9128e94.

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

## Open decisions (proposals only)

1. On hold while HTTPS is skipped on Windows. HTTPS key and certificate request (item 5):
   Python's standard library cannot make them.
   Proposal: the `cryptography` package, one more launcher package in the installer's Python.
   Other ways: the openssl program inside the installer's conda environment; our own key math
   in builtin Python (about 200 lines of security code to own).
2. Logs, job folders and caches (item 11): they grow large, and roaming profiles copy
   `%APPDATA%` at every sign-in. Windows, and `tools::R_user_dir()`'s own cache, keep such files
   in `%LOCALAPPDATA%`. Use `%LOCALAPPDATA%` for them?
3. Per-user install root (item 13): `AppData\Local\RAVE`, or Windows' usual
   `AppData\Local\Programs\RAVE`.
4. Token store (item 6): a builtin format v2.
5. What runs behind `rave.exe` (item 15): route (1), Git for Windows in the installer runs the
   same bash script, or route (2), the script's work moves into R with a tiny front per system.
6. RAVE.app's counterpart (item 20): a Start-menu shortcut to `rave launcher`.

## Helpers (2026-12-25)

Each macOS-only part is behind one helper that checks the system inside. Python:
`inst/launcher2/launcher/system.py`; R: `R/system-helpers.R`. The macOS side of each is the code
as it was. Each Windows side is marked `# FIXME: To be implemented on windows`, then
`# Proposed: <the way>`, and stops with "not on Windows yet: <helper>()" (Python raises
`NotOnWindowsYet`). Search for that FIXME to find every place to work on. Four answer on Windows
already: `https_supported()` (False), `can_replace_loaded_packages()` (False),
`launcher2_default_caddy()` ("": no Caddy) and `uninstall_hint()` (a placeholder line).

| Item | Python, `system.py` | R, `system-helpers.R` |
|---|---|---|
| 1 Owner's name | `owner_username()` | |
| 2 One launcher per account | `lock_file()` | |
| 3 Stopping the launcher | `catch_stop()` | `stop_launcher()` |
| 4 Time zone | `local_time_zone()` | (R passes `RAVE_LAUNCHER2_TIME_ZONE`) |
| 5 HTTPS | `https_supported()` | `launcher2_default_caddy()` |
| 6 Saved servers | `openssl_program()` | `openssl_program()` |
| 7 Open folder, Open logs | `open_folder()` | |
| 8 Calling `rave` | `run_with_time_limit()` | |
| 9 Wording | `uninstall_hint()` | |
| 11 RAVE's folders | `support_dir()` | `rave_paths()`, `profile_default_comments()` |
| 12 Comment folders | (reads what R passes) | (R passes both folders) |
| 13 Program paths | | `conda_env_python()`, `launcher2_default_rave()`, `launcher2_default_caddy()` |
| 14 Full path or not | | `is_full_path()` |
| 16 Processes | | `ps_value()`, `ps_lines()`, `process_table()`, `process_command_table()`, `port_owner()`, `send_signal()` |
| 17 Starting R | | `rscript_program()` |
| 18 Profile tools | | `read_folder_link()`, `link_folder()`, `copy_tree()`, `run_plain_r()` |
| 19 State files | `replace_file()` | `replace_file()` |
| --ignore-running | `can_replace_loaded_packages()` | `can_replace_loaded_packages()` |

Done on macOS with the helpers, nothing more needed there:
- 4: `start_launcher2()` passes R's zone (`Sys.timezone()`, which maps Windows zone names itself)
  as `RAVE_LAUNCHER2_TIME_ZONE`; the launcher takes it first, then `/etc/localtime`, then UTC.
- 9: the pages' own text says "this computer" and "Open folder" on every system (one message
  from R is left, see below).
- 12: `start_launcher2()` passes both comment folders (`RAVE_LAUNCHER2_COMMENTS`: `comments` in
  `rave_paths()$support`; `RAVE_LAUNCHER2_VANILLA_COMMENTS`: `~/rave_data/comment_dir` in R's
  home, ravepipeline's default); a folder already named in those variables is kept.

No helper: 10 (the tests' bash stand-in for `rave`; a Python stand-in comes with the Windows
work), 15 (below), 20 and 21 (RAVE.app and the pkg). `tls.py` keeps `/usr/bin/openssl` and
`/sbin/route`: it runs only where `https_supported()` is true.

Left for the Windows work (the helpers do not cover these; macOS is not affected):
- Wording (item 9): a session started on 0.0.0.0 gets the job message "... Other computers on
  the network can open it on port <n> of this Mac." (`R/cli-job-session.R:562`). The launcher
  shows that message in its notices, and removes exactly that sentence when it shows the HTTPS
  address instead (`_LOCAL_HINT`, `views.py:178`; tests at `tests/test_views.py:500,508`).
  Change the R text and the pattern together; until then Windows users read "this Mac" there.
- HTTPS settings (item 5): Admin Tools hides its HTTPS card where `https_supported()` is false,
  but the Launcher settings card still shows HTTPS, HttpsPort, HttpsPrefix and CertBroker
  (`forms.py:41-52`), which do nothing on Windows; the HttpsPort help also says "on macOS".
  Hide those fields with `https_supported()`.
- Help page (items 11 and 13): `?start_launcher2` names only the macOS defaults: `rave` at
  `/Applications/rave/current/bin/rave`, Caddy at `/Applications/rave/ExternBin/caddy/caddy`,
  the data folder in the account's Application Support (`R/launcher2.R:20-48`). Add the
  Windows defaults when the Windows sides of `launcher2_default_rave()` and `rave_paths()` are
  written; the help page is made by roxygen from those comments.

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

20. RAVE.app [no counterpart]
    - Now: a Swift window app: starts `rave launcher --no-browser --exit-on-restart`, shows the
      page, starts it again on exit status 75, stops it on quit (SIGTERM to its process group),
      and reads its record (`~/Library/Logs/RAVE/Launcher/launcher.dcf`); `rave-app.sh` starts
      RAVE without the launcher.
    - Windows (proposal, Open decisions 6): a Start-menu shortcut that runs `rave launcher`,
      with the page in the default browser; a tray app later if wanted.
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
`rave` (`installer/macos/payload/bin/rave:348-354`).

## To verify on Windows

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

- R for Windows (x64) and the R library of RAVE's packages (Windows binaries).
- A conda Python environment with RAVE's Python packages plus the launcher's (django, waitress,
  whitenoise, psutil; tzdata; the `cryptography` package if Open decisions 1 chooses it).
- Node.js for Windows, if it stays. No Caddy while HTTPS is skipped on Windows.
- The `rave` front on PATH (item 15) and a Start-menu shortcut to `rave launcher` (item 20).
- The install root (`C:\Program Files\RAVE` or `AppData\Local`) and the data folders
  (`%APPDATA%`).
- A firewall rule when the launcher listens on 0.0.0.0: otherwise Windows Defender
  Firewall asks at the first start, and only an administrator can allow it.
- An uninstaller, which the About page names (item 9).

## Suggested order of work

1. Minimum to see the launcher page on Windows: items 1, 2, 13 (the Python path) and 14 (the R
   starter's path test). With no Windows `rave` yet, the pages show `rave` errors.
2. The launcher's other system parts, macOS unchanged: 3, 4, 7, 9, and the Python stand-in for
   the tests (10), so the Django tests run on Windows.
3. One folder rule for R and Python (11, 12), then the full-path test everywhere (14).
4. Process control in R (16, 17), file writes (19), profile tools (18).
5. The Windows `rave` (15) and the launcher's calls to it (8).
6. Saved servers (6), after Open decisions 4. HTTPS (5) is skipped on Windows for now.
7. The installer (20, 21).
