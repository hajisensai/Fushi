// BUG-3606: vertical punctuation keeps one orientation whatever the body font is.
// Each page is the production reader CSS (from the Dart test) with a body font that has no
// OpenType `vert` (test/reader/fixtures/no_vert_cjk.woff2, a Noto Serif JP subset with the
// layout tables stripped, SIL OFL 1.1) and the bundled punctuation subset inlined as data URIs.
// Three fixed probes draw 「: #t inherits the body font chain, #ref names the punctuation subset
// then the no-vert font, #bad names only the no-vert font. Vertical pages must paint #t exactly
// like #ref and unlike #bad (Blink draws the horizontal 「 when the font lacks `vert`);
// horizontal pages must paint #t exactly like #bad (nothing injected, the body font is used).
// #t2 / #ref2 / #bad2 do the same for the long-vowel mark ー (UAX #50 Tr like 「: Blink also
// paints it as a horizontal bar when the font lacks `vert`, feedback mTof77pMTe).
// Quote pages (ReaderVerticalQuoteFont) probe “ and ” instead: #t is the curly quote in the body
// chain, #ref the corner bracket itself from the punctuation subset, #bad the curly quote without
// the quote font. `vertical: false` there means "must stay as it was" (switch off, Japanese).
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { decodePng, pngPixel } from '../../../tool/reader_pitch_headless/png.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
// The only argument is the temp payload file the Dart test just wrote.

const RECTS = String.raw`(async () => {
  await document.fonts.ready;
  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const out = {};
  for (const el of document.querySelectorAll('.probe')) {
    const id = el.id;
    const b = document.getElementById(id).getBoundingClientRect();
    out[id] = { x: Math.round(b.left), y: Math.round(b.top), width: Math.round(b.width), height: Math.round(b.height) };
  }
  out.loaded = Array.from(document.fonts).filter((f) => f.status === 'loaded').map((f) => f.family);
  return out;
})()`;

// Bounding box of the dark pixels. A glyph the engine turns by 90° lands on another subpixel
// than the upright one, so the rotated page compares ink boxes instead of bytes.
function inkBox(base64) {
  const image = decodePng(Buffer.from(base64, 'base64'));
  const box = [Infinity, Infinity, -Infinity, -Infinity];
  for (let y = 0; y < image.height; y++) {
    for (let x = 0; x < image.width; x++) {
      if (pngPixel(image, x, y)[0] >= 128) continue;
      box[0] = Math.min(box[0], x); box[1] = Math.min(box[1], y);
      box[2] = Math.max(box[2], x); box[3] = Math.max(box[3], y);
    }
  }
  return box;
}
const sameInkBox = (a, b) => {
  const boxB = inkBox(b);
  return inkBox(a).every((v, i) => Number.isFinite(v) && Math.abs(v - boxB[i]) <= 1);
};

const driver = await launchChromeDriver();
const failures = [];
try {
  for (const page of payload.pages) {
    const rects = await driver.evalOnPage(page.html, RECTS);
    const shot = {};
    for (const [suffix, ch] of page.probes) {
      for (const id of ['t', 'ref', 'bad']) shot[id + suffix] = await driver.capture(rects[id + suffix]);
      const t = shot['t' + suffix], ref = shot['ref' + suffix], bad = shot['bad' + suffix];
      if (page.vertical) {
        // Both fonts share Noto Serif JP outlines, so only the vertical form tells them apart.
        if (ref === bad && !page.systemFallback) {
          failures.push(page.name + ': the punctuation subset and the no-vert fixture paint the same ' + ch + ' (subset lacks its vertical form, or the fixture is broken; loaded: ' + rects.loaded.join(', ') + ')');
          continue;
        }
        if (page.rotated ? !sameInkBox(t, ref) : t !== ref) failures.push(page.name + ': body text does not use the vertical ' + ch + ' of the punctuation subset');
      } else if (t !== bad) {
        failures.push(page.name + ': horizontal ' + ch + ' changed (punctuation subset leaked into horizontal)');
      }
    }
  }
} finally {
  driver.close();
}
if (failures.length) {
  console.log(failures.join('\n'));
  process.exit(1);
}
console.log('PASS ' + payload.pages.length + ' punctuation pages');
