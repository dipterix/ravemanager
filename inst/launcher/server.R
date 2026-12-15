# The launcher's server.R, rave-pipelines' structure without RAVE itself: a
# page with ?module=<id> is that module (modules/<id>/server.R), and the page
# without one is the frame (its top bar, status bar and terminal panel).
# shidashi::load_module() sources the files in R/ for each page.
library(shiny)

server <- function(input, output, session) {
  shidashi::register_session(session = session)

  shiny::bindEvent(
    shiny::observe({
      query_string <- session$clientData$url_search
      if (length(query_string) != 1) {
        query_string <- "/"
      }
      parse_env <- new.env(parent = globalenv())
      resource <- shidashi::load_module(
        request = list(QUERY_STRING = query_string),
        env = parse_env
      )
      if (resource$has_module) {
        if (resource$module$id %in% shidashi::module_info()$id) {
          shiny::moduleServer(resource$module$id, resource$module$server, session = session)
        }
      } else {
        parse_env$launcher_frame_server(input, output, session)
      }
    }),
    session$clientData$url_search,
    ignoreNULL = TRUE
  )
}
