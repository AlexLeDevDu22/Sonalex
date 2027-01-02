# Sonalex extensions

An extension adds something to the iPhone, iPad and Mac app: a page, a button in the player, an entry
in the menu of a song, a section on an artist's page, lights that follow the music… It is made of web
files (HTML, CSS, JavaScript), installed from **Extensions** in the app (profile menu on iPhone,
sidebar on Mac), and can be written and published by anyone.

- [Install one](#install-one)
- [Make one in five minutes](#make-one-in-five-minutes)
- [How it works](#how-it-works)
- [manifest.json](#manifestjson)
- [Permissions and addresses](#permissions-and-addresses)
- [The `sonalex` object](#the-sonalex-object)
- [Pages](#pages)
- [Publish it](#publish-it)
- [Security](#security)

The Android app and the web player don't run extensions yet.

## Install one

**Extensions** lists the catalog ([registry.json](registry.json)). Touch **Get**: the app shows what the
extension asks for, and nothing of it runs before you agree. Its page (gear button) has its settings, its
permissions, which can be taken back one by one, and its removal.

| Extension | |
|---|---|
| [Ambilight](alexledevdu22.ambilight) | The LED strip and the mouse of a Mac follow the music |

## Make one in five minutes

You need Python 3.9 or later, and nothing else.

```sh
git clone https://github.com/AlexLeDevDu22/Sonalex && cd Sonalex/extensions
python3 sonalex-ext.py new octocat.my-extension     # your GitHub name, then the extension's
python3 sonalex-ext.py serve octocat.my-extension   # prints an address
```

In the app, on the same network: **Extensions › Add from an Address…**, and type the address. After a
change, touch **Reload from Its Address** in the extension's page. What it writes with `console.log`, and
its errors, are in **Log** on the same page; an extension added from an address can also be inspected with
Safari's Develop menu.

## How it works

```
octocat.my-extension/
  manifest.json      what it is, what it adds, what it asks for
  background.js      optional: runs as long as the extension is on
  page.html …        its pages, with their own scripts, styles and pictures
```

- **The background script** runs in its own JavaScript machine, without a page (no `document`). It keeps
  running with the screen locked, as long as music plays. That's where connections and logic go.
- **The pages** are shown in a web view when the user opens them. They come and go.
- Both have the same `sonalex` object, and talk to each other with `sonalex.state` and `sonalex.runtime`.

What gets installed is a *package*, `<id>-<version>.sonalexext`: one JSON file with the manifest and every
file, made by `sonalex-ext.py build`.

```json
{ "format": 1, "manifest": { … }, "files": { "background.js": { "text": "…" }, "icon.png": { "base64": "…" } } }
```

10 MB at most. File names use letters, digits, `.`, `-`, `_` and `/`.

## manifest.json

```json
{
  "id": "octocat.my-extension",
  "name": "My Extension",
  "version": "1.0.0",
  "api": 1,
  "description": "What it does, in a sentence.",
  "author": { "name": "octocat", "url": "https://github.com/octocat" },
  "homepage": "https://github.com/octocat/my-extension",
  "license": "MIT",
  "icon": { "symbol": "sparkles", "colors": ["#7b5cff", "#2f80ff"] },
  "platforms": ["ios", "mac"],
  "background": "background.js",
  "permissions": ["player.read"],
  "hosts": ["https://api.example.com"],
  "contributes": { "pages": [{ "id": "main", "title": "My Page", "icon": "sparkles", "file": "page.html" }] }
}
```

| Key | |
|---|---|
| `id` | `<your GitHub name>.<name>`, in lower case. It never changes |
| `name`, `description` | 40 and 200 characters at most |
| `version` | Three numbers. An update is a higher one |
| `api` | `1` |
| `icon` | `symbol` (an [SF Symbol](https://developer.apple.com/sf-symbols/)) on a gradient of `colors`, or `image` (a square picture of the package) |
| `platforms` | `ios` (iPhone, iPad), `mac`. Both when absent |
| `background` | The background script |
| `permissions`, `hosts`, `bonjour` | See [below](#permissions-and-addresses) |

### What it can add (`contributes`)

Icons are names of SF Symbols.

| Key | Each one | |
|---|---|---|
| `pages` | `id`, `title`, `icon`, `file`, `visible` | A full page: in the library and the Mac's sidebar. On iPhone, the user can give one extension a tab |
| `playerButtons` | `id`, `title`, `icon`, `activeIcon`, `visible` | A button in the player. Event `button` |
| `menuItems` | `id`, `title`, `icon`, `on` | An entry in the menu of a `song`, `album`, `artist` or `playlist`. Event `menu` |
| `sections` | `id`, `title`, `file`, `on`, `visible` | A piece of page inside the app's: `home`, `artist`, `album`, `playlist`. As tall as its content |
| `overlay` | `file` (only one) | A transparent page above the whole app. It never receives touches. Permission `overlay` |
| `settings` | `key`, `type`, `title`, `detail`, `value`, … | A form drawn by the app in the extension's page |

`"visible": false` hides something until the script shows it (`sonalex.ui.setPage(id, { visible: true })`):
a page about a device that isn't there only gets in the way.

Types of settings: `toggle`, `text`, `secret` (kept in the keychain), `number`, `slider` (`min`, `max`),
`select` (`options`: `[{ "value": "a", "title": "A" }]`). `value` is the default one.

## Permissions and addresses

| Permission | Gives |
|---|---|
| `player.read` | The song, its cover, the queue, the progress |
| `player.control` | Play, pause, skip, volume, queue |
| `library.read` | Search, artists, albums, songs, playlists, lyrics, covers |
| `library.write` | Favorites, creating playlists and adding to them |
| `audio.levels` | How loud the music is, from bass to treble |
| `audio.stream` | The music itself, sent live to one of the extension's addresses |
| `overlay` | Drawing above the app |

Ask for the least: it's what people read before installing. Storage, pages, buttons, messages and settings
need nothing.

`hosts` are the only addresses it can reach:

| Rule | |
|---|---|
| `https://api.example.com` | This host, on this port (`https://api.example.com:8443` for another) |
| `https://*.example.com` | Its subdomains |
| `local` | The devices of the local network, in http or https: private IP addresses, `.local` names |
| `https://*` | Any website. Only when there's no other way |
| `ask` | None, but `sonalex.net.requestHost(url)` can ask the user for one |

`bonjour` lists the services it looks for (`["_hue._tcp"]`). iOS only finds the types declared by the app
itself: see `NSBonjourServices` in [project.yml](../ios/project.yml), and open an issue if yours is missing.

A permission can be taken back at any time. The call then fails with `error.code === 'permission'` (or
`'host'` for an address): an extension must survive it.

## The `sonalex` object

Every function returns a promise, unless said otherwise. `sonalex.on(event, fn)` returns a function that
stops listening.

### Player

```js
const p = await sonalex.player.get();
// { track, playing, buffering, position, duration, shuffle, repeat: 'off' | 'all' | 'one', volume, remote, source }
sonalex.on('player', (p) => …);    // the same, when the song changes, pauses, moves…
```

`remote`: the music plays on another device, this one is its remote control.

| | |
|---|---|
| `player.queue()` | The next songs (100 at most) |
| `player.artwork({ size })` | The cover as a `data:` URL, or null |
| `player.play()` `pause()` `toggle()` `next()` `previous()` | |
| `player.seek(seconds)` `setVolume(0…1)` `setShuffle(on)` `setRepeat(mode)` | |
| `player.playItems(ids, { startAt, shuffle, title })` | Songs, albums, artists or playlists |
| `player.playNext(ids)` `addToQueue(ids)` | |

An **item** is `{ id, type, title, artist, artists: [{ id, name }], favorite, online }`, with `type` one of
`song`, `album`, `artist`, `playlist`, `genre`; and when known `album: { id, title }`, `duration`, `year`,
`genres`, `plays`, `track`, `count`.

### Library

| | |
|---|---|
| `library.search(text)` | `{ songs, albums, artists, playlists }` |
| `library.list({ type, sort, descending, limit, offset, favorites, artistId, albumId, genreId })` | `sort`: `name`, `added`, `played`, `plays`, `year`, `random`. 50 items by default, 500 at most |
| `library.get(id)` `library.tracks(id)` | An item; its songs |
| `library.lyrics(id)` | `[{ text, start }]`, `start` in seconds or null |
| `library.artwork(id, { size })` | |
| `library.setFavorite(id, on)` `createPlaylist(name, ids)` `addToPlaylist(id, ids)` | |

### Sound

```js
const stop = sonalex.audio.onLevels(({ bands, spectrum, level, bass }) => …, { fps: 30 });
```

`bands`: 4 values, `spectrum`: 48, `level` and `bass`, all from 0 to 1, in time with what is heard (AirPods
included). Nothing comes while the music is paused.

`audio.pipe(socket, { formatMessage, chunk })` sends the sound this device plays to an open socket: mono,
16-bit little-endian samples, in messages of `chunk` seconds (0.02 by default), as they're heard.
`formatMessage` is a text sent first, and whenever the sample rate changes, with `{sampleRate}` replaced.
`audio.stopPipe(socket)` stops.

### Network

```js
const r = await sonalex.net.fetch('https://api.example.com/x', { method, headers, body, json, timeout });
r.status; r.ok; r.headers; await r.json(); await r.text(); await r.bytes(); await r.dataURL();

const socket = sonalex.net.socket('ws://192.168.1.20:81/', { headers });
socket.onopen = () => socket.send('text or Uint8Array');
socket.onmessage = (data) => …;
socket.onclose = (reason) => …;      // also when it couldn't connect
socket.close();

const feed = sonalex.net.events('https://…', { headers });   // text/event-stream
feed.onmessage = (data, { event }) => …;

sonalex.net.browse('_hue._tcp', (services) => …);            // [{ name }], at each change
const { host, port } = await sonalex.net.resolve('_hue._tcp', name);
```

`fetch()` does the same as `sonalex.net.fetch`. Requests carry no cookie, and there is no CORS. 8 sockets and
8 feeds at most; answers of 25 MB at most. `net.hasHost(url)` tells whether an address is allowed.

### Its data

| | |
|---|---|
| `storage.get(key)` `set(key, value)` `remove(key)` | Any JSON value, 5 MB in all. null when there's nothing |
| `secrets.get(key)` `set(key, text)` `remove(key)` | In the device's keychain: tokens, passwords |
| `settings.get()` `set(key, value)` `onChange(fn)` | The form of the manifest |

It stays on the device and is erased with the extension.

### Interface

| | |
|---|---|
| `ui.setPage(id, { title, icon, visible })` | |
| `ui.setButton(id, { title, icon, active, visible })` | `active` shows `activeIcon`, lit |
| `ui.setSection(id, { visible })` | |
| `ui.glow({ on, colors })` | A light along the bottom of the screen, moving with the music. Without colors, the cover's |
| `ui.toast(text, icon)` `ui.haptic(kind)` | `light`, `medium`, `heavy`, `selection`, `success`, `warning`, `error` |
| `ui.confirm({ title, message, ok, cancel, destructive })` | true or false |
| `ui.prompt({ title, message, placeholder, value, ok, cancel })` | The text, or null |
| `ui.openPage(id)` | One of its pages |
| `ui.open({ id })` `ui.open({ artist: 'Name' })` | The app's page about an item |
| `ui.openURL(url)` | The browser. The user is asked first when the address isn’t one of the manifest’s |

### Background and pages

```js
// background.js
sonalex.state.set({ connected: true });
sonalex.runtime.expose({ async connect(address) { … return 'done'; } });

// page.js
sonalex.state.watch((state) => …);                   // right away, then at each change
await sonalex.runtime.call('connect', '192.168.1.2'); // an error thrown there is thrown here
```

`state` is one object, the same everywhere in the extension, kept until the app closes. `runtime.send(message)`
and `runtime.onMessage(fn)` send a message to every other script of the extension.

### Events

| `sonalex.on(…)` | |
|---|---|
| `player` | See above |
| `button` `{ id }` | A player button was touched |
| `menu` `{ id, item }` | A menu entry was chosen |
| `pageOpen` `pageClose` `{ id }` | A page is on screen or not. Good moments to open and close a live feed |
| `active` | true or false: the app is on screen or in the background |
| `network` `{ online, wifi }` | The connection changed |
| `url` `{ url, params }` | `sonalex://extension/<id>?…` was opened: the end of a web sign-in |
| `settings` | The user changed a setting |

`sonalex.info` has `id`, `name`, `version`, `api`, `appVersion`, `platform`, `kind` (`background`, `page`,
`section`, `overlay`), `language` and `device`. `sonalex.item` is what a section is about.

The background script also has `setTimeout`, `setInterval`, `fetch`, `btoa`, `atob`, `TextEncoder`,
`TextDecoder` and `console`; not `document`, `window` or `import`.

## Pages

```html
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="/sonalex.css">
```

`/sonalex.css` gives the look of the app, light and dark: `.card`, `.stack`, `.row`, `.grow`, `.scroll`,
`.segmented`, `button.primary`, `button.selected`, `input.switch`, `.caption`, `.secondary`, `.spinner`, and the
variables `--accent`, `--text`, `--secondary`, `--card`, `--fill`…
([source](../ios/Sonalex/Resources/Extensions/extension-style.css)). It's optional.

- Everything comes from the package: no script, style or font from the web. Pictures and sounds can come from
  the `https://` addresses of the manifest.
- The background is transparent. `<html data-kind="section" data-platform="mac">` tells where the page is.
- No `localStorage` or cookies: use `sonalex.storage`.
- Links open in the browser.
- Put texts that come from elsewhere in the page with `textContent`, never `innerHTML`.

## Publish it

1. Fork this repository, and put your extension in `extensions/<id>/`.
2. `python3 sonalex-ext.py build` checks it, writes the package in `dist/` and updates `registry.json`.
3. Open a pull request with the three. Its checks verify that the package is exactly what the sources make,
   and that only your extensions change.
4. Once reviewed and merged, it's in everybody's catalog. No new version of the app is needed.

An update is the same with a higher `version`. It installs by itself, unless it asks for something more:
the user then has to agree again.

To be accepted, an extension must do what it says and nothing else, have readable sources (no minified or
encrypted code), ask for no more than it needs, say where data goes when it leaves the device, and hold
nothing illegal, hateful or sexual. It can't sell anything, nor imitate Sonalex, Apple or someone else.

Without the catalog, anyone can host a `.sonalexext` file and share
`sonalex://extension/install?url=https://…`. The app then says that nobody reviewed it.

**Something wrong with an extension?** **Report a Problem** in its page opens an issue here. A dangerous one is
added to `blocked` in `registry.json`, which stops it on every device when it next reads the catalog.

## Security

What an extension can't do, whatever it asks for:

- see your password, your Jellyfin session or the address of your server: covers are given as pictures, items as plain descriptions;
- reach an address that isn't in its manifest, even by a redirection;
- read files, other extensions, or the rest of the app;
- run code that isn't in its package: `eval` and its relatives are disabled, and the package must match the catalog's SHA-256;
- pass for the app: its dialogs carry its name, its overlay never receives touches;
- block the app: it runs apart, and is turned off when it stops answering. If the app closes twice in a row while starting extensions, they're all turned off.

What you still have to trust: an extension with both a permission and an address can send there what the
permission gives it. That's why both are shown together before installing.
