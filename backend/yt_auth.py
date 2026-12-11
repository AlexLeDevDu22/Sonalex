"""YouTube sign-in for yt-dlp: cookies exported from a browser where the account is logged in.

Drop the Netscape-format file at /srv/sonalex/secrets/youtube-cookies.txt (chmod 600); every
yt-dlp call (streaming, downloads, spotdl) picks it up, no restart needed. No file: anonymous.
"""
import os
from pathlib import Path

COOKIES = Path(os.environ.get("SONALEX_YT_COOKIES", "/srv/sonalex/secrets/youtube-cookies.txt"))


def cookie_file() -> str | None:
    return str(COOKIES) if COOKIES.is_file() and COOKIES.stat().st_size > 0 else None


def with_cookies(opts: dict) -> dict:
    """yt-dlp options with the YouTube cookies added (when present)."""
    path = cookie_file()
    return {**opts, "cookiefile": path} if path else opts
