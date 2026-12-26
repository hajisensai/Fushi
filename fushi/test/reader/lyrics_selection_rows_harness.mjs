// 在真 Chrome 上装载生产歌词文档，拖出原生选区，跑生产的 nativeSelectionSentenceRange，
// 把每个场景的 payload 原样打回 Dart 侧断言。
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const { html, positions } = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const driver = await launchChromeDriver();
try {
  const result = await driver.evalOnPage(html, `(async () => {
    const texts = () => Array.from(document.querySelectorAll('.cue .tx, .ly-gap-tx'))
      .map((el) => el.firstChild);
    function select(a, aOffset, b, bOffset) {
      const range = document.createRange();
      range.setStart(a, aOffset);
      range.setEnd(b, bOffset);
      const sel = window.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
      return window.fushiSelection.nativeSelectionSentenceRange();
    }
    const t = texts();
    const out = {};
    if (${!!positions}) {
      const tx = document.querySelectorAll('.cue .tx');
      const base = tx[0].querySelector('ruby').firstChild;
      const tail = tx[0].lastChild;
      const gap = document.querySelector('.ly-gap-tx').firstChild;
      const last = tx[1].firstChild;
      out.repeated = select(tail, 1, tail, 3);
      out.fromRuby = select(base, 0, tail, 3);
      out.multi = select(tail, 1, last, 2);
      out.inGap = select(gap, 1, gap, 3);
      out.toGap = select(tail, 1, gap, 2);
      out.fromGap = select(gap, 1, last, 2);
      const engine = window.fushiSelection;
      engine.selection = {
        startNode: tail, startOffset: 1, text: tail.data.slice(1, 3),
        ranges: [{node: tail, start: 1, end: 3}],
      };
      out.touch = engine.buildSelectionPayload(0, 0);
      return out;
    }
    out.twoLines = select(t[1], 0, t[2], t[2].length);
    out.partial = select(t[1], 4, t[2], 3);
    out.edgeOnly = select(t[1], 0, t[2], 0);
    const gap = document.createElement('div');
    gap.className = 'ly-gap';
    gap.setAttribute('data-after', '2');
    gap.innerHTML = '<span class="ly-gap-tx">読まれない文。</span>';
    document.querySelectorAll('.cue')[2].after(gap);
    const g = gap.firstChild.firstChild;
    out.trailingGap = select(t[2], 0, g, g.length);
    out.gapOnly = select(g, 0, g, g.length);
    out.hasReader = !!window.fushiReader;
    return out;
  })()`);
  console.log('RESULT ' + JSON.stringify(result));
} finally {
  driver.close();
}
