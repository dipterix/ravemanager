#!/bin/bash

# The helper of /Applications/RAVE.app for "Start RAVE without the launcher",
# the app's way out when the launcher cannot run: RAVE.app
# (installer/macos/app/RAVE.swift) runs it as
#   /bin/bash <RAVE.app>/Contents/Resources/rave-app.sh <command>
# with one of these commands:
#   open      starts this account's RAVE unless it runs already, on the first
#             free port from 8788; prints "running <url>" or "started <url>"
#   wait      prints "ready <url>" (exit 0) once RAVE answers HTTP; exits 2
#             while it is still starting; exits 1, with the end of its log on
#             stderr, when it stopped before it was ready
#   url       prints the URL of this account's RAVE while it runs (exit 0);
#             exits 1 when it does not run. It does not ask RAVE over HTTP:
#             a busy RAVE may take a while to answer.
#   warnings  prints the warnings of the last start, if there were any
#   stop      stops this account's RAVE: the R process, its descendants, and
#             the process groups that one of them leads (TERM, then KILL
#             after 10 s)
# installer/macos/README.md ("The app") describes it.
#
# Its files, one set per account, in ~/Library/Logs/RAVE: rave.log (the
# output of the last start; the one before is rave.log.1), rave.pid and
# rave.port (the running RAVE), and rave-warnings.txt (the pkg's `rave start`
# writes its warnings there, through RAVE_WARNING_FILE).
#
# For tests: RAVE_APP_RAVE replaces /Applications/rave/current/bin/rave, and
# RAVE_APP_PORT the first port tried.
#
# bash 3.2, the bash macOS ships.

set -u
unset CDPATH
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

RAVE="${RAVE_APP_RAVE:-/Applications/rave/current/bin/rave}"
FIRST_PORT="${RAVE_APP_PORT:-8788}"
PORTS_TRIED=100

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

[ -n "${HOME:-}" ] || fail "HOME is not set."
LOG_DIR="$HOME/Library/Logs/RAVE"
LOG="$LOG_DIR/rave.log"
PID_FILE="$LOG_DIR/rave.pid"
PORT_FILE="$LOG_DIR/rave.port"
WARNING_FILE="$LOG_DIR/rave-warnings.txt"

# The number on the first line of a file, or nothing
read_number() {
  local value
  [ -f "$1" ] || return 0
  value=$(head -n 1 "$1")
  case "$value" in
    '' | *[!0-9]*) return 0 ;;
  esac
  printf '%s\n' "$value"
}

# Whether the process runs RAVE: the pkg's rave script, or the R process it
# became (R's command line has the marker rave-pkg-start:<BuildId>). A process
# id reused by another program does not count.
is_rave() {
  local args
  kill -0 "$1" 2>/dev/null || return 1
  args=$(ps -ww -o args= -p "$1" 2>/dev/null) || return 1
  case "$args" in
    *rave-pkg-start:* | *"$RAVE"*) return 0 ;;
  esac
  return 1
}

# Whether something answers HTTP on the port (any status)
answers() {
  local code
  code=$(curl --noproxy '*' --silent --output /dev/null --write-out '%{http_code}' \
    --max-time 3 "http://127.0.0.1:$1/" 2>/dev/null)
  [ -n "$code" ] && [ "$code" != 000 ]
}

port_in_use() {
  nc -z -G 1 127.0.0.1 "$1" >/dev/null 2>&1
}

free_port() {
  local port=$FIRST_PORT last=$((FIRST_PORT + PORTS_TRIED - 1))
  while [ "$port" -le "$last" ]; do
    if ! port_in_use "$port"; then
      printf '%s\n' "$port"
      return 0
    fi
    port=$((port + 1))
  done
  return 1
}

# The URL of this account's running RAVE, or nothing (exit 1)
running_url() {
  local pid port
  pid=$(read_number "$PID_FILE")
  port=$(read_number "$PORT_FILE")
  [ -n "$pid" ] && [ -n "$port" ] && is_rave "$pid" || return 1
  printf 'http://127.0.0.1:%s/\n' "$port"
}

# A process's descendants, each on a line
descendants() {
  local kid
  for kid in $(pgrep -P "$1" 2>/dev/null); do
    printf '%s\n' "$kid"
    descendants "$kid"
  done
}

cmd_open() {
  local url port pid
  if url=$(running_url); then
    printf 'running %s\n' "$url"
    return 0
  fi
  [ -f "$RAVE" ] && [ -x "$RAVE" ] ||
    fail "RAVE is not installed: $RAVE is missing. Run the RAVE installer again."
  mkdir -p "$LOG_DIR" || fail "Cannot create $LOG_DIR."
  port=$(free_port) ||
    fail "Ports $FIRST_PORT to $((FIRST_PORT + PORTS_TRIED - 1)) are all in use. Quit some of the programs that use them, then open RAVE again."
  if [ -f "$LOG" ]; then
    mv -f "$LOG" "$LOG.1"
  fi
  : >"$WARNING_FILE"
  # Every output goes to the log: the app reads this script's output until
  # everything it started has closed it. With job control (set -m), RAVE
  # leads a process group of its own, as a session the launcher starts does,
  # so a stop (this script's, or `rave session stop`) takes what it leaves in
  # that group, such as a parallel worker whose parent has ended. A script
  # prints nothing for its jobs.
  set -m
  RAVE_WARNING_FILE="$WARNING_FILE" nohup "$RAVE" start --no-browser --port "$port" \
    >"$LOG" 2>&1 </dev/null &
  set +m
  pid=$!
  printf '%s\n' "$pid" >"$PID_FILE"
  printf '%s\n' "$port" >"$PORT_FILE"
  printf 'started http://127.0.0.1:%s/\n' "$port"
}

cmd_wait() {
  local pid port
  pid=$(read_number "$PID_FILE")
  port=$(read_number "$PORT_FILE")
  [ -n "$pid" ] && [ -n "$port" ] || fail "RAVE was not started."
  if is_rave "$pid"; then
    if answers "$port"; then
      printf 'ready http://127.0.0.1:%s/\n' "$port"
      exit 0
    fi
    exit 2
  fi
  rm -f "$PID_FILE" "$PORT_FILE"
  {
    printf 'RAVE stopped before it was ready. The end of its log:\n\n'
    tail -n 20 "$LOG" 2>/dev/null
    printf '\nThe whole log: %s\n' "$LOG"
  } >&2
  exit 1
}

cmd_url() {
  running_url || exit 1
}

cmd_warnings() {
  if [ -s "$WARNING_FILE" ]; then
    cat "$WARNING_FILE"
  fi
  return 0
}

# The process groups that the listed processes lead, as "-<pgid>" words: a
# callr job (processx calls setsid) leads one of its own, with whatever it
# left in it. Never this script's own group.
led_groups() {
  local p group own
  own=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')
  for p in "$@"; do
    group=$(ps -o pgid= -p "$p" 2>/dev/null | tr -d ' ')
    if [ -n "$group" ] && [ "$group" = "$p" ] && [ "$group" != "$own" ]; then
      printf '%s\n' "-$p"
    fi
  done
}

cmd_stop() {
  local pid pids groups alive p tries=0
  pid=$(read_number "$PID_FILE")
  if [ -n "$pid" ] && is_rave "$pid"; then
    pids="$pid $(descendants "$pid")"
    groups=$(led_groups $pids)
    kill -TERM $pids 2>/dev/null
    if [ -n "$groups" ]; then
      kill -TERM -- $groups 2>/dev/null
    fi
    alive=$pids
    while [ -n "$alive" ] && [ "$tries" -lt 50 ]; do
      sleep 0.2
      tries=$((tries + 1))
      alive=""
      for p in $pids; do
        if kill -0 "$p" 2>/dev/null; then
          alive="$alive $p"
        fi
      done
    done
    if [ -n "$alive" ]; then
      kill -KILL $alive 2>/dev/null
    fi
    # What is left of those groups (an orphan that ignored TERM)
    if [ -n "$groups" ]; then
      kill -KILL -- $groups 2>/dev/null
    fi
  fi
  rm -f "$PID_FILE" "$PORT_FILE"
}

case "${1:-}" in
  open) cmd_open ;;
  wait) cmd_wait ;;
  url) cmd_url ;;
  warnings) cmd_warnings ;;
  stop) cmd_stop ;;
  *) fail "Usage: rave-app.sh open | wait | url | warnings | stop" ;;
esac
