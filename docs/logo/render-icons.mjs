// Renders docs/logo/icon.svg to every app icon size, with Google Chrome (headless), then builds
// Resources/AppIcon.icns and docs/images/icon.png. Small sizes get thicker strokes so the mark stays crisp.
// Run: node --experimental-websocket docs/logo/render-icons.mjs   (needs Google Chrome and macOS's iconutil)
import { spawn, execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, mkdirSync, rmSync, copyFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const svg = readFileSync(join(here, 'icon.svg'), 'utf8');
const markStroke = +svg.match(/stroke="#ffffff" stroke-width="([\d.]+)"/)[1];
const thicker = px => (px <= 16 ? 2.2 : px <= 32 ? 1.7 : px <= 64 ? 1.3 : px <= 128 ? 1.1 : 1);

const work = join(tmpdir(), 'soundmaxxing-icons');
rmSync(work, { recursive: true, force: true });
const iconset = join(work, 'AppIcon.iconset');
mkdirSync(iconset, { recursive: true });

const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-port=9358',
  `--user-data-dir=${join(work, 'profile')}`, '--no-first-run', 'about:blank'], { stdio: 'ignore' });
const sleep = ms => new Promise(r => setTimeout(r, ms));
let target;
for (let i = 0; i < 60 && !target; i++) { await sleep(250); try { target = (await (await fetch('http://127.0.0.1:9358/json')).json()).find(t => t.type === 'page'); } catch {} }
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise(r => (ws.onopen = r));
let id = 0;
const call = (method, params = {}) => new Promise(r => { const n = ++id; const h = e => { const m = JSON.parse(e.data); if (m.id === n) { ws.removeEventListener('message', h); r(m.result); } }; ws.addEventListener('message', h); ws.send(JSON.stringify({ id: n, method, params })); });
await call('Page.enable');
await call('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } });

async function render(px, file) {
  const variant = svg.replaceAll(`stroke="#ffffff" stroke-width="${markStroke}"`, `stroke="#ffffff" stroke-width="${(markStroke * thicker(px)).toFixed(2)}"`)
    .replace('<svg ', `<svg style="width:${px}px;height:${px}px;display:block" `);
  await call('Emulation.setDeviceMetricsOverride', { width: px, height: px, deviceScaleFactor: 1, mobile: false });
  await call('Page.navigate', { url: 'data:text/html;charset=utf-8,' + encodeURIComponent(`<html><body style="margin:0;background:transparent">${variant}</body></html>`) });
  await sleep(350);
  const shot = await call('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width: px, height: px, scale: 1 } });
  writeFileSync(file, Buffer.from(shot.data, 'base64'));
}

for (const size of [16, 32, 128, 256, 512]) {
  await render(size, join(iconset, `icon_${size}x${size}.png`));
  await render(size * 2, join(iconset, `icon_${size}x${size}@2x.png`));
}
ws.close();
chrome.kill();

execFileSync('iconutil', ['-c', 'icns', '-o', join(root, 'Resources', 'AppIcon.icns'), iconset]);
copyFileSync(join(iconset, 'icon_128x128@2x.png'), join(root, 'docs', 'images', 'icon.png'));
console.log('wrote Resources/AppIcon.icns and docs/images/icon.png');
