"""YouTube sign-in for yt-dlp: cookies exported from a browser where the account is logged in.

Drop the Netscape-format file at /srv/sonalex/secrets/youtube-cookies.txt (chmod 600); every
yt-dlp call (streaming, downloads, spotdl) picks it up, no restart needed. No file: anonymous.
"""
import os
import sys
from pathlib import Path

COOKIES = Path(os.environ.get("SONALEX_YT_COOKIES", "/srv/sonalex/secrets/youtube-cookies.txt"))


def cookie_file() -> str | None:
    return str(COOKIES) if COOKIES.is_file() and COOKIES.stat().st_size > 0 else None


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
