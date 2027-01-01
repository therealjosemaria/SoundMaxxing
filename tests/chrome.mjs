// End-to-end: the real player page in headless Chrome (muted) against the pairing harness.
import { fileURLToPath } from 'node:url';
import path from 'node:path';
const HERE = path.dirname(fileURLToPath(import.meta.url));
const BUILD = path.join(HERE, 'build');
const HARNESS = path.join(BUILD, 'soundmaxxing-test');
import { spawn, execSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import net from 'node:net';
const DOMAIN = 'soundmaxxing-test', PAGE = 8810;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failures = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${detail !== '' ? ' — ' + detail : ''}`); if (!ok) failures++; };
try { execSync(`defaults delete ${DOMAIN} 2>/dev/null`); } catch {}
const harness = spawn(HARNESS, [], {
  env: { ...process.env, SOUNDMAXXING_PORT_OFFSET: '40', SOUNDMAXXING_ALLOW_LOCAL_PAGE: '1', SOUNDMAXXING_MUTE: '1', SOUNDMAXXING_NETWORK_KEY: 'pairtest' },
  stdio: ['pipe', 'pipe', 'pipe'] });
const lines = [];
harness.stdout.on('data', (d) => { for (const l of d.toString().split('\n')) if (l.trim()) lines.push(l.trim()); });
const waitLine = async (prefix, ms = 4000) => { const t = Date.now(); while (Date.now() - t < ms) { const i = lines.findIndex((l) => l.startsWith(prefix)); if (i >= 0) return lines.splice(i, 1)[0]; await sleep(30); } return null; };
const command = (c) => harness.stdin.write(c + '\n');
await waitLine('READY', 8000);
const api = (path) => new Promise((resolve) => { const s = net.connect(PAGE, '127.0.0.1'); let d = ''; s.on('data', (x) => (d += x)); s.on('close', () => resolve(JSON.parse(d.split('\r\n\r\n')[1]))); s.write(`GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${PAGE}\r\nX-SoundMaxxing: 1\r\nConnection: close\r\n\r\n`); });

execSync(`rm -rf '${path.join(BUILD, 'chrome-profile')}'`);
const chrome = spawn(process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--mute-audio', '--remote-debugging-port=9361',
  `--user-data-dir=${path.join(BUILD, 'chrome-profile')}`, '--no-first-run', 'about:blank'], { stdio: 'ignore' });
let target; for (let i = 0; i < 60 && !target; i++) { await sleep(250); try { target = (await (await fetch('http://127.0.0.1:9361/json')).json()).find((t) => t.type === 'page'); } catch {} }
const ws = new WebSocket(target.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r));
let id = 0; const call = (method, params = {}) => new Promise((r) => { const n = ++id; const h = (e) => { const m = JSON.parse(e.data); if (m.id === n) { ws.removeEventListener('message', h); r(m.result); } }; ws.addEventListener('message', h); ws.send(JSON.stringify({ id: n, method, params })); });
const js = async (expression) => (await call('Runtime.evaluate', { expression, returnByValue: true })).result.value;
const shot = async (file) => writeFileSync(file, Buffer.from((await call('Page.captureScreenshot', { format: 'png' })).data, 'base64'));
await call('Page.enable'); await call('Runtime.enable');
await call('Emulation.setDeviceMetricsOverride', { width: 390, height: 700, deviceScaleFactor: 2, mobile: true });
const view = () => js(`JSON.stringify({ href: location.href, key: localStorage.getItem('soundmaxxing.key'), id: localStorage.getItem('soundmaxxing.id'),
  name: document.getElementById('name').textContent, label: document.getElementById('button').getAttribute('aria-label'),
  hint: !document.getElementById('hint').hidden })`).then(JSON.parse);

// C1: scan the code → pairs at once.
command('pair'); const code = (await waitLine('CODE')).split(' ')[1];
await call('Page.navigate', { url: `http://127.0.0.1:${PAGE}/#pair=${code}` });
check('Mac told it paired', (await waitLine('PAIRED', 5000)) === `PAIRED ${code}`);
await sleep(300);
let v = await view();
check('code left the address', v.href === `http://127.0.0.1:${PAGE}/`, v.href);
check('key stored', /^[0-9a-f]{64}$/.test(v.key || ''));
check('name shown, Start button, no hint', v.name === 'Mac 1' && v.label === 'Start' && !v.hint, JSON.stringify(v));
await shot(path.join(BUILD, 'paired.png'));

// C2: connect with the key (as after Start, without sound).
await js('started = true; connect(); true');
await sleep(1200);
let status = await api('/api/status');
check('page proves its key and is listed', status.pages.some((p) => p.id === v.id && p.name === 'Mac 1'), JSON.stringify(status.pages.map((p) => p.name)));
const sessionCode = await js(`sessionStorage.getItem('soundmaxxing.pair')`);
check('code gone from the tab', sessionCode === null);

// C3: Forget on the Mac → the page says how to pair.
command('forget'); await waitLine('FORGOTTEN');
await sleep(800);
v = await view();
check('after Forget: hint, Not paired, key gone', v.hint && v.label === 'Not paired' && v.key === null, JSON.stringify(v));
await sleep(2500);
status = await api('/api/status');
check('…and it doesn\'t reconnect', status.pages.length === 0 && (await js('socket.readyState')) === 3);
await shot(path.join(BUILD, 'forgotten.png'));

// C4: a brand-new device without a code.
await js('localStorage.clear(); sessionStorage.clear(); true');
await call('Page.navigate', { url: `http://127.0.0.1:${PAGE}/` });
await sleep(700);
v = await view();
check('new device without a code: hint at once', v.hint && v.label === 'Not paired', JSON.stringify(v));
await call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });
await sleep(200);
await shot(path.join(BUILD, 'new-dark.png'));
await call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'light' }] });

// C5: an old or wrong code.
await call('Page.navigate', { url: `http://127.0.0.1:${PAGE}/#pair=bogusbogusbogusbogus12` });
await sleep(1500);
v = await view();
check('wrong code: hint, address clean', v.hint && v.label === 'Not paired' && !v.href.includes('#'), JSON.stringify(v));

// C6: Copy Link style code (timed), then re-pair the same device.
command('pair'); const code3 = (await waitLine('CODE')).split(' ')[1];
await call('Page.navigate', { url: `http://127.0.0.1:${PAGE}/#pair=${code3}` });
check('pairs again after Forget', (await waitLine('PAIRED', 5000)) === `PAIRED ${code3}`);
await sleep(300);
v = await view();
check('…Start shown', v.label === 'Start' && !v.hint && /^[0-9a-f]{64}$/.test(v.key || ''), JSON.stringify(v));

// C7: why it can't play, in a line under the button (the Mac sends the reason with the state).
await js('started = true; connect(); true');
await sleep(1200);
const line = () => js(`JSON.stringify({ hint: document.getElementById('hint').hidden ? null : document.getElementById('hint').textContent, label: document.getElementById('button').getAttribute('aria-label') })`).then(JSON.parse);
for (const [reason, expected] of [['wifi', 'The Wi‑Fi is too weak here'], ['background', 'Paused while this page was in the background'], ['slow', 'This device fell behind'], ['room', 'The Wi‑Fi is full']]) {
  await js(`pageState = "full"; pauseReason = "${reason}"; showState(); true`);
  const h = await line();
  check(`reason ${reason}: says why and what helps`, !!h.hint && h.hint.startsWith(expected) && h.label === (reason === 'room' ? 'Wi-Fi is busy' : 'Paused'), JSON.stringify(h));
}
await js(`pageState = "on"; pauseReason = ""; mutedOnMac = true; showState(); true`);
let h = await line();
check('muted on the Mac: says so', h.hint === 'Muted on the Mac.' && h.label === 'Stop', JSON.stringify(h));
await js(`mutedOnMac = false; showState(); true`);
h = await line();
check('playing normally: no line', h.hint === null, JSON.stringify(h));
await js(`pageState = "full"; pauseReason = "background"; showState(); true`);
await shot(path.join(BUILD, 'paused-background.png'));
const sent = await js(`(() => { let last = null; const real = socket.send.bind(socket); socket.send = (m) => { last = m; real(m); }; report(); socket.send = real; return last; })()`);
check('its report says whether it is in front', !!sent && JSON.parse(sent).hidden === 0, sent);

ws.close(); chrome.kill(); harness.kill();
console.log(failures ? `${failures} FAILED` : 'ALL PASSED');
process.exit(failures ? 1 : 0);
