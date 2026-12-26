"""Reading a log file from an offset (the terminal panel's reader). Lines that
end in CR LF, as programs write them on Windows, are given with LF alone."""
import os


def read_log(path, offset=0, max_bytes=262144):
    """(text, next offset, reset): what `path` holds from byte `offset` on, at
    most `max_bytes` of it. A file shorter than `offset` is read from its
    start and reset is True. A first read (offset 0) of a longer file starts
    `max_bytes` before its end, after the first newline there. A UTF-8
    character or a CR LF cut at the end waits for the next read. A missing
    file is empty."""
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
    if keep > start and data[keep - 1:keep] == b"\r":
        keep -= 1
    used = data[start:keep].replace(b"\x00", b"?")
    # Bytes that are not UTF-8 show as "?", so the page always gets text
    text = used.decode("utf-8", errors="replace").replace("\ufffd", "?")
    return text.replace("\r\n", "\n"), offset + keep, reset


def tail_log(path, max_lines=1000, max_bytes=262144):
    """(text, line_count, truncated): the most recent `max_lines` lines of
    `path` (reading at most `max_bytes` from the end). Never raises on a
    missing or unreadable file."""
    max_lines = max(1, min(int(max_lines), 1000))
    max_bytes = max(1024, int(max_bytes))
    try:
        size = os.path.getsize(path)
    except (OSError, TypeError, ValueError):
        return "", 0, False
    if size <= 0:
        return "", 0, False
    truncated = size > max_bytes
    offset = max(0, size - max_bytes)
    try:
        with open(path, "rb") as handle:
            handle.seek(offset)
            data = handle.read(size - offset)
    except OSError:
        return "", 0, False
    if truncated:
        newline = data.find(b"\n")
        if newline >= 0:
            data = data[newline + 1:]
    used = data.replace(b"\x00", b"?")
    text = used.decode("utf-8", errors="replace").replace("\ufffd", "?").replace("\r\n", "\n")
    lines = text.splitlines(keepends=True)
    if len(lines) > max_lines:
        lines = lines[-max_lines:]
        truncated = True
    return "".join(lines), len(lines), truncated
