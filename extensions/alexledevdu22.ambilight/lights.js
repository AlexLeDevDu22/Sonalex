'use strict';
// Shows the state kept by background.js, and calls its functions.

const { runtime, player, ui } = sonalex;
const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => Array.from(root.querySelectorAll(selector));

let s = {};
let choosing = false;   // "Other Mac"
let waitingCode = false;
let cover = null;
let coverId;

const call = (name, ...args) => runtime.call(name, ...args).catch((error) => ui.toast(error.message, 'exclamationmark.triangle'));
const title = (option) => (option.id === 'sound' ? 'Music' : option.label || option.id);
const isColor = (c) => /^#[0-9a-f]{6}$/i.test(c);

function el(tag, text, props = {}) {
  const e = Object.assign(document.createElement(tag), props);
  if (text !== undefined) e.textContent = text;
  return e;
}

/** Rebuilds a list only when it changes: taps and scrolling aren't interrupted. */
const built = new Map();
function list(box, items, selected, make) {
  const key = JSON.stringify([items, make.extra]);
  if (built.get(box) !== key) {
    built.set(box, key);
    box.replaceChildren(...items.map((item) => { const b = make(item); b.dataset.id = item.id; return b; }));
  }
  box.hidden = !items.length;
  for (const b of box.children) {
    b.classList.toggle('selected', b.dataset.id === selected);
    b.setAttribute('aria-pressed', b.dataset.id === selected);
  }
}

const option = (name) => (item) => el('button', title(item), { onclick: () => { ui.haptic('selection'); call(name, item.id); } });

function slider(id, value, name) {
  const input = $(id);
  const show = () => input.style.setProperty('--value', ((input.value - input.min) / (input.max - input.min)) * 100);
  if (!input.oninput) {
    input.oninput = () => { show(); call(name, Number(input.value)); };
    input.onpointerdown = () => { input.held = true; };
    input.onpointerup = input.onpointercancel = input.onchange = () => { input.held = false; };
  }
  if (!input.held) { input.value = value; show(); }
}

function render() {
  const view = choosing || !s.base ? 'find' : !s.reachable ? 'offline' : !s.paired ? 'pairing' : 'controls';
  for (const main of $$('main')) main.hidden = main.id !== view;

  const pill = $('#pill');
  pill.dataset.state = s.connection;
  $('span', pill).textContent = { online: s.computer, reconnecting: 'Reconnecting…', searching: 'Searching…' }[s.connection] || 'Offline';
  pill.disabled = s.connection === 'online';
  $('#banner').hidden = !s.banner;
  $('#banner').textContent = s.banner || '';

  if (view === 'find') renderFind();
  if (view === 'offline') $('#offline h3').textContent = `${s.computer} isn’t responding`;
  if (view === 'pairing') renderPairing(); else if (view === 'controls') waitingCode = false;
  if (view === 'controls') renderControls();
}

// MARK: Finding and pairing

function renderFind() {
  const macs = (s.discovered || []).map(({ name }) => ({ id: name }));
  list($('#macs'), macs, null, ({ id }) => {
    const b = el('button');
    b.innerHTML = '<svg class="icon"><use href="#i-mac"/></svg><span></span><svg class="small"><use href="#i-chevron"/></svg>';
    $('span', b).textContent = id;
    b.onclick = () => connect(b, 'connect', id);
    return b;
  });
  $('#find-cancel').hidden = !s.base;
}

async function connect(button, name, value) {
  const error = $('#find .error');
  error.hidden = true;
  button.disabled = true;
  try {
    await runtime.call(name, value);
    choosing = false;
    render();
  } catch (e) {
    error.textContent = e.message;
    error.hidden = false;
  }
  button.disabled = false;
}

function renderPairing() {
  $('#pairing h2').textContent = waitingCode ? 'Type the code shown on your Mac' : `Pair with ${s.computer}`;
  $('#pairing .secondary').textContent = waitingCode ? 'A code just appeared on your Mac.' : 'A 4-digit code will appear on the Mac.';
  $('#code').hidden = $('#again').hidden = !waitingCode;
  $('#pair').hidden = waitingCode;
  renderCode();
}

function renderCode() {
  const digits = $('#code input').value;
  $$('#code span').forEach((box, i) => {
    box.textContent = digits[i] || '';
    box.classList.toggle('next', i === digits.length);
  });
}

function pairingError(message) {
  $('#pairing .error').textContent = message || '';
  $('#pairing .error').hidden = !message;
}

async function pair() {
  pairingError();
  $('#pair').disabled = true;
  try {
    await runtime.call('pair');
    waitingCode = true;
    $('#code input').value = '';
    renderPairing();
    $('#code input').focus();
  } catch (e) { pairingError(e.message); }
  $('#pair').disabled = false;
}

let confirming = false;
$('#code input').oninput = async (event) => {
  const input = event.target;
  input.value = input.value.replace(/\D/g, '').slice(0, 4);
  renderCode();
  if (input.value.length < 4 || confirming) return;
  confirming = true;
  pairingError();
  try {
    await runtime.call('confirm', input.value);
    ui.haptic('success');
  } catch (e) {
    ui.haptic('error');
    pairingError(e.message);
    input.value = '';
    renderCode();
  }
  confirming = false;
};

// MARK: Controls

function renderControls() {
  const live = s.live || {};
  const config = s.config || {};
  const catalog = s.catalog || {};
  const leds = config.leds || {};
  const mouse = config.mouse || {};
  const liveLeds = live.leds || {};
  const liveMouse = live.mouse || {};
  const on = !!(liveLeds.running || liveMouse.running);

  $('#sleep').hidden = !(live.sleep && live.sleep.on);
  drawStrip(liveLeds.running ? liveLeds.preview : null);
  drawMouse(liveMouse.running ? liveMouse.preview : null);
  $('#on').textContent = on ? 'On' : 'Off';
  $('#status').textContent = liveLeds.status || s.computer;
  const power = $('#power');
  const palette = (liveLeds.palette || []).filter(isColor);
  power.classList.toggle('on', on);
  power.setAttribute('aria-pressed', on);
  power.style.background = on && palette.length > 1 ? `linear-gradient(135deg, ${palette.join(', ')})` : '';
  power.style.boxShadow = on ? `0 0 26px ${palette[0] || 'var(--accent)'}99` : '';

  $('#music').checked = s.musicActive;
  $('#song').hidden = !(s.musicActive && s.track);
  if (s.track) {
    $('#song .caption').textContent = s.streaming ? 'Synced with' : 'Paused';
    $('#song .title').textContent = `${s.track.title} – ${s.track.artist}`;
  }
  const levels = s.streaming ? live.levels || [] : [];
  $$('#levels i').forEach((bar, i) => { bar.style.height = `${3 + 15 * Math.min(Math.max(levels[i] || 0, 0), 1)}px`; });

  const mode = leds.mode || 'sound';
  const options = catalog.leds || {};
  list($('#modes'), options.modes || [], mode, option('setMode'));
  const effects = mode === 'sound' ? options.sound_effects : mode === 'ambient' ? options.ambient_effects : [];
  list($('#effects'), effects || [], mode === 'sound' ? leds.sound_effect : leds.ambient_effect, option('setEffect'));
  $('#colors').hidden = mode !== 'color';
  const pair = leds.colors && leds.colors.length ? leds.colors : ['#ff4d6d', '#7b5cff'];
  $$('#colors input').forEach((input, i) => { if (document.activeElement !== input) input.value = pair[i] || pair[0]; });

  const swatch = (p) => {
    const b = el('button');
    const dot = el('i');
    const colors = (p.colors || []).filter(isColor);
    if (p.id === 'cover' && cover) dot.style.backgroundImage = `url(${cover})`;
    else dot.style.backgroundImage = colors.length ? `conic-gradient(${[...colors, colors[0]].join(', ')})` : 'linear-gradient(135deg, #888, #bbb)';
    b.append(dot, el('span', p.label || p.id));
    b.onclick = () => { ui.haptic('selection'); call('setPalette', p.id); };
    return b;
  };
  swatch.extra = coverId;
  list($('#palettes'), mode === 'screen' || mode === 'color' ? [] : catalog.palettes || [], leds.palette || 'cover', swatch);
  slider('#brightness', leds.brightness ?? 1, 'setBrightness');

  const mouseOptions = catalog.mouse || {};
  $('#mouse-on').checked = !!liveMouse.running;
  list($('#mouse-modes'), mouseOptions.modes || [], mouse.mode || 'sound', option('setMouseMode'));
  list($('#mouse-effects'), (mouse.mode || 'sound') === 'sound' ? mouseOptions.sound_effects || [] : [], mouse.sound_effect, option('setMouseEffect'));

  slider('#sensitivity', leds.sensitivity ?? 1, 'setSensitivity');
  slider('#speed', leds.speed ?? 0.5, 'setSpeed');
  $('#computer').textContent = s.computer;
  $('#address').textContent = (s.base || '').replace('http://', '');
}

/** A screen ringed by the LEDs of `preview`: 6 hexadecimal characters each, from the bottom left, counter-clockwise. */
function drawStrip(preview) {
  const canvas = $('#strip');
  const scale = window.devicePixelRatio || 1;
  const width = canvas.clientWidth, height = canvas.clientHeight;
  if (!width) return;
  if (canvas.width !== Math.round(width * scale)) { canvas.width = Math.round(width * scale); canvas.height = Math.round(height * scale); }
  const g = canvas.getContext('2d');
  g.setTransform(scale, 0, 0, scale, 0, 0);
  g.clearRect(0, 0, width, height);
  const dark = matchMedia('(prefers-color-scheme: dark)').matches;
  const colors = (preview && preview.match(/[0-9a-f]{6}/gi)) || [];
  const count = colors.length || 32;
  const inset = 16, w = width - 2 * inset, h = height - 2 * inset;
  const position = (i) => {
    const d = ((i + 0.5) / count) * 2 * (w + h);
    if (d < w) return [inset + d, inset + h];
    if (d < w + h) return [inset + w, inset + h - (d - w)];
    if (d < 2 * w + h) return [inset + w - (d - w - h), inset];
    return [inset, inset + (d - 2 * w - h)];
  };
  const dot = (x, y, r, fill) => { g.fillStyle = fill; g.beginPath(); g.arc(x, y, r, 0, 2 * Math.PI); g.fill(); };

  g.save();
  g.beginPath();
  g.roundRect(inset + 12, inset + 12, w - 24, h - 24, 10);
  g.fillStyle = dark ? '#1f1f1f' : '#e6e6e6';
  g.fill();
  g.strokeStyle = dark ? 'rgba(255,255,255,.12)' : 'rgba(0,0,0,.12)';
  g.stroke();
  g.clip();
  // Light spilling onto the screen from its edges, like on the wall.
  colors.forEach((c, i) => {
    const [px, py] = position(i);
    const x = px + (width / 2 - px) * 0.12, y = py + (height / 2 - py) * 0.12;
    const light = g.createRadialGradient(x, y, 0, x, y, 46);
    light.addColorStop(0, `#${c}99`);
    light.addColorStop(1, `#${c}00`);
    g.fillStyle = light;
    g.fillRect(x - 46, y - 46, 92, 92);
  });
  g.restore();
  for (let i = 0; i < count; i++) {
    const [x, y] = position(i);
    if (colors[i]) { dot(x, y, 11, `#${colors[i]}38`); dot(x, y, 6, `#${colors[i]}59`); }
    dot(x, y, 3.5, colors[i] ? `#${colors[i]}` : '#404040');
  }
}

let spin = null;
function drawMouse(preview) {
  const mouse = $('#mouse');
  const ring = (preview && preview.ring) || {};
  const colors = (ring.type === 'flow' && ring.colors && ring.colors.length > 1 ? ring.colors : [ring.color]).filter(isColor);
  spin = colors.length > 1 ? { period: 1500 + (ring.speed ?? 5) * 600, way: ring.cw === false ? -1 : 1 } : null;
  mouse.style.background = colors.length > 1 ? `conic-gradient(from var(--angle), ${[...colors, colors[0]].join(', ')})` : colors[0] || '';
  mouse.style.boxShadow = colors.length ? `0 0 14px ${colors[0]}99` : '';
  const light = (e, color) => { e.style.background = isColor(color) ? color : ''; e.style.boxShadow = isColor(color) ? `0 0 7px ${color}` : ''; };
  light($('#mouse i'), preview && preview.wheel);
  light($('#mouse b'), preview && preview.logo);
  if (spin && !turning) turn();
}

let turning = 0;
function turn() {
  turning = spin && !document.hidden ? requestAnimationFrame(turn) : 0;
  if (spin) $('#mouse').style.setProperty('--angle', `${((Date.now() % spin.period) / spin.period) * 360 * spin.way}deg`);
}

async function loadCover() {
  const id = s.track ? s.track.id : null;
  if (id === coverId) return;
  coverId = id;
  const picture = id ? await player.artwork({ size: 150 }).catch(() => null) : null;
  if (coverId !== id) return;
  cover = picture;
  built.delete($('#palettes'));
  if (cover) $('#song img').src = cover; else $('#song img').removeAttribute('src');
  render();
}

// MARK: Touches

$('#pill').onclick = () => call('retry');
$('#manual').onsubmit = (event) => {
  event.preventDefault();
  const text = $('#manual input').value.trim();
  if (text) connect($('#manual button'), 'connectManually', text);
};
$('#find-cancel').onclick = () => { choosing = false; render(); };
for (const b of $$('[data-other]')) b.onclick = () => { choosing = true; render(); scrollTo(0, 0); };
for (const b of $$('[data-do]')) b.onclick = () => call(b.dataset.do);
$('#pair').onclick = $('#again').onclick = pair;
$('#power').onclick = () => { ui.haptic('medium'); call('power', !$('#power').classList.contains('on')); };
$('#music').onchange = (e) => { ui.haptic('selection'); call('setMusic', e.target.checked); };
$('#mouse-on').onchange = () => call('toggleMouse');
for (const input of $$('#colors input')) input.oninput = () => call('setColors', $$('#colors input').map((i) => i.value));
$('#forget').onclick = async () => {
  const sure = await ui.confirm({ title: `Forget ${s.computer}?`, message: 'You will have to pair them again.', ok: 'Forget This Mac', destructive: true });
  if (sure) call('forget');
};

addEventListener('resize', render);
sonalex.state.watch((state) => { s = state; render(); loadCover(); });
