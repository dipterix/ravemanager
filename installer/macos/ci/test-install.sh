#!/bin/bash

# CI job test-install (.github/workflows/macos-installer.yaml), on a fresh
# runner, with the pkg before it is notarized (job notarize runs only once
# every test passed, and asks Gatekeeper then).
# Usage: test-install.sh <pkg> <build id> <signed: true or false>
#   1. (signed pkgs) the pkg is signed with a Developer ID Installer identity
#   2. a new standard account; no network for it or for root, which runs the
#      installer
#   3. the silent install, offline
#   4. rave --version, the profile, the app
#   5. rave start answers, for the runner's administrator account, then for
#      the standard account (offline), whose start changes nothing that only
#      administrators may change
#   6. the standard account's `rave update` needs an administrator;
#      `sudo rave update` is refused (rave never runs under sudo)
#   7. plain R: ravemanager from R's own library, no RAVE library on
#      .libPaths()
#   8. uninstall.sh --yes: R, data/ and profiles/ stay; the rest is gone

set -euo pipefail
here=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
source "$here/lib.sh"
ci_require_runner

PKG=$1
BUILD_ID=$2
SIGNED=$3
ACCOUNT=ravetest
trap ci_restore_network EXIT

if [ "$SIGNED" = true ]; then
  ci_step "The pkg is signed with a Developer ID Installer identity"
  signature=$(/usr/sbin/pkgutil --check-signature "$PKG") ||
    ci_fail "pkgutil --check-signature refuses $PKG"
  printf '%s\n' "$signature"
  case $signature in
    *"Developer ID Installer: "*) printf 'ok: signed\n' ;;
    *) ci_fail "$PKG is not signed with a Developer ID Installer identity" ;;
  esac
fi

ci_step "A standard account, and no network for it or for root"
uid=$(ci_add_account "$ACCOUNT")
ci_block_network 0 "$uid"
ci_expect_offline root
ci_expect_offline "$ACCOUNT"

ci_step "Install, offline"
ci_install "$PKG"

ci_step "The installed build"
version=$("$RAVE_LINK" --version)
printf '%s\n' "$version"
case $version in
  *"RAVE installer build $BUILD_ID "*) printf 'ok: rave --version names build %s\n' "$BUILD_ID" ;;
  *) ci_fail "rave --version does not name build $BUILD_ID" ;;
esac
R_MINOR=$(ci_build_fact RMinor)
ci_check "the profile is there" test -f "$RAVE_ROOT/profiles/rave.dcf"
ci_check "RAVE.app is there" test -d /Applications/RAVE.app
ci_check "current points to r$R_MINOR" test "$(/usr/bin/readlink "$RAVE_ROOT/current")" = "r$R_MINOR"

ci_step "rave start, as the runner's administrator account"
ci_start 8799 "$RUNNER_TEMP/rave-start-admin.log"
ci_wait_http 8799 180 "$RUNNER_TEMP/rave-start-admin.log"
ci_stop

ci_step "rave start, as the standard account, offline"
stamp="$RUNNER_TEMP/before-standard-start"
/usr/bin/touch "$stamp"
sleep 1
log="/tmp/rave-start-$ACCOUNT.log"
ci_start 8798 "$log" "$ACCOUNT"
ci_wait_http 8798 180 "$log"
ci_stop "$ACCOUNT"
changed=$(sudo /usr/bin/find "$RAVE_ROOT" \( -path "$RAVE_ROOT/data" -o \
  -path "$RAVE_ROOT/UserPreferences/shared/data/R/threeBrain" \) -prune -o -newer "$stamp" -print)
if [ -n "$changed" ]; then
  printf '%s\n' "$changed"
  ci_fail "The standard account's start changed what only administrators may change, under $RAVE_ROOT"
fi
printf 'ok: nothing changed outside data/ and R/threeBrain\n'

ci_step "Changing RAVE's packages"
ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK update"
ci_expect_refusal "doesn't run under sudo" sudo "$RAVE_LINK" update

ci_step "Plain R"
plain=$("$CI_RSCRIPT" -e 'cat(.libPaths(), sep = "\n"); cat("\nR", paste(R.version$major, R.version$minor, sep = "."), "\nravemanager:", requireNamespace("ravemanager", quietly = TRUE), "\n")')
printf '%s\n' "$plain"
case $plain in
  *"$RAVE_ROOT"*) ci_fail "Plain R has a RAVE library on .libPaths()" ;;
esac
case $plain in
  *"ravemanager: TRUE"*) printf 'ok: plain R loads ravemanager\n' ;;
  *) ci_fail "Plain R cannot load ravemanager from R's own library" ;;
esac
case $plain in
  *"R $R_MINOR."*) printf 'ok: R is %s.x\n' "$R_MINOR" ;;
  *) ci_fail "R is not $R_MINOR.x after the install" ;;
esac

ci_step "Uninstall"
sudo "$RAVE_ROOT/r$R_MINOR/uninstall.sh" --yes
ci_check "R still runs" "$CI_RSCRIPT" -e 'invisible(TRUE)'
ci_check "data/ stays" test -d "$RAVE_ROOT/data"
ci_check "profiles/ stays" test -f "$RAVE_ROOT/profiles/rave.dcf"
ci_check "the build is gone" test ! -e "$RAVE_ROOT/r$R_MINOR"
ci_check "current is gone" test ! -e "$RAVE_ROOT/current" -a ! -L "$RAVE_ROOT/current"
ci_check "RAVE.app is gone" test ! -e /Applications/RAVE.app
ci_check "the rave link is gone" test ! -e "$RAVE_LINK" -a ! -L "$RAVE_LINK"
receipts=$(/usr/sbin/pkgutil --pkgs | /usr/bin/grep '^org[.]rave-ieeg[.]rave' || true)
[ -z "$receipts" ] || ci_fail "Receipts are left: $receipts"
printf 'ok: no receipt is left\n'
