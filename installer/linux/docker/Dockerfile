# The test image of RAVE's Linux tests: Ubuntu 24.04 with systemd, CRAN's R, the R
# packages that the tests in installer/tests load, and python-build-standalone 3.11 with
# RAVE's Python packages from PyPI. installer/linux/docker.py builds it (subcommand image)
# and runs the tests in it (subcommand test); see that file's help.
#
# systemd runs as in the planning tests of the Linux plan: as the container's first
# process, in a container that docker.py starts with --privileged, its own control group
# namespace and a tmpfs on /run. polkitd lets an account turn on lingering for itself, as
# on a standard Ubuntu installation. The account tester runs the tests.
FROM ubuntu:24.04

ENV container=docker \
    DEBIAN_FRONTEND=noninteractive \
    TZ=Etc/UTC \
    LANG=C.UTF-8

# systemd, the message bus of each account (dbus-user-session), polkitd, and the programs
# that the tests and RAVE's code call (ps, pgrep, lsof, zip, git and others). Ubuntu's
# pandoc lets rmarkdown write HTML, as the test of `rave comment report` does.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus dbus-user-session libpam-systemd polkitd \
      ca-certificates curl gpg tzdata procps lsof zip unzip git file xz-utils python3 pandoc \
 && rm -rf /var/lib/apt/lists/* \
 && systemctl mask systemd-binfmt.service proc-sys-fs-binfmt_misc.automount \
 && useradd -m -s /bin/bash tester

# CRAN's R, from CRAN's repository in the form of installer/linux/INSTALL.md (its key in
# /etc/apt/keyrings and a cran.sources file), with the Depends of the RAVE .deb and its
# Recommends except nodejs and iproute2. Without /usr/bin/node, the test of rave --version
# here checks only the case without Node.js; the install test checks Ubuntu's Node.js.
# The build stops when the key's fingerprint is not CRAN's.
ARG CRAN_FINGERPRINT=E298A3A825C0D65DFD57CBB651716619E084DAB9
RUN set -eu; \
    install -d -m 755 /etc/apt/keyrings; \
    curl -fsSL --retry 3 https://cloud.r-project.org/bin/linux/ubuntu/marutter_pubkey.asc \
      -o /etc/apt/keyrings/cran.asc; \
    found=$(gpg --show-keys --with-colons /etc/apt/keyrings/cran.asc 2>/dev/null \
      | awk -F: '/^fpr/ {print $10; exit}'); \
    if [ "$found" != "$CRAN_FINGERPRINT" ]; then \
      echo "CRAN's key has the fingerprint '$found', not $CRAN_FINGERPRINT." >&2; exit 1; \
    fi; \
    codename=$(. /etc/os-release && echo "$VERSION_CODENAME"); \
    printf '%s\n' "Types: deb" "URIs: https://cloud.r-project.org/bin/linux/ubuntu" \
      "Suites: ${codename}-cran40/" "Signed-By: /etc/apt/keyrings/cran.asc" \
      > /etc/apt/sources.list.d/cran.sources; \
    apt-get update; \
    apt-get install -y r-base-core acl libfftw3-double3 libglpk40 libuv1t64 libxml2 libzmq5 \
      r-base-dev libfftw3-dev pkg-config xdg-utils; \
    rm -rf /var/lib/apt/lists/*; \
    R --version | head -n 1

# python-build-standalone 3.11 from its GitHub release, checked against the release's
# SHA256SUMS, in /opt/rave-test-python, with RAVE's Python packages from PyPI: those of
# configure_python() and launcher 2's (the Python stage of the Linux build). antspyx has
# no Linux arm64 package on PyPI, so arm64 goes without it. RAVE_TEST_PYTHON names this
# Python for the tests.
ARG PYTHON_RELEASE=20261215
ARG PYTHON_VERSION=3.11.18
RUN set -eu; \
    case "$(uname -m)" in \
      aarch64) arch=aarch64; ants="" ;; \
      x86_64) arch=x86_64; ants=antspyx ;; \
      *) echo "python-build-standalone has no build for $(uname -m) here." >&2; exit 1 ;; \
    esac; \
    file="cpython-${PYTHON_VERSION}+${PYTHON_RELEASE}-${arch}-unknown-linux-gnu-install_only.tar.gz"; \
    base="https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON_RELEASE}"; \
    mkdir /tmp/python-download; \
    cd /tmp/python-download; \
    curl -fsSL --retry 3 -o SHA256SUMS "$base/SHA256SUMS"; \
    curl -fsSL --retry 3 -o "$file" "$base/$file"; \
    awk -v name="$file" '$2 == name' SHA256SUMS > checksum; \
    sha256sum -c checksum; \
    tar -xzf "$file"; \
    mv python /opt/rave-test-python; \
    cd /; \
    rm -rf /tmp/python-download; \
    rm -f /opt/rave-test-python/lib/python3.11/EXTERNALLY-MANAGED; \
    if [ ! -e /opt/rave-test-python/bin/python ]; then ln -s python3.11 /opt/rave-test-python/bin/python; fi; \
    /opt/rave-test-python/bin/python -m pip install --no-cache-dir --root-user-action=ignore \
      "numpy<2.4" "scipy<1.16" h5py mat73 pandas cython cmake dcm2niix notebook jupyterlab \
      matplotlib mne pynwb nibabel $ants django waitress whitenoise psutil; \
    /opt/rave-test-python/bin/python -m pip check

# The R packages of the tests (packages.R says which and from where), without pak's
# cache of what it downloaded
COPY packages.R /tmp/packages.R
RUN Rscript /tmp/packages.R && rm -rf /tmp/packages.R /root/.cache/R

STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
