# Secrets of the RAVE server and of `rave remote`: on a server, the private
# half of each user key it made; on a client, the keys of each user it added.
# One interface for every OS: secret_set(), secret_get() and secret_delete()
# go to the store secret_backend() names. For now the only store is "file":
# records of Service, Account and Value in remote/secrets.dcf under
# Application Support, so nothing asks the macOS keychain while this is
# tried out. The macOS keychain, Windows' credential store or Linux's secret
# service would each be one more store in the switches below. Internal.

# The secret store in use: RAVE_SECRET_STORE when it is set, else "file".
# A store this version does not have stops.
secret_backend <- function() {
  name <- Sys.getenv("RAVE_SECRET_STORE", unset = "")
  if (!nzchar(name)) {
    name <- "file"
  }
  if (!name %in% "file") {
    stop(sprintf("%s is not a secret store this version knows.", name), call. = FALSE)
  }
  name
}

# Keeps `value` as the secret of `account` in `service`, replacing one kept
# before
secret_set <- function(service, account, value, paths = launcher_paths()) {
  switch(secret_backend(), file = secret_file_set(service, account, value, paths))
  invisible(TRUE)
}

# The secret of `account` in `service`, or NULL when none is kept
secret_get <- function(service, account, paths = launcher_paths()) {
  switch(secret_backend(), file = secret_file_get(service, account, paths))
}

# Forgets the secret of `account` in `service`; TRUE when one was kept
secret_delete <- function(service, account, paths = launcher_paths()) {
  switch(secret_backend(), file = secret_file_delete(service, account, paths))
}

# The file store: a table of the remote folder, under its lock
secret_file_columns <- c("Service", "Account", "Value")

secret_file_path <- function(paths) {
  file_path(paths$remote, "secrets.dcf")
}

secret_file_set <- function(service, account, value, paths) {
  update_records(secret_file_path(paths), secret_file_columns, function(table) {
    table <- table[!(table$Service == service & table$Account == account), , drop = FALSE]
    add_record(table, list(Service = service, Account = account, Value = value))
  })
  invisible(TRUE)
}

secret_file_get <- function(service, account, paths) {
  table <- read_records(secret_file_path(paths), secret_file_columns)
  hit <- which(table$Service == service & table$Account == account)
  if (!length(hit)) {
    return(NULL)
  }
  table$Value[[hit[[length(hit)]]]]
}

secret_file_delete <- function(service, account, paths) {
  path <- secret_file_path(paths)
  if (is.null(secret_file_get(service, account, paths))) {
    return(FALSE)
  }
  found <- FALSE
  update_records(path, secret_file_columns, function(table) {
    hit <- table$Service == service & table$Account == account
    found <<- any(hit)
    table[!hit, , drop = FALSE]
  })
  found
}
