# Changelog

Store release notes live in [`docs/app-store/releases/`](docs/app-store/releases/).
Versions follow `MARKETING_VERSION` (build `CURRENT_PROJECT_VERSION`) in `ios/project.yml`.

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
