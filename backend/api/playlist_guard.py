"""No song twice in a playlist: the same item, or another copy of the same file (a friend's copy is
a hard link to the same file). Used by every way of adding songs, and to show where a song already is."""
import os
from concurrent.futures import ThreadPoolExecutor

from .library import jf_request


def file_key(path: str | None):
    try:
        st = os.stat(path)
        return st.st_dev, st.st_ino
    except (OSError, TypeError):
        return None


def _paths(item_ids: list[str]) -> dict[str, str]:
    out = {}
    for i in range(0, len(item_ids), 100):
        r = jf_request("GET", "/Items", admin=True, params={"Ids": ",".join(item_ids[i:i + 100]), "Fields": "Path"})
        for it in r.json().get("Items", []) if r.ok else []:
            out[it["Id"]] = it.get("Path")
    return out


def entries(playlist_id: str, headers: dict | None, user_id: str) -> list[dict]:
    r = jf_request("GET", f"/Playlists/{playlist_id}/Items", headers=headers, admin=headers is None,
                   params={"userId": user_id, "Fields": "Path"})
    r.raise_for_status()
    return r.json().get("Items", [])


def song_keys(items: list[dict]) -> set:
    keys = set()
    for it in items:
        keys.add(it["Id"])
        k = file_key(it.get("Path"))
        if k:
            keys.add(k)
    return keys


def new_ids(playlist_id: str, ids: list[str], headers: dict, user_id: str) -> list[str]:
    """The ids not in the playlist yet (and each song once)."""
    present = song_keys(entries(playlist_id, headers, user_id))
    paths = _paths([i for i in ids if i not in present])
    out = []
    for item_id in dict.fromkeys(ids):
        k = file_key(paths.get(item_id))
        if item_id in present or (k and k in present):
            continue
        out.append(item_id)
        present.add(item_id)
        if k:
            present.add(k)
    return out


def containing(item_id: str, headers: dict, user_id: str) -> list[str]:
    """The user's playlists (their own and shared ones they see) that already have this song."""
    r = jf_request("GET", "/Items", headers=headers,
                   params={"userId": user_id, "IncludeItemTypes": "Playlist", "Recursive": "true"})
    playlists = [p["Id"] for p in r.json().get("Items", [])] if r.ok else []
    key = file_key(_paths([item_id]).get(item_id))

    def has(pid):
        try:
            keys = song_keys(entries(pid, headers, user_id))
        except Exception:
            return False
        return item_id in keys or (key is not None and key in keys)

    with ThreadPoolExecutor(8) as pool:
        flags = list(pool.map(has, playlists))
    return [pid for pid, f in zip(playlists, flags) if f]


def dedupe(playlist_id: str, user_id: str, dry_run: bool = False) -> list[str]:
    """Remove the repeats (keeps each song's first place). Returns the removed songs' names.
    Here a playlist entry id is the item id: removing it removes every occurrence of that item,
    so an item repeated as itself is removed then added back once, at its first place."""
    items = entries(playlist_id, None, user_id)
    seen, drop, readd, kept = set(), [], {}, []
    for it in items:
        k = file_key(it.get("Path")) or it["Id"]
        if k not in seen:
            seen.add(k)
            kept.append(it["Id"])
            continue
        if it["Id"] in kept:
            readd[it["Id"]] = kept.index(it["Id"])  # its place once the repeats are gone
        elif it["Id"] not in drop:
            drop.append(it["Id"])
    names = [it["Name"] for it in items if it["Id"] in drop] + [n for n in
             (next(i["Name"] for i in items if i["Id"] == x) for x in readd)]
    if dry_run:
        return names
    if drop:
        jf_request("DELETE", f"/Playlists/{playlist_id}/Items", admin=True,
                   params={"entryIds": ",".join(drop), "userId": user_id}).raise_for_status()
    for item_id, idx in readd.items():
        jf_request("DELETE", f"/Playlists/{playlist_id}/Items", admin=True,
                   params={"entryIds": item_id, "userId": user_id}).raise_for_status()
        jf_request("POST", f"/Playlists/{playlist_id}/Items", admin=True,
                   params={"ids": item_id, "userId": user_id}).raise_for_status()
        jf_request("POST", f"/Playlists/{playlist_id}/Items/{item_id}/Move/{idx}", admin=True)
    return names
