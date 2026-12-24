#!/bin/bash

# Removes the RAVE that the RAVE installer installed:
#   sudo /Applications/rave/r<x.y>/uninstall.sh [--dry-run] [--yes]
# It lists what it removes and asks first; with --yes it does not ask, and
# with --dry-run it only lists (and needs no sudo). It removes:
#   - everything in /Applications/rave except data/ and profiles/: the builds,
#     current, bin (links to RAVE's programs), UserPreferences (pipelines and
#     templates, and in shared/users each account's RAVE settings and cache
#     for the installer's profile, which it says before it asks) and ExternBin
#     (pandoc, and Python, Node.js and Caddy when installed)
#   - /Applications/RAVE.app, when it is RAVE's (bundle id org.rave-ieeg.RAVE)
#   - /usr/local/bin/rave, when it links into /Applications/rave
#   - ravemanager in R's library (of any R version), when it has the
#     installer's marker file RAVE-INSTALLER
#   - the installer's receipts (pkgutil --forget), Python's, Node.js's and
#     Caddy's included
# It keeps R, /Applications/rave/data and /Applications/rave/profiles, the
# libraries for compiling (/opt/R/arm64), and what each account has in its
# home folder: R's own settings and caches, its profiles and its logs.
# installer/macos/README.md ("Install, replace and uninstall") says how to
# remove those too.
#
# For tests, these replace the real paths: RAVE_ROOT (/Applications/rave),
# RAVE_LINK_DIR (/usr/local/bin), RAVE_RLIB (R's library: then only that one
# is looked at), RAVE_APP (/Applications/RAVE.app) and RAVE_PKGUTIL
# (pkgutil). With RAVE_ROOT set it runs without sudo; it forgets receipts only
# when run as root.
#
# bash 3.2, the bash macOS ships.

set -u
unset CDPATH
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

usage() {
  cat <<'EOF'
Removes the RAVE that the RAVE installer installed.

Usage:
  sudo /Applications/rave/r<x.y>/uninstall.sh [--dry-run] [--yes]

Options:
  --dry-run   List what would be removed, and remove nothing (no sudo needed)
  --yes       Do not ask before removing
  -h, --help  Show this screen

It keeps R, /Applications/rave/data, /Applications/rave/profiles, the
libraries for compiling in /opt/R/arm64, and what each account has in its
home folder: R's own settings and caches, its profiles and its logs.
EOF
}

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

DRY_RUN=false
YES=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --yes) YES=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 1
      ;;
  esac
done

if [ "$(id -u)" != 0 ] && [ "$DRY_RUN" != true ] && [ -z "${RAVE_ROOT:-}" ]; then
  fail "Removing RAVE needs an administrator. Run it with sudo: sudo $0"
fi

ROOT="${RAVE_ROOT:-/Applications/rave}"
ROOT="${ROOT%/}"
LINK_DIR="${RAVE_LINK_DIR:-/usr/local/bin}"
LINK_DIR="${LINK_DIR%/}"
APP="${RAVE_APP:-/Applications/RAVE.app}"
APP="${APP%/}"
PKGUTIL="${RAVE_PKGUTIL:-pkgutil}"
case "$ROOT" in
  /?*) ;;
  *) fail "RAVE_ROOT must be a full path other than /, but it is: ${ROOT:-(empty)}" ;;
esac

ITEMS=()
add_item() {
  ITEMS[${#ITEMS[@]}]="$1"
}

# Everything in the root except data and profiles, hidden entries included
if [ -d "$ROOT" ]; then
  for entry in "$ROOT"/* "$ROOT"/.[!.]* "$ROOT"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    case "${entry##*/}" in
      data | profiles) continue ;;
    esac
    add_item "$entry"
  done
fi

if [ -f "$APP/Contents/Info.plist" ] &&
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null)" = org.rave-ieeg.RAVE ]; then
  add_item "$APP"
fi

LINK="$LINK_DIR/rave"
if [ -L "$LINK" ]; then
  case "$(readlink "$LINK")" in
    "$ROOT"/*) add_item "$LINK" ;;
  esac
fi

if [ -n "${RAVE_RLIB:-}" ]; then
  R_LIBRARIES=("${RAVE_RLIB%/}")
else
  R_LIBRARIES=(/Library/Frameworks/R.framework/Versions/*/Resources/library)
fi
for lib in "${R_LIBRARIES[@]}"; do
  case "$lib" in
    */Versions/Current/*) continue ;;
  esac
  if [ -f "$lib/ravemanager/RAVE-INSTALLER" ]; then
    add_item "$lib/ravemanager"
  fi
done

RECEIPTS=$("$PKGUTIL" --pkgs='org\.rave-ieeg\.rave\..*' 2>/dev/null)

if [ ${#ITEMS[@]} -eq 0 ] && [ -z "$RECEIPTS" ]; then
  echo "The RAVE installer's RAVE is not on this Mac: there is nothing to remove."
  exit 0
fi

if [ ${#ITEMS[@]} -gt 0 ]; then
  echo "Uninstalling RAVE removes:"
  for item in "${ITEMS[@]}"; do
    printf '  %s\n' "$item"
  done
fi
if [ -n "$RECEIPTS" ]; then
  echo "It forgets the installer's receipts:"
  printf '%s\n' "$RECEIPTS" | sed 's/^/  /'
fi
# The accounts' own folders for the installer's profile (its
# paths/r_user_config and paths/r_user_cache) are inside UserPreferences, so
# they go with it: said here, since the list names only UserPreferences
USERS="$ROOT/UserPreferences/shared/users"
if [ -n "$(ls -A "$USERS" 2>/dev/null)" ]; then
  echo "It removes each account's RAVE settings and cache for the installer's profile too: they are in $USERS."
fi
echo "It keeps R, $ROOT/data, $ROOT/profiles, the libraries for compiling in /opt/R/arm64, and what each account has in its home folder: R's own settings and caches, its profiles and its logs."

if [ "$DRY_RUN" = true ]; then
  echo "Nothing was removed (--dry-run)."
  exit 0
fi

if [ "$YES" != true ]; then
  printf 'Type yes to remove them: '
  answer=""
  read -r answer
  case "$answer" in
    yes | YES | Yes | y | Y) ;;
    *)
      echo "Nothing was removed."
      exit 1
      ;;
  esac
fi

failed=false
for item in ${ITEMS[@]+"${ITEMS[@]}"}; do
  if rm -rf "$item"; then
    printf 'Removed %s\n' "$item"
  else
    printf 'Could not remove %s\n' "$item" >&2
    failed=true
  fi
done
if [ -n "$RECEIPTS" ]; then
  if [ "$(id -u)" = 0 ]; then
    for id in $RECEIPTS; do
      if "$PKGUTIL" --forget "$id" >/dev/null; then
        printf 'Forgot the receipt %s\n' "$id"
      else
        failed=true
      fi
    done
  else
    echo "Not run as root: the receipts stay."
  fi
fi

[ "$failed" = false ] || fail "Some of RAVE could not be removed; see above."
echo "RAVE is uninstalled. $ROOT/data and $ROOT/profiles are still there."
