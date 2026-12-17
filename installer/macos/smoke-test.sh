#!/bin/bash

# Build, test and start RAVE from a local build, one command at a time: run
# the commands one by one in a terminal (bash or zsh, from any folder), or the
# whole file with bash. Nothing here installs anything. build-local.sh does
# the same with options and checks.
#
# Comments stay on lines of their own: zsh (without interactivecomments)
# would pass a comment at the end of a command to the command.

# ---- Settings -------------------------------------------------------------

CHECKOUT="$HOME/Dropbox (Personal)/projects/ravemanager"
BUILD_ID=2026.12.0
BUILD_DIR="$HOME/Dropbox (Personal)/projects/ravemanager-builds/$BUILD_ID"
RSCRIPT=/Library/Frameworks/R.framework/Resources/bin/Rscript
DEAD=http://127.0.0.1:9
TMP_DIR="$(mktemp -d /tmp/rave-try.XXXXXX)"
cd "$CHECKOUT"

# ---- Build (online) -------------------------------------------------------

# Start from an empty build folder
rm -rf "$BUILD_DIR"

# The stages RAVE needs to start; stage check tests them and lays out
# $BUILD_DIR/smoke/rave like /Applications/rave. Reaches cloud.r-project.org,
# rave-ieeg.r-universe.dev, github.com and GitHub's download hosts.
bash installer/macos/build.sh --build-id "$BUILD_ID" --build-dir "$BUILD_DIR" \
  --stages r,library,assets,pandoc,python,nodejs,info,check,app,buildtools,sign,pkg --no-sign

bash installer/macos/build.sh --build-id "$BUILD_ID" --build-dir "$BUILD_DIR" \
  --stages library,assets,info,check --no-sign

# The other stages, for an unsigned pkg in $BUILD_DIR/out (stage buildtools
# also reaches mac.r-project.org); skip this to only start RAVE
bash installer/macos/build.sh --build-id "$BUILD_ID" --build-dir "$BUILD_DIR" \
  --stages app,buildtools,sign,pkg --no-sign

open "$BUILD_DIR/out"

# ---- Test (offline) -------------------------------------------------------

# The installer's tests as CI runs them: TEST_INSTALLATION, CI and
# GITHUB_ACTIONS unset, and every download sent to a dead proxy
for file in installer/macos/tests/test-*.R; do
  env -u TEST_INSTALLATION -u CI -u GITHUB_ACTIONS \
    http_proxy="$DEAD" https_proxy="$DEAD" all_proxy="$DEAD" \
    HTTP_PROXY="$DEAD" HTTPS_PROXY="$DEAD" ALL_PROXY="$DEAD" \
    "$RSCRIPT" -e 'testthat::test_file(commandArgs(TRUE)[[1]], stop_on_failure = TRUE)' "$file"
done

# ravemanager's own tests (the pkg ships this checkout's ravemanager)
env -u TEST_INSTALLATION -u CI -u GITHUB_ACTIONS \
  http_proxy="$DEAD" https_proxy="$DEAD" all_proxy="$DEAD" \
  HTTP_PROXY="$DEAD" HTTPS_PROXY="$DEAD" ALL_PROXY="$DEAD" \
  "$RSCRIPT" -e 'testthat::test_local(stop_on_failure = TRUE)'

# The pkg the second build command made, and its R minor
PKG="$BUILD_DIR/$(sed -n 's/^Pkg:[[:space:]]*//p' "$BUILD_DIR/state/pkg.dcf")"
MINOR="$(sed -n 's/^RMinor:[[:space:]]*//p' "$BUILD_DIR/state/r.dcf")"

# Its size: under 2 GiB (2147483648 bytes), the largest file a GitHub release takes
stat -f '%z bytes' "$PKG"

# Its components: rave-shared-data, rave-pandoc, rave-r<x.y>, rave-app and
# rave-buildtools, then CRAN's (R-fw and the others) and gfortran's
xar -tf "$PKG" | grep -E '^[^/]+[.]pkg$'

# The install scripts: rave-r<x.y>.pkg carries preinstall and postinstall,
# and rave-app.pkg carries preinstall, each also named in its PackageInfo
mkdir -p "$TMP_DIR/pkg"
xar -xf "$PKG" -C "$TMP_DIR/pkg" "rave-r$MINOR.pkg/Scripts" "rave-r$MINOR.pkg/PackageInfo" rave-app.pkg/Scripts rave-app.pkg/PackageInfo
gzip -dc "$TMP_DIR/pkg/rave-r$MINOR.pkg/Scripts" | cpio -it
gzip -dc "$TMP_DIR/pkg/rave-app.pkg/Scripts" | cpio -it
grep -E '<(pre|post)install ' "$TMP_DIR/pkg/rave-r$MINOR.pkg/PackageInfo" "$TMP_DIR/pkg/rave-app.pkg/PackageInfo"

# Its signature: "no signature" when unsigned
pkgutil --check-signature "$PKG"

# ---- Launch (offline) -----------------------------------------------------

# Port 8788 must be free: no output means it is
lsof -nP -iTCP:8788 -sTCP:LISTEN

# RAVE from the smoke root, with a clean environment, the smoke HOME and a
# dead proxy; it opens in the browser, and Ctrl-C stops it. TMPDIR is in
# /tmp: R refuses a temporary folder whose path has a space, as the build
# folder's path has.
mkdir -p "$BUILD_DIR/smoke/home dir"
env -i HOME="$BUILD_DIR/smoke/home dir" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$TMP_DIR" \
  LANG=en_US.UTF-8 USER="$USER" LOGNAME="$USER" \
  http_proxy="$DEAD" https_proxy="$DEAD" all_proxy="$DEAD" \
  HTTP_PROXY="$DEAD" HTTPS_PROXY="$DEAD" ALL_PROXY="$DEAD" \
  "$BUILD_DIR/smoke/rave/current/bin/rave" start --new-session

# ---- Clean up -------------------------------------------------------------

rm -rf "$TMP_DIR"
