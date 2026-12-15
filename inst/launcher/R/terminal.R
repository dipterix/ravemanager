# The terminal panel: a read-only view of one log at a time (the launcher's
# launcher.log, which the commands it runs write into too, or a session's
# console.log), which follows the file as it grows. The page asks for
# nothing: the frame's server reads the chosen file from where it left off
# every 500 ms and sends what is new.
#
# Which log the panel shows, and whether it is open, is in the launcher
# context (ctx$terminal), so any page can ask for it: terminal_show().

# What `path` holds from byte `offset` on, at most `max_bytes` of it:
# list(text, offset, reset). `offset` is where the next read starts. A file
# that is now shorter than `offset` was rotated or replaced: it is read from
# its start and `reset` is TRUE. A character cut in two at the end waits for
# the next read. A missing file is empty. A first read (offset 0) of a long
# file starts `max_bytes` before its end, at a line.
terminal_read <- function(path, offset = 0, max_bytes = 262144) {
  offset <- as.numeric(offset)
  size <- if (length(path) == 1 && !is.na(path) && file.exists(path)) file.size(path) else NA
  if (is.na(size)) {
    return(list(text = "", offset = offset, reset = FALSE))
  }
  reset <- size < offset
  if (reset) {
    offset <- 0
  }
  skip_line <- FALSE
  if (offset == 0 && size > max_bytes) {
    offset <- size - max_bytes
    skip_line <- TRUE
  }
  n <- min(size - offset, max_bytes)
  if (n <= 0) {
    return(list(text = "", offset = offset, reset = reset))
  }
  con <- file(path, "rb")
  on.exit(close(con), add = TRUE)
  seek(con, offset)
  bytes <- readBin(con, "raw", n)
  start <- 1L
  if (skip_line) {
    newline <- which(bytes == as.raw(10L))
    start <- if (length(newline)) newline[[1]] + 1L else length(bytes) + 1L
  }
  # A UTF-8 character cut at the end: leave its bytes for the next read
  keep <- length(bytes)
  tail_start <- max(start, keep - 3L)
  for (i in rev(seq.int(tail_start, length.out = max(0L, keep - tail_start + 1L)))) {
    value <- as.integer(bytes[[i]])
    if (value < 0x80L) {
      break
    }
    if (value >= 0xC0L) {
      need <- if (value >= 0xF0L) 4L else if (value >= 0xE0L) 3L else 2L
      if (keep - i + 1L < need) {
        keep <- i - 1L
      }
      break
    }
  }
  used <- if (keep >= start) bytes[start:keep] else raw()
  # R strings cannot hold NUL
  used[used == as.raw(0L)] <- as.raw(0x3FL)
  text <- rawToChar(used)
  Encoding(text) <- "UTF-8"
  # Bytes that are not UTF-8 show as "?", so the page always gets text
  if (!validUTF8(text)) {
    text <- iconv(text, "UTF-8", "UTF-8", sub = "?")
    Encoding(text) <- "UTF-8"
  }
  list(text = text, offset = offset + keep, reset = reset)
}

# The logs the panel's menu offers, as a data.frame of label, path and kind:
# the launcher's one log, launcher.log ("Launcher"), its previous part,
# launcher.log.1, once a rotation has made it ("Launcher (previous)", kind
# "previous"), then the console.log of every session made since the build
# last changed, newest first ("Session <id>"). A session's time is the local
# time its id names; the build's last change is UPDATED's Updated, else the
# start of the day of BUILD's Date (build_last_change()), read again at each
# call, so an update another account makes counts at the next refresh.
# Without either date every session is listed, those whose id is not a time
# last. The log the panel shows (`shown`) stays listed, so the menu can name
# it.
terminal_logs <- function(ctx = launcher_context(), shown = ctx$terminal$path) {
  paths <- ctx$paths
  label <- "Launcher"
  path <- paths$launcher_log
  kind <- "launcher"
  previous <- terminal_previous_log(paths)
  if (file.exists(previous) && !dir.exists(previous)) {
    label <- c(label, "Launcher (previous)")
    path <- c(path, previous)
    kind <- c(kind, "previous")
  }
  sessions <- list.files(paths$logs, pattern = "^Session-")
  sessions <- sessions[dir.exists(file.path(paths$logs, sessions))]
  if (length(sessions)) {
    logs <- file.path(paths$logs, sessions, "console.log")
    made <- ravemanager:::session_id_time(paste0("session-", sub("^Session-", "", sessions)))
    since <- ravemanager:::build_last_change(ravemanager:::launcher_build_record(ctx$build))
    keep <- if (is.na(since)) {
      rep(TRUE, length(sessions))
    } else {
      (!is.na(made) & made >= since) | logs %in% shown
    }
    order <- order(made[keep], sessions[keep], decreasing = TRUE)
    sessions <- sessions[keep][order]
    # The filter can keep none: sprintf() then gives no label, where paste()
    # would give one, "Session ", for the empty set
    label <- c(label, sprintf("Session %s", sub("^Session-", "", sessions)))
    path <- c(path, logs[keep][order])
    kind <- c(kind, rep("session", length(sessions)))
  }
  data.frame(label = label, path = path, kind = kind, stringsAsFactors = FALSE)
}

# launcher.log's previous part, launcher.log.1, which a rotation makes
# (ravemanager:::rotate_log())
terminal_previous_log <- function(paths) {
  paste0(paths$launcher_log, ".1")
}

# Asks the panel to show `path`, opening it when `open` is TRUE
terminal_show <- function(ctx, path, open = TRUE) {
  ctx$terminal$path <- path
  if (isTRUE(open)) {
    ctx$terminal$open <- TRUE
  }
  ctx$terminal$serial <- ctx$terminal$serial + 1L
  invisible(path)
}

# Shows a file in Finder (`open -R`), or its folder when the file is not there
reveal_in_finder <- function(path) {
  if (!file.exists(path)) {
    path <- dirname(path)
  }
  system2("/usr/bin/open", c("-R", shQuote(path)), wait = FALSE)
  invisible(path)
}

# The frame's part of the panel: follows ctx$terminal and the file, and takes
# the page's requests (open or close, another log, Show in Finder)
terminal_server <- function(input, output, session, ctx = launcher_context()) {
  state <- new.env(parent = emptyenv())
  state$serial <- -1L
  state$path <- ""
  state$offset <- 0
  state$logs <- NULL
  state$logs_at <- 0
  state$stamp <- NULL

  send <- function(type, message) {
    session$sendCustomMessage(paste0("ravelauncher.", type), message)
  }

  terminal_poll <- function() {
    term <- ctx$terminal
    if (!identical(state$serial, term$serial)) {
      state$serial <- term$serial
      state$path <- term$path
      state$offset <- 0
      state$stamp <- NULL
      state$logs_at <- 0
      send("terminal_show", list(path = term$path, open = isTRUE(term$open)))
    }
    now <- as.numeric(Sys.time())
    if (now - state$logs_at > 2) {
      state$logs_at <- now
      logs <- terminal_logs(ctx)
      if (!identical(logs, state$logs)) {
        state$logs <- logs
        send("terminal_logs", list(
          logs = unname(lapply(seq_len(nrow(logs)), function(i) {
            list(label = logs$label[[i]], path = logs$path[[i]])
          })),
          path = state$path
        ))
      }
    }
    if (nzchar(state$path)) {
      # launcher.log.1 is never written to: it changes only when a rotation
      # replaces it (its size and time change), and is then read again from
      # its start
      replaced <- FALSE
      if (identical(state$path, terminal_previous_log(ctx$paths))) {
        info <- file.info(state$path)
        stamp <- c(info$size, as.numeric(info$mtime))
        replaced <- !is.null(state$stamp) && !identical(stamp, state$stamp)
        state$stamp <- stamp
        if (replaced) {
          state$offset <- 0
        }
      }
      chunk <- terminal_read(state$path, state$offset)
      state$offset <- chunk$offset
      reset <- chunk$reset || replaced
      if (reset || nzchar(chunk$text)) {
        send("terminal_append", list(path = state$path, text = chunk$text, reset = reset))
      }
    }
  }

  shiny::observe({
    shiny::invalidateLater(500)
    # A log that cannot be read must not end the page's session; the error is
    # logged once
    tryCatch(terminal_poll(), error = function(e) {
      launcher_warn(ctx, "could not update the terminal panel", e, key = "terminal")
    })
  })

  # The page reports the panel opened or closed, or another log chosen
  shiny::observeEvent(input$launcher_terminal_state, {
    value <- input$launcher_terminal_state
    if (is.logical(value$open) && length(value$open) == 1) {
      ctx$terminal$open <- isTRUE(value$open)
      tryCatch(
        update_launcher_settings(ctx, TerminalOpen = if (ctx$terminal$open) "yes" else "no"),
        error = function(e) launcher_warn(ctx, "could not save the terminal panel's state", e)
      )
    }
    path <- value$path
    if (is.character(path) && length(path) == 1 && nzchar(path) && !identical(path, ctx$terminal$path)) {
      # Only a log the menu lists. A menu that cannot be read must not end the
      # page's session: the log shown stays, and a WARN line says why
      listed <- tryCatch(path %in% terminal_logs(ctx)$path, error = function(e) {
        launcher_warn(ctx, "could not read the terminal panel's logs", e)
        FALSE
      })
      if (listed) {
        terminal_show(ctx, path, open = FALSE)
      }
    }
  })

  shiny::observeEvent(input$launcher_terminal_reveal, {
    if (nzchar(state$path)) {
      ctx$reveal(state$path)
    }
  })
  invisible()
}
