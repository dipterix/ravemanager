# Stage info of the RAVE installer build for Windows (build.py runs it).
# steps/info.py runs after it.
#
# Writes, from the facts the earlier stages recorded in $BUILD/state:
#   roots/build/BUILD        the BUILD record (write_build(): exactly its fields)
#   roots/build/profile.dcf  the profile template (write_installer_profile()),
#                            with {root} for the folder of the programs, {files}
#                            for the account's RAVE folder and {temp} for its
#                            folder of temporary files: only the setup knows
#                            them, and postinstall.py puts them in
#   roots/python/LOCK        the small Python and its packages, a record each,
#                            as conda's LOCK lists its own
# It downloads nothing.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  state <- build_state_read(ctx$dir)
  taken <- c("RVersion", "RMinor", "RavemanagerCommit", "PipelinesCommit", "GistsCommit",
             "PandocVersion", "PythonVersion", "MiniforgeVersion", "NodeVersion", "Templates")
  facts <- build_state_need(state, c(taken, "SmallPythonVersion"))
  if (!identical(facts[["RVersion"]], ctx$r_version)) {
    stop(sprintf("stage r recorded R %s, but this build is for R %s; run stage r again.",
                 facts[["RVersion"]], ctx$r_version), call. = FALSE)
  }
  if (!file.exists(file.path(ctx$library, "ravemanager", "DESCRIPTION"))) {
    stop(sprintf("%s has no ravemanager: run stage library first.", ctx$library), call. = FALSE)
  }

  # BUILD
  path <- file.path(ctx$roots$build, "BUILD")
  write_build(path, c(BuildId = ctx$id, Date = format(Sys.Date()), Arch = "x64", facts[taken]))
  build_say("Wrote ", path, ":")
  writeLines(paste0("  ", readLines(path)))

  # The profile template
  path <- file.path(ctx$roots$build, "profile.dcf")
  write_installer_profile(
    path, root = "{root}", files = "{files}", comments = "{files}/comments",
    runtime_root = "{temp}/tmp-rave-cache-{user_md5}",
    bin = file.path("{root}", c("bin", "ExternBin/R/bin/x64", "ExternBin/pandoc", "ExternBin/nodejs",
                                conda_windows_path("ExternBin/conda/envs/rave-rpymat-conda-env"),
                                "ExternBin/conda/condabin"))
  )
  build_say("Wrote ", path)

  # LOCK of the small Python
  rows <- c(
    list(c(Environment = "python", Package = "python", Version = facts[["SmallPythonVersion"]],
           Repository = "python.org", License = "PSF-2.0")),
    .python_prefix_lock(ctx$roots$python, "python")
  )
  path <- file.path(ctx$roots$python, "LOCK")
  .write_dcf(do.call(rbind, rows), path)
  build_say("Wrote ", path, ": ", length(rows), " packages")

  # The library's ravemanager came from the checkout at stage library
  now <- tryCatch(checkout_commit(ctx$checkout), error = function(e) conditionMessage(e))
  if (!identical(now, facts[["RavemanagerCommit"]])) {
    build_say("Note: the checkout is now at ", now, "; the library's ravemanager was built from ",
              facts[["RavemanagerCommit"]], ".")
  }
})
