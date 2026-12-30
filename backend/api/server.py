"""
server.py – Sonalex server (FastAPI): what the app adds on top of Jellyfin.

Served on 127.0.0.1:8098 and exposed by a reverse proxy on the Jellyfin address: /sonalex/* → this
app, everything else → Jellyfin (see deploy/). Every route except /api/health needs the user's
Jellyfin token (Authorization: MediaBrowser … Token="…", X-Emby-Token, or ?ApiKey= for audio URLs).

Always on: Mix (DJ transitions between the songs of the library) and Connect (one device plays,
the others control it). Optional modules (config.py): the online catalog, the Spotify sync.

Run:  .venv/bin/python -m uvicorn api.server:app --host 127.0.0.1 --port 8098
"""

import json
import re
import threading
import time
from datetime import datetime
from pathlib import Path

import requests
from fastapi import Depends, FastAPI, HTTPException, Request, Response, WebSocket
from fastapi.concurrency import run_in_threadpool
from pydantic import BaseModel

from . import automix, catalog, community, daily, radio as radio_mod, saver
from .auth import Auth, _user_for_token, auth, online, spotify_sync
from .connect import HUB
from .common import BACKEND_DIR, JELLYFIN_URL, LOG_DIR, TTLCache, parse_range
from .library import LIBRARY
from .live_worker import LIVE
from .streamer import STREAMER

from config import ONLINE, SPOTIFY_SYNC  # noqa: E402

VERSION = "1.0"
# No public API browser (/docs, /redoc, /openapi.json): this server is reachable from the internet
# and there's nothing to gain from advertising its routes.
app = FastAPI(title="Sonalex server", version=VERSION, docs_url=None, redoc_url=None, openapi_url=None)
app.include_router(community.router)

_lyrics = TTLCache(ttl=24 * 3600)
PLAYER_LOG = LOG_DIR / "player-debug.log"
API_LOG = LOG_DIR / "server.log"
LOG_MAX_BYTES = 20 * 1024 ** 2


def _trim_log(path: Path):
    """Keeps only the end of a log that got too big (systemd keeps the API's open in append mode:
    it must be rewritten in place, not replaced)."""
    try:
        if not path.exists() or path.stat().st_size <= LOG_MAX_BYTES:
            return
        with path.open("r+b") as f:
            f.seek(-LOG_MAX_BYTES // 2, 2)
            tail = f.read()
            f.seek(0)
            f.truncate()
            f.write(tail[tail.find(b"\n") + 1:])
    except OSError as e:
        print(f"[api] log {path.name}: {e!r}")


def _attach(tracks: list[dict], a: Auth) -> list[dict]:
    return LIBRARY.attach_local(tracks, a.headers, a.user_id)


# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------

@app.get("/api/health")
def health():
    # The app shows only what this server offers.
    import accounts
    from config import SIGNUPS

    return {"ok": True, "name": "Sonalex server", "version": VERSION,
            "features": {"mix": True, "connect": True, "online": ONLINE, "spotifySync": SPOTIFY_SYNC,
                         "accounts": accounts.multi_user_ready(), "signups": SIGNUPS and accounts.multi_user_ready()}}


@app.get("/api/search")
async def search(q: str, limit: int = 20, a: Auth = Depends(online)):
    q = q.strip()
    if not q:
        return {"tracks": [], "artists": [], "albums": []}
    result = await run_in_threadpool(catalog.search, q, min(max(limit, 1), 50))
    tracks = [dict(t) for t in result["tracks"]]
    await run_in_threadpool(_attach, tracks, a)
    return {"tracks": tracks, "artists": result["artists"], "albums": result["albums"],
            "playlists": result.get("playlists", [])}


@app.get("/api/artist/{artist_id}")
async def artist(artist_id: str, a: Auth = Depends(online)):
    try:
        page = await run_in_threadpool(catalog.artist, artist_id)
    except LookupError as e:
        raise HTTPException(404, str(e))
    page["top"] = [dict(t) for t in page["top"]]
    await run_in_threadpool(_attach, page["top"], a)
    return page


@app.get("/api/artist/{artist_id}/listeners")
async def artist_listeners(artist_id: str, a: Auth = Depends(online)):
    """Apart from the artist page, which never waits for it."""
    try:
        count = await run_in_threadpool(catalog.monthly_listeners, artist_id)
    except Exception as e:
        print(f"[api] monthly listeners: {type(e).__name__}")
        count = None
    return {"monthlyListeners": count}


@app.get("/api/artist/{artist_id}/tracks")
async def artist_tracks(artist_id: str, a: Auth = Depends(online)):
    tracks = [dict(t) for t in await run_in_threadpool(catalog.artist_tracks, artist_id)]
    await run_in_threadpool(_attach, tracks, a)
    return {"tracks": tracks}


@app.get("/api/album/{album_id}")
async def album(album_id: str, a: Auth = Depends(online)):
    # "sp:<id>", or "name:<album>|<artist>" for the public version of a library album.
    sid = await run_in_threadpool(catalog.resolve_album_id, album_id)
    if not sid:
        raise HTTPException(404, "Album not found online")
    page = await run_in_threadpool(catalog.album, sid)
    page["tracks"] = [dict(t) for t in page["tracks"]]
    await run_in_threadpool(_attach, page["tracks"], a)
    return page


@app.get("/api/playlist/{playlist_id}")
async def playlist(playlist_id: str, a: Auth = Depends(online)):
    if not playlist_id.startswith("sp:"):
        raise HTTPException(404, "Unknown playlist")
    try:
        page = await run_in_threadpool(catalog.playlist, playlist_id[3:])
    except requests.HTTPError as e:
        raise HTTPException(404, "This playlist isn’t accessible.") from e
    page["tracks"] = [dict(t) for t in page["tracks"]]
    await run_in_threadpool(_attach, page["tracks"], a)
    return page


class PrepareBody(BaseModel):
    keys: list[str]


@app.post("/api/prepare")
def prepare(body: PrepareBody, a: Auth = Depends(online)):
    """Starts finding + downloading songs ahead of time (the next ones in the queue)."""
    for key in body.keys[:5]:
        STREAMER.job(key)
    return {"ok": True}


@app.get("/api/status/{key}")
def status(key: str, a: Auth = Depends(online)):
    return STREAMER.status(key)


@app.get("/api/stream/{key}")
async def stream(key: str, request: Request, a: Auth = Depends(online)):
    local = _on_server(key)
    if local:  # a friend has it: straight from the file, at once
        return await _file_response(local, request.headers.get("range"), False, "audio/mpeg")
    return await STREAMER.serve(key, request.headers.get("range"))


def _on_server(key: str) -> Path | None:
    from .library import on_server

    path = on_server(key)
    return Path(path) if path else None


@app.head("/api/stream/{key}")
async def stream_head(key: str, request: Request, a: Auth = Depends(online)):
    local = _on_server(key)
    if local:
        return await _file_response(local, request.headers.get("range"), True, "audio/mpeg")
    return await STREAMER.serve(key, request.headers.get("range"), head=True)


class SaveBody(BaseModel):
    favorite: bool = False
    playlistId: str | None = None


@app.post("/api/save/{key}")
async def save(key: str, body: SaveBody, a: Auth = Depends(online)):
    try:
        item = await run_in_threadpool(saver.save, key, body.favorite, body.playlistId, a.headers, a.user_id)
        if body.playlistId:
            _push_playlist(a, body.playlistId)
            from . import playlist_index
            playlist_index.used(a.user_id, body.playlistId)
            playlist_index.changed(a.user_id, body.playlistId)
    except LookupError as e:
        raise HTTPException(404, str(e))
    except Exception as e:
        print("[save] failed:", repr(e))
        raise HTTPException(500, str(e) or "Couldn’t save the song")
    return {"jellyfin": item}


class FavoriteBody(BaseModel):
    favorite: bool = True


def _favorite_elsewhere(a: Auth, item_id: str, favorite: bool) -> str | None:
    """Favorite a song the user sees but doesn't own (a friend's, in a shared playlist): Jellyfin
    answers 404 for it. Use the user's own copy of the same file, or file it into their library
    (a hard link to the friend's file: the song is stored once for everybody) and favorite that.
    Returns the user's own item id (None when unfavoriting a song they never had)."""
    from . import social
    import library_index
    from .library import jf_request

    own = social.own_item(a.user_id, item_id)
    if own:
        jf_request("POST" if favorite else "DELETE", f"/UserFavoriteItems/{own}", headers=a.headers,
                   params={"userId": a.user_id})
        return own
    if not favorite:
        return None
    r = jf_request("GET", "/Items", admin=True, params={"Ids": item_id, "Fields": "Path"})
    items = r.json().get("Items", []) if r.ok else []
    key = library_index.key_for_path(items[0]["Path"]) if items and items[0].get("Path") else None
    if not key:
        raise LookupError("This song can't be added to your library.")
    saved = saver.save(key, True, None, a.headers, a.user_id)
    return saved["Id"]


@app.post("/api/me/favorite/{item_id}")
async def favorite_item(item_id: str, body: FavoriteBody, a: Auth = Depends(auth)):
    try:
        own = await run_in_threadpool(_favorite_elsewhere, a, item_id, body.favorite)
        return {"itemId": own}
    except LookupError as e:
        raise HTTPException(404, str(e))
    except Exception as e:
        print("[favorite] failed:", repr(e))
        raise HTTPException(500, str(e) or "Couldn’t add to favorites")


@app.api_route("/UserFavoriteItems/{item_id}", methods=["POST", "DELETE"])
async def favorite_passthrough(item_id: str, request: Request, a: Auth = Depends(auth)):
    """Caddy sends the apps' Jellyfin favorite calls here: same answer as Jellyfin, except a friend's
    song (404 in Jellyfin) gets favorited through the user's own copy — works with every app version."""
    from .library import jf_request
    favorite = request.method == "POST"

    def work():
        r = jf_request(request.method, f"/UserFavoriteItems/{item_id}", headers=a.headers,
                       params={"userId": a.user_id})
        if r.status_code != 404:
            return Response(r.content, r.status_code, media_type=r.headers.get("content-type"))
        own = _favorite_elsewhere(a, item_id, favorite)
        print(f"[favorite] {item_id} -> own copy {own} ({'add' if favorite else 'remove'})")
        return Response(json.dumps({"IsFavorite": favorite, "ItemId": own or item_id, "Key": own or item_id,
                                    "PlayCount": 0, "Played": False, "PlaybackPositionTicks": 0}),
                        200, media_type="application/json")

    try:
        return await run_in_threadpool(work)
    except LookupError as e:
        raise HTTPException(404, str(e))
    except Exception as e:
        print("[favorite] failed:", repr(e))
        raise HTTPException(500, str(e) or "Couldn’t add to favorites")


@app.get("/Artists/AlbumArtists")
async def album_artists_passthrough(request: Request, a: Auth = Depends(auth)):
    """Caddy sends the apps' artist list here. Jellyfin takes ~25 s for the whole list when asked
    for ChildCount (a count per artist, unused for artists), past the apps' 20 s timeout: drop it."""
    from .library import jf_request
    params = []
    for k, v in request.query_params.multi_items():
        if k.lower() == "fields":
            v = ",".join(f for f in v.split(",") if f.strip() and f.strip().lower() != "childcount")
            if not v:
                continue
        params.append((k, v))
    r = await run_in_threadpool(lambda: jf_request("GET", "/Artists/AlbumArtists", headers=a.headers, params=params))
    return Response(r.content, r.status_code, media_type=r.headers.get("content-type"))


@app.post("/Playlists/{playlist_id}/Items")
async def playlist_add_passthrough(playlist_id: str, request: Request, a: Auth = Depends(auth)):
    """Caddy sends the apps' "add to playlist" here: songs already in the playlist (the same item, or
    a copy of the same file) are left out, so a song is never in a playlist twice."""
    from . import playlist_guard
    from .library import jf_request
    q = dict(request.query_params)
    ids_key = next((k for k in q if k.lower() == "ids"), None)
    ids = [i for i in (q.get(ids_key) or "").split(",") if i] if ids_key else []

    def work():
        try:
            keep = playlist_guard.new_ids(playlist_id, ids, a.headers, a.user_id) if ids else ids
        except Exception as e:
            print("[playlist] duplicate check failed, adding as asked:", repr(e))
            keep = ids
        skipped = len(ids) - len(keep)
        if ids and not keep:
            return Response(status_code=204, headers={"X-Sonalex-Skipped": str(skipped)})
        params = {**q, ids_key: ",".join(keep)} if ids_key else q
        r = jf_request("POST", f"/Playlists/{playlist_id}/Items", headers=a.headers, params=params)
        if r.ok:
            from . import playlist_index
            playlist_index.used(a.user_id, playlist_id)
            playlist_index.changed(a.user_id, playlist_id)
        if skipped:
            print(f"[playlist] {playlist_id}: {skipped} already there, not added again")
        return Response(r.content, r.status_code, media_type=r.headers.get("content-type"),
                        headers={"X-Sonalex-Skipped": str(skipped)})

    return await run_in_threadpool(work)


@app.get("/api/me/playlists/recent")
async def playlists_recent(a: Auth = Depends(auth)):
    """When each of the user's playlists was last used (played from, added to) on any device:
    {"recent": {playlist id (no dashes, lowercase): unix time}}."""
    from . import playlist_index
    playlist_index.warm(a.headers, a.user_id)  # the favorite → playlist suggestions answer fast
    return {"recent": await run_in_threadpool(playlist_index.recent, a.user_id)}


@app.get("/api/me/playlist-suggestions/{item_id}")
async def playlist_suggestions(item_id: str, a: Auth = Depends(auth)):
    """Playlists to offer when this song is added to the favorites: those already holding most
    of its main artist's other songs. {"artist": {id, name}, "playlists": [{id, name, count, total}]}"""
    from . import playlist_index
    return await run_in_threadpool(playlist_index.suggestions, item_id, a.headers, a.user_id)


@app.get("/api/me/playlists/containing/{item_id}")
async def playlists_containing(item_id: str, a: Auth = Depends(auth)):
    """The user's playlists that already have this song (for the "Add to a Playlist" sheet)."""
    from . import playlist_index
    ids = await run_in_threadpool(playlist_index.containing, item_id, a.headers, a.user_id)
    return {"playlistIds": ids}


class RadioBody(BaseModel):
    seed: dict
    recent: list[dict] = []
    limit: int = 25


@app.post("/api/radio")
async def radio(body: RadioBody, a: Auth = Depends(online)):
    tracks = await run_in_threadpool(radio_mod.radio, body.seed, body.recent[-200:], min(body.limit, 50),
                                     a.headers, a.user_id)
    return {"tracks": tracks}


@app.get("/api/lyrics/{key}")
async def lyrics(key: str, a: Auth = Depends(online)):
    """Synced lyrics from LRCLIB, in Jellyfin's format (Start in ticks)."""
    hit = _lyrics.get(key)
    if hit is not None:
        return hit

    def fetch():
        text, synced = catalog.find_lyrics_of(key)
        if not text:
            return {"Lyrics": []}
        lines = []
        if synced:
            for raw in text.splitlines():
                m = re.match(r"\[(\d+):(\d+(?:\.\d+)?)\]\s?(.*)", raw)
                if m:
                    seconds = int(m.group(1)) * 60 + float(m.group(2))
                    lines.append({"Text": m.group(3), "Start": int(seconds * 10_000_000)})
        if not lines:
            lines = [{"Text": t} for t in text.splitlines()]
        return {"Lyrics": lines}

    result = await run_in_threadpool(fetch)
    _lyrics.set(key, result)
    return result


@app.websocket("/api/connect")
async def connect(ws: WebSocket):
    """Musique Connect: see connect.py. ?ApiKey=<jellyfin token>&deviceId=&name=&kind="""
    q = ws.query_params
    token = q.get("ApiKey") or q.get("api_key") or ""
    try:
        user_id = await run_in_threadpool(_user_for_token, token) if token else None
    except requests.RequestException:
        user_id = None
    if not user_id or not q.get("deviceId"):
        await ws.close(code=4401)
        return
    await ws.accept()
    try:
        volume = min(max(float(q.get("volume", "")), 0.0), 1.0)
    except ValueError:
        volume = None
    await HUB.serve(ws, user_id, q["deviceId"], q.get("name") or "Appareil", q.get("kind") or "phone", volume)


# ---------------------------------------------------------------------------
# Live Spotify sync: the app pings after editing a playlist (returns at once)
# ---------------------------------------------------------------------------

@app.post("/api/sync/playlist/{playlist_id}", status_code=202)
def sync_playlist(playlist_id: str, a: Auth = Depends(spotify_sync)):
    _push_playlist(a, playlist_id)
    return {"queued": True}


def _push_playlist(a: Auth, playlist_id: str):
    """A playlist edited in the app goes to Spotify (users synced with Spotify only)."""
    account = a.account
    if account is None or account.get("provider") == "spotify":
        LIVE.submit("playlist", a.slug, playlist_id)


@app.get("/api/mix/segment")
async def mix_segment(key: str, prev: str | None = None, next: str | None = None, start: float = 0.0,
                      until: float | None = None, a: Auth = Depends(auth)):
    """Mix mode: the segment of `key` (transition in from `prev`, then the song until its cut
    towards `next`), rendered in the background; the app plays segments back to back."""
    return await run_in_threadpool(automix.segment, key, prev, next, start, until)


async def _file_response(path, range_header: str | None, head: bool, media_type: str):
    size = path.stat().st_size
    byte_range = parse_range(range_header, size)
    if byte_range is None:
        return Response(status_code=416, headers={"Content-Range": f"bytes */{size}"})
    start, end = byte_range
    headers = {"Accept-Ranges": "bytes", "Content-Length": str(end - start + 1), "Cache-Control": "no-store"}
    status = 206 if range_header else 200
    if range_header:
        headers["Content-Range"] = f"bytes {start}-{end}/{size}"
    if head:
        return Response(status_code=status, headers=headers, media_type=media_type)

    def read():
        with open(path, "rb") as f:
            f.seek(start)
            return f.read(end - start + 1)

    # Off the event loop: a whole segment (tens of MB) would freeze the WebSockets meanwhile.
    return Response(content=await run_in_threadpool(read), status_code=status, headers=headers, media_type=media_type)


@app.api_route("/api/mix/stream/{mix_id}", methods=["GET", "HEAD"])
async def mix_stream(mix_id: str, request: Request, a: Auth = Depends(auth)):
    if not re.fullmatch(r"[0-9a-f]{20}", mix_id):
        raise HTTPException(404, "Unknown mix")
    path = await run_in_threadpool(automix.wait_file, mix_id)
    if not path:
        raise HTTPException(404, "Transition unavailable")
    response = await _file_response(path, request.headers.get("range"), request.method == "HEAD", "audio/mp4")
    # The song's real start in the segment, measured at render time (beat alignment).
    for k, v in automix.segment_meta(mix_id).items():
        response.headers[f"X-Segment-{k}"] = str(v)
    return response


@app.get("/api/resolve/album")
async def resolve_album(title: str, artist: str = "", a: Auth = Depends(online)):
    """The online (Spotify) version of a library album: {"id": "sp:…"} or {"id": null}."""
    from .common import base_title, normalize

    def find():
        q = f'album:"{title}"' + (f' artist:"{artist}"' if artist else "")
        items = catalog.sp_get("/search", {"q": q, "type": "album", "limit": 10, "market": catalog.MARKET}) \
            .get("albums", {}).get("items", [])
        want_t, want_a = base_title(title), normalize(artist)
        for x in items:
            if not x or base_title(x.get("name")) != want_t:
                continue
            names = " ".join(normalize(ar.get("name")) for ar in x.get("artists") or [])
            if not want_a or want_a in names or any(normalize(ar.get("name")) in want_a for ar in x.get("artists") or []):
                return {"id": f"sp:{x['id']}", "name": x.get("name")}
        return {"id": None}

    return await run_in_threadpool(find)


@app.get("/api/credits")
async def song_credits(title: str, artist: str, a: Auth = Depends(online)):
    """Who made the song (performers, producers, writers, engineers, label), from Genius."""
    from . import credits

    try:
        return await run_in_threadpool(credits.credits, title, artist)
    except requests.RequestException:
        raise HTTPException(502, "Credits unavailable right now")


@app.get("/api/daily")
async def daily_picks(a: Auth = Depends(online)):
    """Home screen: artist of the day (favourites first) + one to discover."""
    return await run_in_threadpool(daily.today_picks, a.user_id, dict(a.headers))


@app.post("/api/debug/player", status_code=204)
async def debug_player(request: Request, a: Auth = Depends(auth)):
    """Player events from the apps (PlayerDiagnostics.swift), one JSON line each."""
    body = await request.json()
    PLAYER_LOG.parent.mkdir(parents=True, exist_ok=True)
    with PLAYER_LOG.open("a", encoding="utf8") as f:
        for e in (body.get("events") or [])[:200]:
            when = datetime.fromtimestamp(float(e.get("at") or 0)).strftime("%m-%d %H:%M:%S")
            f.write(f"{when} {json.dumps(e, ensure_ascii=False)}\n")


@app.post("/api/sync", status_code=202)
def sync_all(a: Auth = Depends(spotify_sync)):
    if a.account is None or a.account.get("provider") == "spotify":
        LIVE.submit("reconcile", a.slug, delay=0)
    return {"queued": True}


@app.get("/api/sync/status")
def sync_status(a: Auth = Depends(spotify_sync)):
    return {"lastReconcile": LIVE.last_reconcile, "lastError": LIVE.last_error,
            "jellyfinSocket": LIVE.websocket_connected, "favoriteEvents": LIVE.favorite_events}


@app.on_event("startup")
def warm_up():
    for log in (PLAYER_LOG, API_LOG):
        _trim_log(log)
    print(f"[api] Sonalex server {VERSION} – online catalog: {'on' if ONLINE else 'off'}, "
          f"Spotify sync: {'on' if SPOTIFY_SYNC else 'off'}", flush=True)
    import accounts
    from . import social

    social.init()
    from . import playlist_index
    playlist_index.init()
    accounts.bootstrap()
    if SPOTIFY_SYNC:
        LIVE.start()
    if ONLINE:
        threading.Thread(target=STREAMER.warm_up, daemon=True).start()
        started = time.time()
        LIBRARY.refresh(force_index=True)
        print(f"[api] library index ready in {time.time() - started:.1f}s")
