// SoundMaxxing's logo: the founder's sketch of an S around an M, redrawn with geometry.
// - The M is two sharp teeth. Each rises on a circle that steepens into its apex and drops straight
//   down; the second is higher, and its rise starts low inside the S, so it crosses the first drop:
//   the X inside the M.
// - The S is two U's of the same size, one upright at the bottom left and one upside down at the top
//   right. The bottom one's inner arm crosses the M's long rise: the second X. The top one's inner
//   leg hangs into the M between its apexes and crosses nothing.
// - One stroke weight with round ends. Upright strokes stand one stroke of white apart, and no white
//   space is narrower than a stroke (the script checks), so the mark stays clear at small sizes.
// - Drawn upright, then leant back 6 degrees as in the sketch, which also opens the two X's.
// Writes logo.svg (the mark, black), logo-white.svg, icon.svg (the app icon) and touch-icon.svg.
// Run: node docs/logo/make-logo.mjs   (then node --experimental-websocket docs/logo/render-icons.mjs)
import { writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
const here = dirname(fileURLToPath(import.meta.url));
const out = file => resolve(here, process.env.OUT_DIR ?? '.', file);

// Design units, y down, before the lean. The first drop stands at x = 0.
const W = 5.5;            // the one stroke
const apart = 2 * W;      // centre to centre of neighbouring upright strokes
const lean = 6;           // degrees the upright strokes lean back (about y = 50)
const bowl = 18;          // radius of both U's
const apex1 = [0, 30], steep1 = 66, foot1 = [-32, 72]; // first tooth: apex, the rise's angle there, its start
const apex2 = [apart + bowl, 26], steep2 = 74;          // second tooth, centred under the top U
const crossAt = 71;       // where the second rise crosses the first drop: the X
const drop = 57;          // both drops are this long
const foot2 = apex1[1] + drop;                          // the second rise starts level with the first drop's end
const bottomU = { bottom: 104, outerEnd: 48, innerEnd: 66.5 };
const topU = { top: -8, innerEnd: 40, outerEnd: apex2[1] }; // its outer leg ends level with the second apex

const rad = d => (d * Math.PI) / 180, deg = r => (r * 180) / Math.PI;
const sub = (a, b) => [a[0] - b[0], a[1] - b[1]], dot = (a, b) => a[0] * b[0] + a[1] * b[1];

// A pen that draws in design units, leaning them back, as lines and cubic Béziers.
class Pen {
  constructor() { this.parts = []; }
  map(p) { return [p[0] + (p[1] - 50) * Math.tan(rad(lean)), p[1]]; }
  move(p) { this.parts.push({ m: this.map(p) }); return this; }
  line(p) { this.parts.push({ l: this.map(p) }); return this; }
  curve(a, b, c) { this.parts.push({ c: [a, b, c].map(q => this.map(q)) }); return this; }
  // An arc of circle (c, r) from angle a0 to a1 (degrees; y down, so growing angles turn clockwise).
  arc(c, r, a0, a1) {
    const n = Math.max(1, Math.ceil(Math.abs(a1 - a0) / 45));
    for (let i = 0; i < n; i++) {
      const s = rad(a0 + ((a1 - a0) * i) / n), e = rad(a0 + ((a1 - a0) * (i + 1)) / n);
      const k = (4 / 3) * Math.tan((e - s) / 4) * r;
      const p0 = [c[0] + r * Math.cos(s), c[1] + r * Math.sin(s)], p3 = [c[0] + r * Math.cos(e), c[1] + r * Math.sin(e)];
      this.curve([p0[0] - k * Math.sin(s), p0[1] + k * Math.cos(s)], [p3[0] + k * Math.sin(e), p3[1] - k * Math.cos(e)], p3);
    }
    return this;
  }
  get d() {
    const f = n => +n.toFixed(2);
    return this.parts.map(p => p.m ? `M ${f(p.m[0])} ${f(p.m[1])}` : p.l ? `L ${f(p.l[0])} ${f(p.l[1])}`
      : `C ${p.c.map(q => `${f(q[0])} ${f(q[1])}`).join(', ')}`).join(' ');
  }
  // Points along the stroke's centre, each with the length it stands for (for bounds, balance, checks).
  points(step = 0.01) {
    const pts = []; let cur;
    for (const p of this.parts) {
      if (p.m) { cur = p.m; pts.push({ p: cur, w: 0 }); continue; }
      const [a, b, c] = p.l ? [cur, p.l, p.l] : p.c;
      let last = cur;
      for (let t = step; t <= 1.0001; t += step) {
        const u = 1 - t;
        const q = p.l ? [cur[0] + (c[0] - cur[0]) * t, cur[1] + (c[1] - cur[1]) * t]
          : [0, 1].map(i => u * u * u * cur[i] + 3 * u * u * t * a[i] + 3 * u * t * t * b[i] + t * t * t * c[i]);
        pts.push({ p: q, w: Math.hypot(q[0] - last[0], q[1] - last[1]) });
        last = q;
      }
      cur = c;
    }
    return pts;
  }
}

// The circle through `from` that reaches `apex` at `steep` degrees above level, heading up and right.
function rise(from, apex, steep) {
  const n = [-Math.sin(rad(steep)), -Math.cos(rad(steep))]; // from the apex towards the centre
  const d = sub(apex, from), r = -dot(d, d) / (2 * dot(n, d));
  const c = [apex[0] + r * n[0], apex[1] + r * n[1]];
  return { c, r, angle: q => deg(Math.atan2(q[1] - c[1], q[0] - c[0])) };
}

// The M. The second rise is the circle through the X; it starts where that circle comes level with
// the first drop's end.
const r1 = rise(foot1, apex1, steep1);
const tooth1 = new Pen().move(foot1).arc(r1.c, r1.r, r1.angle(foot1), r1.angle(apex1)).line([apex1[0], apex1[1] + drop]);
const r2 = rise([apex1[0], crossAt], apex2, steep2);
const start2 = [r2.c[0] + Math.sqrt(r2.r ** 2 - (foot2 - r2.c[1]) ** 2), foot2];
const tooth2 = new Pen().move(start2).arc(r2.c, r2.r, r2.angle(start2), r2.angle(apex2)).line([apex2[0], apex2[1] + drop]);

// The S: the bottom U's inner arm and the top U's inner leg stand either side of the first drop.
const uIn = apex1[0] - apart, uOut = uIn - 2 * bowl, uY = bottomU.bottom - bowl;
const bottom = new Pen().move([uOut, bottomU.outerEnd]).line([uOut, uY]).arc([uOut + bowl, uY], bowl, 180, 0).line([uIn, bottomU.innerEnd]);
const nIn = apex1[0] + apart, nOut = nIn + 2 * bowl, nY = topU.top + bowl;
const top = new Pen().move([nIn, topU.innerEnd]).line([nIn, nY]).arc([nIn + bowl, nY], bowl, 180, 360).line([nOut, topU.outerEnd]);
const pens = { bottom, top, tooth1, tooth2 };

// Check the white space: around every free end, and between strokes that never cross.
const pts = Object.fromEntries(Object.entries(pens).map(([k, pen]) => [k, pen.points(0.004).map(q => q.p)]));
const dist = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1]);
const nearest = (q, k) => Math.min(...pts[k].map(s => dist(q, s)));
let least = Infinity;
for (const k of Object.keys(pens)) for (const q of [pts[k][0], pts[k].at(-1)])
  for (const o of Object.keys(pens)) if (o !== k) least = Math.min(least, nearest(q, o) - W);
for (const [a, b] of [['bottom', 'tooth1'], ['top', 'tooth1'], ['top', 'tooth2'], ['bottom', 'top']])
  for (const q of pts[a]) least = Math.min(least, nearest(q, b) - W);
if (least < 0.95 * W) { console.error(`white space down to ${(least / W).toFixed(2)} strokes somewhere`); process.exit(1); }

// Exact bounds, stroke included, and the ink's own centre.
const ink = Object.values(pens).flatMap(p => p.points());
const xs = ink.map(q => q.p[0]), ys = ink.map(q => q.p[1]);
const minX = Math.min(...xs) - W / 2, maxX = Math.max(...xs) + W / 2, minY = Math.min(...ys) - W / 2, maxY = Math.max(...ys) + W / 2;
const width = maxX - minX, height = maxY - minY;
const total = ink.reduce((s, q) => s + q.w, 0);
const inkX = ink.reduce((s, q) => s + q.p[0] * q.w, 0) / total, inkY = ink.reduce((s, q) => s + q.p[1] * q.w, 0) / total;
const mark = color => Object.values(pens).map(p =>
  `<path d="${p.d}" fill="none" stroke="${color}" stroke-width="${W}" stroke-linecap="round" stroke-linejoin="round"/>`).join('\n    ');

for (const [file, color] of [['logo.svg', '#000000'], ['logo-white.svg', '#ffffff']]) {
  writeFileSync(out(file),
`<svg xmlns="http://www.w3.org/2000/svg" viewBox="${minX.toFixed(2)} ${minY.toFixed(2)} ${width.toFixed(2)} ${height.toFixed(2)}" width="${Math.round(width * 4)}" height="${Math.round(height * 4)}">
  <title>SoundMaxxing</title>
  <g>
    ${mark(color)}
  </g>
</svg>
`);
}

// The app icon: the mark in white on a black squircle, on Apple's icon grid (824 of 1024, radius 185).
// The mark is tall, so its height sets its size: 74% of the squircle. It sits half way between the
// centre of its box and the centre of its ink.
const size = 1024, inset = 100, shape = size - 2 * inset;
const place = area => {
  const scale = Math.min((area * 0.74) / height, (area * 0.7) / width);
  const cx = (minX + width / 2 + inkX) / 2, cy = (minY + height / 2 + inkY) / 2;
  return `translate(${(size / 2 - cx * scale).toFixed(1)} ${(size / 2 - cy * scale).toFixed(1)}) scale(${scale.toFixed(4)})`;
};
writeFileSync(out('icon.svg'),
`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${size} ${size}" width="${size}" height="${size}">
  <title>SoundMaxxing</title>
  <defs>
    <linearGradient id="black" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#2c2c2e"/>
      <stop offset="1" stop-color="#000000"/>
    </linearGradient>
    <linearGradient id="sheen" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#ffffff" stop-opacity="0.10"/>
      <stop offset="0.5" stop-color="#ffffff" stop-opacity="0"/>
    </linearGradient>
    <filter id="drop" x="-10%" y="-10%" width="120%" height="125%">
      <feDropShadow dx="0" dy="10" stdDeviation="14" flood-color="#000" flood-opacity="0.30"/>
    </filter>
  </defs>
  <rect x="${inset}" y="${inset}" width="${shape}" height="${shape}" rx="185" fill="url(#black)" filter="url(#drop)"/>
  <rect x="${inset}" y="${inset}" width="${shape}" height="${shape}" rx="185" fill="url(#sheen)"/>
  <rect x="${inset + 1.5}" y="${inset + 1.5}" width="${shape - 3}" height="${shape - 3}" rx="183.5" fill="none" stroke="#ffffff" stroke-opacity="0.12" stroke-width="3"/>
  <g transform="${place(shape)}">
    ${mark('#ffffff')}
  </g>
</svg>
`);
// The iPhone and iPad home screen icon: the same mark on a full black square (iOS rounds the corners
// itself), at the same share of it as on the app icon.
writeFileSync(out('touch-icon.svg'),
`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${size} ${size}" width="${size}" height="${size}">
  <title>SoundMaxxing</title>
  <defs>
    <linearGradient id="black" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#2c2c2e"/>
      <stop offset="1" stop-color="#000000"/>
    </linearGradient>
  </defs>
  <rect width="${size}" height="${size}" fill="url(#black)"/>
  <g transform="${place(size)}">
    ${mark('#ffffff')}
  </g>
</svg>
`);
console.log(`mark ${width.toFixed(1)} x ${height.toFixed(1)}, least white space ${(least / W).toFixed(2)} strokes`);
