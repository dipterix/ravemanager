# NOTE: OS-specific
# Stage check of the RAVE .deb build (installer/linux/build.py runs it).
# steps/check.py runs after it, when every check here passed.
#
# The gate: each check that fails fails the build. This half makes those that
# macOS and Windows make too (installer/macos/steps/check.R describes them):
#   ravemanager: <version> / loaded: <n>/<n> / pandoc: <version> /
#   python: <version>, ... / node: v<version>, or node: none
# A build for arm64 has no antspyx (stage python, PythonLeftOut), so its Python
# check leaves out ants; a build without stage nodejs has no Node.js, and the
# node line says so. Nothing here downloads: every R and Python runs with a dead
# proxy.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  unlink(file.path(ctx$state, "check.dcf"))
  state <- build_state_read(ctx$dir)
  facts <- build_state_need(state, c("PandocVersion", "PythonVersion", "PythonLeftOut"))
  if (!file.exists(file.path(ctx$roots$build, "BUILD"))) {
    stop(ctx$roots$build, " has no BUILD: run stage info first.", call. = FALSE)
  }
  dead <- stats::setNames(rep(.build_dead_proxy, length(.build_proxy_vars)), .build_proxy_vars)
  build_go_offline()

  left_out <- trimws(strsplit(facts[["PythonLeftOut"]], ",", fixed = TRUE)[[1]])
  modules <- python_check_modules
  if ("antspyx" %in% left_out) {
    modules <- setdiff(modules, "ants")
    build_say("This build has no antspyx (stage python left it out), so the Python check leaves out ants.")
  }
  node <- if ("NodeVersion" %in% names(state)) {
    check_node(file.path(ctx$roots$nodejs, "bin", "node"), state[["NodeVersion"]])
  } else {
    list(ok = TRUE, line = "node: none, this build has no Node.js (stage nodejs did not run)")
  }

  checks <- list(
    check_ravemanager(ctx),
    check_library_loads(ctx, env = dead),
    check_pandoc(file.path(ctx$roots$pandoc, "pandoc"), facts[["PandocVersion"]]),
    check_python_env(ctx$roots$conda, facts[["PythonVersion"]], env = dead, modules = modules),
    node
  )
  build_say("== Summary")
  for (check in checks) {
    build_say(check$line)
  }
  if (!all(vapply(checks, `[[`, logical(1), "ok"))) {
    quit(save = "no", status = 1L)
  }
})
