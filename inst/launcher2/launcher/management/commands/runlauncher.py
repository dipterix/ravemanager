"""`manage.py runlauncher [--no-browser] [--restarted]`: run launcher 2 for
this account.

In order: take the account's lock, migrate, fail the actions an earlier
launcher left, start the poller and the indexer of comments
(launcher/comments.py), start Caddy (HTTPS yes; launcher/frontend.py),
print the URLs, serve with waitress. With HTTPS auto (a first start) and
Caddy installed, a thread requests a certificate meanwhile
(frontend.first_start()); without Caddy, HTTPS stays auto until a start
that has it.
The browser opens the URL (OpenBrowser yes and no --no-browser): the HTTPS
one when Caddy runs and the name resolves to this Mac, else the HTTP one.
After a Restart (--restarted: start_launcher2() gives it to each run after
exit status 75) it opens only when that URL is not the last run's, which
the lock file still holds, as the page that asked for the restart
reconnects to it.
Exit status 0: stopped, or another launcher of the account runs (its URL is
printed). 1: the address is in use (the message is printed).
"""
import fcntl
import logging
import os
import signal
import sys
import threading
import webbrowser
from datetime import datetime
from pathlib import Path

import waitress
from django.conf import settings
from django.core.management import call_command
from django.core.management.base import BaseCommand
from django.db import connections
from django.utils import timezone

from launcher.auth import owner_user, owner_username
from launcher.comments import get_indexer
from launcher.dcf import DcfFile, LauncherSettings, free_port
from launcher.frontend import first_start, get_frontend
from launcher.models import Action
from launcher.poller import get_poller
from launcher.tls import load_identity, resolves_to

# Replaced by the tests.
serve = waitress.serve
open_browser = webbrowser.open
start_https = first_start

logger = logging.getLogger("launcher")

LEFT_BEHIND = "The launcher stopped before this action ended."


def take_lock(folder: Path):
    """Try the account's lock: <folder>/launcher.lock, flock LOCK_EX|LOCK_NB.

    Held now: (the open file, {}); keep the file open as long as the lock
    should last. Held by another launcher: (None, the record in the file).
    The file is opened without emptying it ("a+"): only the launcher that
    holds the lock empties it and writes its record (write_record()).
    """
    path = Path(folder) / "launcher.lock"
    stream = open(path, "a+", encoding="utf-8")
    try:
        fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        stream.close()
        return None, DcfFile(path).read()
    return stream, {}


def write_record(stream, record: dict) -> None:
    """Write the record into the file that holds the lock, in place.

    Never DcfFile.write(): its os.replace() gives the file a new inode while
    the flock stays on the old one, and a second launcher would get a lock
    on the new file.
    """
    stream.seek(0)
    stream.truncate()
    stream.write("".join(f"{name}: {value}\n" for name, value in record.items()))
    stream.flush()
    os.fsync(stream.fileno())


def launcher_url(host: str, port: int) -> str:
    """The loopback URL of a launcher that listens on host:port.

    serve_options() always binds 127.0.0.1:<port> except for ::1, so this stays
    on loopback even when Host is a LAN address (RAVE.app accepts only loopback
    URLs).
    """
    if host in ("::1", "[::1]"):
        return f"http://[::1]:{port}/"
    return f"http://127.0.0.1:{port}/"


def write_launcher_record(path: str, pid: str, port: int, url: str, build: str = "") -> None:
    """Write RAVE.app's launcher.dcf record atomically."""
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    record = {"Pid": pid, "Port": str(port), "URL": url}
    if build:
        record["Build"] = build
    DcfFile(target).write(record)


def remove_launcher_record(path: str, pid: str) -> None:
    """Remove RAVE.app's launcher.dcf record when it still names `pid`."""
    if not path:
        return
    target = Path(path)
    try:
        if DcfFile(target).read().get("Pid") == pid:
            target.unlink(missing_ok=True)
    except OSError:
        pass


def _install_sigterm():
    """Turn SIGTERM into KeyboardInterrupt on the main thread so Caddy stops."""
    if threading.current_thread() is not threading.main_thread():
        return None

    def handle(_signum, _frame):
        raise KeyboardInterrupt()

    return signal.signal(signal.SIGTERM, handle)


def serve_options(host: str, port: int, threads: int) -> dict:
    """waitress.serve()'s options.

    Host:Port, and also 127.0.0.1:Port when Host does not cover it: Caddy
    passes HTTPS requests there. X-Forwarded-For and X-Forwarded-Proto are
    taken from 127.0.0.1 only (Caddy) and dropped from anyone else, so a
    visitor through Caddy is seen at their own address and as https, and
    nobody else can claim another address.
    """
    options = {"threads": threads, "ident": "RAVE launcher",
               "trusted_proxy": "127.0.0.1", "trusted_proxy_count": 1,
               "trusted_proxy_headers": "x-forwarded-for x-forwarded-proto",
               "clear_untrusted_proxy_headers": True}
    if host in ("0.0.0.0", "127.0.0.1"):
        options.update(host=host, port=port)
    else:
        first = f"[{host}]:{port}" if ":" in host else f"{host}:{port}"
        options["listen"] = f"{first} 127.0.0.1:{port}"
    return options


class Command(BaseCommand):
    help = "Run RAVE launcher 2 for this account."

    def add_arguments(self, parser):
        parser.add_argument("--no-browser", action="store_true", dest="no_browser",
                            help="do not open the browser")
        parser.add_argument("--restarted", action="store_true", dest="restarted",
                            help="this run follows a Restart: open the browser only when "
                                 "the URL is not the last run's")

    def _say(self, text):
        self.stdout.write(text)
        self.stdout.flush()

    def handle(self, *args, **options):
        folder = Path(settings.DATA_DIR)
        config = LauncherSettings(folder).load()
        browser = config.open_browser and not options["no_browser"]

        lock, record = take_lock(folder)
        if lock is None:
            self._say("A launcher runs already for this account.")
            url = record.get("URL", "")
            self._say(f"URL: {url}")
            if browser and url:
                open_browser(url)
            return

        # a restart: the last run's URL, from its record (still in the file
        # until write_record() empties it); None when not a restart
        last_url = None
        if options["restarted"]:
            last = DcfFile(folder / "launcher.lock").read()
            last_url = last.get("HttpsURL") or last.get("URL")
        try:
            self._run(config, lock, browser, last_url)
        finally:
            lock.close()

    def _run(self, config, lock, browser, last_url=None):
        call_command("migrate", interactive=False, verbosity=0)
        owner_user()
        Action.objects.filter(status__in=("queued", "running")).update(
            status="failed", output=LEFT_BEHIND, finished=timezone.now())
        record_path = os.environ.get("RAVE_LAUNCHER2_RECORD", "").strip()
        owner_pid = os.environ.get("RAVE_LAUNCHER2_OWNER_PID", "").strip() or str(os.getpid())
        build_id = os.environ.get("RAVE_LAUNCHER2_BUILD", "").strip()
        prev_sigterm = _install_sigterm()
        poller = get_poller()
        poller.start()
        get_indexer().start()
        frontend = get_frontend()
        try:
            port = config.port if config.port is not None else free_port(config.host)
            url = launcher_url(config.host, port)
            frontend.configure(config.host, port, config.https_port)
            https_url = ""
            if config.https == "yes" and frontend.start():
                https_url = frontend.url()
            record = {
                "Pid": str(os.getpid()),
                "URL": url,
                "Started": datetime.now().astimezone().isoformat(timespec="seconds"),
            }
            if https_url:
                record["HttpsURL"] = https_url
            write_record(lock, record)
            if record_path:
                write_launcher_record(record_path, owner_pid, port, url, build_id)
            self._say(f"RAVE launcher 2 of {owner_username()}")
            self._say(f"URL: {url}")
            opened = url
            if https_url:
                self._say(f"HTTPS: {https_url}")
                identity = load_identity(frontend.folder.parent)
                if resolves_to(identity.name, identity.address):
                    opened = https_url
            elif config.https == "yes":
                state = frontend.state()
                self._say(f"HTTPS: {state['error'] or state['note']}")
            if browser and opened != last_url:
                open_browser(opened)
            if config.https == "auto" and not frontend.program:
                self._say("HTTPS: Caddy is not installed, so no certificate is requested; "
                          "the first start with Caddy requests one "
                          f"(HTTPS: no in {config.path} prevents it)")
            elif config.https == "auto":
                self._say("HTTPS: requesting a certificate from "
                          f"{config.cert_broker} (HTTPS: no in {config.path} prevents it)")
                threading.Thread(target=self._first_start, name="launcher-https",
                                 daemon=True).start()
            from launcher2.wsgi import application
            try:
                serve(application, **serve_options(config.host, port, config.threads))
            except OSError:
                self.stderr.write(
                    f"Port {port} of {config.host} is in use, or that address is not this "
                    f"Mac's. Change Host or Port in {config.path} (an empty Port picks a "
                    "free one), then start the launcher again.")
                self.stderr.flush()
                sys.exit(1)
        except KeyboardInterrupt:
            pass
        finally:
            get_poller().stop()
            get_indexer().stop()
            frontend.stop()
            remove_launcher_record(record_path, owner_pid)
            if prev_sigterm is not None:
                signal.signal(signal.SIGTERM, prev_sigterm)

    def _first_start(self):
        try:
            self._say(f"HTTPS: {start_https()}")
        except Exception:
            logger.exception("The first start's HTTPS request failed.")
        finally:
            connections.close_all()
