"""Stand-ins for the HTTPS tests (pure Python, no Django). The tests that use
them are skipped where the launcher serves no HTTPS (needs_https).

TestCA signs certificate requests with a test CA made by /usr/bin/openssl.
FakeBroker answers /provision and /update-ip at http://127.0.0.1:<port> as
the real broker does, signing with a TestCA; each test can make it refuse,
wait, sign another name or another key, or answer something else.
CaddyStandIn is a shell script in Caddy's place: it records its words and
waits, or fails as a Caddy whose port is taken.
"""
import json
import os
import subprocess
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from launcher.system import https_supported

needs_https = unittest.skipUnless(https_supported(), "the launcher serves no HTTPS on this system")
OPENSSL = "/usr/bin/openssl"
BASE_DOMAIN = "local.dipterix.org"


def openssl(*words):
    done = subprocess.run([OPENSSL, *words], capture_output=True, text=True,
                          stdin=subprocess.DEVNULL, timeout=60)
    if done.returncode != 0:
        raise RuntimeError("openssl %s failed: %s" % (words[0], done.stderr))
    return done.stdout


class TestCA:
    """A certificate authority in its own temporary folder."""

    __test__ = False

    def __init__(self):
        self._dir = tempfile.TemporaryDirectory()
        self.dir = Path(self._dir.name)
        self.key = self.dir / "ca.key"
        self.pem = self.dir / "ca.pem"
        openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(self.key))
        openssl("req", "-new", "-x509", "-key", str(self.key), "-subj", "/CN=Launcher Test CA",
                "-days", "30", "-out", str(self.pem))
        self._lock = threading.Lock()
        self._count = 0

    def sign(self, csr_pem, name, days=90):
        """The certificate (then the CA's, as a chain) for the request in
        `csr_pem`, with the one DNS name `name`."""
        with self._lock:
            self._count += 1
            step = self.dir / str(self._count)
        step.mkdir()
        (step / "request.csr").write_text(csr_pem, encoding="ascii")
        (step / "ext.cnf").write_text("subjectAltName=DNS:%s\n" % name, encoding="ascii")
        openssl("x509", "-req", "-in", str(step / "request.csr"), "-CA", str(self.pem),
                "-CAkey", str(self.key), "-CAserial", str(step / "ca.srl"), "-CAcreateserial",
                "-days", str(days), "-extfile", str(step / "ext.cnf"),
                "-out", str(step / "cert.pem"))
        return (step / "cert.pem").read_text(encoding="ascii") + self.pem.read_text(encoding="ascii")

    def request(self, folder, name):
        """A new key in <folder>/<name>.key and its request for `name`; the
        request's PEM text."""
        key = Path(folder) / (name + ".key")
        csr = Path(folder) / (name + ".csr")
        openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(key))
        openssl("req", "-new", "-key", str(key), "-subj", "/CN=" + name, "-out", str(csr))
        return csr.read_text(encoding="ascii")

    def make_pair(self, folder, name, days=90):
        """key.pem and cert.pem in `folder` for `name`, as a request would
        leave them."""
        folder = Path(folder)
        folder.mkdir(parents=True, exist_ok=True)
        csr = self.request(folder, "pair")
        (folder / "cert.pem").write_text(self.sign(csr, name, days), encoding="ascii")
        os.replace(folder / "pair.key", folder / "key.pem")
        (folder / "pair.csr").unlink()

    def close(self):
        self._dir.cleanup()


class FakeBroker:
    """The broker at self.url while started (start(), stop()).

    requests: the (path, payload) of each POST. reply: (status, object) to
    answer every POST with instead. delay: seconds to wait first. name:
    sign for this name instead of the requester's. other_key: sign a
    request of another key.
    """

    def __init__(self, ca, base_domain=BASE_DOMAIN):
        self.ca = ca
        self.base_domain = base_domain
        self.requests = []
        self.health_requests = 0
        self.reply = None
        self.health_reply = None
        self.delay = 0.0
        self.health_delay = 0.0
        self.name = None
        self.other_key = False
        self.url = ""
        self._server = None
        self._thread = None

    def answer(self, path, payload):
        if self.reply is not None:
            return self.reply
        fqdn = "%s.%s" % (payload.get("install_id"), self.base_domain)
        if path == "/update-ip":
            return 200, {"status": "ok", "fqdn": fqdn, "lan_ip": payload.get("lan_ip")}
        if path != "/provision":
            return 404, {"detail": "Not Found"}
        csr = payload.get("csr_pem", "")
        if self.other_key:
            with tempfile.TemporaryDirectory() as folder:
                csr = self.ca.request(folder, "other")
        return 200, {"fqdn": fqdn, "cert_pem": self.ca.sign(csr, self.name or fqdn)}

    def start(self):
        broker = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path != "/health":
                    self.send_response(404)
                    self.end_headers()
                    return
                broker.health_requests += 1
                if broker.health_delay:
                    time.sleep(broker.health_delay)
                if broker.health_reply is not None:
                    status, body = broker.health_reply
                else:
                    status, body = 200, {"status": "ok", "base_domain": broker.base_domain}
                data = body if isinstance(body, bytes) else json.dumps(body).encode("utf-8")
                try:
                    self.send_response(status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except OSError:
                    pass

            def do_POST(self):
                length = int(self.headers.get("Content-Length") or 0)
                try:
                    payload = json.loads(self.rfile.read(length).decode("utf-8"))
                except ValueError:
                    payload = None
                broker.requests.append((self.path, payload))
                if broker.delay:
                    time.sleep(broker.delay)
                status, body = broker.answer(self.path, payload or {})
                data = body if isinstance(body, bytes) else json.dumps(body).encode("utf-8")
                try:
                    self.send_response(status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except OSError:
                    pass  # the client gave up (a timeout test)

            def log_message(self, *args):
                pass

        self._server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._server.daemon_threads = True
        self.url = "http://127.0.0.1:%d" % self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        return self

    def stop(self):
        if self._server is not None:
            self._server.shutdown()
            self._server.server_close()
            self._thread.join(5)
            self._server = None


CADDY = """#!/bin/sh
printf '%s\\n' "$*" >> "{trace}"
printf '%s\\n' "$XDG_DATA_HOME" >> "{trace}.env"
if [ -f "{trace}.fail" ]; then
  echo "Error: loading initial config: listen tcp :8443: bind: address already in use" >&2
  exit 1
fi
# not exec: a real Caddy keeps its words (the config) in its command line
trap 'kill $child 2>/dev/null; exit 0' TERM INT
sleep 60 &
child=$!
wait $child
"""


class CaddyStandIn:
    """The stand-in caddy: calls() gives the words of each run; fail(True)
    makes it exit at once as a Caddy whose port is taken does."""

    def __init__(self, folder):
        self.trace = Path(folder) / "caddy-trace"
        self.path = Path(folder) / "caddy"
        self.path.write_text(CADDY.format(trace=self.trace))
        self.path.chmod(0o755)

    def calls(self):
        if not self.trace.exists():
            return []
        return [line.split(" ") for line in self.trace.read_text().splitlines()]

    def data_homes(self):
        return Path(str(self.trace) + ".env").read_text().splitlines()

    def fail(self, on=True):
        marker = Path(str(self.trace) + ".fail")
        if on:
            marker.write_text("")
        else:
            marker.unlink(missing_ok=True)
