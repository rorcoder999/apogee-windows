#!/usr/bin/env python3
"""
APOGEE entry point, Windows build.

The upstream entry point negotiates with Arduino App Lab and falls back to a
plain server. There is no App Lab here, so that whole branch is gone and this
does one thing: configure logging for a Windows console and serve.

Two Windows-specific problems are handled here rather than being left to
surprise someone:

* **Console encoding.** A Windows console still runs on the ANSI code page
  unless told otherwise, and this project's log lines and data contain
  non-ASCII text -- degree signs, the arrows in the frame descriptions,
  satellite names like `SPUTNIK 40 (RS-17)` transliterated with accents.
  Writing those to a cp1252 stream raises `UnicodeEncodeError` *inside the
  logging handler*, which the logging module swallows and prints as a
  traceback to stderr while dropping the record. The result is a tracker that
  looks like it is failing at random. The streams are reconfigured to UTF-8
  with replacement before any handler is installed.

* **Ctrl+C.** Uvicorn installs its own SIGINT handler and shuts down cleanly,
  but only if it owns the main thread, which is why the server is not started
  on a worker thread the way the App Lab path did.
"""

from __future__ import annotations

import logging
import os
import sys
from pathlib import Path

# Make the package importable whether launched as `python main.py`, as
# `python -m main`, or by the scheduled task from an arbitrary working
# directory.
HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import config  # noqa: E402


def configure_console() -> None:
    """
    Force UTF-8 on stdout/stderr.

    `reconfigure` exists on Python 3.7+ text streams, but the streams are not
    guaranteed to be `TextIOWrapper` -- under a scheduled task with output
    redirected, or when something has already wrapped them, they may not be.
    Failing to set the encoding is not worth crashing over.
    """
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError, OSError):
            pass


def configure_logging() -> None:
    level = os.environ.get("APOGEE_LOG_LEVEL", "INFO").upper()
    handlers: list[logging.Handler] = []

    # Under `pythonw.exe` -- which is what the scheduled task uses, so no
    # console window flashes up at logon -- sys.stdout and sys.stderr are both
    # None. `StreamHandler(None)` falls back to sys.stderr, which is also None,
    # and then raises on the first record. Every log line would be lost and the
    # service would look like it had hung at startup.
    if sys.stdout is not None:
        handlers.append(logging.StreamHandler(sys.stdout))

    # Which is also why a background run needs a file to log to.
    log_path = os.environ.get("APOGEE_LOG_FILE", "").strip()
    if log_path:
        target = Path(log_path).expanduser()
        target.parent.mkdir(parents=True, exist_ok=True)
        handlers.append(logging.FileHandler(target, encoding="utf-8"))

    if not handlers:
        handlers.append(logging.NullHandler())

    logging.basicConfig(
        level=getattr(logging, level, logging.INFO),
        format="%(asctime)s %(levelname)-7s %(name)-18s %(message)s",
        datefmt="%H:%M:%S",
        handlers=handlers,
    )
    # httpx logs every request at INFO; a refresh is ~30 of them.
    logging.getLogger("httpx").setLevel(logging.WARNING)
    logging.getLogger("httpcore").setLevel(logging.WARNING)


def serve() -> None:
    import uvicorn
    config.ensure_dirs()
    log = logging.getLogger("apogee")

    shown = "127.0.0.1" if config.HOST in ("0.0.0.0", "::") else config.HOST
    log.info("APOGEE listening on http://%s:%d", shown, config.PORT)
    if config.HOST == "127.0.0.1":
        log.info("bound to loopback only; run `.\\apogee.ps1 allow-lan` to "
                 "reach it from other machines")
    log.info("data directory: %s", config.DATA_DIR)

    uvicorn.run(
        "server:app",
        host=config.HOST,
        port=config.PORT,
        log_level=os.environ.get("APOGEE_UVICORN_LOG", "warning"),
        access_log=False,
        # A single worker is required: the catalogue and the pass service are
        # in-process singletons holding SQLite handles. Several processes would
        # fight over one database, and on Windows that is a hard lock error
        # rather than the merely-slow contention you get elsewhere.
        workers=1,
    )


def main() -> int:
    configure_console()
    configure_logging()
    try:
        serve()
    except KeyboardInterrupt:
        logging.getLogger("apogee").info("stopped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
