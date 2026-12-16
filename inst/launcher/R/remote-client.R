# The launcher's client side: the users this account added on RAVE servers
# (connections.dcf, `rave remote ... user add`), as the Apps page shows them.
# Every 5 s (every second for a user whose new session is to open here),
# GET /jobs for each, through curl's multi interface, so no page waits on a
# server: requests go into the pool ctx$remote$pool, and the launcher's poll
# lets curl work on them at each round. What each user's last request gave
# is ctx$remote$views[["<address> <group>:<name>"]], list(state, jobs, error,
# at), `state` one of:
# - "ok": `jobs` is the list GET /jobs gave (the jobs the user sees);
# - "unreachable": no reply;
# - "unknown-user": the server does not know the user at that address, or
#   the user's keys are not kept here any more;
# - "unverified": a refusal the client cannot check (the keys kept here are
#   not the ones the server knows), or a success that is not signed; never
#   acted on;
# - "error": a refusal the server signed, or a reply that is not the API's.
# `error` says why, as the commands say it ("" for "ok"); `at` is when.
# A job this launcher started there (New session, or Start) opens in the
# browser here once it runs (ctx$remote$opening).

# Whether this R has what a client needs: curl (requests), openssl (keys
# and MACs) and jsonlite (bodies)
remote_client_ready <- function() {
  all(vapply(c("curl", "openssl", "jsonlite"), requireNamespace, NA, quietly = TRUE))
}

# The key of user `user` ("<group>:<name>") of the RAVE server at `ip` in
# ctx$remote$views
remote_client_key <- function(ip, user) {
  paste(ip, user)
}

# The users saved here (connections.dcf), read again when the file changes
remote_client_saved <- function(ctx) {
  path <- ravemanager:::remote_table_path(ctx$paths, "connections")
  info <- file.info(path, extra_cols = FALSE)
  key <- list(info$mtime, info$size)
  if (is.null(ctx$remote$saved) || !identical(ctx$remote$saved_key, key)) {
    ctx$remote$saved <- ravemanager:::remote_connections_read(ctx$paths)
    ctx$remote$saved_key <- key
  }
  ctx$remote$saved
}

# What a request's result (remote_request_result()) says, as a view
remote_client_view <- function(result) {
  state <- if (is.null(result$error)) {
    "ok"
  } else if (identical(result$code, "unreachable")) {
    "unreachable"
  } else if (identical(result$code, "unknown-user")) {
    "unknown-user"
  } else if (!isTRUE(result$verified)) {
    "unverified"
  } else {
    "error"
  }
  jobs <- if (identical(state, "ok") && is.list(result$body$jobs)) result$body$jobs else list()
  list(state = state, jobs = jobs, error = result$error %||% "", at = Sys.time())
}

# Starts GET /jobs for user `row` (a row of connections.dcf, as a list),
# whose view is `key`; a user whose keys are not kept here gets its view at
# once
remote_client_request <- function(ctx, row, key) {
  user <- paste0(row$Group, ":", row$Name)
  saved <- ravemanager:::remote_saved_user(row$Address, user, NA_integer_, ctx$paths)
  if (is.null(saved$conn)) {
    ctx$remote$views[[key]] <- list(
      state = "unknown-user", jobs = list(), at = Sys.time(),
      error = "Its keys are not kept here any more."
    )
    return(invisible(FALSE))
  }
  request <- ravemanager:::remote_request_prepare("GET", saved$addr, "/api/v1/jobs", conn = saved$conn)
  finish <- function(view) {
    ctx$remote$busy[[key]] <- NULL
    ctx$remote$views[[key]] <- view
  }
  ctx$remote$busy[[key]] <- Sys.time()
  asNamespace("curl")$curl_fetch_multi(
    request$url, handle = request$handle, pool = ctx$remote$pool,
    done = function(reply) finish(remote_client_view(ravemanager:::remote_request_result(request, reply))),
    fail = function(why) finish(remote_client_view(ravemanager:::remote_request_failed(request, why)))
  )
  invisible(TRUE)
}

# One round: starts a request for each saved user whose view is older than
# `every` seconds (1 for one whose job is to open here) and that has none
# under way, forgets the views of users no longer saved, then lets curl work
# (up to 50 ms when a request was added). Returns the saved users.
remote_client_poll <- function(ctx, every = 5) {
  saved <- remote_client_saved(ctx)
  state <- ctx$remote
  keys <- remote_client_key(saved$Address, paste0(saved$Group, ":", saved$Name))
  state$views <- state$views[intersect(names(state$views), keys)]
  if (!nrow(saved)) {
    return(saved)
  }
  if (!remote_client_ready()) {
    for (key in keys) {
      state$views[[key]] <- list(
        state = "error", jobs = list(), at = Sys.time(),
        error = "This launcher cannot reach RAVE servers: it needs the R packages curl, openssl and jsonlite."
      )
    }
    return(saved)
  }
  if (is.null(state$pool)) {
    state$pool <- asNamespace("curl")$new_pool()
  }
  waiting <- unique(vapply(state$opening, `[[`, "", "key"))
  added <- FALSE
  now <- Sys.time()
  for (i in seq_len(nrow(saved))) {
    key <- keys[[i]]
    if (!is.null(state$busy[[key]])) {
      next
    }
    at <- state$views[[key]]$at
    due <- if (key %in% waiting) 1 else every
    if (is.null(at) || isTRUE(state$due[[key]]) || as.numeric(difftime(now, at, units = "secs")) >= due) {
      state$due[[key]] <- NULL
      added <- remote_client_request(ctx, as.list(saved[i, , drop = FALSE]), key) || added
    }
  }
  if (length(state$busy)) {
    asNamespace("curl")$multi_run(timeout = if (added) 0.05 else 0, pool = state$pool)
  }
  saved
}

# The job `id` among those of `view` (a view, or a card), as the server
# gave it; NULL when it is not there
remote_client_job <- function(view, id) {
  for (job in view$jobs %||% list()) {
    if (identical(job$id, id)) {
      return(job)
    }
  }
  NULL
}

# One string of a job the server gave, or "" (a missing field, JSON null)
remote_job_text <- function(x) {
  if (is.character(x) && length(x) == 1 && !is.na(x)) x else ""
}

# --group=<group>, or nothing for (no-group)
remote_group_option <- function(group) {
  if (length(group) == 1 && !is.na(group) && nzchar(group) && !identical(group, ravemanager:::remote_no_group)) {
    paste0("--group=", group)
  }
}

# The address of a user saved here (a row of connections.dcf), as --addr
# takes it
remote_connection_where <- function(row) {
  port <- suppressWarnings(as.integer(row$Port))
  if (length(port) != 1 || is.na(port)) {
    port <- ravemanager:::remote_default_port
  }
  ravemanager:::remote_where(list(ip = row$Address, port = port))
}

# What the Apps page shows of each saved user (`saved`, remote_client_poll()):
# list(id ("<address>|<group>:<name>", the id of its buttons), key (of its
# view), where, user, group, name, profile, server_name, state ("" until its
# first answer), error, jobs), without times, so that a card is drawn again
# only when what it shows changes
remote_client_cards <- function(ctx, saved) {
  lapply(seq_len(nrow(saved)), function(i) {
    row <- as.list(saved[i, , drop = FALSE])
    user <- paste0(row$Group, ":", row$Name)
    key <- remote_client_key(row$Address, user)
    view <- ctx$remote$views[[key]]
    list(
      id = paste0(row$Address, "|", user), key = key, where = remote_connection_where(row), user = user,
      group = row$Group, name = row$Name, profile = row$Profile, server_name = row$ServerName,
      state = view$state %||% "", error = view$error %||% "", jobs = view$jobs %||% list()
    )
  })
}

# Remembers that job `job` of the user whose view is `key` (at `where`) opens
# in the browser here once it runs, and asks the server again at once
remote_client_expect <- function(ctx, key, job, where) {
  ctx$remote$opening[[paste(key, job)]] <- list(key = key, job = job, where = where, since = Sys.time())
  ctx$remote$due[[key]] <- TRUE
  invisible()
}

# Opens in the browser each job remote_client_expect() remembers that runs
# now, as an answer of its server after that says; gives notices for those
# that failed, stopped, or did not run within `timeout` seconds, which are
# forgotten too
remote_client_open <- function(ctx, timeout = 200) {
  notices <- list()
  for (name in names(ctx$remote$opening)) {
    item <- ctx$remote$opening[[name]]
    view <- ctx$remote$views[[item$key]]
    job <- if (!is.null(view$at) && view$at > item$since) remote_client_job(view, item$job)
    status <- remote_job_text(job$status)
    url <- remote_job_text(job$url)
    notice <- NULL
    if (identical(status, "running") && nzchar(url)) {
      utils::browseURL(url)
    } else if (status %in% c("failed", "stopped")) {
      why <- remote_job_text(job$error)
      notice <- apps_notice("danger", sprintf(
        "%s on %s %s before it ran%s", item$job, item$where, status, if (nzchar(why)) paste0(": ", why) else "."
      ))
    } else if (as.numeric(difftime(Sys.time(), item$since, units = "secs")) > timeout) {
      notice <- apps_notice("warning", sprintf(
        "%s on %s did not run within %d s; it does not open here.", item$job, item$where, as.integer(timeout)
      ))
    } else {
      next
    }
    ctx$remote$opening[[name]] <- NULL
    notices <- c(notices, list(notice))
  }
  Filter(Negate(is.null), notices)
}
