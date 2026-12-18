# Stage sign of the RAVE installer build (installer/macos/build.sh runs it).
#
# Signs the roots' code so that Apple notarizes the pkg, which requires
# every Mach-O file in it to be signed with a Developer ID and a secure
# timestamp, programs with the hardened runtime (sign_roots() in
# R/helpers.R):
#   - removes the debug-symbol folders (*.dSYM): their DWARF files are Mach-O
#     files that codesign signs only as plain files, with the signature in
#     extended attributes, which the pkg's payload leaves out
#   - signs every Mach-O file of roots/build, shared, pandoc, buildtools,
#     conda, nodejs and caddy that is not signed so yet, with RAVE_SIGN_APP (the
#     Developer ID Application identity), the hardened runtime and a
#     timestamp from timestamp.apple.com; files already signed so (pandoc's
#     and Node.js's own releases) are kept. Object files (Mach-O type 1, such
#     as Python's config/python.o) are left out: codesign does not sign them.
#   - programs (Mach-O type 2) under roots/conda get the entitlements in
#     installer/macos/entitlements/conda.plist (JIT, library validation off,
#     as R's own), and a node not signed as Node.js signs it gets
#     entitlements/node.plist; a program counts as signed only when its
#     signature carries every entitlement its file names
#   - signs roots/app/RAVE.app as a bundle, the same way: its program
#     (Contents/MacOS/RAVE, compiled by stage app) with the hardened runtime
#     and no entitlements, since its WKWebView runs the page in WebKit's own
#     processes; rave-app.sh is sealed with the bundle's resources
#   - checks every one again (codesign --verify --strict)
#   - rewrites roots/build/LOCK, because the signatures change the package
#     folders' tree hashes
# RAVE_SIGN_KEYCHAIN names the keychain that holds the identity (build.sh
# gives the login keychain by default), and codesign runs with the HOME of
# the account that runs build.sh (RAVE_BUILD_USER_HOME), whose keychains
# hold the certificates between the identity and Apple's root. A batch of
# files that codesign fails to sign is tried again, up to 3 times in all,
# RAVE_BUILD_RETRY_WAIT seconds (default 30) times the tries so far apart.
# RAVE_SIGN_APP=- signs ad hoc, for tests: Apple does not notarize that.
# With --no-sign it signs nothing.
# Records Signed, SignIdentity, SignedFiles, KeptFiles, RemovedDebugFolders
# and SignedAt in $BUILD/state/sign.dcf. Stage check must pass again after
# this stage before stage pkg signs the product; a build.sh run that signs
# and makes the pkg runs check right after this stage.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  unlink(file.path(ctx$state, "sign.dcf"))
  if (!ctx$sign) {
    build_say("Not signing: the build runs with --no-sign.")
    build_state_write(ctx$dir, "sign", list(Signed = "false"))
  } else {
    identity <- Sys.getenv("RAVE_SIGN_APP")
    if (!nzchar(identity)) {
      stop("Set RAVE_SIGN_APP to the Developer ID Application identity, or build with --no-sign.", call. = FALSE)
    }
    keychain <- if (identical(identity, "-")) "" else Sys.getenv("RAVE_SIGN_KEYCHAIN")
    home <- Sys.getenv("RAVE_BUILD_USER_HOME")
    relative <- function(paths) sub(paste0(normalizePath(ctx$dir), "/"), "", paths, fixed = TRUE)

    build_say("== Signing with ", identity, if (nzchar(keychain)) paste0(" (keychain ", keychain, ")"))
    if (nzchar(home)) {
      build_say("codesign runs with HOME=", home)
    }
    res <- sign_roots(file.path(ctx$dir, "roots"), identity, keychain, home = home,
                      entitlements_dir = file.path(ctx$installer, "entitlements"))
    build_say("Debug-symbol folders removed: ", length(res$removed))
    if (length(res$removed)) {
      writeLines(paste0("  ", relative(res$removed)))
    }
    build_say("Signed: ", length(res$signed), " of ", length(res$targets))
    if (length(res$signed)) {
      writeLines(paste0("  ", relative(res$signed)))
    }
    kept <- setdiff(res$targets, res$signed)
    build_say("Kept, already signed so: ", length(kept))
    if (length(kept)) {
      writeLines(paste0("  ", relative(kept)))
    }

    lock_path <- file.path(ctx$roots$build, "LOCK")
    if (file.exists(lock_path)) {
      lock <- library_lock(ctx$library)
      write_lock(lock_path, lock)
      build_say("== LOCK rewritten with the signed package folders' tree hashes: ", nrow(lock), " packages")
    }

    build_state_write(ctx$dir, "sign", list(
      Signed = "true", SignIdentity = identity, SignedFiles = length(res$signed), KeptFiles = length(kept),
      RemovedDebugFolders = length(res$removed), SignedAt = build_now()
    ))
    build_say("Signed the roots with ", identity, ". Run stage check again before stage pkg.")
  }
})
