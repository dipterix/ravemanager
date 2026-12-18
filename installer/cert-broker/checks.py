"""The checks of the RAVE certificate broker's requests.

Only the standard library and `cryptography`, so they are tested without
FastAPI (test_broker.py).

A launcher proves it owns its name with a secret it never shows: its
install id is the first 32 hex characters of SHA-256 of that secret. The
id is public (it is the DNS name, and certificates are logged in
Certificate Transparency), the secret is not, so nobody else can repoint
the name or get a certificate for it. The broker keeps no state.

A certificate request (CSR) must name the install's own name and nothing
else; otherwise the broker would get a certificate for any name of the
zone (the Cloudflare token answers DNS challenges for all of it).
"""
import base64
import hashlib
import hmac
import ipaddress
import os
from pathlib import Path
import re

from cryptography import x509
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import NameOID

BASE_DOMAIN = (
    os.environ.get("BASE_DOMAIN", "local.dipterix.org").strip().rstrip(".").lower()
    or "local.dipterix.org"
)
DEFAULT_PREFIX = "lab"
SHORT_ID_LENGTH = 8
LEGACY_INSTALL_ID_RE = re.compile(r"^[0-9a-f]{32}$")
PREFIX_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,52}[a-z0-9])?$")
SHORT_ID_RE = re.compile(r"^[a-z2-7]{8}$")
SECRET_RE = re.compile(r"^[0-9a-f]{64}$")
ALLOWED_IPS_PATH = Path(__file__).resolve().with_name("allowed_ips.txt")
NOT_ALLOWED = "IP address is not in the certificate broker's allowlist"
MIN_RSA_BITS = 2048
CURVES = (ec.SECP256R1, ec.SECP384R1)


class Refused(Exception):
    """A request the broker refuses: the HTTP status and the text for the client."""

    def __init__(self, status: int, detail: str):
        super().__init__(detail)
        self.status = status
        self.detail = detail


def legacy_install_id_of(secret: str) -> str:
    """The legacy install id: first 32 hex characters of SHA-256 of `secret`."""
    return hashlib.sha256(secret.encode("ascii")).hexdigest()[:32]


def short_id_of(secret: str) -> str:
    """The 8-character lowercase base32 instance id (40 bits of SHA-256)."""
    digest = hashlib.sha256(secret.encode("ascii")).digest()
    return base64.b32encode(digest).decode("ascii").lower()[:SHORT_ID_LENGTH]


def install_id_of(secret: str, prefix: str = DEFAULT_PREFIX) -> str:
    """The install id (`<prefix>-<8-char base32>`) that `secret` gives."""
    return f"{prefix}-{short_id_of(secret)}"


def fqdn_of(install_id: str) -> str:
    return f"{install_id}.{BASE_DOMAIN}"


def check_install(install_id: str, secret: str) -> None:
    """The id has the broker's format and the secret gives it.

    Accepts both `<prefix>-<8-char base32>` (1-54 char DNS label prefix of
    a-z, 0-9, -, not starting with xn--) and the legacy 32-hex SHA-256 format.
    """
    value = install_id or ""
    if LEGACY_INSTALL_ID_RE.fullmatch(value):
        legacy = True
        actual = value
    else:
        prefix, sep, suffix = value.rpartition("-")
        if (not sep or not PREFIX_RE.fullmatch(prefix) or prefix.startswith("xn--")
                or not SHORT_ID_RE.fullmatch(suffix)):
            raise Refused(400, "Invalid install_id format")
        legacy = False
        actual = suffix
    if not SECRET_RE.fullmatch(secret or ""):
        raise Refused(403, "install_secret must be 64 hex characters")
    expected = legacy_install_id_of(secret) if legacy else short_id_of(secret)
    if not hmac.compare_digest(expected, actual):
        raise Refused(403, "install_secret does not belong to this install_id")


def load_allowed_networks(path=ALLOWED_IPS_PATH) -> tuple[ipaddress.IPv4Network, ...]:
    """Read allowed IPv4 addresses and masks from `path`.

    Blank lines and `#` comments (full-line or inline) are ignored. Each
    remaining line is an IPv4 address (treated as /32) or an IPv4 subnet mask
    (e.g. 10.0.0.0/8 or 192.168.0.0/255.255.0.0). Invalid entries raise
    ValueError so typos fail at startup instead of being skipped.
    """
    source = Path(path)
    networks = []
    with source.open("r", encoding="utf-8") as handle:
        for lineno, raw in enumerate(handle, start=1):
            entry = raw.split("#", 1)[0].strip()
            if not entry:
                continue
            try:
                networks.append(ipaddress.IPv4Network(entry, strict=False))
            except ValueError as error:
                raise ValueError(
                    f"{source}:{lineno}: invalid IPv4 entry {entry!r}: {error}"
                ) from None
    return tuple(networks)


ALLOWED_NETWORKS = load_allowed_networks()


def check_lan_ip(lan_ip: str, allowed=None) -> None:
    """An IPv4 address matching one of the broker's allowed networks."""
    if allowed is None:
        allowed = ALLOWED_NETWORKS
    try:
        address = ipaddress.IPv4Address(lan_ip)
    except ValueError:
        raise Refused(400, NOT_ALLOWED) from None
    if not any(address in network for network in allowed):
        raise Refused(400, NOT_ALLOWED)


def check_csr(csr_pem: str, fqdn: str) -> None:
    """The CSR is signed by its key, names `fqdn` and nothing else, and has
    a key Let's Encrypt takes (RSA of 2048 bits or more, EC P-256 or P-384)."""
    try:
        csr = x509.load_pem_x509_csr((csr_pem or "").encode("ascii"))
        extensions = csr.extensions
    except (ValueError, TypeError, UnicodeEncodeError):
        raise Refused(400, "csr_pem is not a PEM certificate request") from None
    if not csr.is_signature_valid:
        raise Refused(400, "The CSR's signature is not valid")
    only = f"The CSR must name {fqdn} and nothing else"
    try:
        names = list(extensions.get_extension_for_class(x509.SubjectAlternativeName).value)
    except x509.ExtensionNotFound:
        raise Refused(400, only) from None
    if len(names) != 1 or not isinstance(names[0], x509.DNSName) or names[0].value != fqdn:
        raise Refused(400, only)
    for common_name in csr.subject.get_attributes_for_oid(NameOID.COMMON_NAME):
        if common_name.value != fqdn:
            raise Refused(400, only)
    key = csr.public_key()
    if isinstance(key, rsa.RSAPublicKey):
        if key.key_size < MIN_RSA_BITS:
            raise Refused(400, f"An RSA key must have at least {MIN_RSA_BITS} bits")
    elif isinstance(key, ec.EllipticCurvePublicKey):
        if not isinstance(key.curve, CURVES):
            raise Refused(400, "An EC key must be on P-256 or P-384")
    else:
        raise Refused(400, "The key must be RSA or EC (P-256, P-384)")
