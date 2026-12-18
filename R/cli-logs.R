# Logs of RAVE sessions under ~/Library/Logs/RAVE: pruning. Base R only;
# everything is internal.
#
# A RAVE session writes its own output to Session-<ID>/console.log, with its
# record, server.dcf, beside it.

# Deletes old session logs and returns the deleted paths, invisibly: a
# `Session-*` folder goes when its server.dcf (or, without one, the folder)
# is older than `days`, `session_running(<session id>)` is FALSE and its id is
# not in `keep`. `keep` holds the ids of sessions that a job owns: `rave job
# sweep` handles their folders.
prune_session_logs <- function(paths = rave_paths(), now = Sys.time(),
                               days = 30, session_running = function(id) FALSE,
                               keep = character()) {
  deleted <- character()
  cutoff <- now - days * 86400

  folders <- list.files(paths$logs, pattern = "^Session-", full.names = TRUE)
  for (folder in folders[dir.exists(folders)]) {
    marker <- file.path(folder, "server.dcf")
    stamp <- file.mtime(if (file.exists(marker)) marker else folder)
    if (is.na(stamp) || stamp >= cutoff) {
      next
    }
    id <- paste0("session-", sub("^Session-", "", basename(folder)))
    if (!(id %in% keep) && !isTRUE(session_running(id))) {
      unlink(folder, recursive = TRUE)
      deleted <- c(deleted, folder)
    }
  }
  invisible(deleted)
}
