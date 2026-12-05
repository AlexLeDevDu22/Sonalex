"""A fictional, copyright-free music library for the App Store screenshots and the review server.

    python3 docs/app-store/tools/make_demo_library.py <output dir>

Every artist, album, song, cover, photo and lyric here is made up; the audio is generated chords
(ffmpeg). Point a Jellyfin music library at <output dir>, then run seed_demo_server.py.
"""
import math
import random
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

# artist, album, year, genre, (c1, c2, c3), cover style, songs
LIBRARY = [
    ("Nova Harbor", "Tidal Lights", 2025, "Indie Pop", ((255, 120, 90), (120, 60, 200), (20, 20, 60)), "sun",
     ["Lighthouse Hearts", "Satellite Summer", "Golden Hour Again", "Paper Boats", "All the Way Out", "Harbor Lights", "Salt & Silver"]),
    ("Nova Harbor", "Low Tide", 2023, "Indie Pop", ((60, 200, 220), (40, 80, 180), (10, 20, 50)), "waves",
     ["Undertow", "Postcards", "Seafoam", "Weekend Ghosts", "Driftwood", "Moonwater"]),
    ("Lumen Avenue", "Glass Cities", 2026, "Synthwave", ((255, 60, 170), (90, 40, 220), (10, 5, 40)), "grid",
     ["Neon Overpass", "Glass Cities", "Midnight Transit", "Skyline Static", "Afterglow Drive", "Signal Lost", "Chrome Rain"]),
    ("Odile Faure", "Minuit bleu", 2024, "Chanson", ((40, 70, 160), (230, 200, 150), (15, 20, 50)), "moon",
     ["Minuit bleu", "La ville dort", "Rue des Lilas", "Nos étés", "Le dernier métro", "Sous la pluie"]),
    ("Kiyo & the Northwind", "Paper Moons", 2025, "Folk", ((240, 220, 180), (200, 110, 70), (60, 40, 30)), "rings",
     ["Paper Moons", "Northwind", "Cedar Road", "Little Fires", "Home by Morning", "Wild Geese"]),
    ("Marlowe Vey", "Late Summer Static", 2026, "Alternative", ((250, 190, 60), (230, 80, 60), (40, 20, 30)), "stripes",
     ["Late Summer Static", "Overexposed", "Telephone Lines", "Bloom", "Static Heart", "Last Call"]),
    ("Velvet Orbit", "Gravity Songs", 2024, "Electronic", ((120, 255, 210), (60, 90, 255), (5, 10, 30)), "orbit",
     ["Gravity", "Slow Orbit", "Weightless", "Event Horizon", "Perihelion", "Dust & Light", "Re-entry"]),
    ("Juniper Lane", "Wildflower Tapes", 2025, "Lo-fi", ((250, 170, 190), (170, 210, 160), (60, 50, 70)), "blobs",
     ["Wildflower", "Sunday Tape", "Coffee Rings", "Window Seat", "Slow Bloom", "Rainy Day Loop"]),
    ("Atlas Ferro", "Night Drive", 2023, "Synthwave", ((255, 140, 40), (200, 30, 90), (15, 5, 25)), "sun",
     ["Night Drive", "Highway 9", "Tail Lights", "Desert Radio", "Outrun the Dawn"]),
    ("Sable Coast", "Saltwater Radio", 2026, "Indie Rock", ((230, 230, 220), (40, 120, 130), (20, 30, 35)), "dots",
     ["Saltwater Radio", "Coastline", "Head Above Water", "Fever Dream", "Open Road", "Golden State"]),
]

# Original lyrics for the song shown on the lyrics screenshot: (seconds, line).
LYRICS = {
    "Lighthouse Hearts": [
        (0, ""), (11, "We were paper boats on a silver sea"), (17, "Every light on the shore was calling me"),
        (23, "You said hold on, the tide is turning"), (29, "And I could see the harbor burning"),
        (36, "Oh, lighthouse hearts"), (40, "We keep on shining in the dark"), (46, "Oh, lighthouse hearts"),
        (50, "Even when we're worlds apart"), (57, "Count the waves until the morning"), (63, "Every star a quiet warning"),
        (69, "Hold on, hold on"), (75, "We were never really gone"), (82, "Oh, lighthouse hearts"),
        (86, "We keep on shining in the dark"),
    ],
}


def blend(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def gradient(size, c1, c2):
    img = Image.new("RGB", (1, 256))
    for y in range(256):
        img.putpixel((0, y), blend(c1, c2, y / 255))
    return img.resize((size, size))


def cover(style, colors, seed, size=1000):
    c1, c2, c3 = colors
    rnd = random.Random(seed)
    img = gradient(size, c3, blend(c2, c3, 0.4))
    d = ImageDraw.Draw(img, "RGBA")
    s = size
    if style == "sun":
        for i in range(40, 0, -1):
            r = s * 0.28 * i / 40
            d.ellipse((s / 2 - r, s * 0.45 - r, s / 2 + r, s * 0.45 + r), fill=blend(c2, c1, 1 - i / 40))
        for i in range(9):
            y = s * 0.47 + i * i * s * 0.006 + i * 8
            d.rectangle((0, y, s, y + 6 + i), fill=c3)
    elif style == "waves":
        for k in range(14):
            pts = [(x, s * (0.25 + k * 0.055) + math.sin(x / s * 6 + k * 0.7) * s * 0.03) for x in range(0, s + 10, 10)]
            d.line(pts, fill=blend(c1, c2, k / 14) + (220,), width=10)
    elif style == "grid":
        for i in range(0, 24):
            y = s * 0.55 + (i / 24) ** 2 * s * 0.45
            d.line((0, y, s, y), fill=c1 + (200,), width=3)
        for i in range(-12, 13):
            d.line((s / 2 + i * 20, s * 0.55, s / 2 + i * 110, s), fill=c1 + (200,), width=3)
        d.ellipse((s * 0.3, s * 0.15, s * 0.7, s * 0.55), fill=c2)
        d.rectangle((0, s * 0.52, s, s * 0.55), fill=c3)
    elif style == "moon":
        for _ in range(160):
            x, y, r = rnd.random() * s, rnd.random() * s * 0.7, rnd.random() * 3 + 1
            d.ellipse((x - r, y - r, x + r, y + r), fill=(255, 255, 255, rnd.randint(90, 230)))
        d.ellipse((s * 0.55, s * 0.12, s * 0.85, s * 0.42), fill=c2)
        d.ellipse((s * 0.61, s * 0.09, s * 0.91, s * 0.39), fill=c3)
        d.polygon([(0, s), (0, s * 0.72), (s * 0.2, s * 0.66), (s * 0.35, s * 0.74), (s * 0.55, s * 0.62),
                   (s * 0.8, s * 0.7), (s, s * 0.64), (s, s)], fill=c1)
    elif style == "rings":
        img = gradient(size, c1, blend(c1, c2, 0.5))
        d = ImageDraw.Draw(img, "RGBA")
        for i in range(12, 0, -1):
            r = s * 0.42 * i / 12
            d.ellipse((s / 2 - r, s / 2 - r, s / 2 + r, s / 2 + r), outline=c3 + (200,), width=6)
        d.ellipse((s * 0.44, s * 0.44, s * 0.56, s * 0.56), fill=c2)
    elif style == "stripes":
        img = Image.new("RGB", (size, size), c3)
        d = ImageDraw.Draw(img, "RGBA")
        for i in range(-12, 24):
            col = c1 if i % 3 == 0 else c2 if i % 3 == 1 else blend(c1, c3, 0.5)
            x = i * s / 12
            d.polygon([(x, 0), (x + s / 24, 0), (x + s / 24 - s * 0.6, s), (x - s * 0.6, s)], fill=col)
        img = img.filter(ImageFilter.GaussianBlur(2))
    elif style == "orbit":
        for i in range(6):
            r = s * (0.12 + i * 0.065)
            d.ellipse((s / 2 - r, s / 2 - r * 0.45, s / 2 + r, s / 2 + r * 0.45), outline=blend(c1, c2, i / 6) + (230,), width=5)
        d.ellipse((s * 0.4, s * 0.4, s * 0.6, s * 0.6), fill=c1)
        for _ in range(80):
            x, y = rnd.random() * s, rnd.random() * s
            d.ellipse((x - 2, y - 2, x + 2, y + 2), fill=(255, 255, 255, 180))
    elif style == "blobs":
        img = Image.new("RGB", (size, size), blend(c1, (255, 255, 255), 0.4))
        d = ImageDraw.Draw(img, "RGBA")
        for i in range(7):
            x, y, r = rnd.random() * s, rnd.random() * s, s * (0.15 + rnd.random() * 0.2)
            d.ellipse((x - r, y - r, x + r, y + r), fill=(c1, c2, c3)[i % 3] + (170,))
        img = img.filter(ImageFilter.GaussianBlur(60))
    elif style == "dots":
        img = Image.new("RGB", (size, size), c1)
        d = ImageDraw.Draw(img, "RGBA")
        for gy in range(10):
            for gx in range(10):
                r = 10 + 26 * abs(math.sin(gx * 0.6 + gy * 0.4))
                cx, cy = s * (gx + 0.5) / 10, s * (gy + 0.5) / 10
                d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=c2 if (gx + gy) % 4 else c3)
    grain = Image.effect_noise((size, size), 18).convert("RGB")
    return Image.blend(img.convert("RGB"), grain, 0.05)


def artist_photo(colors, seed, size=800):
    c1, c2, c3 = colors
    rnd = random.Random(seed)
    img = gradient(size, c2, c3)
    d = ImageDraw.Draw(img, "RGBA")
    for i in range(5):
        x, y, r = rnd.random() * size, rnd.random() * size, size * (0.2 + rnd.random() * 0.25)
        d.ellipse((x - r, y - r, x + r, y + r), fill=(c1, c2, (255, 255, 255))[i % 3] + (150,))
    return img.filter(ImageFilter.GaussianBlur(70))


def song(path: Path, tags: dict, seconds: int, seed: int):
    rnd = random.Random(seed)
    root = rnd.choice([110, 123.47, 130.81, 146.83, 164.81])
    chord = "+".join(f"0.18*sin(2*PI*{root * m:.2f}*t)" for m in (1, 1.25, 1.5, 2))
    expr = f"({chord})*(0.6+0.4*sin(2*PI*{rnd.choice([1, 2])}*t))"
    meta = sum((["-metadata", f"{k}={v}"] for k, v in tags.items()), [])
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i", f"aevalsrc={expr}:s=22050:d={seconds}",
                    "-ac", "1", "-c:a", "libmp3lame", "-b:a", "32k", *meta, str(path)], check=True)


def main(out: Path):
    for n, (artist, album, year, genre, colors, style, songs) in enumerate(LIBRARY):
        adir = out / artist
        bdir = adir / album
        bdir.mkdir(parents=True, exist_ok=True)
        if not (adir / "folder.jpg").exists():
            artist_photo(colors, artist).save(adir / "folder.jpg", quality=88)
        cover(style, colors, album).save(bdir / "cover.jpg", quality=90)
        for i, title in enumerate(songs, 1):
            f = bdir / f"{i:02d} {title}.mp3"
            if not f.exists():
                song(f, {"title": title, "artist": artist, "album_artist": artist, "album": album, "track": i,
                         "date": year, "genre": genre}, 150 + (n * 37 + i * 23) % 110, n * 100 + i)
            if title in LYRICS:
                f.with_suffix(".lrc").write_text(
                    "\n".join(f"[{t // 60:02d}:{t % 60:02d}.00]{line}" for t, line in LYRICS[title]) + "\n")
    print(f"{out}: {len(LIBRARY)} albums, {sum(len(x[6]) for x in LIBRARY)} songs")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
