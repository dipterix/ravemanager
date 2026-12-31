"""This Mac's addresses and host names.

Pure Python: nothing from Django at module level (launcher2/settings.py uses
it). psutil is used only for net_if_addrs().
"""
import ipaddress
import socket
import threading
import time

import psutil

CACHE_SECONDS = 60.0

_clock = time.monotonic
_lock = threading.Lock()
_cache = {"at": None, "addresses": frozenset()}


def normal_address(address: str) -> str:
    """An address as this module compares them.

    "::ffff:a.b.c.d" becomes "a.b.c.d"; an IPv6 address loses its
    "%<interface>" part and is written in its short form. Text that is not
    an address is given back as it is.
    """
    text = (address or "").strip()
    try:
        ip = ipaddress.ip_address(text.split("%", 1)[0])
    except ValueError:
        return text
    if ip.version == 6 and ip.ipv4_mapped is not None:
        return str(ip.ipv4_mapped)
    return str(ip)


def _shows_this_mac(address: str) -> bool:
    """Whether a client address equal to this interface address proves the
    request comes from this Mac.

    Not an unspecified address (0.0.0.0, ::), and not an IPv6 link-local one
    (fe80::/10): without its zone it names no single interface, and every
    Mac's lo0 holds fe80::1, so a peer on the same link can have it too.
    IPv4 link-local (169.254/16) has no zone and counts.
    """
    try:
        ip = ipaddress.ip_address(address)
    except ValueError:
        return False
    if ip.is_unspecified:
        return False
    return not (ip.version == 6 and ip.is_link_local)


def _read_addresses() -> frozenset[str]:
    found = {"127.0.0.1", "::1"}
    try:
        interfaces = psutil.net_if_addrs()
    except (OSError, psutil.Error):
        return frozenset(found)
    for addresses in interfaces.values():
        for item in addresses:
            if item.family in (socket.AF_INET, socket.AF_INET6):
                address = normal_address(item.address)
                if _shows_this_mac(address):
                    found.add(address)
    return frozenset(found)


def local_addresses() -> frozenset[str]:
    """127.0.0.1, ::1 and the IP addresses of this Mac's interfaces, but no
    IPv6 link-local and no unspecified address (see _shows_this_mac()).

    The interfaces are read at most once every CACHE_SECONDS.
    """
    now = _clock()
    with _lock:
        if _cache["at"] is None or now - _cache["at"] >= CACHE_SECONDS:
            _cache["addresses"] = _read_addresses()
            _cache["at"] = now
        return _cache["addresses"]


def ipv4_addresses() -> list[str]:
    """This Mac's IPv4 addresses but 127.0.0.1, in numeric order."""
    found = [address for address in local_addresses()
             if address != "127.0.0.1" and ipaddress.ip_address(address).version == 4]
    return sorted(found, key=ipaddress.IPv4Address)


# NOTE: OS-specific
def host_names() -> list[str]:
    """This computer's host name, <name>.local when the name has no dot (the
    name macOS answers to on the local network), and the full name
    (socket.getfqdn()) when it differs from the name: a Linux server's host
    name is normally the short one, and people reach it at the full one."""
    name = socket.gethostname()
    if not name:
        return []
    names = [name] if "." in name else [name, f"{name}.local"]
    # A name that DNS cannot encode (a part longer than 63 characters, or an
    # empty part) has no full name; host names do not depend on letter case
    try:
        full = socket.getfqdn(name)
    except (UnicodeError, ValueError, OSError):
        full = ""
    if full and full.lower() not in (known.lower() for known in names):
        names.append(full)
    return names
