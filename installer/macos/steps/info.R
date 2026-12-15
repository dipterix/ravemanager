# Stage info of the RAVE installer build (installer/macos/build.sh runs it).
#
# Writes what the build root needs besides its library, from the facts the
# earlier stages recorded in $BUILD/state:
#   roots/build/BUILD        the BUILD record (write_build(): exactly its fields)
#   roots/build/profile.dcf  the pkg's profile template (write_installer_profile())
#   roots/build/share/launcher/launcher.dcf
#                            the launcher's own profile: the same paths
#                            (write_installer_profile()); `rave launcher` applies it
#   roots/build/bin/rave     payload/bin/rave, mode 755
#   roots/build/uninstall.sh payload/uninstall.sh, mode 755, when it exists
# It downloads nothing.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  state <- build_state_read(ctx$dir)
  facts <- build_state_need(state, c(
    "RVersion", "RMinor", "FrameworkDir", "MinMacOS", "RavemanagerCommit",
    "PipelinesCommit", "GistsCommit", "Templates", "PandocVersion", "PythonVersion",
    "MiniforgeVersion", "NodeVersion"
  ))
  if (!identical(facts[["RVersion"]], ctx$r_version)) {
    stop(sprintf("stage r recorded R %s, but this build is for R %s; run stage r again.",
                 facts[["RVersion"]], ctx$r_version), call. = FALSE)
  }
  if (!file.exists(file.path(ctx$library, "ravemanager", "DESCRIPTION"))) {
    stop(sprintf("%s has no ravemanager: run stage library first.", ctx$library), call. = FALSE)
  }
  build_root <- ctx$roots$build

  # BUILD
  fields <- list(
    BuildId = ctx$id,
    Date = format(Sys.Date()),
    RVersion = facts[["RVersion"]],
    RMinor = facts[["RMinor"]],
    FrameworkDir = facts[["FrameworkDir"]],
    Arch = "arm64",
    MinMacOS = facts[["MinMacOS"]],
    RavemanagerCommit = facts[["RavemanagerCommit"]],
    PipelinesCommit = facts[["PipelinesCommit"]],
    GistsCommit = facts[["GistsCommit"]],
    PandocVersion = facts[["PandocVersion"]],
    PythonVersion = facts[["PythonVersion"]],
    MiniforgeVersion = facts[["MiniforgeVersion"]],
    NodeVersion = facts[["NodeVersion"]],
    Templates = facts[["Templates"]]
  )
  write_build(file.path(build_root, "BUILD"), fields)
  build_say("Wrote ", file.path(build_root, "BUILD"), ":")
  writeLines(paste0("  ", readLines(file.path(build_root, "BUILD"))))

  # The profile template
  write_installer_profile(file.path(build_root, "profile.dcf"))
  build_say("Wrote ", file.path(build_root, "profile.dcf"))
  launcher <- file.path(build_root, "share", "launcher")
  dir.create(launcher, showWarnings = FALSE, recursive = TRUE)
  write_installer_profile(file.path(launcher, "launcher.dcf"))
  build_say("Wrote ", file.path(launcher, "launcher.dcf"))

  # The rave command
  bin <- file.path(build_root, "bin")
  dir.create(bin, showWarnings = FALSE, recursive = TRUE)
  rave <- file.path(bin, "rave")
  if (!file.copy(file.path(ctx$installer, "payload", "bin", "rave"), rave, overwrite = TRUE)) {
    stop("Cannot copy payload/bin/rave to ", rave, call. = FALSE)
  }
  Sys.chmod(rave, "755", use_umask = FALSE)
  build_say("Copied payload/bin/rave to ", rave)

  # The uninstaller, once the payload has it
  uninstall <- file.path(ctx$installer, "payload", "uninstall.sh")
  target <- file.path(build_root, "uninstall.sh")
  if (file.exists(uninstall)) {
    if (!file.copy(uninstall, target, overwrite = TRUE)) {
      stop("Cannot copy payload/uninstall.sh to ", target, call. = FALSE)
    }
    Sys.chmod(target, "755", use_umask = FALSE)
    build_say("Copied payload/uninstall.sh to ", target)
  } else {
    unlink(target)
    build_say("installer/macos/payload/uninstall.sh does not exist yet; this build has no uninstall.sh.")
  }

  # The library's ravemanager came from the checkout at stage library
  now <- tryCatch(checkout_commit(ctx$checkout), error = function(e) conditionMessage(e))
  if (!identical(now, facts[["RavemanagerCommit"]])) {
    build_say("Note: the checkout is now at ", now, "; the library's ravemanager was built from ",
              facts[["RavemanagerCommit"]], ".")
  }
})
