"""Ending the launcher from a request (the Settings page's Restart).

request_exit() returns at once, so the request that asked can answer; a
thread then stops the poller and ends the process with the status.
start_launcher2() runs the launcher again after exit status 75.
"""
import logging
import os
import sys
import threading
import time

from .frontend import get_frontend
from .poller import get_poller

logger = logging.getLogger(__name__)

# ends the process at once, whatever thread calls it (sys.exit() would end
# only that thread); tests replace it
_exit = os._exit


def _flush() -> None:
    """Write out what is still buffered: os._exit() does not."""
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.flush()
        except Exception:
            pass


def request_exit(status: int, delay: float = 0.5) -> threading.Thread:
    """In a new daemon thread: wait `delay` seconds (so the answer of the
    request that asked reaches the page), stop the poller, then end the
    process with `status`. Gives the thread."""

    def finish():
        if delay > 0:
            time.sleep(delay)
        try:
            get_poller().stop()
        except Exception:
            logger.exception("The poller did not stop cleanly.")
        try:
            get_frontend().stop()
        except Exception:
            logger.exception("HTTPS (Caddy) did not stop cleanly.")
        _flush()
        _exit(status)

    thread = threading.Thread(target=finish, name="launcher-exit", daemon=True)
    thread.start()
    return thread
