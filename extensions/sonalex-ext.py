#!/usr/bin/env python3
"""Makes Sonalex extensions. Only needs Python 3.9 or later.

  sonalex-ext.py new author.name     a working extension to start from
  sonalex-ext.py check [folder…]     finds the mistakes the app would refuse
  sonalex-ext.py build [folder…]     checks, then writes dist/<id>-<version>.sonalexext and registry.json
  sonalex-ext.py serve folder        serves the package on your network, to try it in the app

The format is documented in README.md. The same rules are in the app: ios/Sonalex/Extensions/ExtensionManifest.swift.
"""
import argparse
import base64
import datetime
import hashlib
import http.server
import json
import re
import socket
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
API = 1
MAX_SIZE = 10 << 20
PERMISSIONS = ["player.read", "player.control", "library.read", "library.write", "audio.levels", "audio.stream", "overlay"]
PLATFORMS = ["ios", "mac"]
MENU_PLACES = ["song", "album", "artist", "playlist"]
SECTION_PLACES = ["home", "artist", "album", "playlist"]
SETTINGS = ["toggle", "text", "secret", "number", "slider", "select"]
TEXT = {".html", ".htm", ".js", ".mjs", ".css", ".json", ".svg", ".txt", ".md"}
ID = re.compile(r"[a-z0-9][a-z0-9-]{1,38}\.[a-z0-9][a-z0-9-]{1,38}")
FILE = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*")
VERSION = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)")
SYMBOL = re.compile(r"[a-z0-9]+(\.[a-z0-9]+)*")
KEYS = {"id", "name", "version", "api", "description", "author", "homepage", "license", "icon", "platforms", "background",
        "permissions", "hosts", "bonjour", "contributes"}
CONTRIBUTES = {"pages", "playerButtons", "menuItems", "sections", "overlay", "settings"}


class Problem(Exception):
    pass


def valid_host(rule):
    if rule in ("local", "ask", "https://*"):
        return True
    m = re.fullmatch(r"https://((?:\*\.)?)([a-z0-9.-]+|\[[0-9a-f:]+\])(?::(\d+))?", rule)
    return bool(m) and (not m[1] or "." in m[2]) and (not m[3] or 1 <= int(m[3]) <= 65535)


def read(folder):
    """The files of an extension, as the app will get them: everything but hidden files and README/preview."""
    files = {}
    for path in sorted(folder.rglob("*")):
        name = path.relative_to(folder).as_posix()
        if path.is_symlink():
            raise Problem(f"{name}: links aren’t allowed")
        if not path.is_file() or any(part.startswith(".") for part in path.relative_to(folder).parts):
            continue
        if name in ("manifest.json", "README.md") or name.startswith("preview"):
            continue
        files[name] = path.read_bytes()
    return files


def check(folder):
    """(manifest, files, warnings), or a Problem with everything that's wrong."""
    errors, warnings = [], []
    path = folder / "manifest.json"
    if not path.is_file():
        raise Problem("manifest.json is missing")
    try:
        manifest = json.loads(path.read_text("utf-8"))
    except ValueError as error:
        raise Problem(f"manifest.json: {error}")
    if not isinstance(manifest, dict):
        raise Problem("manifest.json must be an object")
    files = read(folder)

    def need(condition, message):
        if not condition:
            errors.append(message)
        return condition

    def texts(key):
        value = manifest.get(key, [])
        return value if need(isinstance(value, list) and all(isinstance(v, str) for v in value), f"{key}: a list of texts") else []

    for key in manifest.keys() - KEYS:
        warnings.append(f"“{key}” isn’t used by the app")
    for key in ("id", "name", "version"):
        need(isinstance(manifest.get(key), str), f"{key} is missing")
    if errors:
        raise Problem("\n".join(errors))
    need(ID.fullmatch(manifest["id"]), "id: author.name, in lower-case letters, digits and dashes")
    need(1 <= len(manifest["name"]) <= 40, "name: 1 to 40 characters")
    need(VERSION.fullmatch(manifest["version"]), "version: three numbers (1.0.0)")
    need(type(manifest.get("api")) is int and 1 <= manifest["api"] <= API, f"api: {API}")
    need(isinstance(manifest.get("description"), str) and len(manifest["description"]) <= 200, "description: a text, 200 characters at most")
    author = manifest.get("author")
    need(isinstance(author, dict) and isinstance(author.get("name"), str), "author: { \"name\": …, \"url\": … }")
    for permission in texts("permissions"):
        need(permission in PERMISSIONS, f"permissions: “{permission}” doesn’t exist ({', '.join(PERMISSIONS)})")
    for host in texts("hosts"):
        need(valid_host(host), f"hosts: “{host}” (https://host, https://*.host, https://*, local or ask)")
    for service in texts("bonjour"):
        need(re.fullmatch(r"_[a-z0-9-]{1,15}\._(tcp|udp)", service), f"bonjour: “{service}” (like _hue._tcp)")
    for platform in texts("platforms"):
        need(platform in PLATFORMS, f"platforms: “{platform}” ({', '.join(PLATFORMS)})")

    def file(name, where):
        need(isinstance(name, str) and name in files, f"{where}: the file “{name}” doesn’t exist")

    def symbol(name, where):
        need(isinstance(name, str) and SYMBOL.fullmatch(name), f"{where}: the name of an SF Symbol")

    icon = manifest.get("icon") or {}
    if need(isinstance(icon, dict), "icon: { \"symbol\": …, \"colors\": […] } or { \"image\": … }"):
        if icon.get("image"):
            file(icon["image"], "icon.image")
        elif icon:
            symbol(icon.get("symbol"), "icon.symbol")
        for color in icon.get("colors", []):
            need(re.fullmatch(r"#[0-9a-fA-F]{6}", str(color)), f"icon.colors: “{color}” (like #7b5cff)")
    if "background" in manifest:
        file(manifest["background"], "background")

    adds = manifest.get("contributes", {})
    if need(isinstance(adds, dict), "contributes must be an object"):
        for key in adds.keys() - CONTRIBUTES:
            warnings.append(f"contributes.{key} isn’t used by the app")
        ids = []
        for kind in ("pages", "playerButtons", "menuItems", "sections"):
            for entry in adds.get(kind, []):
                where = f"contributes.{kind}"
                if not need(isinstance(entry, dict) and isinstance(entry.get("id"), str), f"{where}: each one needs an id"):
                    continue
                ids.append(entry["id"])
                where += f" “{entry['id']}”"
                if kind != "sections":
                    need(isinstance(entry.get("title"), str) and entry["title"], f"{where}: a title")
                if kind in ("pages", "sections"):
                    file(entry.get("file"), where)
                if kind == "playerButtons" or "icon" in entry:
                    symbol(entry.get("icon"), where)
                if kind in ("menuItems", "sections"):
                    places = MENU_PLACES if kind == "menuItems" else SECTION_PLACES
                    need(entry.get("on") and set(entry["on"]) <= set(places), f"{where}: on: some of {', '.join(places)}")
        need(len(ids) == len(set(ids)), "contributes: two of them have the same id")
        need(len(ids) <= 40, "contributes: 40 at most")
        if (adds.get("playerButtons") or adds.get("menuItems")) and "background" not in manifest:
            warnings.append("buttons and menu items need a background script to do something")
        if adds.get("overlay"):
            file(adds["overlay"].get("file"), "contributes.overlay")
            need("overlay" in manifest.get("permissions", []), "contributes.overlay needs the “overlay” permission")
        for setting in adds.get("settings", []):
            where = f"contributes.settings “{setting.get('key')}”"
            need(setting.get("key") and setting.get("title"), f"{where}: a key and a title")
            need(setting.get("type") in SETTINGS, f"{where}: type: {', '.join(SETTINGS)}")
            if setting.get("type") == "select":
                need(all(isinstance(o, dict) and "value" in o and "title" in o for o in setting.get("options", [None])),
                     f"{where}: options: [{{ \"value\": …, \"title\": … }}]")

    for name, data in files.items():
        need(FILE.fullmatch(name) and len(name) <= 200, f"{name}: only letters, digits, dots, dashes and underscores")
        if Path(name).suffix in (".js", ".mjs", ".html"):
            text = data.decode("utf-8", "replace")
            if re.search(r"<script[^>]+src=[\"']?(https?:)?//", text):
                errors.append(f"{name}: scripts from the web aren’t allowed, put them in the package")
            if re.search(r"\beval\s*\(|\bnew\s+Function\s*\(", text):
                errors.append(f"{name}: eval and new Function are disabled in the app")
    if errors:
        raise Problem("\n".join(errors))
    return manifest, files, warnings


def package(manifest, files):
    """The .sonalexext file: always the same bytes for the same files."""
    content = {}
    for name in sorted(files):
        data = files[name]
        try:
            if Path(name).suffix.lower() not in TEXT:
                raise ValueError
            content[name] = {"text": data.decode("utf-8")}
        except ValueError:
            content[name] = {"base64": base64.b64encode(data).decode()}
    out = json.dumps({"format": 1, "manifest": manifest, "files": content}, ensure_ascii=False, separators=(",", ":")).encode()
    if len(out) > MAX_SIZE:
        raise Problem(f"{len(out) / 1e6:.1f} MB: 10 MB at most")
    return out


def folders(names):
    if names:
        return [Path(name).resolve() for name in names]
    return sorted(p.parent for p in HERE.glob("*/manifest.json"))


def check_all(names):
    found, failed = [], False
    for folder in folders(names):
        try:
            manifest, files, warnings = check(folder)
            if folder.parent == HERE and folder.name != manifest["id"]:
                raise Problem(f"the folder must be called {manifest['id']}")
            data = package(manifest, files)
        except Problem as problem:
            failed = True
            print(f"✗ {folder.name}")
            for line in str(problem).splitlines():
                print(f"    {line}")
            continue
        print(f"✓ {manifest['id']} {manifest['version']} ({len(data) / 1000:.1f} kB)")
        for warning in warnings:
            print(f"    note: {warning}")
        found.append((folder, manifest, data))
    if failed:
        sys.exit(1)
    return found


def build(names, verify=False):
    found = check_all(names)
    dist, registry_file = HERE / "dist", HERE / "registry.json"
    registry = json.loads(registry_file.read_text("utf-8")) if registry_file.exists() else {"format": 1, "extensions": [], "blocked": []}
    entries = {e["id"]: e for e in registry["extensions"]}
    for folder, manifest, data in found:
        if folder.parent != HERE:
            target = folder / f"{manifest['id']}-{manifest['version']}.sonalexext" if folder.is_dir() else None
            target.write_bytes(data)
            print(f"  → {target}")
            continue
        name = f"{manifest['id']}-{manifest['version']}.sonalexext"
        digest = hashlib.sha256(data).hexdigest()
        old = entries.get(manifest["id"])
        if old and old["version"] == manifest["version"] and old["sha256"] != digest:
            if verify:
                sys.exit(f"{manifest['id']}: dist/ and registry.json don’t match the sources: run sonalex-ext.py build")
            print(f"  {manifest['id']}: the files changed but not the version: fine before it’s published, "
                  "otherwise raise “version” or nobody gets the change")
        entry = {key: manifest[key] for key in ("id", "name", "version", "api", "description", "author", "homepage", "icon", "platforms")
                 if key in manifest}
        entry.update(url=f"dist/{name}", sha256=digest, size=len(data), source=folder.name)
        if verify:
            if old != entry or not (dist / name).is_file() or (dist / name).read_bytes() != data:
                sys.exit(f"{manifest['id']}: dist/ and registry.json don’t match the sources: run sonalex-ext.py build")
            continue
        dist.mkdir(exist_ok=True)
        for stale in dist.glob(f"{manifest['id']}-*.sonalexext"):
            stale.unlink()
        (dist / name).write_bytes(data)
        entries[manifest["id"]] = entry
    if verify:
        print("dist/ and registry.json match the sources")
        return
    registry["extensions"] = sorted(entries.values(), key=lambda e: e["name"].lower())
    text = json.dumps(registry, ensure_ascii=False, indent=2) + "\n"
    if not registry_file.exists() or registry_file.read_text("utf-8") != text:
        registry_file.write_text(text, "utf-8")


def serve(name, port):
    folder = Path(name).resolve()
    check_all([folder])

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            # Read again at each request: change a file, touch “Reload” in the app.
            try:
                manifest, files, _ = check(folder)
                data, status = package(manifest, files), 200
            except Problem as problem:
                data, status = str(problem).encode(), 500
                print(f"✗ {problem}")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        try:
            probe.connect(("192.168.1.1", 9))  # sends nothing: only asks which address is used
            address = probe.getsockname()[0]
        except OSError:
            address = "127.0.0.1"
    print(f"\nIn Sonalex: Extensions › Add from an Address…\n\n    http://{address}:{port}/\n\n"
          "Then “Reload from Its Address” in the extension’s page after each change. Ctrl-C to stop.\n")
    try:
        http.server.ThreadingHTTPServer(("", port), Handler).serve_forever()
    except KeyboardInterrupt:
        pass


TEMPLATE = {
    "background.js": """'use strict';
// Runs as long as the extension is on, even in the background while music plays.

let count = 0;

sonalex.on('player', ({ track, playing }) => {
  if (!track || !playing || sonalex.state.get().last === track.id) return;
  count += 1;
  // The pages see the same state.
  sonalex.state.set({ last: track.id, title: track.title, count });
});

sonalex.runtime.expose({
  reset() {
    count = 0;
    return sonalex.state.set({ count });
  },
});
""",
    "page.html": """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="/sonalex.css">
</head>
<body class="stack">
<section class="card">
  <h2 id="title">Play something</h2>
  <p class="secondary"><span id="count">0</span> songs since the app opened</p>
  <button class="primary" id="reset">Start Over</button>
</section>
<script src="page.js"></script>
</body>
</html>
""",
    "page.js": """'use strict';

sonalex.state.watch(({ title, count }) => {
  if (title) document.querySelector('#title').textContent = title;
  document.querySelector('#count').textContent = count || 0;
});

document.querySelector('#reset').onclick = () => sonalex.runtime.call('reset');
""",
}


def new(identifier):
    if not ID.fullmatch(identifier):
        sys.exit("The id is your GitHub name and the extension’s, in lower case: octocat.my-extension")
    folder = HERE / identifier
    if folder.exists():
        sys.exit(f"{folder} already exists")
    folder.mkdir()
    author, name = identifier.split(".", 1)
    manifest = {
        "id": identifier, "name": name.replace("-", " ").title(), "version": "1.0.0", "api": API,
        "description": "What it does, in a sentence.", "author": {"name": author, "url": f"https://github.com/{author}"},
        "license": "MIT", "icon": {"symbol": "sparkles", "colors": ["#7b5cff", "#2f80ff"]},
        "background": "background.js", "permissions": ["player.read"],
        "contributes": {"pages": [{"id": "main", "title": name.replace("-", " ").title(), "icon": "sparkles", "file": "page.html"}]},
    }
    (folder / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", "utf-8")
    for file, text in TEMPLATE.items():
        (folder / file).write_text(text, "utf-8")
    print(f"{folder}\nTry it: {Path(sys.argv[0]).name} serve {identifier}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("new").add_argument("id")
    commands.add_parser("check").add_argument("folders", nargs="*")
    b = commands.add_parser("build")
    b.add_argument("folders", nargs="*")
    b.add_argument("--verify", action="store_true", help="only tells whether dist/ and registry.json are up to date")
    s = commands.add_parser("serve")
    s.add_argument("folder")
    s.add_argument("--port", type=int, default=8790)
    args = parser.parse_args()
    if args.command == "new":
        new(args.id)
    elif args.command == "check":
        check_all(args.folders)
    elif args.command == "build":
        build(args.folders, args.verify)
    else:
        serve(args.folder, args.port)


if __name__ == "__main__":
    main()
