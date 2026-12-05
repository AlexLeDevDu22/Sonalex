"""Sets up a fresh Jellyfin server on the demo library made by make_demo_library.py.

    python3 docs/app-store/tools/seed_demo_server.py <server url> <user> <password> [<library path on the server>]

Runs the first-launch wizard, adds the music library, scans it, then gives the user a listening
history, favorites and two playlists, so Home looks lived-in on the screenshots.
"""
import json
import random
import sys
import time
import urllib.request
from datetime import datetime, timedelta, timezone

URL, USER, PASSWORD = sys.argv[1].rstrip("/"), sys.argv[2], sys.argv[3]
LIBRARY_PATH = sys.argv[4] if len(sys.argv) > 4 else "/music"
AUTH = 'MediaBrowser Client="Sonalex seed", Device="seed", DeviceId="sonalex-seed", Version="1"'
token = None


def call(method, path, body=None):
    header = AUTH + (f', Token="{token}"' if token else "")
    req = urllib.request.Request(URL + path, method=method, headers={"Authorization": header, "Content-Type": "application/json"},
                                 data=json.dumps(body).encode() if body is not None else None)
    with urllib.request.urlopen(req) as r:
        raw = r.read()
        return json.loads(raw) if raw else None


info = call("GET", "/System/Info/Public")
if not info.get("StartupWizardCompleted"):
    call("POST", "/Startup/Configuration", {"UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"})
    call("GET", "/Startup/User")
    call("POST", "/Startup/User", {"Name": USER, "Password": PASSWORD})
    call("POST", "/Startup/RemoteAccess", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
    call("POST", "/Startup/Complete")

token = call("POST", "/Users/AuthenticateByName", {"Username": USER, "Pw": PASSWORD})["AccessToken"]
me = call("GET", "/Users/Me")["Id"]

if not any(f["Name"] == "Music" for f in call("GET", "/Library/VirtualFolders")):
    # Local metadata only: nothing is looked up online for these made-up artists.
    call("POST", "/Library/VirtualFolders?name=Music&collectionType=music&refreshLibrary=true",
         {"LibraryOptions": {"PathInfos": [{"Path": LIBRARY_PATH}], "EnableInternetProviders": False,
                             "MetadataSavers": [], "DisabledLocalMetadataReaders": []}})
call("POST", "/Library/Refresh")

songs = []
for _ in range(60):
    time.sleep(3)
    songs = call("GET", "/Items?Recursive=true&IncludeItemTypes=Audio&Fields=AlbumId&Limit=500")["Items"]
    if len(songs) >= 60 and not any(t["State"] == "Running" for t in call("GET", "/ScheduledTasks") if t["Key"] == "RefreshLibrary"):
        break
print(f"{len(songs)} songs scanned")

rnd = random.Random(7)
now = datetime.now(timezone.utc)
by_title = {s["Name"]: s for s in songs}
# Most played first; then a wider recent history.
favorites = ["Lighthouse Hearts", "Neon Overpass", "Minuit bleu", "Paper Moons", "Gravity", "Wildflower", "Night Drive",
             "Late Summer Static", "Saltwater Radio", "Satellite Summer", "Afterglow Drive", "Slow Orbit"]
for i, s in enumerate(songs):
    rank = favorites.index(s["Name"]) if s["Name"] in favorites else None
    if rank is None and rnd.random() < 0.45:
        continue
    plays = 40 - rank * 3 if rank is not None else rnd.randint(1, 6)
    played = now - timedelta(hours=(rank if rank is not None else rnd.randint(12, 24 * 20)) * 1.5)
    call("POST", f"/UserItems/{s['Id']}/UserData?userId={me}",
         {"PlayCount": plays, "Played": True, "IsFavorite": rank is not None,
          "LastPlayedDate": played.strftime("%Y-%m-%dT%H:%M:%S.0000000Z")})

existing = {p["Name"] for p in call("GET", f"/Items?Recursive=true&IncludeItemTypes=Playlist&userId={me}")["Items"]}
for name, titles in [("Golden Hour", ["Golden Hour Again", "Afterglow Drive", "Satellite Summer", "Late Summer Static", "Tail Lights",
                                      "Wildflower", "Coastline", "Harbor Lights"]),
                     ("Late Night Focus", ["Slow Orbit", "Coffee Rings", "Weightless", "Midnight Transit", "Window Seat",
                                           "La ville dort", "Dust & Light", "Moonwater"])]:
    if name not in existing:
        call("POST", "/Playlists", {"Name": name, "UserId": me, "MediaType": "Audio",
                                     "Ids": [by_title[t]["Id"] for t in titles if t in by_title]})
print("seeded")
