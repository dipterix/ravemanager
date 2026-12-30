# Stage check of the RAVE installer build (installer/macos/build.sh runs it).
#
# The gate: each check that fails fails the build.
#   (a) links:  every Mach-O file under roots/build, pandoc, nodejs and conda
#               links only what the allowlist allows (link_violations()), for
#               the FrameworkDir of CRAN's R pkg (stage r); under roots/conda,
#               links into conda's final folder /Applications/rave/ExternBin/
#               conda are allowed too (its own libraries, as stage python
#               wrote them)
#   (b) loaded: every package in roots/build/library loads, in one fresh R
#               that has no other library; afterwards every loaded namespace
#               comes from that library, or is a base or recommended package
#               from R's own library
#   (c) the library's ravemanager has the checkout's version
#   (d) pandoc: roots/pandoc/pandoc --version runs and reports the pin
#   (e) smoke:  a smoke root laid out like /Applications/rave answers HTTP 200
#               on http://127.0.0.1:8799/ within 180 s of `rave start`, and
#               the start changed nothing in the root that a standard account
#               could not change in a real install (smoke_snapshot(): all but
#               the inside of the subject data folders, of R/threeBrain and
#               of UserPreferences/shared/users)
#               (skipped when (a) to (d) did not pass; the smoke root links
#               roots/conda as ExternBin/conda, because the rave command
#               runs with its Python, and has no Node.js; (f) to (h) do not
#               decide it)
#   (f) python: roots/conda's environment, run isolated (python -I) and
#               offline, imports every module in python_check_modules, `pip
#               check` passes, and Jupyter's R kernel is registered inside it
#   (g) node:   roots/nodejs/bin/node --version reports the pin
#   (h) entitlements: when the roots are signed (state Signed: true), every
#               program under roots/conda and roots/nodejs carries the JIT and
#               library-validation entitlements; skipped when they are not
#   (i) app:    when the roots are signed, roots/app/RAVE.app's Info.plist
#               sets NSAppTransportSecurity/NSAllowsLocalNetworking to true
#               and codesign --verify --strict passes (app_problems()); the
#               app is not started. Skipped when the roots are not signed: a
#               run that does not sign runs stage check before stage app.
# The log ends with one line per check, in this order:
#   ravemanager: <version> / links: 0 violations / loaded: <n>/<n> /
#   pandoc: <version> / smoke: HTTP 200 / python: <version>, ... /
#   node: v<version> / entitlements: <n> programs /
#   app: NSAllowsLocalNetworking set, signature verified
# When every check passes it records CheckedAt in $BUILD/state/check.dcf
# (stage pkg signs the product only when that is later than stage sign);
# a check that fails leaves no CheckedAt.
# Nothing here downloads: every R and the smoke start run with a dead proxy.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  unlink(file.path(ctx$state, "check.dcf"))
  state <- build_state_read(ctx$dir)
  facts <- build_state_need(state, c("FrameworkDir", "RMinor", "PandocVersion", "PythonVersion",
                                     "NodeVersion"))
  if (!file.exists(file.path(ctx$roots$build, "BUILD"))) {
    stop("roots/build has no BUILD: run stage info first.", call. = FALSE)
  }
  if (!dir.exists(ctx$library)) {
    stop("roots/build has no library: run stage library first.", call. = FALSE)
  }
  dead <- stats::setNames(rep(.build_dead_proxy, length(.build_proxy_vars)), .build_proxy_vars)
  build_go_offline()
  summary <- character()
  passed <- logical()

  # (a) links
  build_say("== Links (otool -L), for R.framework/Versions/", facts[["FrameworkDir"]])
  links <- check_links(c(ctx$roots$build, ctx$roots$pandoc, ctx$roots$nodejs), facts[["FrameworkDir"]])
  conda_links <- check_links(ctx$roots$conda, facts[["FrameworkDir"]], extra = paste0(rave_conda_path, "/"))
  links <- list(files = c(links$files, conda_links$files),
                violations = rbind(links$violations, conda_links$violations))
  build_say("Mach-O files: ", length(links$files))
  if (nrow(links$violations)) {
    for (i in seq_len(nrow(links$violations))) {
      build_say("  ", links$violations$file[[i]], " links ", links$violations$dependency[[i]])
    }
  }
  passed[["links"]] <- nrow(links$violations) == 0L
  summary <- c(summary, sprintf("links: %d violations", nrow(links$violations)))

  # (b) every package loads, from the shipped library only
  loads <- check_library_loads(ctx, env = dead)
  passed[["loaded"]] <- loads$ok
  summary <- c(summary, loads$line)

  # (c) the library's ravemanager is the checkout's
  manager <- check_ravemanager(ctx)
  passed[["ravemanager"]] <- manager$ok
  summary <- c(manager$line, summary)

  # (d) pandoc runs and is the pinned version
  pandoc <- check_pandoc(file.path(ctx$roots$pandoc, "pandoc"), facts[["PandocVersion"]])
  passed[["pandoc"]] <- pandoc$ok
  summary <- c(summary, pandoc$line)

  # (e) the smoke start
  if (all(passed[c("links", "loaded", "ravemanager", "pandoc")])) {
    build_say("== Smoke start: ", file.path(ctx$smoke, "rave"))
    smoke_log <- file.path(ctx$logs, "check-smoke.log")
    unlink(smoke_log)
    smoke <- tryCatch({
      if (!file.exists(file.path(ctx$roots$conda, "bin", "python"))) {
        stop("roots/conda has no bin/python: run stage python first.", call. = FALSE)
      }
      layout <- smoke_layout(ctx$smoke, ctx$roots$build, ctx$roots$shared, ctx$roots$pandoc,
                             conda_root = ctx$roots$conda, r_minor = facts[["RMinor"]])
      before <- smoke_snapshot(layout)
      res <- smoke_start(layout, rscript = ctx$rscript, log = smoke_log, port = 8799L,
                         timeout = 180)
      # After the start's processes are stopped: nothing writes any more
      res$changes <- snapshot_changes(before, smoke_snapshot(layout))
      res
    }, error = function(e) {
      list(ok = FALSE, status = "000", seconds = NA, exited = NA, changes = character(),
           error = conditionMessage(e))
    })
    if (!is.null(smoke$error)) {
      build_say("The smoke start failed: ", smoke$error)
    }
    build_say("Smoke log: ", smoke_log)
    if (length(smoke$changes)) {
      build_say("The smoke start changed what only an administrator can change in a real ",
                "install (", length(smoke$changes), " paths):")
      writeLines(paste0("  ", utils::head(smoke$changes, 40L)))
      if (length(smoke$changes) > 40L) {
        build_say("  and ", length(smoke$changes) - 40L, " more")
      }
    }
    if (!smoke$ok && file.exists(smoke_log)) {
      build_say("The end of the smoke log:")
      writeLines(paste0("  ", utils::tail(readLines(smoke_log, warn = FALSE), 40L)))
    }
    passed[["smoke"]] <- isTRUE(smoke$ok) && !length(smoke$changes)
    summary <- c(summary, if (passed[["smoke"]]) {
      sprintf("smoke: HTTP %s", smoke$status)
    } else if (isTRUE(smoke$ok)) {
      sprintf("smoke: HTTP %s, but %d paths changed in admin-controlled folders", smoke$status,
              length(smoke$changes))
    } else if (isTRUE(smoke$exited)) {
      sprintf("smoke: HTTP %s; rave start ended after %s s", smoke$status, smoke$seconds)
    } else {
      sprintf("smoke: HTTP %s after %s s", smoke$status, smoke$seconds)
    })
  } else {
    passed[["smoke"]] <- FALSE
    summary <- c(summary, "smoke: skipped, an earlier check failed")
  }

  # (f) the shipped Python, isolated and offline
  python <- check_python_env(ctx$roots$conda, facts[["PythonVersion"]], env = dead)
  passed[["python"]] <- python$ok
  summary <- c(summary, python$line)

  # (g) node runs and is the pinned version
  node <- check_node(file.path(ctx$roots$nodejs, "bin", "node"), facts[["NodeVersion"]])
  passed[["node"]] <- node$ok
  summary <- c(summary, node$line)

  # (h) entitlements, once the roots are signed
  if (identical(unname(state["Signed"]), "true")) {
    build_say("== Entitlements of the programs under roots/conda and roots/nodejs")
    ents <- entitlement_problems(c(ctx$roots$conda, ctx$roots$nodejs))
    for (path in names(ents)) {
      build_say("  ", path, ": ", ents[[path]])
    }
    n_programs <- attr(ents, "programs")
    passed[["entitlements"]] <- !length(ents)
    summary <- c(summary, if (passed[["entitlements"]]) {
      sprintf("entitlements: %d programs", n_programs)
    } else {
      sprintf("entitlements: %d of %d programs lack them", length(ents), n_programs)
    })
  } else {
    summary <- c(summary, "entitlements: skipped, the roots are not signed")
  }

  # (i) RAVE.app, once the roots are signed
  if (identical(unname(state["Signed"]), "true")) {
    build_say("== RAVE.app: ", file.path(ctx$roots$app, "RAVE.app"))
    app <- app_problems(ctx$roots$app)
    for (problem in app) {
      build_say(problem)
    }
    passed[["app"]] <- !length(app)
    summary <- c(summary, if (passed[["app"]]) {
      "app: NSAllowsLocalNetworking set, signature verified"
    } else {
      sprintf("app: %d problems, see above", length(app))
    })
  } else {
    summary <- c(summary, "app: skipped, the roots are not signed")
  }

  build_say("== Summary")
  writeLines(summary)
  if (!all(passed)) {
    quit(save = "no", status = 1L)
  }
  build_state_write(ctx$dir, "check", list(CheckedAt = build_now()))
})
