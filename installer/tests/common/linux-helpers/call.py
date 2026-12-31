"""Runs a function of installer/linux/helpers.py as a step of the Linux build runs it, for
test-linux-helpers.R, and prints what the function gives, one value on each line. A
function that ends the step (helpers.fail()) ends this program the same way: with its
message on standard error and exit status 1. Python's standard library only; the tests
run it as:

    python3 -I -B call.py <installer/linux> <function> [<argument>...]

with these functions and arguments:

    r_minor_of <Debian version of R>    prints R's minor version, such as 4.6
    openpgp_fingerprint <key file>      prints the fingerprint of the key in the file
    apt_candidate <package>             prints the version that apt would install, then
                                        each repository that offers this version
    cran_r_candidate                    prints the version of r-base-core that apt would
                                        install, which must come from CRAN
    download <file> <path> <SHA-256> [<length>]
                                        downloads <file> into <path>, where it must have
                                        that SHA-256; prints the SHA-256. The server
                                        announces <length> bytes (Content-Length),
                                        the size of <file> when not given
    fetch <address> [<HTTP status>]     fetches <address>; prints what the server sent
                                        and how many times fetch() asked. With a status,
                                        the server answers every request with that
                                        error status

download() gets <file> as if https://host/<name of file> had sent it: helpers.fetch()
is replaced by a stand-in that gives the bytes of <file>, as
installer/tests/windows/test_steps.py replaces fetch() of the Windows build. fetch()
runs with a stand-in for urllib's opener (urllib.request.OpenerDirector.open), which
sends the words "the file", and with a stand-in for time.sleep(), so that fetch() does
not wait before it asks again; test_steps.py tests fetch() of the Windows build the same
way. Nothing is downloaded.
"""

import io
import sys
import urllib.error
import urllib.parse
from pathlib import Path
from unittest import mock


def main(installer, name, *arguments):
    sys.path.insert(0, installer)
    import helpers

    if name == "download":
        file, path, pinned, *length = arguments
        data = Path(file).read_bytes()
        answer = io.BytesIO(data)
        answer.headers = {"Content-Length": length[0] if length else str(len(data))}
        url = "https://host/" + urllib.parse.quote(Path(file).name)
        with mock.patch.object(helpers, "fetch", return_value=answer):
            print(helpers.download(url, path, pinned))
    elif name == "fetch":
        url, *status = arguments
        if status:
            server = {"side_effect": urllib.error.HTTPError(url, int(status[0]), "stand-in", {}, None)}
        else:
            server = {"return_value": io.BytesIO(b"the file")}
        with mock.patch("urllib.request.OpenerDirector.open", **server) as opened, mock.patch("time.sleep"):
            try:
                print(helpers.fetch(url).read().decode("ascii"))
            finally:
                # Also when fetch() ends the step
                print("asked", opened.call_count)
    elif name == "openpgp_fingerprint":
        # As add_cran_repository() reads the key that it downloaded
        print(helpers.openpgp_fingerprint(Path(arguments[0]).read_bytes().decode("ascii", errors="replace")))
    elif name == "apt_candidate":
        version, sources = helpers.apt_candidate(*arguments)
        print(version, *sources, sep="\n")
    else:
        print(getattr(helpers, name)(*arguments))


main(*sys.argv[1:])
