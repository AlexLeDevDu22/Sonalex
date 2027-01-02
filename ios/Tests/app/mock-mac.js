// A stand-in for the Ambilight server of a Mac (HTTP, event stream, WebSocket), for ExtensionTests.
// node ios/Tests/app/mock-mac.js 18787
const http = require('http');
const crypto = require('crypto');

const option = (id) => ({ id, label: id[0].toUpperCase() + id.slice(1) });
const config = { leds: { mode: 'sound', sound_effect: 'pulse', palette: 'ocean', brightness: 0.8 }, mouse: { mode: 'sound', sound_effect: 'wave' } };
const catalog = {
  leds: { modes: ['sound', 'ambient', 'screen', 'color'].map(option), sound_effects: ['pulse', 'wave'].map(option), ambient_effects: [option('aurora')] },
  mouse: { modes: ['sound', 'static'].map(option), sound_effects: [option('wave')] },
  palettes: [option('cover'), { ...option('ocean'), colors: ['#00c6ff', '#0072ff'] }],
};
let token = null;
let on = false;
const stats = { feeds: 0, audioBytes: 0, audioTexts: [], requests: [] };
const live = () => ({ leds: { running: on, preview: '00c6ff'.repeat(32), palette: ['#00c6ff', '#0072ff'] }, mouse: { running: on }, levels: [0, 0, 0, 0, 0, 0, 0], cfg: 1 });

const server = http.createServer((request, response) => {
  let body = '';
  request.on('data', (data) => { body += data; }).on('end', () => {
    const path = request.url.split('?')[0];
    const send = (value, status = 200, headers = {}) => {
      response.writeHead(status, { 'Content-Type': 'application/json', ...headers });
      response.end(JSON.stringify(value));
    };
    if (path === '/stats') return send(stats);
    stats.requests.push(path);
    const json = body ? JSON.parse(body) : {};
    const known = token && request.headers.authorization === `Bearer ${token}`;
    if (path === '/redirect') return send({}, 302, { Location: 'https://example.com/' });
    if (path === '/api/info') return send({ computer: 'Test Mac', paired: !!known });
    if (path === '/api/pair') return send({ pairing_id: 'p' });
    if (path === '/api/pair/confirm') {
      if (json.code !== '4821') return send({ error: 'Wrong code.' }, 403);
      token = crypto.randomUUID();
      return send({ token, info: { computer: 'Test Mac', paired: true } });
    }
    if (!known) return send({ error: 'unauthorized' }, 401);
    if (path === '/api/state') return send({ config, catalog, live: live() });
    if (path === '/api/power') { on = json.on; return send({ live: live() }); }
    if (path === '/api/events') {
      stats.feeds += 1;
      response.writeHead(200, { 'Content-Type': 'text/event-stream' });
      const timer = setInterval(() => response.write(`data: ${JSON.stringify(live())}\n\n`), 100);
      response.on('close', () => clearInterval(timer));
      return undefined;
    }
    return send({ ok: true });
  });
});

server.on('upgrade', (request, socket) => {
  const accept = crypto.createHash('sha1').update(`${request.headers['sec-websocket-key']}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest('base64');
  socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
  socket.write(Buffer.concat([Buffer.from([0x81, 5]), Buffer.from('hello')]));
  let buffer = Buffer.alloc(0);
  socket.on('error', () => {}).on('end', () => socket.destroy()).on('data', (data) => {
    buffer = Buffer.concat([buffer, data]);
    while (buffer.length >= 2) {
      let length = buffer[1] & 127, at = 2;
      if (length === 126) { if (buffer.length < 4) return; length = buffer.readUInt16BE(2); at = 4; } else if (length === 127) { if (buffer.length < 10) return; length = Number(buffer.readBigUInt64BE(2)); at = 10; }
      if (buffer.length < at + 4 + length) return;
      const mask = buffer.subarray(at, at + 4);
      const content = buffer.subarray(at + 4, at + 4 + length).map((byte, i) => byte ^ mask[i % 4]);
      if ((buffer[0] & 15) === 1) stats.audioTexts.push(content.toString()); else if ((buffer[0] & 15) === 2) stats.audioBytes += length;
      buffer = buffer.subarray(at + 4 + length);
    }
  });
});
server.listen(Number(process.argv[2] || 18787), '127.0.0.1');
