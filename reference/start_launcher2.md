# Open launcher 2 of 'RAVE'

Starts launcher 2, a web page (a Django application that ships with this
package) that lists, starts and stops 'RAVE' sessions and jobs by
running the `rave` command. The function finds the Python of the R
package rpymat, checks that it imports Django, waitress, whitenoise and
psutil, then runs the launcher in the foreground until it stops; it runs
it again when the launcher asks for a restart (exit status 75).

## Usage

``` r
start_launcher2(
  launch_browser = TRUE,
  rave = launcher2_default_rave(),
  python = NULL,
  home = launcher2_home(),
  caddy = NULL,
  restart = TRUE
)
```

## Arguments

- launch_browser:

  whether the launcher opens the page in the default web browser when it
  starts; after a restart, it opens the page only when the address of
  the launcher changed; default is true

- rave:

  path of the `rave` command; the default is the environment variable
  `RAVE_CLI` when it is not empty, otherwise
  `/Applications/rave/current/bin/rave`, or on `Windows` `bin/rave.exe`
  in the folder of the 'RAVE' installer (by default `Programs/RAVE` in
  the account's local application data)

- python:

  path of the Python executable; the default `NULL` is the Python of the
  environment of rpymat

- home:

  folder where the launcher keeps its data; the default is the
  environment variable `RAVE_LAUNCHER2_HOME` when it is not empty,
  otherwise the `launcher2` folder in the 'RAVE' folder of the account's
  application support (on `Windows`, of its local application data)

- caddy:

  path of the `Caddy` program, which serves the launcher over `HTTPS`;
  the default `NULL` is `/Applications/rave/ExternBin/caddy/caddy` when
  it exists, otherwise the `caddy` on the search path; without one, and
  for now always on `Windows`, the launcher serves `HTTP` only

- restart:

  whether to run the launcher again inside this call when it exits with
  status 75 (Restart); when `FALSE`, return `75L` so a supervisor such
  as `RAVE.app` can restart and reload it; default is true

## Value

Invisible `0L` when the launcher stopped normally, invisible `75L` when
`restart` is `FALSE` and the launcher asked for a restart, or an error
when it could not start or ended with another exit status.

## Details

Right after its first poll, and then every 10 minutes, the launcher runs
`rave job sweep`. The sweep stops every 'RAVE' session of the account
that has run longer than `SessionMaxDays` days (2 by default; 0 turns
this off), sessions started in the terminal included, and deletes the
logs of jobs that ended more than `LogKeepDays` days ago (30 by default;
0 turns this off). So at the first start, such sessions are stopped
within seconds, before the launcher's settings page can change the
limit, and work not saved in them is lost. To keep them, write the line
`SessionMaxDays: 0` into the file `settings.dcf` in `home` before the
first start.

`HTTPS` is off by default (`HTTPS: no` in `settings.dcf`), because some
browsers with Secure DNS enabled block private-network DNS answers. When
turned on in Admin Tools (or with `HTTPS: auto` to request a certificate
automatically) with `Caddy` (see `caddy`), the launcher asks
`CertBroker` (<https://cert.dipterix.org> by default) for an `HTTPS`
certificate for its own name under `local.dipterix.org`. The private key
is made on this computer and never leaves it, while the name and this
computer's private network address become public in `DNS`, and the name
in Certificate Transparency logs. When active, `Caddy` serves both the
launcher and its 'RAVE' sessions over `HTTPS`.

## Examples

``` r
if (interactive()) {
  ravemanager::start_launcher2()
}
```
