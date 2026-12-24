#!/bin/bash
# A stand-in for the pkg's `rave` command (bash 3.2 safe).
# Writes its arguments to $FAKE_RAVE_TRACE and answers from $FAKE_RAVE_DIR.
# The file of an --input=<file> (`rave comment edit|reply|report`) is copied
# to $FAKE_RAVE_DIR/<key>.input, as the caller may delete it afterwards.
set -u

key=""
second=""
count=0
for arg in "$@"; do
  case "$arg" in
    --profile=*) ;;
    *)
      count=$((count + 1))
      if [ "$count" -eq 1 ]; then
        key="$arg"
      elif [ "$count" -eq 2 ]; then
        second="$arg"
      fi
      ;;
  esac
done
case "$key" in
  job|profile|session|package|template|subject|snippets|module|comment)
    if [ -n "$second" ]; then
      key="$key-$second"
    fi
    ;;
esac
# `rave package list --python`: package-list-python
if [ "$key" = "package-list" ]; then
  for arg in "$@"; do
    if [ "$arg" = "--python" ]; then
      key="$key-python"
    fi
  done
fi

if [ -n "${FAKE_RAVE_TRACE:-}" ]; then
  {
    for arg in "$@"; do
      printf '%s\n' "$arg"
    done
    printf '%s\n' '#end'
  } >> "$FAKE_RAVE_TRACE"
fi

dir="${FAKE_RAVE_DIR:-}"
if [ -n "$dir" ]; then
  for arg in "$@"; do
    case "$arg" in
      --input=*)
        if [ -f "${arg#--input=}" ]; then
          cp "${arg#--input=}" "$dir/$key.input"
        fi
        ;;
    esac
  done
fi
if [ -n "$dir" ] && [ -f "$dir/$key.err" ]; then
  cat "$dir/$key.err" >&2
fi
if [ -n "$dir" ] && [ -f "$dir/$key.out" ]; then
  cat "$dir/$key.out"
fi
status=0
if [ -n "$dir" ] && [ -f "$dir/$key.status" ]; then
  status="$(tr -d ' \n' < "$dir/$key.status")"
fi
exit "${status:-0}"
