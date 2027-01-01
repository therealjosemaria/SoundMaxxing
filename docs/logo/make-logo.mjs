// SoundMaxxing's logo: a monogram of the founder's two hand-drawn letters, redrawn with geometry.
// The S keeps its line through it; the M keeps its two tall loops, each rising from the left across its
// stem, turning over the top and coming straight down.
//
// Built from circles and their tangents, so every join is smooth and everything is one stroke weight:
// - the S: two circles (the top one set a little right and the bottom one a little left, as in the
//   sketch) joined by the straight tangent that crosses between them, squeezed sideways into ellipses.
//   Its line hangs from the top curve, like the M's stems from their loops, and stops a stroke short
//   of the bottom curve;
// - the M: two identical loops, each a circle on top of an upright stem, with a rise that crosses the
//   stem low and curves up into the circle on its tangent.
// Spacing rules: the stroke is 10% of the letters' height, and no white space inside or between the
// letters is narrower than one stroke (1.5 strokes between the S and the M, at the top and the bottom).
// Writes logo.svg (the mark, black), logo-white.svg and icon.svg (the app icon).
// Run: node docs/logo/make-logo.mjs   (then node --experimental-websocket docs/logo/render-icons.mjs)
import { writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
const here = dirname(fileURLToPath(import.meta.url));
const out = file => resolve(here, process.env.OUT_DIR ?? '.', file);

// Design units: the letters are 100 tall (top 0, baseline 100), y down. Angles in degrees, y down too
// (a growing angle turns clockwise on screen).
const W = 10;          // the one stroke
const overshoot = 1.5; // round tops and bottoms reach a little past, so they look the same height
const S = { squeeze: 0.82, top: 24, bottom: 25.5, shift: 7, startAt: -25, endAt: 160 };
const M = { loop: 11.5, gap: 45, tail: 14, rise: 52, space: 0.3 };

const rad = d => (d * Math.PI) / 180, deg = r => (r * 180) / Math.PI;
const at = (c, r, a) => [c[0] + r * Math.cos(rad(a)), c[1] + r * Math.sin(rad(a))];
const below = (a, ref) => { while (a >= ref) a -= 360; while (a < ref - 360) a += 360; return a; };
const above = (a, ref) => { while (a <= ref) a += 360; while (a > ref + 360) a -= 360; return a; };
const dir = a => [Math.cos(rad(a)), Math.sin(rad(a))];

// A pen that draws in design units, squeezed sideways by `squeeze`, as lines and cubic Béziers.
class Pen {
  constructor(squeeze = 1) { this.squeeze = squeeze; this.parts = []; }
  map(p) { return [p[0] * this.squeeze, p[1]]; }
  move(p) { this.parts.push({ m: this.map(p) }); return this; }
  line(p) { this.parts.push({ l: this.map(p) }); return this; }
  curve(a, b, c) { this.parts.push({ c: [a, b, c].map(q => this.map(q)) }); return this; }
  // An arc of circle (c, r) from angle a0 to a1, in pieces of at most 60 degrees.
  arc(c, r, a0, a1) {
    const n = Math.max(1, Math.ceil(Math.abs(a1 - a0) / 60));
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
  // Points along the stroke's centre, for exact bounds and balance.
  points() {
    const pts = []; let cur;
    for (const p of this.parts) {
      if (p.m) { cur = p.m; pts.push(cur); continue; }
      const [a, b, c] = p.l ? [cur, p.l, p.l] : p.c;
      for (let t = 0.02; t <= 1.0001; t += 0.02) {
        const u = 1 - t;
        pts.push(p.l ? [cur[0] + (c[0] - cur[0]) * t, cur[1] + (c[1] - cur[1]) * t]
          : [0, 1].map(i => u * u * u * cur[i] + 3 * u * u * t * a[i] + 3 * u * t * t * b[i] + t * t * t * c[i]));
      }
      cur = c;
    }
    return pts;
  }
}

// The S, around x = 0.
const c1 = [S.shift, S.top - overshoot], c2 = [-S.shift, 100 - S.bottom + overshoot];
const spineLeaves = deg(Math.atan2(c2[1] - c1[1], c2[0] - c1[0])) + deg(Math.acos((S.top + S.bottom) / Math.hypot(c2[0] - c1[0], c2[1] - c1[1])));
const spineArrives = spineLeaves - 180;
const sCurve = new Pen(S.squeeze).move(at(c1, S.top, S.startAt)).arc(c1, S.top, S.startAt, below(spineLeaves, S.startAt))
  .line(at(c2, S.bottom, spineArrives)).arc(c2, S.bottom, spineArrives, above(S.endAt, spineArrives));
const topAt0 = c1[1] - Math.sqrt(S.top ** 2 - c1[0] ** 2), bottomAt0 = c2[1] + Math.sqrt(S.bottom ** 2 - c2[0] ** 2);
const sLine = new Pen(S.squeeze).move([0, topAt0]).line([0, bottomAt0 - 2 * W]); // a stroke's gap above the bottom

// The M: two identical loops, the first placed M.space strokes of white from the S.
const sRight = Math.max(...sCurve.points().map(p => p[0])) + W / 2;
const mPen = new Pen();
const stem1 = sRight + M.space * W + W / 2 + M.tail;
for (const s of [stem1, stem1 + M.gap]) {
  const c = [s + M.loop, M.loop - overshoot], meet = at(c, M.loop, 0); // the loop's right side, going up
  const from = [s - M.tail, 100], d0 = dir(-M.rise), len = Math.hypot(meet[0] - from[0], meet[1] - from[1]);
  mPen.move(from).curve([from[0] + d0[0] * len * 0.35, from[1] + d0[1] * len * 0.35], [meet[0], meet[1] + len * 0.5], meet)
    .arc(c, M.loop, 0, -180).line([s, 100]);
}
const pens = [sCurve, sLine, mPen];

// Exact bounds, stroke included, and the ink's own centre (the M carries more of it).
const all = pens.flatMap(p => p.points());
const minX = Math.min(...all.map(p => p[0])) - W / 2, maxX = Math.max(...all.map(p => p[0])) + W / 2;
const minY = Math.min(...all.map(p => p[1])) - W / 2, maxY = Math.max(...all.map(p => p[1])) + W / 2;
const width = maxX - minX, height = maxY - minY;
const inkX = all.reduce((sum, p) => sum + p[0], 0) / all.length;
const mark = color => pens.map(p =>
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

// The app icon: the mark in white on a black squircle, on Apple's icon grid (824 of 1024, radius 185),
// two-thirds of its width, centred half way between its box and its ink.
const size = 1024, inset = 100, shape = size - 2 * inset;
const scale = (shape * 0.66) / width;
const tx = size / 2 - ((minX + width / 2 + inkX) / 2) * scale, ty = size / 2 - (minY + height / 2) * scale;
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
  <g transform="translate(${tx.toFixed(1)} ${ty.toFixed(1)}) scale(${scale.toFixed(4)})">
    ${mark('#ffffff')}
  </g>
</svg>
`);
// The iPhone and iPad home screen icon: the same mark on a full black square (iOS rounds the corners
// itself), at the same share of the width as on the app icon.
const touchScale = (size * 0.66) / width;
const touchX = size / 2 - ((minX + width / 2 + inkX) / 2) * touchScale, touchY = size / 2 - (minY + height / 2) * touchScale;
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
  <g transform="translate(${touchX.toFixed(1)} ${touchY.toFixed(1)}) scale(${touchScale.toFixed(4)})">
    ${mark('#ffffff')}
  </g>
</svg>
`);
console.log(`mark ${width.toFixed(1)} x ${height.toFixed(1)}`);
