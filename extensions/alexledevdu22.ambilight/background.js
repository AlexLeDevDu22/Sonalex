'use strict';
// Talks to the Ambilight server of the Mac (LED strip + mouse): finds it on the network, pairs with
// it, tells it the song, and streams it the sound while "Lights to the Music" is on.
// The page (lights.js) only shows `sonalex.state` and calls the functions exposed at the end.

const { net, player, state, storage, secrets, ui, audio, runtime } = sonalex;
const SERVICE = '_ambilight._tcp';

let base = null;          // http://192.168.1.25:8787
let macName = null;       // its Bonjour name, to find it again when its address changes
let token = null;
let info = null;
let reachable = false;
let connection = 'searching'; // searching, online, reconnecting, offline
let failures = 0;
let config = null;
let catalog = null;
let live = null;
let discovered = [];
let musicMode = false;
let pairingId = null;
let now = { track: null, playing: false, remote: false };

const isPaired = () => token !== null && !(info && info.paired === false);
const isOn = () => !!((live && live.leds && live.leds.running) || (live && live.mouse && live.mouse.running));
/** The bulb of the player and the switch of the page: lights on *and* following the music. */
const musicActive = () => musicMode && isOn();
const isStreaming = () => musicMode && isPaired() && reachable && now.playing && !!now.track && !now.remote;

// MARK: What the app shows

const shown = {};
function changed(key, value) {
  const json = JSON.stringify(value);
  if (shown[key] === json) return false;
  shown[key] = json;
  return true;
}

function publish() {
  const values = {
    base, reachable, connection, config, catalog, discovered,
    computer: (info && info.computer) || 'Mac',
    paired: isPaired(), musicActive: musicActive(), streaming: isStreaming(),
    track: now.track && { id: now.track.id, title: now.track.title, artist: now.track.artist },
  };
  const patch = {};
  for (const key of Object.keys(values)) if (changed(key, values[key])) patch[key] = values[key];
  if (Object.keys(patch).length) state.set(patch);

  // The page is only there when a Mac with lights is (before that, it's reached from the extension's
  // own screen), the button once paired.
  const page = { visible: reachable };
  if (changed('page', page)) ui.setPage('lights', page);
  const button = { visible: reachable && isPaired(), active: musicActive() };
  if (changed('button', button)) ui.setButton('music', button);
  const glow = { on: isStreaming(), colors: isStreaming() ? paletteColors() : [] };
  if (changed('glow', glow)) ui.glow(glow);
}

function publishLive() { state.set({ live }); publish(); }

/** What the LEDs show, when known. Empty for the "cover" palette without live data: the app then uses the cover. */
function paletteColors() {
  const current = live && live.leds && live.leds.palette;
  if (current && current.length >= 2) return current;
  const id = config && config.leds && config.leds.palette;
  const palette = id && id !== 'cover' && ((catalog && catalog.palettes) || []).find((p) => p.id === id);
  return (palette && palette.colors) || [];
}

// MARK: Requests

const authorization = () => (token ? { Authorization: `Bearer ${token}` } : {});

async function fetchInfo(address, withToken, timeout = 3) {
  const r = await net.fetch(`${address}/api/info`, { timeout, headers: withToken ? authorization() : {} });
  if (!r.ok) throw new Error(`HTTP ${r.status}`);
  return r.json();
}

async function api(path, { json, method, auth = true, timeout = 6 } = {}) {
  if (!base) throw new Error('Mac not found.');
  const r = await net.fetch(base + path, { method, json, timeout, headers: auth ? authorization() : {} });
  if (r.status === 401) {
    forgetToken();
    publish();
    throw new Error('This Mac no longer recognizes this device. Pair them again.');
  }
  let body = null;
  try { body = await r.json(); } catch { /* no JSON */ }
  if (!r.ok) throw new Error((body && body.error) || 'Mac error.');
  return body;
}

const quietly = (promise) => promise.catch((error) => console.warn(error.message));

async function reloadState() {
  let s;
  try { s = await api('/api/state'); } catch { return; }
  catalog = s.catalog || catalog;
  config = s.config || config;
  if (s.live) { lastConfig = s.live.cfg ?? lastConfig; live = withOverrides(s.live); }
  publishLive();
}

// MARK: Finding the Mac

async function probe() {
  if (!base) {
    connection = discovered.length ? 'searching' : 'offline';
    await adoptDiscovered();
  } else {
    try {
      info = await fetchInfo(base, true);
      failures = 0;
      reachable = true;
      if (token && info.paired === false) forgetToken(); // removed on the Mac
      if (connection !== 'reconnecting') connection = 'online';
      // Without the live feed (page closed), the on/off state is refreshed here.
      if (isPaired() && (!catalog || !events)) await reloadState();
      reconcile();
    } catch {
      failures += 1;
      if (failures >= 2) {
        reachable = false;
        connection = 'offline';
        reconcile();
      }
      await adoptDiscovered();
    }
  }
  publish();
}

let probeTimer = 0;
async function probeLoop() {
  clearTimeout(probeTimer);
  await probe().catch((error) => console.error(error));
  clearTimeout(probeTimer);
  // No answer once: ask again soon before saying it's gone.
  probeTimer = setTimeout(probeLoop, !reachable ? 8000 : failures ? 3000 : 20000);
}

async function resolve(name) {
  const found = await net.resolve(SERVICE, name);
  return found ? `http://${found.host}:${found.port}` : null;
}

/** The known Mac at a new address, or the first one seen when there's none yet. */
async function adoptDiscovered() {
  if (reachable) return;
  const known = macName || token;
  for (const { name } of discovered) {
    if (known && name !== macName) continue; // never give a token to another computer
    const address = await resolve(name);
    if (!address) continue;
    let i;
    try { i = await fetchInfo(address, !!known); } catch { continue; }
    await setBase(address, name);
    info = i;
    failures = 0;
    reachable = true;
    connection = 'online';
    if (isPaired()) await reloadState();
    reconcile();
    publish();
    return;
  }
}

async function setBase(address, name) {
  base = address;
  await storage.set('base', address);
  if (name !== undefined) { macName = name; await storage.set('name', name); }
}

function forgetToken() {
  token = null;
  secrets.remove('token').catch(console.error);
  stopStream();
  closeEvents();
}

async function connectTo(address, name) {
  const i = await fetchInfo(address, false, 8);
  if (address !== base) forgetToken();
  await setBase(address, name);
  info = token ? await fetchInfo(address, true) : i;
  failures = 0;
  reachable = true;
  connection = 'online';
  if (isPaired()) await reloadState();
  reconcile();
  publish();
}

// MARK: Live feed (only while the page is on screen)

let events = null;
let pageOpen = false;
let appActive = true;
let eventsDelay = 500;
let eventsTimer = 0;
let lastConfig;
let lastRemote;

function openEvents() {
  clearTimeout(eventsTimer);
  if (events || !pageOpen || !appActive || !base || !isPaired()) return;
  const feed = net.events(`${base}/api/events?lite=1`, { headers: authorization() });
  events = feed;
  feed.onopen = () => { eventsDelay = 500; connection = 'online'; publish(); };
  feed.onmessage = (data) => {
    let l;
    try { l = JSON.parse(data); } catch { return; }
    if (l.cfg !== undefined && l.cfg !== null) {
      if (lastConfig !== undefined && l.cfg !== lastConfig) reloadState();
      lastConfig = l.cfg;
    }
    if (l.remote && l.remote.id !== undefined) {
      if (lastRemote !== undefined && l.remote.id !== lastRemote && l.remote.text) showBanner(l.remote.text);
      lastRemote = l.remote.id;
    }
    live = withOverrides(l);
    publishLive();
  };
  feed.onclose = (reason) => {
    if (events !== feed) return;
    events = null;
    if (reason === 'HTTP 401') { forgetToken(); publish(); return; }
    connection = reachable ? 'reconnecting' : 'offline';
    publish();
    eventsTimer = setTimeout(openEvents, eventsDelay);
    eventsDelay = Math.min(eventsDelay * 2, 8000);
  };
}

function closeEvents() {
  clearTimeout(eventsTimer);
  const feed = events;
  events = null;
  if (feed) feed.close();
}

let bannerTimer = 0;
function showBanner(text) {
  state.set({ banner: text });
  clearTimeout(bannerTimer);
  bannerTimer = setTimeout(() => state.set({ banner: null }), 2500);
}

// After a command, the feed may still carry the old state for a moment: keep showing what was
// asked until it catches up.
const overrides = {};
function override(part, on) { overrides[part] = { on, until: Date.now() + 2000 }; }
function withOverrides(incoming) {
  const l = { ...incoming };
  for (const part of Object.keys(overrides)) {
    if (overrides[part].until > Date.now()) l[part] = { ...(l[part] || {}), running: overrides[part].on };
    else delete overrides[part];
  }
  return l;
}

// MARK: Commands (shown at once, then corrected by the Mac)

async function power(on) {
  if (!on) musicOff(); // lights off don't follow the music either
  override('leds', on);
  override('mouse', on);
  live = withOverrides(live || {});
  publishLive();
  const r = await api('/api/power', { json: { on } });
  if (r && r.live) { live = withOverrides(r.live); publishLive(); }
}

async function toggleMouse() {
  override('mouse', !(live && live.mouse && live.mouse.running));
  live = withOverrides(live || {});
  publishLive();
  const r = await api('/api/mouse/toggle', { method: 'POST' });
  if (r && r.live) { live = withOverrides(r.live); publishLive(); }
}

const throttles = {};
/** Changes the configuration here and on the Mac. With `key` (sliders), at most every 100 ms; the last value always goes. */
function change(patch, key) {
  config = { ...(config || {}) };
  for (const part of Object.keys(patch)) config[part] = { ...(config[part] || {}), ...patch[part] };
  publish();
  if (!key) { quietly(api('/api/config', { json: patch })); return; }
  const t = throttles[key] || (throttles[key] = { last: 0, patch: null, timer: 0 });
  t.patch = patch;
  if (t.timer) return;
  t.timer = setTimeout(() => {
    t.timer = 0;
    t.last = Date.now();
    quietly(api('/api/config', { json: t.patch }));
  }, Math.max(0, 100 - (Date.now() - t.last)));
}

// MARK: Lights to the Music

function musicOn() {
  musicMode = true;
  storage.set('music', true);
  change({ leds: { mode: 'sound', palette: 'cover' }, mouse: { mode: 'sound', palette: 'cover' } });
  if (!isOn()) quietly(power(true));
  reported = {};
  reconcile();
  publish();
}

function musicOff() {
  if (!musicMode) return;
  musicMode = false;
  storage.set('music', false);
  stopStream();
  if (now.track && isPaired()) quietly(api('/api/nowplaying', { json: describe(false) }));
  reported = {};
  publish();
}

const setMusic = (on) => (on ? musicOn() : musicOff());

/** Starts or stops the stream and tells the song, from the situation as it is. */
function reconcile() {
  if (isStreaming()) startStream(); else stopStream();
  if (musicMode && isPaired() && reachable) report(false);
  openEvents();
}

let reported = {};
const describe = (playing) => ({
  title: now.track.title, artist: now.track.artist, album: (now.track.album && now.track.album.title) || '', playing, source: 'Jellyfin',
});

async function report(force) {
  const { track, playing } = now;
  if (!track) return;
  const fresh = track.id !== reported.id;
  if (!force && !fresh && playing === reported.playing) return;
  reported = { id: track.id, playing };
  const body = describe(playing);
  if (fresh) {
    const cover = await player.artwork({ size: 300 }).catch(() => null);
    if (now.track && now.track.id === track.id && cover) body.artwork = cover.slice(cover.indexOf(',') + 1);
  }
  await quietly(api('/api/nowplaying', { json: body, timeout: 10 }));
}

setInterval(() => { if (isStreaming()) report(true); }, 20000);

let socket = null;
let socketDelay = 500;
let socketTimer = 0;

function startStream() {
  if (socket || socketTimer) return;
  const query = `sample_rate=44100&name=${encodeURIComponent(sonalex.info.device)}&token=${encodeURIComponent(token)}`;
  const s = net.socket(`${base.replace(/^http/, 'ws')}/api/audio?${query}`, { headers: authorization() });
  socket = s;
  s.onopen = () => {
    socketDelay = 500;
    audio.pipe(s, { formatMessage: '{"sample_rate": {sampleRate}}' }).catch((error) => console.error(error));
  };
  s.onclose = () => {
    if (socket !== s) return;
    socket = null;
    // Try again quietly, with a growing pause.
    socketTimer = setTimeout(() => { socketTimer = 0; if (isStreaming()) startStream(); }, socketDelay);
    socketDelay = Math.min(socketDelay * 2, 8000);
  };
}

function stopStream() {
  clearTimeout(socketTimer);
  socketTimer = 0;
  const s = socket;
  socket = null;
  if (s) s.close();
}

// MARK: For the page

runtime.expose({
  power,
  toggleMouse,
  setMusic,
  retry() { connection = 'searching'; publish(); probeLoop(); },
  async connect(name) {
    const address = await resolve(name);
    if (!address) throw new Error('Can’t reach this Mac.');
    try { await connectTo(address, name); } catch (error) {
      console.warn('connect:', error.message);
      throw new Error('Can’t reach this Mac.');
    }
  },
  async connectManually(text) {
    let address = text.trim().replace(/\/+$/, '');
    if (!/^https?:\/\//.test(address)) address = `http://${address}`;
    if (!/:\d+$/.test(address)) address += ':8787';
    try { await connectTo(address, null); } catch (error) {
      console.warn('connect:', error.message);
      throw new Error(error.code === 'host' ? 'Only an address of your local network works here.' : 'Can’t reach this Mac.');
    }
  },
  async pair() {
    const r = await api('/api/pair', { json: { device: sonalex.info.device }, auth: false });
    pairingId = r.pairing_id;
  },
  async confirm(code) {
    const r = await api('/api/pair/confirm', { json: { pairing_id: pairingId, code }, auth: false });
    token = r.token;
    await secrets.set('token', token);
    info = { ...(r.info || info), paired: true };
    pairingId = null;
    await reloadState();
    reconcile();
    publish();
  },
  async forget() {
    musicOff();
    forgetToken();
    await storage.remove('base');
    await storage.remove('name');
    base = macName = info = catalog = config = live = null;
    reachable = false;
    connection = 'searching';
    publishLive();
    adoptDiscovered();
  },
  setMode: (id) => change({ leds: { mode: id } }),
  setEffect: (id) => change({ leds: config && config.leds && config.leds.mode === 'ambient' ? { ambient_effect: id } : { sound_effect: id } }),
  setPalette: (id) => change({ leds: { palette: id }, mouse: { palette: id } }),
  setColors: (colors) => change({ leds: { colors } }, 'colors'),
  setBrightness: (v) => change({ leds: { brightness: v }, mouse: { brightness: v } }, 'brightness'),
  setSensitivity: (v) => change({ leds: { sensitivity: v }, mouse: { sensitivity: v } }, 'sensitivity'),
  setSpeed: (v) => change({ leds: { speed: v } }, 'speed'),
  setMouseMode: (id) => change({ mouse: { mode: id } }),
  setMouseEffect: (id) => change({ mouse: { sound_effect: id } }),
});

// MARK: The app

function playerChanged(p) {
  now = { track: p.track, playing: p.playing, remote: p.remote };
  reconcile();
  publish();
}

sonalex.on('player', playerChanged);
sonalex.on('button', () => {
  const on = !musicActive();
  ui.haptic('medium');
  setMusic(on);
});
sonalex.on('pageOpen', () => { pageOpen = true; probeLoop(); openEvents(); });
sonalex.on('pageClose', () => { pageOpen = false; closeEvents(); });
sonalex.on('active', (on) => {
  appActive = on;
  if (on) { failures = 0; probeLoop(); openEvents(); } else closeEvents();
});
// Coming home: as soon as the Wi-Fi is back, look again (it often needs a second to get its address).
sonalex.on('network', () => {
  failures = 0;
  probeLoop();
  setTimeout(() => { if (!reachable) probeLoop(); }, 2000);
});

(async () => {
  base = await storage.get('base');
  macName = await storage.get('name');
  musicMode = (await storage.get('music')) === true;
  token = await secrets.get('token');
  net.browse(SERVICE, (services) => {
    discovered = services.map(({ name }) => ({ name }));
    publish();
    if (!reachable) adoptDiscovered().catch((error) => console.warn(error.message));
  });
  try { playerChanged(await player.get()); } catch { /* not allowed to see the player */ }
  probeLoop();
})();
