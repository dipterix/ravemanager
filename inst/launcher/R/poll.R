# The launcher's one poll: a registry of functions that a single loop in
# later's event loop (which shiny runs) calls in turn, once a second. The
# supervisor's round and what each page watches (the status bar and the
# terminal panel of the frame, Apps' sessions, the profiles the menus list,
# Configuration's lists and snippet folders) are such functions, so the
# launcher keeps one timer, not one for each page. Each is a function of no
# arguments that keeps its state in its own enclosure, reads reactive values
# only through shiny::isolate(), and sets a reactive value or sends a message
# only when what it watches has changed. A round in which nothing changed
# then runs no observer, and the page's busy bar, which shiny shows while an
# observer runs, stays still.
#
# new_launcher_context() makes the launcher's registry (ctx$poll),
# launcher_start_ticking() (R/supervisor.R) adds the supervisor's round and
# starts the loop, and launcher_poll() adds a page's function for as long as
# its session lasts. This file has the launcher's only call that schedules
# work in later's loop.

# A registry of functions of no arguments, called in turn: a list of
# - add(fn, key = NULL): registers `fn` and returns its id, a character
#   string; `key` names it when it fails (its id when NULL).
# - remove(id): unregisters it; an id that is not registered is ignored. A
#   registered function may remove itself, or another, while it runs.
# - run_once(): one round: calls each function registered when the round
#   starts, in the order they were added, each in a tryCatch() of its own. A
#   function removed earlier in the round is skipped, and one added during
#   the round waits for the next. An error calls on_error(key, error), and
#   the next function still runs.
# - start(): one round every `interval` seconds, in later's event loop, the
#   next scheduled once a round has ended; nothing while the loop runs
#   already.
# - stop(): ends the loop: the round already scheduled does nothing and
#   schedules nothing.
# - size(): the number of functions registered.
new_poll_registry <- function(interval = 1, on_error = function(key, error) NULL) {
  stopifnot(is.numeric(interval), length(interval) == 1, !is.na(interval), interval > 0,
            is.function(on_error))
  # The functions, named by their ids, in the order they were added:
  # list(fn, key) each
  entries <- list()
  count <- 0L
  running <- FALSE
  # Goes up at each start(), so a round scheduled before a stop() and a
  # start() is not the new loop's: it does nothing
  loop <- 0L

  poll_add <- function(fn, key = NULL) {
    if (!is.function(fn)) {
      stop("the poll takes a function of no arguments", call. = FALSE)
    }
    count <<- count + 1L
    id <- paste0("poll-", count)
    entries[[id]] <<- list(fn = fn, key = if (length(key)) as.character(key)[[1]] else id)
    id
  }

  poll_remove <- function(id) {
    if (is.character(id) && length(id) == 1 && !is.na(id) && !is.null(entries[[id]])) {
      entries[[id]] <<- NULL
    }
    invisible()
  }

  poll_run_once <- function() {
    for (id in names(entries)) {
      entry <- entries[[id]]
      # Removed earlier in this round
      if (is.null(entry)) {
        next
      }
      tryCatch(entry$fn(), error = function(e) {
        tryCatch(on_error(entry$key, e), error = function(e) NULL)
      })
    }
    invisible()
  }

  # The next round of loop `this`, while it is the loop that runs
  poll_schedule <- function(this) {
    if (running && identical(this, loop)) {
      later::later(function() poll_round(this), interval)
    }
    invisible()
  }

  poll_round <- function(this) {
    if (!running || !identical(this, loop)) {
      return(invisible())
    }
    poll_run_once()
    poll_schedule(this)
  }

  poll_start <- function() {
    if (running) {
      return(invisible(FALSE))
    }
    running <<- TRUE
    loop <<- loop + 1L
    poll_schedule(loop)
    invisible(TRUE)
  }

  poll_stop <- function() {
    running <<- FALSE
    invisible()
  }

  list(
    add = poll_add, remove = poll_remove, run_once = poll_run_once,
    start = poll_start, stop = poll_stop, size = function() length(entries)
  )
}

# Adds `fn`, a function of no arguments, to the launcher's poll for a page's
# `session` and takes it out when the session ends; `key` names it in
# launcher.log when it fails. `fn` runs once now too, so the page opens with
# what it shows, then at each round, with the session as its reactive
# domain, as the page's own observers have. Returns its id.
launcher_poll <- function(ctx, session, fn, key) {
  run <- function() shiny::withReactiveDomain(session, fn())
  id <- ctx$poll$add(run, key)
  session$onSessionEnded(function() ctx$poll$remove(id))
  # The page's server may run inside an observer: what `fn` reads must not
  # become that observer's dependency
  tryCatch(shiny::isolate(run()), error = function(e) launcher_poll_failed(ctx, key, e))
  invisible(id)
}

# What the launcher's poll does when one of its functions fails (its
# on_error, new_launcher_context()): a WARN line in launcher.log, "the <key>
# poll failed: <message>", once for each distinct message of that key
launcher_poll_failed <- function(ctx, key, error) {
  launcher_warn(ctx, sprintf("the %s poll failed", key), error, key = paste0("poll:", key))
}
