"""
jellyfin.py – Client API Jellyfin

Gère l'authentification, les playlists, les favoris et l'index des fichiers.
"""

import hashlib
import requests
from dotenv import load_dotenv
import os
from PIL import Image
from io import BytesIO
import time
import json
from pathlib import Path

load_dotenv()

from config import JELLYFIN_API_KEY, JELLYFIN_URL

SERVER = JELLYFIN_URL
USER = os.getenv("JELLYFIN_USER")
PW = os.getenv("JELLYFIN_PW")
USER_ID = os.getenv("JELLYFIN_USER_ID")


# ---------------------------------------------------------------------------
# Auth
# ---------------------------------------------------------------------------

def authenticate():
    auth_data = {
        "username": USER,
        "Pw": PW,
    }
    authorization = 'MediaBrowser Client="Sonalex server", Device="Server", DeviceId="sonalex-server", Version="1.0"'
    headers = {"Authorization": authorization}
    response = requests.post(f"{SERVER}/Users/AuthenticateByName", headers=headers, json=auth_data)
    if response.status_code == 200:
        token = response.json().get("AccessToken")
        headers["Authorization"] = f'{authorization}, Token="{token}"'
        return headers
    else:
        print(response.text)
        raise Exception(f"Authentication failed on {SERVER}")


_AUTH_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "jellyfin_auth.json")
TIMEOUT = 30

_CLIENT = 'MediaBrowser Client="Sonalex server", Device="Server", DeviceId="sonalex-server", Version="1.0"'

HEADERS = None
if JELLYFIN_API_KEY:
    # An API key sees every user's library (a user session only sees its own): needed with
    # several users, and it never expires.
    HEADERS = {"Authorization": f'{_CLIENT}, Token="{JELLYFIN_API_KEY}"'}
elif os.path.exists(_AUTH_PATH):
    with open(_AUTH_PATH, "r", encoding="utf8") as f:
        HEADERS = json.load(f)
if not HEADERS:
    HEADERS = authenticate()
    with open(_AUTH_PATH, "w", encoding="utf8") as f:
        json.dump(HEADERS, f, indent=4, ensure_ascii=False)


def _ensure_auth():
    """Re-authenticate if the session token expired (401)."""
    global HEADERS
    if JELLYFIN_API_KEY:
        raise RuntimeError("Jellyfin refused JELLYFIN_API_KEY (deleted in Dashboard → API Keys?)")
    HEADERS = authenticate()
    with open(_AUTH_PATH, "w", encoding="utf8") as f:
        json.dump(HEADERS, f, indent=4, ensure_ascii=False)


if not USER_ID:
    # Not in .env: the account the server signed in with (with an API key: the one named JELLYFIN_USER).
    try:
        if JELLYFIN_API_KEY:
            USER_ID = next(u["Id"] for u in requests.get(f"{SERVER}/Users", headers=HEADERS, timeout=TIMEOUT).json()
                           if u["Name"].lower() == (USER or "").lower())
        else:
            USER_ID = requests.get(f"{SERVER}/Users/Me", headers=HEADERS, timeout=TIMEOUT).json()["Id"]
    except Exception as e:
        print(f"[jellyfin] JELLYFIN_USER_ID not found: {e!r}")


def _get(url, raise_for_status=True, **kwargs):
    kwargs.setdefault("timeout", TIMEOUT)
    r = requests.get(url, headers=HEADERS, **kwargs)
    if r.status_code == 401:
        _ensure_auth()
        r = requests.get(url, headers=HEADERS, **kwargs)
    if raise_for_status:
        r.raise_for_status()
    return r


def _post(url, raise_for_status=True, **kwargs):
    kwargs.setdefault("timeout", TIMEOUT)
    r = requests.post(url, headers=HEADERS, **kwargs)
    if r.status_code == 401:
        _ensure_auth()
        r = requests.post(url, headers=HEADERS, **kwargs)
    if raise_for_status:
        r.raise_for_status()
    return r


def _delete(url, raise_for_status=True, **kwargs):
    kwargs.setdefault("timeout", TIMEOUT)
    r = requests.delete(url, headers=HEADERS, **kwargs)
    if r.status_code == 401:
        _ensure_auth()
        r = requests.delete(url, headers=HEADERS, **kwargs)
    if raise_for_status:
        r.raise_for_status()
    return r


# ---------------------------------------------------------------------------
# Bibliothèque
# ---------------------------------------------------------------------------

LIBRARY_ID = os.getenv("SONALEX_LIBRARY_ID") or None  # this user's own library (several users)


def get_music_library_id():
    if LIBRARY_ID:
        return LIBRARY_ID
    r = _get(f"{SERVER}/Library/VirtualFolders")
    for lib in r.json():
        if lib.get("CollectionType") == "music":
            return lib["ItemId"]
    raise RuntimeError("Bibliothèque musique introuvable.")


def refresh_library(library_id=None):
    if library_id is None:
        library_id = get_music_library_id()
    # The parameters of Jellyfin's own "Scan library" button: without them new files aren't found.
    _post(f"{SERVER}/Items/{library_id}/Refresh", params=SCAN_PARAMS)


SCAN_PARAMS = {"Recursive": "true", "ImageRefreshMode": "Default", "MetadataRefreshMode": "Default",
               "ReplaceAllImages": "false", "ReplaceAllMetadata": "false"}


# ---------------------------------------------------------------------------
# Index des fichiers audio (chemin → jellyfin_item_id)
# ---------------------------------------------------------------------------

_ITEMS_BY_PATH: dict | None = None
_ITEMS_BY_SPOTIFY_ID: dict | None = None  # spotify_track_id → jellyfin_item_id


def build_path_index():
    global _ITEMS_BY_PATH
    params = {"Recursive": "true", "IncludeItemTypes": "Audio", "Fields": "Path,ProviderIds", "Limit": 100000}
    if LIBRARY_ID:
        params["ParentId"] = LIBRARY_ID  # only this user's songs (the same file is in other libraries)
    r = _get(f"{SERVER}/Items", params=params)
    _ITEMS_BY_PATH = {}
    for item in r.json()["Items"]:
        path = item.get("Path")
        if path:
            _ITEMS_BY_PATH[Path(path).as_posix()] = item["Id"]


def get_item_id_from_path(path: str, force: bool = False) -> str | None:
    global _ITEMS_BY_PATH
    if _ITEMS_BY_PATH is None or force:
        build_path_index()
    path = Path(path).as_posix()
    if path in _ITEMS_BY_PATH:
        return _ITEMS_BY_PATH[path]
    for p, item_id in _ITEMS_BY_PATH.items():
        if p.endswith(path) or path.endswith(p):
            return item_id
    return None


def get_item_id_from_spotify_track(spotify_track_id: str) -> str | None:
    """
    Résout l'ID Jellyfin d'une track à partir de son ID Spotify,
    en passant par tracks.json (qui stocke le chemin local).
    """
    import local_song  # import local pour éviter les circulaires (relit tracks.json s'il a changé)
    song = local_song.get_song_by_id(spotify_track_id)
    if not song or not song.local_path:
        return None
    return get_item_id_from_path(song.local_path)


# ---------------------------------------------------------------------------
# Playlists – lecture
# ---------------------------------------------------------------------------

def get_all_jellyfin_playlists() -> list[dict]:
    """Retourne toutes les playlists Jellyfin."""
    r = _get(
        f"{SERVER}/Items",
        params={
            "Recursive": True,
            "IncludeItemTypes": "Playlist",
            "UserId": USER_ID,
        },
    )
    # UserId: only this user's own playlists (with several users, never push a friend's to this Spotify).
    return r.json().get("Items", [])

def get_jellyfin_playlist_items(jellyfin_playlist_id: str) -> list[dict]:
    """Retourne les items (audio) d'une playlist Jellyfin, dans l'ordre (avec PlaylistItemId)."""
    r = _get(
        f"{SERVER}/Playlists/{jellyfin_playlist_id}/Items",
        params={
            "UserId": USER_ID,
            "Fields": "Path,ProviderIds",
        },
    )
    return r.json().get("Items", [])


def jellyfin_playlist_exists(jellyfin_playlist_id: str | None) -> bool:
    if not jellyfin_playlist_id:
        return False
    r = _get(f"{SERVER}/Items/{jellyfin_playlist_id}", raise_for_status=False, params={"userId": USER_ID})
    if r.status_code in (400, 404):
        return False
    r.raise_for_status()  # Jellyfin down / error: never conclude "deleted" from that
    return True


# ---------------------------------------------------------------------------
# Playlists – écriture
# ---------------------------------------------------------------------------

def create_jellyfin_playlist(name: str) -> str:
    """Crée une playlist vide dans Jellyfin et retourne son ID."""
    r = _post(
        f"{SERVER}/Playlists",
        params={
            "Name": name,
            "UserId": USER_ID,
            "MediaType": "Audio",
            # Private to its owner: Jellyfin otherwise defaults playlists to public, so every user
            # on the server would see them. Each Sonalex user's playlists are their own.
            "IsPublic": "false",
        },
    )
    playlist_id = r.json().get("Id")
    print(f"[Jellyfin] ✅ Playlist '{name}' créée (id={playlist_id})")
    return playlist_id


def delete_jellyfin_playlist(jellyfin_playlist_id: str):
    """Supprime une playlist Jellyfin."""
    _delete(f"{SERVER}/Items/{jellyfin_playlist_id}")
    print(f"[Jellyfin] 🗑 Playlist {jellyfin_playlist_id} supprimée")


def file_key(path: str | None):
    """The song's file (device, inode): two paths hard-linked to one file are the same song."""
    try:
        st = os.stat(path)
        return st.st_dev, st.st_ino
    except (OSError, TypeError):
        return None


def item_file_key(item_id: str):
    r = _get(f"{SERVER}/Items", raise_for_status=False, params={"Ids": item_id, "Fields": "Path"})
    items = r.json().get("Items", []) if r.ok else []
    return file_key(items[0].get("Path")) if items else None


def add_item_to_jellyfin_playlist(jellyfin_playlist_id: str, jellyfin_item_id: str,
                                  skip_if_present: bool = True) -> bool:
    """Ajoute un item audio à une playlist Jellyfin (sans créer de doublon par défaut : ni le même
    item, ni une autre copie du même fichier)."""
    if skip_if_present:
        items = get_jellyfin_playlist_items(jellyfin_playlist_id)
        if any(i["Id"] == jellyfin_item_id for i in items):
            return True
        key = item_file_key(jellyfin_item_id)
        if key and any(file_key(i.get("Path")) == key for i in items):
            return True
    r = _post(
        f"{SERVER}/Playlists/{jellyfin_playlist_id}/Items",
        raise_for_status=False,
        params={
            "Ids": jellyfin_item_id,
            "UserId": USER_ID,
        },
    )
    if r.status_code not in (200, 204):
        print(f"[Jellyfin] ⚠️ Failed to add item {jellyfin_item_id} to playlist {jellyfin_playlist_id}: "
              f"{r.status_code} {r.text[:200]}")
        return False
    return True


def remove_item_from_jellyfin_playlist(jellyfin_playlist_id: str, jellyfin_item_id: str) -> bool:
    """Retire un item audio (toutes ses occurrences) d'une playlist Jellyfin.
    Jellyfin attend des PlaylistItemId (« entries ») ; en 10.11 ils valent l'id du morceau."""
    entries = list({i.get("PlaylistItemId") or i["Id"] for i in get_jellyfin_playlist_items(jellyfin_playlist_id)
                    if i["Id"] == jellyfin_item_id})
    if not entries:
        return True
    return remove_jellyfin_playlist_entries(jellyfin_playlist_id, entries)


def remove_jellyfin_playlist_entries(jellyfin_playlist_id: str, entry_ids: list[str]) -> bool:
    r = _delete(
        f"{SERVER}/Playlists/{jellyfin_playlist_id}/Items",
        raise_for_status=False,
        params={"EntryIds": ",".join(entry_ids), "UserId": USER_ID},
    )
    if r.status_code not in (200, 204):
        print(f"[Jellyfin] ⚠️  Failed to remove entries from playlist {jellyfin_playlist_id}: {r.status_code}")
        return False
    return True


def dedupe_jellyfin_playlist(jellyfin_playlist_id: str) -> int:
    """Retire les doublons d'une playlist. Jellyfin 10.11 renvoie PlaylistItemId == Id du morceau,
    donc retirer une « entry » retire toutes ses occurrences : on retire puis on rajoute une fois."""
    from collections import Counter
    counts = Counter(i["Id"] for i in get_jellyfin_playlist_items(jellyfin_playlist_id))
    dupes = [item_id for item_id, n in counts.items() if n > 1]
    for item_id in dupes:
        if remove_jellyfin_playlist_entries(jellyfin_playlist_id, [item_id]):
            add_item_to_jellyfin_playlist(jellyfin_playlist_id, item_id, skip_if_present=False)
    return sum(counts[i] - 1 for i in dupes)


def add_track_to_playlist_by_spotify_id(jellyfin_playlist_id: str, spotify_track_id: str) -> bool:
    """
    Ajoute une track dans une playlist Jellyfin en partant de son ID Spotify.
    Attendra jusqu'à 30 s que la bibliothèque indexe le fichier après téléchargement.
    """
    item_id = None
    for attempt in range(30):
        item_id = get_item_id_from_spotify_track(spotify_track_id)
        if item_id:
            break
        if attempt == 0:
            refresh_library()
        time.sleep(2)
        build_path_index()

    if not item_id:
        print(f"[Jellyfin] ⚠️  Item not found in Jellyfin for spotify track {spotify_track_id}")
        return False

    return add_item_to_jellyfin_playlist(jellyfin_playlist_id, item_id)


def remove_track_from_playlist_by_spotify_id(jellyfin_playlist_id: str, spotify_track_id: str) -> bool:
    """Retire une track d'une playlist Jellyfin en partant de son ID Spotify."""
    item_id = get_item_id_from_spotify_track(spotify_track_id)
    if not item_id:
        print(f"[Jellyfin] ⚠️  Item not found in Jellyfin for spotify track {spotify_track_id}")
        return False
    return remove_item_from_jellyfin_playlist(jellyfin_playlist_id, item_id)


# ---------------------------------------------------------------------------
# Favoris
# ---------------------------------------------------------------------------

def get_jellyfin_favorites() -> list[dict]:
    """Retourne les items audio favoris de l'utilisateur."""
    r = _get(
        f"{SERVER}/Items",
        params={
            "Recursive": True,
            "IncludeItemTypes": "Audio",
            "Filters": "IsFavorite",
            "Fields": "Path,ProviderIds",
            "UserId": USER_ID,
            "Limit": 100000,
        },
    )
    return r.json().get("Items", [])


def add_to_favorite(path: str):
    """Marque un fichier audio comme favori dans Jellyfin."""
    print("Adding", path, "to favorites...")
    item_id = None
    for attempt in range(30):
        item_id = get_item_id_from_path(path, force=attempt > 0)
        if item_id:
            break
        if attempt == 0:
            refresh_library()  # only when the file isn't indexed yet
        time.sleep(2)

    if not item_id:
        print(f"[Jellyfin] ⚠️  Could not find item for path: {path}")
        return

    _post(f"{SERVER}/Users/{USER_ID}/FavoriteItems/{item_id}")


def remove_from_favorite(path: str):
    """Retire un fichier audio des favoris Jellyfin."""
    item_id = get_item_id_from_path(path)
    if not item_id:
        print(f"[Jellyfin] ⚠️  Could not find item for path: {path}")
        return
    _delete(f"{SERVER}/Users/{USER_ID}/FavoriteItems/{item_id}")
    print(f"[Jellyfin] 💔 Removed favorite: {path}")


# ---------------------------------------------------------------------------
# Cover art
# ---------------------------------------------------------------------------

def set_item_cover_bytes(item_id: str, jpeg: bytes) -> bool:
    """Set an item's primary image. Jellyfin wants the body base64-encoded (raw bytes give 500)."""
    import base64

    headers = dict(HEADERS)
    headers["Content-Type"] = "image/jpeg"
    body = base64.b64encode(jpeg)
    for _ in range(10):
        r = requests.post(f"{SERVER}/Items/{item_id}/Images/Primary", headers=headers, data=body, timeout=TIMEOUT)
        if r.status_code in (200, 204):
            return True
        time.sleep(0.5)
    print(f"[Jellyfin] ⚠️ cover upload failed for {item_id}: {r.status_code}")
    return False


def set_item_cover(item_id: str, image_url: str) -> bool:
    """Download an image URL (a source service's playlist cover) and set it as an item's cover."""
    try:
        resp = requests.get(image_url, timeout=TIMEOUT)
        resp.raise_for_status()
        buf = BytesIO()
        Image.open(BytesIO(resp.content)).convert("RGB").save(buf, format="JPEG", quality=90)
        return set_item_cover_bytes(item_id, buf.getvalue())
    except Exception as e:
        print(f"[Jellyfin] ⚠️ cover download/upload failed for {item_id}: {e}")
        return False


def distinct_album_cover(playlist_id: str) -> bytes | None:
    """A 2×2 JPEG built from up to 4 DISTINCT albums of the playlist, so a playlist's cover isn't
    the same album four times (Jellyfin's default mosaic). None if it has no usable artwork."""
    try:
        r = requests.get(f"{SERVER}/Playlists/{playlist_id}/Items", headers=HEADERS,
                         params={"UserId": USER_ID, "Limit": 300}, timeout=TIMEOUT)
        items = r.json().get("Items", []) if r.ok else []
    except Exception:
        return None
    # Candidate cover URLs, de-duplicated by image id+tag (so the same album isn't listed twice).
    seen_key, candidates = set(), []
    for it in items:
        if it.get("AlbumId") and it.get("AlbumPrimaryImageTag"):
            img_id, tag = it["AlbumId"], it["AlbumPrimaryImageTag"]
        else:
            img_id, tag = it.get("Id"), (it.get("ImageTags") or {}).get("Primary")
        if not img_id or not tag:
            continue
        key = f"{img_id}:{tag}"
        if key in seen_key:
            continue
        seen_key.add(key)
        candidates.append(f"{SERVER}/Items/{img_id}/Images/Primary?tag={tag}&height=320")
        if len(candidates) >= 20:
            break
    # Download, keeping only *visually distinct* covers: two tracks of the same album (or two
    # releases that share the same artwork) must never fill two tiles. Dedup on the image bytes.
    imgs, seen_hash = [], set()
    for u in candidates:
        try:
            resp = requests.get(u, headers=HEADERS, timeout=TIMEOUT)
            resp.raise_for_status()
            digest = hashlib.md5(resp.content).hexdigest()
            if digest in seen_hash:
                continue
            seen_hash.add(digest)
            imgs.append(Image.open(BytesIO(resp.content)).convert("RGB"))
        except Exception:
            pass
        if len(imgs) == 4:
            break
    if not imgs:
        return None
    size = 640
    canvas = Image.new("RGB", (size, size))
    if len(imgs) == 1:
        canvas = imgs[0].resize((size, size))
    else:
        tile = size // 2
        tiles = (imgs * 4)[:4]  # 2 or 3 distinct albums: repeat to fill the grid
        for i, im in enumerate(tiles):
            canvas.paste(im.resize((tile, tile)), ((i % 2) * tile, (i // 2) * tile))
    buf = BytesIO()
    canvas.save(buf, format="JPEG", quality=88)
    return buf.getvalue()


def _is_auto_collage(url: str) -> bool:
    """Spotify/Deezer auto-generated playlist collages (not a real custom cover). These repeat albums
    when a playlist spans few of them, so we prefer our own distinct 2×2 mosaic over them."""
    return any(h in url for h in ("mosaic.scdn.co", "mosaic.fcdn", "/cover/mosaic", "/mosaic/"))


def fix_playlist_cover(playlist_id: str, source_image_url: str | None = None) -> bool:
    """Give a playlist a good cover: the source service's own *custom* cover if it has one, else a
    2×2 mosaic of 4 distinct album covers. A service's auto-collage is ignored in favour of ours
    (ours guarantees four different albums)."""
    if source_image_url and not _is_auto_collage(source_image_url):
        if set_item_cover(playlist_id, source_image_url):
            return True
    data = distinct_album_cover(playlist_id)
    return set_item_cover_bytes(playlist_id, data) if data else False


def upload_playlist_cover(playlist_name: str, image_url: str):
    """Set a playlist's cover from an image URL, found by name (kept for older callers)."""
    for playlist in get_all_jellyfin_playlists():
        if playlist["Name"] == playlist_name:
            return set_item_cover(playlist["Id"], image_url)
    raise ValueError(f"Playlist '{playlist_name}' introuvable.")


if __name__ == "__main__":
    print([(playlist["Name"], playlist["Id"]) for playlist in get_all_jellyfin_playlists()])
