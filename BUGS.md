# Known bugs

## RAVE sessions start slowly on Windows

- **Found:** 2026-12-26, in real starts from launcher 2 on a Windows 11
  PC with an SSD and Defender’s real-time protection on.
- **Versions:** RAVE builds 2026.12.1 (the new session timed below) and
  2026.12.3 (the restart), both with R 4.6.2, ravemanager 1.0.77,
  ravepipeline 0.2.0.18 (`6792005`) and ravedash 0.1.3.60 (`3b9ffb4`).
  The last two are the newest published versions, so `rave update` does
  not help. The lines cited for ravemanager are those of `a9fbed5`.
- **Status:** open.

### Symptom

From the click on Start until RAVE’s page loads:

|  | New session | Restart |
|----|----|----|
| Launcher, `rave job start`, the job’s runner | 1.5 s | 1.6 s |
| `rave session new`, which makes the session’s folder | 39 s | not run |
| `rave start`, until the page loads | 9 s | 6.7 s |
| **Total** | **about 50 s** | **8.3 s** |

A second new session, made from a comment, was reported as running after
45 s. The times come from the job records, the logs and the creation
times of the files. Single steps were also timed on their own, and the
copying was run again in a scratch folder, with today’s code and with
the suggested code.

### Causes

|  | Cause | Package | New session | Restart |
|----|----|----|----|----|
| 1 | Each pipeline is copied many times | ravepipeline | 25 to 30 s |  |
| 2 | A new session starts R twice | ravemanager, ravedash | 2 to 3 s |  |
| 3 | Pipelines are copied file by file | ravepipeline | 1 to 2 s |  |
| 4 | Template files are copied, then deleted | ravedash | 1 s |  |
| 5 | Pandoc is searched for, though the profile names it | ravedash | 1 s | 0.5 s |
| 6 | The runner waits for `netstat` | ravemanager | 0.5 s | 0.8 s |

The times are about what a fix would save.

### 1. Each pipeline is copied many times

`pipeline_find()` in ravepipeline, `R/pipeline-install.R:404-406`:

``` r

for (f in fs) {
  file.copy(fs, path, overwrite = TRUE, recursive = TRUE)
}
```

- `fs` is everything in the pipeline’s folder, so each round copies all
  of it again. For the 19 installed pipelines that makes 8,219 file
  copies instead of 467.
- [`ravedash::new_session()`](https://dipterix.org/ravedash/reference/rave-session.html)
  lists the pipelines first (`R/core-app.R:162`), and `pipeline_list()`
  calls `pipeline_find()` for each one. The copies go into a folder of
  that R process (`temporary_session_root()`), so every new session
  starts over.
- In the scratch folder the loop took 30 s and a single copy 0.6 s. That
  fits the new session above: 32 of its 39 s passed before it had its
  id, which is made right after the pipelines are listed. In an earlier
  trial, all of `rave session new` took 31 s with the loop and 6 s
  without it
  ([windows-notes.md](http://dipterix.org/ravemanager/installer/windows/windows-notes.md),
  “New sessions”).
- **Suggested fix:** call
  `file.copy(fs, path, overwrite = TRUE, recursive = TRUE)` once,
  without the loop. In the scratch folder this gave the same files.

### 2. A new session starts R twice

- The job’s runner runs `rave session new` and waits for it, then runs
  `rave start --session <id>` (ravemanager, `R/cli-job-session.R:410`
  and `:472`). Each starts R, applies the profile and loads the
  packages.
- The reason is the id. A running session is recognised by the
  `--session <id>` on its command line, so `rave start` has to be given
  the id.
  [`ravedash::new_session()`](https://dipterix.org/ravedash/reference/rave-session.html)
  makes the id itself and cannot be given one.
- **Suggested fix:** add a `session_id` argument to `new_session()`, let
  the runner make the id, and let `rave start` make and open the session
  in one R. Today `inst/shell/launcher.R:34-36` refuses `--new-session`
  together with `--session`.
- Two cases need care:
  - A session made from a comment needs its folder before RAVE starts,
    because `rave comment apply` writes the comment’s settings into it.
  - When `new_session()` fails, its half-made folder stays behind, and
    the session list shows it as stopped. That is so today as well. With
    one R the failed job would also name that session, so
    `new_session()` should then remove the folder.
- Smaller, in the same place:
  [`use_profile()`](http://dipterix.org/ravemanager/reference/rave-profile.md)
  loads ravecore only to print the cache folder (`R/profiles.R:835`),
  which costs `rave session new` 0.5 s.
  `ravepipeline::raveio_getopt("tensor_temp_path")` gives the same
  folder. `rave start` would gain nothing, as rave loads ravecore
  anyway.

### 3. Pipelines are copied file by file

- `pipeline_fork()` in ravepipeline (`R/pipeline-tools.R:772-783`) calls
  `dir_create2()` and [`file.copy()`](https://rdrr.io/r/base/files.html)
  for every file. In the new session above this took 3.0 s for 486
  files.

- R copies into an existing folder in C. From file to file it creates
  the file, appends to it, and sets its mode and date in separate steps.

- **Suggested fix:** one
  [`file.copy()`](https://rdrr.io/r/base/files.html) per folder. In the
  scratch folder this took 0.7 s instead of 2.0 s, and gave the same
  files, contents and dates:

  ``` r

  for (sub in unique(dirname(fs))) {
    to <- file.path(dest, sub)
    dir_create2(to)
    file.copy(file.path(src, fs[dirname(fs) == sub]), to, overwrite = TRUE, copy.date = TRUE)
  }
  ```

### 4. Template files are copied, then deleted

- `ensure_template()` in ravedash (`R/core-app.R:28-44`) copies 718
  files of `rave-pipelines` and then deletes 596 of them, the folder
  `modules`.
- In the scratch folder it took 1.3 s, and 0.2 s without `modules`, with
  the same files at the end. When the files had not been read for a
  while it took 7.9 s, probably because the virus scanner checks them
  again.
- **Suggested fix:** leave `modules` out of the copy, and still make the
  empty folder.

### 5. Pandoc is searched for, though the profile names it

- `launch_session()` in ravedash (`R/core-app.R:516-525`) asks rmarkdown
  for pandoc, although the profile has already set `RSTUDIO_PANDOC`.
  rmarkdown starts pandoc to read its version, once for `RSTUDIO_PANDOC`
  and once for the `PATH`. The profile sets both to the same folder, so
  that is two starts of 0.23 s each.
- A new session does this twice, because `new_session()` ends with a dry
  run of the start.
- On Windows the answer is then lost. `pandoc_exec()` returns
  `<folder>/pandoc`, but the file is `pandoc.exe`, so
  [`file.exists()`](https://rdrr.io/r/base/files.html) is FALSE and
  `prelaunch.R` sets `RSTUDIO_PANDOC = ""`. rmarkdown 2.33 still finds
  pandoc through the `PATH`. Code that reads the variable itself does
  not.
- **Suggested fix:** keep `RSTUDIO_PANDOC` when its folder holds
  `pandoc` or `pandoc.exe`, and ask rmarkdown only otherwise.

### 6. The runner waits for `netstat`

- While RAVE starts, the runner checks again and again whether the port
  answers, with a pause of 0.25 s (`R/cli-job-session.R:548`). On
  Windows each check runs `netstat` first (`port_is_closed()`,
  `R/system-helpers.R:707`), which takes 0.3 s. So the runner can notice
  RAVE up to 0.9 s late.
- `netstat` cannot simply go: connecting to a closed port takes 2 s on
  Windows.
- **Suggested fix:** ask only the session’s own process for its ports.
  `ps::ps_connections(ps::ps_handle(pid))` took less than 0.01 s for a
  running session, and `port_owner()` (`R/system-helpers.R:663`) already
  has the test. A `netstat` every few seconds would still cover a port
  that another process holds.
- Before a restart, `choose_session_port()`
  (`R/cli-job-session.R:38-45`) searches every process for the port (0.2
  to 0.4 s) and then runs `netstat` as well. When `port_is_closed()` is
  TRUE, that search is not needed.

### What the fixes would bring

These are estimates from the times above. Fixing 1 alone should bring a
new session down to 15 to 20 s, and fixing all six to 10 to 14 s. A
restart would go from 8 s to about 7 s. What remains of a restart is
starting R and loading RAVE’s packages (about 2 s), the app and its
first page (about 3 s), and the launcher’s part (1.6 s).

### Not the cause

- The launcher and `rave.exe`: `rave --help` takes 0.2 to 0.4 s, and
  everything up to the job’s runner 1.5 s.
- The launcher’s message that a session runs. It came 11 s and 16 s
  after the click in two restarts, but the launcher checks only every 3
  s and waits for two equal answers. In the restart timed above, the
  page had loaded 3 s before the message.

### Not checked

- macOS. Nothing was timed there. The copy loop runs there too.
- The fixes for 2, 5 and 6 were not tried. Those for 1, 3 and 4 were
  tried in a scratch folder only, not in the packages.
