#!/bin/bash

# Stage app of the RAVE installer build (installer/macos/build.sh runs it).
#
# Builds roots/app/RAVE.app, the app component's payload:
#   - osacompile -s makes a stay-open applet from app/RAVE.applescript
#   - app/rave-app.sh goes into Contents/Resources (mode 755)
#   - RAVE's logo, installer/rave-logo.icns, is the icon: it goes into
#     Contents/Resources as RAVE.icns, CFBundleIconFile names it, and
#     osacompile's own icon (applet.icns, and Assets.car, which
#     CFBundleIconName would pick first) is removed with CFBundleIconName
#   - plutil sets CFBundleIdentifier org.rave-ieeg.RAVE, CFBundleName and
#     CFBundleDisplayName RAVE, CFBundleShortVersionString and CFBundleVersion
#     the build id, and LSMinimumSystemVersion the R pkg's minimum macOS
#     (MinMacOS, recorded by stage r)
#   - the app is signed ad hoc, so it runs as built; stage sign signs it again
#     with the Developer ID
# The app is assembled in this stage's temporary folder, outside the build
# folder, and replaces roots/app/RAVE.app only when it is complete. It
# downloads nothing and records nothing.

set -u
set -o pipefail
unset CDPATH

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

[ -n "${RAVE_BUILD_DIR:-}" ] || fail "Run this step through installer/macos/build.sh."
BUILD=$RAVE_BUILD_DIR
SOURCE="$RAVE_BUILD_INSTALLER/app"
ICON="$RAVE_BUILD_CHECKOUT/installer/rave-logo.icns"
ID=org.rave-ieeg.RAVE

MIN_MACOS=$(/usr/bin/sed -n 's/^MinMacOS:[[:space:]]*//p' "$BUILD/state/r.dcf" 2>/dev/null |
  /usr/bin/head -n 1 | /usr/bin/tr -d '[:space:]')
[ -n "$MIN_MACOS" ] || fail "The build has no MinMacOS yet: run stage r first."
[ -f "$ICON" ] || fail "RAVE's logo is missing: $ICON"

work="${TMPDIR:-/tmp}/rave-app"
/bin/rm -rf -- "$work"
/bin/mkdir -p "$work" || fail "Cannot create $work"
app="$work/RAVE.app"

/usr/bin/osacompile -s -o "$app" "$SOURCE/RAVE.applescript" ||
  fail "osacompile failed on $SOURCE/RAVE.applescript"
/bin/cp "$SOURCE/rave-app.sh" "$app/Contents/Resources/rave-app.sh" ||
  fail "Cannot copy rave-app.sh into $app"
/bin/chmod 755 "$app/Contents/Resources/rave-app.sh"

plist="$app/Contents/Info.plist"
set_key() {
  /usr/bin/plutil -replace "$1" -string "$2" "$plist" || fail "plutil cannot set $1 in $plist"
}
set_key CFBundleIdentifier "$ID"
set_key CFBundleName RAVE
set_key CFBundleDisplayName RAVE
set_key CFBundleShortVersionString "$RAVE_BUILD_ID"
set_key CFBundleVersion "$RAVE_BUILD_ID"
set_key LSMinimumSystemVersion "$MIN_MACOS"

# The icon: RAVE's logo instead of osacompile's
/bin/cp -X "$ICON" "$app/Contents/Resources/RAVE.icns" || fail "Cannot copy $ICON into $app"
/bin/chmod 644 "$app/Contents/Resources/RAVE.icns"
/bin/rm -f -- "$app/Contents/Resources/applet.icns" "$app/Contents/Resources/Assets.car"
set_key CFBundleIconFile RAVE
if /usr/bin/plutil -extract CFBundleIconName raw -o /dev/null "$plist" 2>/dev/null; then
  /usr/bin/plutil -remove CFBundleIconName "$plist" || fail "plutil cannot remove CFBundleIconName from $plist"
fi
/usr/bin/plutil -lint "$plist" || fail "$plist is not a valid property list."

/usr/bin/codesign --force --sign - "$app" || fail "codesign (ad hoc) failed on $app"
/usr/bin/codesign --verify --strict "$app" || fail "codesign --verify failed on $app"

echo "== Info.plist"
/usr/bin/plutil -p "$plist"
echo "== Files"
(cd "$work" && /usr/bin/find RAVE.app -print | LC_ALL=C /usr/bin/sort)

root="$BUILD/roots/app"
/bin/rm -rf -- "$root"
/bin/mkdir -p "$root" || fail "Cannot create $root"
/bin/cp -R "$app" "$root/RAVE.app" || fail "Cannot copy $app to $root"
/bin/rm -rf -- "$work"
/usr/bin/codesign --verify --strict "$root/RAVE.app" || fail "codesign --verify failed on $root/RAVE.app"
echo "Built $root/RAVE.app ($ID $RAVE_BUILD_ID, macOS $MIN_MACOS or later)"
