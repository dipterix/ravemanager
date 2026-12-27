"""Runs RAVE-launcher.exe, which has windows, for stage check, the tests and ci/test_install.py: on a
Windows desktop that nobody sees, where they read its windows and press their buttons; on this
account's own desktop when this program runs as an administrator (elevated()). Standard library only."""

import ctypes
import os
import re
import time
import winreg
from ctypes import wintypes
from pathlib import Path

from helpers import answer

TITLE = "RAVE"  # of its windows
CLOSE, READ, PRESS, OWNER = 0x0010, 0x000D, 0x00F5, 4  # WM_CLOSE, WM_GETTEXT, BM_CLICK, GW_OWNER
GENERIC_ALL, UNICODE_ENVIRONMENT = 0x10000000, 0x0400
HANDLE, NUMBER, YES, NAME, POINTER = (wintypes.HANDLE, wintypes.DWORD, wintypes.BOOL, wintypes.LPCWSTR, ctypes.c_void_p)
EACH = ctypes.WINFUNCTYPE(YES, HANDLE, wintypes.LPARAM)


class Startup(ctypes.Structure):  # STARTUPINFO
    _fields_ = [("size", NUMBER), ("reserved", NAME), ("desktop", NAME), ("title", NAME), ("numbers", NUMBER * 8),
                ("words", wintypes.WORD * 2), ("pointers", POINTER * 4)]


class Started(ctypes.Structure):  # PROCESS_INFORMATION
    _fields_ = [("process", HANDLE), ("thread", HANDLE), ("process_id", NUMBER), ("thread_id", NUMBER)]


user32, kernel32 = (ctypes.WinDLL(name, use_last_error=True) for name in ("user32", "kernel32"))
for function, result, *arguments in (
        (user32.CreateDesktopW, HANDLE, NAME, POINTER, POINTER, NUMBER, NUMBER, POINTER),
        (user32.GetThreadDesktop, HANDLE, NUMBER), (user32.SetThreadDesktop, YES, HANDLE),
        (user32.CloseDesktop, YES, HANDLE), (user32.EnumDesktopWindows, YES, HANDLE, EACH, wintypes.LPARAM),
        (user32.EnumChildWindows, YES, HANDLE, EACH, wintypes.LPARAM), (user32.IsWindowVisible, YES, HANDLE),
        (user32.GetWindowThreadProcessId, NUMBER, HANDLE, POINTER), (user32.GetWindow, HANDLE, HANDLE, wintypes.UINT),
        (user32.PostMessageW, YES, HANDLE, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM),
        (user32.SendMessageTimeoutW, wintypes.LPARAM, HANDLE, wintypes.UINT, wintypes.WPARAM, POINTER, wintypes.UINT,
         wintypes.UINT, POINTER),
        (kernel32.CreateProcessW, YES, NAME, POINTER, POINTER, POINTER, YES, NUMBER, POINTER, NAME, POINTER, POINTER),
        (kernel32.WaitForSingleObject, NUMBER, HANDLE, NUMBER), (kernel32.TerminateProcess, YES, HANDLE, wintypes.UINT),
        (kernel32.GetExitCodeProcess, YES, HANDLE, POINTER)):
    function.restype, function.argtypes = result, arguments


def text_of(window):
    buffer = ctypes.create_unicode_buffer(1 << 16)
    user32.SendMessageTimeoutW(window, READ, len(buffer), buffer, 2, 3000, None)  # not from one that hangs
    return buffer.value


def elevated():
    """Whether this program runs as an administrator, as every program does on GitHub's runners. The
    web view of a program that an administrator started needs Explorer, which a desktop that a program
    made does not have: Microsoft Edge WebView2 then gives no web view ("Invalid window handle",
    0x80070578; WebView2Feedback issues 2005 and 960 at github.com/MicrosoftEdge)."""
    return bool(ctypes.WinDLL("shell32").IsUserAnAdmin())


class Desktop:
    """A desktop that nobody sees, for a `with` block; with `hidden=False` the one that this program is
    on. Without `hidden` it is the one that nobody sees, but for an administrator (elevated()) the one
    that this program is on. What still runs at the end of the block is killed."""

    def __init__(self, hidden=None):
        if hidden is None:
            hidden = not elevated()
        self.before = self.handle = user32.GetThreadDesktop(kernel32.GetCurrentThreadId())
        self.name, self.started = None, []
        if hidden:
            self.name = f"rave-{os.getpid()}-{time.monotonic_ns()}"
            self.handle = user32.CreateDesktopW(self.name, None, None, 0, GENERIC_ALL, None)
            # Only a thread on the same desktop can speak to a window
            if not self.handle or not user32.SetThreadDesktop(self.handle):
                raise ctypes.WinError(ctypes.get_last_error())

    def __enter__(self):
        return self

    def __exit__(self, *_):
        for window in self.started:
            window.kill()
        if self.name:
            user32.SetThreadDesktop(self.before)
            user32.CloseDesktop(self.handle)

    def start(self, program, variables):
        """Starts RAVE-launcher.exe with these variables. Returns its Window."""
        self.started.append(Window(self, program, variables))
        return self.started[-1]


class Window:
    """RAVE-launcher.exe, which Desktop.start() started."""

    def __init__(self, desktop, program, variables):
        self.desktop = desktop.handle
        self.log = Path(variables["LOCALAPPDATA"], "RAVE", "Logs", "Launcher", "launcher.log")
        self.earlier = self.log.stat().st_size if self.log.exists() else 0
        startup, self.started = Startup(size=ctypes.sizeof(Startup), desktop=desktop.name), Started()
        block = ctypes.create_unicode_buffer("".join(f"{name}={value}\0" for name, value in variables.items()) + "\0")
        if not kernel32.CreateProcessW(str(program), None, None, None, False, UNICODE_ENVIRONMENT, block, None,
                                       ctypes.byref(startup), ctypes.byref(self.started)):
            raise ctypes.WinError(ctypes.get_last_error())

    def kill(self):
        kernel32.TerminateProcess(self.started.process, 1)
        self.status(10)

    def status(self, seconds=0):
        """Its exit status; None when it still runs after so many seconds."""
        status = NUMBER()
        if kernel32.WaitForSingleObject(self.started.process, int(seconds * 1000)):
            return None
        kernel32.GetExitCodeProcess(self.started.process, ctypes.byref(status))
        return status.value

    def windows(self):
        """Its windows that can be seen."""
        found = []

        def each(window, _):
            process = NUMBER()
            user32.GetWindowThreadProcessId(window, ctypes.byref(process))
            if process.value == self.started.process_id and user32.IsWindowVisible(window):
                found.append(window)
            return True

        user32.EnumDesktopWindows(self.desktop, EACH(each), 0)
        return found

    def texts(self):
        """The text of each part of its windows that can be seen, and the part."""
        parts = []
        for window in self.windows():
            user32.EnumChildWindows(window, EACH(lambda part, _: parts.append(part) or True), 0)
        return [(text, part) for part in parts if user32.IsWindowVisible(part) and (text := text_of(part))]

    def shows(self, text):
        return any(text in shown for shown, _ in self.texts())

    def press(self, button):
        """Presses the button with this text."""
        user32.PostMessageW(next(part for text, part in self.texts() if text == button), PRESS, 0, 0)

    def close(self):
        """What the account does with the X of the window."""
        for window in self.windows():
            if text_of(window) == TITLE and not user32.GetWindow(window, OWNER):
                user32.PostMessageW(window, CLOSE, 0, 0)

    def said(self):
        """What this start wrote into the launcher's log."""
        data = self.log.read_bytes()[self.earlier:] if self.log.exists() else b""
        return data.decode("utf-8", "replace").replace("\r\n", "\n")

    def page(self):
        """The address of the page that it shows, or that it showed last; "" for none."""
        return (re.findall(r"^# RAVE-launcher .*: the window shows (\S+)$", self.said(), re.MULTILINE) or [""])[-1]

    def wait(self, test, seconds=60):
        """Waits until `test` gives something, or the program has ended. Returns what it gave last."""
        until = time.monotonic() + seconds
        while not (got := test()) and time.monotonic() < until and self.status() is None:
            time.sleep(0.1)
        return got or test()


def try_window(program, variables, hidden=None):
    """Runs RAVE-launcher.exe until it shows the launcher's page, and closes it: the launcher must end too.
    Returns what was wrong ("" for nothing), and after how many seconds the page was there."""
    started = time.monotonic()
    with Desktop(hidden) as desktop:
        window = desktop.start(program, variables)
        page = window.wait(window.page, 200)
        took = round(time.monotonic() - started)
        shown = [text for text, _ in window.texts()]
        if not page:
            return f"no page after {took} s (exit status {window.status()}); the window shows: {shown}", took
        window.close()
        status = window.status(60)
        if status != 0:
            shown = [text for text, _ in window.texts()]
            return f"60 s after it was closed, its exit status is {status}; the window shows: {shown}", took
    return f"the launcher still answers at {page} after the window was closed" if answer(page) else "", took


def web_view():
    """The version of Microsoft Edge WebView2, which the window shows a page with, on this computer;
    "" for none."""
    client = r"Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"
    for hive, key in ((winreg.HKEY_LOCAL_MACHINE, rf"SOFTWARE\WOW6432Node\{client}"),
                      (winreg.HKEY_CURRENT_USER, rf"Software\{client}")):
        try:
            with winreg.OpenKey(hive, key) as place:
                version = winreg.QueryValueEx(place, "pv")[0]
        except FileNotFoundError:
            continue
        if version.strip("0."):  # 0.0.0.0 for one that was removed
            return version
    return ""
