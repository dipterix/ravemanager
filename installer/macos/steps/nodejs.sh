#!/bin/bash

# Stage nodejs of the RAVE installer build (installer/macos/build.sh runs it).
#
# Downloads the official Node.js release for Apple silicon at the pinned
# version (NodeVersion in pins.dcf) from nodejs.org, checks its SHA-256
# against the pin (NodeSHA256), unpacks it, and checks that its bin/node
# reports the pin. Only then does it make roots/nodejs: the release's folder
# node-v<version>-darwin-arm64 as it is (bin/node, npm and npx with their
# links, lib/node_modules, include, share, LICENSE, ...). Records NodeVersion,
# NodeSHA256 (of the tarball) and NodeSigner (the first Authority of
# bin/node's signature, or "none") in $BUILD/state/nodejs.dcf. Whether that
# signature is kept is stage sign's call.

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
VERSION=$(pin NodeVersion)
PINNED_SHA=$(pin NodeSHA256)
version_pattern='^[0-9]+([.][0-9]+)+$'
[[ $VERSION =~ $version_pattern ]] || fail "No NodeVersion in $PINS (got: $VERSION)."
sha_pattern='^[0-9a-f]{64}$'
[[ $PINNED_SHA =~ $sha_pattern ]] || fail "No NodeSHA256 in $PINS (got: $PINNED_SHA)."
top="node-v$VERSION-darwin-arm64"
asset="$top.tar.gz"
url="https://nodejs.org/dist/v$VERSION/$asset"
tarball="$BUILD/downloads/$asset"
echo "Node.js $VERSION: $url"

rcall 'invisible(download_https(commandArgs(TRUE)[[1]], commandArgs(TRUE)[[2]]))' "$url" "$tarball" ||
  fail "Cannot download $url"
sha=$(/usr/bin/shasum -a 256 "$tarball" | /usr/bin/cut -c 1-64) || fail "Cannot hash $tarball"
[ "$sha" = "$PINNED_SHA" ] || fail "The SHA-256 of $asset is $sha, but the pin is $PINNED_SHA."

work="$BUILD/tmp/nodejs-unpack"
/bin/rm -rf -- "$work"
/bin/mkdir -p "$work" || fail "Cannot create $work"
/usr/bin/tar -xzf "$tarball" -C "$work" || fail "tar failed on $tarball"
entries=$(cd "$work" && /bin/ls -A)
[ "$entries" = "$top" ] && [ -d "$work/$top" ] || fail "Expected the one folder $top in $asset, found: $entries"

node="$work/$top/bin/node"
[ -f "$node" ] && [ -x "$node" ] || fail "$asset has no bin/node program."
reported=$("$node" --version 2>&1 </dev/null) || fail "bin/node --version failed: $reported"
[ "$reported" = "v$VERSION" ] || fail "bin/node reports $reported, but the pin is $VERSION."
echo "bin/node --version: $reported"

echo "== The signature of bin/node"
/usr/bin/codesign -dvv "$node" 2>&1 | /usr/bin/sed 's/^/  /'
signer=$(/usr/bin/codesign -dvv "$node" 2>&1 | /usr/bin/sed -n 's/^Authority=//p' | /usr/bin/head -n 1)
[ -n "$signer" ] || signer=none
echo "bin/node is signed by: $signer"

root="$BUILD/roots/nodejs"
/bin/rm -rf -- "$root"
/bin/mv "$work/$top" "$root" || fail "Cannot move $work/$top to $root"
rcall 'build_state_write(Sys.getenv("RAVE_BUILD_DIR"), "nodejs",
                         list(NodeVersion = commandArgs(TRUE)[[1]], NodeSHA256 = commandArgs(TRUE)[[2]],
                              NodeSigner = commandArgs(TRUE)[[3]]))' \
  "$VERSION" "$sha" "$signer" || fail "Cannot record the Node.js facts."
/bin/rm -rf -- "$work"
echo "roots/nodejs:"
/bin/ls -l "$root"
