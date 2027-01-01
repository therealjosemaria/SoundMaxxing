// Protocol tests against the pairing harness (node proto.mjs). Uses a raw WebSocket client to control headers.
import { fileURLToPath } from 'node:url';
import path from 'node:path';
const HERE = path.dirname(fileURLToPath(import.meta.url));
const BUILD = path.join(HERE, 'build');
const HARNESS = path.join(BUILD, 'soundmaxxing-test');
import { spawn, execSync } from 'node:child_process';
import net from 'node:net';
import crypto from 'node:crypto';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const { hmac } = require('./hmac.js');

const PAGE = 8810, SOCKET = 8811, DOMAIN = 'soundmaxxing-test';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failures = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${detail ? ' — ' + detail : ''}`); if (!ok) failures++; };

// A clean settings domain with one device allowed by an earlier version.
try { execSync(`defaults delete ${DOMAIN} 2>/dev/null`); } catch {}
execSync(`defaults write ${DOMAIN} allowedPages -array legacy-device-0001`);

const harness = spawn(HARNESS, [], {
  env: { ...process.env, SOUNDMAXXING_PORT_OFFSET: '40', SOUNDMAXXING_ALLOW_LOCAL_PAGE: '1', SOUNDMAXXING_MUTE: '1', SOUNDMAXXING_NETWORK_KEY: 'pairtest' },
  stdio: ['pipe', 'pipe', 'pipe'] });
const lines = [];
harness.stdout.on('data', (d) => { for (const l of d.toString().split('\n')) if (l.trim()) lines.push(l.trim()); });
harness.stderr.on('data', () => {});
const waitLine = async (prefix, ms = 4000) => {
  const start = Date.now();
  while (Date.now() - start < ms) { const i = lines.findIndex((l) => l.startsWith(prefix)); if (i >= 0) return lines.splice(i, 1)[0]; await sleep(30); }
  return null;
};
const command = (c) => harness.stdin.write(c + '\n');
check('harness ready', !!(await waitLine('READY', 8000)));

// Minimal WebSocket client.
function connect({ origin, host = `127.0.0.1:${SOCKET}` } = {}) {
  return new Promise((resolve) => {
    const socket = net.connect(SOCKET, '127.0.0.1');
    const key = crypto.randomBytes(16).toString('base64');
    let buffer = Buffer.alloc(0), open = false, status = null;
    const client = { messages: [], closed: false, status: () => status,
      send(obj) {
        const payload = Buffer.from(JSON.stringify(obj)); const mask = crypto.randomBytes(4);
        let head; if (payload.length < 126) head = Buffer.from([0x81, 0x80 | payload.length]);
        else { head = Buffer.alloc(4); head[0] = 0x81; head[1] = 0x80 | 126; head.writeUInt16BE(payload.length, 2); }
        const masked = Buffer.from(payload.map((b, i) => b ^ mask[i & 3]));
        socket.write(Buffer.concat([head, mask, masked]));
      },
      async next(type, ms = 3000) {
        const start = Date.now();
        while (Date.now() - start < ms) { const i = client.messages.findIndex((m) => !type || m.type === type); if (i >= 0) return client.messages.splice(i, 1)[0]; if (client.closed && !client.messages.length) return null; await sleep(20); }
        return null;
      },
      close() { socket.destroy(); } };
    socket.on('data', (data) => {
      buffer = Buffer.concat([buffer, data]);
      if (!open) {
        const end = buffer.indexOf('\r\n\r\n'); if (end < 0) return;
        status = +buffer.slice(0, end).toString().split(' ')[1];
        buffer = buffer.slice(end + 4); open = true; resolve(client);
      }
      while (buffer.length >= 2) {
        let len = buffer[1] & 0x7f, off = 2;
        if (len === 126) { if (buffer.length < 4) return; len = buffer.readUInt16BE(2); off = 4; }
        else if (len === 127) { if (buffer.length < 10) return; len = Number(buffer.readBigUInt64BE(2)); off = 10; }
        if (buffer.length < off + len) return;
        const opcode = buffer[0] & 0x0f, payload = buffer.slice(off, off + len); buffer = buffer.slice(off + len);
        if (opcode === 1) client.messages.push(JSON.parse(payload.toString()));
      }
    });
    socket.on('close', () => { client.closed = true; if (!open) resolve(client); });
    socket.write(`GET / HTTP/1.1\r\nHost: ${host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n` + (origin ? `Origin: ${origin}\r\n` : '') + '\r\n');
  });
}
async function api(path, host = `127.0.0.1:${PAGE}`) {
  return new Promise((resolve) => {
    const socket = net.connect(PAGE, '127.0.0.1'); let data = '';
    socket.on('data', (d) => (data += d)); socket.on('close', () => { const [head, body] = data.split('\r\n\r\n'); resolve({ status: +head.split(' ')[1], body }); });
    socket.write(`GET ${path} HTTP/1.1\r\nHost: ${host}\r\nX-SoundMaxxing: 1\r\nConnection: close\r\n\r\n`);
  });
}

// T1, T14: challenge first; nothing counts before hello.
let c = await connect();
let challenge = await c.next('challenge');
check('challenge on connect', challenge && /^[0-9a-f]{32}$/.test(challenge.nonce) && !!challenge.version, JSON.stringify(challenge));
c.send({ type: 'ping', t0: 1 });
check('ping ignored before hello', !(await c.next('pong', 600)));
// T2: unknown device, no proof.
c.send({ type: 'hello', id: 'stranger-0001', kind: 'iPhone', rate: 48000, proto: 3, start: false });
check('unknown device is unpaired', (await c.next('unpaired'))?.type === 'unpaired');
await sleep(1300); check('…and closed', c.closed);

// T3: wrong pairing code.
command('pair'); const code = (await waitLine('CODE')).split(' ')[1];
c = await connect(); challenge = await c.next('challenge');
c.send({ type: 'pair', id: 'phone-0001', kind: 'iPhone', proof: hmac('wrong-code-xxxxxxxxxx', `pair:${challenge.nonce}:phone-0001`) });
check('wrong code refused', (await c.next('unpaired'))?.type === 'unpaired');
c.close();

// T4: right code.
c = await connect(); challenge = await c.next('challenge');
c.send({ type: 'pair', id: 'phone-0001', kind: 'iPhone', proof: hmac(code, `pair:${challenge.nonce}:phone-0001`) });
const paired = await c.next('paired');
check('right code pairs', paired?.type === 'paired' && /^iPhone \d+$/.test(paired.name), JSON.stringify(paired));
check('app told (window closes)', (await waitLine('PAIRED')) === `PAIRED ${code}`);
const phoneKey = hmac(code, `key:${challenge.nonce}:phone-0001`);
c.close();

// T5: the code works once.
c = await connect(); challenge = await c.next('challenge');
c.send({ type: 'pair', id: 'phone-0002', kind: 'iPhone', proof: hmac(code, `pair:${challenge.nonce}:phone-0002`) });
check('code works once', (await c.next('unpaired'))?.type === 'unpaired');
c.close();

// T6: hello with the key.
const phone = await connect(); challenge = await phone.next('challenge');
const proof = hmac(phoneKey, `hello:${challenge.nonce}:phone-0001`);
phone.send({ type: 'hello', id: 'phone-0001', kind: 'iPhone', rate: 48000, proto: 3, start: false, proof });
const config = await phone.next('config');
check('paired device gets its config', config?.type === 'config' && config.name === paired.name, JSON.stringify(config));
phone.send({ type: 'ping', t0: 5 });
check('…and pongs', (await phone.next('pong'))?.t0 === 5);
let status = JSON.parse((await api('/api/status')).body);
check('listed in status', status.pages?.some((p) => p.id === 'phone-0001'));

// T7: replaying that proof on a new connection.
c = await connect(); await c.next('challenge');
c.send({ type: 'hello', id: 'phone-0001', kind: 'iPhone', rate: 48000, proto: 3, start: false, proof });
check('replayed proof refused', (await c.next('unpaired'))?.type === 'unpaired');
check('…and the real one stays', !phone.closed && !(await phone.next('replaced', 500)));
c.close();

// T8: a page that knows the ID but not the key.
c = await connect(); challenge = await c.next('challenge');
c.send({ type: 'hello', id: 'phone-0001', kind: 'iPhone', rate: 48000, proto: 3, start: false });
check('ID alone refused', (await c.next('unpaired'))?.type === 'unpaired');
c.close();

// T9: a page from an earlier version.
c = await connect(); await c.next('challenge');
c.send({ type: 'hello', id: 'phone-0001', kind: 'iPhone', rate: 48000, proto: 2, start: true });
const stale = await c.next('config');
check('earlier page told the version (it reloads)', stale?.version === challenge.version && stale.enabled === false, JSON.stringify(stale));
c.close();

// T10: an ID allowed by an earlier version proves nothing now; the old list is gone.
c = await connect(); await c.next('challenge');
c.send({ type: 'hello', id: 'legacy-device-0001', kind: 'iPad', rate: 48000, proto: 3, start: false });
check('earlier device must pair again', (await c.next('unpaired'))?.type === 'unpaired' && !(await c.next('key', 300)));
c.close();
let legacyList = ''; try { legacyList = execSync(`defaults read ${DOMAIN} allowedPages 2>/dev/null`).toString(); } catch {}
check('old list cleared', legacyList === '');

// T11, T12: Origin.
c = await connect({ origin: 'http://evil.example' });
check('other site refused', c.status() === 403, String(c.status()));
c.close();
c = await connect({ origin: `http://127.0.0.1:${PAGE}` });
check('own page accepted', c.status() === 101 && (await c.next('challenge')) !== null);
c.close();

// T16: a code stops working when its window closes.
command('pair'); const code2 = (await waitLine('CODE')).split(' ')[1];
command(`end ${code2}`); await waitLine('ENDED');
await sleep(100);
c = await connect(); challenge = await c.next('challenge');
c.send({ type: 'pair', id: 'phone-0003', kind: 'iPhone', proof: hmac(code2, `pair:${challenge.nonce}:phone-0003`) });
check('closed window\'s code refused', (await c.next('unpaired'))?.type === 'unpaired');
c.close();

// T17: local API.
check('API with this Mac\'s name', (await api('/api/status')).status === 200);
check('API via localhost', (await api('/api/status', `localhost:${PAGE}`)).status === 200);
check('API via another name (rebinding) refused', (await api('/api/status', `evil.example:${PAGE}`)).status === 403);
check('test endpoint hidden', (await api('/api/capturefind?ms=inf')).status === 404);
check('volume inf refused', (await api('/api/volume?name=phone&value=inf')).status === 400);
check('volume nan refused', (await api('/api/volume?name=phone&value=nan')).status === 400);
const link = JSON.parse((await api('/api/pairlink')).body);
check('pair link for the command line', /^http:\/\/.+:8810\/#pair=[A-Za-z0-9_-]{22}$/.test(link.url), link.url);

// T18: a huge reported need is capped.
phone.send({ type: 'stats', needMs: 1e308, rttMs: 3, outputMs: 12, soundRunning: 0 });
await sleep(200);
const tick = await api('/api/tick?page=phone-0001&on=1');
status = JSON.parse((await api('/api/status')).body);
check('huge need capped, no crash', tick.status === 200 && status.delayMs <= 1500, `delay ${status.delayMs}`);
await api('/api/tick?page=phone-0001&on=0');

// T15: Forget disconnects paired devices.
command('forget'); await waitLine('FORGOTTEN');
check('forgotten device told', (await phone.next('unpaired'))?.type === 'unpaired');
await sleep(1300);
check('…and disconnected', phone.closed);
status = JSON.parse((await api('/api/status')).body);
check('nothing listed after Forget', status.pages?.length === 0);

// T13: an idle unproven connection is closed.
c = await connect(); await c.next('challenge');
await sleep(17000);  // 15 s, plus the up to 10% macOS may add to a timer to save power
check('idle unproven connection closed after 15 s', c.closed);

harness.kill();
console.log(failures ? `${failures} FAILED` : 'ALL PASSED');
process.exit(failures ? 1 : 0);
