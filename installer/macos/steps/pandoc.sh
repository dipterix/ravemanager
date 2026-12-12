#!/bin/bash

# Stage pandoc of the RAVE installer build (installer/macos/build.sh runs it).
#
# Downloads pandoc's arm64 macOS zip for the pinned version (PandocVersion in
# installer/macos/pins.dcf) from pandoc's GitHub releases, and makes
# roots/pandoc: the pandoc program as roots/pandoc/pandoc (mode 755), plus the
# zip's license files when it has any. Checks that `pandoc --version` reports
# the pin, and records PandocVersion and PandocSHA256 (of the zip) in
# $BUILD/state/pandoc.dcf.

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
PINS="$RAVE_BUILD_INSTALLER/pins.dcf"

VERSION=$(/usr/bin/sed -n 's/^PandocVersion:[[:space:]]*//p' "$PINS" | /usr/bin/head -n 1 | /usr/bin/tr -d '[:space:]')
version_pattern='^[0-9]+([.][0-9]+)+$'
[[ $VERSION =~ $version_pattern ]] || fail "No PandocVersion in $PINS (got: $VERSION)."
asset="pandoc-$VERSION-arm64-macOS.zip"
url="https://github.com/jgm/pandoc/releases/download/$VERSION/$asset"
zip="$BUILD/downloads/$asset"
echo "pandoc $VERSION: $url"

rcall 'invisible(download_https(commandArgs(TRUE)[[1]], commandArgs(TRUE)[[2]]))' "$url" "$zip" ||
  fail "Cannot download $url"
sha=$(/usr/bin/shasum -a 256 "$zip" | /usr/bin/cut -c 1-64) || fail "Cannot hash $zip"

work="$BUILD/tmp/pandoc-unzip"
/bin/rm -rf -- "$work"
/bin/mkdir -p "$work" || fail "Cannot create $work"
/usr/bin/unzip -q "$zip" -d "$work" || fail "unzip failed on $zip"
echo "== The zip's files"
(cd "$work" && /usr/bin/find . -print | LC_ALL=C /usr/bin/sort)

# The program: the one executable file named pandoc (bin/pandoc in pandoc's zip)
found=$(/usr/bin/find "$work" -type f -name pandoc -perm -u+x | LC_ALL=C /usr/bin/sort)
if [ "$(printf '%s\n' "$found" | /usr/bin/grep -c .)" -gt 1 ]; then
  found=$(printf '%s\n' "$found" | /usr/bin/grep '/bin/pandoc$')
fi
[ -n "$found" ] && [ "$(printf '%s\n' "$found" | /usr/bin/grep -c .)" -eq 1 ] ||
  fail "Expected one pandoc program in $zip, found: ${found:-none}"

root="$BUILD/roots/pandoc"
/bin/rm -rf -- "$root"
/bin/mkdir -p "$root" || fail "Cannot create $root"
/bin/cp "$found" "$root/pandoc" || fail "Cannot copy $found to $root/pandoc"
/bin/chmod 755 "$root/pandoc"

# License files, when the zip has any
licenses=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  /bin/cp "$file" "$root/" || fail "Cannot copy $file to $root"
  echo "License file: $(/usr/bin/basename "$file")"
  licenses=$((licenses + 1))
done <<EOF
$(/usr/bin/find "$work" -type f \( -iname 'COPYING*' -o -iname 'COPYRIGHT*' -o -iname 'LICENSE*' \) | LC_ALL=C /usr/bin/sort)
EOF
[ "$licenses" -gt 0 ] || echo "The zip has no license file (COPYING, COPYRIGHT or LICENSE)."

reported=$("$root/pandoc" --version) || fail "$root/pandoc --version failed."
reported=$(printf '%s\n' "$reported" | /usr/bin/sed -n 1p)
echo "pandoc --version: $reported"
got=$(printf '%s\n' "$reported" | /usr/bin/awk '{print $2}')
[ "$got" = "$VERSION" ] || fail "$root/pandoc reports version $got, but the pin is $VERSION."

rcall 'build_state_write(Sys.getenv("RAVE_BUILD_DIR"), "pandoc",
                         list(PandocVersion = commandArgs(TRUE)[[1]], PandocSHA256 = commandArgs(TRUE)[[2]]))' \
  "$VERSION" "$sha" || fail "Cannot record the pandoc facts."
/bin/rm -rf -- "$work"
echo "roots/pandoc:"
/bin/ls -l "$root"
