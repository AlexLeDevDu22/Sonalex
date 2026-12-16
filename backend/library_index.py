"""
library_index.py – Every song on the server, whoever has it: one file, linked into each library.

Each user's tracks.json says which songs are in their library (key: Spotify id, or "dz:<id>" for
Deezer). Before downloading a song for someone, `find_file` looks for it in everybody's: same
Spotify / Deezer id, same ISRC, or same title + artist + duration; `link` then puts it in the new
library as a hard link — no download, no room taken.
"""

import json
import os
import re
import shutil
import threading
import unicodedata
from pathlib import Path

from config import ACCOUNTS_PATH, CONFIG

_lock = threading.Lock()
_tables: dict[str, tuple[float, dict]] = {}  # tracks.json path → (mtime, entries)


def _norm(text: str | None) -> str:
    text = unicodedata.normalize("NFKD", text or "")
    text = "".join(c for c in text if not unicodedata.combining(c)).lower()
    text = re.sub(r"\s*[\(\[][^\)\]]*[\)\]]", "", text)
    text = re.sub(r"\s+-\s+.*$", "", text)
    return re.sub(r"[^a-z0-9]+", "", text)


def signature(title: str | None, artist: str | None) -> str:
    return f"{_norm(title)}|{_norm((artist or '').split(',')[0])}"


def _track_files() -> list[str]:
    try:
        accounts = json.loads(ACCOUNTS_PATH.read_text(encoding="utf8")).get("users", {})
    except (OSError, ValueError):
        accounts = {}
    files = [a["tracks"] for a in accounts.values() if a.get("tracks")]
    return files or [CONFIG.get("PATHS", "TRACKS_JSON")]


def _entries() -> list[tuple[str, dict]]:
    """(key, entry) of every song of every library (tracks.json, reread when it changed)."""
    out = []
    with _lock:
        for path in _track_files():
            try:
                mtime = os.stat(path).st_mtime
            except OSError:
                continue
            cached = _tables.get(path)
            if not cached or cached[0] != mtime:
                try:
                    cached = (mtime, json.loads(Path(path).read_text(encoding="utf8")))
                except (OSError, ValueError):
                    continue
                _tables[path] = cached
            out += list(cached[1].items())
    return out


_index_cache: tuple[tuple, dict] | None = None
_aliases: dict[str, str] = {}  # online key → file of the same song found by title/artist (this process)


def _index() -> dict:
    """by_key / by_isrc / by_sig lookups over every library, rebuilt when a tracks.json changes."""
    global _index_cache
    entries = _entries()
    with _lock:
        stamp = tuple(sorted((p, t[0]) for p, t in _tables.items()))
        if _index_cache and _index_cache[0] == stamp:
            return _index_cache[1]
    by_key, by_isrc, by_sig = {}, {}, {}
    for k, entry in entries:
        path = entry.get("path")
        if not path:
            continue
        by_key.setdefault(k, []).append(path)
        if entry.get("isrc"):
            by_isrc.setdefault(entry["isrc"], []).append(path)
        by_sig.setdefault(signature(entry.get("title"), entry.get("artist")), []).append(
            (entry.get("duration_ms"), path))
    index = {"key": by_key, "isrc": by_isrc, "sig": by_sig}
    with _lock:
        _index_cache = (stamp, index)
    return index


def find_file(key: str | None = None, isrc: str | None = None, title: str | None = None,
              artist: str | None = None, duration_ms: int | None = None, exclude: str | None = None) -> str | None:
    """A file on the server holding this song (None if nobody has it). `exclude`: a path to skip.
    Same Spotify / Deezer id or ISRC first, else same title + main artist (± 3 s)."""
    index = _index()
    for table, value in (("key", key), ("isrc", isrc)):
        for path in index[table].get(value, []) if value else []:
            if path != exclude and os.path.exists(path):
                return path
    if title:
        for known, path in index["sig"].get(signature(title, artist), []):
            if path != exclude and (not duration_ms or not known or abs(known - duration_ms) <= 3000) \
                    and os.path.exists(path):
                return path
    return None


def find_song(key: str, title: str | None = None, artist: str | None = None,
              duration_ms: int | None = None) -> str | None:
    """File of an online song if anyone on the server has it — by its id, or the same song under
    another id (a Deezer version, another album's release) by title + artist + duration. A match
    is remembered, so streaming / saving the key later finds the same file without a lookup."""
    path = find_key(key)
    if path:
        return path
    alias = _aliases.get(key)
    if alias and os.path.exists(alias):
        return alias
    if title:
        path = find_file(title=title, artist=artist, duration_ms=duration_ms)
        if path:
            _aliases[key] = path
            return path
    return None


def key_for_path(path: str) -> str | None:
    """The online key ("sp:<id>" / "dz:<id>") of the song filed at `path` in some library."""
    try:
        target = os.stat(path)
    except OSError:
        return None
    for k, entry in _entries():
        p = entry.get("path")
        if not p:
            continue
        try:
            st = os.stat(p)
        except OSError:
            continue
        if (st.st_dev, st.st_ino) == (target.st_dev, target.st_ino):
            return k if k.startswith(("sp:", "dz:")) else f"sp:{k}"
    return None


def find_key(key: str) -> str | None:
    """File of an online song key ("sp:<id>" / "dz:<id>") if someone on the server has it."""
    index = _index()
    for k in ((key[3:],) if key.startswith("sp:") else (key,) if key.startswith("dz:") else ()):
        for path in index["key"].get(k, []):
            if os.path.exists(path):
                return path
    return None


def link(source: str, destination: str) -> None:
    """`destination` becomes the same file as `source` (its lyrics too), without taking room."""
    os.makedirs(os.path.dirname(destination), exist_ok=True)
    pairs = [(source, destination)] + [(str(Path(source).with_suffix(e)), str(Path(destination).with_suffix(e)))
                                       for e in (".lrc", ".txt")]
    for src, dst in pairs:
        if not os.path.exists(src) or os.path.exists(dst):
            continue
        try:
            os.link(src, dst)
        except OSError:  # another disk: a copy then
            shutil.copy2(src, dst)
    # Album / artist pictures for Jellyfin, if the folder doesn't have them yet.
    for name, src_dir, dst_dir in (("cover.jpg", Path(source).parent, Path(destination).parent),
                                   ("artist.jpg", Path(source).parent.parent, Path(destination).parent.parent)):
        if (src_dir / name).exists() and not (dst_dir / name).exists():
            try:
                os.link(src_dir / name, dst_dir / name)
            except OSError:
                shutil.copy2(src_dir / name, dst_dir / name)
