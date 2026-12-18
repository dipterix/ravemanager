#!/bin/bash

# CI job test-other-r (.github/workflows/macos-installer.yaml), on a fresh
# runner where setup-r installed R of another minor than the build's.
# Usage: test-other-r.sh <pkg> <build id>
# The Installer app warns about another R minor first; a silent install goes
# ahead. Afterwards R is the build's minor, and rave works.
# The install unticks the three optional items, Python for RAVE, Node.js and
# Caddy (a choice changes file), so this job also checks RAVE without them: no
# ExternBin/conda, ExternBin/nodejs or ExternBin/caddy; RAVE's bin folder
# holds only rave, R,
# Rscript and pandoc; `rave run node` finds the runner's own node; `rave
# configure python` says Python isn't installed; rave start still answers.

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

ci_step "Install, without Python for RAVE, Node.js and Caddy"
choices="$RUNNER_TEMP/rave-choices.xml"
ci_untick "$choices" org.rave-ieeg.rave.python org.rave-ieeg.rave.nodejs org.rave-ieeg.rave.caddy
/bin/cat "$choices"
ci_install "$PKG" "$choices"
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
if printf '%s\n' "$version" | /usr/bin/grep -Eq "^(Python .*[(]RAVE's environment[)]|Node[.]js )"; then
  ci_fail "rave --version names Python or Node.js, which this install left out"
fi
printf 'ok: rave --version names neither Python nor Node.js\n'

ci_step "RAVE without Python and Node.js"
ci_check "no Python" test ! -e "$RAVE_ROOT/ExternBin/conda"
ci_check "no Node.js" test ! -e "$RAVE_ROOT/ExternBin/nodejs"
ci_check "no Caddy" test ! -e "$RAVE_ROOT/ExternBin/caddy"
ci_bin_links "R Rscript pandoc rave"
# Without RAVE's node, rave run finds the Mac's own one, if there is one
if own_node=$(command -v node); then
  node=$("$RAVE_LINK" run node -p process.execPath) || ci_fail "rave run node failed, with $own_node on PATH"
  case $node in
    "$RAVE_ROOT"/*) ci_fail "rave run node runs $node, under $RAVE_ROOT" ;;
  esac
  printf "ok: rave run node runs the runner's own node, %s\n" "$node"
else
  ci_expect_refusal "rave run: node: command not found" "$RAVE_LINK" run node --version
fi
ci_expect_refusal "Python for RAVE isn't installed" "$RAVE_LINK" configure python

ci_step "rave start, without Python and Node.js"
ci_start 8799 "$RUNNER_TEMP/rave-start-other-r.log"
ci_wait_http 8799 180 "$RUNNER_TEMP/rave-start-other-r.log"
ci_stop
