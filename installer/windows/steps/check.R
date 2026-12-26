# Stage check of the RAVE installer build for Windows (build.py runs it).
# steps/check.py runs after it, when every check here passed.
#
# The gate: each check that fails fails the build. This half makes those that
# macOS makes too (installer/macos/steps/check.R describes them):
#   ravemanager: <version> / loaded: <n>/<n> / pandoc: <version> /
#   python: <version>, ... / node: v<version>
# Nothing here downloads: every R and Python runs with a dead proxy.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  unlink(file.path(ctx$state, "check.dcf"))
  facts <- build_state_need(build_state_read(ctx$dir), c("PandocVersion", "PythonVersion", "NodeVersion"))
  if (!file.exists(file.path(ctx$roots$build, "BUILD"))) {
    stop("roots/build has no BUILD: run stage info first.", call. = FALSE)
  }
  dead <- stats::setNames(rep(.build_dead_proxy, length(.build_proxy_vars)), .build_proxy_vars)
  build_go_offline()

  checks <- list(
    check_ravemanager(ctx),
    check_library_loads(ctx, env = dead),
    check_pandoc(file.path(ctx$roots$pandoc, "pandoc.exe"), facts[["PandocVersion"]]),
    check_python_env(ctx$roots$conda, facts[["PythonVersion"]], env = dead),
    check_node(file.path(ctx$roots$nodejs, "node.exe"), facts[["NodeVersion"]])
  )
  build_say("== Summary")
  for (check in checks) {
    build_say(check$line)
  }
  if (!all(vapply(checks, `[[`, logical(1), "ok"))) {
    quit(save = "no", status = 1L)
  }
})
