# NOTE: OS-specific
# Every function in this file serves the maintainer scripts of the RAVE .deb.
#
# The code that the maintainer scripts in this folder (preinst, prerm,
# postinst and postrm) share. installer/linux/steps/deb.py puts this file in
# place of the line "# @COMMON@" of each script, so that each script in the
# .deb stands alone. dpkg runs the scripts as root with /bin/sh (dash on
# Ubuntu): POSIX shell, plus `local`, which dash has. The scripts never ask
# questions; they append what they do to $LOG, which INSTALL.md names. Each
# script sets SCRIPT (its own name) and ACTION (its first argument) before
# this code.

LOG=/var/log/rave-install.log
ROOT=/opt/rave
UNIT=rave-launcher.service
# The accounts whose launcher service the preinst stopped, one per line: the
# postinst starts them again (and so does the old postinst when dpkg gives up)
REMEMBERED=/run/rave-launchers
# A session or job of RAVE has this at the start of a variable of the
# environment it started with (/proc/<pid>/environ). This is the one place
# that defines it: installer/linux/install_test.py reads it from the
# installed preinst.
SESSION_MARKER='RAVE_LIB_PATH=/opt/rave/'
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

# Appends a line to $LOG: the time, the script, its action and the words
log() {
  printf '%s rave %s %s: %s\n' "$(date '+%F %T')" "$SCRIPT" "$ACTION" "$*" >> "$LOG"
}

# Prints the words for the administrator (apt shows them) and logs them
say() {
  printf 'RAVE: %s\n' "$*"
  log "$*"
}

# Prints the words on stderr with where the details are, logs them, and ends
# the script with status 1
fail() {
  printf 'RAVE: %s Details: %s\n' "$*" "$LOG" >&2
  log "failed: $*"
  exit 1
}

# The accounts that have a running systemd user manager: one for each
# /run/user/<uid>
running_accounts() {
  local dir
  for dir in /run/user/[0-9]*; do
    [ -d "$dir" ] || continue
    getent passwd "${dir##*/}" | cut -d: -f1
  done
}

# systemctl for the user manager of an account: user_systemctl <account> <words>
user_systemctl() {
  local account="$1"
  shift
  systemctl --user -M "$account@" "$@"
}

# The sessions and jobs of RAVE that run, as "<pid> (<account>), ...", or
# nothing: the processes with $SESSION_MARKER at the start of a variable of
# their environment. A process that ends while the loop runs has no environ
# file any more: the group's 2>/dev/null also takes the shell's own message
# about the failed < (dash prints it before the command's 2>/dev/null applies).
rave_processes() {
  local found="" proc
  for proc in /proc/[0-9]*; do
    if { tr '\0' '\n' < "$proc/environ"; } 2>/dev/null | grep -q "^$SESSION_MARKER"; then
      found="${found:+$found, }${proc#/proc/} ($(stat -c %U "$proc" 2>/dev/null))"
    fi
  done
  printf '%s' "$found"
}

# NOTE: OS-specific
# Stops the launcher service of every account whose user manager runs it, and
# adds each such account to $REMEMBERED. Accounts already there (from an
# installation that did not get as far as its postinst) stay. An account
# whose user manager root cannot reach is logged and skipped: is-active then
# prints no state (systemctl says on stderr "Failed to retrieve unit state:
# Transport endpoint is not connected" when that manager has no user bus, for
# example because it started before dbus-user-session was installed).
stop_launchers() {
  local account state
  touch "$REMEMBERED"
  for account in $(running_accounts); do
    state=$(user_systemctl "$account" is-active "$UNIT" 2>/dev/null)
    case "$state" in
      active | activating | reloading) ;;
      "")
        log "could not reach the user manager of $account"
        continue
        ;;
      *) continue ;;
    esac
    if user_systemctl "$account" stop "$UNIT" > /dev/null 2>&1; then
      printf '%s\n' "$account" >> "$REMEMBERED"
      log "stopped the launcher of $account"
    else
      log "could not stop the launcher of $account"
    fi
  done
}

# Starts again the launcher service of each account in $REMEMBERED, then
# removes that file
start_remembered() {
  local account
  [ -f "$REMEMBERED" ] || return 0
  for account in $(sort -u "$REMEMBERED"); do
    if user_systemctl "$account" start "$UNIT" > /dev/null 2>&1; then
      log "started the launcher of $account again"
    else
      say "could not start the launcher of $account again; $account can run: rave service restart"
    fi
  done
  rm -f "$REMEMBERED"
}

# Ends the script with status 1 while a session or job of RAVE runs: logs and
# prints their process ids, after it has started again the launchers that
# this script stopped
refuse_while_running() {
  local running
  running=$(rave_processes)
  [ -n "$running" ] || return 0
  log "refused: sessions or jobs of RAVE run (process ids: $running)"
  start_remembered
  printf 'RAVE: sessions or jobs of RAVE are running (process ids: %s). Stop them, then try again. Details: %s\n' \
    "$running" "$LOG" >&2
  exit 1
}
