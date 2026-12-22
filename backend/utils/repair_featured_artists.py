"""
repair_featured_artists.py – Songs tagged with their main artist only get their other artists back.

Downloads made before November 2026 wrote just the main artist in the file (TPE1 = "Drake" for
"Laugh Now Cry Later (feat. Lil Durk)"), so Jellyfin and the apps showed the main artist only and
a search for the featured artist didn't find the song. For every MP3 with a single artist:
  - its Deezer version (same title, same main artist, same length ±4 s) gives the contributors;
  - else the title's "(feat. A & B)" / "(with A)" does;
then TPE1 becomes [main, featured…] (the main artist stays first) and Jellyfin rescans.
Each file is looked at once (api_cache/featured_checked.json: path → size + mtime).

    cd backend && .venv/bin/python -m utils.repair_featured_artists [--dry-run] [music dir…]
"""

import json
import os
import re
import sys
import time
from pathlib import Path

from mutagen.id3 import ID3, ID3NoHeaderError, TPE1
from mutagen.mp3 import MP3

from api.catalog import base_ok, dz_get, dz_track
from api.common import CACHE_DIR, normalize
from config import CONFIG

STATE = CACHE_DIR / "featured_checked.json"
_FEAT = re.compile(r"[(\[]\s*(?:feat\.?|ft\.?|featuring|with|avec)\s+([^)\]]+)[)\]]", re.I)
_SPLIT = re.compile(r"\s*(?:,|&|\band\b|\bet\b|\bx\b)\s*", re.I)


def from_title(title: str) -> list[str]:
    """"Song (feat. A, B & C)" → [A, B, C]."""
    m = _FEAT.search(title or "")
    if not m:
        return []
    return [n.strip() for n in _SPLIT.split(m.group(1)) if n.strip()]


def _clean_title(title: str) -> str:
    return _FEAT.sub("", title or "").strip()


def from_deezer(title: str, main: str, length: float) -> list[str] | None:
    """The contributors of the Deezer version of this song (None: not found)."""
    clean = _clean_title(title)
    found = []
    for q in (f'artist:"{main}" track:"{clean}"', f"{main} {clean}"):
        try:
            found = dz_get("/search", {"q": q, "limit": 8}).get("data", [])
        except Exception:
            found = []
        if found:
            break
    want = normalize(main)
    for t in found:
        if not base_ok(t.get("title"), title) or normalize((t.get("artist") or {}).get("name")) != want:
            continue
        if length and t.get("duration") and abs(float(t["duration"]) - length) > 4:
            continue
        try:
            full = dz_track(str(t["id"]))
        except Exception:
            return None
        names = [c.get("name") for c in full.get("contributors") or [] if c.get("name")]
        return names or None
    return None


def _merge(main: str, names: list[str]) -> list[str]:
    out, seen = [main], {normalize(main)}
    for n in names:
        k = normalize(n)
        if k and k not in seen:
            seen.add(k)
            out.append(n)
    return out


def repair(roots: list[Path], dry_run: bool = False) -> int:
    try:
        state = json.loads(STATE.read_text(encoding="utf8"))
    except (FileNotFoundError, json.JSONDecodeError):
        state = {}
    changed, looked = 0, 0
    files = sorted(p for root in roots if root.exists() for p in root.rglob("*.mp3"))
    for i, path in enumerate(files):
        key = str(path)
        try:
            st = path.stat()
        except OSError:
            continue
        sig = f"{st.st_size}:{int(st.st_mtime)}"
        if state.get(key) == sig:
            continue
        try:
            tags = ID3(path)
        except ID3NoHeaderError:
            state[key] = sig
            continue
        except Exception as e:
            print("  illisible :", path, repr(e))
            continue
        artists = [a for a in (tags["TPE1"].text if "TPE1" in tags else []) if a]
        if len(artists) != 1:
            state[key] = sig
            continue
        main = str(artists[0])
        title = str(tags.get("TIT2") or "")
        try:
            length = MP3(path).info.length
        except Exception:
            length = 0
        looked += 1
        names = from_deezer(title, main, length)
        time.sleep(0.25)  # Deezer: 50 requests / 5 s, 2 per song
        full = _merge(main, (names or []) + from_title(title))
        if len(full) > 1:
            print(f"  {main} – {title}  →  {', '.join(full)}")
            changed += 1
            if not dry_run:
                tags.setall("TPE1", [TPE1(encoding=3, text=full)])
                tags.save(path)
                st = path.stat()
                sig = f"{st.st_size}:{int(st.st_mtime)}"
        if not dry_run:
            state[key] = sig
        if not dry_run and i % 50 == 0:
            STATE.write_text(json.dumps(state, ensure_ascii=False), encoding="utf8")
    if not dry_run:
        STATE.write_text(json.dumps(state, ensure_ascii=False), encoding="utf8")
    print(f"[Featurings] {looked} songs à un seul artiste regardés, {changed} complétés"
          + (" (dry run)" if dry_run else ""))
    return changed


def main(dry_run: bool = False, roots: list[str] | None = None) -> int:
    paths = [Path(r) for r in roots] if roots else [Path(CONFIG.get("PATHS", "JELLYFIN_PATH"))]
    changed = repair(paths, dry_run)
    if changed and not dry_run:
        import jellyfin
        try:
            jellyfin.refresh_library()
            print("Jellyfin : rescan demandé")
        except Exception as e:
            print("Jellyfin : rescan impossible :", repr(e))
    return changed


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    main(dry_run="--dry-run" in sys.argv, roots=args or None)
