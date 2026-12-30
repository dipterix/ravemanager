"""The `rave` command of the RAVE installers, in Python's standard library.

macOS and Windows run this same front. On Windows <root>/bin/rave.exe runs rave-script.py
beside it. On macOS <build>/bin/rave, a small bash launcher file
(installer/macos/payload/bin/rave), runs <build>/bin/rave-script.py with the Python of
the installer's item "Python for RAVE". installer/macos/README.md ("The `rave` command")
describes the command, and installer/tests/cli tests it. The bash script that macOS ran
before is soft-retired in installer/macos/retired/rave and is not kept in step with this
front.

Code that differs between systems has a comment line above it that says NOTE:
OS-specific; search for that line when adding a system.

main.py        the options before the command, --log, and which function runs a command
installation.py  the installation: its build, its R, and the code each R starts with
sessions.py    start, launcher, run, session, job log, --version, and R's own commands
packages.py    install and update
content.py     template, snippets, subject, configure python
messages.py    the usage, and how a command fails
system.py      everything that differs between macOS and Windows
"""
