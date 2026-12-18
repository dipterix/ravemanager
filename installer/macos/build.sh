#!/bin/bash

# Builds the RAVE installer for macOS (Apple silicon) in stages. Run it from
# anywhere: bash installer/macos/build.sh --help. installer/macos/README.md
# ("The build") describes the stages, the build folder and the checks.
#
# Bash 3.2 (the bash macOS ships): no associative arrays, no mapfile, no
# ${var,,} and no `readlink -f`.
#
# Before anything is written or downloaded, the options are checked and the
# R-minor guard runs: the R installed here (CRAN's R) must have the target R's
# minor, because the packages are built with it. Then every stage runs its step
# (steps/<stage>.sh or steps/<stage>.R) in a clean environment (`hermetic`),
# with its output in <build folder>/logs/<stage>.log.
#
# For tests: RAVE_BUILD_RSCRIPT replaces CRAN's Rscript, and RAVE_BUILD_STEPS
# replaces the steps folder.

set -u
unset CDPATH

STAGES_ALL="r library assets pandoc python nodejs caddy info check app buildtools sign pkg notarize"
CRAN_RSCRIPT="/Library/Frameworks/R.framework/Resources/bin/Rscript"
R_RELEASE_URL="https://cloud.r-project.org/src/base/VERSION-INFO.dcf"
SAFE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
# Passed from this shell into the steps when set: proxies (a firewall, or the
# tests' dead proxy), the commits to ship, the signing identities and their
# keychain, the notary credentials, the pause before Apple's services are
# tried again, and the tests' stand-ins for xcrun, spctl and productbuild
PASSTHROUGH="http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy no_proxy NO_PROXY RAVE_PIPELINES_COMMIT RAVE_GISTS_COMMIT RAVE_SIGN_APP RAVE_SIGN_INSTALLER RAVE_SIGN_KEYCHAIN RAVE_NOTARY_PROFILE RAVE_NOTARY_KEY RAVE_NOTARY_KEY_ID RAVE_NOTARY_ISSUER RAVE_BUILD_RETRY_WAIT RAVE_BUILD_XCRUN RAVE_BUILD_SPCTL RAVE_BUILD_PRODUCTBUILD"

usage() {
  cat <<'EOF'
Builds the RAVE installer for macOS (Apple silicon), stage by stage.

Usage:
  bash installer/macos/build.sh [options]

Options:
  --r-version <version>  The R the pkg installs: a full version such as 4.6.2,
                         or release (CRAN's current release, read from
                         cloud.r-project.org). Its minor must be the minor of
                         the R installed here. Default: the R installed here.
  --build-id <id>        The build id, which is the pkg's version: YYYY.MM.N.
                         Default: this month's YYYY.MM.0.
  --build-dir <folder>   The build folder; it must be outside this checkout.
                         Default: ${TMPDIR:-/tmp}/rave-installer/<build id>
  --stages <list>        The stages to run, comma separated. They run in the
                         order below, whatever order the list has, except
                         that a run that signs and makes the pkg runs check
                         after sign (whether or not the list names check).
                         Default: every stage.
  --no-sign              Do not sign; recorded for the sign and pkg stages.
  --no-notarize          Do not notarize; recorded for the notarize stage.
  -h, --help             Show this screen.

Stages, in order:
  r, library, assets, pandoc, python, nodejs, caddy, info, check, app, buildtools, sign, pkg, notarize

Environment:
  RAVE_PIPELINES_COMMIT, RAVE_GISTS_COMMIT
                         The commits of rave-pipelines and rave-gists to ship
                         (default: the HEAD of each repository)
  RAVE_SIGN_APP          The Developer ID Application identity that signs the
                         roots' programs, libraries and RAVE.app (stage sign;
                         not needed with --no-sign)
  RAVE_SIGN_INSTALLER    The Developer ID Installer identity that signs the
                         pkg (stage pkg; not needed with --no-sign)
  RAVE_SIGN_KEYCHAIN     The keychain that holds both identities, and the
                         notary profile (default: the login keychain,
                         ~/Library/Keychains/login.keychain-db)
  RAVE_NOTARY_PROFILE    A notarytool profile in that keychain (xcrun
                         notarytool store-credentials) for stage notarize;
                         or, instead, an App Store Connect API key:
  RAVE_NOTARY_KEY, RAVE_NOTARY_KEY_ID, RAVE_NOTARY_ISSUER
                         the key file (.p8), its id and its issuer
  RAVE_BUILD_RETRY_WAIT  Seconds to wait before trying codesign, productbuild
                         or stapler again after a failure, times the tries
                         so far (default 30)
  RAVE_BUILD_RSCRIPT     Rscript to use instead of CRAN's (for tests)
  RAVE_BUILD_STEPS       A folder of step scripts to use instead of steps/
                         (for tests)
  RAVE_BUILD_PINS        A pins file to use instead of installer/macos/pins.dcf
                         (for tests)
  RAVE_BUILD_XCRUN, RAVE_BUILD_SPCTL, RAVE_BUILD_PRODUCTBUILD
                         Programs to use instead of xcrun and spctl in stage
                         notarize, and productbuild in stage pkg (for tests)

installer/macos/README.md ("The build") describes the stages.
EOF
}

# The messages are printed exactly as they are, with nothing added
fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

usage_fail() {
  printf '%s\n' "$1" >&2
  usage >&2
  exit 1
}

# The absolute, physical path of a file or folder that need not exist yet:
# every part that exists has its links resolved; `.` and `..` are applied
# part by part
resolve_path() {
  local path=$1 out=/ part physical
  local old_ifs=$IFS
  case $path in
    /*) ;;
    *) path="$PWD/$path" ;;
  esac
  set -f
  IFS=/
  for part in $path; do
    case $part in
      '' | .) continue ;;
      ..) out=$(dirname -- "$out") ;;
      *) out="${out%/}/$part" ;;
    esac
    if [ -d "$out" ] && physical=$(cd -P -- "$out" 2>/dev/null && pwd -P); then
      out=$physical
    fi
  done
  IFS=$old_ifs
  set +f
  printf '%s\n' "$out"
}

lower() {
  printf '%s' "$1" | /usr/bin/tr '[:upper:]' '[:lower:]'
}

# ---- Options --------------------------------------------------------------------

R_VERSION_ARG=""
BUILD_ID=""
BUILD_DIR_ARG=""
STAGES_ARG=""
STAGES_GIVEN=false
SIGN=true
NOTARIZE=true

set_option() {
  case $1 in
    --r-version) R_VERSION_ARG=$2 ;;
    --build-id) BUILD_ID=$2 ;;
    --build-dir) BUILD_DIR_ARG=$2 ;;
    --stages)
      STAGES_ARG=$2
      STAGES_GIVEN=true
      ;;
  esac
}

while [ $# -gt 0 ]; do
  case $1 in
    -h | --help)
      usage
      exit 0
      ;;
    --no-sign)
      SIGN=false
      shift
      ;;
    --no-notarize)
      NOTARIZE=false
      shift
      ;;
    --r-version=* | --build-id=* | --build-dir=* | --stages=*)
      set_option "${1%%=*}" "${1#*=}"
      shift
      ;;
    --r-version | --build-id | --build-dir | --stages)
      if [ $# -lt 2 ]; then
        usage_fail "Option $1 needs a value."
      fi
      case $2 in
        -*) usage_fail "Option $1 needs a value." ;;
      esac
      set_option "$1" "$2"
      shift 2
      ;;
    *) usage_fail "Unknown option: $1" ;;
  esac
done

# The build id: YYYY.MM.N (or test id 0000.0.N)
if [ -z "$BUILD_ID" ]; then
  BUILD_ID="$(/bin/date +%Y.%m).0"
fi
id_pattern='^([0-9]{4}[.](0[1-9]|1[0-2])[.](0|[1-9][0-9]*)|0000[.]0[.](0|[1-9][0-9]*))$'
if ! [[ $BUILD_ID =~ $id_pattern ]]; then
  fail "--build-id must be YYYY.MM.N, for example 2026.12.0 (got: $BUILD_ID)."
fi

# The stages, in their own order, each once
if [ "$STAGES_GIVEN" = true ]; then
  wanted=" "
  old_ifs=$IFS
  set -f
  IFS=,
  for part in $STAGES_ARG; do
    part=$(printf '%s' "$part" | /usr/bin/sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    [ -n "$part" ] || continue
    case " $STAGES_ALL " in
      *" $part "*) wanted="$wanted$part " ;;
      *)
        IFS=$old_ifs
        fail "Unknown stage: $part. Valid stages: $(printf '%s' "$STAGES_ALL" | /usr/bin/sed 's/ /, /g')."
        ;;
    esac
  done
  IFS=$old_ifs
  set +f
  SELECTED=""
  for stage in $STAGES_ALL; do
    case $wanted in
      *" $stage "*) SELECTED="$SELECTED $stage" ;;
    esac
  done
  SELECTED=${SELECTED# }
  [ -n "$SELECTED" ] || fail "--stages needs at least one stage."
else
  SELECTED=$STAGES_ALL
fi

# Stage pkg signs only roots that stage check passed after stage sign signed
# them (pkg_signing_problem() in R/helpers.R), and check comes before sign in
# the order above. So a run that signs and makes the pkg runs check right
# after sign, and only there, whether or not --stages names it.
CHECK_AFTER_SIGN=false
case " $SELECTED " in
  *" sign "*)
    case " $SELECTED " in
      *" pkg "*)
        if [ "$SIGN" = true ]; then
          CHECK_AFTER_SIGN=true
        fi
        ;;
    esac
    ;;
esac
if [ "$CHECK_AFTER_SIGN" = true ]; then
  reordered=""
  for stage in $SELECTED; do
    case $stage in
      check) ;;
      sign) reordered="$reordered sign check" ;;
      *) reordered="$reordered $stage" ;;
    esac
  done
  SELECTED=${reordered# }
fi

# Where things are
INSTALLER=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) ||
  fail "Cannot find the folder of ${BASH_SOURCE[0]}."
CHECKOUT=$(cd -P -- "$INSTALLER/../.." && pwd -P) || fail "Cannot find the ravemanager checkout."
STEPS=$(resolve_path "${RAVE_BUILD_STEPS:-$INSTALLER/steps}")
PINS=$(resolve_path "${RAVE_BUILD_PINS:-$INSTALLER/pins.dcf}")
[ -f "$PINS" ] || fail "No pins file: $PINS"
RSCRIPT=${RAVE_BUILD_RSCRIPT:-$CRAN_RSCRIPT}

# The build folder, outside the checkout: R CMD build copies the checkout
if [ -z "$BUILD_DIR_ARG" ]; then
  BUILD_DIR_ARG="${TMPDIR:-/tmp}/rave-installer/$BUILD_ID"
fi
BUILD=$(resolve_path "$BUILD_DIR_ARG")
case "$(lower "$BUILD")/" in
  "$(lower "$CHECKOUT")"/*)
    fail "The build folder must be outside the ravemanager checkout, because R CMD build copies the checkout: $BUILD_DIR_ARG"
    ;;
esac

full_version='^[0-9]+[.][0-9]+[.][0-9]+$'
if [ -n "$R_VERSION_ARG" ] && [ "$R_VERSION_ARG" != release ] &&
  ! [[ $R_VERSION_ARG =~ $full_version ]]; then
  fail "--r-version must be a full R version such as 4.6.2, or release (got: $R_VERSION_ARG)."
fi

if [ "$(/usr/bin/uname -s)" != Darwin ] || [ "$(/usr/bin/uname -m)" != arm64 ]; then
  fail "The RAVE installer for macOS builds on a Mac with Apple silicon (arm64) only."
fi

# ---- The R-minor guard: before anything is written or downloaded ----------------

if [ ! -f "$RSCRIPT" ] || [ ! -x "$RSCRIPT" ]; then
  fail "CRAN's R is not installed here ($RSCRIPT); install it, or build in CI."
fi
INSTALLED_R=$(/usr/bin/env -i PATH="$SAFE_PATH" HOME="${HOME:-/var/empty}" TMPDIR="${TMPDIR:-/tmp}" \
  LANG=en_US.UTF-8 "$RSCRIPT" --vanilla -e 'cat(R.version$major, ".", R.version$minor, "\n", sep = "")' |
  /usr/bin/tail -n 1)
if ! [[ $INSTALLED_R =~ $full_version ]]; then
  fail "The R at $RSCRIPT did not report its version (got: $INSTALLED_R)."
fi

if [ "$R_VERSION_ARG" = release ]; then
  # The one download before the guard: CRAN's release version
  R_VERSION=$(/usr/bin/curl --fail --location --retry 3 --proto '=https' --proto-redir '=https' \
    --silent --show-error --max-time 60 "$R_RELEASE_URL" |
    /usr/bin/sed -n 's/^Release:[[:space:]]*//p' | /usr/bin/head -n 1 | /usr/bin/tr -d '[:space:]')
  if ! [[ $R_VERSION =~ $full_version ]]; then
    fail "Cannot read R's release version from $R_RELEASE_URL (got: $R_VERSION)."
  fi
elif [ -n "$R_VERSION_ARG" ]; then
  R_VERSION=$R_VERSION_ARG
else
  R_VERSION=$INSTALLED_R
fi

R_MINOR=${R_VERSION%.*}
INSTALLED_MINOR=${INSTALLED_R%.*}
if [ "$R_MINOR" != "$INSTALLED_MINOR" ]; then
  fail "R $R_MINOR is not the R installed here ($INSTALLED_MINOR); build it in CI."
fi

# Every stage has its step, before any stage runs
for stage in $SELECTED; do
  if [ -f "$STEPS/$stage.sh" ] && [ -f "$STEPS/$stage.R" ]; then
    fail "Stage $stage has two steps, $stage.sh and $stage.R, in $STEPS; keep one."
  fi
  if [ ! -f "$STEPS/$stage.sh" ] && [ ! -f "$STEPS/$stage.R" ]; then
    fail "Stage $stage is not built yet: no $stage.sh or $stage.R in $STEPS."
  fi
done

# ---- The build folder ------------------------------------------------------------

BUILD_USER=$(/usr/bin/id -un)
# R_LIBS_USER and R_LIBS_SITE point here, so R adds no user or site library
NO_LIBRARY="$BUILD/no-such-library"

/bin/mkdir -p "$BUILD/logs" "$BUILD/state" "$BUILD/cran" "$BUILD/downloads" "$BUILD/cache" \
  "$BUILD/tools-lib" "$BUILD/smoke" "$BUILD/out" "$BUILD/home" "$BUILD/tmp" \
  "$BUILD/roots/build/library" "$BUILD/roots/shared" "$BUILD/roots/pandoc" \
  "$BUILD/roots/conda" "$BUILD/roots/nodejs" "$BUILD/roots/caddy" "$BUILD/roots/app" \
  "$BUILD/roots/buildtools" ||
  fail "Cannot create the build folder $BUILD."
/bin/rm -rf -- "$NO_LIBRARY"

# R's temporary folder (TMPDIR) for every stage: a new folder in the system's
# temporary folder, removed when the build ends. Not in the build folder: R
# refuses to start when its temporary folder's path has a space or a tab
# ("Fatal error: 'R_TempDir' contains space"), and the build folder may have
# one (~/Dropbox (Personal)/...). The guard's R started with this TMPDIR, so
# its path has neither. ($BUILD/tmp stays: the steps' work folder.)
TMP_BASE=${TMPDIR:-/tmp}
STAGE_TMP=$(/usr/bin/mktemp -d "${TMP_BASE%/}/rave-build.XXXXXX") ||
  fail "Cannot create a temporary folder in $TMP_BASE."
trap '/bin/chmod -R u+w "$STAGE_TMP" 2>/dev/null; /bin/rm -rf -- "$STAGE_TMP"' EXIT

# The steps get HOME=$BUILD/home, and Apple's tools find the keychains
# through HOME: under it codesign, productbuild and notarytool see no
# keychain at all. So the steps name the keychain, by default the login
# keychain of the account that runs this script, and run those tools with
# that account's HOME (RAVE_BUILD_USER_HOME in `hermetic`): codesign also
# looks up the certificates between the identity and Apple's root in the
# keychains HOME gives it.
if [ -z "${RAVE_SIGN_KEYCHAIN:-}" ] && [ -n "${HOME:-}" ]; then
  RAVE_SIGN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
fi

# --no-sign and --no-notarize, for the later stages
printf 'Sign: %s\nNotarize: %s\n' "$SIGN" "$NOTARIZE" >"$BUILD/state/run.dcf" ||
  fail "Cannot write $BUILD/state/run.dcf."

# Runs a command in the build's clean environment: only the variables below,
# and the PASSTHROUGH ones that are set. hermetic <stage> <command> [args...]
hermetic() {
  local stage=$1 name
  shift
  local vars=(
    "PATH=$SAFE_PATH"
    "HOME=$BUILD/home"
    "TMPDIR=$STAGE_TMP"
    "LANG=en_US.UTF-8"
    "USER=$BUILD_USER"
    "LOGNAME=$BUILD_USER"
    "R_LIBS_USER=$NO_LIBRARY"
    "R_LIBS_SITE=$NO_LIBRARY"
    "R_PKG_CACHE_DIR=$BUILD/cache"
    "PKG_USE_BIOCONDUCTOR=false"
    "PKG_SYSREQS=false"
    "PKG_SYSREQS_DB_UPDATE=false"
    "GIT_TERMINAL_PROMPT=0"
    "RAVE_BUILD_DIR=$BUILD"
    "RAVE_BUILD_ID=$BUILD_ID"
    "RAVE_BUILD_R_VERSION=$R_VERSION"
    "RAVE_BUILD_R_MINOR=$R_MINOR"
    "RAVE_BUILD_INSTALLER=$INSTALLER"
    "RAVE_BUILD_PINS=$PINS"
    "RAVE_BUILD_CHECKOUT=$CHECKOUT"
    "RAVE_BUILD_HELPERS=$INSTALLER/R/helpers.R"
    "RAVE_BUILD_RSCRIPT=$RSCRIPT"
    "RAVE_BUILD_SIGN=$SIGN"
    "RAVE_BUILD_NOTARIZE=$NOTARIZE"
    "RAVE_BUILD_STAGE=$stage"
    "RAVE_BUILD_LOG=$BUILD/logs/$stage.log"
    "RAVE_BUILD_USER_HOME=${HOME:-}"
  )
  case $stage in
    library) vars+=("R_LIBS=$BUILD/tools-lib") ;;
    assets) vars+=("R_LIBS=$BUILD/roots/build/library" "R_USER_DATA_DIR=$BUILD/roots/shared") ;;
    python) vars+=("R_LIBS=$BUILD/roots/build/library") ;;
  esac
  for name in $PASSTHROUGH; do
    if [ -n "${!name+set}" ]; then
      vars+=("$name=${!name}")
    fi
  done
  /usr/bin/env -i "${vars[@]}" "$@"
}

# Runs one stage: one line on stdout; on failure, the end of its log on stderr
run_stage() {
  local stage=$1 step log start status seconds
  log="$BUILD/logs/$stage.log"
  if [ -f "$STEPS/$stage.sh" ]; then
    step="$STEPS/$stage.sh"
  else
    step="$STEPS/$stage.R"
  fi
  printf '%s ... ' "$stage"
  start=$(/bin/date +%s)
  {
    printf '== Stage %s of build %s, started %s\n' "$stage" "$BUILD_ID" "$(/bin/date '+%Y-%m-%d %H:%M:%S %z')"
    printf '== Step: %s\n' "$step"
  } >"$log"
  (
    cd -- "$BUILD" || exit 1
    case $step in
      *.sh) hermetic "$stage" /bin/bash "$step" ;;
      *) hermetic "$stage" "$RSCRIPT" --vanilla "$step" ;;
    esac
  ) >>"$log" 2>&1 </dev/null
  status=$?
  seconds=$(($(/bin/date +%s) - start))
  if [ "$status" -eq 0 ]; then
    printf 'done (%d s)\n' "$seconds"
    return 0
  fi
  printf 'failed (%d s)\n' "$seconds"
  {
    printf 'Stage %s failed (exit status %d). The end of its log:\n' "$stage" "$status"
    /usr/bin/tail -n 20 "$log" | /usr/bin/sed 's/^/  /'
    printf 'Log: %s\n' "$log"
  } >&2
  return 1
}

# ---- The stages ------------------------------------------------------------------

printf 'RAVE installer build %s for R %s (the R installed here: %s)\n' "$BUILD_ID" "$R_VERSION" "$INSTALLED_R"
printf 'Build folder: %s\n' "$BUILD"
if [ "$SIGN" = false ] || [ "$NOTARIZE" = false ]; then
  printf 'Sign: %s, notarize: %s\n' "$SIGN" "$NOTARIZE"
fi
if [ "$CHECK_AFTER_SIGN" = true ]; then
  printf 'Stage check runs after stage sign, on the signed roots.\n'
fi

for stage in $SELECTED; do
  run_stage "$stage" || exit 1
done

printf 'Build %s: the stages ran (%s). Logs: %s\n' "$BUILD_ID" "$SELECTED" "$BUILD/logs"
