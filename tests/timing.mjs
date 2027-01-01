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
execSync(`defaults write ${DOMAIN} hiddenLatencyMs -dict phone-0001 -float -108.17 tablet-0001 -float 16.94 SPEAKER-UID-0001 -float -20`);
execSync(`defaults write ${DOMAIN} pageNames -dict phone-0001 'iPhone 2' tablet-0001 'iPad 1'`);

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

// ---- Timing tests (1.0.13) -------------------------------------------------------
// Set before the harness starts (it reads them at launch): a stuck negative correction on a paired
// iPhone, a positive one on an iPad, and a speaker's negative one (speakers keep theirs).

const stored = () => { try { return execSync(`defaults read ${DOMAIN} hiddenLatencyMs 2>/dev/null`).toString(); } catch { return ''; } };
let before = stored();
check('stuck iPhone correction dropped at launch', !/phone-0001/.test(before), before.replace(/\s+/g, ' '));
check('iPad correction kept', /"?tablet-0001"? = "?16\.94/.test(before));
check('speaker correction kept', /"?SPEAKER-UID-0001"? = "?-20/.test(before));
check('dropped once (flag set)', execSync(`defaults read ${DOMAIN} stuckPageCorrectionsDropped`).toString().trim() === '1');

// Pair phone-0001 and connect it.
command('pair'); const code = (await waitLine('CODE')).split(' ')[1];
let c = await connect(); let challenge = await c.next('challenge');
c.send({ type: 'pair', id: 'phone-0001', kind: 'iPhone', proof: hmac(code, `pair:${challenge.nonce}:phone-0001`) });
check('paired', (await c.next('paired'))?.type === 'paired');
const key = hmac(code, `key:${challenge.nonce}:phone-0001`);
c.close();
const phone = await connect(); challenge = await phone.next('challenge');
phone.send({ type: 'hello', id: 'phone-0001', kind: 'iPhone', rate: 48000, proto: 3, start: false, proof: hmac(key, `hello:${challenge.nonce}:phone-0001`) });
let config = await phone.next('config');
check('connected', !!config, JSON.stringify(config));
const pageOf = (s) => s.pages.find((p) => p.id === 'phone-0001');
let status = JSON.parse((await api('/api/status')).body);
const D = status.delayMs;
// No report read yet in the harness (nothing plays): a typical 30 ms, and no correction now.
check('goes by its report (typical 30 ms)', Math.abs(pageOf(status).hiddenMs - 30) < 0.01, String(pageOf(status).hiddenMs));
check('page delay = shared - 30', Math.abs(config.delayMs - Math.max(60, D - 30)) < 0.01, `${config.delayMs} vs ${D}`);

// Later by 50 ms: the total goes below zero, and it takes effect (it stopped at zero before).
const latest = async (ms = 800) => { let last = null, m; const start = Date.now(); while (Date.now() - start < ms) { m = await phone.next('config', 100); if (m) last = m; } return last; };
check('shift later by 50', (await api('/api/shift?name=phone-0001&ms=50')).status === 200);
status = JSON.parse((await api('/api/status')).body);
config = await latest();
check('total below zero kept (-20)', Math.abs(pageOf(status).hiddenMs - (-20)) < 0.01, String(pageOf(status).hiddenMs));
check('page plays 20 ms after the shared delay', config && Math.abs(config.delayMs - (status.delayMs + 20)) < 0.01, `${config?.delayMs} vs ${status.delayMs}`);
// Earlier by 100: back above zero.
check('shift earlier by 100', (await api('/api/shift?name=phone-0001&ms=-100')).status === 200);
status = JSON.parse((await api('/api/status')).body);
config = await latest();
check('total 80', Math.abs(pageOf(status).hiddenMs - 80) < 0.01, String(pageOf(status).hiddenMs));
check('page delay = shared - 80', config && Math.abs(config.delayMs - Math.max(60, status.delayMs - 80)) < 0.01, `${config?.delayMs} vs ${status.delayMs}`);
check('stored correction is +50', /"?phone-0001"? = "?50"?;/.test(stored()), stored().replace(/\s+/g, ' '));

// What the shared delay counts for a page's need.
const need = async (args) => { command(`need ${args}`); return +((await waitLine('NEED')) || 'NEED NaN').split(' ')[1]; };
check('current report followed', (await need('500 1 66')) === 66);
check('report older than 6 s: typical 130', (await need('24000 1 1088')) === 130);
check('not playing: typical 130', (await need('500 0 900')) === 130);
check('no report yet: typical 130', (await need('1000000000 0')) === 130);
check('no need in a current report: 130', (await need('500 1')) === 130);
check('capped at 250 ms (a struggling device isn\'t waited for)', (await need('500 1 5000')) === 250);
check('1.2 s need from a background page: 250', (await need('500 1 1204')) === 250);
check('never below 0', (await need('500 1 -40')) === 0);
check('5.9 s old still counts', (await need('5900 1 200')) === 200);
check('a normal 66 ms need is followed', (await need('500 1 66')) === 66);

// Sync leaves a page as it was when its reading can't be right (it would have played before its timestamps).
const reading = async (hidden, late) => { command(`reading ${hidden} ${late}`); return ((await waitLine('READING')) || '').split(' ')[1]; };
check('Sync 1 reading rejected (20.56, -106.92)', (await reading(20.56, -106.92)) === 'false');
check('first reading rejected (20.56, -108.17)', (await reading(20.56, -108.17)) === 'false');
check('Sync 2 reading applied (-86.35, +107.98)', (await reading(-86.35, 107.98)) === 'true');
check('in-time reading applied (20.56, +1.06)', (await reading(20.56, 1.06)) === 'true');
check('iPad reading applied (29.62, +0.375)', (await reading(29.62, 0.375)) === 'true');
check('Bluetooth headphones over-reporting applied (250, -100)', (await reading(250, -100)) === 'true');
check('just above the margin applied (0, -19.9)', (await reading(0, -19.9)) === 'true');
check('just below the margin rejected (0, -20.1)', (await reading(0, -20.1)) === 'false');

// Pauses: why, and when a device comes back.
command('guard');
const guardLines = {};
for (let i = 0; i < 11; i++) { const l = await waitLine('GUARD'); if (!l) break; const [, k, v] = l.split(' '); guardLines[k] = v; }
check('device falling behind by itself: not paused after 2 checks', guardLines.slow2 === 'none', guardLines.slow2);
check('…paused after 3 (slow)', guardLines.slow3 === 'slow', guardLines.slow3);
check('in the background: paused after 3 (background)', guardLines.background3 === 'background', guardLines.background3);
check('weak Wi‑Fi: not yet after 3 (lighter sound first)', guardLines.wifi3 === 'none', guardLines.wifi3);
check('…paused after 6 (wifi)', guardLines.wifi6 === 'wifi', guardLines.wifi6);
check('background pause stays while still hidden', guardLines['background-still-hidden'] === 'background');
check('background pause ends as soon as it is in front', guardLines['background-in-front'] === 'none');
check('an old "in front" report does not end it', guardLines['background-stale-report'] === 'background');
check('Wi‑Fi pause: still paused after 10 s', guardLines['wifi-after-10s'] === 'wifi');
check('Wi‑Fi pause: back after 31 s of calm', guardLines['wifi-after-31s'] === 'none');
command('pagestate');
const states = {};
for (let i = 0; i < 8; i++) { const l = await waitLine('PAGESTATE'); if (!l) break; const [, k, st, r] = l.split(' '); states[k] = `${st}/${r}`; }
check('page states and reasons', states.on === 'on/-' && states['off-active'] === 'off/-' && states['paused-off'] === 'paused/-'
  && states.background === 'full/background' && states.wifi === 'full/wifi' && states.slow === 'full/slow'
  && states['paused-while-off'] === 'paused/-' && states.room === 'full/room', JSON.stringify(states));

// Mute from the command line (the panel uses the same engine call): the page hears it's muted, and it's kept.
const phone2 = await connect(); challenge = await phone2.next('challenge');
phone2.send({ type: 'hello', id: 'phone-0001', kind: 'iPhone', rate: 48000, proto: 3, start: false, proof: hmac(key, `hello:${challenge.nonce}:phone-0001`) });
await phone2.next('config');
const latest2 = async (ms = 800) => { let last = null, m; const start = Date.now(); while (Date.now() - start < ms) { m = await phone2.next('config', 100); if (m) last = m; } return last; };
let mute = await api('/api/mute?name=phone-0001&on=1');
config = await latest2();
check('mute: ok', mute.status === 200 && JSON.parse(mute.body).muted === true, mute.body);
check('mute: the page is told it is muted, with no volume', config && config.muted === true && config.volume === 0, JSON.stringify(config));
check('mute: remembered', /phone-0001/.test(execSync(`defaults read ${DOMAIN} mutedDevices 2>/dev/null || true`).toString()));
mute = await api('/api/mute?name=phone-0001&on=0');
config = await latest2();
check('unmute: the page is told', config && config.muted === false, JSON.stringify(config));
check('unmute: forgotten', !/phone-0001/.test(execSync(`defaults read ${DOMAIN} mutedDevices 2>/dev/null || true`).toString()));
check('mute: unknown name refused', (await api('/api/mute?name=nobody-here&on=1')).status === 404);
check('mute: no name refused', (await api('/api/mute?on=1')).status === 400);
phone2.close();

// Renaming a Mac speaker in SoundMaxxing: its new name is used and matched, and an empty one goes back.
command('devices');
const speakerUIDs = [];
for (let i = 0; i < 30; i++) { const l = await waitLine('DEVICE'); if (!l || l === 'DEVICES END') break; speakerUIDs.push(l.slice(7)); }
if (speakerUIDs.length === 0) {
  console.log('SKIP renaming a speaker: this Mac has no sound output');
} else {
  const uid = speakerUIDs[0], q = encodeURIComponent(uid);
  const renamed = await api(`/api/rename?device=${q}&name=` + encodeURIComponent('Desk Speakers'));
  check('speaker renamed', renamed.status === 200 && JSON.parse(renamed.body).name === 'Desk Speakers', renamed.body);
  check('…kept', /Desk Speakers/.test(execSync(`defaults read ${DOMAIN} speakerNames 2>/dev/null || true`).toString()));
  const byNewName = await api('/api/volume?name=desk%20speak&value=50');
  check('…and found by its new name', byNewName.status === 200 && JSON.parse(byNewName.body).name === 'Desk Speakers', byNewName.body);
  const byUID = await api(`/api/volume?name=${q}&value=50`);
  check('…and still by its ID', byUID.status === 200, byUID.body);
  const back = await api(`/api/rename?device=${q}&name=`);
  check('empty name: back to macOS\'s', back.status === 200 && JSON.parse(back.body).name !== 'Desk Speakers'
    && !/Desk Speakers/.test(execSync(`defaults read ${DOMAIN} speakerNames 2>/dev/null || true`).toString()), back.body);
}
check('rename: unknown device refused', (await api('/api/rename?device=nothing-like-this&name=x')).status === 404);

// A second launch doesn't drop corrections measured since.
phone.close();
harness.kill();
await sleep(500);
execSync(`defaults write ${DOMAIN} hiddenLatencyMs -dict phone-0001 -float -40`);
const again = spawn(HARNESS, [], {
  env: { ...process.env, SOUNDMAXXING_PORT_OFFSET: '40', SOUNDMAXXING_ALLOW_LOCAL_PAGE: '1', SOUNDMAXXING_MUTE: '1', SOUNDMAXXING_NETWORK_KEY: 'pairtest' },
  stdio: ['pipe', 'pipe', 'pipe'] });
let ready = false; again.stdout.on('data', (d) => { if (d.toString().includes('READY')) ready = true; });
for (let i = 0; i < 100 && !ready; i++) await sleep(50);
check('second launch keeps a negative correction', ready && /"?phone-0001"? = "?-40"?;/.test(stored()), stored().replace(/\s+/g, ' '));
again.kill();
try { execSync(`defaults delete ${DOMAIN} 2>/dev/null`); } catch {}
console.log(failures ? `${failures} FAILED` : 'ALL PASS');
process.exit(failures ? 1 : 0);
