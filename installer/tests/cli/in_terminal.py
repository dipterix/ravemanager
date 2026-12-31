"""Runs a command in a terminal of its own (a pseudo-terminal), as if a person ran it in
a terminal window, for run_rave() in helper-fake-root.R; not on Windows.

    in_terminal.py [<answer>...] -- <program> [<argument>...]

Each time the command asks a question that ends in [I/s/c], the next answer is typed,
with Enter; an answer may be empty (only Enter). Once no answer is left, the
terminal's input ends, as with Ctrl+D. Prints what the command printed, with "\\n" at
the end of each line, and ends with the command's exit status.
"""

import os
import pty
import sys

QUESTION = b"[I/s/c]"

split = sys.argv.index("--")
answers = sys.argv[1:split]
words = sys.argv[split + 1:]

pid, terminal = pty.fork()
if pid == 0:
    try:
        os.execv(words[0], words)
    finally:
        os._exit(127)

printed = b""
asked = 0
while True:
    try:
        chunk = os.read(terminal, 4096)
    except OSError:
        # Linux says so when the command has closed the terminal
        break
    if not chunk:
        break
    printed += chunk
    while printed.count(QUESTION) > asked:
        asked += 1
        os.write(terminal, answers.pop(0).encode() + b"\n" if answers else b"\x04")

status = os.waitpid(pid, 0)[1]
sys.stdout.buffer.write(printed.replace(b"\r\n", b"\n"))
sys.stdout.flush()
code = os.waitstatus_to_exitcode(status)
sys.exit(code if code >= 0 else 128 - code)
