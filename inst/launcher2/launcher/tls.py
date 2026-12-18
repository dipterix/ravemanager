"""HTTPS for the launcher: its name under local.dipterix.org, its key and
certificate, and the certificate broker that has the certificate signed
(CertBroker, https://cert.dipterix.org by default).

The key is made on this Mac by macOS's own /usr/bin/openssl and never
leaves it. The broker gets a certificate request (CSR), the launcher's
install id and secret, and the private address the name should point at;
it points <id>.local.dipterix.org at that address in public DNS and gets a
Let's Encrypt certificate for the CSR.

The files, in <launcher home>/tls:
- identity.dcf: Secret, InstallId, Name, Address, LastError, LastTry
- key.pem and cert.pem: the pair Caddy serves (cert.pem with its chain)
- key.new.pem, csr.pem and cert.new.pem: only during a request. The new
  pair replaces the old one (os.replace()) once the certificate is checked,
  so a failed renewal keeps the pair that works.

Pure Python: nothing from Django at module level.
"""
import base64
import hashlib
import http.client
import ipaddress
import json
import os
import re
import secrets
import socket
import ssl
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

from .dcf import DEFAULT_HTTPS_PREFIX, DcfFile, LauncherSettings, is_broker, is_https_prefix

OPENSSL = "/usr/bin/openssl"
ROUTE = "/sbin/route"
BASE_DOMAIN = "local.dipterix.org"
PRIMARY_BROKER = "https://cert.rave.wiki"
DEFAULT_BROKER = "https://cert.dipterix.org"
BROKER_HEALTH_TIMEOUT = 10.0
SHORT_ID_LENGTH = 8
# the broker waits for Let's Encrypt (DNS-01); Cloud Run stops it at 120 s
TIMEOUT = 150.0
# after a failed request, the upkeep tries again this much later: Let's
# Encrypt pauses a name after 5 failed validations in an hour
RETRY_SECONDS = 6 * 3600.0
# the most of a broker's error text that is kept
DETAIL_CHARACTERS = 600

KEY = "key.pem"
CERT = "cert.pem"
NEW_KEY = "key.new.pem"
NEW_CERT = "cert.new.pem"
CSR = "csr.pem"

_SECRET = re.compile(r"[0-9a-f]{64}")
_BASE_DOMAIN = re.compile(
    r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+"
)
_PRIVATE = tuple(ipaddress.ip_network(text)
                 for text in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))
# one request or address update at a time in this process: they share the
# files of the folder
_busy = threading.Lock()


class TlsError(Exception):
    """A step of HTTPS failed; the text says which and why, in one line."""


def one_line(text, limit: int = DETAIL_CHARACTERS) -> str:
    """`text` on one line (each run of white space a single space), cut
    after `limit` characters."""
    line = " ".join(str(text).split())
    return line if len(line) <= limit else line[:limit].rstrip() + "..."


def tls_dir(home) -> Path:
    """The folder of the launcher's HTTPS files: <home>/tls."""
    return Path(home) / "tls"


def is_base_domain(value) -> bool:
    """A valid lowercase multi-label DNS suffix (e.g. local.rave.wiki)."""
    if not isinstance(value, str):
        return False
    text = value.strip().rstrip(".").lower()
    return 0 < len(text) <= 180 and bool(_BASE_DOMAIN.fullmatch(text))


def short_id_of(secret: str) -> str:
    """8-character lowercase base32 instance id derived from `secret`
    (40 bits of SHA-256), as the broker checks."""
    digest = hashlib.sha256(secret.encode("ascii")).digest()
    return base64.b32encode(digest).decode("ascii").lower()[:SHORT_ID_LENGTH]


def install_id_of(secret: str, prefix: str = DEFAULT_HTTPS_PREFIX) -> str:
    """`<prefix>-<8-char base32>` install id derived from `secret`."""
    chosen = (prefix or "").strip().lower()
    if not is_https_prefix(chosen):
        chosen = DEFAULT_HTTPS_PREFIX
    return f"{chosen}-{short_id_of(secret)}"


def name_of(install_id: str, base_domain: str = BASE_DOMAIN) -> str:
    return f"{install_id}.{base_domain}"


def stamp(seconds: float) -> str:
    """A time as identity.dcf keeps it: ISO 8601 in UTC, to the second."""
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat(timespec="seconds")


def _seconds(text: str):
    try:
        value = datetime.fromisoformat(text)
    except (TypeError, ValueError):
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.timestamp()


class Identity:
    """<folder>/identity.dcf: who this launcher is to the broker.

    Secret is made once (secrets.token_hex(32)) and kept for good:
    InstallId and Name follow from it, and a new name would cost one of
    Let's Encrypt's new certificates of the week. Address is the private
    address the name points at (empty before the first request); LastError
    and LastTry say why the last request failed and when it ran.
    """

    def __init__(self, folder) -> None:
        self.folder = Path(folder)
        self.dcf = DcfFile(self.folder / "identity.dcf")
        self.fields: dict[str, str] = {}

    @classmethod
    def load(cls, folder, prefix: str | None = None, broker: str | None = None,
             base_domain: str | None = None) -> "Identity":
        """Read identity.dcf; one with no good Secret (no file, say) is made
        now and written. No network.

        A saved BaseDomain is used only when it came from PRIMARY_BROKER
        (cert.rave.wiki) and `broker` is still PRIMARY_BROKER (or omitted),
        leaving cert.dipterix.org and custom cert servers on BASE_DOMAIN.
        """
        identity = cls(folder)
        fields = identity.dcf.read()
        secret = fields.get("Secret", "")
        if not _SECRET.fullmatch(secret):
            identity.folder.mkdir(parents=True, exist_ok=True)
            secret = secrets.token_hex(32)
            fields = {"Secret": secret}
        chosen_prefix = (fields.get("Prefix", "") if prefix is None else prefix).strip().lower()
        if not is_https_prefix(chosen_prefix):
            chosen_prefix = DEFAULT_HTTPS_PREFIX
        if base_domain is not None and is_base_domain(base_domain):
            chosen_domain = base_domain.strip().rstrip(".").lower()
        else:
            saved_broker = fields.get("Broker", "").strip().rstrip("/")
            saved_domain = fields.get("BaseDomain", "").strip().rstrip(".").lower()
            active_broker = None if broker is None else broker.strip().rstrip("/")
            if (saved_broker == PRIMARY_BROKER
                    and (active_broker is None or active_broker == PRIMARY_BROKER)
                    and is_base_domain(saved_domain)):
                chosen_domain = saved_domain
            else:
                chosen_domain = BASE_DOMAIN
        install_id = install_id_of(secret, chosen_prefix)
        wanted = {
            "Secret": secret,
            "Prefix": chosen_prefix,
            "InstallId": install_id,
            "Name": name_of(install_id, chosen_domain),
        }
        if any(fields.get(key) != value for key, value in wanted.items()):
            fields.update(wanted)
            identity.dcf.write(fields)
        identity.fields = fields
        return identity

    @property
    def secret(self) -> str:
        return self.fields["Secret"]

    @property
    def prefix(self) -> str:
        return self.fields.get("Prefix", DEFAULT_HTTPS_PREFIX)

    @property
    def install_id(self) -> str:
        return self.fields["InstallId"]

    @property
    def name(self) -> str:
        return self.fields["Name"]

    @property
    def address(self) -> str:
        return self.fields.get("Address", "")

    @property
    def last_error(self) -> str:
        return self.fields.get("LastError", "")

    @property
    def last_try(self):
        """LastTry as seconds since the epoch; None when there is none."""
        return _seconds(self.fields.get("LastTry", ""))

    def save(self, **changes: str) -> None:
        """Merge the changes into the file's fields and write them."""
        fields = self.dcf.read() or dict(self.fields)
        fields.update(changes)
        self.dcf.write(fields)
        self.fields = fields


def load_identity(home) -> Identity:
    """Identity.load() using HttpsPrefix and CertBroker from `home`/settings.dcf."""
    home = Path(home)
    launcher = LauncherSettings(home).load()
    return Identity.load(tls_dir(home), prefix=launcher.https_prefix,
                         broker=launcher.cert_broker)


# ---- openssl ---------------------------------------------------------------

def _openssl(*words: str) -> str:
    try:
        done = subprocess.run([OPENSSL, *words], capture_output=True, text=True,
                              stdin=subprocess.DEVNULL, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise TlsError(f"{OPENSSL} could not run: {error}") from None
    if done.returncode != 0:
        raise TlsError(one_line(f"openssl {words[0]} failed: "
                                f"{done.stderr.strip() or done.returncode}"))
    return done.stdout


def make_key(path) -> None:
    """A new ECDSA P-256 private key in `path`."""
    _openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(path))


def make_csr(key, name: str, path) -> None:
    """A certificate request for `name` (CN and the one DNS name) signed by
    `key`, in `path`."""
    _openssl("req", "-new", "-key", str(key), "-subj", f"/CN={name}",
             "-addext", f"subjectAltName=DNS:{name}", "-out", str(path))


def _public_key(*words: str) -> str:
    return "".join(_openssl(*words).split())


@dataclass(frozen=True)
class Certificate:
    """The first certificate of a PEM file: its DNS names, the seconds since
    the epoch it is valid from and until, and its public key."""
    names: tuple
    not_before: float
    not_after: float
    public_key: str

    def renewal_due(self, now: float) -> bool:
        """Less than a third of its lifetime is left (30 days of 90)."""
        return self.not_after - now < (self.not_after - self.not_before) / 3


def _date(text: str, label: str, path) -> float:
    found = re.search(label + r"\s*:\s*(\S+\s+\d+\s+[\d:]+\s+\d+\s+GMT)", text)
    if found is None:
        raise TlsError(f"{path} has no {label} date.")
    try:
        return float(ssl.cert_time_to_seconds(found.group(1)))
    except ValueError:
        raise TlsError(f"{path} has a {label} date openssl wrote as {found.group(1)}.") from None


def read_certificate(path) -> Certificate:
    """What check_certificate() needs of the certificate in `path`."""
    text = _openssl("x509", "-noout", "-text", "-in", str(path))
    return Certificate(
        names=tuple(re.findall(r"DNS:([^,\s]+)", text)),
        not_before=_date(text, "Not Before", path),
        not_after=_date(text, "Not After", path),
        public_key=_public_key("x509", "-noout", "-pubkey", "-in", str(path)),
    )


def _when(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%d %H:%M UTC")


def check_certificate(cert, key, name: str, now: float) -> Certificate:
    """The certificate of `cert` when it can be served for `name` now with
    `key`; TlsError says why not."""
    if not os.path.exists(cert) or not os.path.exists(key):
        raise TlsError("There is no certificate yet.")
    certificate = read_certificate(cert)
    if certificate.names != (name,):
        names = ", ".join(certificate.names) or "no name"
        raise TlsError(f"The certificate is for {names}, not for {name}.")
    if certificate.public_key != _public_key("pkey", "-pubout", "-in", str(key)):
        raise TlsError("The certificate does not match the key.")
    if now >= certificate.not_after:
        raise TlsError(f"The certificate expired on {_when(certificate.not_after)}.")
    if now < certificate.not_before:
        raise TlsError(f"The certificate is valid only from {_when(certificate.not_before)}.")
    return certificate


def check_pair(folder, name: str, now: float | None = None) -> Certificate:
    """check_certificate() of key.pem and cert.pem in `folder`."""
    folder = Path(folder)
    return check_certificate(folder / CERT, folder / KEY, name,
                             time.time() if now is None else now)


# ---- addresses -------------------------------------------------------------

def is_private(address: str) -> bool:
    """An IPv4 address of 10/8, 172.16/12 or 192.168/16 (RFC 1918)."""
    try:
        ip = ipaddress.IPv4Address((address or "").strip())
    except ValueError:
        return False
    return any(ip in network for network in _PRIVATE)


def is_network_address(address: str, *, allow_loopback: bool = False) -> bool:
    """An IPv4 address suitable for the certificate broker: any IPv4 except
    unspecified (0.0.0.0), link-local (169.254/16), multicast (224/4),
    reserved (240/4), and (unless `allow_loopback` is true) loopback (127/8).
    Whether a public address is accepted is decided by the broker's allowlist.
    """
    try:
        ip = ipaddress.IPv4Address((address or "").strip())
    except ValueError:
        return False
    if ip.is_unspecified or ip.is_link_local or ip.is_multicast or ip.is_reserved:
        return False
    return allow_loopback or not ip.is_loopback


def default_route_address():
    """The first usable IPv4 address of the interface of the default route
    (`route -n get default`); None when there is none."""
    try:
        done = subprocess.run([ROUTE, "-n", "get", "default"], capture_output=True,
                              text=True, stdin=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return None
    found = re.search(r"^\s*interface:\s*(\S+)", done.stdout, re.MULTILINE)
    if done.returncode != 0 or found is None:
        return None
    import psutil
    try:
        items = psutil.net_if_addrs().get(found.group(1), [])
    except (OSError, psutil.Error):
        return None
    for item in items:
        if item.family == socket.AF_INET and is_network_address(item.address):
            return item.address
    return None


def network_addresses() -> list[str]:
    """This Mac's usable network IPv4 addresses, the default route's first."""
    from .net import ipv4_addresses
    found = [address for address in ipv4_addresses() if is_network_address(address)]
    first = default_route_address()
    if first in found:
        found.remove(first)
        found.insert(0, first)
    return found


def resolves_to(name: str, address: str) -> bool:
    """Whether `name` resolves to `address` here. Some routers drop answers
    that point at a private address (DNS rebinding protection): then
    browsers on that network cannot reach the name."""
    try:
        found = socket.getaddrinfo(name, None, socket.AF_INET, socket.SOCK_STREAM)
    except (OSError, UnicodeError):
        return False
    return any(item[4][0] == address for item in found)


# ---- the broker ------------------------------------------------------------

def _local_only() -> bool:
    """True under `manage.py test` (Django's TLS_LOCAL_BROKER_ONLY): tests
    never reach a real broker."""
    try:
        from django.conf import settings
        return bool(settings.configured and getattr(settings, "TLS_LOCAL_BROKER_ONLY", False))
    except Exception:
        return False


def broker_url(broker: str, path: str) -> str:
    """<broker><path>; TlsError for a broker that is_broker() refuses
    (https, or http at 127.0.0.1), and under test for one that is not at
    127.0.0.1."""
    broker = (broker or "").strip().rstrip("/")
    if not is_broker(broker):
        raise TlsError(f"CertBroker must be an https address, not {broker or 'empty'}.")
    if _local_only() and urllib.parse.urlsplit(broker).hostname != "127.0.0.1":
        raise TlsError(f"Under test, the certificate broker must be at 127.0.0.1, not {broker}.")
    return broker + path


def _detail(body: bytes) -> str:
    try:
        detail = json.loads(body.decode("utf-8", "replace")).get("detail")
    except (ValueError, AttributeError):
        return one_line(body.decode("utf-8", "replace")) or "no reason given"
    if isinstance(detail, list):
        # FastAPI's 422: a list of {"loc": ..., "msg": ...}
        detail = "; ".join(str(item.get("msg", item)) if isinstance(item, dict) else str(item)
                           for item in detail)
    return one_line(detail) or "no reason given"


def probe_broker(broker: str, timeout: float = BROKER_HEALTH_TIMEOUT) -> tuple[bool, str | None]:
    """GET `<broker>/health` with a strict wall-clock cap of `timeout` seconds.

    Returns (True, base_domain_or_None) only on HTTP 200 with a JSON object
    whose `status` is "ok" and valid TLS; otherwise (False, None). Under test,
    broker_url() refuses hosts other than 127.0.0.1 with no network call.
    """
    try:
        url = broker_url(broker, "/health")
    except TlsError:
        return False, None
    result: dict = {"ok": False, "domain": None}

    def fetch() -> None:
        request = urllib.request.Request(
            url, method="GET",
            headers={"Accept": "application/json", "User-Agent": "rave-launcher"})
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                if getattr(response, "status", 200) != 200:
                    return
                body = response.read(65536)
            data = json.loads(body.decode("utf-8"))
        except (urllib.error.URLError, OSError, http.client.HTTPException, ValueError):
            return
        if isinstance(data, dict) and data.get("status") == "ok":
            raw_domain = data.get("base_domain")
            domain = raw_domain.strip().rstrip(".").lower() if is_base_domain(raw_domain) else None
            result["ok"] = True
            result["domain"] = domain

    worker = threading.Thread(target=fetch, name="launcher-broker-health", daemon=True)
    worker.start()
    worker.join(timeout=timeout)
    if worker.is_alive():
        return False, None
    return result["ok"], result["domain"]


def choose_default_broker(
    timeout: float = BROKER_HEALTH_TIMEOUT,
    *,
    primary: str | None = None,
    fallback: str | None = None,
) -> tuple[str, str | None]:
    """Return `(primary, base_domain)` when `primary`/health answers ok within
    `timeout` seconds, else `(fallback, None)`."""
    primary_url = PRIMARY_BROKER if primary is None else primary
    fallback_url = DEFAULT_BROKER if fallback is None else fallback
    ok, domain = probe_broker(primary_url, timeout=timeout)
    if ok:
        return primary_url, domain
    return fallback_url, None


def post(broker: str, path: str, payload: dict, timeout: float | None = None) -> dict:
    """POST `payload` as JSON to the broker; its JSON object, else TlsError.
    `timeout` is TIMEOUT when None."""
    url = broker_url(broker, path)
    timeout = TIMEOUT if timeout is None else timeout
    request = urllib.request.Request(
        url, data=json.dumps(payload).encode("utf-8"), method="POST",
        headers={"Content-Type": "application/json", "Accept": "application/json",
                 "User-Agent": "rave-launcher"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            body = response.read()
    except urllib.error.HTTPError as error:
        detail = _detail(error.read())
        if error.code == 429:
            raise TlsError(f"Let's Encrypt's rate limit stopped the request: {detail}") from None
        raise TlsError(f"The certificate broker refused ({error.code}): {detail}") from None
    except (urllib.error.URLError, OSError, http.client.HTTPException) as error:
        reason = getattr(error, "reason", None) or error
        raise TlsError(one_line(f"Could not reach the certificate broker at {url}: {reason}")) from None
    try:
        answer = json.loads(body.decode("utf-8"))
    except ValueError:
        answer = None
    if not isinstance(answer, dict):
        raise TlsError("The certificate broker's answer is not a JSON object.")
    return answer


def _check_address(address: str) -> None:
    if not is_network_address(address, allow_loopback=True):
        raise TlsError(f"{address or 'No address'} is not a usable IPv4 address.")


def _identity_for_broker(folder, broker: str, prefix: str | None = None,
                         base_domain: str | None = None) -> Identity:
    """Load identity for `broker`, discovering BaseDomain from /health once
    when `broker` is PRIMARY_BROKER (cert.rave.wiki) and none is cached yet."""
    identity = Identity.load(folder, prefix=prefix, broker=broker, base_domain=base_domain)
    normalized = (broker or "").strip().rstrip("/")
    if (base_domain is None and normalized == PRIMARY_BROKER
            and identity.fields.get("Broker", "").strip().rstrip("/") != PRIMARY_BROKER):
        ok, probed = probe_broker(broker)
        if ok and probed:
            identity.save(Broker=PRIMARY_BROKER, BaseDomain=probed)
            identity = Identity.load(folder, prefix=prefix, broker=broker, base_domain=probed)
    return identity


def request_certificate(folder, broker: str, address: str, clock=time.time,
                        *, prefix: str | None = None,
                        base_domain: str | None = None) -> Certificate:
    """Make a new key and CSR, have the broker point the name at `address`
    and sign the CSR, check the certificate, and make it and the key the
    pair (os.replace()).

    On success Address is `address` and LastError is empty; on failure
    LastError says why, the pair stays as it was, and TlsError is raised.
    LastTry is set in both cases.
    """
    folder = Path(folder)
    if not _busy.acquire(blocking=False):
        raise TlsError("A certificate request or address update runs already.")
    try:
        identity = _identity_for_broker(folder, broker, prefix=prefix, base_domain=base_domain)
        now = clock()
        new_key, csr, new_cert = folder / NEW_KEY, folder / CSR, folder / NEW_CERT
        try:
            _check_address(address)
            make_key(new_key)
            make_csr(new_key, identity.name, csr)
            answer = post(broker, "/provision", {
                "install_id": identity.install_id,
                "install_secret": identity.secret,
                "lan_ip": address,
                "csr_pem": csr.read_text(encoding="ascii"),
            })
            pem = answer.get("cert_pem")
            if not isinstance(pem, str) or "-----BEGIN CERTIFICATE-----" not in pem:
                raise TlsError("The certificate broker answered without a certificate.")
            if answer.get("fqdn", identity.name) != identity.name:
                raise TlsError(f"The certificate broker answered for {answer.get('fqdn')}, "
                               f"not for {identity.name}.")
            new_cert.write_text(pem, encoding="utf-8")
            # a time after the answer: the certificate may be valid from just now
            certificate = check_certificate(new_cert, new_key, identity.name, clock())
            os.replace(new_key, folder / KEY)
            os.replace(new_cert, folder / CERT)
        except (TlsError, OSError) as error:
            text = str(error) if isinstance(error, TlsError) else one_line(
                f"The certificate files could not be written: {error}")
            identity.save(LastError=text, LastTry=stamp(now))
            raise TlsError(text) from None
        finally:
            for path in (new_key, csr, new_cert):
                path.unlink(missing_ok=True)
        identity.save(Address=address, LastError="", LastTry=stamp(now))
        return certificate
    finally:
        _busy.release()


def update_address(folder, broker: str, address: str,
                   *, prefix: str | None = None, base_domain: str | None = None) -> None:
    """Have the broker point the name at `address` (no new certificate);
    then Address is `address`. TlsError when that fails."""
    if not _busy.acquire(blocking=False):
        raise TlsError("A certificate request or address update runs already.")
    try:
        identity = _identity_for_broker(folder, broker, prefix=prefix, base_domain=base_domain)
        _check_address(address)
        post(broker, "/update-ip", {
            "install_id": identity.install_id,
            "install_secret": identity.secret,
            "lan_ip": address,
        }, timeout=min(30.0, TIMEOUT))
        identity.save(Address=address)
    finally:
        _busy.release()


def may_retry(identity: Identity, now: float) -> bool:
    """False for RETRY_SECONDS after a request that failed."""
    last = identity.last_try
    if not identity.last_error or last is None:
        return True
    return now - last >= RETRY_SECONDS
