# Remote Connection: this Mac as a RAVE server, and the users this account
# has on other RAVE servers. The API is in REMOTE-API.md, the server in
# R/remote-server.R, and the commands (`rave host`, `rave remote`) in
# ravemanager's R/remote-commands.R; this file is the page.
# - RAVE Server: On/Off in its header. On listens on the address and port
#   chosen (one of this Mac's addresses: users are bound to it), which are
#   locked while it is on; both are saved in user-settings.dcf with
#   ServerEnabled, so the server listens again when the launcher starts
#   again. The card says where it listens or why it could not, and folds the
#   known limitations.
# - Remote users, in three tabs. Users: Add user runs `rave host user add`
#   and shows the key and the `rave remote ... user add` line to give, each
#   with Copy (Key shows them again until the user connects); Delete asks
#   first, naming their sessions that run, then runs `rave host user
#   delete`. Groups: (no-group) and each group with its profile and users;
#   Add group, Change profile and Delete run `rave host group add|set|
#   delete`. Jobs: the sessions remote users started, each with Stop (`rave
#   host job stop <job>`); Stop all asks first, then runs `rave host job stop
#   --all`.
# - Users on other RAVE servers: the users this account added
#   (connections.dcf), each with Check (`rave remote ... user list --user`)
#   and Delete (asks first, then `rave remote ... user delete`, with --local
#   when ticked); Add runs `rave remote ... user add` with the key the
#   server's user gave.
# Every command runs through the supervisor, its output in the terminal
# panel; what it writes to RAVE_RESULT_FILE (run_rave_result()) shows at the
# round of the launcher's poll after it ends, as a toast or, for a user
# added, as the dialog with their key. Other clicks show what they did, or
# why they did not, as a toast (launcher_toast()).

# What the page says about the RAVE server's limits, under "Known
# limitations"
remote_limitations <- c(
  paste("Groups are not a security boundary: every session runs as this Mac's account and can reach",
        "any file it can, other groups' data included. Groups decide what the API lists and the",
        "profile sessions start with."),
  paste("A RAVE session has no login: anyone who can reach its address and port can open it. The API",
        "decides who starts, lists and stops sessions."),
  "Plain HTTP: requests and replies are signed, not encrypted.",
  paste("The server needs the RAVE launcher running; so does the age limit that stops sessions still",
        "running SessionMaxDays (2) days after their start."),
  "The age limit counts from a session's start, not its last use: a session still in use stops too.",
  "Clocks may differ by up to 5 minutes; beyond that, requests are refused."
)

remote_ui <- function(ns) {
  shiny::tagList(
    shidashi::card(
      "RAVE Server",
      class = "ravedash-input-card",
      tools = shiny::uiOutput(ns("switch"), inline = TRUE),
      shiny::uiOutput(ns("server")),
      shiny::p(
        class = "small text-muted mb-1",
        "It runs while the RAVE launcher runs. Turning it off leaves the sessions it started running."
      ),
      shiny::tags$details(
        class = "launcher-details small",
        shiny::tags$summary("Known limitations"),
        shiny::tags$ul(class = "mb-0 mt-1 ps-3", lapply(remote_limitations, shiny::tags$li))
      )
    ),
    shidashi::card_tabset(
      remote_users_tab(ns), remote_groups_tab(ns), remote_jobs_tab(ns),
      inputId = ns("tabs"), title = "Remote users", names = c("Users", "Groups", "Jobs"),
      class = "ravedash-input-card"
    ),
    shidashi::card(
      "Users on other RAVE servers",
      class = "ravedash-input-card",
      shiny::uiOutput(ns("connections")),
      footer = remote_client_form(ns)
    )
  )
}

# Users: Add user (a group, filled by the server from groups.dcf, and a
# name), then the users
remote_users_tab <- function(ns) {
  shiny::tagList(
    shiny::div(
      class = "d-flex flex-wrap align-items-end gap-2 mb-2 launcher-inline-form",
      shiny::selectInput(ns("user_group"), "Group", choices = ravemanager:::remote_no_group, selectize = FALSE),
      shiny::textInput(ns("user_name"), "Name", placeholder = "alice"),
      shiny::actionButton(ns("add_user"), "Add user", icon = shiny::icon("plus"), class = "btn-sm btn-primary")
    ),
    shiny::uiOutput(ns("users"))
  )
}

# Groups: Add group (a name and a profile, the menu filled by the server),
# then the groups
remote_groups_tab <- function(ns) {
  shiny::tagList(
    shiny::div(
      class = "d-flex flex-wrap align-items-end gap-2 mb-2 launcher-inline-form",
      shiny::textInput(ns("group_name"), "Group", placeholder = "lab-a"),
      shiny::selectInput(ns("group_profile"), "Profile", choices = character(), selectize = FALSE),
      shiny::actionButton(ns("add_group"), "Add group", icon = shiny::icon("plus"), class = "btn-sm btn-primary")
    ),
    shiny::uiOutput(ns("groups"))
  )
}

# Jobs: Stop all, then the sessions of remote users
remote_jobs_tab <- function(ns) {
  shiny::tagList(
    shiny::div(
      class = "d-flex flex-wrap align-items-center gap-2 mb-2",
      shiny::span(
        class = "small text-muted flex-grow-1",
        "The sessions remote users started on this Mac; its own are on the Apps page."
      ),
      shiny::actionButton(ns("stop_all"), "Stop all", icon = shiny::icon("stop"), class = "btn-sm btn-outline-danger")
    ),
    shiny::uiOutput(ns("jobs"))
  )
}

# Add (client): the server's address and port, the user's group and name,
# and the key the server's user gave
remote_client_form <- function(ns) {
  port <- shiny::numericInput(
    ns("client_port"), NULL, value = ravemanager:::remote_default_port, min = 1024, max = 65535, step = 1,
    width = "7rem"
  )
  port <- htmltools::tagQuery(port)$find("input")$addClass("form-control-sm")$addAttrs(
    `aria-label` = "Port", title = "Port"
  )$allTags()
  shiny::tagList(
    shiny::p(
      class = "small text-muted mb-1",
      "Add a user a RAVE server's user made for you: the server's address and port, the group and name, and the key."
    ),
    shiny::div(
      class = "d-flex flex-wrap align-items-center gap-2",
      shiny::div(footer_text_input(ns("client_address"), "Address of the RAVE server", "IP address")),
      shiny::div(port),
      shiny::div(footer_text_input(ns("client_group"), "Group", "group (optional)")),
      shiny::div(footer_text_input(ns("client_name"), "Name", "name")),
      shiny::div(class = "flex-grow-1", footer_text_input(ns("client_key"), "Key", "rave-key-1:...")),
      shiny::actionButton(ns("add_connection"), "Add", icon = shiny::icon("plus"), class = "btn-sm btn-primary")
    )
  )
}

# The switch in the server's header: a click sends "server-on" or
# "server-off" to `input` (launcher.js, which keeps the box as it is: the
# server draws it again once it has acted)
remote_switch_ui <- function(on, input) {
  shiny::div(
    class = "form-check form-switch mb-0 launcher-server-switch",
    title = if (on) "Turn the RAVE server off" else "Turn the RAVE server on",
    `data-launcher-action` = if (on) "server-off" else "server-on", `data-launcher-id` = "",
    `data-launcher-input` = input,
    shiny::tags$input(
      type = "checkbox", class = "form-check-input", role = "switch", `aria-label` = "RAVE server",
      checked = if (on) NA
    ),
    shiny::tags$label(class = "form-check-label small", if (on) "On" else "Off")
  )
}

# The first address of `addresses` that is not 127.0.0.1 (other computers
# reach the server there), else the first
remote_default_address <- function(addresses) {
  others <- setdiff(addresses, "127.0.0.1")
  if (length(others)) others[[1]] else if (length(addresses)) addresses[[1]] else ""
}

# The address and port the fields show (`view`, remote_server_view()): where
# the server listens while it is on; otherwise what the page chose last
# (`address` and `port`, the fields' values) when it can be one, else what
# is saved, else the defaults
remote_fields <- function(view, address = NULL, port = NULL) {
  if (identical(view$status, "on")) {
    return(list(address = view$address, port = view$port))
  }
  address <- input_text(address)
  if (!(address %in% view$addresses)) {
    address <- if (view$saved_address %in% view$addresses) view$saved_address else remote_default_address(view$addresses)
  }
  if (!is.numeric(port) || length(port) != 1 || is.na(port)) {
    port <- suppressWarnings(as.numeric(view$saved_port))
    if (length(port) != 1 || is.na(port)) {
      port <- ravemanager:::remote_default_port
    }
  }
  list(address = address, port = port)
}

# The server's address and port, and its state: "Listening on <where>",
# "Off", or why it could not listen. The fields are locked while it is on.
remote_server_ui <- function(ns, view, address = NULL, port = NULL) {
  on <- identical(view$status, "on")
  fields <- remote_fields(view, address, port)
  choices <- unique(c(if (on) view$address, view$addresses))
  address_input <- shiny::selectInput(
    ns("server_address"), "Address", choices = choices, selected = fields$address, selectize = FALSE
  )
  port_input <- shiny::numericInput(ns("server_port"), "Port", value = fields$port, min = 1024, max = 65535, step = 1)
  if (on) {
    address_input <- htmltools::tagQuery(address_input)$find("select")$addAttrs(disabled = NA)$allTags()
    port_input <- htmltools::tagQuery(port_input)$find("input")$addAttrs(disabled = NA)$allTags()
  }
  state <- switch(
    view$status,
    on = shiny::span(class = "text-success", sprintf("Listening on %s", view$where)),
    error = shiny::span(class = "text-danger", view$error),
    shiny::span(class = "text-muted", "Off")
  )
  shiny::tagList(
    shiny::div(class = "d-flex flex-wrap align-items-end gap-3 mb-2 launcher-inline-form", address_input, port_input),
    shiny::p(class = "mb-1", state),
    shiny::p(
      class = "small text-muted mb-1",
      if (on) {
        "Locked while it is on: turn it off to change them."
      } else {
        "Users are bound to the address: those added at another one reach the server only when it listens there."
      }
    )
  )
}

# The server's state for the page: status, where it listens, why it could
# not, this Mac's addresses (none when they cannot be read) and what is
# saved
remote_server_view <- function(ctx) {
  state <- ctx$remote
  settings <- launcher_settings(ctx)
  addresses <- tryCatch(as.character(ctx$addresses()), error = function(e) {
    launcher_warn(ctx, "could not list the addresses of this Mac", e, key = "remote-addresses")
    character()
  })
  list(
    status = state$status, address = state$address, port = state$port, error = state$error,
    where = if (identical(state$status, "on")) {
      ravemanager:::remote_where(list(ip = state$address, port = state$port))
    } else "",
    addresses = addresses, saved_address = unname(settings[["ServerAddress"]]),
    saved_port = unname(settings[["ServerPort"]])
  )
}

# What the tables depend on: the times and sizes of `paths`
remote_files_key <- function(paths) {
  info <- file.info(paths, extra_cols = FALSE)
  list(info$mtime, info$size)
}

# (no-group), then the groups of groups.dcf: their profile (the default
# profile for one without its own), its label among `choices`, and their
# number of users
remote_page_groups <- function(ctx, choices, users) {
  groups <- ravemanager:::remote_groups_read(ctx$paths)
  default <- launcher_default_profile(ctx)
  no_group <- ravemanager:::remote_no_group
  names <- c(no_group, setdiff(groups$Group, no_group))
  profile <- vapply(names, function(group) {
    hit <- match(group, groups$Group)
    if (is.na(hit) || !nzchar(groups$Profile[[hit]])) default else groups$Profile[[hit]]
  }, "", USE.NAMES = FALSE)
  data.frame(
    group = names, profile = profile,
    label = vapply(profile, launcher_profile_label, "", choices = choices, USE.NAMES = FALSE),
    users = vapply(names, function(group) sum(users$Group == group), 1L, USE.NAMES = FALSE),
    stringsAsFactors = FALSE
  )
}

# The sessions remote users started, as Apps lists sessions (apps_sessions())
remote_page_jobs <- function(ctx) {
  listed <- apps_sessions(ctx)
  listed <- listed[!is.na(listed$job_user) & nzchar(listed$job_user), , drop = FALSE]
  rownames(listed) <- NULL
  listed
}

remote_table <- function(columns, rows) {
  shiny::tags$table(
    class = "table table-sm table-hover align-middle mb-0 launcher-sessions",
    shiny::tags$thead(shiny::tags$tr(lapply(names(columns), function(name) {
      shiny::tags$th(class = if (isTRUE(columns[[name]])) "launcher-fit", name)
    }))),
    shiny::tags$tbody(rows)
  )
}

# The users of the RAVE server: Key (until they connect) and Delete
remote_users_ui <- function(users, input) {
  if (!nrow(users)) {
    return(shiny::p(class = "text-muted my-1", "No users yet. Add user makes one, with the key to give them."))
  }
  rows <- lapply(seq_len(nrow(users)), function(i) {
    user <- users$User[[i]]
    connected <- nzchar(users$ClientKey[[i]])
    shiny::tags$tr(
      shiny::tags$td(user),
      shiny::tags$td(users$Address[[i]]),
      shiny::tags$td(if (connected) users$Client[[i]] else shiny::span(class = "text-muted", "(not yet)")),
      shiny::tags$td(class = "launcher-fit", substr(users$Created[[i]], 1L, 10L)),
      shiny::tags$td(shiny::div(
        class = "launcher-icon-buttons",
        icon_button(
          "key", if (connected) "Key (used: they have connected)" else "Show the key to give them",
          "user-key", user, input, disabled = connected
        ),
        icon_button("trash-can", "Delete", "user-delete", user, input, class = "launcher-icon-delete")
      ))
    )
  })
  remote_table(c(User = FALSE, Address = FALSE, `Connected from` = FALSE, Added = TRUE, Operation = TRUE), rows)
}

# The groups: Change profile, and Delete for a group without users
remote_groups_ui <- function(groups, input) {
  no_group <- ravemanager:::remote_no_group
  rows <- lapply(seq_len(nrow(groups)), function(i) {
    group <- groups$group[[i]]
    count <- groups$users[[i]]
    tip <- if (identical(group, no_group)) {
      sprintf("%s is always there", no_group)
    } else if (count > 0) {
      "Delete (it has users: delete them first)"
    } else {
      "Delete"
    }
    shiny::tags$tr(
      shiny::tags$td(group),
      shiny::tags$td(shiny::span(title = groups$profile[[i]], groups$label[[i]])),
      shiny::tags$td(class = "launcher-fit", sprintf("%d user%s", count, if (count == 1) "" else "s")),
      shiny::tags$td(shiny::div(
        class = "launcher-icon-buttons",
        icon_button("pen-to-square", "Change profile", "group-profile", group, input),
        icon_button(
          "trash-can", tip, "group-delete", group, input, class = "launcher-icon-delete",
          disabled = identical(group, no_group) || count > 0, confirm = "Delete?"
        )
      ))
    )
  })
  remote_table(c(Group = FALSE, Profile = FALSE, Users = TRUE, Operation = TRUE), rows)
}

# The sessions of remote users, each with Stop while it runs or starts
remote_jobs_ui <- function(jobs, input) {
  if (!nrow(jobs)) {
    return(shiny::p(class = "text-muted my-1", "No sessions of remote users."))
  }
  rows <- lapply(seq_len(nrow(jobs)), function(i) {
    id <- jobs$id[[i]]
    status <- jobs$status[[i]]
    busy <- status %in% c("running", "starting")
    shiny::tags$tr(
      shiny::tags$td(class = "launcher-job-id", apps_job_cell(jobs$job[[i]])),
      shiny::tags$td(ravemanager:::job_types[["rave_session"]]),
      shiny::tags$td(class = "launcher-session-id", id),
      shiny::tags$td(jobs$job_user[[i]]),
      shiny::tags$td(class = "launcher-fit launcher-session-address", session_address(jobs$host[[i]], jobs$port[[i]])),
      shiny::tags$td(class = "launcher-fit", apps_status_badge(status)),
      shiny::tags$td(class = "launcher-fit", shiny::div(
        class = "launcher-icon-buttons",
        icon_button(
          "stop", if (busy) "Stop" else "Stop (it is not running)", "job-stop", id, input,
          class = "launcher-icon-stop", disabled = !busy
        )
      ))
    )
  })
  remote_table(
    c(`Job ID` = FALSE, Type = FALSE, `Meta Data` = FALSE, User = FALSE, Address = TRUE, Status = TRUE,
      Operation = TRUE),
    rows
  )
}

# The users this account added on other RAVE servers, with the state their
# last Check gave (`checks`, named by "<ip>|<group>:<name>")
remote_connections_ui <- function(connections, checks, input) {
  if (!nrow(connections)) {
    return(shiny::p(
      class = "text-muted my-1",
      "No users on other RAVE servers yet. Add one below with the key the server's user gave you."
    ))
  }
  rows <- lapply(seq_len(nrow(connections)), function(i) {
    row <- as.list(connections[i, , drop = FALSE])
    user <- paste0(row$Group, ":", row$Name)
    id <- paste0(row$Address, "|", user)
    state <- if (id %in% names(checks)) checks[[id]] else ""
    state_cell <- if (!nzchar(state)) {
      shiny::span(class = "text-muted", title = "Not checked yet", "-")
    } else if (identical(state, "ok")) {
      shiny::span(class = "text-success", "ok")
    } else {
      shiny::span(class = "text-warning small", state)
    }
    shiny::tags$tr(
      shiny::tags$td(class = "launcher-fit", remote_connection_where(row)),
      shiny::tags$td(user),
      shiny::tags$td(row$Profile),
      shiny::tags$td(row$ServerName),
      shiny::tags$td(class = "launcher-fit", substr(row$Connected, 1L, 10L)),
      shiny::tags$td(state_cell),
      shiny::tags$td(class = "launcher-fit", shiny::div(
        class = "launcher-icon-buttons",
        icon_button("rotate", "Check", "connection-check", id, input),
        icon_button("trash-can", "Delete", "connection-delete", id, input, class = "launcher-icon-delete")
      ))
    )
  })
  remote_table(
    c(Server = TRUE, User = FALSE, Profile = FALSE, `Server name` = FALSE, Connected = TRUE, State = FALSE,
      Operation = TRUE),
    rows
  )
}

# A text to copy in a dialog: its label, the text, and Copy (the action
# "copy" with id `key`, sent to `input`)
remote_copy_row <- function(label, text, key, input) {
  shiny::div(
    class = "mb-2",
    shiny::div(class = "small text-muted mb-1", label),
    shiny::div(
      class = "d-flex align-items-start gap-2",
      shiny::tags$code(class = "launcher-command flex-grow-1", text),
      page_button("Copy", "copy", key, input)
    )
  )
}

# The dialog with the key of `user` and the line to run on their computer,
# each with Copy, after Add user (`added`) or Key
remote_key_dialog <- function(user, key, line, fingerprint, input, added = FALSE) {
  shiny::modalDialog(
    title = if (added) sprintf("Added %s", user) else sprintf("The key of %s", user),
    easyClose = TRUE,
    shiny::p(sprintf(
      "Give %s the key, or the command below to run on their computer. It works once, for their first connection.",
      user
    )),
    remote_copy_row("Key", key, "key", input),
    remote_copy_row("On their computer, run", line, "line", input),
    if (length(fingerprint) == 1 && !is.na(fingerprint) && nzchar(fingerprint)) {
      shiny::p(class = "small text-muted mb-0", sprintf(
        "Fingerprint: %s. Their computer shows it too, when they add the user.", fingerprint
      ))
    },
    footer = shiny::modalButton("Close")
  )
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  ns <- session$ns
  action_input <- ns("action")
  show <- function(notice) {
    if (!is.null(notice)) {
      launcher_toast(notice, session)
    }
    invisible()
  }
  # What the page shows, each set only when it changed: drawing a table again
  # would drop a click launcher.js waits on (Delete? needs a second one)
  server_view <- shiny::reactiveVal(NULL)
  users <- shiny::reactiveVal(NULL)
  groups <- shiny::reactiveVal(NULL)
  profiles <- shiny::reactiveVal(NULL)
  jobs <- shiny::reactiveVal(NULL)
  connections <- shiny::reactiveVal(NULL)
  # The state each user saved here had at its last Check
  checks <- shiny::reactiveVal(character())
  set <- function(value, x) {
    if (!identical(x, shiny::isolate(value()))) {
      value(x)
    }
  }
  # The key and line the last dialog showed, for Copy; what a dialog asks
  # about (the user to delete, the group whose profile changes, the user
  # saved here to delete)
  shown <- new.env(parent = emptyenv())
  pending <- new.env(parent = emptyenv())

  # At each round of the launcher's poll: the server's state when it changed
  # (and this Mac's addresses every 30 s), the tables when their files
  # changed, and the remote users' sessions as often as Apps lists them
  launcher_poll(ctx, session, local({
    seen <- list()
    changed <- function(name, key) {
      if (identical(seen[[name]], key)) {
        return(FALSE)
      }
      seen[[name]] <<- key
      TRUE
    }
    function() {
      if (changed("server", list(ctx$remote$serial, floor(as.numeric(Sys.time()) / 30), ctx$paths$settings))) {
        set(server_view, remote_server_view(ctx))
      }
      tables <- ravemanager:::remote_table_path(ctx$paths, c("users", "groups"))
      if (changed("tables", list(remote_files_key(tables), launcher_profiles_key(ctx)))) {
        choices <- launcher_profile_choices(ctx)
        listed <- ravemanager:::remote_users_read(ctx$paths)
        set(profiles, list(choices = choices, default = launcher_default_profile(ctx)))
        set(users, listed)
        set(groups, remote_page_groups(ctx, choices, listed))
      }
      if (changed("connections", remote_files_key(ravemanager:::remote_table_path(ctx$paths, "connections")))) {
        set(connections, ravemanager:::remote_connections_read(ctx$paths))
      }
      if (changed("jobs", list(apps_poll_key(ctx), remote_files_key(ctx$paths$jobs)))) {
        set(jobs, remote_page_jobs(ctx))
      }
    }
  }), key = "remote")

  # The commands the page runs; what they gave shows at the next round of the
  # launcher's poll after they end
  commands <- page_commands(ctx, show)
  run_command <- commands$run
  launcher_poll(ctx, session, commands$deliver, key = "remote-results")

  output$switch <- shiny::renderUI({
    view <- server_view()
    shiny::req(!is.null(view))
    remote_switch_ui(identical(view$status, "on"), action_input)
  })
  output$server <- shiny::renderUI({
    view <- server_view()
    shiny::req(!is.null(view))
    remote_server_ui(ns, view, shiny::isolate(input$server_address), shiny::isolate(input$server_port))
  })
  output$users <- shiny::renderUI({
    shiny::req(!is.null(users()))
    remote_users_ui(users(), action_input)
  })
  output$groups <- shiny::renderUI({
    shiny::req(!is.null(groups()))
    remote_groups_ui(groups(), action_input)
  })
  output$jobs <- shiny::renderUI({
    shiny::req(!is.null(jobs()))
    remote_jobs_ui(jobs(), action_input)
  })
  output$connections <- shiny::renderUI({
    shiny::req(!is.null(connections()))
    remote_connections_ui(connections(), checks(), action_input)
  })
  # The menus of Add user (the groups) and Add group (the profiles) keep what
  # is chosen while it is there
  shiny::observeEvent(groups(), {
    names <- groups()$group
    chosen <- input_text(input$user_group)
    shiny::updateSelectInput(
      session, "user_group", choices = names, selected = if (chosen %in% names) chosen else names[[1]]
    )
  })
  shiny::observeEvent(profiles(), {
    listed <- profiles()
    chosen <- input_text(input$group_profile)
    shiny::updateSelectInput(
      session, "group_profile", choices = launcher_profile_options(listed$choices),
      selected = if (chosen %in% listed$choices$path) chosen else listed$default
    )
  })

  # The address and port On, or Add user while the server is off, uses: the
  # fields' values, or what they show until the page has sent them
  chosen_address <- function() {
    fields <- remote_fields(shiny::isolate(server_view()) %||% remote_server_view(ctx))
    address <- input_text(input$server_address)
    port <- input$server_port
    list(
      address = if (nzchar(address)) address else fields$address,
      port = if (is.numeric(port) && length(port) == 1 && !is.na(port)) port else fields$port
    )
  }

  server_on <- function() {
    chosen <- chosen_address()
    if (remote_server_start(ctx, chosen$address, chosen$port)) {
      update_launcher_settings(
        ctx, ServerEnabled = "yes", ServerAddress = ctx$remote$address, ServerPort = as.character(ctx$remote$port)
      )
      return(apps_notice("success", sprintf(
        "The RAVE server listens on %s.", ravemanager:::remote_where(list(ip = ctx$remote$address, port = ctx$remote$port))
      )))
    }
    update_launcher_settings(ctx, ServerEnabled = "no")
    apps_notice("danger", ctx$remote$error)
  }

  server_off <- function() {
    remote_server_stop(ctx)
    update_launcher_settings(ctx, ServerEnabled = "no")
    apps_notice("info", "The RAVE server is off; the sessions it started go on.")
  }

  copy_text <- function(what) {
    text <- switch(what, key = shown$key, line = shown$line)
    if (is.null(text)) {
      return(apps_notice("danger", "There is nothing to copy."))
    }
    ctx$copy(text)
    apps_notice("success", if (identical(what, "key")) "Copied the key." else "Copied the command.")
  }

  show_key_dialog <- function(user, key, line, fingerprint, added) {
    shown$key <- key
    shown$line <- line
    shiny::showModal(remote_key_dialog(user, key, line, fingerprint, action_input, added), session = session)
  }

  # Add user: while the server is off, the address and port chosen are saved
  # first, because the user is bound to them
  add_user <- function() {
    name <- input_text(input$user_name)
    if (!nzchar(name)) {
      return(apps_notice("warning", "Type a name for the user first."))
    }
    if (!identical(ctx$remote$status, "on")) {
      chosen <- chosen_address()
      problem <- remote_server_problem(ctx, chosen$address, chosen$port)
      if (!is.null(problem)) {
        return(apps_notice("danger", paste(problem, "The user is bound to the server's address and port: choose them first.")))
      }
      update_launcher_settings(ctx, ServerAddress = chosen$address, ServerPort = as.character(as.integer(chosen$port)))
    }
    run_command(
      c("host", "user", "add", remote_group_option(input_text(input$user_group)), name),
      done = function(result) {
        key <- result$Key %||% ""
        if (identical(result$Status, "ok") && nzchar(key)) {
          show_key_dialog(result$User %||% name, key, result$Line %||% "", result$Fingerprint %||% "", TRUE)
        } else {
          show(command_result_notice(result))
        }
      }
    )
    NULL
  }

  user_row <- function(user) {
    listed <- users()
    hit <- if (is.data.frame(listed)) which(listed$User == user) else integer()
    if (length(hit)) as.list(listed[hit[[1]], , drop = FALSE])
  }

  show_key <- function(user) {
    row <- user_row(user)
    if (is.null(row)) {
      return(apps_notice("danger", sprintf("There is no user %s.", user)))
    }
    if (nzchar(row$ClientKey)) {
      return(apps_notice("info", sprintf("%s has connected: their key is used, and works for no other computer.", user)))
    }
    key <- ravemanager:::remote_user_key_text(user, ctx$paths)
    if (is.null(key)) {
      return(apps_notice("danger", sprintf(
        "The key of %s is not kept here any more: delete the user and add them again.", user
      )))
    }
    port <- launcher_settings(ctx)[["ServerPort"]]
    show_key_dialog(user, key, ravemanager:::remote_user_line(row$Address, port, user, key), row$Fingerprint, FALSE)
    NULL
  }

  ask_delete_user <- function(user) {
    if (is.null(user_row(user))) {
      return(apps_notice("danger", sprintf("There is no user %s.", user)))
    }
    listed <- jobs()
    running <- if (is.data.frame(listed)) {
      sum(listed$job_user == user & listed$status %in% c("running", "starting"))
    } else 0L
    pending$user <- user
    shiny::showModal(shiny::modalDialog(
      title = sprintf("Delete %s?", user),
      easyClose = TRUE,
      shiny::p("Their key stops working at once, and they can no longer reach this RAVE server."),
      if (running > 0) {
        shiny::p(sprintf(
          "Their %d running %s on this Mac %s now.", running, if (running == 1) "session" else "sessions",
          if (running == 1) "stops" else "stop"
        ))
      },
      shiny::p("Their sessions stay on this Mac, as yours: start or delete them on the Apps page."),
      footer = shiny::tagList(
        shiny::modalButton("Cancel"),
        shiny::actionButton(ns("user_delete_confirm"), "Delete", class = "btn-danger")
      )
    ), session = session)
    NULL
  }

  add_group <- function() {
    name <- input_text(input$group_name)
    if (!nzchar(name)) {
      return(apps_notice("warning", "Type a name for the group first."))
    }
    profile <- input_text(input$group_profile)
    if (!nzchar(profile)) {
      return(apps_notice("warning", "Choose the profile its sessions start with first."))
    }
    run_command(c("host", "group", "add", name), profile = profile)
    NULL
  }

  ask_group_profile <- function(group) {
    listed <- groups()
    hit <- if (is.data.frame(listed)) which(listed$group == group) else integer()
    if (!length(hit)) {
      return(apps_notice("danger", sprintf("There is no group %s.", group)))
    }
    choices <- profiles()$choices
    pending$group <- group
    shiny::showModal(shiny::modalDialog(
      title = sprintf("Profile of %s", group),
      easyClose = TRUE,
      shiny::selectInput(
        ns("group_new_profile"), "Profile", choices = launcher_profile_options(choices),
        selected = listed$profile[[hit[[1]]]], selectize = FALSE, width = "100%"
      ),
      shiny::p(
        class = "small text-muted launcher-field-help mb-0",
        "The sessions its users make from now on start with it; those made before keep theirs."
      ),
      footer = shiny::tagList(
        shiny::modalButton("Cancel"),
        shiny::actionButton(ns("group_profile_confirm"), "Change", class = "btn-primary")
      )
    ), session = session)
    NULL
  }

  delete_group <- function(group) {
    run_command(c("host", "group", "delete", group))
    NULL
  }

  connection_row <- function(id) {
    listed <- connections()
    if (!is.data.frame(listed)) {
      return(NULL)
    }
    hit <- which(paste0(listed$Address, "|", listed$Group, ":", listed$Name) == id)
    if (length(hit)) as.list(listed[hit[[1]], , drop = FALSE])
  }

  add_connection <- function() {
    ip <- input_text(input$client_address)
    if (!nzchar(ip)) {
      return(apps_notice("warning", "Type the address of the RAVE server first."))
    }
    port <- input$client_port
    addr <- if (is.numeric(port) && length(port) == 1 && !is.na(port)) {
      sprintf(if (grepl(":", ip, fixed = TRUE)) "[%s]:%s" else "%s:%s", ip, format(port, scientific = FALSE, trim = TRUE))
    } else {
      ip
    }
    parsed <- tryCatch(ravemanager:::remote_parse_addr(addr), error = function(e) e)
    if (inherits(parsed, "error")) {
      return(apps_notice("danger", conditionMessage(parsed)))
    }
    name <- input_text(input$client_name)
    if (!nzchar(name)) {
      return(apps_notice("warning", "Type the name of the user first."))
    }
    key <- input_text(input$client_key)
    if (!nzchar(key)) {
      return(apps_notice("warning", "Paste the key from the RAVE server first."))
    }
    run_command(
      c("remote", paste0("--addr=", addr), "user", "add", remote_group_option(input_text(input$client_group)),
        paste0("--key=", key), name),
      done = function(result) {
        show(command_result_notice(result))
        # The key works once
        if (identical(result$Status, "ok")) {
          shiny::updateTextInput(session, "client_key", value = "")
        }
      }
    )
    NULL
  }

  check_connection <- function(id) {
    row <- connection_row(id)
    if (is.null(row)) {
      return(apps_notice("danger", "That user is not saved here any more."))
    }
    user <- paste0(row$Group, ":", row$Name)
    where <- remote_connection_where(row)
    run_command(
      c("remote", paste0("--addr=", where), "user", "list", remote_group_option(row$Group), paste0("--user=", row$Name)),
      done = function(result) {
        state <- result$State %||% ""
        if (!identical(result$Status, "ok") || !nzchar(state)) {
          show(command_result_notice(result))
          return()
        }
        known <- shiny::isolate(checks())
        known[[id]] <- state
        checks(known)
        show(if (identical(state, "ok")) {
          apps_notice("success", sprintf("%s at %s answers.", user, where))
        } else {
          apps_notice("warning", sprintf("%s at %s: %s", user, where, state))
        })
      }
    )
    NULL
  }

  ask_delete_connection <- function(id) {
    row <- connection_row(id)
    if (is.null(row)) {
      return(apps_notice("danger", "That user is not saved here any more."))
    }
    user <- paste0(row$Group, ":", row$Name)
    where <- remote_connection_where(row)
    pending$connection <- row
    shiny::showModal(shiny::modalDialog(
      title = sprintf("Delete %s at %s?", user, where),
      easyClose = TRUE,
      shiny::p(sprintf(
        "The RAVE server at %s removes %s and stops their running sessions there; then this Mac forgets the user.",
        where, user
      )),
      shiny::checkboxInput(ns("connection_local"), "Forget the user here even if the server cannot be reached"),
      shiny::p(
        class = "small text-muted launcher-field-help mb-0",
        "Then ask the server's user to delete the user there."
      ),
      footer = shiny::tagList(
        shiny::modalButton("Cancel"),
        shiny::actionButton(ns("connection_delete_confirm"), "Delete", class = "btn-danger")
      )
    ), session = session)
    NULL
  }

  shiny::observeEvent(input$action, {
    action <- input$action
    id <- if (is.character(action$id) && length(action$id) == 1 && !is.na(action$id)) action$id else ""
    show(apps_try(switch(
      if (is.character(action$action) && length(action$action) == 1) action$action else "",
      "server-on" = server_on(),
      "server-off" = server_off(),
      "copy" = copy_text(id),
      "user-key" = show_key(id),
      "user-delete" = ask_delete_user(id),
      "group-profile" = ask_group_profile(id),
      "group-delete" = delete_group(id),
      "job-stop" = apps_stop_session(ctx, id),
      "connection-check" = check_connection(id),
      "connection-delete" = ask_delete_connection(id),
      NULL
    )))
  })

  shiny::observeEvent(input$add_user, show(apps_try(add_user())))
  shiny::observeEvent(input$add_group, show(apps_try(add_group())))
  shiny::observeEvent(input$add_connection, show(apps_try(add_connection())))

  shiny::observeEvent(input$user_delete_confirm, {
    user <- pending$user
    pending$user <- NULL
    shiny::removeModal()
    if (!is.null(user)) {
      split <- ravemanager:::remote_split_user(user)
      run_command(
        c("host", "user", "delete", remote_group_option(split$group), split$name),
        profile = launcher_default_profile(ctx)
      )
    }
  })

  shiny::observeEvent(input$group_profile_confirm, {
    group <- pending$group
    pending$group <- NULL
    shiny::removeModal()
    profile <- input_text(input$group_new_profile)
    if (!is.null(group) && nzchar(profile)) {
      run_command(c("host", "group", "set", group), profile = profile)
    }
  })

  shiny::observeEvent(input$stop_all, {
    listed <- jobs()
    running <- if (is.data.frame(listed)) sum(listed$status %in% c("running", "starting")) else 0L
    shiny::showModal(shiny::modalDialog(
      title = "Stop all sessions of remote users?",
      easyClose = TRUE,
      shiny::p(sprintf(
        "Of their sessions, %s now. They stop, and stay on this Mac: their users can start them again.",
        if (running == 1) "1 runs" else sprintf("%d run", running)
      )),
      footer = shiny::tagList(
        shiny::modalButton("Cancel"),
        shiny::actionButton(ns("stop_all_confirm"), "Stop all", class = "btn-danger")
      )
    ), session = session)
  })

  shiny::observeEvent(input$stop_all_confirm, {
    shiny::removeModal()
    run_command(c("host", "job", "stop", "--all"), profile = launcher_default_profile(ctx))
  })

  shiny::observeEvent(input$connection_delete_confirm, {
    row <- pending$connection
    pending$connection <- NULL
    local <- isTRUE(input$connection_local)
    shiny::removeModal()
    if (!is.null(row)) {
      run_command(c(
        "remote", paste0("--addr=", remote_connection_where(row)), "user", "delete", remote_group_option(row$Group),
        if (local) "--local", row$Name
      ))
    }
  })
}
