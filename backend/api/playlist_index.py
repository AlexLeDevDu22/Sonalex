"""
playlist_index.py – What the apps need to know about a user's playlists, fast.

  - When each playlist was last used — a song of it listened to, a song added to it — on any of
    the user's devices (`plays.db`, table `playlist_use`): "Add to a Playlist" lists the recent
    ones first on the iPhone, the Mac, Android and the web alike.
  - Suggestions when a song is added to the favorites: the playlists that already hold most of
    its main artist's songs ("Add to Rap FR?"). The apps ask ahead (when the song starts playing),
    so the question pops up at once.

Playlist contents are cached per playlist (30 min: Jellyfin takes ~2 s per big playlist on the
Pi), dropped when a song is added through the server, and fetched ahead when the app opens
(`warm`, called by GET /api/me/playlists/recent).
"""

import threading
import time
from concurrent.futures import ThreadPoolExecutor

from .common import TTLCache
from .library import jf_request
from .playlist_guard import file_key
from .social import _db, _lock

_contents = TTLCache(ttl=1800, max_items=600)   # (user id, playlist id) → [(item id, file key)]
_suggestions = TTLCache(ttl=300, max_items=500)  # (user id, item id) → answer
LISTEN_LATER = "Listen Later"


def init():
    with _lock, _db() as con:
        con.execute("""CREATE TABLE IF NOT EXISTS playlist_use (
                           user_id TEXT NOT NULL, playlist_id TEXT NOT NULL, at REAL NOT NULL,
                           PRIMARY KEY (user_id, playlist_id))""")


def used(user_id: str, playlist_id: str | None, at: float | None = None):
    """A song of this playlist was played, or one was added to it."""
    if not playlist_id or not user_id:
        return
    pid = playlist_id.replace("-", "").lower()
    with _lock, _db() as con:
        con.execute("INSERT INTO playlist_use (user_id, playlist_id, at) VALUES (?,?,?) "
                    "ON CONFLICT(user_id, playlist_id) DO UPDATE SET at = MAX(at, excluded.at)",
                    (user_id, pid, float(at or time.time())))


def changed(user_id: str, playlist_id: str):
    """Songs were added: its cached contents and the suggestions are stale."""
    pid = playlist_id.replace("-", "").lower()
    _contents.pop((user_id, pid), None)
    _suggestions.clear()


def recent(user_id: str) -> dict[str, float]:
    with _db() as con:
        try:
            rows = con.execute("SELECT playlist_id, at FROM playlist_use WHERE user_id = ?", (user_id,)).fetchall()
        except Exception:
            return {}
    return {r["playlist_id"]: r["at"] for r in rows}


def _playlists(headers: dict, user_id: str) -> list[dict]:
    r = jf_request("GET", "/Items", headers=headers,
                   params={"userId": user_id, "IncludeItemTypes": "Playlist", "Recursive": "true"})
    return r.json().get("Items", []) if r.ok else []


def _read_only(user_id: str) -> set[str]:
    """Playlists shared with this user without the right to edit them."""
    from .community import _shares_load, _shares_lock
    with _shares_lock:
        reg = _shares_load()
    out = set()
    for pid, entry in reg.items():
        share = (entry.get("users") or {}).get(user_id)
        if share and entry.get("owner") != user_id and not share.get("canEdit"):
            out.add(pid.replace("-", "").lower())
    return out


def _content(pid: str, headers: dict, user_id: str) -> list[tuple]:
    key = (user_id, pid)
    hit = _contents.get(key)
    if hit is not None:
        return hit
    try:
        r = jf_request("GET", f"/Playlists/{pid}/Items", headers=headers,
                       params={"userId": user_id, "Fields": "Path", "EnableImages": "false",
                               "EnableUserData": "false"})
        r.raise_for_status()
        items = r.json().get("Items", [])
    except Exception:
        return []
    out = [(it["Id"], file_key(it.get("Path"))) for it in items]
    _contents.set(key, out)
    return out


def containing(item_id: str, headers: dict, user_id: str) -> list[str]:
    """The user's playlists that already have this song (or a copy of its file), from the cache."""
    r = jf_request("GET", f"/Items/{item_id}", headers=headers, params={"userId": user_id, "Fields": "Path"})
    key = file_key(r.json().get("Path")) if r.ok else None
    lists = _playlists(headers, user_id)

    def has(p):
        pid = p["Id"].replace("-", "").lower()
        found = lambda: any(i == item_id or (key and k == key) for i, k in _content(pid, headers, user_id))
        if not found():
            return False  # songs are added through the server, which drops the cached contents
        # Removals go straight to Jellyfin: check again before saying "already added".
        _contents.pop((user_id, pid), None)
        return found()

    with ThreadPoolExecutor(8) as pool:
        flags = list(pool.map(has, lists))
    return [p["Id"] for p, f in zip(lists, flags) if f]


_warming: set[str] = set()


def warm(headers: dict, user_id: str):
    """Fetch the contents of every playlist of this user ahead, in the background."""
    if user_id in _warming:
        return

    def run():
        try:
            with ThreadPoolExecutor(4) as pool:
                list(pool.map(lambda p: _content(p["Id"].replace("-", "").lower(), headers, user_id),
                              _playlists(headers, user_id)))
        finally:
            _warming.discard(user_id)

    _warming.add(user_id)
    threading.Thread(target=run, daemon=True).start()


def suggestions(item_id: str, headers: dict, user_id: str) -> dict:
    """The playlists (editable, not already holding this song) where most of the song's main
    artist's other songs are: {artist, playlists: [{id, name, count, total}]}."""
    key = (user_id, item_id)
    hit = _suggestions.get(key)
    if hit is not None:
        return hit
    r = jf_request("GET", f"/Items/{item_id}", headers=headers, params={"userId": user_id, "Fields": "Path"})
    if not r.ok:
        return {"artist": None, "playlists": []}
    song = r.json()
    artist = (song.get("ArtistItems") or song.get("AlbumArtists") or [None])[0]
    if not artist or not artist.get("Id"):
        return {"artist": None, "playlists": []}
    r = jf_request("GET", "/Items", headers=headers,
                   params={"userId": user_id, "ArtistIds": artist["Id"], "IncludeItemTypes": "Audio",
                           "Recursive": "true", "Fields": "Path", "Limit": "400"})
    songs = r.json().get("Items", []) if r.ok else []
    this_key = file_key(song.get("Path"))
    others = {}
    for s in songs:
        k = file_key(s.get("Path"))
        if s["Id"] == item_id or (k and k == this_key):
            continue
        others[s["Id"]] = k
    answer = {"artist": {"id": artist["Id"], "name": artist.get("Name")}, "playlists": []}
    if len(others) < 2:
        _suggestions.set(key, answer)
        return answer
    other_ids = set(others)
    other_keys = {k for k in others.values() if k}
    skip = _read_only(user_id)
    lists = [p for p in _playlists(headers, user_id)
             if p.get("Name") != LISTEN_LATER and p["Id"].replace("-", "").lower() not in skip]

    def score(p):
        pid = p["Id"].replace("-", "").lower()
        content = _content(pid, headers, user_id)
        has_song = any(i == item_id or (k and k == this_key) for i, k in content)
        if has_song:
            return None
        seen, count = set(), 0
        for i, k in content:
            mark = k or i
            if mark in seen:
                continue
            if i in other_ids or (k and k in other_keys):
                seen.add(mark)
                count += 1
        return {"id": p["Id"], "name": p.get("Name") or "", "count": count, "total": len(others)}

    with ThreadPoolExecutor(8) as pool:
        scored = [s for s in pool.map(score, lists) if s]
    # "Most of their songs": at least half of the artist's other songs, and at least 2 of them.
    good = [s for s in scored if s["count"] >= 2 and s["count"] * 2 >= s["total"]]
    good.sort(key=lambda s: (-s["count"], s["name"]))
    answer["playlists"] = good[:3]
    _suggestions.set(key, answer)
    return answer
