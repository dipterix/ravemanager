# Open the 'RAVE' launcher

Opens the 'RAVE' launcher, the page that lists, starts and stops 'RAVE'
sessions and shows the logs of the commands it runs. The 'RAVE'
installer for 'macOS' shows it in a window of its own (`rave launcher`);
this function opens the same launcher from a plain R session, for
example `Rscript --vanilla -e 'ravemanager::start_launcher()'`.

## Usage

``` r
start_launcher(port = NULL, launch_browser = TRUE)
```

## Arguments

- port:

  the port to listen on, a number from 1024 to 65535; default is `NULL`,
  a free port

- launch_browser:

  whether to open the launcher in the web browser; default is true

## Value

Invisibly, an integer: 0 when the launcher has stopped or was running
already, or 75 when it stopped to be started again (after 'RAVE' was
updated). Errors, such as a port that is in use, are signaled.

## Details

The launcher needs the packages shiny, shidashi, processx and httpuv,
which the 'RAVE' library has; this package does not depend on them.

One launcher runs for each account. When it runs already, the function
prints its address as `URL: <address>`, opens it when `launch_browser`
is true, and returns. Otherwise it prunes old launcher logs, copies the
launcher's files to the account's
`~/Library/Application Support/RAVE/LauncherApp` folder, picks the port,
records the launcher in `~/Library/Logs/RAVE/Launcher/launcher.dcf`,
prints its address, and runs it until it is stopped, for example with an
interrupt. The record is removed when the launcher stops.

The 'RAVE' build the launcher works with is the folder above the library
this package was loaded from, when that folder has `bin/rave`; otherwise
the build named in the installer's profile, when that build has
`bin/rave`. The installer's profile is the file that the environment
variable `RAVE_PKG_PROFILE` names (`rave launcher` sets it), otherwise
`/Applications/rave/profiles/rave.dcf`, which the 'RAVE' installer for
'macOS' puts there. Without a build the launcher still opens, but cannot
run 'RAVE' commands. The function applies no profile and changes no
environment variable.

## Examples

``` r

if (interactive()) {
  ravemanager::start_launcher()
}
```
