"""The launcher's settings file (settings.dcf) and its data folder.

Pure Python: nothing from Django at module level, because manage.py and
launcher2/settings.py use this module before Django is set up.
"""
import ipaddress
import os
import re
import secrets
import socket
import urllib.parse
from pathlib import Path

from .system import https_supported, replace_file, support_dir

HOME_VARIABLE = "RAVE_LAUNCHER2_HOME"


def default_data_dir() -> Path:
    """The account's data folder of launcher 2, in its RAVE folder."""
    return support_dir() / "launcher2"


def data_dir() -> Path:
    """RAVE_LAUNCHER2_HOME when it is set and not empty, else the default."""
    value = os.environ.get(HOME_VARIABLE, "")
    if not value.strip():
        return default_data_dir()
    return Path(value).expanduser()


class DcfFile:
    """One record of `Field: value` lines.

    A line that starts with a space or a tab continues the value before it
    (joined with a line break); blank lines and lines that start with "#"
    are skipped, and so is a line without a colon.
    """

    def __init__(self, path: Path) -> None:
        self.path = Path(path)

    def read(self) -> dict[str, str]:
        """The fields in the order of the file; {} when there is no file."""
        try:
            text = self.path.read_text(encoding="utf-8-sig", errors="replace")
        except FileNotFoundError:
            return {}
        fields: dict[str, str] = {}
        field = None
        # split on "\n" only: str.splitlines() would also break a value at
        # characters that write() lets through
        for line in text.split("\n"):
            line = line.rstrip("\r")
            if not line.strip() or line.startswith("#"):
                continue
            if line[0] in " \t":
                if field is not None:
                    fields[field] += "\n" + line.strip()
                continue
            name, colon, value = line.partition(":")
            name = name.strip()
            if not colon or not name:
                field = None
                continue
            field = name
            fields[field] = value.strip()
        return fields

    def write(self, fields: dict[str, str]) -> None:
        """Write the fields in the order given, atomically.

        A value with a line break raises ValueError("<Field> must be one
        line.") before anything is written: the file stays as it was.
        """
        for name, value in fields.items():
            if "\n" in value or "\r" in value:
                raise ValueError(f"{name} must be one line.")
        lines = [f"{name}: {value}" if value else f"{name}:" for name, value in fields.items()]
        text = "".join(line + "\n" for line in lines)
        # opened with "x" (not mkstemp, which makes it 0600): the file gets
        # the ordinary mode the umask gives
        temporary = self.path.with_name(f".{self.path.name}.{secrets.token_hex(8)}.tmp")
        stream = open(temporary, "x", encoding="utf-8", newline="\n")
        try:
            with stream:
                stream.write(text)
                stream.flush()
                os.fsync(stream.fileno())
            replace_file(temporary, self.path)
        except BaseException:
            if os.path.exists(temporary):
                os.unlink(temporary)
            raise


_NUMBER = re.compile(r"[0-9]+")
_HOST_NAME = re.compile(
    r"\.?[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*"
)
DEFAULT_HTTPS_PREFIX = "lab"
# What a start beyond SessionLimit does (launcher/limits.py): start it, then
# stop the person's sessions with the earliest launch time; or refuse it
SESSION_LIMIT_ACTIONS = ("stop-oldest", "refuse")
_HTTPS_PREFIX = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,52}[a-z0-9])?")


def _is_number(value: str, low: int, high: int | None = None) -> bool:
    if not _NUMBER.fullmatch(value):
        return False
    number = int(value)
    return number >= low and (high is None or number <= high)


def _is_address(value: str) -> bool:
    try:
        ipaddress.ip_address(value)
    except ValueError:
        return False
    return True


def _is_host(item: str) -> bool:
    """A host name (".example.com" too, as Django allows), an address, or *."""
    if item == "*" or _HOST_NAME.fullmatch(item):
        return True
    if item.startswith("[") and item.endswith("]"):
        item = item[1:-1]
    return _is_address(item)


def _host_list(value: str) -> list[str]:
    return [item.strip() for item in value.split(",") if item.strip()]


def is_https_prefix(value: str) -> bool:
    """A 1-54 char lowercase DNS label prefix (a-z, 0-9, -, starting and
    ending with a letter or digit, not starting with xn--). Paired with '-'
    and an 8-char instance ID, it stays within DNS's 63-byte label limit.
    Underscores are rejected because DNS hostnames and Let's Encrypt
    certificates forbid them."""
    return bool(_HTTPS_PREFIX.fullmatch(value)) and not value.startswith("xn--")


def is_broker(value: str) -> bool:
    """An https address with a host; http only at 127.0.0.1 (a stand-in
    broker)."""
    if not value or any(character.isspace() for character in value):
        return False
    try:
        parts = urllib.parse.urlsplit(value)
        host = parts.hostname
    except ValueError:
        return False
    if parts.scheme == "https":
        return bool(host)
    return parts.scheme == "http" and host == "127.0.0.1"


# Field -> (is the text good, its value, the text of the problem)
_FIELDS = {
    "Name": (
        lambda v: len(v.splitlines()) == 1,
        lambda v: v,
        "Name must be one line of text, not empty.",
    ),
    "Host": (
        _is_address,
        lambda v: v,
        "Host must be an IP address, such as 127.0.0.1 or 0.0.0.0.",
    ),
    "Port": (
        lambda v: v == "" or _is_number(v, 1024, 65535),
        lambda v: int(v) if v else None,
        "Port must be empty, or a number from 1024 to 65535.",
    ),
    "AllowedHosts": (
        lambda v: all(_is_host(item) for item in _host_list(v)),
        _host_list,
        "AllowedHosts must be host names or addresses separated by commas, or *.",
    ),
    "Threads": (
        lambda v: _is_number(v, 1, 64),
        int,
        "Threads must be a number from 1 to 64.",
    ),
    "SessionMaxDays": (
        lambda v: _is_number(v, 0),
        int,
        "SessionMaxDays must be a whole number of days, 0 for never.",
    ),
    "SessionLimit": (
        lambda v: _is_number(v, 0),
        int,
        "SessionLimit must be a whole number, 0 for no limit.",
    ),
    "SessionLimitAction": (
        lambda v: v.lower() in SESSION_LIMIT_ACTIONS,
        lambda v: v.lower(),
        "SessionLimitAction must be stop-oldest or refuse.",
    ),
    "LogKeepDays": (
        lambda v: _is_number(v, 0),
        int,
        "LogKeepDays must be a whole number of days, 0 for never.",
    ),
    "OpenBrowser": (
        lambda v: v.lower() in ("yes", "no"),
        lambda v: v.lower() == "yes",
        "OpenBrowser must be yes or no.",
    ),
    "Debug": (
        lambda v: v.lower() in ("yes", "no"),
        lambda v: v.lower() == "yes",
        "Debug must be yes or no.",
    ),
    "HTTPS": (
        lambda v: v.lower() in ("auto", "yes", "no"),
        lambda v: v.lower(),
        "HTTPS must be yes or no (auto: request a certificate at the next start).",
    ),
    "HttpsPort": (
        lambda v: _is_number(v, 443, 443) or _is_number(v, 1024, 65535),
        int,
        "HttpsPort must be 443 or a number from 1024 to 65535.",
    ),
    "HttpsPrefix": (
        is_https_prefix,
        lambda v: v,
        "HttpsPrefix must be 1 to 54 lowercase letters (a-z), digits (0-9) and "
        "hyphens (-), starting and ending with a letter or digit (not starting "
        "with xn--); underscores (_) are not allowed in HTTPS certificates, "
        "use hyphens (-) instead.",
    ),
    "CertBroker": (
        is_broker,
        lambda v: v,
        "CertBroker must be an https address, such as https://cert.dipterix.org.",
    ),
}

_ATTRIBUTES = {
    "Name": "name",
    "Host": "host",
    "Port": "port",
    "AllowedHosts": "allowed_hosts",
    "Threads": "threads",
    "SessionMaxDays": "session_max_days",
    "SessionLimit": "session_limit",
    "SessionLimitAction": "session_limit_action",
    "LogKeepDays": "log_keep_days",
    "OpenBrowser": "open_browser",
    "Debug": "debug",
    "HTTPS": "https",
    "HttpsPort": "https_port",
    "HttpsPrefix": "https_prefix",
    "CertBroker": "cert_broker",
}


class LauncherSettings:
    """<folder>/settings.dcf: the defaults overlaid by the file.

    A value in the file that problems() would refuse is not used: its
    default is. `fields` keeps the file's text of each field of DEFAULTS
    (so the Settings page shows what the file holds); SecretKey and fields
    this version does not know are not in it.
    """

    DEFAULTS: dict[str, str] = {
        "Name": "RAVE Launcher",
        "Host": "127.0.0.1",
        "Port": "",
        "AllowedHosts": "",
        "Threads": "8",
        "SessionMaxDays": "2",
        "SessionLimit": "4",
        "SessionLimitAction": "stop-oldest",
        "LogKeepDays": "30",
        "OpenBrowser": "yes",
        "Debug": "no",
        "HTTPS": "no",
        "HttpsPort": "8443",
        "HttpsPrefix": DEFAULT_HTTPS_PREFIX,
        "CertBroker": "https://cert.dipterix.org",
    }

    name: str
    host: str
    port: int | None
    allowed_hosts: list[str]
    threads: int
    session_max_days: int
    session_limit: int
    session_limit_action: str
    log_keep_days: int
    open_browser: bool
    debug: bool
    https: str
    https_port: int
    https_prefix: str
    cert_broker: str
    secret_key: str

    def __init__(self, folder: Path) -> None:
        self.folder = Path(folder)
        self.path = self.folder / "settings.dcf"
        self.dcf = DcfFile(self.path)
        self._apply({})

    def load(self) -> "LauncherSettings":
        """Read settings.dcf (never write it); returns self."""
        self._apply(self.dcf.read())
        return self

    def _apply(self, found: dict[str, str]) -> None:
        self.fields = {name: found.get(name, default) for name, default in self.DEFAULTS.items()}
        for name, text in self.fields.items():
            good, value, _ = _FIELDS[name]
            if not good(text):
                text = self.DEFAULTS[name]
            setattr(self, _ATTRIBUTES[name], value(text))
        self.secret_key = found.get("SecretKey", "")

    def problems(self, changes: dict[str, str]) -> list[str]:
        """One text for each change that cannot be saved, in their order."""
        texts = []
        for name, value in changes.items():
            if name == "SecretKey":
                texts.append("SecretKey cannot be changed here.")
            elif name not in _FIELDS:
                texts.append(f"{name} is not a launcher setting.")
            else:
                good, _, text = _FIELDS[name]
                if not good(value.strip()):
                    texts.append(text)
        return texts

    def update(self, changes: dict[str, str]) -> None:
        """Validate the changes, merge them into the file's fields, write.

        Raises ValueError with the problems, one per line, and writes
        nothing when there are any. Fields not changed (those this version
        does not know too) are kept.
        """
        problems = self.problems(changes)
        if problems:
            raise ValueError("\n".join(problems))
        fields = self.dcf.read()
        for name, value in changes.items():
            fields[name] = value.strip()
        self.dcf.write(fields)
        self.load()


def free_port(host: str = "127.0.0.1") -> int:
    """A port that is free on `host` now: bind port 0, read it, close."""
    family = socket.AF_INET6 if ":" in host else socket.AF_INET
    with socket.socket(family, socket.SOCK_STREAM) as sock:
        sock.bind((host, 0))
        return sock.getsockname()[1]


# NOTE: OS-specific
def prepare_data_dir(folder: Path, *, broker_timeout: float = 10.0) -> LauncherSettings:
    """Make the data folder; write SecretKey, Port and CertBroker when they are
    missing.

    Runs before Django starts (manage.py runlauncher). Once written, they are
    kept. A Port that is empty, or one the Settings page would refuse, is
    missing. The port is free on Host, else on 127.0.0.1 (a Host that is not
    this Mac's then fails when the launcher starts, with its message). When
    CertBroker is missing (and no certificate exists yet), checks
    https://cert.rave.wiki/health with a max `broker_timeout` seconds timeout
    and falls back to https://cert.dipterix.org; an existing CertBroker (such
    as a user's own cert server) is left untouched. Where the launcher serves
    no HTTPS (https_supported(): Windows and Linux), CertBroker is not
    written and nothing is asked of the network.
    """
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    current = LauncherSettings(folder).load()
    fields = current.dcf.read()
    changed = False
    pending_domain = None
    if current.port is None:
        try:
            port = free_port(current.host)
        except OSError:
            port = free_port()
        fields["Port"] = str(port)
        changed = True
    if not current.secret_key:
        fields["SecretKey"] = secrets.token_urlsafe(50)
        changed = True
    if https_supported() and not is_broker(fields.get("CertBroker", "").strip()):
        from .tls import (
            CERT,
            DEFAULT_BROKER,
            PRIMARY_BROKER,
            Identity,
            choose_default_broker,
            tls_dir,
        )
        if (tls_dir(folder) / CERT).exists():
            fields["CertBroker"] = DEFAULT_BROKER
        else:
            broker, base_domain = choose_default_broker(timeout=broker_timeout)
            fields["CertBroker"] = broker
            if broker.rstrip("/") == PRIMARY_BROKER and base_domain:
                pending_domain = base_domain
        changed = True
    if changed:
        current.dcf.write(fields)
    if pending_domain is not None:
        from .tls import PRIMARY_BROKER, Identity, tls_dir
        Identity.load(
            tls_dir(folder), prefix=current.https_prefix, base_domain=pending_domain
        ).save(Broker=PRIMARY_BROKER, BaseDomain=pending_domain)
    return current.load()


def asset_dirs(text: str) -> list[tuple[str, str]]:
    """The `name=folder` lines of `text` whose folder exists, in order."""
    found = []
    for line in text.splitlines():
        name, equals, folder = line.partition("=")
        name, folder = name.strip(), folder.strip()
        if equals and name and folder and os.path.isdir(folder):
            found.append((name, folder))
    return found
