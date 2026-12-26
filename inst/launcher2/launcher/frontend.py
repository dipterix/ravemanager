"""HTTPS in front of the launcher.

Caddy, run as the launcher's child, serves https://<name>:<HttpsPort>/ with
the certificate of launcher/tls.py and passes each request to waitress at
127.0.0.1:<Port>. Waitress takes X-Forwarded-For and X-Forwarded-Proto
from 127.0.0.1 only (runlauncher), so a visitor who comes through Caddy is
seen at their own address, and one who reaches waitress directly cannot
pretend to be Caddy.

Caddy listens where Host lets people in: every interface for 0.0.0.0 (or
::), only that address for another one, and nowhere for 127.0.0.1 (or ::1):
a launcher that serves only this Mac is not opened to the network by HTTPS.

While Caddy runs and the name resolves to this Mac, a page that a browser
on another computer opens over plain HTTP is sent to the same page over
HTTPS (HttpsRedirectMiddleware). This Mac's own 127.0.0.1 stays on HTTP:
that traffic never leaves the Mac, and RAVE's app window loads it.

Also the work around it:
- runlauncher: configure() and start() before serving, stop() at the end;
  with HTTPS auto (the first start), first_start() in a thread;
- the "https" Action of Admin Tools: https_action() (request, update-ip);
- the poller's chores: upkeep() (renewal, the address, a Caddy that
  stopped).
"""
import ipaddress
import json
import logging
import os
import subprocess
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

from . import tls
from .dcf import LauncherSettings
from .net import normal_address

logger = logging.getLogger(__name__)

# seconds Caddy must keep running to count as started
STARTUP = 1.5
# seconds stop() waits after terminate(), then kill()
STOP_WAIT = 5.0
# caddy.log starts again when it is larger than this
LOG_LIMIT = 1 << 20
# Seconds between checks that the name still resolves to this Mac, for the
# redirect to HTTPS (shorter after a failed lookup so DNS propagation is seen
# promptly).
RESOLVE_TTL = 600.0
RESOLVE_FAIL_TTL = 60.0

CONFIG = "caddy.json"
LOG = "caddy.log"
PID = "caddy.pid"

NOT_SET_UP = "HTTPS is not set up in this launcher process."
LOCAL_ONLY = ("HTTPS starts when Host lets other computers in (0.0.0.0, or this computer's "
              "address), then Restart: with Host {host} the launcher serves only this computer.")
SAME_PORT = "HttpsPort ({port}) is the same as Port: HTTPS is off. Choose another HttpsPort."
NO_CADDY = ("Caddy is not installed, so HTTPS is off. It comes with the RAVE installer "
            "(its Caddy component).")
NO_ADDRESS = ("This computer has no network IPv4 address on its default route, "
              "so no certificate was requested.")
LATER = "Launcher settings, on the Settings page, can request a certificate later."


def https_origin(name: str, port: int) -> str:
    """https://<name> when port is 443, else https://<name>:<port>."""
    return f"https://{name}" if int(port) == 443 else f"https://{name}:{port}"


def caddy_listen(host: str, https_port: int):
    """Caddy's listen address for the launcher's Host: ":<port>" for every
    interface, "<host>:<port>" for one address, None for loopback."""
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return f":{https_port}"
    if ip.is_unspecified:
        return f":{https_port}"
    if ip.is_loopback:
        return None
    return f"[{ip}]:{https_port}" if ip.version == 6 else f"{ip}:{https_port}"


def caddy_config(folder, name: str, listen: str, upstream: str) -> dict:
    """Caddy's JSON config: no admin API, no certificates of its own (the
    launcher's pair from load_files), HTTP/1.1 and 2 on `listen`. Requests
    under /s/<session-id>/ are checked with Django's /_session-auth/<id>/
    (which returns X-Rave-Upstream on 200) and proxied straight to that
    session's loopback upstream without ever reloading Caddy; everything
    else goes to `upstream`."""
    folder = Path(folder)
    session_bare = {
        "match": [{"path_regexp": {"name": "sb", "pattern": "^/s/([^/]+)$"}}],
        "handle": [{
            "handler": "static_response",
            "status_code": 308,
            "headers": {"Location": ["/s/{http.regexp.sb.1}/"]},
        }],
        "terminal": True,
    }
    session_proxy = {
        "match": [{"path_regexp": {"name": "s", "pattern": "^/s/([^/]+)(/.*)$"}}],
        "handle": [
            {"handler": "vars", "rave_upstream": ""},
            {
                "handler": "reverse_proxy",
                "upstreams": [{"dial": upstream}],
                "rewrite": {"method": "GET", "uri": "/_session-auth/{http.regexp.s.1}/"},
                "headers": {
                    "request": {
                        "set": {
                            "X-Forwarded-Method": ["{http.request.method}"],
                            "X-Forwarded-Uri": ["{http.request.uri}"],
                        },
                        "delete": ["Upgrade", "Connection"],
                    },
                },
                "handle_response": [{
                    "match": {"status_code": [2]},
                    "routes": [{
                        "handle": [{
                            "handler": "vars",
                            "rave_upstream": "{http.reverse_proxy.header.X-Rave-Upstream}",
                        }],
                    }],
                }],
            },
            {"handler": "rewrite", "strip_path_prefix": "/s/{http.regexp.s.1}"},
            {
                "handler": "reverse_proxy",
                "upstreams": [{"dial": "{http.vars.rave_upstream}"}],
            },
        ],
        "terminal": True,
    }
    launcher_route = {
        "handle": [{
            "handler": "reverse_proxy",
            "upstreams": [{"dial": upstream}],
        }],
    }
    return {
        "admin": {"disabled": True, "config": {"persist": False}},
        "storage": {"module": "file_system", "root": str(folder / "caddy")},
        "apps": {
            "tls": {
                "certificates": {
                    "load_files": [{"certificate": str(folder / tls.CERT),
                                    "key": str(folder / tls.KEY)}],
                },
            },
            "http": {
                "servers": {
                    "launcher": {
                        "listen": [listen],
                        "protocols": ["h1", "h2"],
                        "automatic_https": {"disable": True},
                        "tls_connection_policies": [{"fallback_sni": name}],
                        "routes": [session_bare, session_proxy, launcher_route],
                    },
                },
            },
        },
    }


def _last_line(path: Path, offset: int) -> str:
    """The last line Caddy wrote to its log after `offset`: the "error" (or
    "msg") of a JSON line, else the line."""
    try:
        with open(path, "rb") as stream:
            stream.seek(offset)
            text = stream.read().decode("utf-8", "replace")
    except OSError:
        return ""
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if not lines:
        return ""
    line = lines[-1]
    try:
        item = json.loads(line)
    except ValueError:
        return tls.one_line(line)
    if isinstance(item, dict):
        return tls.one_line(item.get("error") or item.get("msg") or line)
    return tls.one_line(line)


class Frontend:
    """The Caddy child of this launcher process (configure(), start(),
    stop(), restart(), state()).

    `folder` is <launcher home>/tls, `program` Caddy's path ("" when it is
    not installed), and `startup` the seconds Caddy must keep running to
    count as started.
    """

    def __init__(self, folder, program: str = "", startup: float = STARTUP) -> None:
        self.folder = Path(folder)
        self.program = program
        self.startup = startup
        self._lock = threading.RLock()
        self._process = None
        self._log = None
        self.configured = False
        self.host = ""
        self.port = None
        self.https_port = None
        self.listen = None
        self.name = ""
        self.error = ""
        self.note = ""
        self._resolved = None  # (name, resolves, when) for https_url()

    def configure(self, host: str, port: int, https_port: int) -> None:
        """Where waitress serves (Host, Port) and where Caddy is to listen
        (HttpsPort): read at start(), so a change shows at the next one."""
        with self._lock:
            self.host, self.port, self.https_port = host, port, https_port
            self.listen = caddy_listen(host, https_port)
            self.configured = True

    def running(self) -> bool:
        with self._lock:
            return self._process is not None and self._process.poll() is None

    def url(self) -> str:
        """https://<name>[:<HttpsPort>]/ while Caddy runs, else ""."""
        with self._lock:
            if not self.running():
                return ""
            return f"{https_origin(self.name, self.https_port)}/"

    def clear_resolved(self) -> None:
        """Drop the cached DNS check (after start, stop or an address update)."""
        with self._lock:
            self._resolved = None

    def https_url(self, path: str = "/") -> str:
        """https://<name>:<HttpsPort><path> while Caddy runs and the name
        resolves to this Mac's registered address here (checked again after
        RESOLVE_TTL seconds, or RESOLVE_FAIL_TTL after a failed lookup), else
        "": where to send a page asked for over HTTP. A name that does not
        resolve (DNS rebinding protection) keeps visitors on HTTP rather than
        sending them nowhere."""
        with self._lock:
            if not self.running():
                return ""
            name, port, cached = self.name, self.https_port, self._resolved
        now = time.monotonic()
        ttl = RESOLVE_TTL if (cached is not None and cached[1]) else RESOLVE_FAIL_TTL
        if cached is None or cached[0] != name or now - cached[2] > ttl:
            try:
                address = tls.load_identity(self.folder.parent).address
            except OSError:
                address = ""
            cached = (name, bool(address) and tls.resolves_to(name, address), now)
            with self._lock:
                self._resolved = cached
        return f"{https_origin(name, port)}{path}" if cached[1] else ""

    def state(self) -> dict:
        """running, url, error (why HTTPS failed to start or stopped) and
        note (why it does not run when that is no fault)."""
        with self._lock:
            running = self.running()
            error = self.error
            if (not running and not error and self._process is not None):
                error = "Caddy stopped: " + (_last_line(self.folder / LOG, 0) or "no reason given")
            return {"running": running, "url": self.url(), "error": error, "note": self.note}

    def start(self) -> bool:
        """Start Caddy, unless it runs already; True when it runs.

        It starts only when configured, with a listen address (see
        caddy_listen()), with Caddy installed, and with a pair that
        tls.check_pair() takes; otherwise `error` (a fault) or `note` (no
        fault: Host is loopback) says why.
        """
        with self._lock:
            if self.running():
                return True
            self._close()
            self._resolved = None
            self.error, self.note = "", ""
            problem = self._start()
            if problem:
                self.error = problem
            return self.running()

    def _start(self) -> str:
        if not self.configured:
            return NOT_SET_UP
        if self.listen is None:
            self.note = LOCAL_ONLY.format(host=self.host)
            return ""
        if self.https_port == self.port:
            return SAME_PORT.format(port=self.https_port)
        if not self.program:
            return NO_CADDY
        try:
            identity = tls.load_identity(self.folder.parent)
            tls.check_pair(self.folder, identity.name)
        except tls.TlsError as error:
            return f"HTTPS is off: {error}"
        except OSError as error:
            return tls.one_line(f"HTTPS is off: {error}")
        self.name = identity.name
        config = self.folder / CONFIG
        log_path = self.folder / LOG
        try:
            text = json.dumps(caddy_config(self.folder, identity.name, self.listen,
                                           f"127.0.0.1:{self.port}"), indent=2)
            config.write_text(text + "\n", encoding="utf-8")
            self._stop_left_behind(config)
            if log_path.exists() and log_path.stat().st_size > LOG_LIMIT:
                log_path.unlink()
            self._log = open(log_path, "ab")
            offset = self._log.tell()
            env = dict(os.environ)
            env["XDG_DATA_HOME"] = str(self.folder / "caddy" / "data")
            env["XDG_CONFIG_HOME"] = str(self.folder / "caddy" / "config")
            self._process = subprocess.Popen(
                [self.program, "run", "--config", str(config)],
                stdin=subprocess.DEVNULL, stdout=self._log, stderr=subprocess.STDOUT,
                cwd=str(self.folder), env=env)
        except OSError as error:
            self._close()
            return tls.one_line(f"Caddy could not start: {error}")
        try:
            self._process.wait(self.startup)
        except subprocess.TimeoutExpired:
            (self.folder / PID).write_text(f"{self._process.pid}\n", encoding="ascii")
            logger.info("Caddy serves HTTPS at %s (pid %s).", self.listen, self._process.pid)
            return ""
        reason = _last_line(log_path, offset) or f"it exited with status {self._process.returncode}"
        self._close()
        if self.https_port == 443 and self.listen != ":443" and "permission denied" in reason.lower():
            reason += " (on macOS, port 443 requires Host 0.0.0.0 or ::)"
        return f"Caddy could not start: {reason}"

    def _stop_left_behind(self, config: Path) -> None:
        """Stop the Caddy a launcher that was killed left running with this
        config (its pid in caddy.pid): it would hold HttpsPort."""
        try:
            pid = int((self.folder / PID).read_text(encoding="ascii").strip())
        except (OSError, ValueError):
            return
        import psutil
        try:
            process = psutil.Process(pid)
            if str(config) not in process.cmdline():
                return
            process.terminate()
            try:
                process.wait(STOP_WAIT)
            except psutil.TimeoutExpired:
                process.kill()
        except (psutil.Error, OSError):
            pass

    def _close(self) -> None:
        if self._log is not None:
            self._log.close()
            self._log = None
        self._process = None

    def stop(self) -> None:
        """Stop Caddy: terminate, then kill after STOP_WAIT seconds."""
        with self._lock:
            process = self._process
            if process is not None and process.poll() is None:
                process.terminate()
                try:
                    process.wait(STOP_WAIT)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(STOP_WAIT)
            self._close()
            self._resolved = None
            (self.folder / PID).unlink(missing_ok=True)
            self.error = ""

    def restart(self) -> bool:
        """stop(), then start() (a new certificate, say)."""
        with self._lock:
            self.stop()
            return self.start()


_frontend = None
_frontend_lock = threading.Lock()


def get_frontend() -> Frontend:
    """The process's frontend, made on first use (not configured): its folder
    is <DATA_DIR>/tls and its program settings.CADDY_COMMAND."""
    global _frontend
    with _frontend_lock:
        if _frontend is None:
            from django.conf import settings
            _frontend = Frontend(tls.tls_dir(settings.DATA_DIR),
                                 getattr(settings, "CADDY_COMMAND", ""))
        return _frontend


def set_frontend(frontend) -> None:
    """Replace the process's frontend (tests); None makes a new one at the
    next get_frontend()."""
    global _frontend
    with _frontend_lock:
        _frontend = frontend


# ---- HTTP to HTTPS -----------------------------------------------------------

def _is_navigation(request) -> bool:
    """Whether `request` is a browser page navigation (GET or HEAD with
    Sec-Fetch-Mode: navigate, or accepting text/html without that header)."""
    if request.method not in ("GET", "HEAD"):
        return False
    mode = request.META.get("HTTP_SEC_FETCH_MODE", "")
    if mode:
        return mode == "navigate"
    return "text/html" in request.META.get("HTTP_ACCEPT", "")


def wants_https(request) -> bool:
    """Whether a request is a page that a browser on another computer opens
    over plain HTTP: a GET or HEAD that did not come through Caddy, from an
    address that is not this Mac's loopback, and a navigation
    (Sec-Fetch-Mode: navigate; without that header, one that accepts
    text/html). The pages' own calls (fetch) are left alone: a redirect to
    another origin would fail them, and the page's next navigation moves it
    to HTTPS."""
    if request.is_secure() or not _is_navigation(request):
        return False
    try:
        if ipaddress.ip_address(normal_address(request.META.get("REMOTE_ADDR", ""))).is_loopback:
            return False
    except ValueError:
        pass
    return True


def _canonical_https(request, target: str) -> bool:
    """Whether an HTTPS request already arrived at `target`'s host name."""
    expected = (urlsplit(target).hostname or "").rstrip(".").lower()
    if not expected:
        return True
    from django.core.exceptions import DisallowedHost
    from django.http.request import split_domain_port
    try:
        host, _ = split_domain_port(request.get_host())
    except DisallowedHost:
        return True
    return host.rstrip(".").lower() == expected


class HttpsRedirectMiddleware:
    """Sends a page asked for over plain HTTP from another computer (or over
    HTTPS at another host, such as a LAN IP after clicking through the
    certificate warning) to the same page at the canonical HTTPS name, with a
    302: not a permanent redirect, which browsers would keep after HTTPS is
    turned off."""

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        if request.path.startswith("/_session-auth/"):
            return self.get_response(request)
        if wants_https(request):
            target = get_frontend().https_url(request.get_full_path())
            if target:
                from django.http import HttpResponseRedirect
                return HttpResponseRedirect(target)
        elif request.is_secure() and _is_navigation(request):
            target = get_frontend().https_url(request.get_full_path())
            if target and not _canonical_https(request, target):
                from django.http import HttpResponseRedirect
                return HttpResponseRedirect(target)
        return self.get_response(request)


# ---- the work around it ----------------------------------------------------

def _home() -> Path:
    from django.conf import settings
    return Path(settings.DATA_DIR)


def _toast(level: str, text: str) -> None:
    """A toast for the owner; a failure is only logged."""
    try:
        from .auth import owner_user
        from .models import Toast
        Toast.objects.create(user=owner_user(), level=level, text=text)
    except Exception:
        logger.exception("Could not make the HTTPS toast.")


def choose_address(host: str):
    """The address the name should point at: Host when it is a usable
    network IPv4 address (the launcher listens there), else the default
    route's IPv4 address; None when there is none."""
    if tls.is_network_address(host):
        return host.strip()
    return tls.default_route_address()


def ready_text(frontend: Frontend, name: str, address: str) -> str:
    """What a certificate that arrived means now: the HTTPS address, or why
    HTTPS does not run; then a warning when the name does not resolve here."""
    state = frontend.state()
    if state["running"]:
        text = f"HTTPS works: {state['url']}"
    else:
        text = f"The certificate for {name} is ready. {state['error'] or state['note']}".rstrip()
    if not tls.resolves_to(name, address):
        if tls.is_private(address):
            text += (f" {name} does not resolve to {address} here yet: a router that blocks DNS "
                     "answers with private addresses (DNS rebinding protection) keeps browsers "
                     "on this network from reaching it.")
        else:
            text += f" {name} does not resolve to {address} here yet (DNS may still be updating)."
    return text


def first_start(home=None, frontend=None) -> str:
    """HTTPS auto, at the launcher's first start: one request for
    choose_address(); then HTTPS is yes and Caddy starts, or HTTPS is no and
    LastError says why. Never tried again by itself. Gives the line for the
    console, which is also the owner's toast."""
    home = Path(home) if home is not None else _home()
    frontend = frontend or get_frontend()
    launcher = LauncherSettings(home).load()
    folder = tls.tls_dir(home)
    address = choose_address(launcher.host)
    try:
        if address is None:
            tls.load_identity(home).save(LastError=NO_ADDRESS, LastTry=tls.stamp(time.time()))
            raise tls.TlsError(NO_ADDRESS)
        tls.request_certificate(folder, launcher.cert_broker, address,
                                prefix=launcher.https_prefix)
    except tls.TlsError as error:
        LauncherSettings(home).update({"HTTPS": "no"})
        text = f"HTTPS is off: {error} {LATER}"
        _toast("info", text)
        return text
    LauncherSettings(home).update({"HTTPS": "yes"})
    frontend.start()
    name = tls.load_identity(home).name
    text = (ready_text(frontend, name, address) +
            f" {name} and this computer's address {address} are now in public DNS.")
    _toast("success" if frontend.running() else "info", text)
    return text


def https_action(words) -> str:
    """The "https" Action of Admin Tools: ["request", <address>] (a new key
    and certificate, then HTTPS is yes and Caddy starts again) or
    ["update-ip", <address>]. Gives the toast's text; TlsError when it
    fails."""
    verb = words[0] if words else ""
    address = words[1] if len(words) > 1 else ""
    home = _home()
    launcher = LauncherSettings(home).load()
    folder = tls.tls_dir(home)
    if verb == "request":
        tls.request_certificate(folder, launcher.cert_broker, address,
                                prefix=launcher.https_prefix)
        if launcher.https != "yes":
            LauncherSettings(home).update({"HTTPS": "yes"})
        frontend = get_frontend()
        frontend.restart()
        return ready_text(frontend, tls.load_identity(home).name, address)
    if verb == "update-ip":
        tls.update_address(folder, launcher.cert_broker, address,
                           prefix=launcher.https_prefix)
        get_frontend().clear_resolved()
        return f"{tls.load_identity(home).name} now points at {address}."
    raise tls.TlsError(f"There is no HTTPS action {verb or 'without a name'}.")


def upkeep(clock=time.time) -> str:
    """The poller's HTTPS chore (HTTPS yes only): point the name at this
    Mac's address when that changed, renew a certificate that is due (at
    most every tls.RETRY_SECONDS after a failure), and start a Caddy that
    stopped. Gives "" or what is wrong, for the status bar."""
    from .net import local_addresses
    home = _home()
    launcher = LauncherSettings(home).load()
    if launcher.https != "yes":
        return ""
    folder = tls.tls_dir(home)
    frontend = get_frontend()
    identity = tls.load_identity(home)
    mine = local_addresses()
    problems = []
    if identity.address and identity.address not in mine:
        address = choose_address(launcher.host)
        if address is None:
            problems.append(f"{identity.name} points at {identity.address}, which is no longer "
                            "this computer's address; choose one in Launcher settings, on the Settings page.")
        else:
            try:
                tls.update_address(folder, launcher.cert_broker, address,
                                   prefix=launcher.https_prefix)
                frontend.clear_resolved()
                _toast("info", f"{identity.name} now points at {address}, this computer's new address.")
            except tls.TlsError as error:
                problems.append(f"The address of {identity.name} was not updated: {error}")
            identity = tls.load_identity(home)
    now = clock()
    if (folder / tls.CERT).exists():
        try:
            due = tls.check_pair(folder, identity.name, now).renewal_due(now)
        except tls.TlsError:
            due = True
        if due and tls.may_retry(identity, now):
            address = (identity.address if identity.address in mine
                       else choose_address(launcher.host)) or identity.address
            try:
                certificate = tls.request_certificate(
                    folder, launcher.cert_broker, address, clock, prefix=launcher.https_prefix)
                frontend.restart()
                until = datetime.fromtimestamp(certificate.not_after, timezone.utc)
                _toast("success", f"The certificate of {identity.name} was renewed; it is valid "
                                  f"until {until:%Y-%m-%d}.")
            except tls.TlsError as error:
                _toast("danger", f"The certificate of {identity.name} was not renewed: {error}")
                problems.append(f"The certificate was not renewed: {error} (next try in 6 hours)")
        elif due:
            problems.append(f"The certificate was not renewed: {identity.last_error} "
                            "(next try in 6 hours)")
    if frontend.configured and not frontend.running():
        frontend.start()
    return " ".join(problems)


def https_status(home=None, frontend=None, now=None) -> dict:
    """What the card Launcher settings shows of HTTPS (no network)."""
    from .net import local_addresses
    home = Path(home) if home is not None else _home()
    frontend = frontend or get_frontend()
    folder = tls.tls_dir(home)
    launcher = LauncherSettings(home).load()
    identity = tls.load_identity(home)
    now = time.time() if now is None else now
    valid_from = valid_until = None
    try:
        certificate = tls.check_pair(folder, identity.name, now)
        problem = ""
        valid_from = datetime.fromtimestamp(certificate.not_before, timezone.utc)
        valid_until = datetime.fromtimestamp(certificate.not_after, timezone.utc)
    except tls.TlsError as error:
        problem = str(error)
    addresses = tls.network_addresses()
    suggested = launcher.host if launcher.host in addresses else (addresses[0] if addresses else "")
    last_try = identity.last_try
    return {
        "setting": launcher.https,
        "name": identity.name,
        "https_port": launcher.https_port,
        "address": identity.address,
        "address_is_mine": bool(identity.address) and identity.address in local_addresses(),
        "valid_from": valid_from,
        "valid_until": valid_until,
        "problem": problem,
        "last_error": identity.last_error,
        "last_try": datetime.fromtimestamp(last_try, timezone.utc) if last_try else None,
        "addresses": addresses,
        "suggested": suggested,
        "broker": launcher.cert_broker,
        **frontend.state(),
    }
