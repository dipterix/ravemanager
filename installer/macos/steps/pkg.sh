#!/bin/bash

# Stage pkg of the RAVE installer build (installer/macos/build.sh runs it).
#
# Builds $BUILD/out/RAVE-<build id>-R<x.y>-arm64.pkg, one product archive of:
#   - RAVE's eight components, each made here from its root:
#       rave-shared-data.pkg  roots/shared        -> /Applications/rave/UserPreferences/shared/data
#       rave-pandoc.pkg       roots/pandoc        -> /Applications/rave/ExternBin/pandoc
#       rave-python.pkg       roots/conda         -> /Applications/rave/ExternBin/conda (scripts/externbin)
#       rave-nodejs.pkg       roots/nodejs        -> /Applications/rave/ExternBin/nodejs (scripts/externbin)
#       rave-caddy.pkg        roots/caddy         -> /Applications/rave/ExternBin/caddy (scripts/externbin)
#       rave-r<x.y>.pkg       roots/build         -> /Applications/rave/r<x.y> (scripts/build)
#       rave-app.pkg          roots/app/RAVE.app  -> /Applications/RAVE.app (scripts/app)
#       rave-buildtools.pkg   roots/buildtools    -> /opt/R/arm64 (existing folders keep
#                                                    their owner and mode)
#   - CRAN's R pkg's components, wrapped again unchanged (pkgutil --expand,
#     then --flatten: their Bom, PackageInfo and Payload stay byte for byte)
#   - gfortran's components the same way, when stage buildtools kept it
# with the Distribution and the screens that write_pkg_documents() fills from
# Distribution.xml.in and resources/. It is signed with RAVE_SIGN_INSTALLER
# (a Developer ID Installer identity, in the keychain RAVE_SIGN_KEYCHAIN)
# unless the build runs with --no-sign, and only when stage sign signed the
# roots and stage check passed after it (pkg_signing_problem()). It must stay
# under 2 GiB (the largest file a GitHub release takes). When it signs,
# productbuild runs with the HOME of the account that runs build.sh
# (RAVE_BUILD_USER_HOME), where Apple's tools find its keychains, and is
# tried up to 3 times, RAVE_BUILD_RETRY_WAIT seconds (default 30) times the
# tries so far apart: it asks Apple's timestamp service, which can fail for
# a moment. For tests, RAVE_BUILD_PRODUCTBUILD replaces productbuild.
# Records Pkg, PkgSHA256, PkgBytes and PkgSigned in $BUILD/state/pkg.dcf.
#
# RAVE's components are made by hand, not with pkgbuild: pkgbuild stores
# every extended attribute of a root as an AppleDouble ._ entry in the
# payload, and every file made on this Mac has com.apple.provenance (a build
# folder in Dropbox adds Dropbox's). Here the Bom (mkbom) records every entry
# as owned by root:admin (0/80), the Payload is a gzip'd odc cpio archive
# written with COPYFILE_DISABLE=1 (no ._ entries) and the same owner, and
# .DS_Store files are left out of both. PackageInfo follows CRAN's
# components; an empty <relocate/> keeps RAVE.app where it is installed.
# Everything is assembled in this stage's temporary folder, outside the build
# folder; only the finished product moves to $BUILD/out. It downloads nothing.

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
INSTALLER=$RAVE_BUILD_INSTALLER
# The front in Python that bin/rave runs
CLI="$RAVE_BUILD_CHECKOUT/installer/cli"
ID=$RAVE_BUILD_ID
MINOR=$RAVE_BUILD_R_MINOR
ROOTS="$BUILD/roots"
PRODUCTBUILD=${RAVE_BUILD_PRODUCTBUILD:-/usr/bin/productbuild}

# A fact an earlier stage recorded in $BUILD/state ("" when none did)
fact() {
  /usr/bin/sed -n "s/^$1:[[:space:]]*//p" "$BUILD"/state/*.dcf 2>/dev/null | /usr/bin/head -n 1
}

# Waits before try <n> of a call to Apple's services: RAVE_BUILD_RETRY_WAIT
# seconds (default 30) times the tries so far
retry_pause() {
  local wait=${RAVE_BUILD_RETRY_WAIT:-30}
  case $wait in
    '' | *[!0-9]*) wait=30 ;;
  esac
  /bin/sleep $((wait * ($1 - 1)))
}

# ---- The roots are this build's, from the current payload ----------------------

[ -f "$ROOTS/build/BUILD" ] || fail "roots/build has no BUILD file: run stage info first."
built=$(/usr/bin/sed -n 's/^BuildId:[[:space:]]*//p' "$ROOTS/build/BUILD" | /usr/bin/head -n 1)
[ "$built" = "$ID" ] || fail "roots/build/BUILD is build $built, but this run is build $ID: run stage info again."
for file in bin/rave uninstall.sh; do
  /usr/bin/cmp -s "$INSTALLER/payload/$file" "$ROOTS/build/$file" ||
    fail "roots/build/$file differs from installer/macos/payload/$file: run stage info again."
done
/usr/bin/cmp -s "$CLI/rave-script.py" "$ROOTS/build/bin/rave-script.py" ||
  fail "roots/build/bin/rave-script.py differs from installer/cli/rave-script.py: run stage info again."
# roots/build/cli/rave_cli holds exactly the modules of installer/cli/rave_cli
modules=$(cd "$CLI/rave_cli" 2>/dev/null && /bin/ls -1 -- *.py 2>/dev/null)
built_modules=$(/bin/ls -1A "$ROOTS/build/cli/rave_cli" 2>/dev/null)
[ -n "$modules" ] && [ "$built_modules" = "$modules" ] ||
  fail "roots/build/cli/rave_cli differs from installer/cli/rave_cli: run stage info again."
for module in $modules; do
  /usr/bin/cmp -s "$CLI/rave_cli/$module" "$ROOTS/build/cli/rave_cli/$module" ||
    fail "roots/build/cli/rave_cli/$module differs from installer/cli/rave_cli/$module: run stage info again."
done
[ -f "$ROOTS/build/library/ravemanager/DESCRIPTION" ] || fail "roots/build/library has no ravemanager: run stage library first."
[ -d "$ROOTS/shared/R" ] || fail "roots/shared has no R folder: run stage assets first."
[ -f "$ROOTS/pandoc/pandoc" ] || fail "roots/pandoc has no pandoc: run stage pandoc first."
[ -f "$ROOTS/conda/condabin/conda" ] || fail "roots/conda has no conda: run stage python first."
[ -f "$ROOTS/conda/LOCK" ] || fail "roots/conda has no LOCK: run stage python first."
[ -f "$ROOTS/nodejs/bin/node" ] || fail "roots/nodejs has no node: run stage nodejs first."
[ -f "$ROOTS/caddy/caddy" ] || fail "roots/caddy has no caddy: run stage caddy first."
[ -f "$ROOTS/app/RAVE.app/Contents/Info.plist" ] || fail "roots/app has no RAVE.app: run stage app first."
[ -n "$(/bin/ls -A "$ROOTS/buildtools" 2>/dev/null)" ] || fail "roots/buildtools is empty: run stage buildtools first."

RPKG=$(fact RPkg)
[ -n "$RPKG" ] || fail "The build has no RPkg yet: run stage r first."
[ -f "$BUILD/$RPKG" ] || fail "CRAN's R pkg is missing ($BUILD/$RPKG): run stage r again."
GFORTRAN_FILE=$(fact GfortranFile)
[ -n "$GFORTRAN_FILE" ] || fail "The build has no GfortranFile yet: run stage buildtools first."

SIGN_ARGS=()
SIGNED=false
if [ "${RAVE_BUILD_SIGN:-}" = true ]; then
  [ -n "${RAVE_SIGN_INSTALLER:-}" ] ||
    fail "Set RAVE_SIGN_INSTALLER to the Developer ID Installer identity, or build with --no-sign."
  SIGN_ARGS=(--sign "$RAVE_SIGN_INSTALLER" --timestamp)
  if [ -n "${RAVE_SIGN_KEYCHAIN:-}" ]; then
    SIGN_ARGS+=(--keychain "$RAVE_SIGN_KEYCHAIN")
  fi
  SIGNED=true
  echo "== The roots' signatures"
  problem=$(rcall 'cat(pkg_signing_problem(Sys.getenv("RAVE_BUILD_DIR")))') ||
    fail "Cannot check the roots' signatures."
  [ -z "$problem" ] || fail "$problem"
  echo "Signed by stage sign, and checked by stage check since."
fi

work="${TMPDIR:-/tmp}/rave-pkg"
/bin/rm -rf -- "$work"
/bin/mkdir -p "$work/packages" "$work/parts" || fail "Cannot create $work"

# ---- RAVE's components ---------------------------------------------------------------

# make_component <root> <identifier> <install location> <file> <scripts folder, or -> <overwrite-permissions>
#   [<script>...]
# The scripts named last (preinstall, postinstall) must be in the scripts
# folder: a missing one stops the stage. CI builds from a git checkout, which
# lacks every file git ignores, and a component without its scripts installs
# broken.
make_component() {
  local root=$1 id=$2 location=$3 file=$4 scripts=$5 overwrite=$6
  local dir="$work/parts/$file" tmp="$work/parts/$file.tmp" count kbytes script
  shift 6
  for script in "$@"; do
    [ -f "$scripts/$script" ] || fail "Cannot make $file: $scripts/$script is missing."
  done
  /bin/mkdir -p "$dir" "$tmp" || return 1
  # Bom: every entry but .DS_Store, owned by root:admin
  /usr/bin/mkbom "$root" "$tmp/raw.bom" || return 1
  /usr/bin/lsbom "$tmp/raw.bom" |
    /usr/bin/awk 'BEGIN { FS = OFS = "\t" } $1 !~ /(^|\/)\.DS_Store$/ { $3 = "0/80"; print }' >"$tmp/bom.txt" ||
    return 1
  /usr/bin/mkbom -i "$tmp/bom.txt" "$dir/Bom" || return 1
  # Payload: the same entries
  (cd "$root" && /usr/bin/find . ! -name .DS_Store -print |
    COPYFILE_DISABLE=1 /usr/bin/cpio -o --format odc --owner 0:80 2>"$tmp/cpio.log" |
    /usr/bin/gzip -c) >"$dir/Payload" || return 1
  count=$(/usr/bin/lsbom "$dir/Bom" | /usr/bin/wc -l | /usr/bin/tr -d ' ') || return 1
  kbytes=$(/usr/bin/du -sk "$root" | /usr/bin/cut -f 1) || return 1
  if [ "$scripts" != - ]; then
    /bin/mkdir "$dir/Scripts" || return 1
    for script in "$@"; do
      /bin/cp -X "$scripts/$script" "$dir/Scripts/$script" || return 1
      /bin/chmod 755 "$dir/Scripts/$script" || return 1
    done
  fi
  {
    printf '<?xml version="1.0" encoding="utf-8"?>\n'
    printf '<pkg-info overwrite-permissions="%s" relocatable="false" identifier="%s" postinstall-action="none" version="%s" format-version="2" generator-version="RAVE installer build" install-location="%s" auth="root">\n' \
      "$overwrite" "$id" "$ID" "$location"
    printf '    <payload numberOfFiles="%s" installKBytes="%s"/>\n' "$count" "$kbytes"
    printf '    <bundle-version/>\n    <upgrade-bundle/>\n    <update-bundle/>\n    <atomic-update-bundle/>\n'
    printf '    <strict-identifier/>\n    <relocate/>\n'
    if [ "$scripts" != - ]; then
      printf '    <scripts>\n'
      if [ -f "$dir/Scripts/preinstall" ]; then printf '        <preinstall file="./preinstall"/>\n'; fi
      if [ -f "$dir/Scripts/postinstall" ]; then printf '        <postinstall file="./postinstall"/>\n'; fi
      printf '    </scripts>\n'
    fi
    printf '</pkg-info>\n'
  } >"$dir/PackageInfo" || return 1
  /bin/rm -rf -- "$tmp"
  /usr/sbin/pkgutil --flatten "$dir" "$work/packages/$file" || return 1
  printf '%s  %s -> %s (%s entries, %s KB)\n' "$file" "$id" "$location" "$count" "$kbytes"
}

echo "== RAVE's components"
make_component "$ROOTS/shared" org.rave-ieeg.rave.shared-data /Applications/rave/UserPreferences/shared/data \
  rave-shared-data.pkg - true || fail "Cannot make rave-shared-data.pkg"
make_component "$ROOTS/pandoc" org.rave-ieeg.rave.pandoc /Applications/rave/ExternBin/pandoc \
  rave-pandoc.pkg - true || fail "Cannot make rave-pandoc.pkg"
make_component "$ROOTS/conda" org.rave-ieeg.rave.python /Applications/rave/ExternBin/conda \
  rave-python.pkg "$INSTALLER/scripts/externbin" true preinstall postinstall || fail "Cannot make rave-python.pkg"
make_component "$ROOTS/nodejs" org.rave-ieeg.rave.nodejs /Applications/rave/ExternBin/nodejs \
  rave-nodejs.pkg "$INSTALLER/scripts/externbin" true preinstall postinstall || fail "Cannot make rave-nodejs.pkg"
make_component "$ROOTS/caddy" org.rave-ieeg.rave.caddy /Applications/rave/ExternBin/caddy \
  rave-caddy.pkg "$INSTALLER/scripts/externbin" true preinstall postinstall || fail "Cannot make rave-caddy.pkg"
make_component "$ROOTS/build" "org.rave-ieeg.rave.r$MINOR" "/Applications/rave/r$MINOR" \
  "rave-r$MINOR.pkg" "$INSTALLER/scripts/build" true preinstall postinstall || fail "Cannot make rave-r$MINOR.pkg"
make_component "$ROOTS/app/RAVE.app" org.rave-ieeg.rave.app /Applications/RAVE.app \
  rave-app.pkg "$INSTALLER/scripts/app" true preinstall || fail "Cannot make rave-app.pkg"
make_component "$ROOTS/buildtools" org.rave-ieeg.rave.buildtools /opt/R/arm64 \
  rave-buildtools.pkg - false || fail "Cannot make rave-buildtools.pkg"

# ---- CRAN's components, and gfortran's ------------------------------------------------

# rewrap <expanded product> <label>: each component of an expanded product, flattened again
rewrap() {
  local comp name
  for comp in "$1"/*.pkg; do
    [ -d "$comp" ] || continue
    name=$(/usr/bin/basename "$comp")
    [ ! -e "$work/packages/$name" ] || fail "Two components are named $name ($2)."
    /usr/sbin/pkgutil --flatten "$comp" "$work/packages/$name" || fail "pkgutil --flatten failed on $comp"
    /usr/bin/sed -n 's/^.*<pkg-info[^>]* identifier="\([^"]*\)".*$/\1/p' "$comp/PackageInfo" |
      /usr/bin/sed "s|^|$name  |"
  done
}

echo "== CRAN's components ($RPKG)"
/usr/sbin/pkgutil --expand "$BUILD/$RPKG" "$work/cran" || fail "pkgutil --expand failed on $BUILD/$RPKG"
[ -f "$work/cran/Distribution" ] || fail "$BUILD/$RPKG has no Distribution."
rewrap "$work/cran" "CRAN's R pkg"

gfortran_dir=none
if [ "$GFORTRAN_FILE" != none ]; then
  echo "== gfortran's components ($GFORTRAN_FILE)"
  [ -f "$BUILD/$GFORTRAN_FILE" ] || fail "gfortran's pkg is missing ($BUILD/$GFORTRAN_FILE): run stage buildtools again."
  /usr/sbin/pkgutil --expand "$BUILD/$GFORTRAN_FILE" "$work/gfortran" ||
    fail "pkgutil --expand failed on $BUILD/$GFORTRAN_FILE"
  [ -f "$work/gfortran/Distribution" ] ||
    fail "$BUILD/$GFORTRAN_FILE has no Distribution, so stage pkg cannot add its components."
  rewrap "$work/gfortran" "gfortran's pkg"
  gfortran_dir="$work/gfortran"
fi

# ---- The Distribution and the screens -----------------------------------------------------

echo "== Distribution and screens"
rcall '
args <- commandArgs(TRUE)
components <- write_pkg_documents(
  Sys.getenv("RAVE_BUILD_DIR"), Sys.getenv("RAVE_BUILD_INSTALLER"), Sys.getenv("RAVE_BUILD_CHECKOUT"),
  Sys.getenv("RAVE_BUILD_ID"), cran_dir = args[[1]],
  gfortran_dir = if (identical(args[[2]], "none")) NA else args[[2]], out_dir = args[[3]]
)
print(components, row.names = FALSE)
' "$work/cran" "$gfortran_dir" "$work" || fail "Cannot write the Distribution and the screens."
if ! /usr/bin/xmllint --noout "$work/Distribution"; then
  /bin/cat "$work/Distribution"
  fail "The Distribution is not well-formed XML."
fi
/bin/cat "$work/Distribution"

# ---- The product ----------------------------------------------------------------------

echo "== productbuild (signed: $SIGNED)"
product="$work/product.pkg"
tries=1
apple_home=$HOME
if [ "$SIGNED" = true ]; then
  tries=3
  apple_home=${RAVE_BUILD_USER_HOME:-$HOME}
fi
attempt=1
until HOME=$apple_home "$PRODUCTBUILD" --distribution "$work/Distribution" --resources "$work/resources" \
  --package-path "$work/packages" ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} "$product"; do
  [ "$attempt" -lt "$tries" ] || fail "productbuild failed."
  attempt=$((attempt + 1))
  echo "productbuild failed; trying again ($attempt of $tries)."
  /bin/rm -f -- "$product"
  retry_pause "$attempt"
done
bytes=$(/usr/bin/stat -f %z "$product") || fail "Cannot read the size of $product"
[ "$bytes" -lt 2147483648 ] ||
  fail "The pkg is $bytes bytes; a GitHub release file must be under 2 GiB (2147483648 bytes)."

name="RAVE-$ID-R$MINOR-arm64.pkg"
/bin/mkdir -p "$BUILD/out" || fail "Cannot create $BUILD/out"
/bin/rm -f -- "$BUILD/out/$name" "$BUILD/out/$name.part"
/bin/mv -- "$product" "$BUILD/out/$name.part" || fail "Cannot move the pkg into $BUILD/out"
/bin/mv -- "$BUILD/out/$name.part" "$BUILD/out/$name" || fail "Cannot move the pkg into $BUILD/out"
sha=$(/usr/bin/shasum -a 256 "$BUILD/out/$name" | /usr/bin/cut -c 1-64) || fail "Cannot hash $BUILD/out/$name"

echo "== pkgutil --check-signature"
/usr/sbin/pkgutil --check-signature "$BUILD/out/$name"

rcall '
args <- commandArgs(TRUE)
build_state_write(Sys.getenv("RAVE_BUILD_DIR"), "pkg",
                  list(Pkg = args[[1]], PkgSHA256 = args[[2]], PkgBytes = args[[3]], PkgSigned = args[[4]]))
' "out/$name" "$sha" "$bytes" "$SIGNED" || fail "Cannot record the pkg in $BUILD/state/pkg.dcf"
echo "Built $BUILD/out/$name ($bytes bytes, SHA-256 $sha, signed: $SIGNED)"
