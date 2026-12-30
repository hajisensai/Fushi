// 弹窗脚本共用的排版字体：现场拼一份最小的 TrueType，汉字假名恒为一个 em 宽、西文半个 em 宽，行高恒为 1。
//
// 这些脚本核对的是「放不放得下、缩不缩、命中区多大」，结果取决于字宽。系统字体不能依赖：CI 机器没有
// 中日文字体，汉字退成窄框，长词头一下就放得下了。弹窗字体链的头一个名字（popup.css 的 body 与
// `:lang()` 几条）由 @font-face 顶替，页面样式本身一个字不改。
const EM = 1000;
const ASCENT = 880;
const DESCENT = 120;

function bytes(...fields) {
  const out = [];
  for (const [size, value] of fields) {
    for (let i = size - 1; i >= 0; i--) out.push(Math.floor(value / 2 ** (8 * i)) & 0xff);
  }
  return Buffer.from(out);
}
const u16 = (...values) => bytes(...values.map((v) => [2, v & 0xffff]));
const u32 = (...values) => bytes(...values.map((v) => [4, v]));

/** 一个实心方块字形，四周留 50 单位。 */
function boxGlyph(width) {
  const [l, b, r, t] = [50, 50 - DESCENT, width - 50, ASCENT - 50];
  return Buffer.concat([
    u16(1, l, b, r, t, 3, 0),
    Buffer.from([1, 1, 1, 1]),
    u16(l, 0, r - l, 0, b, t - b, 0, b - t),
  ]);
}

function table(tag, body) {
  const padded = Buffer.concat([body, Buffer.alloc((4 - (body.length % 4)) % 4)]);
  let sum = 0;
  for (let i = 0; i < padded.length; i += 4) sum = (sum + padded.readUInt32BE(i)) >>> 0;
  return { tag, length: body.length, padded, sum };
}

function buildFont() {
  const half = boxGlyph(EM / 2);
  const full = boxGlyph(EM);
  // 0 = .notdef，1 = 半宽，2 = 全宽。
  const glyf = Buffer.concat([half, half, full]);
  // 格式 13：一段码位共用一个字形。私用区（图标字体的地盘）不占。
  const groups = [
    [0x20, 0x2e7f, 1],
    [0x2e80, 0xdfff - 0x800, 2],
    [0xf900, 0xffef, 2],
    [0x20000, 0x3fffd, 2],
  ];
  const cmap = Buffer.concat([
    u16(0, 1, 3, 10),
    u32(12),
    u16(13, 0),
    u32(16 + groups.length * 12, 0, groups.length),
    ...groups.map((g) => u32(...g)),
  ]);
  const family = Buffer.from('Popup Harness', 'latin1');
  const names = [1, 2, 4, 6];
  const name = Buffer.concat([
    u16(0, names.length, 6 + names.length * 12),
    ...names.map((id) => u16(1, 0, 0, id, family.length, 0)),
    family,
  ]);
  const tables = [
    table('OS/2', Buffer.concat([
      u16(4, EM, 400, 5, 0, 650, 600, 0, 75, 650, 600, 0, 350, 50, 300, 0),
      Buffer.alloc(10), u32(0, 0, 0, 0), Buffer.from('NONE'),
      u16(0x40, 0x20, 0xffff, ASCENT, -DESCENT, 0, ASCENT, DESCENT),
      u32(0, 0), u16(500, 700, 0, 0x20, 1),
    ])),
    table('cmap', cmap),
    table('glyf', glyf),
    table('head', Buffer.concat([
      u32(0x10000, 0x10000, 0, 0x5f0f3cf5), u16(0, EM), Buffer.alloc(16),
      u16(0, -DESCENT, EM, ASCENT, 0, 8, 2, 1, 0),
    ])),
    table('hhea', Buffer.concat([
      u32(0x10000), u16(ASCENT, -DESCENT, 0, EM, 0, 0, EM, 1, 0, 0, 0, 0, 0, 0, 0, 3),
    ])),
    table('hmtx', u16(EM / 2, 50, EM / 2, 50, EM, 50)),
    table('loca', u32(0, half.length, half.length * 2, glyf.length)),
    table('maxp', Buffer.concat([u32(0x10000), u16(3, 4, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0)])),
    table('name', name),
    table('post', u32(0x30000, 0, 0, 0, 0, 0, 0, 0)),
  ];
  let offset = 12 + tables.length * 16;
  const directory = [u32(0x10000), u16(tables.length, 128, 3, tables.length * 16 - 128)];
  for (const t of tables) {
    directory.push(Buffer.from(t.tag), u32(t.sum, offset, t.length));
    offset += t.padded.length;
  }
  return Buffer.concat([...directory, ...tables.map((t) => t.padded)]);
}

const FAMILIES = ['Hiragino Sans', 'PingFang SC', 'PingFang TC', 'Apple SD Gothic Neo'];
const SRC = `url(data:font/ttf;base64,${buildFont().toString('base64')})`;

/** 放进页面 `<head>`：字体按文档登记，shadow root 里的弹窗同样用得上。 */
export const HARNESS_FONT_STYLE = `<style>${FAMILIES.map((family) =>
  `@font-face{font-family:"${family}";src:${SRC};font-weight:1 1000}`).join('')}</style>`;

/** 页面脚本里的一个 Promise：字体就位才画弹窗，量到的一律是这份字体；没装上就报错，不悄悄退回系统字体。 */
export const HARNESS_FONT_READY = `Promise.all(${JSON.stringify(FAMILIES)}.map((f) => document.fonts.load('10px "' + f + '"', '語a'))).then(() => {
  const c = document.createElement('canvas').getContext('2d'); c.font = '100px "Hiragino Sans"';
  const w = ['語', 'a'].map((t) => Math.round(c.measureText(t).width));
  if (w[0] !== 100 || w[1] !== 50) { document.body.textContent = ''; throw new Error('harness font not loaded: ' + w); }
})`;
