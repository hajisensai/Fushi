import assert from 'node:assert/strict';
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload, vnShellConfig } from './reader_harness_support.js';

const { mode, engine, styles } = readPayload();
if (!resolveChrome()) process.exit(77);

const width = 680;
const height = 540;
const top = 96;
const bottom = 72;
const paragraph = '彼の従兄が大きな弦楽器を抱えて舞台に立ち、監督生が静かな声で話し始めた。';
const content = mode === 'paginated'
  ? Array.from({ length: 100 }, (_, i) => '<p>' + i + ' ' + paragraph.repeat(3) + '</p>').join('')
  : '<p>短い段落です。</p><p>' + paragraph.repeat(200) + '</p><p>最後の段落です。</p>';

async function measure(vertical, mode, top, bottom) {
  const frame = () => new Promise((resolve) => requestAnimationFrame(resolve));
  const settle = async () => { await frame(); await frame(); };
  for (let attempt = 0; attempt < 120 && !window.fushiReader.didInitialize; attempt++) await frame();
  await document.fonts.ready;
  const reader = window.fushiReader;
  await new Promise((resolve) => reader.whenInitialRestoreSettled(resolve));
  await settle();
  const inset = (t, b, r = 0) => reader.setChromeInsets(t, b, 0, r, true);

  if (mode === 'continuous') {
    const root = document.scrollingElement;
    const maxScroll = () => vertical ? root.scrollWidth - root.clientWidth : root.scrollHeight - root.clientHeight;
    const glyph = (char) => {
      const range = reader.collapsedRangeAtCharOffset(char);
      return range && reader.characterGlyphRect(range);
    };
    const coordinate = (char) => {
      const rect = glyph(char);
      return rect && (vertical ? rect.right : rect.top);
    };
    // Start with a fully visible glyph. A partly clipped line would require
    // compensation to move its glyph into the band even when the bars hide.
    const middle = Math.round(maxScroll() / 3);
    let anchor;
    for (let step = 0; step < 80; step++) {
      reader._writeContinuousScroll((vertical ? -1 : 1) * (middle + step));
      const char = reader.getFirstVisibleCharOffset();
      const rect = glyph(char);
      if (rect && rect.right <= root.clientWidth && rect.top >= top &&
          rect.bottom <= root.clientHeight - bottom) {
        anchor = char;
        break;
      }
    }
    if (!(anchor > 0)) throw new Error('expected a fully visible middle-chapter glyph');
    await settle();
    const before = coordinate(anchor);
    inset(0, 0);
    await settle();
    const hidden = coordinate(anchor);
    const original = [];
    for (let i = 0; i < 3; i++) {
      inset(top, bottom);
      await settle();
      original.push(coordinate(anchor));
      inset(0, 0);
      await settle();
    }
    inset(top, bottom);
    inset(0, 0);
    await settle();
    const rapid = coordinate(anchor);
    // Clip the original coordinate with a larger reserve on the scrolling axis.
    const right = 110;
    inset(vertical ? 0 : top + 90, bottom, vertical ? right : 0);
    await settle();
    const edge = coordinate(anchor);
    const limit = vertical ? root.clientWidth - right : top + 90;

    inset(0, 0);
    reader.noteNativeScrollIntent();
    reader._writeContinuousScroll((vertical ? -1 : 1) * 42);
    await settle();
    const afterInput = reader._readContinuousScroll();

    reader._writeContinuousScroll(0);
    await settle();
    inset(top, bottom);
    await settle();
    const start = reader._readContinuousScroll();
    reader._writeContinuousScroll((vertical ? -1 : 1) * maxScroll());
    await settle();
    inset(0, 0);
    await settle();
    return { anchor, before, hidden, original, rapid, edge, limit,
      afterInput, start, end: reader.isAtEnd(), pending: reader._reanchorPending };
  }

  if (mode === 'paginated') {
    const metrics = reader.buildPaginationMetrics();
    const context = reader.getScrollContext();
    const middle = metrics.minScroll + (metrics.maxScroll - metrics.minScroll) / 3;
    reader.setPagePosition(context, Math.round(middle / context.pageSize) * context.pageSize);
    await settle();
    const anchor = reader.getFirstVisibleCharOffset();
    const samples = [];
    for (const [t, b] of [[0, 0], [top, bottom], [0, 0]]) {
      inset(t, b);
      await settle();
      const context = reader.getScrollContext();
      samples.push({
        visible: reader.charOffsetOnCurrentPage(anchor),
        page: reader.getPagePosition(context) / context.pageSize,
      });
    }
    inset(top, bottom);
    inset(0, 0);
    await settle();
    return { anchor, initialPage: Math.round(middle / context.pageSize), samples,
      rapid: reader.charOffsetOnCurrentPage(anchor) };
  }

  reader.renderScreen(0, false);
  const dom = reader.screen.firstElementChild;
  const ink = () => reader.blockInkSpan(dom, vertical).start;
  const before = ink();
  inset(0, 0);
  const hidden = ink();
  inset(top, bottom);
  const restored = ink();
  const sameDom = dom === reader.screen.firstElementChild;
  const revealing = !reader.revealComplete;
  reader.renderScreen(1, true);
  const anchor = reader.getFirstVisibleCharOffset();
  inset(0, 0);
  return { before, hidden, restored, sameDom, revealing, anchor,
    start: reader.getFirstVisibleCharOffset(), end: reader.getLastVisibleCharOffset() };
}

const driver = await launchChromeDriver();
try {
  for (const [writing, css] of Object.entries(styles)) {
    const vertical = writing === 'vertical-rl';
    const config = vnShellConfig({
      viewMode: mode,
      dartPageWidth: width,
      dartPageHeight: height,
      chromeTopInset: top,
      chromeBottomInset: bottom,
      vnRevealSpeed: 2,
    });
    const html = '<!doctype html><html><head><meta charset="utf-8">' +
      '<style id="fushi-reader-style">' + css + '</style>' + engine +
      '<script>document.addEventListener("DOMContentLoaded", () => window.__fushiInstallShell(' +
      JSON.stringify(config) + '));</script></head><body>' + content + '</body></html>';
    await driver.snap('<!doctype html><html></html>', null, width, height);
    const result = await driver.evalOnPage(html,
      '(' + measure.toString() + ')(' + [vertical, mode, top, bottom].map(JSON.stringify).join(',') + ')');
    const detail = writing + ': ' + JSON.stringify(result);
    const near = (a, b) => assert.ok(Number.isFinite(a) && Math.abs(a - b) <= 1, detail);
    if (mode === 'continuous') {
      assert.ok(result.anchor > 0, detail);
      near(result.hidden, result.before);
      near(result.rapid, result.before);
      for (const coordinate of result.original) near(coordinate, result.before);
      assert.ok(vertical ? result.edge <= result.limit + 1 : result.edge >= result.limit - 1, detail);
      near(result.afterInput, vertical ? -42 : 42);
      near(result.start, 0);
      assert.equal(result.end, true, detail);
      assert.equal(result.pending, false, detail);
    } else if (mode === 'paginated') {
      assert.ok(result.anchor > 0 && result.initialPage > 0, detail);
      for (const sample of result.samples) {
        assert.equal(sample.visible, true, detail);
        near(sample.page, Math.round(sample.page));
      }
      assert.equal(result.rapid, true, detail);
    } else {
      near(result.hidden, result.before);
      near(result.restored, result.before);
      assert.ok(result.sameDom && result.revealing, detail);
      assert.ok(result.start <= result.anchor && result.anchor < result.end, detail);
    }
  }
  console.log('PASS both writing modes');
} finally {
  driver.close();
}
