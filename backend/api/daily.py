"""
daily.py – "Artiste du jour" and "À découvrir" for the home screen.

- Artist of the day: any artist with at least one downloaded song (main or featured). The same all
  day, and not picked again for a year (or, if there are fewer artists than days, the one not seen
  for the longest time). Shown with its public (online) page, so it plays songs not downloaded too.
- To discover: an artist close to the artist of the day (same scene / style, from Last.fm and
  Deezer "similar artists": Spotify removed its own) with none of its songs in the library, and
  not suggested in the last year.

Picks are stored in <data dir>/daily_artists.json, so restarts don't change them.
"""

import json
import random
import threading
from datetime import date, timedelta
from pathlib import Path

import requests

from . import catalog
from .common import DATA_DIR, LASTFM_API_KEY, normalize

STATE = DATA_DIR / "daily_artists.json"
_lock = threading.Lock()


def _load() -> dict:
    try:
        return json.loads(STATE.read_text(encoding="utf8"))
    except (FileNotFoundError, ValueError):
        return {"days": {}}


def _save(state: dict):
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, ensure_ascii=False, indent=1), encoding="utf8")
    tmp.replace(STATE)


def _library_artists(user_headers: dict | None = None, user_id: str | None = None) -> dict[str, str]:
    """normalized name → display name, for every artist in the user's library.

    Per-user and robust: reads the user's own Jellyfin library (`/Artists`), so it works whatever
    the process-level paths are. Falls back to the downloaded songs on disk only if that fails.
    """
    if user_headers and user_id:
        try:
            from .library import jf_request

            r = jf_request("GET", "/Artists", headers=user_headers,
                           params={"userId": user_id, "Recursive": "true", "Limit": 100000})
            if r.ok:
                out: dict[str, str] = {}
                for item in r.json().get("Items", []):
                    name = item.get("Name") or ""
                    if name and normalize(name):
                        out.setdefault(normalize(name), name)
                if out:
                    return out
        except Exception:
            pass

    import local_song

    out = {}
    for s in local_song.all_songs():
        if not s.local_path or not Path(s.local_path).exists():
            continue
        for name in [s.artist] + (s.featured_artists or []):
            if name and normalize(name):
                out.setdefault(normalize(name), name)
    return out


def _days(state: dict, user_id: str | None) -> dict:
    """The per-user `date → pick` map, created on first use (anonymous → '_')."""
    uid = user_id or "_"
    return state.setdefault("users", {}).setdefault(uid, {}).setdefault("days", {})


def _recent(days_map: dict, key: str, today: date, within: int = 365) -> dict[str, str]:
    """normalized name → last date it was picked (for `key`), within `within` days."""
    since = (today - timedelta(days=within)).isoformat()
    seen = {}
    for day, pick in days_map.items():
        if day >= since and pick.get(key):
            seen[normalize(pick[key]["name"])] = day
    return seen


def _similar_names(name: str) -> list[str]:
    """Artists of the same style, best first: Last.fm and Deezer merged by rank."""
    lists = []
    if LASTFM_API_KEY:
        try:
            r = requests.get("https://ws.audioscrobbler.com/2.0/", timeout=10, params={
                "method": "artist.getSimilar", "artist": name, "api_key": LASTFM_API_KEY,
                "format": "json", "limit": 40, "autocorrect": 1})
            lists.append([a["name"] for a in r.json().get("similarartists", {}).get("artist", [])])
        except Exception:
            pass
    try:
        dz = catalog.dz_artist_id(name)
        if dz:
            lists.append([a["name"] for a in catalog.dz_get(f"/artist/{dz}/related", {"limit": 40}).get("data", [])])
    except Exception:
        pass
    score: dict[str, float] = {}
    display: dict[str, str] = {}
    for names in lists:
        for rank, n in enumerate(names):
            k = normalize(n)
            display.setdefault(k, n)
            score[k] = score.get(k, 0) + 1 / (rank + 3)  # in both lists → first
    return [display[k] for k in sorted(score, key=score.get, reverse=True)]


def _spotify_artist(name: str) -> dict | None:
    try:
        sid = catalog.resolve_artist_id(f"name:{name}")
        return catalog.norm_sp_artist(catalog.sp_get(f"/artists/{sid}")) if sid else None
    except Exception:
        return None


def _favorite_artists(user_headers: dict | None, user_id: str | None, library: dict[str, str]) -> set[str]:
    """Normalized names of the artists in the user's favorites, kept to those in `library`."""
    if not user_headers or not user_id:
        return set()
    try:
        from .library import jf_request

        r = jf_request("GET", "/Items", headers=user_headers, params={
            "userId": user_id, "Recursive": "true", "IncludeItemTypes": "Audio",
            "Filters": "IsFavorite", "Fields": "ArtistItems", "Limit": 5000})
        out = set()
        for item in (r.json().get("Items", []) if r.ok else []):
            for a in item.get("ArtistItems") or []:
                k = normalize(a.get("Name") or "")
                if k and k in library:
                    out.add(k)
        return out
    except Exception:
        return set()


def _pick_artist(days_map: dict, today: date, library: dict[str, str], prefer: set[str] | None = None) -> dict | None:
    recent = _recent(days_map, "artist", today)
    fresh = [k for k in library if k not in recent]
    rng = random.Random(today.isoformat())
    # Favourite artists first (what Alex actually loves), then the rest of the library, then — if every
    # artist has been shown within the year — the one not seen for the longest time.
    prefer = prefer or set()
    fresh_fav = [k for k in fresh if k in prefer]
    pools: list[list[str]] = []
    if fresh_fav:
        pools.append(rng.sample(fresh_fav, len(fresh_fav)))
    if fresh:
        pools.append(rng.sample(fresh, len(fresh)))
    pools.append(sorted(library, key=lambda k: recent.get(k, "")))
    seen: set[str] = set()
    candidates = [k for pool in pools for k in pool if not (k in seen or seen.add(k))]
    for k in candidates[:25]:
        artist = _spotify_artist(library[k])
        if artist and normalize(artist["name"]) == k:
            return artist
    return None


def _pick_discover(days_map: dict, today: date, seed: dict, library: dict[str, str]) -> dict | None:
    recent = _recent(days_map, "discover", today)
    known = set(library) | {normalize(seed["name"])}
    names = [n for n in _similar_names(seed["name"]) if normalize(n) not in known]
    fresh = [n for n in names if normalize(n) not in recent] or names
    # A bit of variety among the closest ones, still deterministic for the day.
    pool = fresh[:6]
    random.Random(today.isoformat() + "discover").shuffle(pool)
    for n in pool + fresh[6:15]:
        artist = _spotify_artist(n)
        if artist and normalize(artist["name"]) not in known:
            return artist
    return None


def today_picks(user_id: str | None = None, user_headers: dict | None = None) -> dict:
    today = date.today()
    with _lock:
        state = _load()
        days_map = _days(state, user_id)
        pick = days_map.get(today.isoformat())
        if pick and pick.get("artist") and pick.get("discover"):
            return {"date": today.isoformat(), **pick}
        library = _library_artists(user_headers, user_id)
        favorites = _favorite_artists(user_headers, user_id, library)
        pick = pick or {}
        if not pick.get("artist"):
            pick["artist"] = _pick_artist(days_map, today, library, prefer=favorites)
        if pick.get("artist") and not pick.get("discover"):
            pick["discover"] = _pick_discover(days_map, today, pick["artist"], library)
            pick["because"] = pick["artist"]["name"]
        if pick.get("artist"):
            days_map[today.isoformat()] = pick
            # Keep two years of history (per user).
            cutoff = (today - timedelta(days=730)).isoformat()
            stale = [d for d in days_map if d < cutoff]
            for d in stale:
                del days_map[d]
            _save(state)
        return {"date": today.isoformat(), **pick}
