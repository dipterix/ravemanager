# About: two cards. About RAVE has the cover of the RAVE paper, RAVE's
# website, how to cite RAVE (its two papers) and the RAVE modules installed,
# each of which opens a dialog with its details and citations. Build has the
# build (its id, R version and date), when it was last changed, by whom and
# how (the build record, BUILD and UPDATED), the logs folder with Open, and
# how to uninstall RAVE. Without a build only the logs and the uninstall note
# are in Build.

# The two papers to cite RAVE, as bibentry objects: RAVE's first, then YAEL.
# Same fields as the CITATION files of RAVE's modules.
about_citations <- function() {
  c(
    utils::bibentry(
      bibtype = "Article",
      title = "{RAVE}: Comprehensive open-source software for reproducible analysis and visualization of intracranial EEG data",
      author = c(utils::as.person("John F. Magnotti"), utils::as.person("Zhengjia Wang"),
                 utils::as.person("Michael S. Beauchamp")),
      journal = "NeuroImage", year = "2020", volume = "223", pages = "117341",
      doi = "10.1016/j.neuroimage.2020.117341"
    ),
    utils::bibentry(
      bibtype = "Article",
      title = "{YAEL}: Your advanced electrode localizer",
      author = c(utils::as.person("Zhengjia Wang"), utils::as.person("John F. Magnotti"),
                 utils::as.person("Xiang Zhang"), utils::as.person("Michael S. Beauchamp")),
      journal = "eNeuro", year = "2023", volume = "10", number = "10",
      doi = "10.1523/ENEURO.0328-23.2023"
    )
  )
}

# The visible RAVE modules in `dir` (where ravepipeline installs them:
# modules.yaml and modules/<id>/), in the order of RAVE's sidebar, as a
# data.frame of `id`, `label` and `path`; no rows when there are none. A
# module is listed when its folder exists and it is not hidden; the order is
# its group's order (without a group, its own), its own order, then its label
# (a missing order is last). When modules.yaml is missing or cannot be read,
# every folder, by id.
about_modules <- function(dir) {
  empty <- data.frame(id = character(), label = character(), path = character(), stringsAsFactors = FALSE)
  folders <- file.path(dir, "modules")
  ids <- list.files(folders)
  ids <- sort(ids[dir.exists(file.path(folders, ids))], method = "radix")
  if (!length(ids)) {
    return(empty)
  }
  config_file <- file.path(dir, "modules.yaml")
  config <- if (file.exists(config_file)) tryCatch(yaml::read_yaml(config_file), error = function(e) NULL)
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

# The dialog "Module Information" for the module in the folder `path`, as
# RAVE's dashboard shows it (ravedash::module_server_common): its id and
# version, title, description, license, website, bug reports, authors and
# citations, read by `package`'s get_module_description() (ravepipeline).
# When `package` cannot be loaded or the description cannot be read, the
# dialog says so.
about_module_dialog <- function(path, package) {
  dialog <- function(...) {
    shiny::modalDialog(
      title = "Module Information", size = "l", easyClose = TRUE,
      footer = shiny::modalButton("Close"), ...
    )
  }
  if (!requireNamespace(package, quietly = TRUE)) {
    return(dialog(shiny::p("Module information needs the R package ravepipeline, which is not available in this R.")))
  }
  desc <- tryCatch(
    getExportedValue(package, "get_module_description")(path),
    error = function(e) e
  )
  if (inherits(desc, "error")) {
    return(dialog(shiny::p(
      "This module's description could not be read: ", conditionMessage(desc)
    )))
  }
  urls <- function(name, text) {
    value <- trimws(unlist(strsplit(paste(desc[[name]], collapse = " "), "(^|[, \n\t]{1,})http")))
    value <- value[nzchar(value)]
    if (!length(value)) {
      return(NULL)
    }
    shiny::tagList(
      shiny::tags$dt(text),
      shiny::tags$dd(shiny::tags$ul(lapply(sprintf("http%s", value), function(url) {
        shiny::tags$li(shiny::tags$a(href = url, target = "_blank", rel = "noopener", url))
      })))
    )
  }
  authors <- desc[["Author"]]
  authors <- if (inherits(authors, "person")) {
    vapply(seq_along(authors), function(i) format(authors[i]), "")
  } else {
    as.character(authors)
  }
  citations <- desc[["Citations"]]
  dialog(shiny::tags$dl(
    shiny::tags$dt("Module ID"),
    shiny::tags$dd(
      desc[["Package"]],
      if (length(desc[["Version"]])) sprintf(" (version %s)", desc[["Version"]])
    ),
    shiny::tags$dt("Title"), shiny::tags$dd(desc[["Title"]]),
    shiny::tags$dt("Description"), shiny::tags$dd(desc[["Description"]]),
    shiny::tags$dt("License"), shiny::tags$dd(desc[["License"]]),
    urls("URL", "Website"),
    urls("BugReports", "Bug reports"),
    if (length(authors)) {
      shiny::tagList(
        shiny::tags$dt("Authors"),
        shiny::tags$dd(shiny::tags$ul(lapply(authors, shiny::tags$li)))
      )
    },
    if (length(citations)) {
      shiny::tagList(
        shiny::tags$dt("Citations"),
        shiny::tags$dd(shiny::tags$ol(lapply(citations, function(citation) {
          header <- attr(.subset2(citation, 1), "header")
          shiny::tags$li(
            if (length(header)) shiny::tags$small(header),
            shiny::HTML(gsub("<a ", "<a target=\"_blank\" rel=\"noopener\" ",
                             format(citation, style = "html"), ignore.case = TRUE))
          )
        })))
      )
    }
  ))
}

about_ui <- function(ns, ctx) {
  record <- ctx$record
  known <- launcher_build_known(ctx$build)
  updated <- launcher_updated_text(record)
  item <- function(name, ...) {
    shiny::tagList(shiny::tags$dt(class = "col-sm-3", name), shiny::tags$dd(class = "col-sm-9", ...))
  }
  uninstall <- if (known) {
    command_text(c("sudo", file.path(ctx$build, "uninstall.sh")))
  } else {
    "sudo /Applications/rave/r<x.y>/uninstall.sh"
  }
  modules <- about_modules(ctx$modules_dir)
  papers <- shiny::tags$ol(lapply(about_citations(), function(paper) {
    shiny::tags$li(shiny::HTML(gsub("<a ", "<a target=\"_blank\" rel=\"noopener\" ",
                                    format(paper, style = "html"), ignore.case = TRUE)))
  }))
  about_card <- shidashi::card(
    "About RAVE - Reproducible Analysis and Visualization of iEEG",
    class = "ravedash-input-card",
    shiny::div(
      class = "row",
      shiny::div(
        class = "col-md-12",
        shiny::div(
          class = "float-sm-end p-3",
          style="width: 10rem;",
          # The launcher's own copy (www/launcher): the page loads nothing
          # from the network
          shiny::tags$img(
            src = "launcher/rave-neuroimage.webp",
            alt = "Cover of NeuroImage with the RAVE paper", class = "img-fluid"
          )
        ),
        shiny::tags$h5("Tutorials, documentations, and more"),
        shiny::p(
          "Website: ", 
          shiny::tags$a(href = "https://rave.wiki", target = "_blank", rel = "noopener", "https://rave.wiki"),
          
          " | Email: ", 
          shiny::tags$a(href = "mailto:help@rave.wiki", target = "_blank", rel = "noopener", "help@rave.wiki"),
          
          " | Help ticket: ",
          shiny::tags$a(href = "https://github.com/orgs/rave-ieeg/discussions", target = "_blank", rel = "noopener", "Discussion forum")
        ),
        shiny::tags$h5("How to cite RAVE"),
        papers
      ),
      shiny::div(
        class = "col-md-12",
        shiny::tags$h5("Module citations"),
        if (nrow(modules)) {
          shiny::div(
            class = "d-flex flex-wrap gap-2",
            lapply(seq_len(nrow(modules)), function(i) {
              page_button(modules$label[[i]], "module", modules$id[[i]], ns("action"), class = "btn-outline-secondary")
            })
          )
        } else {
          shiny::p(class = "text-muted", "No RAVE modules are installed.")
        }
      )
    )
  )
  build_card <- shidashi::card(
    "Build information",
    class = "ravedash-input-card",
    shiny::div(
      class = "row",
      shiny::div(
        class = "col-md-6",
        if (known) {
          shiny::tags$dl(
            class = "row mb-3",
            item("Build version", record[["BuildId"]]),
            if (nzchar(record[["RVersion"]])) item("R", record[["RVersion"]]),
            if (nzchar(record[["Date"]])) item("Made on", record[["Date"]]),
            if (nzchar(updated)) {
              item(
                "Changed", updated,
                if (nzchar(record[["Change"]])) shiny::tagList(": ", shiny::tags$code(record[["Change"]]))
              )
            },
            item("Folder", shiny::tags$code(ctx$build))
          )
        } else {
          shiny::p(class = "text-muted", rave_not_found_text, " This launcher runs without a RAVE build.")
        }
      ),
      shiny::div(
        class = "col-md-6",
        shiny::tags$dl(
          class = "row mb-3",
          item(
            shiny::tagList(
              "Logs (",
              shiny::actionLink(ns("open_logs"), "Open"),
              ")"
            ), 
            shiny::tags$code(ctx$paths$logs)
          ),
          item("Uninstall", shiny::div(
            shiny::p(
              "To remove RAVE, an administrator runs this in Terminal:"
            ),
            shiny::tags$pre(class = "launcher-command", uninstall),
            shiny::p(
              class = "small text-muted",
              "It lists what it removes and asks first; --dry-run only lists. It keeps R, the subject data ",
              "and the profiles. The installer's README says more, under \"Install, replace and uninstall\", ",
              "\"Uninstall\"."
            )
          ))
        )
      )
    )
  )
  shiny::div(
    class = "row",
    shiny::div(class = "col-12", about_card),
    shiny::div(class = "col-12", build_card)
  )
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  # The last notice, which shows as a toast
  notice <- shiny::reactiveVal(NULL)

  output$about <- shiny::renderUI(about_ui(session$ns, ctx))

  # A click on a module (launcher.js sends list(action, id, nonce)): its
  # dialog; an id that is not in the list (a page left open across an update)
  # opens nothing, and an error never ends the page's session
  shiny::observeEvent(input$action, {
    click <- input$action
    if (!identical(click$action, "module")) {
      return()
    }
    tryCatch({
      modules <- about_modules(ctx$modules_dir)
      at <- match(click$id, modules$id)
      if (!is.na(at)) {
        shiny::showModal(about_module_dialog(modules$path[[at]], ctx$name_packages[["modules"]]))
      }
    }, error = function(e) {
      launcher_warn(ctx, "could not show a module's information", e, key = "about-module")
    })
  })

  shiny::observeEvent(input$open_logs, {
    result <- apps_try({
      dir.create(ctx$paths$logs, recursive = TRUE, showWarnings = FALSE)
      ctx$open(ctx$paths$logs)
      NULL
    })
    if (!is.null(result)) {
      notice(result)
      launcher_toast(result, session)
    }
  })
}
