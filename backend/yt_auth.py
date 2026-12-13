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
