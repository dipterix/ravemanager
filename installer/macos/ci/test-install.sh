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
#   8. the launcher, for each account: `rave launcher` answers and runs on
#      the build's library and R's own, whatever a broken ~/.Rprofile and a
#      personal library hold; a session the launcher starts makes
#      Session-<ID>/ with server.dcf (running), console.log and warnings.txt,
#      and Launcher/launcher.log holds the header of the `rave session new`
#      it ran; `rave session list` shows it, `rave session stop` leaves
#      Status: stopped
#   9. the build record and the shared folder: <build>/UPDATED (root:admin,
#      664, "RAVE installer <BuildId>"); UserPreferences/shared (root:staff,
#      group writable, the inherited staff entry); files a standard account
#      adds under it, which the administrator changes and deletes; each
#      account's snippet folder links to the shared one
#  10. as the administrator, with the network: `rave install r-<small>`
#      warns while another account's launcher runs, and changes UPDATED;
#      `rave install pip-<small>` and `py-<small>` leave numpy and scipy as
#      they were; the standard account's installs and `rave update` are
#      refused, and `sudo rave` is refused (rave never runs under sudo)
#  11. plain R: ravemanager from R's own library, no RAVE library on
#      .libPaths()
#  12. uninstall.sh --yes: R, data/ and profiles/ stay; the rest is gone,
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
SHARED="$RAVE_ROOT/UserPreferences/shared"
# The packages the administrator installs, small and quick. The Python ones
# are pure Python with no dependencies and are not in the shipped LOCK, so an
# install really adds them (and would move numpy or scipy only if the pins
# failed): pyfiglet from PyPI, humanize from conda-forge.
R_PACKAGE=fortunes
PIP_PACKAGE=pyfiglet
PY_PACKAGE=humanize
# The R code that starts a session as the launcher does (its app's R files,
# its supervisor); /tmp, so that every account reads it
SESSION_DRIVER=/tmp/rave-ci-launcher-session.R
trap ci_restore_network EXIT

# as_admin <command>: bash runs the command as the runner's administrator
# account, with every proxy variable on a closed port. pf cannot block this
# account: it keeps the network the runner needs to report to GitHub.
as_admin() {
  /usr/bin/env http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 all_proxy=http://127.0.0.1:9 \
    HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 ALL_PROXY=http://127.0.0.1:9 \
    /bin/bash -c "$1"
}

# as_admin_online <command>: bash runs the command as the runner's
# administrator account, with the network (rave install needs it)
as_admin_online() {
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

# check_staff_folder <path>: owner root, group staff, group writable, and the
# inherited entry for group staff that lets every account change what any
# account adds there (README.md, "Access")
check_staff_folder() {
  local path=$1 mode
  /bin/ls -led "$path"
  [ "$(/usr/bin/stat -f '%Su:%Sg' "$path")" = root:staff ] || return 1
  mode=$(/usr/bin/stat -f '%Sp' "$path")
  [ "${mode:5:1}" = w ] || return 1
  /bin/ls -led "$path" | /usr/bin/grep -Eq 'group:staff allow .*file_inherit,directory_inherit'
}

# check_snippet_link <as_admin or as_standard>: the account's snippet folder
# is a link to the shared one (made by the account's first start)
check_snippet_link() {
  local as=$1 link
  link=$("$as" 'readlink "$HOME/Library/Caches/org.R-project.R/R/raveio/rave-gists-main"') || link=""
  printf '%s: %s\n' "$as" "$link"
  ci_check "the snippet folder of the account links to the shared one ($as)" \
    test "$link" = "$SHARED/data/R/raveio/rave-gists-main"
}

# numpy_scipy: the versions of numpy and scipy in RAVE's Python, as the
# administrator
numpy_scipy() {
  as_admin "$RAVE_LINK run python -c 'import numpy, scipy; print(numpy.__version__, scipy.__version__)'"
}

# is_session_id <text>: the text is a session id (the pattern is
# ravemanager:::session_id_pattern; tests/test-ci.R checks that they agree)
is_session_id() {
  printf '%s\n' "$1" | /usr/bin/grep -Eq '^session-[0-9]{6}-[0-9]{6}-[+-]?[^-]+-[A-Z0-9]{4}$'
}

# session_status <as_admin or as_standard> <id>: the status `rave session
# list` gives the session (tab-separated: id, status, port)
session_status() {
  "$1" "$RAVE_LINK session list" | /usr/bin/awk -F'\t' -v id="$2" '$1 == id { print $2 }'
}

# check_launcher <as_admin or as_standard>: `rave launcher` answers, and runs
# on the build's library and R's own library only, though the account's
# ~/.Rprofile is broken and a personal library is there; then a session that
# the launcher's own code starts (the supervisor runs `rave session new`, then
# `rave --log <Session-ID>/console.log ... start --session <ID>`) has its
# folder, its record and its warnings file, and `rave session stop` ends it.
# The account has no ~/.Rprofile and no personal library before this (a
# fresh runner, a new account); both are removed again.
check_launcher() {
  local as=$1 port=8797 account="" user log out id home dir paths want
  if [ "$as" = as_standard ]; then
    port=8796
    account=$ACCOUNT
  fi
  user=${account:-$(/usr/bin/id -un)}
  log="/tmp/rave-launcher-$as.log"
  ci_step "rave launcher, and a session it starts ($as)"

  "$as" 'printf "%s\n" "stop(\"broken ~/.Rprofile\")" > "$HOME/.Rprofile"; mkdir -p "$HOME/Library/R/arm64/'"$R_MINOR"'/library"'
  ci_start_launcher "$port" "$log" "$account"
  ci_wait_http "$port" 120 "$log"
  ci_check "rave launcher prints its address ($as)" /usr/bin/grep -qF "URL: http://127.0.0.1:$port/" "$log"
  # The launcher's record, while it runs. Launcher/launcher.log gets the
  # launcher's console only from RAVE.app, which CI does not run: CI reads
  # the launcher's own lines and its commands' there.
  ci_check "launcher.dcf holds the launcher's Pid and the port it answers on ($as)" \
    "$as" "/usr/bin/grep -q '^Pid: [0-9]' \"\$HOME/Library/Logs/RAVE/Launcher/launcher.dcf\" && /usr/bin/grep -qx 'Port: $port' \"\$HOME/Library/Logs/RAVE/Launcher/launcher.dcf\""
  want=$("$CI_RSCRIPT" --vanilla -e 'cat(normalizePath(.Library))')
  paths=$("$as" '/usr/bin/sed -n "s/^.* INFO  library paths: //p" "$HOME/Library/Logs/RAVE/Launcher/launcher.log" | /usr/bin/tail -n 1')
  printf 'library paths: %s\n' "$paths"
  ci_check "the launcher runs on the build library and R's own library, whatever ~/.Rprofile and the personal library hold ($as)" \
    test "$paths" = "$RAVE_ROOT/r$R_MINOR/library, $want"
  ci_stop_launcher "$account"
  "$as" 'rm -f "$HOME/.Rprofile"; rmdir "$HOME/Library/R/arm64/'"$R_MINOR"'/library" 2>/dev/null || true'

  out=$("$as" "$RAVE_LINK run Rscript --vanilla $SESSION_DRIVER $RAVE_ROOT/r$R_MINOR") ||
    ci_fail "the launcher could not start a session ($as)"
  printf '%s\n' "$out"
  id=$(printf '%s\n' "$out" | /usr/bin/sed -n 's/^session: //p' | /usr/bin/tail -n 1)
  ci_check "rave session new gave a session id ($as)" is_session_id "$id"
  home=$("$as" 'printf %s "$HOME"')
  dir="$home/Library/Logs/RAVE/Session-${id#session-}"
  ci_check "the launcher started the session: server.dcf says running ($as)" \
    "$as" "/usr/bin/grep -qx 'Status: running' '$dir/server.dcf'"
  ci_check "the session has console.log, with the start command ($as)" \
    "$as" "/usr/bin/grep -qF 'start --session $id --host 127.0.0.1 --port' '$dir/console.log'"
  ci_check "the session has warnings.txt ($as)" "$as" "test -f '$dir/warnings.txt'"
  # The supervisor's commands write into the launcher's one log (`rave --log
  # <launcher.log> [--profile <p>] session new`), each with its header
  ci_check "launcher.log holds the header of rave session new ($as)" \
    "$as" "/usr/bin/grep -Eq '^# command: rave (.* )?session new\$' \"\$HOME/Library/Logs/RAVE/Launcher/launcher.log\""
  ci_check "rave session list shows the session running ($as)" test "$(session_status "$as" "$id")" = running

  "$as" "$RAVE_LINK session stop $id"
  ci_check "rave session stop leaves Status: stopped ($as)" \
    "$as" "/usr/bin/grep -qx 'Status: stopped' '$dir/server.dcf'"
  sleep 3
  ci_check "no process of the session is left ($as)" test -z "$(/usr/bin/pgrep -u "$user" -f 'rave-pkg-start:' || true)"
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

ci_step "After the pkg install: the shared folder and the build record"
UPDATED="$RAVE_ROOT/r$R_MINOR/UPDATED"
ci_check "UserPreferences/shared is root:staff, group writable, with the inherited staff entry" check_staff_folder "$SHARED"
ci_check "a folder inside it is root:staff, group writable, with the inherited staff entry" check_staff_folder "$SHARED/data"
/bin/cat "$UPDATED"
ci_check "UPDATED is root:admin with mode 664" test "$(/usr/bin/stat -f '%Su:%Sg %Lp' "$UPDATED")" = "root:admin 664"
ci_check "UPDATED holds Change: RAVE installer $BUILD_ID" /usr/bin/grep -qx "Change: RAVE installer $BUILD_ID" "$UPDATED"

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

# A session as the launcher starts it: the app's R files, its context and
# supervisor, as the launcher page uses them (the page itself needs a browser)
/bin/cat >"$SESSION_DRIVER" <<'RCODE'
build <- commandArgs(TRUE)[[1]]
app <- system.file("launcher", package = "ravemanager")
env <- new.env(parent = globalenv())
for (file in sort(list.files(file.path(app, "R"), pattern = "[.]R$", full.names = TRUE))) {
  sys.source(file, envir = env)
}
options(browser = function(url) cat("opened:", url, "\n"))
ctx <- env$new_launcher_context(build = build)
# A new session on localhost and a random port, as the start dialog's defaults
notice <- env$apps_start_session(ctx, NULL)
cat("notice: ", notice$type, " ", notice$text, "\n", sep = "")
# The session this start makes (the task's own id, set once `rave session new` ends)
task <- ctx$supervisor$tasks[[1]]
deadline <- Sys.time() + 300
while (length(ctx$supervisor$tasks) > 0L && Sys.time() < deadline) {
  env$supervisor_tick(ctx$supervisor)
  Sys.sleep(0.5)
}
cat("session: ", task$id, "\n", sep = "")
cat("message: ", ctx$message$type, " ", ctx$message$text, "\n", sep = "")
RCODE
/bin/chmod 644 "$SESSION_DRIVER"

check_launcher as_admin
check_launcher as_standard

ci_step "Snippet folders link to the shared one"
check_snippet_link as_admin
check_snippet_link as_standard

ci_step "Files a standard account adds to the shared folder"
ci_check "the standard account adds files under R/rpyANTs and R/raveio" as_standard \
  "/bin/mkdir -p '$SHARED/data/R/rpyANTs/ci-added' '$SHARED/data/R/raveio/ci-added' && printf standard >'$SHARED/data/R/rpyANTs/ci-added/file.txt' && printf standard >'$SHARED/data/R/raveio/ci-added/file.txt'"
ci_check "the administrator changes the standard account's files" as_admin \
  "printf admin >>'$SHARED/data/R/rpyANTs/ci-added/file.txt' && printf admin >>'$SHARED/data/R/raveio/ci-added/file.txt' && /usr/bin/touch '$SHARED/data/R/raveio/ci-added/by-admin.txt'"
ci_check "the administrator deletes the standard account's files" as_admin \
  "/bin/rm -r '$SHARED/data/R/rpyANTs/ci-added' '$SHARED/data/R/raveio/ci-added'"

ci_step "Changing RAVE's packages, as the standard account and as the administrator"
ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK update"
ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK install r-$R_PACKAGE"
ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK install py-$PY_PACKAGE"
ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK install pip-$PIP_PACKAGE"
ci_expect_refusal "doesn't run under sudo" sudo "$RAVE_LINK" update
ci_expect_refusal "doesn't run under sudo" sudo "$RAVE_LINK" install "r-$R_PACKAGE"

# No RAVE session of this build runs now (rave install refuses while one
# does), and the standard account's launcher does run: the install warns
launcher_log="/tmp/rave-launcher-install-$ACCOUNT.log"
ci_start_launcher 8796 "$launcher_log" "$ACCOUNT"
ci_wait_http 8796 120 "$launcher_log"
updated_before=$(/bin/cat "$UPDATED")
sleep 2
install_log="$RUNNER_TEMP/rave-install-r.log"
as_admin_online "$RAVE_LINK install r-$R_PACKAGE" >"$install_log" 2>&1 || {
  /bin/cat "$install_log"
  ci_fail "rave install r-$R_PACKAGE failed"
}
/bin/cat "$install_log"
ci_check "rave install warns that RAVE.app is open in another account" \
  /usr/bin/grep -qF "RAVE.app is open in other accounts ($ACCOUNT)" "$install_log"
ci_stop_launcher "$ACCOUNT"
updated_after=$(/bin/cat "$UPDATED")
printf '%s\n' "$updated_after"
ci_check "UPDATED changed after rave install r-$R_PACKAGE" test "$updated_after" != "$updated_before"
ci_check "UPDATED says rave install r-$R_PACKAGE" /usr/bin/grep -qx "Change: rave install r-$R_PACKAGE" "$UPDATED"
ci_check "UpdatedBy is the administrator" /usr/bin/grep -qx "UpdatedBy: $(/usr/bin/id -un)" "$UPDATED"
ci_check "UPDATED is still group writable" test "$(/usr/bin/stat -f '%Sp' "$UPDATED" | /usr/bin/cut -c6)" = w

# Python packages: numpy and scipy keep their versions
in_lock=$(/usr/bin/grep -Eix "Package: ($PIP_PACKAGE|$PY_PACKAGE)" "$CONDA/LOCK" || true)
ci_check "the pip and conda test packages are not in the LOCK" test -z "$in_lock"
pins_before=$(numpy_scipy)
printf 'numpy and scipy: %s\n' "$pins_before"
as_admin_online "$RAVE_LINK install pip-$PIP_PACKAGE" || ci_fail "rave install pip-$PIP_PACKAGE failed"
ci_check "rave install pip-$PIP_PACKAGE leaves numpy and scipy as they were" test "$(numpy_scipy)" = "$pins_before"
ci_check "pip-$PIP_PACKAGE can be imported" as_admin "$RAVE_LINK run python -c 'import $PIP_PACKAGE'"
as_admin_online "$RAVE_LINK install py-$PY_PACKAGE" || ci_fail "rave install py-$PY_PACKAGE failed"
ci_check "rave install py-$PY_PACKAGE leaves numpy and scipy as they were" test "$(numpy_scipy)" = "$pins_before"
ci_check "py-$PY_PACKAGE can be imported" as_admin "$RAVE_LINK run python -c 'import $PY_PACKAGE'"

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
