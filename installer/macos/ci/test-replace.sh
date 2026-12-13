#!/bin/bash

# CI job test-replace (.github/workflows/macos-installer.yaml), on a fresh
# runner: a new build of the same R minor replaces the installed one.
# Usage: test-replace.sh <pkg of build B> <pkg of build B+1> <B> <B+1>
#   1. install B; an administrator edits paths/data in rave.dcf, and a file
#      appears in B's library (as `rave update` would change it)
#   2. install B+1
#   3. BUILD says B+1, the file is gone, and so is .replaced-r<x.y>; rave.dcf
#      keeps the edit; RAVE starts

set -euo pipefail
here=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
source "$here/lib.sh"
ci_require_runner

PKG_B=$1
PKG_NEXT=$2
BUILD_B=$3
BUILD_NEXT=$4

ci_step "Install build $BUILD_B"
ci_install "$PKG_B"
R_MINOR=$(ci_build_fact RMinor)
ci_check "build $BUILD_B is installed" test "$(ci_build_fact BuildId)" = "$BUILD_B"
build="$RAVE_ROOT/r$R_MINOR"

ci_step "An administrator's changes"
data=/Users/Shared/rave-replace-test-data
sudo /bin/mkdir -p "$data"
sudo /usr/bin/sed -i '' "s|^paths/data:.*\$|paths/data: $data|" "$RAVE_ROOT/profiles/rave.dcf"
ci_check "rave.dcf has the new paths/data" /usr/bin/grep -qx "paths/data: $data" "$RAVE_ROOT/profiles/rave.dcf"
sudo /usr/bin/touch "$build/library/added-by-test-replace.txt"

ci_step "Install build $BUILD_NEXT over it"
ci_install "$PKG_NEXT"
ci_check "BUILD says $BUILD_NEXT" test "$(ci_build_fact BuildId)" = "$BUILD_NEXT"
ci_check "the file added to the old library is gone" test ! -e "$build/library/added-by-test-replace.txt"
ci_check ".replaced-r$R_MINOR is gone" test ! -e "$RAVE_ROOT/.replaced-r$R_MINOR"
ci_check "rave.dcf keeps the administrator's paths/data" /usr/bin/grep -qx "paths/data: $data" "$RAVE_ROOT/profiles/rave.dcf"

ci_step "RAVE starts"
ci_start 8799 "$RUNNER_TEMP/rave-start-replaced.log"
ci_wait_http 8799 180 "$RUNNER_TEMP/rave-start-replaced.log"
ci_stop
