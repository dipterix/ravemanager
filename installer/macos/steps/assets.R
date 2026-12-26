# Stage assets of the RAVE installer build (installer/macos/build.sh runs it):
# the step that both installers share.

source(file.path(Sys.getenv("RAVE_BUILD_CHECKOUT"), "installer", "common", "steps", "assets.R"))
