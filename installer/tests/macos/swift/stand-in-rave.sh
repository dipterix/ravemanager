#!/bin/bash
# Stand-in for <build>/bin/rave, for launcher-driver.swift (the driver of
# installer/macos/app/Launcher.swift). test-build.R puts it at
# $HARNESS_DIR/root/r9.9/bin/rave. What `rave launcher` does comes from the
# file $HARNESS_DIR/mode; the launcher's page "answers" while the file
# $HARNESS_DIR/ready exists (the driver's page check is a file test: no
# network). Every other command is appended to $HARNESS_DIR/calls, as is the
# end of a launcher that an interrupt stopped.
logs="$HOME/Library/Logs/RAVE/Launcher"
calls="$HARNESS_DIR/calls"
mode=$(cat "$HARNESS_DIR/mode")
count_file="$HARNESS_DIR/count"
count=$(cat "$count_file" 2>/dev/null || echo 0)
count=$((count + 1))
echo "$count" > "$count_file"

# launcher.dcf naming this process on port $1, as start_launcher() writes it
record() {
  mkdir -p "$logs"
  printf 'Pid: %s\nPort: %s\nURL: http://127.0.0.1:%s/\nBuild: 2099.01.1\n' "$$" "$1" "$1" > "$logs/launcher.dcf"
}

if [ "$1" != launcher ]; then
  # `session stop --all` notes whether an install or update still runs, so
  # the driver can check the order of a shut down. The file
  # $HARNESS_DIR/stop-mode makes it fail (`fails`) or take 3 s (`hangs`)
  # without stopping anything.
  if [ "$1 $2 $3" = "session stop --all" ]; then
    if /usr/bin/pgrep -f 'rave-pkg-change:2099[.]01[.]1' >/dev/null 2>&1; then
      echo "session stop --all (a change runs)" >> "$calls"
    else
      echo "session stop --all" >> "$calls"
    fi
    case "$(cat "$HARNESS_DIR/stop-mode" 2>/dev/null)" in
      fails)
        echo "rave session stop: R failed" >&2
        exit 1
        ;;
      hangs)
        sleep 3
        exit 0
        ;;
    esac
    echo "No running sessions."
  else
    echo "$*" >> "$calls"
    echo "stand-in rave: $*"
  fi
  exit 0
fi

case "$mode" in
  owned)
    trap 'rm -f "$logs/launcher.dcf" "$HARNESS_DIR/ready"; echo "launcher interrupted" >> "$calls"; echo "interrupted"; exit 0' INT
    record 45678
    echo "URL: http://127.0.0.1:45678/"
    sleep 1
    touch "$HARNESS_DIR/ready"
    while :; do sleep 0.1; done
    ;;
  restart)
    trap 'rm -f "$logs/launcher.dcf" "$HARNESS_DIR/ready"; exit 0' INT
    record $((45680 + count))
    echo "URL: http://127.0.0.1:$((45680 + count))/"
    sleep 1
    touch "$HARNESS_DIR/ready"
    if [ "$count" -eq 1 ]; then
      sleep 2
      rm -f "$HARNESS_DIR/ready" "$logs/launcher.dcf"
      echo "The RAVE launcher stopped to load the new packages." >&2
      exit 75
    fi
    while :; do sleep 0.1; done
    ;;
  end3)
    record 45690
    echo "URL: http://127.0.0.1:45690/"
    touch "$HARNESS_DIR/ready"
    sleep 2
    echo "something broke" >&2
    exit 3
    ;;
  stubborn)
    trap '' INT
    record 45691
    echo "URL: http://127.0.0.1:45691/"
    touch "$HARNESS_DIR/ready"
    while :; do sleep 0.1; done
    ;;
  attached)
    # start_launcher() found a live launcher (launcher.dcf, which the driver
    # wrote): it prints its URL and ends with 0
    echo "URL: http://127.0.0.1:45692/"
    touch "$HARNESS_DIR/ready"
    exit 0
    ;;
  fail)
    echo "rave launcher: port 1 is in use by nobody (process 1)." >&2
    exit 1
    ;;
  nourl)
    exit 0
    ;;
  slow)
    trap 'echo "interrupted while starting"; exit 1' INT
    record 45693
    echo "URL: http://127.0.0.1:45693/"
    while :; do sleep 0.1; done
    ;;
  truncated)
    # launcher.log is rotated while the launcher starts, as R rotates it past
    # 10 MB: copied to launcher.log.1, then emptied in place. The URL line
    # comes after, and no launcher.dcf names this process.
    trap 'rm -f "$HARNESS_DIR/ready"; exit 0' INT
    sleep 0.5
    cp "$logs/launcher.log" "$logs/launcher.log.1"
    : > "$logs/launcher.log"
    echo "URL: http://127.0.0.1:45694/"
    touch "$HARNESS_DIR/ready"
    while :; do sleep 0.1; done
    ;;
  decoys)
    # Its URL comes 0.5 s after it starts: the driver writes another
    # writer's "URL: " line into launcher.log before that.
    trap 'rm -f "$logs/launcher.dcf" "$HARNESS_DIR/ready"; exit 0' INT
    sleep 0.5
    record 45695
    echo "URL: http://127.0.0.1:45695/"
    touch "$HARNESS_DIR/ready"
    while :; do sleep 0.1; done
    ;;
esac
