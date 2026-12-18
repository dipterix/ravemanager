#!/bin/bash

# Stage caddy of the RAVE installer build (installer/macos/build.sh runs it).
#
# Downloads the Caddy project's release for Apple silicon at the pinned
# version (CaddyVersion in pins.dcf) from github.com, checks its SHA-256
# against the pin (CaddySHA256), unpacks it, and checks that its caddy
# reports the pin. Only then does it make roots/caddy: the release's files
# as they are (caddy, LICENSE, README.md). Records CaddyVersion,
# CaddySHA256 (of the tarball) and CaddySigner (the first Authority of
# caddy's signature, or "none") in $BUILD/state/caddy.dcf. Stage sign signs
# caddy as it signs the other programs. Launcher 2 runs it to serve its
# pages over HTTPS (inst/launcher2/launcher/frontend.py).

set -u
set -o pipefail
unset CDPATH

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

# R code with the build helpers loaded; the arguments after the code are
# commandArgs(TRUE)
rcall() {
  local code=$1
  shift
  "$RAVE_BUILD_RSCRIPT" --vanilla -e 'source(Sys.getenv("RAVE_BUILD_HELPERS"))' -e "$code" "$@"
}

[ -n "${RAVE_BUILD_DIR:-}" ] || fail "Run this step through installer/macos/build.sh."
BUILD=$RAVE_BUILD_DIR
PINS=$RAVE_BUILD_PINS

pin() {
  /usr/bin/sed -n "s/^$1:[[:space:]]*//p" "$PINS" | /usr/bin/head -n 1 | /usr/bin/tr -d '[:space:]'
}
VERSION=$(pin CaddyVersion)
PINNED_SHA=$(pin CaddySHA256)
version_pattern='^[0-9]+([.][0-9]+)+$'
[[ $VERSION =~ $version_pattern ]] || fail "No CaddyVersion in $PINS (got: $VERSION)."
sha_pattern='^[0-9a-f]{64}$'
[[ $PINNED_SHA =~ $sha_pattern ]] || fail "No CaddySHA256 in $PINS (got: $PINNED_SHA)."
asset="caddy_${VERSION}_mac_arm64.tar.gz"
url="https://github.com/caddyserver/caddy/releases/download/v$VERSION/$asset"
tarball="$BUILD/downloads/$asset"
echo "Caddy $VERSION: $url"

rcall 'invisible(download_https(commandArgs(TRUE)[[1]], commandArgs(TRUE)[[2]]))' "$url" "$tarball" ||
  fail "Cannot download $url"
sha=$(/usr/bin/shasum -a 256 "$tarball" | /usr/bin/cut -c 1-64) || fail "Cannot hash $tarball"
[ "$sha" = "$PINNED_SHA" ] || fail "The SHA-256 of $asset is $sha, but the pin is $PINNED_SHA."

work="$BUILD/tmp/caddy-unpack"
/bin/rm -rf -- "$work"
/bin/mkdir -p "$work" || fail "Cannot create $work"
/usr/bin/tar -xzf "$tarball" -C "$work" || fail "tar failed on $tarball"

caddy="$work/caddy"
[ -f "$caddy" ] && [ -x "$caddy" ] || fail "$asset has no caddy program."
[ -f "$work/LICENSE" ] || fail "$asset has no LICENSE."
# `caddy version` prints "v<version> h1:<hash>"
reported=$("$caddy" version 2>&1 </dev/null) || fail "caddy version failed: $reported"
first=${reported%% *}
[ "$first" = "v$VERSION" ] || fail "caddy reports $reported, but the pin is $VERSION."
echo "caddy version: $reported"

echo "== The signature of caddy"
/usr/bin/codesign -dvv "$caddy" 2>&1 | /usr/bin/sed 's/^/  /'
signer=$(/usr/bin/codesign -dvv "$caddy" 2>&1 | /usr/bin/sed -n 's/^Authority=//p' | /usr/bin/head -n 1)
[ -n "$signer" ] || signer=none
echo "caddy is signed by: $signer"

root="$BUILD/roots/caddy"
/bin/rm -rf -- "$root"
/bin/mv "$work" "$root" || fail "Cannot move $work to $root"
rcall 'build_state_write(Sys.getenv("RAVE_BUILD_DIR"), "caddy",
                         list(CaddyVersion = commandArgs(TRUE)[[1]], CaddySHA256 = commandArgs(TRUE)[[2]],
                              CaddySigner = commandArgs(TRUE)[[3]]))' \
  "$VERSION" "$sha" "$signer" || fail "Cannot record the Caddy facts."
echo "roots/caddy:"
/bin/ls -l "$root"
