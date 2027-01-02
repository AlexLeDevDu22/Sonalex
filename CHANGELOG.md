# Changelog

Store release notes live in [`docs/app-store/releases/`](docs/app-store/releases/).
Versions follow `MARKETING_VERSION` (build `CURRENT_PROJECT_VERSION`) in `ios/project.yml`.

## Unreleased — The living cover, extensions
### iPhone, iPad, Mac (app and lock screen), Android
- **The cover breathes with the song**: its waves are wider, rounder and go further out. When the song
  stops for a moment, the cover is pulled in, smaller than itself and cropped, then springs back out
  with the sound.
- The cover's edges melt into soft light around it, even on detailed covers with a lot of contrast
  (they used to look pixelated).
- **Songs change from inside the visualizer**: the new cover opens in the middle of the old one, with
  the same living outline, until it has covered it. With Sonalex Mix it opens as the two songs blend.
  No more cards coming in from the side.
- **Fixed**: adding an online song to the favorites made its cover and artist disappear from the
  player. The server now waits until Jellyfin has read them, and the apps keep what they knew.

### Extensions
iPhone, iPad and Mac only for now.

- **Extensions**: anyone can add something to the app (a page, a button in the player, an entry in a
  song's menu, a section on an artist's page, lights that follow the music…) and publish it for
  everyone. **Extensions** in the profile menu (sidebar on the Mac) lists the catalog, kept in
  [`extensions/`](extensions/) in this repository, and installs in two taps.
- **They ask first**: before installing, the app shows what an extension may see and the addresses it
  may reach. Each permission can be taken back. An extension never gets the password, the Jellyfin
  session or the server's address, and only runs the code that was reviewed.
- **Ambilight is now an extension** and no longer part of the app: nothing of it loads for those who
  don't have the lights. Same page, only in the tab bar when a Mac with lights is found on the
  network, same bulb in the player. After installing it, the Mac has to be
  paired once more.
- **Make one**: [`extensions/README.md`](extensions/README.md) describes the format and everything an
  extension can do; `extensions/sonalex-ext.py` starts, checks, tries and packages one.
- The app is now compiled by GitHub at each change, for iPhone and Mac.

## 1.4 (build 6) — Widgets, instant playlists, offline playlists, "Add to …?" after a favorite, no skips when the network drops
Every change ships on **iOS, Android and the web app** (the lock screen is Mac only; the widgets are
for iPhone, iPad, Mac and Android).

Widgets
- **Now Playing** (small, medium, large): the cover melting into its own colors, the progress (it
  moves by itself on iPhone and Mac), play / pause, previous, next and ★ without opening the app,
  and the device it plays on. On the iPhone's Lock Screen too: round, rectangular, inline.
- **Song of the Moment** (small, medium): the record half out of its sleeve, how many times you
  played it this week, and a tap to play it.
- **On Repeat** (medium, large): your most played songs of the last 7 days (30 when the week was
  quiet), ranked, each one playable. Counted on the server, so every device adds up
  (`/api/me/top`); without it, what was played on this device.
- **Artist of the Day** (small, medium): opens their page; the medium one plays them.
- No "Up Next" anywhere: no spoilers. The widgets never sign in: the app hands them the titles and
  pictures (App Group on Apple), and signing out empties them.

Visualizer in Now Playing (iOS, Mac, Android)
- **The same waves in the app**, behind the player's controls: they follow the song playing here, or
  on the device being controlled; fainter behind the lyrics and the queue, nearly flat when paused.
- **The cover bursts out of its frame** with the sound (phones, Mac, lock screen): its own edge
  pixels are stretched outwards in a shape that jumps on the beats, so the cover itself seems to
  widen, without ever zooming the picture. On a phone it replaces the waves (low ones stay under the
  lyrics). Black edges light up as they go out.
- **Much livelier**: faster attack, more contrast between what's steady and what hits, and each beat
  kicks everything through a loose spring. The waves take the colors of the cover's bottom edge.
- Android now measures the sound it plays (no permission needed) and shares it, so the Mac's lock
  screen and the other devices show the real spectrum of a song playing on Android too.
- **Android, Mix**: the server's pieces are ALAC, which many Android devices can't decode, so Mix
  played in silence there. The plain player now keeps the song on those devices.

Playlists
- **Playlists show at once**, on every screen (library, sidebar on the Mac, Home, the Add to a
  Playlist picker): the last list kept on the device is shown immediately, offline too, and
  refreshed in the background. Adding a song no longer wipes the whole cache (only that
  playlist's songs are refreshed), so the other playlists stay instant and available offline.
- **Offline, a playlist still opens — with only the songs on the device**: the count says
  "Offline · N songs", Play / Shuffle play those, and a playlist with none of them says so.
- **Add to a Playlist is sorted by recently used — on any device**: the server remembers when each
  playlist was last played from or added to (`/api/me/playlists/recent`), so the Mac (Catalyst),
  the iPhone, Android and the web show the same order.
- **"Add to X?" after ★**: when you favorite a song and most of its main artist's other songs are
  already in one or more of your playlists, a popup offers to add it there too (up to three,
  with "Not Now"). It's asked ahead — for the song playing and the next one — so it shows at
  once; never twice for the same song, never for a playlist that already has it, never for
  Listen Later or a friend's read-only playlist (`/api/me/playlist-suggestions/{id}`).

Search
- **Finding a song in a playlist by artist works**: the search looks at the title, every artist
  (featured ones included), the album artist and the album, ignores accents, case and
  punctuation ("beyonce" finds Beyoncé, "ac dc" finds AC/DC) and takes the words in any order.
  Same in Add Songs, the artists list (iOS, Android) and the web app's new "search in playlist".

Featured artists
- **Featured artists were missing on older songs** (only the main artist showed): files
  downloaded before mid-October were tagged with the main artist alone (a few hundred songs). A repair
  (`utils/repair_featured_artists.py`) fills in the featured artists from the song's Deezer
  version (title, main artist and length must match) or from "(feat. …)" in the title, then
  rescans Jellyfin; it now also runs every night (Full refresh → "Artistes en featuring").

Artist pages
- **Monthly listeners** under the artist's name (library and online pages; the web app too).
  Spotify's API only gives followers, so the server reads the number on the artist's public page,
  keeps it 12 hours, and shows nothing when it isn't found (`GET /api/artist/{id}/listeners`).

Mac app
- **The player bar stays on every page**: opening an album, an artist or a playlist hid it, with
  the lyrics / queue panel. Both now sit outside the page area; the bar spans the whole window.

Playback on a bad connection
- **No more skipping or jumping when the network drops**: a streamed song that stalls or fails now
  makes the app ask the server first. The server answers → the song itself is broken, next one
  (as before). No answer → playback **pauses right where it was, with a spinner and a "No
  Connection" popup** (once per outage), and **resumes by itself at the same spot** as soon as
  the server answers again. Pausing by hand stops the wait; choosing another song plays it (the
  downloaded ones offline). iOS, Android and the web player alike.

Speed (iOS first)
- Always-fresh lists (favorites…) show their last answer at once while the new one loads; playlist
  pages open from the cache; the playlist list, recents and suggestions are fetched in the
  background at launch and when the app comes back.

Mac lock screen (redesigned)
- **A real visualizer**: three waves of light in the cover's colors rise from the bottom of the
  screen (up to about two thirds of it), drawn by the song's real spectrum, and dip around the login. The pools of light breathe
  with their own part of the sound. Calm songs stay calm.
- **The playlist is shown** under the artist when the song comes from one: yours, an online one or
  a mix (not for a song queued by hand).
- **Keep Screen On** (button, top right): the locked Mac no longer turns its screen off after a few
  seconds. Remembered; lets go once the music has been paused for 5 minutes.
- **The whole screen, with holes for the login**: the design now covers everything but the exact
  shapes of macOS's login, measured on photos of the real lock screen — the round profile picture
  (ringed in white) and the password field. At rest your name is under the picture; the field opens
  as soon as you type or bring the mouse near it. (If macOS moves them: `lockScreenLoginX` /
  `lockScreenLoginY` in the app's defaults, in points.)
- **A new layout around it**: with lyrics, a much bigger cover on the left with the title, progress
  and controls under it, large lyrics on the right, the clock bottom right on the login's line.
  Without lyrics, the cover and controls are centered above the login.
- **Responsive**: every size comes from the screen (one design unit), from a 13" MacBook to a
  5K or ultrawide display — no fixed sizes, and the layout glides to its new place when lyrics
  arrive or another device starts playing.
- **A calmer, richer backdrop**: the cover dissolved into large fields of color with soft pools of
  light in its colors, slowly drifting — no rings, dust or blinking halo. The cover lights the
  backdrop under it, and so does the login; only songs that hit make it breathe, a little.
- **Lyrics like Apple Music**: lines further from the one being sung are dimmer and softly out of
  focus, long lines break into even halves (no word left alone), instrumental breaks show three
  breathing dots, and the word-by-word effects stay (smooth
  fill for calm songs, punching words for rap).
- **Plain glyph controls** (no circles), dimmed when the mouse is still but never hidden; the star
  sits at the end of the title row.

Server
- New: `GET /api/me/playlists/recent`, `GET /api/me/playlist-suggestions/{itemId}`; play reports
  take an optional `sourceId` ("playlist:…"); `/api/me/playlists/containing/{id}` uses a cached,
  lighter index (re-checked on every hit).

## 1.4 (build 5) — Android app, friends' songs everywhere, no duplicates, steadier online music
Android
- **A native Android app**, a clone of the iOS one (Kotlin + Jetpack Compose + Media3), **free software
  only, no Google services**: runs on de-Googled phones (GrapheneOS…) from Android 7, ready for
  F-Droid. Same screens and features as iOS (Home, New, Library, Search, album / artist / playlist
  pages, Now Playing with lyrics and queue, friends, sharing, custom covers, downloads, offline mode,
  Connect hand-off with iOS devices, Android Auto browsing) — all but the Ambilight effect.
- Every change below ships on **both iOS and Android**.

Friends' songs
- **A song a friend already has is never fetched from YouTube again**: search, streaming, saving and
  mixes now recognise it even under another id (its Deezer version, another album's release) by
  title + artist + duration, and play it straight from their file. Saving it is instant (a shared
  file on disk, stored once for everyone).
- **Favorite any song from a friend's shared playlist** — it used to fail with a 404. Each person
  keeps their own favorites; the song is linked into your library (no second copy). Works even from
  older app builds (the server handles it).
- **Home → "Listening Now"**: the friends shelf only shows friends playing something right now,
  refreshed every 30 s, and hides when nobody is listening.

Playlists
- **No song twice in a playlist**: existing duplicates were removed (first place kept), and adding
  a song that's already there — or a friend's copy of it — is refused by the server, for every app
  version and for the Deezer / Spotify syncs.
- **Add to a Playlist shows ✓ "Already added"** on the playlists that have the song; tapping one just
  says "Already in …".

Search & Home
- **Search shows a loader at once**: typing a new search clears the previous results and shows the
  spinner until the new ones arrive.
- **Faster online search**: the server no longer rebuilds its ~12 s library index in the middle of a
  search (it refreshes in the background), and saving an online song no longer waits on it either.
- **Song of the moment counts real listens** only (≥ 30 s or half the song, once per 10 min, recent
  listens weigh more, a newly added song gets a boost) — no more spam-clicks or skipped songs.
- **The Artists list loads again** (and its search): Jellyfin took ~25 s to count each artist's
  albums, past the apps' timeout; the count is no longer asked for.

Online music (YouTube)
- **YouTube sign-in for the server**: cookies uploaded to `/srv/sonalex/secrets/youtube-cookies.txt`
  are used by yt-dlp (on a working copy, so the login survives), with yt-dlp 2026.12.6 and the Deno
  runtime it now needs.
- **Gentler on YouTube**: after a bot check the server pauses YouTube for 20 min instead of hammering
  it, background downloads are spaced 20 s apart, and fewer retries per song.

Mac
- **Menu bar icon when the window is closed**: close Sonalex's window (not ⌘Q) and the logo's
  note appears in the menu bar — the app keeps running, the music goes on and Atoll stays
  connected. Click it for a full player: cover, title, ★ favorite, a progress bar you can click
  or drag, shuffle · ⏮ ⏯ ⏭ · repeat, the volume, **Play On** (move the music from the iPhone to
  this Mac in one click) and a live spectrum in the cover's colors (no Up Next: no spoilers). Right-click for a menu (Shuffle,
  Repeat, Favorite, Play On ▸, Open Sonalex, Quit). It goes away as soon as the window is back.
- **Lock screen player**: when the Mac locks, what's playing — on the Mac or on the iPhone —
  takes the screen (macOS's clock and Now Playing widget are covered; Sonalex draws its own
  clock): a living backdrop made of the cover itself (slowly turning, softly warped), a halo in
  the colors of the cover's edges, and only as much motion as the song calls for — barely any for
  a ballad, the bass and beats felt for a club track (from the genre, refined by the sound). The
  big cover, the **synced lyrics sung word by word** — a smooth karaoke fill for calm songs,
  words that light up one by one for pop, and for **rap each word punches in** on the attack of
  the voice — on as many lines as a verse needs, the progress, the controls (shuffle, ⏮ ⏯ ⏭,
  repeat, favorite) and where it plays. The bottom of the screen stays see-through so macOS's
  login and password field are always visible. Moving the mouse shows the controls.
  On by default; Music Service → This Mac → **Lock Screen Player**. (Uses a private macOS API,
  like Atoll: only in the Mac app installed from Xcode — Debug —, left out of Release archives
  for the Mac App Store.)
- The menu bar plug-in never loaded (in a Catalyst app SwiftUI is the iPad one, without
  `NSHostingView`): it's now AppKit, Core Animation and Metal only.
- The iPhone sends its real spectrum (FFT) with its visualizer levels through Connect, so the
  Mac's lock screen moves with what the iPhone plays.
- `sonalex://` links from Atoll are taken without opening a window again (only `musique://` was).

Fixes (Android)
- Sheets open fully expanded, the keyboard hides after sign-in, transparent navigation bar, lyrics fade.

## 1.3 (build 4) — Playlist sharing, web sign-up & away-from-home playback
Playlist sharing (same server)
- **Share a playlist with other people on the server**, each **view-only** or allowed to **edit**;
  you stay the owner. From a playlist → ⋯ → **Share…** (iOS) or **Partager** (web). A shared
  playlist shows **"Shared by X"**; your Playlists list keeps **yours first, friends' after**.
  Backed by Jellyfin's native per-user playlist access; a Sonalex registry remembers who owns what.
- **Upload your own playlist cover** (owner or an editor): playlist → ⋯ → **Change Cover…** (iOS)
  or **Cover** (web). It's squared and re-encoded server-side, and a sync never overwrites it.

Web app
- **Create an account from the web** (for people without the iOS app, e.g. Android): name + password
  (+ optional Deezer/Spotify), which raises a join request the server owner approves — same flow as
  the app.
- **A real play queue**: a Queue panel to see what's next, jump to a track or drop upcoming ones, and
  **shuffle now actually reorders** the upcoming songs.
- Playlist **sharing UI** (manage access, "Shared by X" badge).

Playback & connection
- **No more re-buffering when you go back then forward**: the player now keeps the items it already
  prepared and reuses them instead of rebuilding a song from scratch each time the queue is rebuilt
  (AVQueuePlayer is forward-only, so every move backwards used to drop the preloaded next track).
  Going back to a song you just heard — or returning to the one that was preloaded — is instant.
- **Fallback address**: set a direct address (e.g. your server's IP) used automatically when the main
  one is blocked on a network (some train / hotel Wi-Fi). Switches to it until you change network,
  then back on its own. Settings → **Fallback Address**.
- **Favourites & add-to-playlist now stick** even if you close the app right after (a background task
  lets the write finish; an online song is saved by the server regardless).

Fixes
- **Artist of the Day is back**: it was silently empty (the main server process read an empty track
  list); it now reads your real library and is biased to your favourite artists, per user.

## 1.2 (build 3) — Queue, social, playlists & playback polish
Queue
- **Up Next, two queues like Spotify**: songs you add by hand ("Play Next" / "Add to Queue") wait
  in their own **Queue** section, ahead of the automatic up-next (the rest of the playlist/station).
  Add-to-Queue no longer buries them after the recommendations.
- **Swipe to skip** on the mini-player now animates: the bar follows your finger with a ◀ / ▶ hint
  and a tick when you've swiped far enough.

Playlists
- **Private by default**: a playlist you make is yours only — other users on the server no longer
  see it. Existing playlists are made private on first launch.
- **Rename** an imported playlist with your own name (keeps its real Spotify/Deezer name for syncing).
- **Covers** come from the source service (Spotify/Deezer), with a distinct-album mosaic as a
  fallback — no more the same album four times.
- **Newest additions on top**, and a **search field inside a playlist**.

Social
- **A friend is listening**: any song a friend is playing right now lights up in your library and
  playlists with a live equalizer.
- A friend's **top songs are playable** even when you don't own them (they stream from the catalog),
  and you can add them to your queue or a playlist.
- **Your own profile** is one tap away, from the avatar at the top-right of Friends.
- Hidden accounts (e.g. a review account) no longer appear in Friends.

Home, search & library
- **Your Playlists** sit at the top of Home.
- **Artist of the Day** is back, chosen from your **favourite** artists first.
- **Search puts your favourites first** (after an exact title match).
- **Listen Later**: a self-tending playlist — stash songs to hear later; it only keeps songs that
  aren't favourites, and favouriting one removes it automatically.
- **Only Liked Songs** toggle per person (Profile → music service): off, your whole library syncs in.

Playback
- **Now Playing stays in sync with iOS**: pausing (including with Mix on) and unplugging a speaker
  now show correctly on the lock screen / Control Center, instead of still looking like it's playing.
- The progress bar no longer shows full before a song's length is known; streamed songs keep their
  buffer while paused, so resuming doesn't reload.

## 1.1 (build 2) — CarPlay
- **CarPlay** audio interface: Recent, Playlists, Albums, Artists, Search, Favorites, and the
  system Now Playing with shuffle/repeat and Up Next. Needs Apple's `carplay-audio` entitlement
  to ship — see `docs/app-store/CARPLAY.md`.
- Playback no longer skips to another song when the connection drops (keeps and resumes the
  same track).
- Downloaded songs / offline mode load immediately; faster search; next cover prefetched.
- More reliable album/artist artwork loading.

## 1.0 (build 1) — First release
- Music player for a Jellyfin server: library, player, synced lyrics, queue, smart shuffle,
  gapless, downloads, AirPlay / lock screen / Dynamic Island, iPhone + iPad + Mac.
- Optional Sonalex server: Mix (DJ transitions) and Connect (multi-device).
