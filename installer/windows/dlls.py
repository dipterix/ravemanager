"""Which DLLs do the programs and DLLs of the build ask Windows for? One that neither RAVE
brings nor Windows has works on the computer that builds, which got it from other software
(Visual Studio's vcruntime140.dll, say), and fails on others. Standard library only."""

import ctypes
import os
import struct
from ctypes import wintypes
from functools import lru_cache

SYSTEM = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32")


def imported(path):
    """The names of the DLLs that the program or DLL at `path` imports, in lower case; none
    for a file that is neither."""
    with open(path, "rb") as file:
        data = file.read()
    if data[:2] != b"MZ":
        return set()
    header = struct.unpack_from("<I", data, 0x3C)[0]
    if data[header:header + 4] != b"PE\0\0":
        return set()
    sections, size = struct.unpack_from("<H12xH", data, header + 6)
    optional = header + 24
    # The data directories come after the fields of a 64-bit program, or a 32-bit one
    directories = optional + (112 if struct.unpack_from("<H", data, optional)[0] == 0x20B else 96)
    places = [struct.unpack_from("<4I", data, optional + size + 40 * index + 8) for index in range(sections)]

    def offset(address):
        return next((address - start + raw for virtual, start, length, raw in places
                     if start <= address < start + max(virtual, length)), None)

    names = set()
    # Imports, and those that load at their first use: a table of entries, each with the
    # address of a name, up to an empty one
    for index, entry, field in ((1, 20, 12), (13, 32, 4)):
        address = struct.unpack_from("<I", data, directories + 8 * index)[0]
        at = offset(address) if address else None
        while at and (name := struct.unpack_from("<I", data, at + field)[0]):
            start = offset(name)
            names.add(data[start:data.index(b"\0", start)].decode("ascii", "replace").lower())
            at += entry
    return names


def product_name(path):
    """The product that a program or DLL says it belongs to, or ""."""
    version = ctypes.WinDLL("version")
    size = version.GetFileVersionInfoSizeW(path, None)
    data, value, length = ctypes.create_string_buffer(size or 1), ctypes.c_void_p(), wintypes.UINT()
    if not size or not version.GetFileVersionInfoW(path, 0, size, data):
        return ""
    if not version.VerQueryValueW(data, r"\VarFileInfo\Translation", ctypes.byref(value), ctypes.byref(length)):
        return ""
    language = "%04x%04x" % struct.unpack("<HH", ctypes.string_at(value, 4))
    if not version.VerQueryValueW(data, rf"\StringFileInfo\{language}\ProductName", ctypes.byref(value),
                                  ctypes.byref(length)):
        return ""
    return ctypes.wstring_at(value, length.value).rstrip("\0")


@lru_cache(maxsize=None)
def in_windows(name):
    """Whether every Windows has the DLL `name`: one in System32 that is a part of Windows, not
    of other software."""
    product = product_name(os.path.join(SYSTEM, name))
    return name.startswith(("api-ms-win-", "ext-ms-")) or "Windows" in product or product == "Internet Explorer"


def missing_dlls(folder, also=()):
    """The programs and DLLs below `folder` with the DLLs they lack: those that are neither next
    to them, nor in the folders `also`, nor in Windows. As {path: [names]}, and how many it read."""
    shared = {name.lower() for place in also if os.path.isdir(place) for name in os.listdir(place)}
    lacking, count = {}, 0
    for place, _, files in os.walk(folder):
        beside = {name.lower() for name in files}
        for name in files:
            if name.lower().endswith((".exe", ".dll", ".pyd", ".node")):
                path = os.path.join(place, name)
                lacks = sorted(dll for dll in imported(path) - beside - shared if not in_windows(dll))
                count += 1
                if lacks:
                    lacking[path] = lacks
    return lacking, count
