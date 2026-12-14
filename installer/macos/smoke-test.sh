#!/bin/bash

BUILD_DIR="$HOME/Dropbox (Personal)/projects/ravemanager-builds/2026.12.0"
TMP_DIR="$(mktemp -d /tmp/rave-try.XXXXXX)"

rm -rf "$BUILD_DIR" && bash installer/macos/build.sh --build-id 2026.12.0 \
  --build-dir "$BUILD_DIR" \
  --stages r,library,assets,pandoc,info,check

env -i HOME="$BUILD_DIR/smoke/home dir" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$TMP_DIR" \
  LANG=en_US.UTF-8 USER="$USER" LOGNAME="$USER" \
  http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 \
  HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 \
  ALL_PROXY=http://127.0.0.1:9 all_proxy=http://127.0.0.1:9 \
  "$BUILD_DIR/smoke/rave/r4.6/bin/rave" start --new-session

rm -rf "$TMP_DIR"