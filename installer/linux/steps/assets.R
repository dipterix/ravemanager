# NOTE: OS-specific
# Stage assets of the RAVE .deb build (installer/linux/build.py runs it): the
# step that every installer shares. The shared data are made at their final
# path, /opt/rave/UserPreferences/shared/data, and the snippets' zip in
# /opt/rave/r<x.y>/share.

source(file.path(Sys.getenv("RAVE_BUILD_CHECKOUT"), "installer", "common", "steps", "assets.R"))
