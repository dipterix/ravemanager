# NOTE: OS-specific
# Stage library of the RAVE .deb build (installer/linux/build.py runs it): the
# step that every installer shares, with its Linux branches in
# installer/common/R/helpers.R. The library is made at its final path,
# /opt/rave/r<x.y>/library.

source(file.path(Sys.getenv("RAVE_BUILD_CHECKOUT"), "installer", "common", "steps", "library.R"))
