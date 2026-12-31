# NOTE: OS-specific
# Stage info of the RAVE .deb build (installer/linux/build.py runs it).
# steps/info.py runs after it.
#
# Writes, from the facts the earlier stages recorded in $BUILD/state:
#   roots/build/BUILD        the BUILD record (write_build(): exactly its fields,
#                            the Linux ones). NodeVersion is "none" when stage
#                            nodejs did not run: such a build has no Node.js.
#   roots/build/profile.dcf  the profile template (write_installer_profile()),
#                            with root /opt/rave, each account's comments in
#                            ~/.local/share/RAVE/comments, and paths/conda_env,
#                            the folder of RAVE's Python, which sets rpymat's
#                            variables although there is no conda program
# roots/build is /opt/rave/r<x.y>. It downloads nothing.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  state <- build_state_read(ctx$dir)
  taken <- c("RVersion", "RMinor", "Arch", "RavemanagerCommit", "PipelinesCommit", "GistsCommit",
             "PandocVersion", "PythonVersion", "Templates")
  facts <- build_state_need(state, taken)
  if (!identical(facts[["RVersion"]], ctx$r_version)) {
    stop(sprintf("stage r recorded R %s, but this build is for R %s; run stage r again.",
                 facts[["RVersion"]], ctx$r_version), call. = FALSE)
  }
  if (!identical(format(getRversion()), facts[["RVersion"]])) {
    stop(sprintf("stage r recorded R %s, but R %s runs this step; run stage r again.",
                 facts[["RVersion"]], format(getRversion())), call. = FALSE)
  }
  if (!file.exists(file.path(ctx$library, "ravemanager", "DESCRIPTION"))) {
    stop(sprintf("%s has no ravemanager: run stage library first.", ctx$library), call. = FALSE)
  }
  node <- if ("NodeVersion" %in% names(state)) state[["NodeVersion"]] else "none"
  if (identical(node, "none")) {
    build_say("Stage nodejs did not run: this build has no Node.js (BUILD records NodeVersion: none).")
  }

  # BUILD
  path <- file.path(ctx$roots$build, "BUILD")
  write_build(path, c(BuildId = ctx$id, Date = format(Sys.Date()), facts[taken], NodeVersion = node))
  build_say("Wrote ", path, ":")
  writeLines(paste0("  ", readLines(path)))

  # The profile template
  path <- file.path(ctx$roots$build, "profile.dcf")
  write_installer_profile(path, root = ctx$root, comments = "~/.local/share/RAVE/comments",
                          conda_env = file.path(ctx$roots$conda, "envs", "rave-rpymat-conda-env"))
  build_say("Wrote ", path, ":")
  writeLines(paste0("  ", readLines(path)))

  # The library's ravemanager came from the checkout at stage library
  now <- tryCatch(checkout_commit(ctx$checkout), error = function(e) conditionMessage(e))
  if (!identical(now, facts[["RavemanagerCommit"]])) {
    build_say("Note: the checkout is now at ", now, "; the library's ravemanager was built from ",
              facts[["RavemanagerCommit"]], ".")
  }
})
