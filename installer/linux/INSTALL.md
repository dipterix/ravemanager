# Installing RAVE on Ubuntu

This page explains how to install RAVE on Ubuntu 24.04 LTS with the RAVE `.deb` file, how
to start the RAVE launcher in the background, and how to update and remove RAVE.

RAVE on Ubuntu has no app window. Each account runs its own RAVE launcher as a background
service, and you open the launcher in a web browser.

## What you need

- Ubuntu 24.04 LTS on a 64-bit Intel or AMD processor (`amd64`). Other Ubuntu releases
  and ARM processors need their own `.deb`, which is not available yet.
- An administrator account (an account in the group `sudo`) for the installation. On a
  personal computer, the account that was created when Ubuntu was installed is an
  administrator.
- An internet connection for the installation and for updates.

## 1. Add CRAN's R repository (once per computer)

RAVE uses the R that CRAN publishes for Ubuntu. Ubuntu cannot find that R until an
administrator adds CRAN's repository. Open a terminal and run these commands:

```
sudo apt update
sudo apt install --no-install-recommends ca-certificates curl
sudo install -d -m 755 /etc/apt/keyrings
sudo curl -fsSL https://cloud.r-project.org/bin/linux/ubuntu/marutter_pubkey.asc -o /etc/apt/keyrings/cran.asc
```

The last command downloads CRAN's signing key. To check it, run
`gpg --show-keys /etc/apt/keyrings/cran.asc`; the key's fingerprint must be
`E298A3A825C0D65DFD57CBB651716619E084DAB9`.

Then tell Ubuntu where the repository is, and read its package list:

```
sudo tee /etc/apt/sources.list.d/cran.sources > /dev/null <<'EOF'
Types: deb
URIs: https://cloud.r-project.org/bin/linux/ubuntu
Suites: noble-cran40/
Signed-By: /etc/apt/keyrings/cran.asc
EOF
sudo apt update
```

CRAN's key expires on 2027-09-30. After CRAN publishes a renewed key, download it again
with the same `curl` command.

## 2. Download RAVE

Open RAVE's release page, <https://github.com/dipterix/ravemanager/releases>, and find the
newest release named `RAVE installer <BuildId> for Ubuntu 24.04 (R 4.6, amd64)`. Its
`<BuildId>` is the version of RAVE's installer, such as `2026.12.0`. Download its file
`RAVE-<BuildId>-R4.6-ubuntu24.04-amd64.deb` (about 0.7 GB; the release page shows its exact
size). `R4.6` in the name says which version of R the file was built for.

To check that the download is complete, also download the file
`RAVE-<BuildId>-R4.6-ubuntu24.04-amd64.deb.sha256` of the same release into the same folder,
and run there:

```
sha256sum -c RAVE-<BuildId>-R4.6-ubuntu24.04-amd64.deb.sha256
```

It prints the name of the `.deb` file followed by `OK`.

## 3. Install RAVE

In a terminal, in the folder that holds the file (usually `~/Downloads`):

```
sudo apt install ./RAVE-<BuildId>-R4.6-ubuntu24.04-amd64.deb
```

The `./` is needed: without it, apt looks for a package named like the file in Ubuntu's
lists. apt installs CRAN's R and everything else that RAVE needs, then RAVE itself in
`/opt/rave`, with the command `rave` in `/usr/bin`. If something fails, apt prints the
reason; the messages of RAVE start with `RAVE:`. apt may also print the note below, because
apt's download account `_apt` cannot read your home folder. This note does no harm:

```
N: Download is performed unsandboxed as root as file '/home/<you>/Downloads/<file>.deb' couldn't be accessed by user '_apt'. - pkgAcquire::Run (13: Permission denied)
```

RAVE uses Ubuntu's packages pandoc and nodejs, which come from Ubuntu's "universe" section.
Standard installations of Ubuntu turn that section on. If apt says that pandoc is not
installable, turn the section on (`add-apt-repository` comes with the package
software-properties-common), then run the installation again:

```
sudo apt install software-properties-common
sudo add-apt-repository universe
```

Instead of the terminal, you can also double-click the file in Files. On Ubuntu 24.04 it
opens in App Center, which warns that the package is "Potentially unsafe" and asks for
your password. If App Center only says "Something went wrong", install with the terminal
command above, which shows the reason.

The installation does not start anything. Each account that wants to use RAVE turns its
launcher on in the next step.

## 4. Turn on your RAVE launcher

Every account runs its own launcher, as a background service of that account (a systemd
user service). It never runs as root. To turn it on for your account:

```
rave service enable
```

The command starts the launcher and prints its address, for example
`http://127.0.0.1:41873/`. The launcher then starts again whenever the computer starts,
even before anyone logs in, until you turn it off.

- `rave service enable --port 41873` uses that port. Without `--port`, the launcher
  chooses a free port the first time and keeps it.
- `rave service enable --host 0.0.0.0` lets other computers reach the launcher (see
  "Use RAVE from another computer").
- On a minimal Ubuntu installation (often on servers), the command may say that an
  administrator must run `sudo loginctl enable-linger <account>` first. This setting lets
  the account's services run while nobody of the account is logged in. Ask an
  administrator to run it, then run `rave service enable` again.

Other commands:

| Command | What it does |
|---|---|
| `rave service status` | Whether the launcher runs, its address, and why it failed, if it did |
| `rave service restart` | Restarts the launcher; open RAVE sessions keep running |
| `rave service disable` | Stops the launcher and keeps it off; open RAVE sessions keep running |
| `rave service log` | The launcher's messages |

`rave service` refuses to run as root or with `sudo`: run it as the account that uses
RAVE.

### An administrator turns the launcher on for another account

An administrator can turn the launcher on for an account, for example `alice`, without
logging in as that account:

```
sudo loginctl enable-linger alice
sudo systemctl --user -M alice@ enable --now rave-launcher.service
```

Alice then finds the address with `rave service status`.

## 5. Open RAVE in a web browser

Open the address that `rave service enable` printed, for example
`http://127.0.0.1:41873/`, in a web browser on the same computer. A browser on the same
computer is signed in as the account that runs the launcher, its owner. From the launcher
you start RAVE sessions, each of which opens at an address of its own.

- A session keeps running when the launcher restarts or is turned off. It ends when the
  computer shuts down, and the launcher stops sessions that are older than 2 days (the
  setting `SessionMaxDays` in Admin Tools).
- Each person may have 4 sessions at a time (the setting `SessionLimit` in Admin Tools,
  0 for no limit). When someone starts one more, the launcher stops that person's session
  with the earliest launch time (the setting `SessionLimitAction`; the other choice,
  `refuse`, refuses the new session instead).

## Use RAVE from another computer

On a server without a screen, people reach the launcher from their own computers:

1. Make the launcher listen on every network address, with
   `rave service enable --host 0.0.0.0` (or the field Host in Admin Tools, Launcher
   settings). A change of that field takes effect after a restart: click Restart on that
   page, or run `rave service restart`.
2. The first time, the owner opens the launcher on the server itself, or through an SSH
   tunnel from a laptop, which counts as the same computer:

   ```
   ssh -L 8080:127.0.0.1:41873 <account>@<server>
   ```

   and then opens `http://127.0.0.1:8080/` on the laptop. In Admin Tools, the owner adds a
   launcher account for each person who should use RAVE.
3. Those people open `http://<server>:41873/` and sign in with their launcher account. A
   session they start opens at `http://<server>:<session port>/`, so a firewall on the
   server must allow the launcher's port and the sessions' ports. Ubuntu's firewall
   (`ufw`) is off unless an administrator turned it on.

If people reach the server by a name other than its host name, its full name or its
addresses, for example a second DNS name, add that name to the field AllowedHosts in Admin
Tools, Launcher settings, and restart the launcher; otherwise the launcher answers that name
with "Bad Request (400)".

The connection is plain HTTP; it is not encrypted.

## Update RAVE

- `rave update` updates RAVE's R packages, pipelines and snippets. It changes RAVE for
  every account, so it needs an administrator account (in the group `sudo`), and it
  refuses to run with `sudo`. While a RAVE session of any account runs, it stops and names
  the sessions' process ids: add `--stop-running` to stop them first (sessions of other
  accounts must be stopped in those accounts), or `--ignore-running` to update anyway (open
  sessions keep the old packages until they restart).
- `rave install r-<name>` adds an R package, and `rave install pip-<name>` a Python
  package, to RAVE. RAVE's Python on Ubuntu has no conda, so `py-<name>` (conda) is not
  available.
- Some R packages need Ubuntu packages, for example libraries for compiling.
  `rave install r-<name>` lists the Ubuntu packages that are missing before it installs
  anything. `rave update` first installs a newer ravemanager (the R package that runs the
  update) when there is one; then, before it installs RAVE's other R packages, it lists the
  missing Ubuntu packages. In a terminal, both commands ask:

  ```
  Install them now with sudo (asks for your password), show the command, or continue? [I/s/c]
  ```

  `I` (or Enter) installs them with `sudo apt-get install`; `s` prints the command and
  stops, so that an administrator can run it before you run the RAVE command again; `c`
  continues without them. Most of them are needed only when a package must be compiled,
  so RAVE usually works without them. When the command runs in the launcher (Configure
  page), it only writes the list and the command into its log.
- A new RAVE release: install its `.deb` as in step 3. The installation stops the
  launchers of all accounts and starts them again afterwards. Before that, an administrator
  has every account close its RAVE sessions and jobs: each account stops its own in the
  launcher, or with `rave session stop --all` and `rave job stop --all`. The installation
  does not check for them, and a session that runs through it can fail, for example with
  "lazy-load database is corrupt", until it starts again. A running install or update (a job
  that changes packages) stops only with `rave job stop --all --force`, which can leave
  RAVE's packages half-changed, so waiting until it ends is safer.
- The installation puts back the `.deb`'s version of each R package, pipeline, snippet and
  template brain file that `rave update` changed; what `rave update` added stays. Because
  a new `.deb` holds a newer RAVE, this normally brings back nothing older. An older `.deb`
  brings back its older packages.

## When CRAN moves to a new R version

Each RAVE `.deb` is built for one minor version of R, such as 4.6. When CRAN publishes the
next minor version (for example 4.7), `sudo apt upgrade` installs it for the whole
computer. RAVE then stops with a message such as:

```
RAVE build 2026.12.0 needs R 4.6, but this computer has R 4.7. Install the RAVE .deb built for R 4.7.
```

until you install the RAVE `.deb` built for the new R. A launcher that runs at that moment
shows "rave status failed" in its status bar and does not start again after its next
restart.

If you want to keep R 4.6 until the new RAVE `.deb` is available, an administrator can
hold R at its version:

```
sudo apt-mark hold r-base-core
```

This holds R for every user of the computer. Undo it with
`sudo apt-mark unhold r-base-core`.

## Remove RAVE

- `sudo apt remove rave` removes RAVE's programs, with the pipelines, snippets and template
  brain that came with the `.deb`, and turns off the launcher service of every account. As
  before an update, have every account close its RAVE sessions and jobs first; the removal
  does not check for them. On a computer whose accounts come from a directory service (LDAP
  or SSSD), each of those accounts that turned its launcher on runs `rave service disable`
  before the removal: the removal finds only the accounts whose background services run and
  those that `getent passwd` lists, and a directory service often does not list its
  accounts.
- `sudo apt purge rave` also removes what RAVE added in `/opt/rave`, such as the packages
  that `rave install` and `rave update` added and the profiles in `/opt/rave/profiles`,
  except the shared data folders `/opt/rave/data` and `/opt/rave/UserPreferences`. It says
  where they are, so that you can delete them yourself:

  ```
  RAVE: kept /opt/rave/data and /opt/rave/UserPreferences, the subjects and shared settings of RAVE. When nobody needs them any more: sudo rm -rf /opt/rave
  ```

  Folders and files in `/opt/rave` that RAVE did not add, for example a folder that an
  administrator made there, stay too. apt shows a line for each of them,
  `RAVE: kept /opt/rave/<name>, which RAVE did not add`, and the message above then ends
  with `sudo rm -rf /opt/rave/data /opt/rave/UserPreferences` instead.
- R and CRAN's repository stay. Each account's own RAVE files stay in its home folder, in
  `~/.local/share/RAVE` and `~/.local/state/RAVE`.
- The lingering setting of step 4 stays on. To turn it off for an account:
  `sudo loginctl disable-linger <account>`.

## Keep the computer awake

Long commands, such as `rave update`, may take a while. To keep the computer from
sleeping while such a command runs, start it with `RAVE_KEEP_AWAKE=1`, for example
`RAVE_KEEP_AWAKE=1 rave update`. This works for commands typed in a desktop session or an
SSH login. Ubuntu refuses it for the launcher service; the command then says so and runs
without it.

## When something goes wrong

- The installation: `/var/log/rave-install.log` holds the messages of the installation
  and removal steps, also when App Center showed only "Something went wrong".
- `/var/log/rave-install.log` says `could not reach the user manager of <account>`: that
  step could not reach the background services of that account, so it did not stop that
  account's launcher, if one was running. This can happen when the account's service
  manager started before the Ubuntu package `dbus-user-session` was installed, which the
  first RAVE installation brings. The words after `rave` on the line name the step:
  - `preinst install` on a computer where RAVE was never installed: nothing to do, because
    no launcher of RAVE can run there. After an earlier removal, the launcher of the
    removed version can still run, when that removal could not stop it either (see
    `prerm remove` below). If it runs, the account stops it with
    `systemctl --user stop rave-launcher.service`, then runs `rave service enable` if it
    wants the launcher again; the removal turned the service off.
  - `preinst upgrade`: if that account's launcher runs, the account runs
    `rave service restart` after the upgrade, so that its launcher runs the new version.
  - `prerm remove`: if that account's launcher still runs, the account stops it with
    `systemctl --user stop rave-launcher.service`.
- `rave update` or `rave install` says that pgrep did not work: install the Ubuntu package
  that has pgrep with `sudo apt install procps`.
- The launcher: `rave service status` says whether the launcher runs and, when it failed,
  shows its last messages, for example the R version message above. `rave service log`
  shows all of them.
- A launcher in the state "failed" starts again with `rave service restart`.
