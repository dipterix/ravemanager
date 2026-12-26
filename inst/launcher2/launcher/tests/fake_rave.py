"""A stand-in for the `rave` command, run by the tests' own Python
(RaveCommand.program()): Windows starts no shell script.

Writes its arguments to $FAKE_RAVE_TRACE and answers from $FAKE_RAVE_DIR.
The file of an --input=<file> (`rave comment edit|reply|report`) is copied
to $FAKE_RAVE_DIR/<key>.input, as the caller may delete it afterwards.
"""
import os
import sys

# the words whose second word is part of the answer's name: job-start
GROUPS = ("job", "profile", "session", "package", "template", "subject", "snippets", "module",
          "comment")


def answer_name(words):
    plain = [word for word in words if not word.startswith("--profile=")]
    key = plain[0] if plain else ""
    if key in GROUPS and len(plain) > 1 and plain[1]:
        key = f"{key}-{plain[1]}"
    # `rave package list --python`: package-list-python
    if key == "package-list" and "--python" in words:
        key += "-python"
    return key


def read(path):
    """The bytes of a file, None when there is none."""
    try:
        with open(path, "rb") as handle:
            return handle.read()
    except FileNotFoundError:
        return None


def main(words):
    trace = os.environ.get("FAKE_RAVE_TRACE", "")
    if trace:
        with open(trace, "ab") as out:
            out.write("".join(f"{word}\n" for word in [*words, "#end"]).encode("utf-8"))
    folder = os.environ.get("FAKE_RAVE_DIR", "")
    if not folder:
        return 0
    answer = os.path.join(folder, answer_name(words))
    for word in words:
        if word.startswith("--input="):
            given = read(word.partition("=")[2])
            if given is not None:
                with open(answer + ".input", "wb") as out:
                    out.write(given)
    sys.stderr.buffer.write(read(answer + ".err") or b"")
    sys.stdout.buffer.write(read(answer + ".out") or b"")
    return int(read(answer + ".status") or b"0")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
