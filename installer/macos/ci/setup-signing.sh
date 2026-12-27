#!/bin/bash

# CI jobs macos-build and macos-notarize (.github/workflows/installer.yaml): the
# signing or the notary credentials, from the repository's secrets, for
# build.sh.
# Usage: setup-signing.sh <sign or notarize>
#   sign      (job macos-build) reads, from the workflow's env:
#               MACOS_DEVID_APP_P12, MACOS_DEVID_INSTALLER_P12  base64 of the
#                 .p12 exports of the Developer ID Application and Installer
#                 certificates, each with its private key
#               MACOS_P12_PASSWORD  the password of both .p12 files
#             Makes a temporary keychain with both identities (and Apple's
#             Developer ID intermediate certificates), puts it first in the
#             account's keychain search list, and adds RAVE_SIGN_APP,
#             RAVE_SIGN_INSTALLER and RAVE_SIGN_KEYCHAIN to $GITHUB_ENV.
#   notarize  (job macos-notarize, after every test passed) reads NOTARY_KEY_P8,
#             NOTARY_KEY_ID and NOTARY_ISSUER_ID: an App Store Connect API
#             key (the text of its .p8 file, its key id, its issuer id).
#             Writes the key to $RUNNER_TEMP/rave-notary, and adds
#             RAVE_NOTARY_KEY, RAVE_NOTARY_KEY_ID and RAVE_NOTARY_ISSUER to
#             $GITHUB_ENV.

set -euo pipefail
here=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
source "$here/lib.sh"
ci_require_runner

MODE=${1:-}
case $MODE in
  sign | notarize) ;;
  *) ci_fail "Usage: setup-signing.sh <sign or notarize> (got: $MODE)" ;;
esac
need() {
  local name
  for name in "$@"; do
    [ -n "${!name:-}" ] ||
      ci_fail "The repository secret $name is not set (Settings, Secrets and variables, Actions)"
  done
}

if [ "$MODE" = notarize ]; then
  need NOTARY_KEY_P8 NOTARY_KEY_ID NOTARY_ISSUER_ID
  ci_step "The App Store Connect API key, to notarize"
  key="$RUNNER_TEMP/rave-notary/AuthKey_$NOTARY_KEY_ID.p8"
  /bin/mkdir -p "$(/usr/bin/dirname "$key")"
  printf '%s\n' "$NOTARY_KEY_P8" >"$key"
  /usr/bin/grep -q 'BEGIN PRIVATE KEY' "$key" || ci_fail "NOTARY_KEY_P8 is not the text of a .p8 file"
  {
    printf 'RAVE_NOTARY_KEY=%s\n' "$key"
    printf 'RAVE_NOTARY_KEY_ID=%s\n' "$NOTARY_KEY_ID"
    printf 'RAVE_NOTARY_ISSUER=%s\n' "$NOTARY_ISSUER_ID"
  } >>"$GITHUB_ENV"
  printf 'Notarizing with API key %s\n' "$NOTARY_KEY_ID"
  exit 0
fi

need MACOS_DEVID_APP_P12 MACOS_DEVID_INSTALLER_P12 MACOS_P12_PASSWORD

ci_step "A temporary keychain with the Developer ID identities"
keychain="$RUNNER_TEMP/rave-signing.keychain-db"
password=$(/usr/bin/openssl rand -hex 24)
printf '::add-mask::%s\n' "$password"
/usr/bin/security create-keychain -p "$password" "$keychain"
/usr/bin/security set-keychain-settings -lut 21600 "$keychain"
/usr/bin/security unlock-keychain -p "$password" "$keychain"
for part in APP INSTALLER; do
  p12="$RUNNER_TEMP/rave-$part.p12"
  var="MACOS_DEVID_${part}_P12"
  printf '%s' "${!var}" | /usr/bin/base64 --decode >"$p12" || ci_fail "$var is not base64"
  /usr/bin/security import "$p12" -k "$keychain" -f pkcs12 -P "$MACOS_P12_PASSWORD" \
    -T /usr/bin/codesign -T /usr/bin/productbuild ||
    ci_fail "security cannot import $var (wrong MACOS_P12_PASSWORD?)"
  /bin/rm -f -- "$p12"
done
# The intermediate certificates that make the identities valid, when the
# .p12 files lack them
for ca in DeveloperIDG2CA DeveloperIDCA; do
  if /usr/bin/curl --fail --silent --show-error --location --retry 3 --output "$RUNNER_TEMP/$ca.cer" \
    "https://www.apple.com/certificateauthority/$ca.cer"; then
    /usr/bin/security import "$RUNNER_TEMP/$ca.cer" -k "$keychain" >/dev/null 2>&1 || true
  fi
done
/usr/bin/security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
# This keychain first in the search list, then the account's own
existing=()
while IFS= read -r line; do
  line=$(printf '%s' "$line" | /usr/bin/sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')
  if [ -n "$line" ]; then
    existing+=("$line")
  fi
done < <(/usr/bin/security list-keychains -d user)
/usr/bin/security list-keychains -d user -s "$keychain" ${existing[@]+"${existing[@]}"}

identities=$(/usr/bin/security find-identity -v "$keychain")
printf '%s\n' "$identities"
app=$(ci_identity_name "Developer ID Application" "$identities")
installer=$(ci_identity_name "Developer ID Installer" "$identities")
[ -n "$app" ] || ci_fail "MACOS_DEVID_APP_P12 gives no valid Developer ID Application identity"
[ -n "$installer" ] || ci_fail "MACOS_DEVID_INSTALLER_P12 gives no valid Developer ID Installer identity"
{
  printf 'RAVE_SIGN_APP=%s\n' "$app"
  printf 'RAVE_SIGN_INSTALLER=%s\n' "$installer"
  printf 'RAVE_SIGN_KEYCHAIN=%s\n' "$keychain"
} >>"$GITHUB_ENV"
printf 'Signing with: %s; %s\n' "$app" "$installer"
