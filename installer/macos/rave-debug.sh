#!/bin/bash

# Runs this checkout's `rave` command (the front in Python, installer/cli) on a
# vanilla RAVE install: R from CRAN, RAVE installed with
# ravemanager::install(), and the conda of ravemanager::configure_python(). No
# RAVE installer build is needed and nothing of the checkout is copied. This
# script fills in the variables the front reads (RAVE_RSCRIPT, RAVE_BUILD_DIR,
# RAVE_RLIB, RAVE_PKG_PROFILE), keeps the few files it needs under DEBUG_DIR,
# then runs the front with PYTHON, through DEBUG_DIR/rave, with the same
# arguments. The profile in RAVE_PKG_PROFILE decides the rest (library,
# Python, PATH, folders), as the installer's profile does for the installer's
# `rave`; --profile still names another one for a command.
#
# Usage:
#   <checkout>/installer/macos/rave-debug.sh <rave arguments...>
#   <checkout>/installer/macos/rave-debug.sh --env
#       Prints the export lines, RAVE_CLI (DEBUG_DIR/rave) included, and runs
#       nothing else:
#         eval "$(<checkout>/installer/macos/rave-debug.sh --env)"
#         $RAVE_CLI info
#         "$PYTHON" -m pdb <RAVE_SCRIPT> info   (the front in Python's
#                                debugger: fill in PYTHON and RAVE_SCRIPT as
#                                below)
#         bash -x $RAVE_CLI info       (traces RAVE_SCRIPT when it names the
#                                retired bash script)
#       Every `rave` run in that shell afterwards uses these variables.
#
# What it keeps under DEBUG_DIR (the front sees DEBUG_DIR as the installation
# root, and DEBUG_DIR/cli as the build):
#   rave                         runs RAVE_SCRIPT, at a path without spaces: for
#                                a Python RAVE_SCRIPT (the front) a bash file
#                                that runs it with PYTHON, as the launcher file
#                                does; otherwise a link to RAVE_SCRIPT
#   cli/BUILD                    BuildId, Date, RVersion, RMinor, FrameworkDir, Arch
#   cli/library -> R_LIBRARY     a link, so that `rave start` writes a library
#                                path under the root into R's command line, as
#                                `rave session stop --all` expects
#   profiles/rave.dcf            the profile made from the values below, which
#                                RAVE_PKG_PROFILE names when PROFILE is empty
#   UserPreferences/shared/data -> R_DATA_HOME
#                                the profile sets R_USER_DATA_DIR to this folder;
#                                the link keeps R's data folder (templates) the
#                                vanilla one (R_DATA_HOME is made when missing)
#   runtime/                     sessions and cache (use_profile() makes it)
# Each file is rewritten only when it would change. A file or folder that is
# not a link, where a link goes, stops the script: it never deletes anything
# but its own links and the DEBUG_DIR/rave file it wrote.
#
# The vanilla library needs this checkout's ravemanager, since the front calls
# its internal functions: devtools::install(), or R CMD build and then R CMD
# INSTALL <tarball>. This script never installs anything. `rave update` first
# installs r-universe's ravemanager when that one is newer, which replaces a
# development copy.
#
# Commands that apply the profile (start, install, update, template add,
# subject, snippets, session new, configure python) save the data folders and
# the runtime folder into this account's RAVE settings, as the installer's
# profile does. The read-only commands (info, profile show, session list, job
# list) do not.
#
# Standalone bash 3.2, like the launcher file bin/rave. The working folder is
# never used.

set -u
unset CDPATH

# ---- Fill in ---------------------------------------------------------------
# Every path must be absolute.

# The vanilla R
RSCRIPT="${RAVE_RSCRIPT:-/Library/Frameworks/R.framework/Resources/bin/Rscript}"
# The R library RAVE is installed in. Empty: R's user library for that R,
# ~/Library/R/<arch>/<x.y>/library
R_LIBRARY=""
# The conda environment of RAVE's Python (ravemanager::configure_python() makes
# this one). Empty: RAVE without Python
CONDA_ENV="$HOME/Library/r-rpymat/miniconda/envs/rpymat-conda-env"
# RAVE's data folders
DATA_DIR="$HOME/rave_data/data_dir"
RAW_DIR="$HOME/rave_data/raw_dir"
BIDS_DIR="$HOME/rave_data/bids_dir"
# R's data folder, where threeBrain and rpyANTs keep their templates
R_DATA_HOME="$HOME/Library/Application Support/org.R-project.R"
# Optional: the folder the profile puts first on PATH (paths/bin) for `rave run`
# and RAVE's sessions. The conda environment's bin folder makes python3 RAVE's
# Python; every other program in it (openssl, sqlite3, ...) comes first too.
# Empty: PATH stays as it is
BIN_DIR="$HOME/Library/r-rpymat/miniconda/envs/rpymat-conda-env/bin"
# Optional: the folder that holds the pandoc program
PANDOC_DIR=""
# Optional: the template brain RAVE uses when this account's is not installed
TEMPLATE_SUBJECT=""
# The RAVE profile every command uses (RAVE_PKG_PROFILE). Empty: the profile
# made from the values above, DEBUG_DIR/profiles/rave.dcf
PROFILE="${RAVE_PKG_PROFILE:-}"
# The build id: `rave start` marks its R with rave-pkg-start:<id>
BUILD_ID="${RAVE_BUILD_ID:-2026.12.0}"
# Where the build, the profile and the links go
DEBUG_DIR="$HOME/Library/Caches/org.R-project.R/R/ravemanager/debug"
# The rave command to debug: a Python file, run with PYTHON (the front's
# rave-script.py), or a program, such as the retired bash script
# installer/macos/retired/rave. Empty: this checkout's installer/cli/rave-script.py
RAVE_SCRIPT=""
# The Python that runs a Python RAVE_SCRIPT: 3.9 or newer (the front needs only
# its standard library). Empty: the RAVE installer's,
# /Applications/rave/ExternBin/conda/bin/python, when it is there, otherwise
# python3 from PATH
PYTHON=""
# ----------------------------------------------------------------------------

fail() {
  printf 'rave-debug: %s\n' "$*" >&2
  exit 1
}

# A path with every link resolved, as bin/rave's resolve_script() does
resolve_path() {
  local path="$1" dir target hops=0
  while [ -L "$path" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 64 ] || return 1
    dir=$(cd -P "$(dirname "$path")" && pwd -P) || return 1
    target=$(readlink "$path") || return 1
    case "$target" in
      /*) path="$target" ;;
      *) path="$dir/$target" ;;
    esac
  done
  dir=$(cd -P "$(dirname "$path")" && pwd -P) || return 1
  printf '%s/%s\n' "$dir" "$(basename "$path")"
}

# Fill-in $1 (its value is $2) must be an absolute path
require_absolute() {
  case "$2" in
    /*) ;;
    *) fail "$1 must be an absolute path, not \`$2\`." ;;
  esac
}

# The value without trailing slashes ("/" stays "/")
strip_slash() {
  local value="$1"
  while [ "${#value}" -gt 1 ] && [ "${value%/}" != "$value" ]; do
    value="${value%/}"
  done
  printf '%s' "$value"
}

# The argument in single quotes, for a shell to read back
shell_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# Makes $1 a link to $2. A link already there is replaced; anything else
# there stops the script.
make_link() {
  local link="$1" target="$2"
  if [ -L "$link" ]; then
    [ "$(readlink "$link")" != "$target" ] || return 0
  elif [ -e "$link" ]; then
    fail "$link is there and is not a link. Move it away, then run this again."
  fi
  ln -sfn "$target" "$link" || fail "cannot make the link $link."
}

# Writes standard input to $1, only when it differs from the file there
write_if_changed() {
  local path="$1" tmp
  tmp=$(mktemp "$path.XXXXXX") || fail "cannot write $path."
  if ! cat >"$tmp"; then
    rm -f "$tmp"
    fail "cannot write $path."
  fi
  if [ -f "$path" ] && cmp -s "$tmp" "$path"; then
    rm -f "$tmp"
    return 0
  fi
  chmod 644 "$tmp" && mv -f "$tmp" "$path" || {
    rm -f "$tmp"
    fail "cannot write $path."
  }
}

# A field of DEBUG_DIR/cli/BUILD, or nothing
build_field() {
  [ -f "$DEBUG_DIR/cli/BUILD" ] || return 0
  sed -n "s/^$1:[[:space:]]*//p" "$DEBUG_DIR/cli/BUILD" | head -n 1
}

SELF=$(resolve_path "${BASH_SOURCE[0]}") || fail "cannot find the folder of ${BASH_SOURCE[0]}."
[ -n "$RAVE_SCRIPT" ] || RAVE_SCRIPT="$(dirname "$(dirname "$SELF")")/cli/rave-script.py"
case "$RAVE_SCRIPT" in
  *.py)
    if [ -z "$PYTHON" ] && [ -x /Applications/rave/ExternBin/conda/bin/python ]; then
      PYTHON=/Applications/rave/ExternBin/conda/bin/python
    elif [ -z "$PYTHON" ]; then
      PYTHON=$(type -P python3) || fail "No Python to run $RAVE_SCRIPT: fill in PYTHON."
    fi
    ;;
  *) PYTHON="" ;;
esac

for name in RSCRIPT DATA_DIR RAW_DIR BIDS_DIR R_DATA_HOME DEBUG_DIR RAVE_SCRIPT; do
  eval "value=\$$name"
  require_absolute "$name" "$value"
  eval "$name=\$(strip_slash \"\$value\")"
done
for name in R_LIBRARY CONDA_ENV PANDOC_DIR BIN_DIR PROFILE PYTHON; do
  eval "value=\$$name"
  [ -n "$value" ] || continue
  require_absolute "$name" "$value"
  eval "$name=\$(strip_slash \"\$value\")"
done
case "$BUILD_ID" in
  "" | *[!A-Za-z0-9._-]*) fail "BUILD_ID may hold only letters, digits, \`.\`, \`_\` and \`-\`: \`$BUILD_ID\`." ;;
esac
case "$TEMPLATE_SUBJECT" in
  *[!A-Za-z0-9._-]*) fail "TEMPLATE_SUBJECT is not a template name: \`$TEMPLATE_SUBJECT\`." ;;
esac

if [ -n "$PYTHON" ]; then
  [ -f "$RAVE_SCRIPT" ] || fail "RAVE_SCRIPT is not a file: $RAVE_SCRIPT"
  [ -f "$PYTHON" ] && [ -x "$PYTHON" ] || fail "PYTHON is not a program: $PYTHON"
else
  [ -f "$RAVE_SCRIPT" ] && [ -x "$RAVE_SCRIPT" ] || fail "RAVE_SCRIPT is not a program: $RAVE_SCRIPT"
fi

# The R version, from Rscript itself without starting R:
# "Rscript (R) version 4.6.2 (2026-10-29)"
[ -f "$RSCRIPT" ] && [ -x "$RSCRIPT" ] || fail "RSCRIPT is not a program: $RSCRIPT"
R_VERSION=$("$RSCRIPT" --version 2>&1 </dev/null |
  sed -n 's/.*version \([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -n 1)
[ -n "$R_VERSION" ] || fail "cannot read R's version from \`$RSCRIPT --version\`."
R_MINOR="${R_VERSION%.*}"
ARCH=$(uname -m)

[ -n "$R_LIBRARY" ] || R_LIBRARY="$HOME/Library/R/$ARCH/$R_MINOR/library"
for pkg in ravemanager rave docopt; do
  [ -f "$R_LIBRARY/$pkg/DESCRIPTION" ] ||
    fail "R_LIBRARY $R_LIBRARY has no $pkg. Fill in the library RAVE is installed in, or install RAVE there (ravemanager::install())."
done

# The environments rpymat can use, as the profile check (profile_problems())
# requires: <conda>/envs/rpymat-conda-env or <conda>/envs/<name>-rpymat-conda-env
if [ -n "$CONDA_ENV" ]; then
  [ -d "$CONDA_ENV" ] ||
    fail "CONDA_ENV $CONDA_ENV is not there. Fill in RAVE's conda environment, or set CONDA_ENV=\"\" for RAVE without Python."
  case "$(basename "$(dirname "$CONDA_ENV")")/$(basename "$CONDA_ENV")" in
    envs/rpymat-conda-env | envs/?*-rpymat-conda-env) ;;
    *) fail "CONDA_ENV must be <conda>/envs/rpymat-conda-env or <conda>/envs/<name>-rpymat-conda-env, the environments rpymat can use: $CONDA_ENV" ;;
  esac
fi
if [ -n "$PANDOC_DIR" ] && [ ! -d "$PANDOC_DIR" ]; then
  fail "PANDOC_DIR $PANDOC_DIR is not there. Fill in the folder that holds pandoc, or set PANDOC_DIR=\"\"."
fi
if [ -n "$BIN_DIR" ] && [ ! -d "$BIN_DIR" ]; then
  fail "BIN_DIR $BIN_DIR is not there. Fill in the folder to put first on PATH, or set BIN_DIR=\"\"."
fi
if [ -n "$PROFILE" ] && [ ! -f "$PROFILE" ]; then
  fail "PROFILE (RAVE_PKG_PROFILE) $PROFILE is not there. Fill in a RAVE profile, or leave both empty for the one this script makes."
fi

mkdir -p "$DEBUG_DIR/cli" "$DEBUG_DIR/profiles" "$DEBUG_DIR/UserPreferences/shared" "$R_DATA_HOME" ||
  fail "cannot make the folders in $DEBUG_DIR."
# The root without links: `rave session stop --all` finds this root's sessions
# by it (the front's root, the folder above RAVE_BUILD_DIR)
DEBUG_DIR=$(cd -P "$DEBUG_DIR" && pwd -P) || fail "cannot open $DEBUG_DIR."

# The first lines of the files this script writes
made_by() {
  printf '# Made by %s; change that script, not this file\n' "$SELF"
}

if [ -n "$PYTHON" ]; then
  # The front, run as the launcher file runs it (installer/macos/payload/bin/rave)
  if [ -L "$DEBUG_DIR/rave" ]; then
    rm -f "$DEBUG_DIR/rave" || fail "cannot replace the link $DEBUG_DIR/rave."
  fi
  write_if_changed "$DEBUG_DIR/rave" <<EOF
#!/bin/bash
$(made_by)
exec $(shell_quote "$PYTHON") -I -S -B $(shell_quote "$RAVE_SCRIPT") "\$@"
EOF
  chmod 755 "$DEBUG_DIR/rave" || fail "cannot make $DEBUG_DIR/rave a program."
else
  # The file an earlier run wrote for a Python RAVE_SCRIPT gives way to the link
  if [ ! -L "$DEBUG_DIR/rave" ] && [ -f "$DEBUG_DIR/rave" ] &&
    [ "$(sed -n 2p "$DEBUG_DIR/rave")" = "$(made_by)" ]; then
    rm -f "$DEBUG_DIR/rave" || fail "cannot replace $DEBUG_DIR/rave."
  fi
  make_link "$DEBUG_DIR/rave" "$RAVE_SCRIPT"
fi
make_link "$DEBUG_DIR/cli/library" "$R_LIBRARY"
make_link "$DEBUG_DIR/UserPreferences/shared/data" "$R_DATA_HOME"

# Date stays the day the build was made, so BUILD changes only with the build
# id, R or the machine
if [ "$(build_field BuildId)" != "$BUILD_ID" ] || [ "$(build_field RVersion)" != "$R_VERSION" ] ||
  [ "$(build_field Arch)" != "$ARCH" ]; then
  write_if_changed "$DEBUG_DIR/cli/BUILD" <<EOF
BuildId: $BUILD_ID
Date: $(date +%Y-%m-%d)
RVersion: $R_VERSION
RMinor: $R_MINOR
FrameworkDir: $R_MINOR
Arch: $ARCH
EOF
fi

# Lines starting with # are comments in a profile
profile_lines() {
  made_by
  printf 'paths/share_root: %s\n' "$DEBUG_DIR"
  printf 'paths/library: %s\n' "$R_LIBRARY"
  printf 'paths/data: %s\n' "$DATA_DIR"
  printf 'paths/raw: %s\n' "$RAW_DIR"
  printf 'paths/bids: %s\n' "$BIDS_DIR"
  printf 'paths/runtime_root: %s\n' "$DEBUG_DIR/runtime"
  [ -z "$CONDA_ENV" ] || printf 'paths/conda_env: %s\n' "$CONDA_ENV"
  [ -z "$BIN_DIR" ] || printf 'paths/bin: %s\n' "$BIN_DIR"
  [ -z "$PANDOC_DIR" ] || printf 'paths/pandoc: %s\n' "$PANDOC_DIR"
  [ -z "$TEMPLATE_SUBJECT" ] || printf 'threeBrain/template_subject: %s\n' "$TEMPLATE_SUBJECT"
  printf 'build/root: %s\n' "$DEBUG_DIR/cli"
}
write_if_changed "$DEBUG_DIR/profiles/rave.dcf" < <(profile_lines)
[ -n "$PROFILE" ] || PROFILE="$DEBUG_DIR/profiles/rave.dcf"

# RAVE_RLIB names a folder that is not there: `rave update` then leaves alone
# the marked copy of ravemanager that a RAVE installer keeps in R's own library
export RAVE_RSCRIPT="$RSCRIPT"
export RAVE_BUILD_DIR="$DEBUG_DIR/cli"
export RAVE_RLIB="$DEBUG_DIR/no-r-library"
export RAVE_PKG_PROFILE="$PROFILE"

# RAVE_CLI is unset first: an earlier --env made it an array
if [ "${1:-}" = --env ]; then
  [ $# -eq 1 ] || fail "--env takes nothing after it."
  printf 'export RAVE_RSCRIPT=%s\n' "$(shell_quote "$RAVE_RSCRIPT")"
  printf 'export RAVE_BUILD_DIR=%s\n' "$(shell_quote "$RAVE_BUILD_DIR")"
  printf 'export RAVE_RLIB=%s\n' "$(shell_quote "$RAVE_RLIB")"
  printf 'export RAVE_PKG_PROFILE=%s\n' "$(shell_quote "$RAVE_PKG_PROFILE")"
  printf 'unset RAVE_CLI\n'
  printf 'export RAVE_CLI=%s\n' "$(shell_quote "$DEBUG_DIR/rave")"
  exit 0
fi

exec "$DEBUG_DIR/rave" "$@"
