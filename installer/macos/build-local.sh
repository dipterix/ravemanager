#!/bin/bash

# A local round of the RAVE installer for macOS on this Mac: build it, test
# it, and start RAVE from the build. It installs nothing: nothing is written
# to /Applications, /usr/local/bin, /opt or R's library, and nothing runs
# with sudo. Run `bash installer/macos/build-local.sh --help` for the steps
# and options. The build needs the internet; the tests and the launch run
# offline (a dead proxy). smoke-test.sh has the same steps as plain commands,
# to run one at a time.

set -uo pipefail
unset CDPATH

INSTALLER=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
CHECKOUT=$(cd -P -- "$INSTALLER/../.." && pwd -P) || exit 1
RSCRIPT=/Library/Frameworks/R.framework/Resources/bin/Rscript
DEAD_PROXY=http://127.0.0.1:9
ME=${USER:-$(/usr/bin/id -un)}

usage() {
  cat <<'EOF'
A local round of the RAVE installer: build, test, and start RAVE from the
build. It installs nothing.

Usage:
  bash installer/macos/build-local.sh [options] [build] [test] [launch] [-- <rave start options>]

Steps, run in the order given (default: build test launch):
  build   installer/macos/build.sh into the build folder: every stage, or
          those of --stages; unsigned unless --sign. Its stage check tests
          the build and starts RAVE once from a copy laid out like
          /Applications/rave (the smoke root, <build folder>/smoke/rave).
  test    offline, as CI's unit-tests job: the installer's tests
          (installer/macos/tests/test-*.R) and ravemanager's own tests. Then,
          when the build folder has a pkg: its components, the install
          scripts of the build and app components, its size (under 2 GiB)
          and its signature.
  launch  starts RAVE from the smoke root, offline, with a clean environment
          and the smoke root's own HOME, and opens it in the browser.
          Ctrl-C stops it.

Options:
  --build-id <id>    the build id (default 2026.12.0)
  --build-dir <dir>  the build folder (default
                     ~/Dropbox (Personal)/projects/ravemanager-builds/<id>)
  --fresh            delete the build folder before the build; only a folder
                     with a state/ folder in it, or an empty one
  --stages <list>    the stages to build; r,library,assets,pandoc,info,check
                     is enough to launch
  --sign             sign with the identities in RAVE_SIGN_APP and
                     RAVE_SIGN_INSTALLER (security find-identity -v lists them)
  --notarize         also notarize, with the notarytool profile in
                     RAVE_NOTARY_PROFILE; needs --sign
  --port <n>         the port for launch (default 8788)
  -h, --help         show this text
Options after -- go to `rave start`, after --new-session --port <n>.

The build reaches the hosts README.md lists ("Network destinations of a
build"). For a notarized pkg, test asks Gatekeeper (spctl), which may ask
Apple's notarization service.

Examples:
  bash installer/macos/build-local.sh
  bash installer/macos/build-local.sh --fresh --stages r,library,assets,pandoc,info,check build launch
  bash installer/macos/build-local.sh test
  bash installer/macos/build-local.sh launch -- --no-browser
EOF
}

fail() {
  printf 'build-local.sh: %s\n' "$*" >&2
  exit 1
}

say() {
  printf '\n== %s\n' "$*"
}

# Runs a command offline: every download goes to the dead proxy, and
# TEST_INSTALLATION, CI and GITHUB_ACTIONS are unset, as in CI's test steps
offline() {
  /usr/bin/env -u TEST_INSTALLATION -u CI -u GITHUB_ACTIONS \
    http_proxy="$DEAD_PROXY" https_proxy="$DEAD_PROXY" all_proxy="$DEAD_PROXY" \
    HTTP_PROXY="$DEAD_PROXY" HTTPS_PROXY="$DEAD_PROXY" ALL_PROXY="$DEAD_PROXY" "$@"
}

# A fact a stage recorded in the build folder's state/ ("" when none did)
fact() {
  /usr/bin/sed -n "s/^$1:[[:space:]]*//p" "$BUILD_DIR"/state/*.dcf 2>/dev/null | /usr/bin/head -n 1
}

# ---- build -------------------------------------------------------------------------

step_build() {
  local flags
  say "Build $BUILD_ID in $BUILD_DIR"
  if [ "$SIGN" = true ] && { [ -z "${RAVE_SIGN_APP:-}" ] || [ -z "${RAVE_SIGN_INSTALLER:-}" ]; }; then
    fail "--sign needs RAVE_SIGN_APP and RAVE_SIGN_INSTALLER: the Developer ID Application and Installer identities (security find-identity -v lists them)."
  fi
  if [ "$NOTARIZE" = true ] && [ -z "${RAVE_NOTARY_PROFILE:-}" ]; then
    fail "--notarize needs RAVE_NOTARY_PROFILE, a profile made once with xcrun notarytool store-credentials <profile>."
  fi
  if [ "$FRESH" = true ] && [ -e "$BUILD_DIR" ]; then
    if [ -d "$BUILD_DIR/state" ] || [ -z "$(/bin/ls -A "$BUILD_DIR" 2>/dev/null)" ]; then
      echo "Deleting the earlier build in $BUILD_DIR"
      /bin/chmod -R u+w "$BUILD_DIR" 2>/dev/null
      /bin/rm -rf "$BUILD_DIR" || fail "Cannot delete $BUILD_DIR."
    else
      fail "Not deleting $BUILD_DIR: it has no state/ folder, so it may not be a build folder."
    fi
  fi
  flags=(--build-id "$BUILD_ID" --build-dir "$BUILD_DIR")
  if [ -n "$STAGES" ]; then flags+=(--stages "$STAGES"); fi
  if [ "$SIGN" != true ]; then flags+=(--no-sign); fi
  if [ "$NOTARIZE" != true ]; then flags+=(--no-notarize); fi
  echo "The stages that download reach cloud.r-project.org, rave-ieeg.r-universe.dev (and"
  echo "the hosts it redirects to), github.com, codeload.github.com, GitHub's release"
  echo "download hosts and mac.r-project.org; pkgutil and spctl may ask Apple's"
  echo "certificate and notarization services about CRAN's and gfortran's pkgs."
  if [ "$SIGN" = true ]; then echo "Signing asks Apple's timestamp service (timestamp.apple.com)."; fi
  if [ "$NOTARIZE" = true ]; then echo "Notarizing sends the pkg to Apple's notary service."; fi
  /bin/bash "$INSTALLER/build.sh" "${flags[@]}" || fail "The build failed; its logs are in $BUILD_DIR/logs."
}

# ---- test --------------------------------------------------------------------------

# Whether a component of the product carries an install script: in its Scripts
# archive, and named in its PackageInfo. component_script <pkg> <component> <script>
component_script() {
  local pkg=$1 comp=$2 script=$3 dir="$WORK/pkg" listing
  /bin/mkdir -p "$dir"
  if [ ! -f "$dir/$comp/PackageInfo" ]; then
    /usr/bin/xar -xf "$pkg" -C "$dir" "$comp/PackageInfo" "$comp/Scripts" >/dev/null 2>&1
  fi
  [ -f "$dir/$comp/Scripts" ] && [ -f "$dir/$comp/PackageInfo" ] || return 1
  listing=$(/usr/bin/gzip -dc "$dir/$comp/Scripts" | /usr/bin/cpio -it 2>/dev/null) || return 1
  /usr/bin/grep -qxE "([.]/)?$script" <<<"$listing" || return 1
  # pkg.sh writes <preinstall file="./preinstall"/>; Apple's pkgbuild adds
  # attributes such as timeout="600"
  /usr/bin/grep -qE "<$script file=\"[.]/$script\"[ /]" "$dir/$comp/PackageInfo"
}

# The pkg in the build folder, if there is one: what stage pkg made, as a
# product. Returns 1 when something is wrong.
check_pkg() {
  local pkg path minor entries comp item bytes signature gatekeeper problems=0
  pkg=$(fact Pkg)
  path="$BUILD_DIR/$pkg"
  if [ -z "$pkg" ] || [ ! -f "$path" ]; then
    echo "No pkg in $BUILD_DIR (stage pkg makes one): nothing to check."
    return 0
  fi
  echo "$path"
  minor=$(fact RMinor)
  entries=$(/usr/bin/xar -tf "$path") || {
    echo "FAILED: xar cannot read the pkg"
    return 1
  }
  for comp in rave-shared-data.pkg rave-pandoc.pkg "rave-r$minor.pkg" rave-app.pkg rave-buildtools.pkg R-fw.pkg; do
    if /usr/bin/grep -qxF "$comp" <<<"$entries"; then
      echo "ok: component $comp"
    else
      echo "FAILED: no component $comp"
      problems=1
    fi
  done
  for item in "rave-r$minor.pkg preinstall" "rave-r$minor.pkg postinstall" "rave-app.pkg preinstall"; do
    # shellcheck disable=SC2086
    if component_script "$path" $item; then
      echo "ok: ${item% *} carries its ${item#* }"
    else
      echo "FAILED: ${item% *} does not carry its ${item#* }"
      problems=1
    fi
  done
  bytes=$(/usr/bin/stat -f %z "$path")
  if [ "$bytes" -lt 2147483648 ]; then
    echo "ok: $bytes bytes, under 2 GiB (the largest file a GitHub release takes)"
  else
    echo "FAILED: $bytes bytes, not under 2 GiB (the largest file a GitHub release takes)"
    problems=1
  fi
  if [ "$(fact PkgSigned)" = true ]; then
    signature=$(/usr/sbin/pkgutil --check-signature "$path" 2>&1)
    case $signature in
      *"Developer ID Installer: "*) echo "ok: signed with a Developer ID Installer identity" ;;
      *)
        printf '%s\n' "$signature"
        echo "FAILED: stage pkg recorded a signed pkg, but pkgutil finds no Developer ID Installer signature"
        problems=1
        ;;
    esac
  else
    echo "ok: unsigned (stage pkg ran with --no-sign)"
  fi
  if [ "$(fact Notarized)" = true ]; then
    gatekeeper=$(/usr/sbin/spctl --assess --type install -vv "$path" 2>&1)
    case $gatekeeper in
      *": accepted"*"source=Notarized Developer ID"*) echo "ok: Gatekeeper accepts it as notarized" ;;
      *)
        printf '%s\n' "$gatekeeper"
        echo "FAILED: stage notarize recorded a notarized pkg, but Gatekeeper does not accept it as one"
        problems=1
        ;;
    esac
  fi
  return "$problems"
}

step_test() {
  local missing file failed=""
  say "Tests, offline"
  [ -x "$RSCRIPT" ] || fail "CRAN's R is not installed ($RSCRIPT)."
  cd "$CHECKOUT" || fail "Cannot go to $CHECKOUT."
  # The packages CI's unit-tests job installs: the tests skip without them,
  # so a missing one stops here instead
  missing=$(offline "$RSCRIPT" -e '
    p <- c("testthat", "withr", "httpuv", "yaml", "docopt", "rave")
    cat(p[!vapply(p, function(x) length(find.package(x, quiet = TRUE)) > 0L, logical(1))])
  ') || fail "R does not start ($RSCRIPT)."
  if [ -n "$missing" ]; then
    fail "The tests need these R packages: $missing. Install them first; CI installs them from https://rave-ieeg.r-universe.dev and CRAN."
  fi
  for file in installer/macos/tests/test-*.R; do
    say "$file"
    offline "$RSCRIPT" -e 'testthat::test_file(commandArgs(TRUE)[[1]], stop_on_failure = TRUE)' "$file" ||
      failed="$failed $file"
  done
  say "ravemanager's tests"
  offline "$RSCRIPT" -e 'testthat::test_local(stop_on_failure = TRUE)' || failed="$failed tests/testthat"
  say "The pkg"
  check_pkg || failed="$failed pkg"
  if [ -n "$failed" ]; then
    fail "Failed:$failed"
  fi
  echo
  echo "Every test passed."
}

# ---- launch ------------------------------------------------------------------------

step_launch() {
  local rave="$BUILD_DIR/smoke/rave/current/bin/rave"
  say "RAVE from the build's smoke root, offline"
  [ -x "$rave" ] || fail "No smoke root to start RAVE from ($rave): build first; stage check lays it out."
  if /usr/sbin/lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    fail "Port $PORT is in use (lsof -nP -iTCP:$PORT -sTCP:LISTEN shows by what); choose another with --port."
  fi
  /bin/mkdir -p "$WORK/tmp" "$BUILD_DIR/smoke/home dir" || fail "Cannot create $WORK/tmp."
  echo "RAVE answers on http://127.0.0.1:$PORT/ and opens in the browser; Ctrl-C stops it."
  # TMPDIR is in /tmp: R refuses to start when its temporary folder's path has
  # a space ("Fatal error: 'R_TempDir' contains space"), and the build
  # folder's path may have one
  /usr/bin/env -i HOME="$BUILD_DIR/smoke/home dir" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$WORK/tmp" \
    LANG=en_US.UTF-8 USER="$ME" LOGNAME="$ME" \
    http_proxy="$DEAD_PROXY" https_proxy="$DEAD_PROXY" all_proxy="$DEAD_PROXY" \
    HTTP_PROXY="$DEAD_PROXY" HTTPS_PROXY="$DEAD_PROXY" ALL_PROXY="$DEAD_PROXY" \
    "$rave" start --new-session --port "$PORT" ${RAVE_ARGS[@]+"${RAVE_ARGS[@]}"}
}

# ---- main --------------------------------------------------------------------------

main() {
  local step
  BUILD_ID=2026.12.0
  BUILD_DIR=""
  FRESH=false
  STAGES=""
  SIGN=false
  NOTARIZE=false
  PORT=8788
  STEPS=()
  RAVE_ARGS=()
  while [ $# -gt 0 ]; do
    case $1 in
      --build-id | --build-dir | --stages | --port)
        [ $# -ge 2 ] || fail "$1 needs a value (see --help)."
        case $1 in
          --build-id) BUILD_ID=$2 ;;
          --build-dir) BUILD_DIR=$2 ;;
          --stages) STAGES=$2 ;;
          --port) PORT=$2 ;;
        esac
        shift 2
        ;;
      --fresh) FRESH=true; shift ;;
      --sign) SIGN=true; shift ;;
      --notarize) NOTARIZE=true; shift ;;
      -h | --help) usage; exit 0 ;;
      --) shift; RAVE_ARGS=("$@"); break ;;
      build | test | launch) STEPS+=("$1"); shift ;;
      *) fail "Unknown option or step: $1 (see --help)." ;;
    esac
  done
  if [ ${#STEPS[@]} -eq 0 ]; then STEPS=(build test launch); fi
  if [ -z "$BUILD_DIR" ]; then BUILD_DIR="$HOME/Dropbox (Personal)/projects/ravemanager-builds/$BUILD_ID"; fi
  # Absolute: step test works from the checkout
  case $BUILD_DIR in
    /*) ;;
    *) BUILD_DIR="$PWD/$BUILD_DIR" ;;
  esac
  if [ "$NOTARIZE" = true ] && [ "$SIGN" != true ]; then fail "--notarize needs --sign."; fi
  case $PORT in
    '' | *[!0-9]*) fail "--port needs a number (got: $PORT)." ;;
  esac

  WORK=$(/usr/bin/mktemp -d /tmp/rave-local.XXXXXX) || fail "Cannot create a temporary folder."
  trap '/bin/chmod -R u+w "$WORK" 2>/dev/null; /bin/rm -rf "$WORK"' EXIT
  trap 'exit 130' INT TERM

  for step in "${STEPS[@]}"; do
    case $step in
      build) step_build ;;
      test) step_test ;;
      launch) step_launch ;;
    esac
  done
}

# Sourced, it only defines the functions (to try one by hand)
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
