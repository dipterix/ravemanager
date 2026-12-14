#!/bin/bash

# CI job test-replace (.github/workflows/macos-installer.yaml), on a fresh
# runner: a new build of the same R minor replaces the installed one.
# Usage: test-replace.sh <pkg of build B> <pkg of build B+1> <B> <B+1>
#   1. install B; an administrator edits paths/data in rave.dcf, and files
#      appear in B's library (as `rave update` would change it), in RAVE's
#      Python environment (as pip would add a package) and in Node.js
#   2. install B+1
#   3. BUILD says B+1; the added files are gone, and so are the folders moved
#      aside (.replaced-r<x.y>, ExternBin/.replaced-conda and
#      ExternBin/.replaced-nodejs); Python and Node.js work; rave.dcf keeps
#      the edit; RAVE starts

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
site=$(/bin/ls -d "$RAVE_ROOT"/ExternBin/conda/envs/rave-rpymat-conda-env/lib/python3.*/site-packages 2>/dev/null |
  /usr/bin/head -n 1) || true
[ -d "$site" ] || ci_fail "RAVE's Python environment has no site-packages folder"
sudo /usr/bin/touch "$site/added-by-test-replace.py"
sudo /usr/bin/touch "$RAVE_ROOT/ExternBin/nodejs/added-by-test-replace.txt"

ci_step "Install build $BUILD_NEXT over it"
log_lines=$(sudo /usr/bin/wc -l /var/log/install.log | /usr/bin/awk '{print $1}')
ci_install "$PKG_NEXT"
# The heaviest install (the old Python and Node.js are moved aside and
# deleted): each RAVE script in its part of the install log, under 5 minutes
replace_install="$RUNNER_TEMP/install-replace.log"
sudo /usr/bin/tail -n +"$((log_lines + 1))" /var/log/install.log >"$replace_install"
ci_check_durations "$replace_install" 7 300
ci_check "BUILD says $BUILD_NEXT" test "$(ci_build_fact BuildId)" = "$BUILD_NEXT"
ci_check "the file added to the old library is gone" test ! -e "$build/library/added-by-test-replace.txt"
ci_check ".replaced-r$R_MINOR is gone" test ! -e "$RAVE_ROOT/.replaced-r$R_MINOR"
ci_check "the file added to Python is gone" test ! -e "$site/added-by-test-replace.py"
ci_check "the file added to Node.js is gone" test ! -e "$RAVE_ROOT/ExternBin/nodejs/added-by-test-replace.txt"
leftovers=$(/usr/bin/find "$RAVE_ROOT" "$RAVE_ROOT/ExternBin" -maxdepth 1 -name '.replaced-*')
[ -z "$leftovers" ] || ci_fail "Folders moved aside are left: $leftovers"
printf 'ok: no folder moved aside is left\n'
ci_check "Python for RAVE works" "$RAVE_LINK" configure python
ci_check "Node.js runs" "$RAVE_LINK" run node --version
ci_check "rave.dcf keeps the administrator's paths/data" /usr/bin/grep -qx "paths/data: $data" "$RAVE_ROOT/profiles/rave.dcf"

ci_step "RAVE starts"
ci_start 8799 "$RUNNER_TEMP/rave-start-replaced.log"
ci_wait_http 8799 180 "$RUNNER_TEMP/rave-start-replaced.log"
ci_stop
