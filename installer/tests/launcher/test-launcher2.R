# start_launcher2() with stand-ins, files in scratch folders: a `rave` that
# does nothing, and a bash "python" that notes how it was run. Windows runs no
# bash: there a real Python (test_python()) runs a stand-in manage.py that
# notes the same. Nothing here runs the real launcher, rave or network.

# What the stand-in manage.py of Windows does, as the bash "python" does it
launcher2_manage_code <- c(
  "import os, sys",
  "def value(name):",
  "    return os.environ.get(name, '')",
  "with open(value('FAKE_PY_TRACE'), 'a', encoding='utf-8', newline='\\n') as trace:",
  "    print('python:', sys.orig_argv[0].replace('\\\\', '/'), file=trace)",
  "    print('args:', *sys.orig_argv[1:], file=trace)",
  "    for key, name in {'home': 'HOME', 'rave': 'RAVE', 'caddy': 'CADDY', 'assets': 'ASSETS', 'zone': 'TIME_ZONE',",
  "                      'comments': 'COMMENTS', 'vanilla': 'VANILLA_COMMENTS'}.items():",
  "        print(key + ':', value('RAVE_LAUNCHER2_' + name), file=trace)",
  "    print('nobytecode:', value('PYTHONDONTWRITEBYTECODE'), file=trace)",
  "    print('#end', file=trace)",
  "with open(value('FAKE_PY_STATUSES'), encoding='utf-8') as file:",
  "    status, *rest = file.read().split()",
  "with open(value('FAKE_PY_STATUSES'), 'w', encoding='utf-8') as file:",
  "    file.write(' '.join(rest))",
  "sys.exit(int(status))"
)

launcher2_fixture <- function(env = parent.frame()) {
  home <- cli_test_home()
  tools_dir <- file.path(home, "tools")
  dir.create(tools_dir)
  python <- if (test_on_windows()) test_python() else file.path(tools_dir, "python")
  if (!test_on_windows()) writeLines(c(
    "#!/bin/bash",
    "if [ \"$1 $2 $3 $4\" = \"-B -E -s -c\" ]; then",
    "  echo \"$FAKE_PY_MISSING\"",
    "  exit 0",
    "fi",
    "{",
    "  echo \"python: $0\"",
    "  echo \"args: $*\"",
    "  echo \"home: $RAVE_LAUNCHER2_HOME\"",
    "  echo \"rave: $RAVE_LAUNCHER2_RAVE\"",
    "  echo \"caddy: $RAVE_LAUNCHER2_CADDY\"",
    "  echo \"assets: $RAVE_LAUNCHER2_ASSETS\"",
    "  echo \"zone: $RAVE_LAUNCHER2_TIME_ZONE\"",
    "  echo \"comments: $RAVE_LAUNCHER2_COMMENTS\"",
    "  echo \"vanilla: $RAVE_LAUNCHER2_VANILLA_COMMENTS\"",
    "  echo \"nobytecode: $PYTHONDONTWRITEBYTECODE\"",
    "  echo \"#end\"",
    "} >> \"$FAKE_PY_TRACE\"",
    "status=\"$(head -n 1 \"$FAKE_PY_STATUSES\")\"",
    "tail -n +2 \"$FAKE_PY_STATUSES\" > \"$FAKE_PY_STATUSES.tmp\"",
    "mv \"$FAKE_PY_STATUSES.tmp\" \"$FAKE_PY_STATUSES\"",
    "exit \"${status:-0}\""
  ), python)
  if (!test_on_windows()) Sys.chmod(python, "0755")
  rave <- echo_program("rave", "rave", tools_dir)
  manage <- file.path(tools_dir, "manage.py")
  writeLines(if (test_on_windows()) launcher2_manage_code else "# stand-in", manage)
  assets <- file.path(home, c("bootstrap", "fontawesome", "shidashi"))
  names(assets) <- basename(assets)
  for (d in assets) dir.create(d)
  trace <- file.path(home, "trace.txt")
  statuses <- file.path(home, "statuses.txt")
  file.create(trace)

  vars <- c("FAKE_PY_MISSING", "FAKE_PY_TRACE", "FAKE_PY_STATUSES")
  old <- Sys.getenv(vars, unset = NA)
  Sys.setenv(FAKE_PY_MISSING = "", FAKE_PY_TRACE = trace, FAKE_PY_STATUSES = statuses)
  do.call(on.exit, list(bquote({
    for (fake_v in names(.(as.list(old)))) {
      fake_old <- .(as.list(old))
      if (is.na(fake_old[[fake_v]])) {
        Sys.unsetenv(fake_v)
      } else {
        fake_value <- list(fake_old[[fake_v]])
        names(fake_value) <- fake_v
        do.call(Sys.setenv, fake_value)
      }
    }
  }), add = TRUE), envir = env)

  testthat::local_mocked_bindings(
    launcher2_manage = function() manage,
    launcher2_assets = function() assets,
    .env = env
  )
  if (test_on_windows()) {
    # The Python that runs the tests need not have Django
    testthat::local_mocked_bindings(launcher2_missing_modules = function(python, modules) {
      strsplit(Sys.getenv("FAKE_PY_MISSING"), " ", fixed = TRUE)[[1]]
    }, .env = env)
  }
  list(home = home, python = python, rave = rave, manage = manage, assets = assets,
       trace = trace,
       statuses = function(x) writeLines(as.character(x), statuses),
       runs = function() {
         lines <- readLines(trace)
         starts <- c(1L, which(lines == "#end") + 1L)
         starts <- starts[starts <= length(lines)]
         lapply(starts, function(i) {
           block <- lines[i:(which(lines[i:length(lines)] == "#end")[[1]] + i - 2L)]
           values <- sub("^[a-z]+: ?", "", block)
           names(values) <- sub(":.*$", "", block)
           values
         })
       })
}

test_that("start_launcher2() runs manage.py runlauncher again after exit status 75 and returns 0", {
  fx <- launcher2_fixture()
  fx$statuses(c(75, 75, 0))
  data_home <- file.path(fx$home, "data")
  msgs <- character()
  res <- withVisible(withCallingHandlers(
    start_launcher2(rave = fx$rave, python = fx$python, home = data_home),
    message = function(m) {
      msgs <<- c(msgs, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  ))
  expect_false(res$visible)
  expect_identical(res$value, 0L)
  runs <- fx$runs()
  expect_length(runs, 3L)
  # the runs after a 75 are restarts: the launcher opens no new tab at the
  # same address
  expect_identical(
    vapply(runs, function(r) unname(r[["args"]]), ""),
    paste("-B -E -s", fx$manage, c("runlauncher", "runlauncher --restarted", "runlauncher --restarted"))
  )
  expect_identical(sum(trimws(msgs) == "Launcher 2 restarts."), 2L)
})

test_that("start_launcher2() gives --restarted after --no-browser to a run after exit status 75", {
  fx <- launcher2_fixture()
  fx$statuses(c(75, 0))
  expect_message(
    start_launcher2(launch_browser = FALSE, rave = fx$rave, python = fx$python,
                    home = file.path(fx$home, "d")),
    "Launcher 2 restarts.", fixed = TRUE
  )
  expect_identical(
    vapply(fx$runs(), function(r) unname(r[["args"]]), ""),
    paste("-B -E -s", fx$manage, c("runlauncher --no-browser", "runlauncher --no-browser --restarted"))
  )
})

test_that("start_launcher2(restart = FALSE) returns invisible 75L instead of looping", {
  fx <- launcher2_fixture()
  fx$statuses(c(75, 0))
  res <- withVisible(suppressMessages(
    start_launcher2(launch_browser = FALSE, rave = fx$rave, python = fx$python,
                    home = file.path(fx$home, "d"), restart = FALSE)
  ))
  expect_false(res$visible)
  expect_identical(res$value, 75L)
  expect_length(fx$runs(), 1L)
})

test_that("pkg_start_launcher() sets record env vars and removes launcher.dcf only when Pid matches", {
  fx <- launcher2_fixture()
  fx$statuses(0)
  if (test_on_windows()) {
    writeLines(c(
      "import os",
      "record = os.environ['RAVE_LAUNCHER2_RECORD']",
      "os.makedirs(os.path.dirname(record), exist_ok=True)",
      "with open(record, 'w') as file:",
      "    print('Pid:', os.environ['RAVE_LAUNCHER2_OWNER_PID'], file=file)",
      "    print('Port: 18765\\nURL: http://127.0.0.1:18765/\\nBuild:', os.environ['RAVE_LAUNCHER2_BUILD'], file=file)",
      "with open(os.environ['FAKE_PY_TRACE'], 'w') as file:",
      "    print(os.environ['DJANGO_SETTINGS_MODULE'], file=file)"
    ), fx$manage)
  } else {
    writeLines(c(
      "#!/bin/bash",
      "if [ \"$1 $2 $3 $4\" = \"-B -E -s -c\" ]; then exit 0; fi",
      "mkdir -p \"$(dirname \"$RAVE_LAUNCHER2_RECORD\")\"",
      "printf 'Pid: %s\\nPort: 18765\\nURL: http://127.0.0.1:18765/\\nBuild: %s\\n' \"$RAVE_LAUNCHER2_OWNER_PID\" \"$RAVE_LAUNCHER2_BUILD\" > \"$RAVE_LAUNCHER2_RECORD\"",
      "echo \"$DJANGO_SETTINGS_MODULE\" > \"$FAKE_PY_TRACE\"",
      "exit 0"
    ), fx$python)
    Sys.chmod(fx$python, "0755")
  }
  record <- file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.dcf")
  res <- testthat::with_mocked_bindings(
    ravemanager:::pkg_start_launcher(
      launch_browser = FALSE, rave = fx$rave, python = fx$python,
      home = file.path(fx$home, "d"), caddy = "", restart = FALSE, build_id = "2026.12.3"
    ),
    rave_paths = function(home = Sys.getenv("HOME")) list(logs = file.path(fx$home, "Library", "Logs", "RAVE"),
                                                         support = file.path(fx$home, "support")),
    .package = "ravemanager"
  )
  expect_identical(res, 0L)
  expect_false(file.exists(record))
  expect_identical(readLines(fx$trace), "launcher2.settings")
  # A record belonging to another pid is left untouched
  dir.create(dirname(record), recursive = TRUE, showWarnings = FALSE)
  writeLines("Pid: 999999\nPort: 18765\nURL: http://127.0.0.1:18765/", record)
  expect_false(ravemanager:::launcher2_remove_record(record, Sys.getpid()))
  expect_true(file.exists(record))
  expect_true(ravemanager:::launcher2_remove_record(record, 999999))
  expect_false(file.exists(record))
})

test_that("start_launcher2() passes on absolute paths: ~ expanded, relative ones from the working folder, links kept", {
  fx <- launcher2_fixture()
  fx$statuses(c(0, 0))
  # "~" is a scratch home whose name has a space; its two folders are links
  # to the fixture's
  user_home <- file.path(fx$home, "home with space")
  dir.create(user_home)
  ravemanager:::link_folder(dirname(fx$rave), file.path(user_home, "tools"))
  ravemanager:::link_folder(dirname(fx$python), file.path(user_home, "env"))
  rave <- basename(fx$rave)
  python <- basename(fx$python)
  asNamespace("withr")$local_envvar(home_vars(user_home))
  asNamespace("withr")$local_dir(getwd())
  start_launcher2(rave = file.path("~/tools", rave), python = file.path("~/env", python), home = "~/launcher data")
  r <- fx$runs()[[1]]
  # a link stays as given: /Applications/rave/current is one, and so is the
  # python of a virtual environment
  expect_identical(unname(r[["python"]]), file.path(user_home, "env", python))
  expect_identical(unname(r[["rave"]]), file.path(user_home, "tools", rave))
  expect_identical(unname(r[["home"]]), file.path(user_home, "launcher data"))
  expect_true(dir.exists(file.path(user_home, "launcher data")))
  # relative paths: rave runs `rave` in its data folder, so they would not
  # be found there
  setwd(user_home)
  wd <- getwd()
  start_launcher2(rave = file.path("tools", rave), python = file.path("env", python), home = "data here")
  r <- fx$runs()[[2]]
  expect_identical(unname(r[["python"]]), file.path(wd, "env", python))
  expect_identical(unname(r[["rave"]]), file.path(wd, "tools", rave))
  expect_identical(unname(r[["home"]]), file.path(wd, "data here"))
  expect_true(dir.exists(file.path(wd, "data here")))
})

test_that("start_launcher2() gives the launcher its data folder, the rave command, the assets and --no-browser", {
  fx <- launcher2_fixture()
  fx$statuses(0)
  data_home <- file.path(fx$home, "home with space", "launcher2")
  start_launcher2(launch_browser = FALSE, rave = fx$rave, python = fx$python, home = data_home)
  r <- fx$runs()[[1]]
  expect_true(dir.exists(data_home))
  expect_identical(unname(r[["home"]]), data_home)
  expect_identical(unname(r[["rave"]]), fx$rave)
  expect_identical(unname(r[["nobytecode"]]), "1")
  expect_true(paste0("bootstrap=", fx$assets[["bootstrap"]]) %in% strsplit(r[["assets"]], "\\\\n|\n")[[1]] ||
              grepl(paste0("bootstrap=", fx$assets[["bootstrap"]]), r[["assets"]], fixed = TRUE))
  expect_match(r[["args"]], " --no-browser$")
})

test_that("start_launcher2() gives the launcher Caddy: the one given, else the installer's, else none", {
  fx <- launcher2_fixture()
  fx$statuses(c(0, 0, 0))
  data_home <- file.path(fx$home, "d")
  caddy <- file.path(fx$home, "tools", "caddy")
  start_launcher2(launch_browser = FALSE, rave = fx$rave, python = fx$python, home = data_home,
                  caddy = caddy)
  testthat::local_mocked_bindings(launcher2_default_caddy = function() "")
  start_launcher2(launch_browser = FALSE, rave = fx$rave, python = fx$python, home = data_home)
  runs <- fx$runs()
  expect_identical(unname(runs[[1]][["caddy"]]), caddy)
  expect_identical(unname(runs[[2]][["caddy"]]), "")
  expect_identical(Sys.getenv("RAVE_LAUNCHER2_CADDY", unset = NA), NA_character_)
})

test_that("start_launcher2() gives the launcher R's time zone and both comment folders, named ones kept", {
  fx <- launcher2_fixture()
  vars <- c("RAVE_LAUNCHER2_COMMENTS", "RAVE_LAUNCHER2_VANILLA_COMMENTS")
  old <- Sys.getenv(vars, unset = NA)
  on.exit({
    for (v in vars) {
      if (is.na(old[[v]])) {
        Sys.unsetenv(v)
      } else {
        value <- list(old[[v]])
        names(value) <- v
        do.call(Sys.setenv, value)
      }
    }
  }, add = TRUE)
  Sys.unsetenv(vars)
  fx$statuses(c(0, 0))
  data_home <- file.path(fx$home, "d")
  start_launcher2(launch_browser = FALSE, rave = fx$rave, python = fx$python, home = data_home)
  Sys.setenv(RAVE_LAUNCHER2_COMMENTS = "/somewhere/comments", RAVE_LAUNCHER2_VANILLA_COMMENTS = "~/elsewhere")
  start_launcher2(launch_browser = FALSE, rave = fx$rave, python = fx$python, home = data_home)
  runs <- fx$runs()
  home <- ravemanager:::account_home()
  expect_identical(unname(runs[[1]][["zone"]]), launcher2_time_zone())
  expect_identical(unname(runs[[1]][["comments"]]), file.path(rave_paths(home)$support, "comments"))
  expect_identical(unname(runs[[1]][["vanilla"]]), file.path(ravemanager:::vanilla_rave_data(home), "comment_dir"))
  expect_identical(unname(runs[[2]][["comments"]]), "/somewhere/comments")
  expect_identical(unname(runs[[2]][["vanilla"]]), "~/elsewhere")
})

test_that("launcher2_time_zone() is R's zone; launcher2_comment_dirs() leaves the defaults to the launcher without a home", {
  zone <- Sys.timezone()
  expect_identical(launcher2_time_zone(), if (is.na(zone)) "" else zone)
  vars <- c("RAVE_LAUNCHER2_COMMENTS", "RAVE_LAUNCHER2_VANILLA_COMMENTS")
  old <- Sys.getenv(vars, unset = NA)
  on.exit({
    for (v in vars) {
      if (is.na(old[[v]])) {
        Sys.unsetenv(v)
      } else {
        value <- list(old[[v]])
        names(value) <- v
        do.call(Sys.setenv, value)
      }
    }
  }, add = TRUE)
  Sys.unsetenv(vars)
  expect_identical(launcher2_comment_dirs(home = ""), c(launcher = "", vanilla = ""))
  Sys.setenv(RAVE_LAUNCHER2_VANILLA_COMMENTS = "/named")
  expect_identical(launcher2_comment_dirs(home = ""), c(launcher = "", vanilla = "/named"))
  home <- cli_test_home()
  expect_identical(
    launcher2_comment_dirs(home = home),
    c(launcher = file.path(rave_paths(home)$support, "comments"), vanilla = "/named")
  )
})

test_that("launcher2_missing_modules() gives the modules a Python does not import", {
  python <- test_python()
  expect_identical(ravemanager:::launcher2_missing_modules(python, c("json", "no_such_module", "os", "nor_this_one")),
                   c("no_such_module", "nor_this_one"))
  expect_identical(ravemanager:::launcher2_missing_modules(python, c("json", "os")), character())
})

test_that("start_launcher2() names the Python packages that do not import", {
  fx <- launcher2_fixture()
  fx$statuses(0)
  Sys.setenv(FAKE_PY_MISSING = "whitenoise psutil")
  expect_error(
    start_launcher2(rave = fx$rave, python = fx$python, home = file.path(fx$home, "d")),
    "these do not import: whitenoise, psutil.", fixed = TRUE
  )
  expect_length(readLines(fx$trace), 0L)
})

test_that("start_launcher2() refuses a rave command that is not there, and a Python that is not there", {
  fx <- launcher2_fixture()
  fx$statuses(0)
  gone <- file.path(fx$home, "nowhere", "rave")
  expect_error(
    start_launcher2(rave = gone, python = fx$python, home = file.path(fx$home, "d")),
    sprintf("Launcher 2 runs the rave command, which is not at %s. Give its path: start_launcher2(rave = \"<path>\").", gone),
    fixed = TRUE
  )
  no_py <- file.path(fx$home, "nowhere", "python")
  expect_error(
    start_launcher2(rave = fx$rave, python = no_py, home = file.path(fx$home, "d")),
    sprintf("Launcher 2 needs rpymat's Python, which is not at %s.", no_py),
    fixed = TRUE
  )
})

test_that("start_launcher2() stops with the exit status of a launcher that failed", {
  fx <- launcher2_fixture()
  fx$statuses(1)
  expect_error(
    start_launcher2(rave = fx$rave, python = fx$python, home = file.path(fx$home, "d")),
    "Launcher 2 stopped with exit status 1; its messages are above.", fixed = TRUE
  )
})

test_that("start_launcher2() puts the environment back", {
  fx <- launcher2_fixture()
  vars <- c("RAVE_LAUNCHER2_HOME", "RAVE_LAUNCHER2_ASSETS", "RAVE_LAUNCHER2_RAVE", "PYTHONDONTWRITEBYTECODE",
            "RAVE_LAUNCHER2_TIME_ZONE", "RAVE_LAUNCHER2_COMMENTS", "RAVE_LAUNCHER2_VANILLA_COMMENTS")
  old <- Sys.getenv(vars, unset = NA)
  on.exit({
    for (v in vars) {
      if (is.na(old[[v]])) {
        Sys.unsetenv(v)
      } else {
        value <- list(old[[v]])
        names(value) <- v
        do.call(Sys.setenv, value)
      }
    }
  }, add = TRUE)
  Sys.unsetenv(vars)
  unset <- rep(NA_character_, length(vars))
  names(unset) <- vars
  fx$statuses(0)
  start_launcher2(rave = fx$rave, python = fx$python, home = file.path(fx$home, "d"))
  expect_identical(Sys.getenv(vars, unset = NA), unset)
  fx$statuses(1)
  expect_error(start_launcher2(rave = fx$rave, python = fx$python, home = file.path(fx$home, "d")))
  expect_identical(Sys.getenv(vars, unset = NA), unset)
})

test_that(".Rbuildignore keeps Python caches, databases and the Django tests out of the package", {
  root <- testthat::test_path("..", "..", "..")
  path <- file.path(root, ".Rbuildignore")
  skip_if_not(file.exists(path))
  lines <- readLines(path)
  lines <- lines[nzchar(trimws(lines))]
  left_out <- function(p) any(vapply(lines, function(l) grepl(l, p, perl = TRUE, ignore.case = TRUE), NA))
  for (p in c("inst/launcher2/launcher/__pycache__/dcf.cpython-311.pyc",
              "inst/launcher2/launcher/rave.pyc",
              "inst/launcher2/db.sqlite3",
              "inst/launcher2/launcher/tests")) {
    expect_true(left_out(p), info = p)
  }
  for (p in c("inst/launcher2/manage.py",
              "inst/launcher2/launcher/static/launcher/launcher.js",
              "inst/launcher2/launcher/templates/launcher/apps.html")) {
    expect_false(left_out(p), info = p)
  }
})
