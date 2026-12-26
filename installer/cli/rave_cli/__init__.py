"""The `rave` command of the RAVE installer, in Python's standard library.

On Windows this is what rave.exe runs, through rave-script.py beside it. On macOS the
command is a bash script, installer/macos/payload/bin/rave: both do the same, with the
same words, messages, R code and exit statuses, and installer/tests/cli tests both. A
change of one belongs into the other. installer/macos/README.md ("The `rave` command")
describes the command.

main.py        the options before the command, --log, and which function runs a command
installation.py  the installation: its build, its R, and the code each R starts with
sessions.py    start, launcher, run, session, job log, --version, and R's own commands
packages.py    install and update
content.py     template, snippets, subject, configure python
messages.py    the usage, and how a command fails
system.py      everything that differs between macOS and Windows
"""
