// 排版装置用的定宽测试字体：ASCII 一律 0.5em 宽，其余字符一律 1em 宽，行高恰为 1em。
// 真 Chrome 装置里「放不放得下、换不换行」由字宽决定；用系统字体时每台机器的回退字体不同，
// 同一条断言会在这台绿、那台红。装上它以后所有宽度都能直接算出来。

const UNITS = 1000;

function table(size, write) {
  const buffer = Buffer.alloc(size);
  let at = 0;
  write({
    u8: (v) => { buffer.writeUInt8(v, at); at += 1; },
    u16: (v) => { buffer.writeUInt16BE(v & 0xffff, at); at += 2; },
    u32: (v) => { buffer.writeUInt32BE(v >>> 0, at); at += 4; },
    skip: (n) => { at += n; },
  });
  return buffer;
}

// 一个矩形轮廓的字形：四个角、全在线上，坐标都用 16 位增量。
function boxGlyph(width) {
  const right = width - 50;
  const top = 700;
  return table(36, (w) => {
    w.u16(1); w.u16(50); w.u16(0); w.u16(right); w.u16(top);
    w.u16(3); w.u16(0);
    for (let i = 0; i < 4; i++) w.u8(1);
    for (const dx of [50, 0, right - 50, 0]) w.u16(dx);
    for (const dy of [0, top, 0, -top]) w.u16(dy);
  });
}

// cmap 格式 4：每个字符自成一段，用 idDelta 指到字形 1（全角）或 2（半角）。
function cmapFor(chars) {
  const codes = [...new Set(chars)].map((c) => c.codePointAt(0))
    .filter((c) => c >= 0x20 && c < 0xffff).sort((a, b) => a - b);
  const count = codes.length + 1;
  const power = Math.floor(Math.log2(count));
  const length = 16 + count * 8;
  return table(12 + length, (w) => {
    w.u16(0); w.u16(1); w.u16(3); w.u16(1); w.u32(12);
    w.u16(4); w.u16(length); w.u16(0); w.u16(count * 2);
    w.u16(2 ** (power + 1)); w.u16(power); w.u16(count * 2 - 2 ** (power + 1));
    for (const c of codes) w.u16(c);
    w.u16(0xffff); w.u16(0);
    for (const c of codes) w.u16(c);
    w.u16(0xffff);
    for (const c of codes) w.u16((c < 0x80 ? 2 : 1) - c);
    w.u16(1);
    for (let i = 0; i < count; i++) w.u16(0);
  });
}

/** 覆盖 [text] 里全部字符的 TrueType 字体。 */
export function fixedWidthFont(text) {
  const wide = boxGlyph(UNITS);
  const half = boxGlyph(UNITS / 2);
  const name = Buffer.from('FushiFixed', 'utf16le').swap16();
  const tables = {
    'OS/2': table(96, (w) => {
      w.u16(4); w.u16(UNITS); w.u16(400); w.u16(5); w.u16(0);
      w.skip(68 - 10);
      w.u16(800); w.u16(-200); w.u16(0); w.u16(800); w.u16(200);
      w.skip(8); w.u16(500); w.u16(700); w.u16(0); w.u16(32); w.u16(1);
    }),
    cmap: cmapFor(text),
    glyf: Buffer.concat([wide, half]),
    head: table(54, (w) => {
      w.u32(0x00010000); w.u32(0x00010000); w.u32(0); w.u32(0x5f0f3cf5);
      w.u16(0x000b); w.u16(UNITS); w.skip(16);
      w.u16(50); w.u16(0); w.u16(UNITS - 50); w.u16(700);
      w.u16(0); w.u16(8); w.u16(2); w.u16(1); w.u16(0);
    }),
    hhea: table(36, (w) => {
      w.u32(0x00010000); w.u16(800); w.u16(-200); w.u16(0); w.u16(UNITS);
      w.u16(50); w.u16(50); w.u16(UNITS - 50); w.u16(1); w.skip(14); w.u16(3);
    }),
    hmtx: table(12, (w) => {
      for (const width of [UNITS, UNITS, UNITS / 2]) { w.u16(width); w.u16(50); }
    }),
    // 字形 0 是空的；1 = 全角、2 = 半角。
    loca: table(16, (w) => { for (const at of [0, 0, wide.length, wide.length * 2]) w.u32(at); }),
    maxp: table(32, (w) => {
      w.u32(0x00010000); w.u16(3); w.u16(4); w.u16(1); w.u16(0); w.u16(0); w.u16(2);
    }),
    name: Buffer.concat([
      table(6 + 5 * 12, (w) => {
        w.u16(0); w.u16(5); w.u16(6 + 5 * 12);
        for (const id of [1, 2, 3, 4, 6]) {
          w.u16(3); w.u16(1); w.u16(0x409); w.u16(id); w.u16(name.length); w.u16(0);
        }
      }),
      name,
    ]),
    post: table(32, (w) => { w.u32(0x00030000); }),
  };
  const checksum = (data) => {
    let sum = 0;
    for (let i = 0; i < data.length; i += 4) sum = (sum + data.readUInt32BE(i)) >>> 0;
    return sum;
  };
  const tags = Object.keys(tables);
  const directory = Buffer.alloc(12 + tags.length * 16);
  const power = Math.floor(Math.log2(tags.length));
  directory.writeUInt32BE(0x00010000, 0);
  directory.writeUInt16BE(tags.length, 4);
  directory.writeUInt16BE(2 ** power * 16, 6);
  directory.writeUInt16BE(power, 8);
  directory.writeUInt16BE((tags.length - 2 ** power) * 16, 10);
  const parts = [directory];
  let offset = directory.length;
  tags.forEach((tag, i) => {
    const data = tables[tag];
    const padded = Buffer.concat([data, Buffer.alloc((4 - (data.length % 4)) % 4)]);
    const at = 12 + i * 16;
    directory.write(tag, at, 'latin1');
    directory.writeUInt32BE(checksum(padded), at + 4);
    directory.writeUInt32BE(offset, at + 8);
    directory.writeUInt32BE(data.length, at + 12);
    parts.push(padded);
    offset += padded.length;
  });
  const font = Buffer.concat(parts);
  // head.checkSumAdjustment
  const headAt = directory.readUInt32BE(12 + tags.indexOf('head') * 16 + 8);
  font.writeUInt32BE((0xb1b0afba - checksum(font)) >>> 0, headAt + 8);
  return font;
}
