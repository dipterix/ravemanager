#!/bin/bash

# Functions for the CI jobs of the RAVE installer for macOS
# (.github/workflows/macos-installer.yaml; installer/macos/README.md, "CI").
# The scripts in this folder source this file. They run on GitHub's macOS
# runners, as the runner's account (an administrator with sudo and no
# password), and change the Mac: they install the pkg, add an account and
# change the firewall. ci_require_runner stops them anywhere else.
#
# Bash 3.2 (the bash macOS ships).

RAVE_LINK=/usr/local/bin/rave
RAVE_ROOT=/Applications/rave
CI_RSCRIPT=/Library/Frameworks/R.framework/Resources/bin/Rscript

ci_require_runner() {
  if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
    printf '%s\n' "This script installs the RAVE pkg, adds an account and changes the firewall; it runs only on GitHub's own runners." >&2
    exit 1
  fi
}

ci_step() {
  printf '\n== %s\n' "$*"
}

# The message goes to stderr as well: inside $(...) stdout is captured
ci_fail() {
  printf '::error::%s\n' "$*"
  printf 'Failed: %s\n' "$*" >&2
  exit 1
}

# ci_check <what> <command...>: the command must succeed
ci_check() {
  local what=$1
  shift
  if "$@"; then
    printf 'ok: %s\n' "$what"
  else
    ci_fail "$what"
  fi
}

# ci_expect_refusal <text> <command...>: the command must fail, and what it
# printed (stdout and stderr) must contain <text>
ci_expect_refusal() {
  local text=$1 out status
  shift
  if out=$("$@" 2>&1); then
    status=0
  else
    status=$?
  fi
  printf '%s\n' "$out"
  [ "$status" -ne 0 ] || ci_fail "Expected this to fail: $*"
  case $out in
    *"$text"*) printf 'ok: refused, with "%s"\n' "$text" ;;
    *) ci_fail "Expected \"$text\" from: $*" ;;
  esac
}

# ci_identity_name <kind> <text>: the first identity of that kind
# ("Developer ID Application" or "Developer ID Installer") in the text of
# `security find-identity -v`, by name ("" when there is none)
ci_identity_name() {
  printf '%s\n' "$2" |
    /usr/bin/sed -n -E "s/^[[:space:]]*[0-9]+[)] [0-9A-F]{40} \"($1: [^\"]+)\"\$/\\1/p" |
    /usr/bin/head -n 1
}

# ci_build_fact <field> [<BUILD file>]: a field of the installed build's BUILD
ci_build_fact() {
  /usr/bin/sed -n "s/^$1:[[:space:]]*//p" "${2:-$RAVE_ROOT/current/BUILD}" | /usr/bin/head -n 1
}

# ci_install <pkg> [<choice changes>]: what an administrator's silent install
# does (MDM, or Terminal), with the choices a choice changes file (ci_untick)
# changes, when one is given; the end of the install log when it fails
ci_install() {
  local status=0
  if [ -n "${2:-}" ]; then
    sudo /usr/sbin/installer -pkg "$1" -target / -applyChoiceChangesXML "$2" || status=$?
  else
    sudo /usr/sbin/installer -pkg "$1" -target / || status=$?
  fi
  if [ "$status" -ne 0 ]; then
    sudo /usr/bin/tail -n 80 /var/log/install.log || true
    ci_fail "installer -pkg $1 failed"
  fi
  printf 'ok: installed %s\n' "$1"
}

# ci_untick <file> <choice id>...: writes a choice changes file that unticks
# those choices (man installer, CHOICE CHANGES FILE: an array of dictionaries;
# attribute selected, setting 0)
ci_untick() {
  local file=$1 id
  shift
  {
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
      '<plist version="1.0">' '<array>'
    for id in "$@"; do
      printf '  <dict>\n'
      printf '    <key>choiceIdentifier</key>\n    <string>%s</string>\n' "$id"
      printf '    <key>choiceAttribute</key>\n    <string>selected</string>\n'
      printf '    <key>attributeSetting</key>\n    <integer>0</integer>\n'
      printf '  </dict>\n'
    done
    printf '%s\n' '</array>' '</plist>'
  } >"$file"
}

# ci_list <folder>: the names in a folder, hidden ones too, one per line,
# sorted bytewise; nothing for a folder that is not there
ci_list() {
  [ -e "$1" ] || return 0
  /bin/ls -A "$1" | LC_ALL=C /usr/bin/sort
}

# ci_bin_links "<names>": RAVE's bin folder holds exactly these entries, each
# a link that resolves
ci_bin_links() {
  local want found name
  # shellcheck disable=SC2086 # the names, one per word
  want=$(printf '%s\n' $1 | LC_ALL=C /usr/bin/sort | /usr/bin/tr '\n' ' ')
  found=$(ci_list "$RAVE_ROOT/bin" | /usr/bin/tr '\n' ' ')
  printf '%s/bin: %s\n' "$RAVE_ROOT" "$found"
  [ "$found" = "$want" ] || ci_fail "$RAVE_ROOT/bin should hold exactly: $want"
  for name in $1; do
    [ -L "$RAVE_ROOT/bin/$name" ] || ci_fail "$RAVE_ROOT/bin/$name is not a link"
    [ -e "$RAVE_ROOT/bin/$name" ] ||
      ci_fail "$RAVE_ROOT/bin/$name links to $(/usr/bin/readlink "$RAVE_ROOT/bin/$name"), which is not there"
  done
  printf 'ok: %s/bin holds the links %s\n' "$RAVE_ROOT" "$want"
}

# ci_only_added <folder> <before> "<must>" "<may>": what an install added to
# the folder (the names ci_list gives now, less <before>, what ci_list gave
# before the install) holds every name in <must>, and no name outside <must>
# and <may>
ci_only_added() {
  local added name
  added=$(LC_ALL=C /usr/bin/comm -13 <(printf '%s\n' "$2") <(ci_list "$1") | /usr/bin/tr '\n' ' ')
  printf 'Added to %s: %s\n' "$1" "$added"
  for name in $3; do
    case " $added " in
      *" $name "*) ;;
      *) ci_fail "The install did not add $name to $1" ;;
    esac
  done
  for name in $added; do
    case " $3 $4 " in
      *" $name "*) ;;
      *) ci_fail "The install added $name to $1, which is none of: $3 $4" ;;
    esac
  done
  printf 'ok: the install added %s to %s, and nothing else but %s\n' "$3" "$1" "$4"
}

# ci_tree_snapshot <folder>: one line per file and link under the folder (not
# folders): "<size> <modification time> <path>", sorted by path. conda's
# package cache (pkgs/) and Python's byte-code caches (__pycache__) are left
# out: conda and Python write them on their own.
ci_tree_snapshot() {
  /usr/bin/find "$1" \( -path "$1/pkgs" -o -name __pycache__ \) -prune -o ! -type d -print0 |
    /usr/bin/xargs -0 /usr/bin/stat -f '%z %m %N' | LC_ALL=C /usr/bin/sort -k 3
}

# ci_check_durations <log> <count> <seconds>: the lines "RAVE ...: took <n> s"
# that RAVE's install scripts print, as an install log holds them: <count> of
# them, each under <seconds> (Installer stops a script at its time limit, 10
# minutes unless the package sets another)
ci_check_durations() {
  local log=$1 count=$2 limit=$3 lines line n found=0
  lines=$(/usr/bin/grep -Eo 'RAVE [^:]*: took [0-9]+ s' "$log" || true)
  [ -z "$lines" ] || printf '%s\n' "$lines"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    found=$((found + 1))
    n=${line##*: took }
    n=${n% s}
    [ "$n" -lt "$limit" ] || ci_fail "An install script took $limit s or longer: $line"
  done <<EOF
$lines
EOF
  [ "$found" -eq "$count" ] || ci_fail "Expected $count durations of RAVE's install scripts in $log, found $found"
  printf 'ok: %s install scripts, each under %s s\n' "$count" "$limit"
}

# ci_start <port> <log> [<account>]: starts `rave start --no-browser --port
# <port>` in the background, as this account, or as <account> through a
# login shell, as that account itself would (sudo -u would set SUDO_USER,
# which rave refuses)
ci_start() {
  local port=$1 log=$2 account=${3:-}
  if [ -z "$account" ]; then
    nohup "$RAVE_LINK" start --no-browser --port "$port" >"$log" 2>&1 </dev/null &
  else
    sudo /usr/bin/su -l "$account" -c "nohup $RAVE_LINK start --no-browser --port $port >'$log' 2>&1 </dev/null &"
  fi
}

# ci_wait_http <port> <seconds> <log>: waits until http://127.0.0.1:<port>/
# answers HTTP 200; otherwise prints the start's log and fails
ci_wait_http() {
  local port=$1 seconds=$2 log=$3 waited=0 code=000
  while [ "$waited" -lt "$seconds" ]; do
    code=$(/usr/bin/curl --silent --output /dev/null --write-out '%{http_code}' --max-time 5 \
      "http://127.0.0.1:$port/" || true)
    if [ "$code" = 200 ]; then
      printf 'ok: HTTP 200 on port %s after %s s\n' "$port" "$waited"
      return 0
    fi
    sleep 3
    waited=$((waited + 3))
  done
  printf 'No HTTP 200 on port %s within %s s (last: %s). The start'"'"'s log:\n' "$port" "$seconds" "$code"
  /bin/cat "$log" 2>/dev/null || sudo /bin/cat "$log" || true
  ci_fail "rave start did not answer on port $port within $seconds s"
}

# ci_stop [<account>]: stops the RAVE that `rave start` started for that
# account (its R has rave-pkg-start:<build id> on its command line)
ci_stop() {
  local account=${1:-$(/usr/bin/id -un)}
  sudo /usr/bin/pkill -TERM -u "$account" -f 'rave-pkg-start:' || true
  sleep 5
  sudo /usr/bin/pkill -KILL -u "$account" -f 'rave-pkg-start:' || true
}

# ci_start_launcher <port> <log> [<account>]: starts `rave launcher
# --no-browser --port <port>` in the background, as this account, or as
# <account> through a login shell (see ci_start)
ci_start_launcher() {
  local port=$1 log=$2 account=${3:-}
  if [ -z "$account" ]; then
    nohup "$RAVE_LINK" launcher --no-browser --port "$port" >"$log" 2>&1 </dev/null &
  else
    sudo /usr/bin/su -l "$account" -c "nohup $RAVE_LINK launcher --no-browser --port $port >'$log' 2>&1 </dev/null &"
  fi
}

# ci_stop_launcher [<account>]: stops the launcher of that account (its R has
# rave-pkg-launcher:<build id> on its command line). The sessions the
# launcher started go on: they are not its children.
ci_stop_launcher() {
  local account=${1:-$(/usr/bin/id -un)}
  sudo /usr/bin/pkill -TERM -u "$account" -f 'rave-pkg-launcher:' || true
  sleep 5
  sudo /usr/bin/pkill -KILL -u "$account" -f 'rave-pkg-launcher:' || true
}

# ci_add_account <name>: adds a standard (not administrator) account and
# prints its uid
ci_add_account() {
  local name=$1
  sudo /usr/sbin/sysadminctl -addUser "$name" -fullName "RAVE test" \
    -password "$(/usr/bin/openssl rand -hex 16)" >/dev/null 2>&1 || ci_fail "sysadminctl cannot add the account $name"
  sudo /usr/sbin/createhomedir -c -u "$name" >/dev/null 2>&1 || true
  if /usr/sbin/dseditgroup -o checkmember -m "$name" admin >/dev/null 2>&1; then
    ci_fail "The new account $name is an administrator"
  fi
  /usr/bin/id -u "$name"
}

# ci_block_network <uid>...: from now on, processes of these accounts get no
# network: pf refuses their TCP and UDP to every interface but the loopback
# one (so RAVE still answers on 127.0.0.1). The Mac's own pf rules stay. The
# runner's account keeps its network, which the runner needs to report to
# GitHub.
ci_block_network() {
  local rules="${RUNNER_TEMP:-/tmp}/rave-offline.pf.conf" users
  users=$(printf '%s, ' "$@")
  users=${users%, }
  {
    /bin/cat /etc/pf.conf
    printf 'block return out quick on ! lo0 proto { tcp, udp } user { %s }\n' "$users"
  } >"$rules"
  sudo /sbin/pfctl -E >/dev/null 2>&1 || true
  sudo /sbin/pfctl -f "$rules" || ci_fail "pfctl cannot load $rules"
  sudo /sbin/pfctl -s rules
}

# ci_restore_network: the Mac's own pf rules only
ci_restore_network() {
  sudo /sbin/pfctl -f /etc/pf.conf >/dev/null 2>&1 || true
}

# ci_expect_offline <account>: that account reaches nothing on the internet
ci_expect_offline() {
  if sudo -u "$1" /usr/bin/curl --silent --output /dev/null --max-time 15 https://cloud.r-project.org/; then
    ci_fail "The account $1 still reaches cloud.r-project.org: the network block does not work"
  fi
  printf 'ok: %s is offline\n' "$1"
}
