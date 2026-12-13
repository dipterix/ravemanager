#!/bin/bash

# CI job test-official-rave (.github/workflows/macos-installer.yaml), on a
# fresh runner where setup-r installed the build's R version: a Mac with a
# RAVE installed the official way keeps it when the pkg is installed.
# Usage: test-official-rave.sh <pkg>
#   1. ravemanager and praise go into R's default personal library (as
#      ravemanager::install() puts RAVE there), and files into R's settings
#      folder and ~/rave_data
#   2. install the pkg
#   3. those files are unchanged, the personal library is still first on
#      plain R's .libPaths(), and praise loads from it

set -euo pipefail
here=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
source "$here/lib.sh"
ci_require_runner

PKG=$1
# R's default personal library, as on a user's Mac (setup-r sets another)
unset R_LIBS_USER R_LIBS

ci_step "The official RAVE's files"
lib=$("$CI_RSCRIPT" -e 'cat(path.expand(Sys.getenv("R_LIBS_USER")))')
/bin/mkdir -p "$lib"
LIB=$lib "$CI_RSCRIPT" -e 'install.packages(c("ravemanager", "praise"), lib = Sys.getenv("LIB"), repos = c(rave = "https://rave-ieeg.r-universe.dev", CRAN = "https://cloud.r-project.org"))'
settings="$HOME/Library/Preferences/org.R-project.R/R/raveio"
/bin/mkdir -p "$settings" "$HOME/rave_data/data_dir/demo"
printf 'data_dir: %s\n' "$HOME/rave_data/data_dir" >"$settings/settings.yaml"
printf 'subject\n' >"$HOME/rave_data/data_dir/demo/note.txt"
snapshot() {
  /usr/bin/find "$lib" "$HOME/Library/Preferences/org.R-project.R" "$HOME/rave_data" -type f -print0 |
    /usr/bin/xargs -0 /usr/bin/shasum -a 256 | LC_ALL=C /usr/bin/sort
}
before=$(snapshot)
first_before=$("$CI_RSCRIPT" -e 'cat(.libPaths()[[1]])')
printf 'Personal library: %s (%s files)\n' "$first_before" "$(printf '%s\n' "$before" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
ci_check "the personal library is first" test "$first_before" = "$(cd -P -- "$lib" && pwd -P)"

ci_step "Install the pkg"
ci_install "$PKG"

ci_step "The official RAVE afterwards"
after=$(snapshot)
if [ "$before" != "$after" ]; then
  /usr/bin/diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") || true
  ci_fail "Installing the pkg changed the personal library, R's settings folder or ~/rave_data"
fi
printf 'ok: the personal library, the settings and ~/rave_data are unchanged\n'
ci_check "the personal library is still first" test "$("$CI_RSCRIPT" -e 'cat(.libPaths()[[1]])')" = "$first_before"
praise=$("$CI_RSCRIPT" -e 'library(praise); cat(dirname(find.package("praise")))')
ci_check "praise loads from the personal library" test "$praise" = "$first_before"
