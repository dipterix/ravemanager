# The launcher's global.R: shiny sources it once, when the app starts.
# shidashi keeps its state for the app here (its session registry and the
# like). The launcher's own state is the context start_launcher() puts in
# options(rave.launcher.context). shidashi's MCP server is never set up.
shidashi::init_app()
