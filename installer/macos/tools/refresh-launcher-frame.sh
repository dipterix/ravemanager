#!/bin/bash

# Refreshes the page frame of the RAVE launcher (ravemanager's inst/launcher)
# from a rave-pipelines checkout, which it only reads:
#
#   bash installer/macos/tools/refresh-launcher-frame.sh ../rave-pipelines
#
# It copies the files rave-pipelines tracks in git at its current commit:
# index.html, views/*.html, www/favicon.ico, www/shidashi/css/ and
# www/shidashi/js/ (built from rave-pipelines' src/), and the images in
# www/shidashi/img/ that the copied CSS or pages name. index.html gets the
# launcher's two edits (see edit_index below), and views/header.html one
# (see edit_header). The commit goes into inst/launcher/SOURCES.md. Every
# other file of inst/launcher is the launcher's own and is left alone.
#
# The checkout must have no local changes in the files copied, so the commit
# in SOURCES.md is what was copied. git only reads the checkout
# (--no-optional-locks keeps `git status` from rewriting its index). Bash 3.2
# (the bash macOS ships).

set -u
unset CDPATH

usage() {
  cat <<'EOF'
Refreshes the RAVE launcher's page frame from rave-pipelines.

Usage:
  bash installer/macos/tools/refresh-launcher-frame.sh <rave-pipelines checkout>
EOF
}

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

case "${1:-}" in
  -h | --help)
    usage
    exit 0
    ;;
esac
[ $# -eq 1 ] || {
  usage >&2
  exit 1
}

SOURCE=$(cd "$1" 2>/dev/null && pwd -P) || fail "No rave-pipelines checkout at $1."
TOOLS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || fail "Cannot find this script's folder."
REPO=$(cd "$TOOLS/../../.." && pwd -P) || fail "Cannot find the ravemanager checkout."
TARGET="$REPO/inst/launcher"

grep -q '^Package: ravemanager$' "$REPO/DESCRIPTION" 2>/dev/null ||
  fail "$REPO is not the ravemanager checkout."
[ -f "$SOURCE/index.html" ] && [ -f "$SOURCE/views/header.html" ] &&
  [ -f "$SOURCE/www/shidashi/js/index.js" ] && [ -f "$SOURCE/www/shidashi/css/shidashi.css" ] ||
  fail "$SOURCE does not look like a rave-pipelines checkout (index.html, views/ and www/shidashi/ are missing)."

COMMIT=$(git -C "$SOURCE" rev-parse HEAD 2>/dev/null) || fail "$SOURCE is not a git checkout."
DIRTY=$(git -C "$SOURCE" --no-optional-locks status --porcelain -- index.html views www/favicon.ico www/shidashi) ||
  fail "git status failed in $SOURCE."
[ -z "$DIRTY" ] || fail "$SOURCE has local changes in the files this script copies; commit or discard them first:
$DIRTY"

# The files to copy, as git tracks them (a .DS_Store or a build left over is
# not copied)
tracked() {
  git -C "$SOURCE" ls-files -- "$@"
}

# index.html with the launcher's edits:
#  1. the navbar's two lists of links (from "<!-- Left navbar links -->" to the
#     line before the navbar's "</nav>") become {{ launcher_navbar() }}: the
#     launcher's top bar (build, R version, last update, profile menu, Terminal
#     button), in place of RAVE's buttons;
#  2. after "<!-- /.content-wrapper -->" come {{ launcher_statusbar() }} and
#     {{ launcher_terminal() }}: the status bar and the terminal panel.
# Each anchor must be there exactly once, or nothing is written.
edit_index() {
  /usr/bin/awk '
    BEGIN { state = 0; navbar = 0; content = 0 }
    state == 1 {
      if ($0 ~ /^[[:space:]]*<\/nav>[[:space:]]*$/) { state = 2; print }
      next
    }
    index($0, "<!-- Left navbar links -->") > 0 {
      navbar++
      state = 1
      match($0, /^[[:space:]]*/)
      print substr($0, 1, RLENGTH) "{{ launcher_navbar() }}"
      next
    }
    {
      print
      if (index($0, "<!-- /.content-wrapper -->") > 0) {
        content++
        match($0, /^[[:space:]]*/)
        indent = substr($0, 1, RLENGTH)
        print ""
        print indent "<!-- The launcher: status bar and terminal panel -->"
        print indent "{{ launcher_statusbar() }}"
        print indent "{{ launcher_terminal() }}"
      }
    }
    END { if (navbar != 1 || content != 1 || state != 2) { exit 3 } }
  ' "$1"
}

# views/header.html with the launcher's edit: the Font Awesome stylesheet
# that rave-pipelines loads from a CDN goes (the comment
# "<!-- Font Awesome 5 (free) from CDN -->" and the <link> element whose href
# is on cdnjs.cloudflare.com/ajax/libs/font-awesome/, to the line that closes
# it). No page of the launcher loads anything from the network; the pages get
# Font Awesome from shiny, which serves its own copy (shiny::icon() in the
# top bar). Each anchor must be there exactly once, or nothing is written.
edit_header() {
  /usr/bin/awk '
    BEGIN { comment = 0; link = 0; state = 0 }
    state == 1 {
      if (index($0, ">") > 0) { state = 0 }
      next
    }
    index($0, "<!-- Font Awesome 5 (free) from CDN -->") > 0 {
      comment++
      next
    }
    index($0, "<link") > 0 && index($0, "//cdnjs.cloudflare.com/ajax/libs/font-awesome/") > 0 {
      link++
      if (index($0, ">") == 0) { state = 1 }
      next
    }
    { print }
    END { if (comment != 1 || link != 1 || state != 0) { exit 3 } }
  ' "$1"
}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/launcher-frame.XXXXXX") || fail "Cannot make a temporary folder."
trap 'rm -rf "$WORK"' EXIT

edit_index "$SOURCE/index.html" >"$WORK/index.html" ||
  fail "rave-pipelines' index.html has changed: the anchors <!-- Left navbar links -->, the navbar's </nav> and <!-- /.content-wrapper --> must each be there once. Update edit_index in $0."
edit_header "$SOURCE/views/header.html" >"$WORK/header.html" ||
  fail "rave-pipelines' views/header.html has changed: the comment <!-- Font Awesome 5 (free) from CDN --> and the <link> to cdnjs.cloudflare.com/ajax/libs/font-awesome/ must each be there once. Update edit_header in $0."

# The copied files, relative to the checkout (no hidden files)
FILES=$(tracked 'views/*.html' www/favicon.ico www/shidashi/css www/shidashi/js | grep -v '/\.')
[ -n "$FILES" ] || fail "Nothing to copy from $SOURCE."

# The images the copied CSS (url(../img/<name>)) and pages (shidashi/img/<name>)
# name, as long as rave-pipelines tracks them
IMAGES=$(
  {
    grep -o "url([\"']\{0,1\}\.\./img/[A-Za-z0-9._-]*" "$SOURCE/www/shidashi/css/shidashi.css" |
      sed 's|.*/img/||'
    cat "$SOURCE/index.html" "$SOURCE"/views/*.html | grep -o 'shidashi/img/[A-Za-z0-9._-]*' |
      sed 's|shidashi/img/||'
  } | sort -u
)
for image in $IMAGES; do
  if [ -n "$(tracked "www/shidashi/img/$image")" ]; then
    FILES="$FILES
www/shidashi/img/$image"
  else
    printf 'Note: www/shidashi/img/%s is named but not tracked; it is not copied.\n' "$image" >&2
  fi
done

# The previous copy goes first, so files rave-pipelines removed go too
rm -rf "$TARGET/views" "$TARGET/www/shidashi" "$TARGET/www/favicon.ico" "$TARGET/index.html"
mkdir -p "$TARGET" || fail "Cannot make $TARGET."
cp "$WORK/index.html" "$TARGET/index.html" || fail "Cannot write $TARGET/index.html."
printf '%s\n' "$FILES" | while IFS= read -r file; do
  [ -n "$file" ] || continue
  mkdir -p "$TARGET/$(dirname "$file")" && cp "$SOURCE/$file" "$TARGET/$file" ||
    fail "Cannot copy $file."
done || exit 1
cp "$WORK/header.html" "$TARGET/views/header.html" || fail "Cannot write $TARGET/views/header.html."

URL=$(git -C "$SOURCE" remote get-url origin 2>/dev/null)
case "$URL" in
  https://github.com/*) URL="${URL%.git}" ;;
  *) URL="https://github.com/rave-ieeg/rave-pipelines" ;;
esac

{
  cat <<EOF
# Where the launcher's page frame comes from

The RAVE launcher's page frame is copied from rave-pipelines
($URL), MIT license, by
\`installer/macos/tools/refresh-launcher-frame.sh\`. Do not edit the copied
files: run that script again instead.

- rave-pipelines commit: \`$COMMIT\`
- The JavaScript and CSS in \`www/shidashi/js/\` and \`www/shidashi/css/\` are
  built (minified, with esbuild; see \`esbuild.config.mjs\` and \`package.json\`
  in rave-pipelines) from rave-pipelines' \`src/\` folder at that commit:
  $URL/tree/$COMMIT/src
  The source maps next to them (\`index.js.map\`, \`shidashi.css.map\`) hold
  the same sources.

Copied files:

- \`index.html\`, with two edits: the navbar's links became
  \`{{ launcher_navbar() }}\`, and \`{{ launcher_statusbar() }}\` and
  \`{{ launcher_terminal() }}\` follow the content wrapper
- \`views/header.html\`, with one edit: the Font Awesome stylesheet from a
  CDN is left out, so no page loads anything from the network (shiny serves
  its own copy of Font Awesome)
EOF
  printf '%s\n' "$FILES" | grep -v '^views/header\.html$' | sed 's/^/- `/; s/$/`/'
  cat <<'EOF'

Everything else in this folder is the launcher's own: `global.R`, `server.R`,
`modules.yaml`, `start-launcher.R`, `R/`, `modules/` and `www/launcher/`.

`www/launcher/rave-neuroimage.webp`, the cover of NeuroImage with the RAVE
paper on About, is a copy of
https://rave.wiki/images/abstracts/rave-neuroimage.webp (SHA-256
`d8ae6ac82d4c72ab1dc679668023bd74f8e4b82ed6bfa8f87ae996a21956c895`), kept
here so that About loads nothing from the network.
EOF
} >"$TARGET/SOURCES.md" || fail "Cannot write $TARGET/SOURCES.md."

printf 'Copied the page frame of rave-pipelines %s into %s\n' "$COMMIT" "$TARGET"
du -sh "$TARGET"
