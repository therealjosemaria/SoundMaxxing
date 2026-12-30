// SoundMaxxing's logo: the hand-drawn S (with its line through it) and the two-loop M, traced from the
// founder's sketch and smoothed into curves. Writes logo.svg (the mark) and icon.svg (the app icon).
// Run: node docs/logo/make-logo.mjs
import { writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
const here = dirname(fileURLToPath(import.meta.url));

// The strokes, in the sketch's own coordinates (about 830 x 600), in drawing order.
const S = [[270, 93], [252, 72], [230, 57], [205, 49], [185, 49], [163, 58], [148, 70], [140, 90], [137, 115], [139, 140],
  [145, 165], [152, 192], [162, 220], [171, 248], [179, 275], [183, 298], [182, 318], [176, 336], [166, 354], [150, 370],
  [130, 378], [112, 378], [95, 370], [78, 355], [66, 335], [60, 310], [57, 280], [57, 256], [58, 238], [64, 235]];
const bar = [[169, 36], [172, 72], [176, 122], [180, 182], [183, 242], [185, 292], [190, 332], [197, 358], [205, 378]];
const loopA = [[524, 523], [534, 520], [548, 510], [566, 490], [584, 466], [602, 438], [618, 410], [633, 380], [645, 350],
  [653, 320], [658, 290], [659, 268], [655, 258], [647, 257], [638, 263], [628, 277], [620, 300], [614, 330], [610, 365],
  [607, 410], [606, 460], [605, 510], [606, 545]];
const loopB = [[572, 515], [582, 512], [598, 500], [618, 480], [638, 455], [656, 428], [672, 400], [686, 370], [697, 338],
  [704, 305], [707, 278], [705, 258], [698, 250], [690, 252], [681, 262], [672, 280], [665, 305], [660, 340], [656, 380],
  [653, 430], [651, 480], [649, 525]];

// The two letters the same size: the M is scaled (its points, so every stroke keeps the same
// thickness) to the S's full height, tops and bottoms aligned, and set just after the S.
const bounds = pts => ({ minX: Math.min(...pts.map(p => p[0])), maxX: Math.max(...pts.map(p => p[0])),
                         minY: Math.min(...pts.map(p => p[1])), maxY: Math.max(...pts.map(p => p[1])) });
const sBox = bounds([...S, ...bar]), mBox = bounds([...loopA, ...loopB]);
const mScale = (sBox.maxY - sBox.minY) / (mBox.maxY - mBox.minY);
const mLeft = bar[bar.length - 1][0] + 26;  // a small gap after the foot of the S's line
const placeM = pts => pts.map(([x, y]) => [(x - mBox.minX) * mScale + mLeft, (y - mBox.minY) * mScale + sBox.minY]);

// Upright, at 90 degrees: each letter is sheared about its baseline so its upright strokes stand
// straight (the S's line through it; the M's loops), then the S is set a little smaller so the two
// look the same size (its round bowl makes it read larger than the M's narrow loops).
const shearS = +(process.env.SHEAR_S ?? (bar[bar.length - 1][0] - bar[0][0]) / (bar[bar.length - 1][1] - bar[0][1]));
const shearM = +(process.env.SHEAR_M ?? -0.15);
const sSize = +(process.env.S_SIZE ?? 0.92);
const baseline = sBox.maxY;
const shear = (pts, k) => pts.map(([x, y]) => [x + (baseline - y) * k, y]);
const sCenterX = (sBox.minX + sBox.maxX) / 2;
const resizeS = pts => pts.map(([x, y]) => [sCenterX + (x - sCenterX) * sSize, baseline - (baseline - y) * sSize]);
let strokes = [resizeS(shear(S, shearS)), resizeS(shear(bar, shearS)), shear(placeM(loopA), shearM), shear(placeM(loopB), shearM)];
// The M sits just after the S: as close as it can be with a clear gap at the nearest point
// (measured along the smoothed curves, centre to centre).
{
  const dense = pts => { const out = []; for (let i = 0; i < pts.length - 1; i++) for (let t = 0; t < 1; t += 0.1) out.push([pts[i][0] + (pts[i + 1][0] - pts[i][0]) * t, pts[i][1] + (pts[i + 1][1] - pts[i][1]) * t]); return out; };
  const sPts = [...dense(strokes[0]), ...dense(strokes[1])], mPts = [...dense(strokes[2]), ...dense(strokes[3])];
  const gap = +(process.env.GAP ?? 40);
  const nearest = dx => Math.min(...mPts.map(([x, y]) => Math.min(...sPts.map(([sx, sy]) => Math.hypot(x + dx - sx, y - sy)))));
  let dx = -200;
  while (nearest(dx) < gap) dx += 1;
  strokes = [strokes[0], strokes[1], strokes[2].map(([x, y]) => [x + dx, y]), strokes[3].map(([x, y]) => [x + dx, y])];
}

// Smooth curve through the points (centripetal Catmull-Rom as cubic Béziers).
function path(points) {
  const p = [points[0], ...points, points[points.length - 1]];
  let d = `M${points[0][0].toFixed(1)} ${points[0][1].toFixed(1)}`;
  for (let i = 1; i < p.length - 2; i++) {
    const [p0, p1, p2, p3] = [p[i - 1], p[i], p[i + 1], p[i + 2]];
    const t = 1 / 6;
    const c1 = [p1[0] + (p2[0] - p0[0]) * t, p1[1] + (p2[1] - p0[1]) * t];
    const c2 = [p2[0] - (p3[0] - p1[0]) * t, p2[1] - (p3[1] - p1[1]) * t];
    d += ` C${c1[0].toFixed(1)} ${c1[1].toFixed(1)} ${c2[0].toFixed(1)} ${c2[1].toFixed(1)} ${p2[0].toFixed(1)} ${p2[1].toFixed(1)}`;
  }
  return d;
}

// Bounds of the whole mark, to centre it.
const all = strokes.flat();
const minX = Math.min(...all.map(p => p[0])), maxX = Math.max(...all.map(p => p[0]));
const minY = Math.min(...all.map(p => p[1])), maxY = Math.max(...all.map(p => p[1]));
const width = maxX - minX, height = maxY - minY;
const paths = strokes.map(path);

function mark(color, strokeWidth) {
  return paths.map(d => `<path d="${d}" fill="none" stroke="${color}" stroke-width="${strokeWidth}" stroke-linecap="round" stroke-linejoin="round"/>`).join('\n    ');
}

// The mark on its own (black), with room for the stroke.
const pad = 24;
writeFileSync(resolve(here, process.env.OUT_LOGO ?? 'logo.svg'),
`<svg xmlns="http://www.w3.org/2000/svg" viewBox="${minX - pad} ${minY - pad} ${width + 2 * pad} ${height + 2 * pad}" width="${Math.round(width + 2 * pad)}" height="${Math.round(height + 2 * pad)}">
  <title>SoundMaxxing</title>
  <g>
    ${mark('#000000', 15)}
  </g>
</svg>
`);

// The app icon: the mark in white on a black squircle, on Apple's icon grid (824 of 1024, radius 185).
const size = 1024, inset = 100, shapeSize = size - 2 * inset;
const scale = Math.min(shapeSize * 0.66 / width, shapeSize * 0.66 / height);
const tx = size / 2 - (minX + width / 2) * scale, ty = size / 2 - (minY + height / 2) * scale + 6;
writeFileSync(resolve(here, process.env.OUT_ICON ?? 'icon.svg'),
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
  <rect x="${inset}" y="${inset}" width="${shapeSize}" height="${shapeSize}" rx="185" fill="url(#black)" filter="url(#drop)"/>
  <rect x="${inset}" y="${inset}" width="${shapeSize}" height="${shapeSize}" rx="185" fill="url(#sheen)"/>
  <rect x="${inset + 1.5}" y="${inset + 1.5}" width="${shapeSize - 3}" height="${shapeSize - 3}" rx="183.5" fill="none" stroke="#ffffff" stroke-opacity="0.12" stroke-width="3"/>
  <g transform="translate(${tx.toFixed(1)} ${ty.toFixed(1)}) scale(${scale.toFixed(4)})">
    ${mark('#ffffff', (30 / scale).toFixed(2))}
  </g>
</svg>
`);
console.log(`mark ${width} x ${height}; icon scale ${scale.toFixed(3)}`);
