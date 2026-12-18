"""Reading a log file from an offset (the terminal panel's reader)."""
import os


def read_log(path, offset=0, max_bytes=262144):
    """(text, next offset, reset): what `path` holds from byte `offset` on, at
    most `max_bytes` of it. A file shorter than `offset` is read from its
    start and reset is True. A first read (offset 0) of a longer file starts
    `max_bytes` before its end, after the first newline there. A UTF-8
    character cut at the end waits for the next read. A missing file is
    empty."""
    offset = int(offset)
    try:
        size = os.path.getsize(path)
    except (OSError, TypeError, ValueError):
        return "", offset, False
    reset = size < offset
    if reset:
        offset = 0
    skip_line = False
    if offset == 0 and size > max_bytes:
        offset = size - max_bytes
        skip_line = True
    n = min(size - offset, max_bytes)
    if n <= 0:
        return "", offset, reset
    try:
        with open(path, "rb") as handle:
            handle.seek(offset)
            data = handle.read(n)
    except OSError:
        return "", offset, False
    start = 0
    if skip_line:
        newline = data.find(b"\n")
        start = newline + 1 if newline >= 0 else len(data)
    keep = len(data)
    # A UTF-8 character cut at the end: leave its bytes for the next read
    for i in range(keep - 1, max(start, keep - 4) - 1, -1):
        value = data[i]
        if value < 0x80:
            break
        if value >= 0xC0:
            need = 4 if value >= 0xF0 else 3 if value >= 0xE0 else 2
            if keep - i < need:
                keep = i
            break
    used = data[start:keep].replace(b"\x00", b"?")
    # Bytes that are not UTF-8 show as "?", so the page always gets text
    text = used.decode("utf-8", errors="replace").replace("\ufffd", "?")
    return text, offset + keep, reset
