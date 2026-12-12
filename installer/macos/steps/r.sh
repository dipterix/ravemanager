#!/bin/bash

# Stage r of the RAVE installer build (installer/macos/build.sh runs it).
#
# Downloads CRAN's R installer pkg for the build's R version into $BUILD/cran,
# checks that it is signed with a Developer ID Installer certificate issued by
# Apple (pkgutil --check-signature, signer logged) and that Gatekeeper accepts
# it (spctl --assess --type install), expands it (pkgutil --expand), and
# records in $BUILD/state/r.dcf what later stages need: RVersion, RMinor,
# FrameworkDir (the Versions/<dir> in the R-fw component's Bom), MinMacOS (the
# Distribution's os-version min, else the macOS of the pkg's CRAN folder),
# RPkg, RPkgSHA256 and RPkgSigner. It never installs R. It also checks that
# the R installed here is the arm64 R in that framework folder, which the
# library's packages are built against.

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
VERSION=$RAVE_BUILD_R_VERSION

url=$(rcall 'cat(cran_r_pkg_url(Sys.getenv("RAVE_BUILD_R_VERSION")), "\n", sep = "")' | /usr/bin/tail -n 1) ||
  fail "No CRAN URL for R $VERSION."
case $url in
  https://*.pkg) ;;
  *) fail "No CRAN URL for R $VERSION (got: $url)." ;;
esac
pkg="$BUILD/cran/$(/usr/bin/basename "$url")"
echo "R $VERSION: $url"

rcall 'invisible(download_https(commandArgs(TRUE)[[1]], commandArgs(TRUE)[[2]]))' "$url" "$pkg" ||
  fail "Cannot download $url"
sha=$(/usr/bin/shasum -a 256 "$pkg" | /usr/bin/cut -c 1-64) || fail "Cannot hash $pkg"

# Signed by a Developer ID Installer certificate that Apple issued
echo "== pkgutil --check-signature"
signature=$(/usr/sbin/pkgutil --check-signature "$pkg" 2>&1)
status=$?
printf '%s\n' "$signature"
[ "$status" -eq 0 ] || fail "pkgutil --check-signature failed (exit status $status) on $pkg"
case $signature in
  *'Status: signed by a developer certificate issued by Apple'*) ;;
  *) fail "$pkg is not signed by a developer certificate issued by Apple." ;;
esac
signer=$(printf '%s\n' "$signature" |
  /usr/bin/sed -n 's/^[[:space:]]*1\.[[:space:]]*\(Developer ID Installer: .*\)$/\1/p' | /usr/bin/head -n 1)
[ -n "$signer" ] || fail "$pkg is not signed with a Developer ID Installer certificate."
echo "Signer: $signer"

# Gatekeeper accepts it for installing (notarized)
echo "== spctl --assess --type install"
/usr/sbin/spctl --assess --type install -vv "$pkg" 2>&1 ||
  fail "Gatekeeper does not accept $pkg for installing (spctl --assess --type install)."

# Expanded, to read the framework folder and the minimum macOS
expanded="$BUILD/cran/R-$VERSION-arm64"
/bin/rm -rf -- "$expanded"
/usr/sbin/pkgutil --expand "$pkg" "$expanded" || fail "pkgutil --expand failed on $pkg"
[ -f "$expanded/Distribution" ] || fail "$pkg has no Distribution file."

# The R framework component: identifier ...R.fw.pkg in its PackageInfo, or the
# folder R-fw.pkg
component=""
count=0
for info in "$expanded"/*.pkg/PackageInfo; do
  [ -f "$info" ] || continue
  if /usr/bin/grep -Eq 'identifier="[^"]*[.]R[.]fw[.]pkg"' "$info"; then
    component=$(/usr/bin/dirname "$info")
    count=$((count + 1))
  fi
done
if [ "$count" -eq 0 ] && [ -f "$expanded/R-fw.pkg/Bom" ]; then
  component="$expanded/R-fw.pkg"
  count=1
fi
[ "$count" -eq 1 ] || fail "Expected one R framework component in $pkg, found $count: $(/bin/ls "$expanded")"
echo "R framework component: $(/usr/bin/basename "$component")"
/usr/bin/grep -o '<pkg-info[^>]*>' "$component/PackageInfo" | /usr/bin/head -n 1

bom="$BUILD/cran/R-$VERSION-arm64-fw-bom.txt"
/usr/bin/lsbom -s "$component/Bom" >"$bom" || fail "lsbom failed on $component/Bom"

rcall '
args <- commandArgs(TRUE)
bom <- readLines(args[[1]], warn = FALSE)
check_installed_r(framework_dir_from_payload(bom))
facts <- record_r_pkg_facts(
  Sys.getenv("RAVE_BUILD_DIR"), Sys.getenv("RAVE_BUILD_R_VERSION"),
  bom_paths = bom, distribution = readLines(args[[2]], warn = FALSE),
  pkg = args[[3]], sha256 = args[[4]], signer = args[[5]]
)
for (name in names(facts)) cat(name, ": ", facts[[name]], "\n", sep = "")
' "$bom" "$expanded/Distribution" "$pkg" "$sha" "$signer" || fail "Cannot record the facts of $pkg"
