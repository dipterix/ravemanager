"""A stand-in for Rscript. fake_rscript() in helper-fake-root.R copies this file into a fake
installation, with a file of settings beside it, and says what it does."""

import os
import sys

with open(__file__ + ".settings", encoding="utf-8") as file:
    settings = dict(line.rstrip("\n").split("=", 1) for line in file)
arguments = sys.argv[1:]
text = " ".join(arguments)
sys.stdout.reconfigure(encoding="utf-8", newline="\n")

# On Windows R says which RAVEs run, as pgrep does on macOS: not a call to record
if "list_build_sessions(" in text:
    if os.path.exists(settings["running"]):
        with open(settings["running"], encoding="utf-8") as file:
            for line in file:
                pid, where = line.split()
                if where == "here" or "everyone = TRUE" in text:
                    print(pid)
    sys.exit(0)

name = f"{len(os.listdir(settings['calls'])):03d}"
os.mkdir(os.path.join(settings["calls"], name))
for i, argument in enumerate(arguments):
    with open(os.path.join(settings["calls"], name, str(i)), "wb") as file:
        file.write(os.fsencode(argument))
with open(os.path.join(settings["envs"], name), "wb") as file:
    for variable, value in os.environ.items():
        file.write(os.fsencode(f"{variable}={value}".replace("\n", " ") + "\n"))

if "--vanilla" in arguments:
    print(settings["r_minor"])
    sys.exit(0)
fail = os.environ.get("FAKE_RSCRIPT_FAIL")
if fail and fail in text:
    sys.exit(1)
# On Linux, install and update ask which Ubuntu packages are missing: R prints its
# answer as JSON on its last line. Nothing is missing, unless FAKE_RSCRIPT_SYSREQS
# holds another answer (empty: no answer at all); once the file named in
# FAKE_RSCRIPT_SYSREQS_DONE exists, as after a successful sudo, nothing is.
if "cli_system_requirements" in text:
    nothing = '{"missing": [], "command": "", "by_package": {}, "rust": false, "note": ""}'
    answer = os.environ.get("FAKE_RSCRIPT_SYSREQS", nothing)
    done = os.environ.get("FAKE_RSCRIPT_SYSREQS_DONE")
    if done and os.path.exists(done):
        answer = nothing
    if answer:
        print("Checking the system requirements of the R packages")
        print(answer)
    sys.exit(0)
if "pkg_install_targets" in text:
    print("RAVE_TARGET_LIBRARY=" + os.environ.get("FAKE_RSCRIPT_LIBRARY", settings["library"]))
    print("RAVE_TARGET_PYTHON=" + os.environ.get("FAKE_RSCRIPT_PYTHON", settings["python"]))
    print("RAVE_TARGET_END")
elif settings["output"]:
    print(settings["output"])
