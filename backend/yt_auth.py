"""YouTube sign-in for yt-dlp: cookies exported from a browser where the account is logged in.

Drop the Netscape-format file at /srv/sonalex/secrets/youtube-cookies.txt (chmod 600); every
yt-dlp call (streaming, downloads, spotdl) picks it up, no restart needed. No file: anonymous.
"""
import os
import sys
from pathlib import Path

COOKIES = Path(os.environ.get("SONALEX_YT_COOKIES", "/srv/sonalex/secrets/youtube-cookies.txt"))


# yt-dlp rewrites its cookie file after each call (rotated cookies, or a logged-out session).
# It works on a copy, so the file you uploaded stays intact; a newer upload replaces the copy.
WORKING = COOKIES.with_name("youtube-cookies.work.txt")
LOGIN = ("SAPISID", "LOGIN_INFO")


def _logged_in(path: Path) -> bool:
    try:
        names = {line.split("\t")[5] for line in path.read_text().splitlines()
                 if line and not line.startswith("#") and line.count("\t") >= 6}
    except OSError:
        return False
    return any(n in names for n in LOGIN)


def cookie_file() -> str | None:
    if not (COOKIES.is_file() and COOKIES.stat().st_size > 0):
        return None
    try:
        stale = not WORKING.is_file() or WORKING.stat().st_mtime < COOKIES.stat().st_mtime \
            or not _logged_in(WORKING)
        if stale:
            WORKING.write_bytes(COOKIES.read_bytes())
            os.chmod(WORKING, 0o600)
            os.utime(WORKING)
        return str(WORKING)
    except OSError:
        return str(COOKIES)


def status() -> str:
    """For logs and the admin: 'none', 'logged-in' or 'logged-out' (cookies need re-exporting)."""
    if not COOKIES.is_file():
        return "none"
    return "logged-in" if _logged_in(Path(cookie_file() or COOKIES)) else "logged-out"


# YouTube's audio links need a JavaScript challenge solved; yt-dlp wants Deno for that (the
# system's Node is too old). Deno comes from the "deno" PyPI package, in this venv.
DENO = Path(sys.executable).parent / "deno"


def with_cookies(opts: dict) -> dict:
    """yt-dlp options with the YouTube cookies (when present) and the JS runtime added."""
    extra = {}
    if DENO.is_file():
        extra["js_runtimes"] = {"deno": {"path": str(DENO)}}
    path = cookie_file()
    if path:
        extra["cookiefile"] = path
    return {**opts, **extra}


# --- Going easy on YouTube ---------------------------------------------------------------------
# When YouTube asks to "confirm you're not a bot", every further request makes it worse: stop
# asking for a while (all processes share the mark), and space out background downloads.
import fcntl
import time

_STATE = COOKIES.parent.parent / "temp"
BLOCK_FILE = _STATE / "youtube-blocked-until"
PACE_FILE = _STATE / "youtube-last-download"
BLOCK_SECONDS = 20 * 60
DOWNLOAD_SPACING = 20  # seconds between two background downloads


class YouTubeBlocked(RuntimeError):
    pass


def is_bot_check(error) -> bool:
    text = str(error)
    return "not a bot" in text or "Sign in to confirm" in text


def mark_blocked() -> None:
    try:
        _STATE.mkdir(parents=True, exist_ok=True)
        BLOCK_FILE.write_text(str(time.time() + BLOCK_SECONDS))
        print(f"[youtube] bot check: pausing YouTube requests for {BLOCK_SECONDS // 60} min")
    except OSError:
        pass


def check() -> None:
    """Raise right away (no request) while YouTube is in its "not a bot" mood."""
    try:
        until = float(BLOCK_FILE.read_text())
    except (OSError, ValueError):
        return
    if time.time() < until:
        raise YouTubeBlocked(f"YouTube is blocking this server for now (retry in {int(until - time.time()) // 60 + 1} min)")


def pace() -> None:
    """Background downloads: at most one every DOWNLOAD_SPACING seconds, across processes."""
    try:
        _STATE.mkdir(parents=True, exist_ok=True)
        with open(PACE_FILE, "a+") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            f.seek(0)
            try:
                last = float(f.read() or 0)
            except ValueError:
                last = 0.0
            wait = last + DOWNLOAD_SPACING - time.time()
            if wait > 0:
                time.sleep(wait)
            f.seek(0)
            f.truncate()
            f.write(str(time.time()))
    except OSError:
        pass
