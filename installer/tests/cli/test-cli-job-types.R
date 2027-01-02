# The job types of `rave job start` (R/cli-job-types.R): for each type, the
# `rave` words, the title and the fields its check makes, and the old
# Configuration page's refusals, word for word. No job is made and no process
# is started.


# A context as cli_command() makes it, under a scratch HOME whose name has
# spaces
types_test_ctx <- function() {
  home <- file.path(cli_test_home(), "home with space")
  dir.create(home)
  list(
    root = "/apps rave", script = "/apps rave/r4.6/bin/rave", build = "/apps rave/r4.6",
    paths = ravemanager:::rave_paths(home = home), profile_given = "", json = FALSE, owner = "alice"
  )
}

# job_check() of `type` with `words` and the options `--type=<type>` and `...`
check <- function(type, words = character(), ...) {
  options <- c(type = type, ...)
  ravemanager:::job_check(type, words, options, types_test_ctx())
}

# What a check gives: the words, the title, the fields and no profile
checked <- function(words, title, fields = character()) {
  list(words = words, title = title, fields = fields, profile = NULL)
}

job_type_names <- c(
  "rave_session", "install", "update", "add_template", "add_subject", "update_snippets",
  "use_shared_snippets"
)

test_that("job_types() has one entry per type: every type but rave_session queues, and install and update need --force", {
  types <- ravemanager:::job_types()
  expect_identical(names(types), job_type_names)
  for (type in names(types)) {
    expect_identical(names(types[[type]]), c("check", "queue", "force"), info = type)
    expect_true(is.function(types[[type]]$check), info = type)
  }
  expect_identical(vapply(types, function(type) type$queue, NA), stats::setNames(
    c(FALSE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE), job_type_names
  ))
  expect_identical(vapply(types, function(type) type$force, NA), stats::setNames(
    c(FALSE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE), job_type_names
  ))
})

test_that("job_check() refuses a type it does not know, or none, naming the types", {
  message <- paste(
    "rave job start: --type must be one of rave_session, install, update, add_template,",
    "add_subject, update_snippets, use_shared_snippets."
  )
  ctx <- types_test_ctx()
  for (type in list("bogus", "", "Install", NA_character_, character())) {
    expect_error(ravemanager:::job_check(type, character(), character(), ctx), message, fixed = TRUE)
  }
})

test_that("install takes names that start with r-, py- or pip-, with bin/rave's messages", {
  expect_identical(
    as_macos(check("install", c("r-foo", "py-numpy", "pip-nibabel", "r-user/repo@ref"))),
    checked(c("install", "r-foo", "py-numpy", "pip-nibabel", "r-user/repo@ref"),
            "Install r-foo py-numpy pip-nibabel r-user/repo@ref")
  )
  expect_identical(as_windows(check("install", "py-numpy"))$words[1:2], c("install", "py-numpy"))
  expect_error(
    as_macos(check("install")),
    "rave job start --type=install: name the packages, as in r-<name>, py-<name> or pip-<name>.",
    fixed = TRUE
  )
  for (prefix in c("r-", "py-", "pip-")) {
    expect_error(as_macos(check("install", c("r-foo", prefix))), sprintf("`%s` needs a package name after it.", prefix),
                 fixed = TRUE)
  }
  for (name in c("foo", "R-foo", "pyfoo", "-r-foo")) {
    expect_error(
      as_macos(check("install", c("r-ok", name))),
      sprintf("Package names start with r-, py- or pip-, as in r-%1$s, py-%1$s or pip-%1$s.", name),
      fixed = TRUE
    )
  }
})

test_that("install on Linux takes names that start with r- or pip-, as rave install there, and stops at py- names", {
  # RAVE's Python on Linux has no conda: rave install offers r- and pip- there
  expect_identical(
    as_linux(check("install", c("r-foo", "pip-nibabel", "r-user/repo@ref"))),
    checked(c("install", "r-foo", "pip-nibabel", "r-user/repo@ref"), "Install r-foo pip-nibabel r-user/repo@ref")
  )
  expect_error(as_linux(check("install")),
               "rave job start --type=install: name the packages, as in r-<name> or pip-<name>.", fixed = TRUE)
  for (prefix in c("r-", "pip-")) {
    expect_error(as_linux(check("install", c("r-foo", prefix))),
                 sprintf("`%s` needs a package name after it.", prefix), fixed = TRUE)
  }
  for (name in c("foo", "R-foo", "pyfoo", "-r-foo")) {
    expect_error(as_linux(check("install", c("r-ok", name))),
                 sprintf("Package names start with r- or pip-, as in r-%1$s or pip-%1$s.", name), fixed = TRUE)
  }
  # A py- name gets the message that rave install gives for it, before a job is made
  no_conda <- "This RAVE installation has no conda. Install Python packages from PyPI with rave install pip-<name>."
  for (name in c("py-numpy", "py-")) {
    expect_error(as_linux(check("install", c("r-ok", name))), no_conda, fixed = TRUE)
  }
})

test_that("update, update_snippets and use_shared_snippets take no words", {
  expect_identical(check("update"), checked("update", "Update RAVE"))
  expect_identical(check("update_snippets"), checked(c("snippets", "update"), "Update snippets"))
  expect_identical(check("use_shared_snippets"), checked(c("snippets", "use-shared"), "Use the shared snippets"))
  for (type in c("update", "update_snippets", "use_shared_snippets")) {
    expect_error(check(type, "now"), sprintf("rave job start --type=%s takes no arguments.", type), fixed = TRUE)
  }
})

test_that("install and update pass --stop-running and --ignore-running on to rave, and no other type takes them", {
  expect_identical(check("update", `stop-running` = "true"), checked(c("update", "--stop-running"), "Update RAVE"))
  if (test_on_windows()) {
    expect_error(check("update", `ignore-running` = "true"), "--ignore-running is not available on Windows",
                 fixed = TRUE)
    expect_identical(
      check("install", c("r-foo", "pip-numpy"), `stop-running` = "true"),
      checked(c("install", "r-foo", "pip-numpy", "--stop-running"), "Install r-foo pip-numpy")
    )
  } else {
    expect_identical(
      check("update", `ignore-running` = "true"),
      checked(c("update", "--ignore-running"), "Update RAVE")
    )
    # Both, in bin/rave's order however they were given; the title names the
    # packages alone
    expect_identical(
      check("install", c("r-foo", "pip-numpy"), `ignore-running` = "true", `stop-running` = "true"),
      checked(c("install", "r-foo", "pip-numpy", "--stop-running", "--ignore-running"), "Install r-foo pip-numpy")
    )
  }
  for (option in c("stop-running", "ignore-running")) {
    expect_error(
      do.call(check, c(list("update"), stats::setNames(list("no"), option))),
      sprintf("rave job start: --%s takes no value.", option), fixed = TRUE
    )
    for (type in c("update_snippets", "use_shared_snippets", "rave_session")) {
      expect_error(
        do.call(check, c(list(type), stats::setNames(list("true"), option))),
        sprintf("rave: unknown option --%s for job start.", option), fixed = TRUE
      )
    }
  }
})

test_that("--ignore-running is refused on Windows, where a loaded package cannot be replaced", {
  words <- ravemanager:::job_running_words
  both <- c(`stop-running` = "true", `ignore-running` = "true")
  expect_identical(words(both, os = "unix"), c("--stop-running", "--ignore-running"))
  expect_identical(words(both["stop-running"], os = "windows"), "--stop-running")
  expect_identical(words(c(type = "update"), os = "windows"), character())
  for (options in list(both, both["ignore-running"])) {
    expect_error(
      words(options, os = "windows"),
      paste(
        "rave job start: --ignore-running is not available on Windows: a package that a running RAVE",
        "has loaded cannot be replaced there. Use --stop-running."
      ),
      fixed = TRUE
    )
  }
})

test_that("add_template takes the template brains threeBrain offers, and ANTs templates as ants-<name>", {
  testthat::local_mocked_bindings(offered_template_names = function() {
    list(threebrain = c("N27", "fsaverage"), ants = c("MNI152", "mni_icbm152_nlin_asym_09a"))
  })
  expect_identical(
    check("add_template", c("N27", "ants-MNI152", "fsaverage")),
    checked(c("template", "add", "N27", "ants-MNI152", "fsaverage"), "Add template N27 ants-MNI152 fsaverage")
  )
  expect_error(check("add_template"), "rave job start --type=add_template: name the templates.", fixed = TRUE)
  # A name not offered, as given; an ANTs name is looked up without its
  # prefix, in the ANTs list only
  for (name in c("cvs_avg35", "ants-N27", "MNI152", "ants-", "n27")) {
    expect_error(check("add_template", c("N27", name)), sprintf("%s is not a template RAVE offers.", name),
                 fixed = TRUE)
  }
})

test_that("add_template does not check names against a list that cannot be read: rave template add decides", {
  unread <- function(what, package) {
    structure(character(), problem = sprintf("Could not read the list of %s from %s: gone", what, package))
  }
  testthat::local_mocked_bindings(offered_template_names = function() {
    list(threebrain = c("N27"), ants = unread("ANTs templates", "rpyANTs"))
  })
  expect_identical(check("add_template", c("ants-anything", "N27"))$words,
                   c("template", "add", "ants-anything", "N27"))
  expect_error(check("add_template", "fsaverage"), "fsaverage is not a template RAVE offers.", fixed = TRUE)
  testthat::local_mocked_bindings(offered_template_names = function() {
    list(threebrain = unread("template brains", "threeBrain"), ants = "MNI152")
  })
  expect_identical(check("add_template", "fsaverage")$words, c("template", "add", "fsaverage"))
  expect_error(check("add_template", "ants-N27"), "ants-N27 is not a template RAVE offers.", fixed = TRUE)
})

test_that("package_names() reads a list of names from a package, or gives none with the problem", {
  expect_identical(ravemanager:::package_names("base", "letters", "LETTERS"), LETTERS)
  read <- function(x) toupper(x[1:2])
  expect_identical(ravemanager:::package_names("base", "letters", "letters", read), c("A", "B"))
  names <- ravemanager:::package_names("base", "template brains", "NO_SUCH_LIST", names)
  expect_identical(as.character(names), character())
  expect_identical(attr(names, "problem"),
                   "Could not read the list of template brains from base: object 'NO_SUCH_LIST' not found")
  names <- ravemanager:::package_names("noSuchPackage4Rave", "ANTs templates", "BUILTIN_TEMPLATES")
  expect_identical(as.character(names), character())
  expect_match(attr(names, "problem"), "^Could not read the list of ANTs templates from noSuchPackage4Rave: ")
})

test_that("offered_template_names() reads threeBrain's DEFAULT_TEMPLATES names and rpyANTs' BUILTIN_TEMPLATES", {
  calls <- list()
  testthat::local_mocked_bindings(package_names = function(package, what, object, read = identity) {
    calls[[length(calls) + 1L]] <<- list(package = package, what = what, object = object, read = read)
    paste(package, object)
  })
  expect_identical(ravemanager:::offered_template_names(),
                   list(threebrain = "threeBrain DEFAULT_TEMPLATES", ants = "rpyANTs BUILTIN_TEMPLATES"))
  expect_identical(calls, list(
    list(package = "threeBrain", what = "template brains", object = "DEFAULT_TEMPLATES", read = names),
    list(package = "rpyANTs", what = "ANTs templates", object = "BUILTIN_TEMPLATES", read = identity)
  ))
})

test_that("add_subject needs --method=native or --method=openneuro", {
  message <- "rave job start --type=add_subject needs --method=native or --method=openneuro."
  expect_error(check("add_subject", "yael_demo_001"), message, fixed = TRUE)
  for (method in c("", "zip", "Native", "true")) {
    expect_error(check("add_subject", "yael_demo_001", method = method), message, fixed = TRUE)
  }
})

test_that("add_subject --method=native takes a sample subject, a URL, a folder that is there or a .zip file", {
  testthat::local_mocked_bindings(sample_subject_names = function() c("yael_demo_001", "DemoSubject"))
  home <- file.path(cli_test_home(), "home with space")
  dir.create(home)
  folder <- file.path(home, "sub jects", "subject folder")
  dir.create(folder, recursive = TRUE)
  archive <- file.path(home, "sub jects", "yael demo.ZIP")
  file.create(archive)
  text <- file.path(home, "sub jects", "notes.txt")
  file.create(text)
  native <- function(what) check("add_subject", what, method = "native")
  expect_identical(native("yael_demo_001"),
                   checked(c("subject", "install", "yael_demo_001"), "Add subject yael_demo_001", c(Method = "native")))
  for (what in c(folder, archive, "HTTP://example.org/s.zip", "http://x")) {
    expect_identical(native(what), checked(c("subject", "install", what), paste("Add subject", what),
                                           c(Method = "native")))
  }
  # A path from the home folder is passed on expanded
  asNamespace("withr")$local_envvar(home_vars(home))
  expect_identical(native("~/sub jects/yael demo.ZIP")$words, c("subject", "install", archive))
  expect_identical(native("~/sub jects/subject folder")$title, paste("Add subject", folder))

  expect_error(native(c("yael_demo_001", "yael_demo_002")), "rave job start: --method=native takes one subject.",
               fixed = TRUE)
  for (none in list(character(), "")) {
    expect_error(native(none), "Choose a sample subject, or paste a URL, first.", fixed = TRUE)
  }
  expect_error(native(text), paste(text, "is not a .zip file."), fixed = TRUE)
  nowhere <- full("/nowhere/subject")
  expect_error(native(nowhere), paste(nowhere, "is not a .zip file."), fixed = TRUE)
  expect_error(native(paste0(nowhere, ".zip")), paste0(nowhere, ".zip is not there."), fixed = TRUE)
  expect_error(native("~/gone.zip"), paste(file.path(home, "gone.zip"), "is not there."), fixed = TRUE)
  for (what in c("yael demo.zip", "sub/yael.Zip")) {
    expect_error(native(what),
                 sprintf("Type the full path of the archive, starting with %s: %s", path_start(), what), fixed = TRUE)
  }
  for (what in c("yael demo", "-yael", "ftp://example.org/s", "http://", "https://a b", "_x")) {
    expect_error(
      native(what),
      sprintf("%s is neither a sample subject nor a URL that starts with http:// or https://.", what),
      fixed = TRUE
    )
  }
})

test_that("add_subject --method=native takes only a sample subject RAVE offers, unless that list cannot be read", {
  native <- function(what) check("add_subject", what, method = "native")
  testthat::local_mocked_bindings(sample_subject_names = function() c("yael_demo_001", "DemoSubject"))
  expect_identical(native("DemoSubject"),
                   checked(c("subject", "install", "DemoSubject"), "Add subject DemoSubject", c(Method = "native")))
  # A plain name that `rave subject samples` does not list, as given
  for (name in c("KC", "demosubject", "yael_demo_00", "yael")) {
    expect_error(native(name), sprintf("%s is not a sample subject RAVE offers.", name), fixed = TRUE)
  }
  # A URL and a path are not looked up
  expect_identical(native("https://example.org/KC.zip")$words, c("subject", "install", "https://example.org/KC.zip"))
  # The list cannot be read (ravecore is missing): `rave subject install`
  # decides
  testthat::local_mocked_bindings(sample_subject_names = function() {
    structure(character(), problem = "Could not read the list of sample subjects from ravecore: gone")
  })
  expect_identical(native("KC"), checked(c("subject", "install", "KC"), "Add subject KC", c(Method = "native")))
  # Not a plain name: refused as before, list or not
  expect_error(native("yael demo"),
               "yael demo is neither a sample subject nor a URL that starts with http:// or https://.", fixed = TRUE)
})

test_that("add_subject --method=openneuro takes one accession, with --subjects and --tag", {
  openneuro <- function(words, ...) check("add_subject", words, method = "openneuro", ...)
  expect_identical(
    openneuro("ds000001"),
    checked(c("subject", "openneuro", "ds000001"), "Add subject ds000001 from OpenNeuro", c(Method = "openneuro"))
  )
  # --subjects is split at commas, trimmed, and its empty parts dropped
  expect_identical(
    openneuro("ds000001", subjects = " sub-01, sub-02 ,,", tag = "1.0.0")$words,
    c("subject", "openneuro", "ds000001", "--subjects", "sub-01,sub-02", "--tag", "1.0.0")
  )
  expect_identical(openneuro("ds000001", subjects = "", tag = "")$words, c("subject", "openneuro", "ds000001"))
  expect_identical(openneuro("ds000001", tag = "v2")$words, c("subject", "openneuro", "ds000001", "--tag", "v2"))

  expect_error(openneuro(c("ds000001", "ds000002")), "rave: subject openneuro takes one accession number.",
               fixed = TRUE)
  for (accession in list(character(), "", "ds 1", "-ds1")) {
    expect_error(openneuro(accession), "Type the OpenNeuro data set's accession number first, for example ds000001.",
                 fixed = TRUE)
  }
  plain <- "Subjects (separated by commas) and the version may have only letters, digits, '.', '_' and '-'."
  expect_error(openneuro("ds000001", subjects = "sub 01"), plain, fixed = TRUE)
  expect_error(openneuro("ds000001", subjects = "sub-01,-x"), plain, fixed = TRUE)
  expect_error(openneuro("ds000001", tag = "1.0;rm"), plain, fixed = TRUE)
})

test_that("job_check() takes the options of each type and refuses the others", {
  # Every type takes type, owner, client, wait and json, and profile
  common <- c(owner = "bob", client = "10.0.0.2", wait = "true", json = "true", profile = "/p.dcf")
  expect_identical(do.call(check, c(list("update"), as.list(common))), checked("update", "Update RAVE"))
  unknown <- function(option) sprintf("rave: unknown option --%s for job start.", option)
  expect_error(check("update", method = "native"), unknown("method"), fixed = TRUE)
  expect_error(check("install", "r-a", host = "0.0.0.0"), unknown("host"), fixed = TRUE)
  expect_error(check("install", "r-a", open = "true"), unknown("open"), fixed = TRUE)
  expect_error(check("add_template", "N27", typo = "1"), unknown("typo"), fixed = TRUE)
  # add_subject takes method, and subjects and tag only with openneuro
  expect_error(check("add_subject", "yael", method = "native", subjects = "a"), unknown("subjects"), fixed = TRUE)
  expect_error(check("add_subject", "yael", method = "native", tag = "a"), unknown("tag"), fixed = TRUE)
  expect_error(check("add_subject", "yael", subjects = "a"), unknown("subjects"), fixed = TRUE)
  # rave_session takes host, port, session and open; its own check
  # (test-cli-job-session.R) then refuses `s`, which is no session
  expect_error(check("rave_session", host = "0.0.0.0", port = "8123", session = "s", open = "true"),
               "rave job start: no session s", fixed = TRUE)
  expect_error(check("rave_session", method = "native"), unknown("method"), fixed = TRUE)
})

test_that("rave job start refuses an unknown type, no type, or arguments a type does not take, and makes no job", {
  ctx <- types_test_ctx()
  run <- function(...) {
    messages <- character()
    out <- withCallingHandlers(
      capture.output(status <- ravemanager:::cli_command(c("job", "start", ...), ctx$root, ctx$script,
                                                         paths = ctx$paths)),
      message = function(m) {
        messages <<- c(messages, conditionMessage(m))
        invokeRestart("muffleMessage")
      }
    )
    list(status = status, out = out, messages = messages)
  }
  types <- paste(
    "rave job start: --type must be one of rave_session, install, update, add_template,",
    "add_subject, update_snippets, use_shared_snippets.\n"
  )
  expect_identical(run(), list(status = 1L, out = character(), messages = types))
  expect_identical(run("--type=bogus", "r-foo"), list(status = 1L, out = character(), messages = types))
  # NOTE: OS-specific
  # Linux's RAVE Python has no conda, so names start with r- or pip- there
  expect_identical(run("--type=install", "foo")$messages,
                   if (test_on_linux()) "Package names start with r- or pip-, as in r-foo or pip-foo.\n"
                   else "Package names start with r-, py- or pip-, as in r-foo, py-foo or pip-foo.\n")
  expect_identical(run("--type=update", "--method=native")$messages,
                   "rave: unknown option --method for job start.\n")
  expect_identical(ravemanager:::job_list_ids(ctx$paths), character())
})
