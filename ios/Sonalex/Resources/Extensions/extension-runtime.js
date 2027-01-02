// What an extension sees: the `sonalex` object. The same script runs in the background script
// (JavaScriptCore) and in every page (WKWebView), before the extension's own code.
// Documented in extensions/README.md; the app's side is Extensions/ExtensionHost.swift.
//
// Called as (function)(info, post, timer):
//   info   { id, version, name, api, appVersion, platform, kind, item, language, device, client, state }
//   post   sends one JSON string to the app
//   timer  background only: timer(id, milliseconds), the app then calls __sonalex({ t: id })
(function (info, post, timer) {
  'use strict';
  const g = globalThis;
  const background = info.kind === 'background';

  // MARK: Messages with the app

  let sequence = 0;
  const waiting = new Map();
  const listeners = new Map();
  const exposed = Object.create(null);

  function call(method, args) {
    return new Promise((resolve, reject) => {
      const id = ++sequence;
      waiting.set(id, { resolve, reject });
      post(JSON.stringify({ id, m: method, a: args === undefined ? {} : args }));
    });
  }

  function describe(value) {
    if (value instanceof Error) return value.stack ? `${value.message}\n${value.stack}` : String(value);
    if (typeof value === 'string') return value;
    try { return JSON.stringify(value); } catch { return String(value); }
  }

  function report(error) {
    post(JSON.stringify({ m: 'log', a: { level: 'error', text: describe(error) } }));
  }

  /** Runs the extension's function; neither a throw nor a rejected promise is lost. */
  function run(fn, ...args) {
    try {
      const result = fn(...args);
      if (result && typeof result.then === 'function') result.then(undefined, report);
    } catch (error) { report(error); }
  }

  function emit(name, value) {
    for (const fn of Array.from(listeners.get(name) || [])) run(fn, value);
  }

  function on(name, fn) {
    if (typeof fn !== 'function') throw new TypeError('sonalex.on needs a function');
    if (!listeners.has(name)) listeners.set(name, new Set());
    listeners.get(name).add(fn);
    return () => { listeners.get(name).delete(fn); };
  }

  const timers = new Map();
  const channels = new Map(); // sockets and event streams, by id

  function receive(json) {
    const message = typeof json === 'string' ? JSON.parse(json) : json;
    if (message.t !== undefined) {
      const entry = timers.get(message.t);
      if (!entry) return;
      if (entry.every === undefined) timers.delete(message.t); else timer(message.t, entry.every);
      run(entry.fn, ...entry.args);
    } else if (message.r !== undefined) {
      const entry = waiting.get(message.r);
      if (!entry) return;
      waiting.delete(message.r);
      if (message.e !== undefined) {
        const error = new Error(message.e);
        if (message.c) error.code = message.c;
        entry.reject(error);
      } else entry.resolve(message.v);
    } else if (message.ev === 'channel') {
      const channel = channels.get(message.v.id);
      if (channel) channel._receive(message.v);
    } else if (message.ev === 'state') {
      Object.assign(state, message.v);
      emit('state', state);
    } else if (message.ev === 'call') {
      answer(message.v);
    } else if (message.ev === 'item') {
      info.item = message.v;
      emit('item', message.v);
    } else {
      emit(message.ev, message.v);
    }
  }
  Object.defineProperty(g, '__sonalex', { value: receive });

  async function answer({ token, name, args }) {
    let reply;
    try {
      const fn = Object.prototype.hasOwnProperty.call(exposed, name) ? exposed[name] : undefined;
      if (!fn) throw new Error(`Nothing exposed as “${name}”`);
      const value = await fn(...args);
      reply = { token, value: value === undefined ? null : value };
    } catch (error) {
      reply = { token, error: String((error && error.message) || error) };
    }
    call('runtime.reply', reply).catch(report);
  }

  // MARK: Bytes and base64

  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  const reverse = new Uint8Array(128);
  for (let i = 0; i < 64; i++) reverse[alphabet.charCodeAt(i)] = i;

  function toBytes(data) {
    if (data instanceof Uint8Array) return data;
    if (data instanceof ArrayBuffer) return new Uint8Array(data);
    if (ArrayBuffer.isView(data)) return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    return utf8Encode(String(data));
  }

  function toBase64(data) {
    const bytes = toBytes(data);
    const parts = [];
    for (let i = 0; i < bytes.length; i += 3) {
      const a = bytes[i], b = bytes[i + 1], c = bytes[i + 2];
      parts.push(alphabet[a >> 2] + alphabet[((a & 3) << 4) | ((b || 0) >> 4)]
        + (b === undefined ? '=' : alphabet[((b & 15) << 2) | ((c || 0) >> 6)])
        + (c === undefined ? '=' : alphabet[c & 63]));
    }
    return parts.join('');
  }

  function fromBase64(text) {
    const clean = String(text).replace(/[^A-Za-z0-9+/]/g, '');
    const out = new Uint8Array(Math.floor(clean.length * 3 / 4));
    let n = 0;
    for (let i = 0; i < clean.length; i += 4) {
      const v = (reverse[clean.charCodeAt(i)] << 18) | (reverse[clean.charCodeAt(i + 1) & 127] << 12)
        | (reverse[clean.charCodeAt(i + 2) & 127] << 6) | reverse[clean.charCodeAt(i + 3) & 127];
      if (n < out.length) out[n++] = (v >> 16) & 255;
      if (n < out.length) out[n++] = (v >> 8) & 255;
      if (n < out.length) out[n++] = v & 255;
    }
    return out;
  }

  function utf8Encode(text) {
    const out = [];
    for (const char of text) {
      const c = char.codePointAt(0);
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
      else if (c < 0x10000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      else out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
    return Uint8Array.from(out);
  }

  function utf8Decode(data) {
    const bytes = toBytes(data);
    const parts = [];
    for (let i = 0; i < bytes.length;) {
      const a = bytes[i++];
      let c = a;
      if (a >= 0xf0) c = ((a & 7) << 18) | ((bytes[i++] & 63) << 12) | ((bytes[i++] & 63) << 6) | (bytes[i++] & 63);
      else if (a >= 0xe0) c = ((a & 15) << 12) | ((bytes[i++] & 63) << 6) | (bytes[i++] & 63);
      else if (a >= 0xc0) c = ((a & 31) << 6) | (bytes[i++] & 63);
      parts.push(c <= 0x10ffff ? String.fromCodePoint(c) : '\ufffd');
    }
    return parts.join('');
  }

  // MARK: Network

  class Response {
    constructor(raw) {
      this.status = raw.status;
      this.ok = raw.status >= 200 && raw.status < 300;
      this.url = raw.url;
      this.headers = raw.headers; // lower-case names
      this._body = raw.body;      // base64
    }
    async bytes() { return fromBase64(this._body); }
    async arrayBuffer() { return fromBase64(this._body).buffer; }
    async text() { return utf8Decode(fromBase64(this._body)); }
    async json() { return JSON.parse(await this.text()); }
    /** As a data: URL, to show a picture in a page. */
    async dataURL() { return `data:${this.headers['content-type'] || 'application/octet-stream'};base64,${this._body}`; }
  }

  async function request(url, options = {}) {
    const args = { url: String(url), method: options.method || 'GET', headers: { ...(options.headers || {}) } };
    if (options.json !== undefined) {
      args.body = toBase64(JSON.stringify(options.json));
      if (!Object.keys(args.headers).some((h) => h.toLowerCase() === 'content-type')) args.headers['Content-Type'] = 'application/json';
      if (!options.method) args.method = 'POST';
    } else if (options.body !== undefined && options.body !== null) {
      args.body = toBase64(options.body);
    }
    if (options.timeout) args.timeout = options.timeout;
    return new Response(await call('net.fetch', args));
  }

  let channelSequence = 0;

  class Channel {
    constructor(method, url, options) {
      this.id = (background ? 'b' : 'p') + info.client + '-' + ++channelSequence;
      this.onopen = this.onmessage = this.onclose = null;
      this.open = false;
      channels.set(this.id, this);
      call(method, { id: this.id, url: String(url), headers: options.headers || {} })
        .catch((error) => this._receive({ type: 'close', reason: error.message }));
    }
    _receive(event) {
      if (event.type === 'open') { this.open = true; if (this.onopen) run(this.onopen); }
      else if (event.type === 'message') {
        if (this.onmessage) run(this.onmessage, event.binary !== undefined ? fromBase64(event.binary) : event.data, event);
      } else if (event.type === 'close' && channels.has(this.id)) {
        this.open = false;
        channels.delete(this.id);
        if (this.onclose) run(this.onclose, event.reason || '');
      }
    }
    close() {
      if (!channels.has(this.id)) return;
      channels.delete(this.id);
      this.open = false;
      call('net.close', { id: this.id }).catch(report);
    }
  }

  class Socket extends Channel {
    send(data) {
      const args = { id: this.id };
      if (typeof data === 'string') args.text = data; else args.binary = toBase64(data);
      return call('net.send', args);
    }
  }

  // MARK: State shared by the background script and the pages

  const state = Object.create(null);
  Object.assign(state, info.state || {});

  // MARK: The API

  const sonalex = {
    info: {
      id: info.id, name: info.name, version: info.version, api: info.api, appVersion: info.appVersion,
      platform: info.platform, kind: info.kind, language: info.language, device: info.device,
    },
    /** Pages opened about something (a section on an artist's page…): that song, album, artist or playlist. */
    get item() { return info.item || null; },
    on,

    player: {
      get: () => call('player.get'),
      queue: () => call('player.queue'),
      artwork: (options = {}) => call('player.artwork', options),
      play: () => call('player.command', { do: 'play' }),
      pause: () => call('player.command', { do: 'pause' }),
      toggle: () => call('player.command', { do: 'toggle' }),
      next: () => call('player.command', { do: 'next' }),
      previous: () => call('player.command', { do: 'previous' }),
      seek: (seconds) => call('player.command', { do: 'seek', value: seconds }),
      setVolume: (level) => call('player.command', { do: 'volume', value: level }),
      setShuffle: (on) => call('player.command', { do: 'shuffle', value: on ? 1 : 0 }),
      setRepeat: (mode) => call('player.command', { do: 'repeat', mode }),
      playItems: (ids, options = {}) => call('player.playItems', { ids, ...options }),
      playNext: (ids) => call('player.enqueue', { ids, next: true }),
      addToQueue: (ids) => call('player.enqueue', { ids, next: false }),
    },

    library: {
      search: (text) => call('library.search', { text }),
      list: (query = {}) => call('library.list', query),
      get: (id) => call('library.get', { id }),
      tracks: (id) => call('library.tracks', { id }),
      lyrics: (id) => call('library.lyrics', { id }),
      artwork: (id, options = {}) => call('library.artwork', { id, ...options }),
      setFavorite: (id, favorite) => call('library.setFavorite', { id, favorite }),
      createPlaylist: (name, ids = []) => call('library.createPlaylist', { name, ids }),
      addToPlaylist: (playlistId, ids) => call('library.addToPlaylist', { playlistId, ids }),
    },

    audio: {
      /** fn({ bands: [4], spectrum: [48], level, bass }) up to `fps` times a second while music plays. */
      onLevels(fn, options = {}) {
        const off = on('levels', fn);
        call('audio.levels', { on: true, fps: options.fps || 30 }).catch(report);
        return () => {
          off();
          if (!(listeners.get('levels') || new Set()).size) call('audio.levels', { on: false }).catch(report);
        };
      },
      /** Sends what this device plays to a socket: mono, 16-bit little-endian, as it's heard. */
      pipe: (socket, options = {}) => call('audio.pipe', { id: socket.id, ...options }),
      stopPipe: (socket) => call('audio.stopPipe', { id: socket.id }),
    },

    net: {
      fetch: request,
      socket: (url, options = {}) => new Socket('net.socket', url, options),
      events: (url, options = {}) => new Channel('net.events', url, options),
      requestHost: (url) => call('net.requestHost', { url: String(url) }),
      hasHost: (url) => call('net.hasHost', { url: String(url) }),
      /** Devices announcing a service on the local network: fn([{ name }]) each time the list changes. */
      browse(type, fn) {
        const off = on('services', (e) => { if (e.type === type) fn(e.services); });
        call('net.browse', { type, on: true }).catch(report);
        return () => { off(); call('net.browse', { type, on: false }).catch(report); };
      },
      resolve: (type, name) => call('net.resolve', { type, name }),
    },

    storage: {
      get: (key) => call('storage.get', { key }),
      set: (key, value) => call('storage.set', { key, value: value === undefined ? null : value }),
      remove: (key) => call('storage.set', { key, value: null }),
    },
    /** Same as storage, in the device's keychain: tokens, passwords. */
    secrets: {
      get: (key) => call('secrets.get', { key }),
      set: (key, value) => call('secrets.set', { key, value: String(value) }),
      remove: (key) => call('secrets.set', { key, value: null }),
    },
    settings: {
      get: () => call('settings.get'),
      set: (key, value) => call('settings.set', { key, value }),
      onChange: (fn) => on('settings', fn),
    },

    ui: {
      setPage: (id, options) => call('ui.setPage', { id, ...options }),
      setButton: (id, options) => call('ui.setButton', { id, ...options }),
      setSection: (id, options) => call('ui.setSection', { id, ...options }),
      glow: (options) => call('ui.glow', options || {}),
      toast: (text, icon) => call('ui.toast', { text: String(text), icon }),
      haptic: (kind = 'light') => call('ui.haptic', { kind }),
      confirm: (options) => call('ui.confirm', options),
      prompt: (options) => call('ui.prompt', options),
      openPage: (id) => call('ui.openPage', { id }),
      open: (item) => call('ui.open', item),
      openURL: (url) => call('ui.openURL', { url: String(url) }),
    },

    runtime: {
      /** Background: functions the pages can call by name. */
      expose(functions) { for (const name of Object.keys(functions)) exposed[name] = functions[name]; },
      call: (name, ...args) => call('runtime.call', { name, args }),
      send: (message) => call('runtime.send', { message }),
      onMessage: (fn) => on('message', fn),
    },

    /** One object, the same everywhere in the extension: the background sets it, the pages show it. */
    state: {
      get: () => state,
      set(patch) { Object.assign(state, patch); emit('state', state); return call('state.set', { patch }); },
      /** fn(state) right away, then at each change. */
      watch(fn) { run(fn, state); return on('state', fn); },
    },

    util: { toBase64, fromBase64, utf8Encode, utf8Decode },
  };

  function freeze(object) {
    for (const key of Object.keys(object)) {
      const d = Object.getOwnPropertyDescriptor(object, key);
      if (d.value && typeof d.value === 'object') freeze(d.value);
    }
    return Object.freeze(object);
  }
  Object.defineProperty(g, 'sonalex', { value: freeze(sonalex), enumerable: true });

  // MARK: Console (shown in the extension's page in the app)

  const nativeConsole = g.console;
  const logger = (level) => (...args) => {
    if (nativeConsole && nativeConsole[level]) nativeConsole[level](...args);
    post(JSON.stringify({ m: 'log', a: { level, text: args.map(describe).join(' ').slice(0, 4000) } }));
  };
  g.console = { log: logger('log'), info: logger('log'), debug: logger('log'), warn: logger('warn'), error: logger('error') };

  // Only the code in the package runs: what was reviewed is what you get.
  const refuse = function () { throw new Error('Building code from text is disabled in Sonalex extensions'); };
  for (const sample of [function () {}, async function () {}, function* () {}, async function* () {}]) {
    try {
      Object.defineProperty(Object.getPrototypeOf(sample), 'constructor', { value: refuse, writable: false, configurable: false });
    } catch { /* already locked */ }
  }
  try { g.eval = refuse; g.Function = refuse; } catch { /* read-only */ }

  if (background) {
    let timerSequence = 0;
    const later = (fn, ms, args, repeat) => {
      if (typeof fn !== 'function') throw new TypeError('Timers need a function');
      const id = ++timerSequence;
      const delay = Math.max(repeat ? 10 : 0, Number(ms) || 0);
      timers.set(id, { fn, args, every: repeat ? delay : undefined });
      timer(id, delay);
      return id;
    };
    g.setTimeout = (fn, ms, ...args) => later(fn, ms, args, false);
    g.setInterval = (fn, ms, ...args) => later(fn, ms, args, true);
    g.clearTimeout = g.clearInterval = (id) => { timers.delete(id); };
    if (!g.queueMicrotask) g.queueMicrotask = (fn) => { Promise.resolve().then(fn).catch(report); };
    g.fetch = request;
    g.btoa = (text) => toBase64(Uint8Array.from(String(text), (c) => c.charCodeAt(0) & 255));
    g.atob = (text) => Array.from(fromBase64(text), (b) => String.fromCharCode(b)).join('');
    g.TextEncoder = class { encode(text = '') { return utf8Encode(String(text)); } };
    g.TextDecoder = class { decode(data) { return utf8Decode(data || new Uint8Array()); } };
  } else {
    // Pages reach the network through the app, which checks the hosts the user agreed to.
    const own = g.fetch ? g.fetch.bind(g) : null;
    g.fetch = (url, options) => {
      const target = new URL(typeof url === 'object' && url.url ? url.url : url, g.location.href);
      return own && target.origin === g.location.origin ? own(url, options) : request(target.href, options);
    };
    for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport']) {
      try { Object.defineProperty(g, name, { value: undefined, configurable: false }); } catch { /* absent */ }
    }
    g.addEventListener('error', (e) => report(e.error || e.message));
    g.addEventListener('unhandledrejection', (e) => report(e.reason));
    if (info.kind === 'section') {
      // The section is as tall as its content.
      let last = 0;
      const measure = () => {
        const height = Math.ceil(g.document.documentElement.getBoundingClientRect().height);
        if (height !== last) { last = height; call('page.height', { height }).catch(report); }
      };
      g.addEventListener('load', () => { measure(); new ResizeObserver(measure).observe(g.document.documentElement); });
    }
  }
})
