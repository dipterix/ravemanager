#!/bin/bash

# Stage notarize of the RAVE installer build (installer/macos/build.sh runs it).
#
# Sends the signed pkg that stage pkg made to Apple's notary service
# (xcrun notarytool submit --output-format json) and polls
# xcrun notarytool info <id> until Apple answers (up to 2 hours, tolerating up
# to 10 consecutive transient failures, RAVE_BUILD_RETRY_WAIT seconds apart,
# default 30), saves Apple's log of the submission as
# $BUILD/logs/notary-<submission id>.json and prints it,
# then staples Apple's ticket to the pkg (xcrun stapler staple, then
# stapler validate), and asks Gatekeeper (spctl --assess --type install),
# which must accept the pkg as a notarized Developer ID one.
# Credentials, either:
#   RAVE_NOTARY_PROFILE  a notarytool profile (xcrun notarytool
#                        store-credentials), looked up in RAVE_SIGN_KEYCHAIN
#   RAVE_NOTARY_KEY, RAVE_NOTARY_KEY_ID, RAVE_NOTARY_ISSUER
#                        an App Store Connect API key: its .p8 file, its id
#                        and its issuer
# xcrun runs with the HOME of the account that runs build.sh
# (RAVE_BUILD_USER_HOME), where notarytool finds that account's keychains.
# stapler staple is tried up to 5 times, RAVE_BUILD_RETRY_WAIT seconds
# (default 30) times the tries so far apart: Apple's ticket can take a while
# to be ready after Apple accepts the submission.
# With --no-notarize or --no-sign it sends nothing. Stapling changes the pkg,
# so it records the stapled pkg's SHA-256 and size (StapledSHA256,
# StapledBytes), with Notarized and NotaryId, in $BUILD/state/notarize.dcf.
# For tests, RAVE_BUILD_XCRUN and RAVE_BUILD_SPCTL replace xcrun and spctl.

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
XCRUN=${RAVE_BUILD_XCRUN:-/usr/bin/xcrun}
SPCTL=${RAVE_BUILD_SPCTL:-/usr/sbin/spctl}
# The steps' own HOME ($BUILD/home) has no keychains
APPLE_HOME=${RAVE_BUILD_USER_HOME:-$HOME}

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

# record <Notarized> [<NotaryId> <StapledSHA256> <StapledBytes>]
record() {
  rcall '
args <- commandArgs(TRUE)
fields <- list(Notarized = args[[1]])
if (length(args) == 4L) fields <- c(fields, list(NotaryId = args[[2]], StapledSHA256 = args[[3]], StapledBytes = args[[4]]))
build_state_write(Sys.getenv("RAVE_BUILD_DIR"), "notarize", fields)
' "$@" || fail "Cannot record the notarization in $BUILD/state/notarize.dcf"
}

/bin/rm -f -- "$BUILD/state/notarize.dcf"

if [ "${RAVE_BUILD_NOTARIZE:-}" != true ]; then
  echo "Not notarizing: the build runs with --no-notarize."
  record false
  exit 0
fi
if [ "${RAVE_BUILD_SIGN:-}" != true ]; then
  echo "Not notarizing: the build runs with --no-sign."
  record false
  exit 0
fi

PKG=$(fact Pkg)
[ -n "$PKG" ] || fail "The build has no pkg yet: run stage pkg first."
PKG_PATH="$BUILD/$PKG"
[ -f "$PKG_PATH" ] || fail "The pkg is missing ($PKG_PATH): run stage pkg again."
[ "$(fact PkgSigned)" = true ] ||
  fail "The pkg was built with --no-sign: run stage pkg again without --no-sign, or build with --no-notarize."
[ "$(fact SignIdentity)" != - ] ||
  fail "Stage sign signed the roots ad hoc (RAVE_SIGN_APP=-), which Apple does not notarize: run stage sign with a Developer ID Application identity, then stages check and pkg again."

AUTH=()
if [ -n "${RAVE_NOTARY_PROFILE:-}" ]; then
  AUTH=(--keychain-profile "$RAVE_NOTARY_PROFILE")
  if [ -n "${RAVE_SIGN_KEYCHAIN:-}" ]; then
    AUTH+=(--keychain "$RAVE_SIGN_KEYCHAIN")
  fi
elif [ -n "${RAVE_NOTARY_KEY:-}" ] && [ -n "${RAVE_NOTARY_KEY_ID:-}" ] && [ -n "${RAVE_NOTARY_ISSUER:-}" ]; then
  AUTH=(--key "$RAVE_NOTARY_KEY" --key-id "$RAVE_NOTARY_KEY_ID" --issuer "$RAVE_NOTARY_ISSUER")
else
  fail "Set RAVE_NOTARY_PROFILE to a notarytool profile (xcrun notarytool store-credentials), or RAVE_NOTARY_KEY, RAVE_NOTARY_KEY_ID and RAVE_NOTARY_ISSUER to an App Store Connect API key, or build with --no-notarize."
fi

work="${TMPDIR:-/tmp}/rave-notarize"
/bin/rm -rf -- "$work"
/bin/mkdir -p "$work" || fail "Cannot create $work"

# A field of a JSON file ("" when it has none; plutil prints parse errors to
# stdout, so emit output only when plutil exits 0)
json_field() {
  local out
  [ -s "$1" ] || return 0
  out=$(/usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null) || return 0
  printf '%s\n' "$out"
}

echo "== notarytool submit $PKG_PATH"
HOME=$APPLE_HOME "$XCRUN" notarytool submit "$PKG_PATH" "${AUTH[@]}" --output-format json \
  >"$work/submit.json"
submit_status=$?
/bin/cat "$work/submit.json"
echo
id=$(json_field "$work/submit.json" id)
[ -n "$id" ] || fail "notarytool submit gave no submission id (exit status $submit_status); its output is in the log above."
echo "Submission id: $id"

poll_wait=${RAVE_BUILD_RETRY_WAIT:-30}
case $poll_wait in
  '' | *[!0-9]*) poll_wait=30 ;;
esac
deadline=$(($(/bin/date +%s) + 7200))
max_errors=10
errors=0
status=""
echo "== notarytool info $id (polling up to 2h)"
while :; do
  if HOME=$APPLE_HOME "$XCRUN" notarytool info "$id" "${AUTH[@]}" --output-format json \
    >"$work/info.json"; then
    status=$(json_field "$work/info.json" status)
    case "$status" in
      'In Progress')
        errors=0
        echo "Submission $id: In Progress (checking again in ${poll_wait}s)"
        ;;
      '')
        errors=$((errors + 1))
        [ "$errors" -lt "$max_errors" ] ||
          fail "notarytool info returned no status $max_errors times in a row for submission $id; check it later with: xcrun notarytool info $id"
        echo "notarytool info returned no status for submission $id (failure $errors of $max_errors); trying again in ${poll_wait}s." >&2
        ;;
      *)
        errors=0
        /bin/cat "$work/info.json"
        echo
        break
        ;;
    esac
  else
    info_status=$?
    errors=$((errors + 1))
    [ "$errors" -lt "$max_errors" ] ||
      fail "notarytool info failed $max_errors times in a row for submission $id (last exit status $info_status); check it later with: xcrun notarytool info $id"
    echo "notarytool info failed for submission $id (exit status $info_status, failure $errors of $max_errors); trying again in ${poll_wait}s." >&2
  fi
  [ "$(/bin/date +%s)" -lt "$deadline" ] ||
    fail "Timed out waiting 2h for Apple's notary service on submission $id (last status: ${status:-unknown}); check it later with: xcrun notarytool info $id"
  [ "$poll_wait" -eq 0 ] || /bin/sleep "$poll_wait"
done

notary_log="$BUILD/logs/notary-$id.json"
echo "== notarytool log $id"
if HOME=$APPLE_HOME "$XCRUN" notarytool log "$id" "${AUTH[@]}" "$notary_log"; then
  /bin/cat "$notary_log"
  echo
else
  echo "notarytool log could not fetch Apple's log of submission $id."
fi
[ "$status" = Accepted ] ||
  fail "Apple's notary service answered $status for submission $id; Apple's log of it: $notary_log"

echo "== stapler"
tries=5
attempt=1
until HOME=$APPLE_HOME "$XCRUN" stapler staple "$PKG_PATH"; do
  [ "$attempt" -lt "$tries" ] ||
    fail "stapler staple failed $tries times on $PKG_PATH, although Apple accepted submission $id; Apple's ticket may not be ready yet: run stage notarize again later."
  attempt=$((attempt + 1))
  echo "stapler staple failed; trying again ($attempt of $tries)."
  retry_pause "$attempt"
done
HOME=$APPLE_HOME "$XCRUN" stapler validate "$PKG_PATH" || fail "stapler validate failed on $PKG_PATH"

echo "== spctl --assess --type install"
gatekeeper=$("$SPCTL" --assess --type install -vv "$PKG_PATH" 2>&1)
gatekeeper_status=$?
printf '%s\n' "$gatekeeper"
if [ "$gatekeeper_status" -ne 0 ] ||
  ! printf '%s\n' "$gatekeeper" | /usr/bin/grep -q ': accepted$' ||
  ! printf '%s\n' "$gatekeeper" | /usr/bin/grep -q '^source=Notarized Developer ID$'; then
  fail "Gatekeeper does not accept $PKG_PATH as a notarized Developer ID pkg (spctl --assess --type install)."
fi

sha=$(/usr/bin/shasum -a 256 "$PKG_PATH" | /usr/bin/cut -c 1-64) || fail "Cannot hash $PKG_PATH"
bytes=$(/usr/bin/stat -f %z "$PKG_PATH") || fail "Cannot read the size of $PKG_PATH"
record true "$id" "$sha" "$bytes"
echo "Notarized $PKG_PATH (submission $id), stapled: $bytes bytes, SHA-256 $sha"
