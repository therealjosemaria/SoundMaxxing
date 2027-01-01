// Takes the README's pictures of SoundMaxxing, in docs/images:
// - the panel, from the app's demo mode (SOUNDMAXXING_DEMO in TestOptions.swift: example devices, no
//   sound device touched, nothing connected), its window captured with macOS's own shadow;
// - the page on an iPhone, the real Resources/player.html in Google Chrome at an iPhone's size, set to
//   the state each picture shows;
// - hero.png, the panel next to an iPhone playing along;
// - the icon in lipsync-on.png and lipsync-off.png. Those came from a demo page that's no longer in the
//   repository, so only their icon is drawn again, from icon.png;
// - install-terminal.png, Terminal with the install line pasted and what install.sh prints.
// Run after ./build.sh, on a Mac with a display (the panel opens at the top right of the Mac's own
// display for a few seconds per picture). Needs Google Chrome, and Screen Recording for the terminal.
//   node --experimental-websocket docs/images/make-pictures.mjs [picture ...]   (all, or only those named)
import { spawn, execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:http';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const app = join(root, 'build', 'SoundMaxxing.app', 'Contents', 'MacOS', 'SoundMaxxing');
const sleep = ms => new Promise(r => setTimeout(r, ms));
const dataURL = file => 'data:image/png;base64,' + readFileSync(file).toString('base64');

// The panel: one demo scene, and the window it prints (`panel`, or `other` for the Options popover).
async function panel(scene, file, which = 'panel') {
  const demo = spawn(app, [], { env: { ...process.env, SOUNDMAXXING_DEMO: scene }, stdio: ['ignore', 'pipe', 'ignore'] });
  let out = '';
  demo.stdout.on('data', chunk => (out += chunk));
  for (let i = 0; i < 150 && !/ panel\n/.test(out); i++) await sleep(100);
  await sleep(400);
  const line = out.split('\n').find(l => l.startsWith('window ') && l.endsWith(` ${which}`));
  try {
    if (!line) throw new Error(`${scene}: the demo showed no ${which} window`);
    execFileSync('screencapture', ['-x', `-l${line.split(' ')[1]}`, join(here, file)]);
  } finally {
    demo.kill();
    await new Promise(r => demo.once('exit', r));
  }
  console.log(`${file} (${scene})`);
}

// Headless Chrome, driven over its debugging connection.
const profile = join(tmpdir(), 'soundmaxxing-pictures');
rmSync(profile, { recursive: true, force: true });
let chrome, ws, id = 0;
async function openChrome() {
  chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-port=9359',
    `--user-data-dir=${profile}`, '--no-first-run', '--hide-scrollbars', 'about:blank'], { stdio: 'ignore' });
  let target;
  for (let i = 0; i < 60 && !target; i++) {
    await sleep(250);
    try { target = (await (await fetch('http://127.0.0.1:9359/json')).json()).find(t => t.type === 'page'); } catch {}
  }
  ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise(r => (ws.onopen = r));
  await call('Page.enable');
}
function call(method, params = {}) {
  return new Promise(resolve => {
    const n = ++id;
    const handler = e => { const m = JSON.parse(e.data); if (m.id === n) { ws.removeEventListener('message', handler); resolve(m.result); } };
    ws.addEventListener('message', handler);
    ws.send(JSON.stringify({ id: n, method, params }));
  });
}
async function shoot({ url, html, width, height, scale = 2, scheme = 'light', script = '', transparent = false }, file) {
  await call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: scale, mobile: false });
  await call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: scheme }] });
  await call('Emulation.setDefaultBackgroundColorOverride', transparent ? { color: { r: 0, g: 0, b: 0, a: 0 } } : {});
  await call('Page.navigate', { url: url ?? 'data:text/html;charset=utf-8,' + encodeURIComponent(html) });
  await sleep(700);
  if (script) await call('Runtime.evaluate', { expression: script });
  await sleep(500);  // the button's colour fades over a quarter of a second
  const shot = await call('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width, height, scale: 1 } });
  writeFileSync(resolve(here, file), Buffer.from(shot.data, 'base64'));
  if (!file.startsWith('/')) console.log(file);
}

// The page, served as the Mac serves it, with no Mac to connect to: each picture sets what it shows.
const page = readFileSync(join(root, 'Resources', 'player.html'), 'utf8')
  .replace('__SOCKET_PORT__', '9').replace('__PAGE_VERSION__', 'pictures');
const server = createServer((_, res) => { res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' }); res.end(page); });
await new Promise(r => server.listen(0, '127.0.0.1', r));
const pageURL = `http://127.0.0.1:${server.address().port}/`;
const iPhone = { url: pageURL, width: 393, height: 852 };
const showing = (name, look, icon, label, hint) =>
  `showState = () => {}; $("name").textContent = ${JSON.stringify(name)}; setHint(${hint ?? 'null'}); setButton("${look}", "${icon}", "${label}", null);`;

// All the pictures, or only those named on the command line.
const only = new Set(process.argv.slice(2).map(name => name.replace(/\.png$/, '')));
const wanted = file => !only.size || only.has(file.replace(/\.png$/, ''));

for (const [scene, file, which] of [['panel-dark', 'panel-dark.png'], ['microphone-dark', 'microphone-dark.png'],
  ['add-dark', 'add-dark.png'], ['trouble-dark', 'trouble-dark.png'], ['options-dark', 'options-dark.png', 'other']]) {
  if (wanted(file)) await panel(scene, file, which);
}

await openChrome();
try {
  if (wanted('phone-play-light.png')) await shoot({ ...iPhone, script: showing('iPhone 1', 'start', 'play', 'Play') }, 'phone-play-light.png');
  if (wanted('phone-paused-light.png')) await shoot({ ...iPhone, script: showing('iPhone 1', 'no', 'no', 'Paused', 'HINTS.wifi') }, 'phone-paused-light.png');

  // The hero: the panel and an iPhone playing along, on a dark background with rings of sound.
  if (wanted('hero.png')) {
  const playing = join(tmpdir(), 'soundmaxxing-phone-playing.png');
  await shoot({ ...iPhone, scheme: 'dark', script: showing('iPhone 1', 'stop', 'stop', 'Stop') }, playing);
  const rings = Array.from({ length: 9 }, (_, i) => `<circle cx="900" cy="495" r="${150 + i * 170}"/>`).join('');
  await shoot({ width: 1800, height: 990, scale: 1, transparent: true, html: `<!doctype html><html><body style="margin:0">
<div style="position:relative;width:1800px;height:990px;border-radius:44px;overflow:hidden;
  background:radial-gradient(circle at 50% 50%, #232325 0%, #161617 55%, #0c0c0d 100%)">
  <svg width="1800" height="990" style="position:absolute;inset:0" fill="none" stroke="#ffffff" stroke-opacity="0.07" stroke-width="2">${rings}</svg>
  <img src="${dataURL(join(here, 'panel-dark.png'))}" style="position:absolute;left:232px;top:58px;height:874px">
  <div style="position:absolute;left:996px;top:78px;width:404px;height:834px;border-radius:64px;background:#000;
    box-shadow:0 0 0 3px #3a3a3c, 0 30px 80px rgba(0,0,0,.5);overflow:hidden">
    <img src="${dataURL(playing)}" style="position:absolute;left:10px;top:10px;width:384px;height:814px;border-radius:54px;object-fit:cover">
    <div style="position:absolute;left:142px;top:26px;width:120px;height:34px;border-radius:17px;background:#000"></div>
  </div>
</div></body></html>` }, 'hero.png');
  }

  // Installing: Terminal with the README's install line pasted, and what install.sh prints.
  if (wanted('install-terminal.png')) {
    const line = readFileSync(join(root, 'README.md'), 'utf8').match(/curl -fsSL \S+install\.sh \| bash/)[0];
    await shoot({ width: 892, height: 176, transparent: true, html: `<!doctype html><html><head><meta charset="utf-8"><style>
body { margin: 0; }
.window { margin: 16px; width: 860px; border-radius: 12px; overflow: hidden; background: #1c1c1e; color: #f2f2f7;
  box-shadow: 0 12px 36px rgba(0,0,0,.35), 0 0 0 1px rgba(255,255,255,.08); font: 12.5px/1.6 "SF Mono", Menlo, monospace; }
.bar { height: 32px; background: #2c2c2e; display: flex; align-items: center; padding: 0 12px; position: relative; }
.dot { width: 12px; height: 12px; border-radius: 50%; margin-right: 8px; }
.title { position: absolute; left: 0; right: 0; text-align: center; font: 600 13px -apple-system, system-ui; color: #98989d; }
.text { padding: 14px 18px 18px; white-space: pre-wrap; }
</style></head><body><div class="window"><div class="bar"><span class="dot" style="background:#ff5f57"></span><span class="dot"
style="background:#febc2e"></span><span class="dot" style="background:#28c840"></span><div class="title">Terminal</div></div>
<div class="text"><span style="color:#8e8e93">~ %</span> ${line}
Downloading SoundMaxxing…
Add lip sync for video? It asks for your Mac password once. [Y/n] y
<b>✓ SoundMaxxing is ready, in your menu bar.</b></div></div></body></html>` }, 'install-terminal.png');
  }

  // The lip-sync pictures' icon, where their page showed it (66 pixels square, 24 from the left and 26.5
  // from the top, on black).
  for (const file of ['lipsync-on.png', 'lipsync-off.png'].filter(wanted)) {
    const picture = join(here, file);
    const [width, height] = ['pixelWidth', 'pixelHeight'].map(key =>
      +execFileSync('sips', ['-g', key, picture]).toString().match(new RegExp(`${key}: (\\d+)`))[1]);
    await shoot({ width, height, scale: 1, html: `<!doctype html><html><body style="margin:0;position:relative">
<img src="${dataURL(picture)}" style="display:block">
<div style="position:absolute;left:18px;top:20px;width:80px;height:80px;background:#000"></div>
<img src="${dataURL(join(here, 'icon.png'))}" style="position:absolute;left:24px;top:26.5px;width:66px;height:66px">
</body></html>` }, file);
  }
} finally {
  ws?.close();
  chrome?.kill();
  server.close();
}
