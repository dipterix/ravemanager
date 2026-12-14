#!/bin/bash

# CI job test-install (.github/workflows/macos-installer.yaml), on a fresh
# runner, with the pkg before it is notarized (job notarize runs only once
# every test passed, and asks Gatekeeper then).
# Usage: test-install.sh <pkg> <build id> <signed: true or false>
#   1. (signed pkgs) the pkg is signed with a Developer ID Installer identity
#   2. a new standard account; no network for it or for root, which runs the
#      installer
#   3. the silent install, offline, with every item (Python and Node.js
#      included): it adds nothing but rave to /usr/local/bin, and each of
#      RAVE's 7 install scripts took under 5 minutes (Installer stops a script
#      at 10)
#   4. rave --version (with Python's and Node.js's versions), the profile, the
#      app, and RAVE's bin folder: exactly its links, each resolving
#   5. Python, Node.js and rave run, for the runner's administrator account
#      (with the dead proxy: that account keeps the runner's network), then
#      for the standard account (offline): rave configure python; python
#      imports ants and mne in RAVE's environment; jupyter runs, with the
#      environment's R kernel; node and npx run, node of the pin; rave run
#      adds nothing to stdout; R finds RAVE's library; PATH starts with RAVE's
#      bin folder, once
#   6. as the administrator, ravemanager::configure_python() changes nothing
#      in RAVE's Python: the environment is complete
#   7. rave start answers, for the administrator, then for the standard
#      account (offline), whose start changes nothing that only
#      administrators may change
#   8. the standard account's `rave update` needs an administrator;
#      `sudo rave update` is refused (rave never runs under sudo)
#   9. plain R: ravemanager from R's own library, no RAVE library on
#      .libPaths()
#  10. uninstall.sh --yes: R, data/ and profiles/ stay; the rest is gone,
#      ExternBin and bin/ included, and so is every receipt

set -euo pipefail
here=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
source "$here/lib.sh"
ci_require_runner

PKG=$1
BUILD_ID=$2
SIGNED=$3
ACCOUNT=ravetest
CONDA="$RAVE_ROOT/ExternBin/conda"
ENVIRONMENT="$CONDA/envs/rave-rpymat-conda-env"
BIN_LINKS="R Rscript conda dcm2niix jupyter node npm npx pandoc pip python python3 rave"
trap ci_restore_network EXIT

# as_admin <command>: bash runs the command as the runner's administrator
# account, with every proxy variable on a closed port. pf cannot block this
# account: it keeps the network the runner needs to report to GitHub.
as_admin() {
  /usr/bin/env http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 all_proxy=http://127.0.0.1:9 \
    HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 ALL_PROXY=http://127.0.0.1:9 \
    /bin/bash -c "$1"
}

# as_standard <command>: the standard account's login shell runs the command
# (sudo -u would set SUDO_USER, which rave refuses); pf gives that account no
# network
as_standard() {
  sudo /usr/bin/su -l "$ACCOUNT" -c "$1"
}

# check_items <as_admin or as_standard>: Python, Node.js and rave run, as that
# account
check_items() {
  local as=$1 out stdout
  ci_step "Python, Node.js and rave run ($as)"

  out=$("$as" "$RAVE_LINK configure python") || ci_fail "rave configure python failed ($as)"
  printf '%s\n' "$out"
  case $out in
    *"Python for RAVE works: Python $python_version in $ENVIRONMENT"*) printf 'ok: rave configure python\n' ;;
    *) ci_fail "rave configure python does not say that Python $python_version works in $ENVIRONMENT ($as)" ;;
  esac

  out=$("$as" "$RAVE_LINK run python -c 'import sys, ants, mne; print(sys.prefix)'") ||
    ci_fail "rave run python cannot import ants and mne ($as)"
  [ "$out" = "$ENVIRONMENT" ] || ci_fail "rave run python: sys.prefix is $out, not $ENVIRONMENT ($as)"
  printf 'ok: python imports ants and mne, in %s\n' "$out"

  # pip's scripts start with the environment's real path
  "$as" "$RAVE_LINK run jupyter --version" || ci_fail "rave run jupyter --version failed ($as)"
  out=$("$as" "$RAVE_LINK run jupyter kernelspec list") || ci_fail "rave run jupyter kernelspec list failed ($as)"
  printf '%s\n' "$out"
  printf '%s\n' "$out" | /usr/bin/grep -Eq "^[[:space:]]*ir[[:space:]]+$ENVIRONMENT/share/jupyter/kernels/ir\$" ||
    ci_fail "Jupyter's R kernel is not the one in $ENVIRONMENT ($as)"
  printf "ok: Jupyter's R kernel is the environment's\n"

  out=$("$as" "$RAVE_LINK run node --version") || ci_fail "rave run node --version failed ($as)"
  [ "$out" = "v$node_version" ] || ci_fail "rave run node --version says $out, not v$node_version ($as)"
  printf 'ok: node %s\n' "$out"
  "$as" "$RAVE_LINK run npx --version" || ci_fail "rave run npx --version failed ($as)"

  # rave run writes nothing to stdout itself, so an MCP server can run under it
  stdout="$RUNNER_TEMP/rave-run-stdout-$as.txt"
  "$as" "$RAVE_LINK run node -e 'process.stdout.write(\"x\")'" >"$stdout" ||
    ci_fail "rave run node -e failed ($as)"
  if [ "$(/usr/bin/wc -c <"$stdout" | /usr/bin/tr -d ' ')" != 1 ] || [ "$(/bin/cat "$stdout")" != x ]; then
    /usr/bin/od -c "$stdout" | /usr/bin/head -n 5
    ci_fail "stdout of rave run node holds more than what node wrote ($as)"
  fi
  printf 'ok: stdout holds exactly what node wrote\n'

  out=$("$as" "$RAVE_LINK run Rscript -e 'cat(find.package(\"rave\"))'") ||
    ci_fail "rave run Rscript cannot find rave ($as)"
  [ "$out" = "$RAVE_ROOT/r$R_MINOR/library/rave" ] ||
    ci_fail "rave run Rscript finds rave in $out, not in $RAVE_ROOT/r$R_MINOR/library ($as)"
  printf 'ok: R finds rave in %s\n' "$out"

  out=$("$as" "$RAVE_LINK run printenv PATH") || ci_fail "rave run printenv PATH failed ($as)"
  case $out in
    "$RAVE_ROOT/bin:"*) ;;
    *) ci_fail "rave run's PATH does not start with $RAVE_ROOT/bin ($as): $out" ;;
  esac
  [ "$(printf '%s\n' "$out" | /usr/bin/tr ':' '\n' | /usr/bin/grep -cx "$RAVE_ROOT/bin")" = 1 ] ||
    ci_fail "rave run's PATH has $RAVE_ROOT/bin more than once ($as): $out"
  printf 'ok: PATH starts with %s/bin, once\n' "$RAVE_ROOT"
}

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

ci_step "Install, offline, with every item"
usr_local_before=$(ci_list /usr/local/bin)
log_lines=$(sudo /usr/bin/wc -l /var/log/install.log | /usr/bin/awk '{print $1}')
ci_install "$PKG"
# This install's part of the install log
this_install="$RUNNER_TEMP/install-this.log"
sudo /usr/bin/tail -n +"$((log_lines + 1))" /var/log/install.log >"$this_install"
ci_check_durations "$this_install" 7 300
# The pkg adds only rave to /usr/local/bin; CRAN's R inside it links R and
# Rscript there too, when the runner has no R yet (its postflight; README.md,
# "CRAN's R components")
ci_only_added /usr/local/bin "$usr_local_before" rave "R Rscript"

ci_step "The installed build"
version=$("$RAVE_LINK" --version)
printf '%s\n' "$version"
case $version in
  *"RAVE installer build $BUILD_ID "*) printf 'ok: rave --version names build %s\n' "$BUILD_ID" ;;
  *) ci_fail "rave --version does not name build $BUILD_ID" ;;
esac
R_MINOR=$(ci_build_fact RMinor)
python_version=$(ci_build_fact PythonVersion)
node_version=$(ci_build_fact NodeVersion)
case $version in
  *"Python $python_version (RAVE's environment)"*) printf 'ok: rave --version names Python %s\n' "$python_version" ;;
  *) ci_fail "rave --version does not name Python $python_version" ;;
esac
case $version in
  *"Node.js $node_version"*) printf 'ok: rave --version names Node.js %s\n' "$node_version" ;;
  *) ci_fail "rave --version does not name Node.js $node_version" ;;
esac
ci_check "the profile is there" test -f "$RAVE_ROOT/profiles/rave.dcf"
ci_check "RAVE.app is there" test -d /Applications/RAVE.app
ci_check "current points to r$R_MINOR" test "$(/usr/bin/readlink "$RAVE_ROOT/current")" = "r$R_MINOR"
ci_bin_links "$BIN_LINKS"

check_items as_admin

ci_step "configure_python(), as the administrator, changes nothing in RAVE's Python"
ci_tree_snapshot "$CONDA" >"$RUNNER_TEMP/conda-before.txt"
as_admin "$RAVE_LINK run Rscript -e 'ravemanager::configure_python()'" ||
  ci_fail "ravemanager::configure_python() failed"
ci_tree_snapshot "$CONDA" >"$RUNNER_TEMP/conda-after.txt"
if ! /usr/bin/cmp -s "$RUNNER_TEMP/conda-before.txt" "$RUNNER_TEMP/conda-after.txt"; then
  /usr/bin/diff "$RUNNER_TEMP/conda-before.txt" "$RUNNER_TEMP/conda-after.txt" | /usr/bin/head -n 100 || true
  ci_fail "ravemanager::configure_python() changed $CONDA: the shipped environment is not complete"
fi
printf 'ok: nothing changed in %s (%s files and links)\n' "$CONDA" "$(/usr/bin/wc -l <"$RUNNER_TEMP/conda-after.txt" | /usr/bin/tr -d ' ')"

# The standard account's checks write nothing into ExternBin or bin (both
# admin-controlled; Python can't write its byte-code caches there)
items_stamp="$RUNNER_TEMP/before-standard-items"
/usr/bin/touch "$items_stamp"
sleep 1
check_items as_standard
written=$(sudo /usr/bin/find "$RAVE_ROOT/ExternBin" "$RAVE_ROOT/bin" -newer "$items_stamp" -print)
if [ -n "$written" ]; then
  printf '%s\n' "$written" | /usr/bin/head -n 100
  ci_fail "The standard account's checks wrote into $RAVE_ROOT/ExternBin or $RAVE_ROOT/bin"
fi
printf 'ok: the standard account wrote nothing into ExternBin or bin\n'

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
ci_check "ExternBin is gone" test ! -e "$RAVE_ROOT/ExternBin"
ci_check "bin/ is gone" test ! -e "$RAVE_ROOT/bin"
ci_check "RAVE.app is gone" test ! -e /Applications/RAVE.app
ci_check "the rave link is gone" test ! -e "$RAVE_LINK" -a ! -L "$RAVE_LINK"
receipts=$(/usr/sbin/pkgutil --pkgs | /usr/bin/grep '^org[.]rave-ieeg[.]rave' || true)
[ -z "$receipts" ] || ci_fail "Receipts are left: $receipts"
printf 'ok: no receipt is left\n'
