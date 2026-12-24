# `rave info` and the lists of the `rave` command: package list and missing,
# template list, subject samples, snippets status, module list and show. The
# readers here are ported from the old launcher (its Configuration and About
# pages); each is a function of its own so tests can give their own data.
# Internal; base R, and other packages only through asNamespace().

# A list that cannot be read is empty and carries the attribute "problem",
# which the commands print in its place (JSON: a "problem" key next to the
# list). The command still ends 0.
list_problem <- function(x) {
  problem <- attr(x, "problem")
  if (length(problem) == 1L && !is.na(problem) && nzchar(problem)) problem else NULL
}

# ---- Readers ---------------------------------------------------------------

# The R packages in `library` (the folders with a DESCRIPTION), as a
# data.frame of Package and Version. A version that cannot be read is "", and
# the attribute "problem" names the packages.
library_packages <- function(library) {
  folders <- list.files(library)
  folders <- folders[file.exists(file.path(library, folders, "DESCRIPTION"))]
  unread <- character()
  versions <- vapply(folders, function(folder) {
    version <- tryCatch(
      read.dcf(file.path(library, folder, "DESCRIPTION"), fields = "Version")[1, 1],
      error = function(e) NA_character_
    )
    if (is.na(version)) {
      unread <<- c(unread, folder)
      ""
    } else {
      unname(version)
    }
  }, "")
  packages <- data.frame(Package = folders, Version = unname(versions), stringsAsFactors = FALSE)
  if (length(unread)) {
    attr(packages, "problem") <- sprintf(
      "Could not read the version of %s.", paste(unread, collapse = ", ")
    )
  }
  packages
}

# The packages in the Python environment `environment`, as a data.frame of
# Package, Version and Installer, sorted by name: conda's records
# (conda-meta/<name>-<version>-<build>.json), then the packages another
# installer put in site-packages (a <name>-<version>.dist-info folder whose
# INSTALLER file names one other than conda, such as pip). NULL when there is
# no environment.
python_packages <- function(environment) {
  if (length(environment) != 1 || is.na(environment) || !nzchar(environment) || !dir.exists(environment)) {
    return(NULL)
  }
  conda <- list.files(file.path(environment, "conda-meta"), pattern = "^.+-[^-]+-[^-]+[.]json$")
  dist <- Sys.glob(file.path(environment, "lib", "python*", "site-packages", "*-*.dist-info"))
  installer <- vapply(dist, function(folder) {
    file <- file.path(folder, "INSTALLER")
    line <- if (file.exists(file)) suppressWarnings(readLines(file, n = 1L, warn = FALSE)) else character()
    if (length(line)) tolower(trimws(line[[1]])) else ""
  }, "", USE.NAMES = FALSE)
  other <- nzchar(installer) & installer != "conda"
  dist <- sub("[.]dist-info$", "", basename(dist[other]))
  packages <- data.frame(
    Package = c(sub("-[^-]+-[^-]+[.]json$", "", conda), sub("-.*$", "", dist)),
    Version = c(sub("^.*-([^-]+)-[^-]+[.]json$", "\\1", conda), sub("^[^-]*-", "", dist)),
    Installer = c(rep("conda", length(conda)), installer[other]),
    stringsAsFactors = FALSE
  )
  packages <- packages[order(tolower(packages$Package), packages$Installer), , drop = FALSE]
  rownames(packages) <- NULL
  packages
}

# The ANTs templates a profile has: the folders rpyANTs makes in
# <data>/R/rpyANTs/templates, where `data` is the profile's R data folder
# (profile_targets())
ants_installed_templates <- function(data) {
  folder <- file.path(data, "R", "rpyANTs", "templates")
  names <- list.files(folder)
  names[dir.exists(file.path(folder, names))]
}

# The sample subjects `rave subject install <name>` knows
sample_subject_names <- function() {
  package_names("ravecore", "sample subjects", "template_subjects", names)
}

# The template brains installed for the profile `path`; when the profile
# cannot be read, an empty list that says why
installed_brains <- function(path) {
  tryCatch(
    installed_template_subjects(path),
    error = function(e) {
      structure(character(), problem = sprintf(
        "Could not read which template brains are installed: %s", conditionMessage(e)
      ))
    }
  )
}

# The IP addresses of this Mac a session or the RAVE server can listen on:
# 127.0.0.1 first, then the others `read()` finds, without 0.0.0.0 (every
# address rather than one), each once. Only 127.0.0.1 when they cannot be
# read.
mac_addresses <- function(read = function() asNamespace("dipsaus")$get_ip(FALSE)$available) {
  found <- tryCatch(as.character(read()), error = function(e) character())
  found <- found[!is.na(found) & nzchar(found) & found != "0.0.0.0"]
  unique(c("127.0.0.1", found))
}

# The processes of any account whose command line holds
# "rave-pkg-start:<build_id>", as a data.frame of pid and user (as ps shows
# it). `table` is process_command_table(). None without a build id.
build_sessions_everywhere <- function(build_id, table = process_command_table(),
                                      user = function(pid) ps_value(pid, "user")) {
  none <- data.frame(pid = integer(), user = character(), stringsAsFactors = FALSE)
  if (!is.character(build_id) || length(build_id) != 1L || is.na(build_id) || !nzchar(build_id)) {
    return(none)
  }
  marker <- paste0(session_marker_prefix, build_id)
  pids <- table$pid[grepl(marker, table$command, fixed = TRUE, useBytes = TRUE)]
  pids <- unique(pids[!is.na(pids)])
  if (!length(pids)) {
    return(none)
  }
  users <- vapply(pids, function(pid) {
    value <- user(pid)
    if (length(value) != 1L || is.na(value)) NA_character_ else as.character(value)
  }, "")
  keep <- !is.na(users)
  data.frame(pid = as.integer(pids[keep]), user = users[keep], stringsAsFactors = FALSE)
}

# The visible RAVE modules in `dir` (where ravepipeline installs them:
# modules.yaml and modules/<id>/), in the order of RAVE's sidebar, as a
# data.frame of id, label and path; no rows when there are none. A module is
# listed when its folder exists and it is not hidden; the order is its
# group's order (without a group, its own), its own order, then its label (a
# missing order is last). When modules.yaml is missing or cannot be read,
# every folder, by id.
installed_modules <- function(dir) {
  empty <- data.frame(id = character(), label = character(), path = character(), stringsAsFactors = FALSE)
  folders <- file.path(dir, "modules")
  ids <- list.files(folders)
  ids <- sort(ids[dir.exists(file.path(folders, ids))], method = "radix")
  if (!length(ids)) {
    return(empty)
  }
  config_file <- file.path(dir, "modules.yaml")
  config <- if (file.exists(config_file)) {
    tryCatch(asNamespace("yaml")$read_yaml(config_file), error = function(e) NULL)
  }
  modules <- if (is.list(config)) config[["modules"]]
  if (!is.list(modules) || !length(modules) || is.null(names(modules))) {
    return(data.frame(id = ids, label = ids, path = file.path(folders, ids), stringsAsFactors = FALSE))
  }
  number <- function(x) {
    x <- suppressWarnings(as.numeric(x))
    if (length(x) == 1L && !is.na(x)) x else Inf
  }
  text <- function(x) if (is.character(x) && length(x) == 1L && !is.na(x) && nzchar(x)) x
  groups <- if (is.list(config[["groups"]])) config[["groups"]] else list()
  found <- list()
  for (id in intersect(names(modules), ids)) {
    module <- modules[[id]]
    if (!is.list(module)) {
      module <- list()
    }
    if (isTRUE(module[["hidden"]])) {
      next
    }
    group <- text(module[["group"]])
    own <- number(module[["order"]])
    found[[length(found) + 1L]] <- data.frame(
      id = id, label = if (length(text(module[["label"]]))) module[["label"]] else id,
      path = file.path(folders, id),
      group_order = if (length(group) && is.list(groups[[group]])) number(groups[[group]][["order"]]) else own,
      own_order = own, stringsAsFactors = FALSE
    )
  }
  if (!length(found)) {
    return(empty)
  }
  found <- do.call(rbind, found)
  found <- found[order(found$group_order, found$own_order, found$label), , drop = FALSE]
  rownames(found) <- NULL
  found[c("id", "label", "path")]
}

# ---- Helpers of the commands -------------------------------------------------

# The folder ravepipeline installs the modules in: under the profile's R data
# folder when the profile can be read, else this R's own
cli_modules_dir <- function(ctx) {
  data <- tryCatch(profile_targets(cli_profile_path(ctx))[["data"]], error = function(e) "")
  if (length(data) == 1L && !is.na(data) && nzchar(data)) {
    file.path(data, "R", "raveio", "shidashi_modules")
  } else {
    file.path(tools::R_user_dir("raveio", "data"), "shidashi_modules")
  }
}

# The first line `<python> --version` prints, "" when there is no program or
# it fails
python_version_text <- function(program) {
  if (length(program) != 1L || is.na(program) || !nzchar(program) || !file.exists(program)) {
    return("")
  }
  out <- tryCatch(suppressWarnings(system2(
    program, "--version", stdout = TRUE, stderr = TRUE, timeout = 10
  )), error = function(e) character())
  out <- trimws(out[nzchar(trimws(out))])
  if (length(out) && is.null(attr(out, "status"))) out[[1]] else ""
}

# Whole days since `time` (NA when it is not known)
age_in_days <- function(time, now = Sys.time()) {
  if (length(time) != 1L || is.na(time)) {
    return(NA_integer_)
  }
  as.integer(floor(as.numeric(difftime(now, time, units = "days"))))
}

# ---- rave info ---------------------------------------------------------------

# The versions of what the installer put in the build, as BUILD records them
# (the installer's write_build()): a field that is not there is ""
build_versions <- function(build_root) {
  build <- read_state_dcf(file.path(build_root, "BUILD"))
  names <- c("PythonVersion", "NodeVersion", "PandocVersion", "MiniforgeVersion")
  stats::setNames(vapply(names, function(name) {
    if (name %in% names(build)) unname(build[[name]]) else ""
  }, ""), names)
}

# `rave info [--json]`: the account, the build (BUILD: its id, R version,
# date and the versions of Python, Node.js, pandoc and Miniforge the
# installer put in it; UPDATED: when, by whom and how it last changed), the
# age, the Python of the profile in use (`<python> --version`), the paths
# (paths$profile is the profile in use, paths$installer_profile the
# installer's, RAVE_PKG_PROFILE as bin/rave sets it), this Mac's addresses
# and the build's sessions in every account. A value that is not known is
# "". Launcher 2 (inst/launcher2/launcher/context.py) reads account, admin,
# build, python, age_days and updated by name: keep those keys and their
# types.
cli_topic_info <- function(words, options, ctx) {
  cli_allow(options, "json", "info")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  record <- read_build_record(ctx$build)
  versions <- build_versions(ctx$build)
  build_id <- unname(record[["BuildId"]])
  admin <- isTRUE(file.access(file.path(ctx$build, "library"), 2L) == 0L)
  age <- age_in_days(build_last_change(record))
  targets <- tryCatch(profile_targets(cli_profile_path(ctx)), error = function(e) NULL)
  python <- python_version_text(
    if (length(targets) && nzchar(targets[["python"]])) file.path(targets[["python"]], "bin", "python") else ""
  )
  profile <- tryCatch(cli_profile_path(ctx), error = function(e) "")
  paths <- list(
    root = ctx$root, build = ctx$build, library = file.path(ctx$build, "library"),
    profile = profile, installer_profile = Sys.getenv("RAVE_PKG_PROFILE"), logs = ctx$paths$logs,
    jobs = ctx$paths$jobs, uninstall = file.path(ctx$build, "uninstall.sh")
  )
  addresses <- mac_addresses()
  sessions <- build_sessions_everywhere(build_id)
  if (ctx$json) {
    cli_out(cli_json(list(
      account = ctx$owner, admin = admin, build = build_id, r_version = unname(record[["RVersion"]]),
      date = unname(record[["Date"]]), updated = unname(record[["Updated"]]),
      updated_by = unname(record[["UpdatedBy"]]), change = unname(record[["Change"]]), age_days = age,
      python = python, python_version = unname(versions[["PythonVersion"]]),
      node_version = unname(versions[["NodeVersion"]]), pandoc_version = unname(versions[["PandocVersion"]]),
      miniforge_version = unname(versions[["MiniforgeVersion"]]), paths = paths, addresses = I(addresses),
      sessions = sessions
    )))
    return(0L)
  }
  cli_out(cli_record(c(
    list(
      Account = ctx$owner, Admin = if (admin) "yes" else "no", Build = build_id,
      RVersion = unname(record[["RVersion"]]), Date = unname(record[["Date"]]),
      Updated = unname(record[["Updated"]]), UpdatedBy = unname(record[["UpdatedBy"]]),
      Change = unname(record[["Change"]]),
      Age = if (is.na(age)) "" else sprintf("%d days", age), Python = python
    ),
    as.list(versions),
    list(
      Root = paths$root, Build_folder = paths$build, Library = paths$library,
      Profile = paths$profile, Installer_profile = paths$installer_profile, Logs = paths$logs, Jobs = paths$jobs,
      Uninstall = paths$uninstall, Addresses = addresses,
      Sessions = if (nrow(sessions)) {
        paste(sprintf("%d (%s)", sessions$pid, sessions$user), collapse = ", ")
      } else {
        "none"
      }
    )
  )))
  0L
}

# ---- rave package -----------------------------------------------------------

cli_topic_package <- function(words, options, ctx) {
  cli_subcommand("cli_package_", words, options, ctx)
}

cli_package_list <- function(words, options, ctx) {
  cli_allow(options, c("python", "json"), "package list")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  targets <- profile_targets(cli_profile_path(ctx))
  python <- command_option(options, "python") == "true"
  if (python) {
    target <- targets[["python"]]
    shared <- nzchar(target) && startsWith(target, file.path(ctx$root, "ExternBin", "conda", ""))
    packages <- python_packages(target)
  } else {
    target <- targets[["library"]]
    shared <- identical(
      normalizePath(target, winslash = "/", mustWork = FALSE),
      normalizePath(file.path(ctx$build, "library"), winslash = "/", mustWork = FALSE)
    )
    packages <- library_packages(target)
  }
  locked <- ""
  if (!nzchar(target)) {
    locked <- no_pkg_python_message
  } else if (!isTRUE(file.access(target, 2L) == 0L)) {
    locked <- if (shared) {
      "Only an administrator can change what every account shares."
    } else {
      sprintf("This account cannot write %s.", target)
    }
  }
  problem <- list_problem(packages)
  if (is.null(packages)) {
    packages <- data.frame(Package = character(), Version = character(), Installer = character(),
                           stringsAsFactors = FALSE)
  }
  if (ctx$json) {
    out <- list(
      kind = if (python) "python" else "r", target = target, shared = shared,
      locked = nzchar(locked), lock_reason = locked,
      packages = data.frame(
        package = packages$Package, version = packages$Version,
        installer = if ("Installer" %in% names(packages)) packages$Installer else rep("", nrow(packages)),
        stringsAsFactors = FALSE
      )
    )
    if (!is.null(problem)) out$problem <- problem
    cli_out(cli_json(out))
    return(0L)
  }
  cli_out(cli_record(list(
    Target = target, Shared = if (shared) "yes" else "no", Locked = locked
  )))
  if (!is.null(problem)) {
    cli_out(problem)
  }
  if (nrow(packages)) {
    columns <- if (python) c("Package", "Version", "Installer") else c("Package", "Version")
    rows <- lapply(seq_len(nrow(packages)), function(i) as.character(unlist(packages[i, columns])))
    cli_out(cli_table(rows, columns))
  }
  0L
}

cli_package_missing <- function(words, options, ctx) {
  cli_allow(options, "json", "package missing")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  targets <- profile_targets(cli_profile_path(ctx))
  missing <- missing_additions(
    file.path(ctx$root, "profiles", "additions.dcf"), targets[["library"]], targets[["python"]]
  )
  python <- isTRUE(attr(missing, "python"))
  waits <- missing$kind %in% c("py", "pip") & !python
  if (ctx$json) {
    cli_out(cli_json(list(
      python = python,
      missing = data.frame(
        package = missing$Package, kind = missing$kind, name = missing$name,
        waits_for_python = waits, stringsAsFactors = FALSE
      )
    )))
    return(0L)
  }
  if (!nrow(missing)) {
    cli_out("Nothing is missing.")
    return(0L)
  }
  rows <- lapply(seq_len(nrow(missing)), function(i) {
    c(missing$Package[[i]], if (waits[[i]]) "waits for Python" else "")
  })
  cli_out(cli_table(rows, c("Package", "Note")))
  0L
}

# ---- rave template, subject, snippets ---------------------------------------

cli_topic_template <- function(words, options, ctx) {
  cli_subcommand("cli_template_", words, options, ctx)
}

cli_template_list <- function(words, options, ctx) {
  cli_allow(options, "json", "template list")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  path <- cli_profile_path(ctx)
  offered <- offered_template_names()
  installed <- installed_brains(path)
  data <- tryCatch(profile_targets(path)[["data"]], error = function(e) "")
  ants_installed <- if (nzchar(data)) ants_installed_templates(data) else character()
  default <- tryCatch({
    value <- read_profile(path)$threeBrain$template_subject
    if (is.character(value) && length(value) == 1L && !is.na(value)) value else ""
  }, error = function(e) "")
  section <- function(offered, installed, default = NULL) {
    out <- list(offered = I(as.character(offered)), installed = I(as.character(installed)))
    if (!is.null(default)) out$default <- default
    problem <- c(list_problem(offered), list_problem(installed))
    if (length(problem)) out$problem <- paste(problem, collapse = " ")
    out
  }
  threebrain <- section(offered$threebrain, installed, default)
  ants <- section(offered$ants, ants_installed)
  if (ctx$json) {
    cli_out(cli_json(list(threebrain = threebrain, ants = ants)))
    return(0L)
  }
  rows <- list()
  for (name in union(offered$threebrain, installed)) {
    rows[[length(rows) + 1L]] <- c(
      name, "threeBrain", if (name %in% offered$threebrain) "yes" else "no",
      if (name %in% installed) "yes" else "no", if (identical(name, default)) "yes" else "no"
    )
  }
  for (name in union(offered$ants, ants_installed)) {
    rows[[length(rows) + 1L]] <- c(
      name, "ANTs", if (name %in% offered$ants) "yes" else "no",
      if (name %in% ants_installed) "yes" else "no", ""
    )
  }
  if (length(rows)) {
    cli_out(cli_table(rows, c("Name", "Kind", "Offered", "Installed", "Default")))
  }
  cli_out(c(list_problem(offered$threebrain), list_problem(installed), list_problem(offered$ants)))
  0L
}

cli_topic_subject <- function(words, options, ctx) {
  cli_subcommand("cli_subject_", words, options, ctx)
}

cli_subject_samples <- function(words, options, ctx) {
  cli_allow(options, "json", "subject samples")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  samples <- sample_subject_names()
  problem <- list_problem(samples)
  if (ctx$json) {
    out <- list(samples = I(as.character(samples)))
    if (!is.null(problem)) out$problem <- problem
    cli_out(cli_json(out))
    return(0L)
  }
  cli_out(if (is.null(problem)) as.character(samples) else problem)
  0L
}

cli_topic_snippets <- function(words, options, ctx) {
  cli_subcommand("cli_snippets_", words, options, ctx)
}

# The snippet folder of the profile: in the R cache folder the profile has
# (profile_targets()) when the profile can be read, else this R's own
cli_snippet_dir <- function(ctx) {
  cache <- tryCatch(profile_targets(cli_profile_path(ctx))[["cache"]], error = function(e) "")
  if (length(cache) == 1L && !is.na(cache) && nzchar(cache)) {
    file.path(cache, "R", "raveio", "rave-gists-main")
  } else {
    account_snippet_dir()
  }
}

cli_snippets_status <- function(words, options, ctx) {
  cli_allow(options, "json", "snippets status")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  own <- cli_snippet_dir(ctx)
  shared <- shared_snippet_dir(ctx$build)
  link <- Sys.readlink(own)
  is_link <- !identical(unname(link), "") && !is.na(link)
  own_exists <- dir.exists(own)
  shared_exists <- dir.exists(shared)
  offered <- own_exists && !is_link && shared_exists
  if (ctx$json) {
    cli_out(cli_json(list(
      own = own, own_exists = own_exists, link = is_link,
      link_target = if (is_link) unname(link) else "",
      shared = shared, shared_exists = shared_exists, offered = offered
    )))
    return(0L)
  }
  cli_out(cli_record(list(
    Own = own, Exists = if (own_exists) "yes" else "no", Link = if (is_link) "yes" else "no",
    Link_target = if (is_link) unname(link) else "",
    Shared = shared, Shared_exists = if (shared_exists) "yes" else "no",
    Use_shared_offered = if (offered) "yes" else "no"
  )))
  0L
}

# ---- rave module ------------------------------------------------------------

cli_topic_module <- function(words, options, ctx) {
  cli_subcommand("cli_module_", words, options, ctx)
}

cli_module_list <- function(words, options, ctx) {
  cli_allow(options, "json", "module list")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  modules <- tryCatch(installed_modules(cli_modules_dir(ctx)), error = function(e) e)
  problem <- NULL
  if (inherits(modules, "error")) {
    problem <- sprintf("Could not read the modules: %s", conditionMessage(modules))
    modules <- data.frame(id = character(), label = character(), path = character(),
                          stringsAsFactors = FALSE)
  }
  if (ctx$json) {
    out <- list(modules = data.frame(id = modules$id, label = modules$label, stringsAsFactors = FALSE))
    if (!is.null(problem)) out$problem <- problem
    cli_out(cli_json(out))
    return(0L)
  }
  if (!is.null(problem)) {
    cli_out(problem)
  } else if (nrow(modules)) {
    cli_out(cli_table(lapply(seq_len(nrow(modules)), function(i) c(modules$id[[i]], modules$label[[i]])),
                      c("Id", "Label")))
  }
  0L
}

# The URLs in a DESCRIPTION field (URL, BugReports), as the old dialog split
# them
description_urls <- function(value) {
  value <- trimws(unlist(strsplit(paste(value, collapse = " "), "(^|[, \n\t]{1,})http")))
  value <- value[nzchar(value)]
  if (length(value)) sprintf("http%s", value) else character()
}

cli_module_show <- function(words, options, ctx) {
  cli_allow(options, "json", "module show")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  id <- words[[1]]
  path <- file.path(cli_modules_dir(ctx), "modules", id)
  desc <- tryCatch({
    if (!plain_name(id)) {
      stop("it is not a module id", call. = FALSE)
    }
    asNamespace("ravepipeline")$get_module_description(path)
  }, error = function(e) e)
  if (inherits(desc, "error")) {
    message(sprintf("Could not read the description of %s: %s", id, conditionMessage(desc)))
    return(1L)
  }
  text <- function(name) {
    value <- desc[[name]]
    if (is.null(value)) "" else paste(as.character(value), collapse = " ")
  }
  authors <- desc[["Author"]]
  authors <- if (inherits(authors, "person")) {
    vapply(seq_along(authors), function(i) format(authors[i]), "")
  } else {
    as.character(authors)
  }
  citations <- vapply(desc[["Citations"]], function(citation) {
    paste(format(citation, style = "text"), collapse = " ")
  }, "")
  website <- description_urls(desc[["URL"]])
  bugs <- description_urls(desc[["BugReports"]])
  if (ctx$json) {
    cli_out(cli_json(list(
      id = id, version = text("Version"), title = text("Title"), description = text("Description"),
      license = text("License"), website = I(website), bug_reports = I(bugs),
      authors = I(authors), citations = I(unname(citations))
    )))
    return(0L)
  }
  cli_out(cli_record(list(
    Module = id, Version = text("Version"), Title = text("Title"),
    Description = text("Description"), License = text("License")
  )))
  for (item in list(list("Website", website), list("Bug reports", bugs),
                    list("Authors", authors), list("Citations", unname(citations)))) {
    if (length(item[[2]])) {
      cli_out(c(paste0(item[[1]], ":"), paste0("  ", item[[2]])))
    }
  }
  0L
}
