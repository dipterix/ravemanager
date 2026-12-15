#!/bin/bash

# Stage app of the RAVE installer build (installer/macos/build.sh runs it).
#
# Builds roots/app/RAVE.app, the app component's payload:
#   - swiftc (from Xcode or the Command Line Tools, through xcrun) compiles
#     app/RAVE.swift and app/Launcher.swift into Contents/MacOS/RAVE, for
#     arm64 and the R pkg's minimum macOS (MinMacOS, recorded by stage r):
#     -target arm64-apple-macos<MinMacOS>, so every API the app uses must
#     exist there (newer ones are behind #available)
#   - Info.plist is written here: the bundle keys of a Cocoa app
#     (CFBundleExecutable RAVE, NSPrincipalClass NSApplication, ...), and
#     NSAppTransportSecurity with NSAllowsLocalNetworking true (the window
#     loads the launcher from http://127.0.0.1); plutil sets
#     CFBundleIdentifier org.rave-ieeg.RAVE, CFBundleName and
#     CFBundleDisplayName RAVE, CFBundleShortVersionString and
#     CFBundleVersion the build id, and LSMinimumSystemVersion MinMacOS
#   - app/rave-app.sh goes into Contents/Resources (mode 755): the app runs
#     it for "Start RAVE without the launcher"
#   - RAVE's logo, installer/rave-logo.icns, is the icon: it goes into
#     Contents/Resources as RAVE.icns, and CFBundleIconFile names it
#   - the app is signed ad hoc, so it runs as built; stage sign signs it again
#     with the Developer ID
# The app is assembled in this stage's temporary folder, outside the build
# folder, and replaces roots/app/RAVE.app only when it is complete. It
# downloads nothing and records nothing. swiftc keeps its module cache in the
# account's cache folder (getconf DARWIN_USER_CACHE_DIR), outside the build:
# a fresh cache would take about 30 s and 230 MB at every build.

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
for file in RAVE.swift Launcher.swift rave-app.sh; do
  [ -f "$SOURCE/$file" ] || fail "The app's source is missing: $SOURCE/$file"
done

# xcrun only once xcode-select names a developer folder: without one, xcrun
# offers to install the tools in a dialog
/usr/bin/xcode-select -p >/dev/null 2>&1 ||
  fail "Stage app compiles RAVE.app with swiftc: install Xcode or the Command Line Tools (xcode-select --install)."
SWIFTC=$(/usr/bin/xcrun --sdk macosx --find swiftc 2>/dev/null) && [ -x "$SWIFTC" ] ||
  fail "No swiftc (xcrun --find swiftc): install Xcode or the Command Line Tools."

work="${TMPDIR:-/tmp}/rave-app"
/bin/rm -rf -- "$work"
/bin/mkdir -p "$work" || fail "Cannot create $work"
app="$work/RAVE.app"
/bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" || fail "Cannot create $app"

echo "== swiftc: $SWIFTC, for arm64-apple-macos$MIN_MACOS"
/usr/bin/xcrun --sdk macosx swiftc --version 2>&1 | /usr/bin/head -n 2
/usr/bin/xcrun --sdk macosx swiftc -O -swift-version 5 -parse-as-library \
  -target "arm64-apple-macos$MIN_MACOS" \
  -o "$app/Contents/MacOS/RAVE" "$SOURCE/RAVE.swift" "$SOURCE/Launcher.swift" ||
  fail "swiftc failed on $SOURCE/RAVE.swift and $SOURCE/Launcher.swift"
/usr/bin/file "$app/Contents/MacOS/RAVE"

plist="$app/Contents/Info.plist"
/bin/cat >"$plist" <<'EOF' || fail "Cannot write $plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>RAVE</string>
	<key>CFBundleIconFile</key>
	<string>RAVE</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>NSAppTransportSecurity</key>
	<dict>
		<key>NSAllowsLocalNetworking</key>
		<true/>
	</dict>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSSupportsAutomaticGraphicsSwitching</key>
	<true/>
</dict>
</plist>
EOF
set_key() {
  /usr/bin/plutil -replace "$1" -string "$2" "$plist" || fail "plutil cannot set $1 in $plist"
}
set_key CFBundleIdentifier "$ID"
set_key CFBundleName RAVE
set_key CFBundleDisplayName RAVE
set_key CFBundleShortVersionString "$RAVE_BUILD_ID"
set_key CFBundleVersion "$RAVE_BUILD_ID"
set_key LSMinimumSystemVersion "$MIN_MACOS"
/usr/bin/plutil -lint "$plist" || fail "$plist is not a valid property list."

/bin/cp "$SOURCE/rave-app.sh" "$app/Contents/Resources/rave-app.sh" ||
  fail "Cannot copy rave-app.sh into $app"
/bin/chmod 755 "$app/Contents/Resources/rave-app.sh"
/bin/cp -X "$ICON" "$app/Contents/Resources/RAVE.icns" || fail "Cannot copy $ICON into $app"
/bin/chmod 644 "$app/Contents/Resources/RAVE.icns"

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
