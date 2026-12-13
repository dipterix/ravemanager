#!/bin/bash

# CI job test-other-r (.github/workflows/macos-installer.yaml), on a fresh
# runner where setup-r installed R of another minor than the build's.
# Usage: test-other-r.sh <pkg> <build id>
# The Installer app warns about another R minor first; a silent install goes
# ahead. Afterwards R is the build's minor, and rave works.

set -euo pipefail
here=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
source "$here/lib.sh"
ci_require_runner

PKG=$1
BUILD_ID=$2

ci_step "The R installed before"
before=$("$CI_RSCRIPT" -e 'cat(R.version$major, ".", R.version$minor, sep = "")')
printf 'R %s\n' "$before"

ci_step "Install"
ci_install "$PKG"
R_MINOR=$(ci_build_fact RMinor)
case $before in
  "$R_MINOR".*) ci_fail "R $before was already the build's minor ($R_MINOR): this job tests nothing" ;;
esac

ci_step "R and rave afterwards"
after=$("$CI_RSCRIPT" -e 'cat(R.version$major, ".", R.version$minor, sep = "")')
printf 'R %s\n' "$after"
case $after in
  "$R_MINOR".*) printf 'ok: R is %s.x now\n' "$R_MINOR" ;;
  *) ci_fail "R is $after after the install, not $R_MINOR.x" ;;
esac
version=$("$RAVE_LINK" --version)
printf '%s\n' "$version"
case $version in
  *"RAVE installer build $BUILD_ID "*) printf 'ok: rave --version names build %s\n' "$BUILD_ID" ;;
  *) ci_fail "rave --version does not name build $BUILD_ID" ;;
esac
