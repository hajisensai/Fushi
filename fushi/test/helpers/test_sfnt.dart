import 'dart:typed_data';

/// 测试用的**结构合法**的最小 sfnt（TrueType 轮廓）：Chromium OTS 的必需表
/// `cmap head hhea hmtx maxp name OS/2 post` + `glyf`/`loca` 都在、长度与互相引用的计数
/// 自洽、4 字节对齐——过得了 `FontFileHealth` 的判定。
///
/// [weight] 写进 `OS/2.usWeightClass`；[family] / [typographicFamily] 写进 `name` 表的
/// nameID 1 / 16（Windows 英语记录）；[wghtAxis] 非空时加一张只有 `wght` 轴的 `fvar`。
/// [omitTable] 给出时省掉那张表（造「缺必需表」的坏字体）。
Uint8List buildTestSfnt({
  int weight = 400,
  String? family,
  String? typographicFamily,
  (int, int)? wghtAxis,
  String? omitTable,
}) {
  final List<(String, Uint8List)> tables = <(String, Uint8List)>[];

  // cmap：一条 (3,1) 记录指向一张 format 4 的空段表。
  final ByteData cmap = ByteData(4 + 8 + 16)
    ..setUint16(0, 0)
    ..setUint16(2, 1)
    ..setUint16(4, 3)
    ..setUint16(6, 1)
    ..setUint32(8, 12)
    ..setUint16(12, 4) // format
    ..setUint16(14, 16) // length
    ..setUint16(18, 2) // segCountX2
    ..setUint16(26, 0xFFFF); // endCode
  tables.add(('cmap', cmap.buffer.asUint8List()));

  final ByteData head = ByteData(54)
    ..setUint32(0, 0x00010000)
    ..setUint32(12, 0x5F0F3CF5)
    ..setUint16(18, 1000) // unitsPerEm
    ..setInt16(50, 0); // indexToLocFormat: short
  tables.add(('head', head.buffer.asUint8List()));

  final ByteData hhea = ByteData(36)
    ..setUint32(0, 0x00010000)
    ..setInt16(4, 800)
    ..setInt16(6, -200)
    ..setUint16(34, 1); // numberOfHMetrics
  tables.add(('hhea', hhea.buffer.asUint8List()));

  tables.add(('hmtx', (ByteData(4)..setUint16(0, 500)).buffer.asUint8List()));

  final ByteData maxp = ByteData(32)
    ..setUint32(0, 0x00010000)
    ..setUint16(4, 1); // numGlyphs
  tables.add(('maxp', maxp.buffer.asUint8List()));

  final List<(int, String)> records = <(int, String)>[
    if (family != null) (1, family),
    if (typographicFamily != null) (16, typographicFamily),
  ];
  final List<List<int>> strings = <List<int>>[
    for (final (int _, String s) in records)
      <int>[
        for (final int unit in s.codeUnits) ...<int>[unit >> 8, unit & 0xFF],
      ],
  ];
  final int nameHeader = 6 + records.length * 12;
  final ByteData nameHead = ByteData(nameHeader)
    ..setUint16(0, 0)
    ..setUint16(2, records.length)
    ..setUint16(4, nameHeader);
  int stringOffset = 0;
  for (int i = 0; i < records.length; i++) {
    final int rec = 6 + i * 12;
    nameHead
      ..setUint16(rec, 3)
      ..setUint16(rec + 2, 1)
      ..setUint16(rec + 4, 0x409)
      ..setUint16(rec + 6, records[i].$1)
      ..setUint16(rec + 8, strings[i].length)
      ..setUint16(rec + 10, stringOffset);
    stringOffset += strings[i].length;
  }
  tables.add((
    'name',
    (BytesBuilder()
          ..add(nameHead.buffer.asUint8List())
          ..add(<int>[for (final List<int> s in strings) ...s]))
        .toBytes(),
  ));

  final ByteData os2 = ByteData(96)
    ..setUint16(0, 4)
    ..setUint16(4, weight);
  tables.add(('OS/2', os2.buffer.asUint8List()));

  tables.add((
    'post',
    (ByteData(32)..setUint32(0, 0x00030000)).buffer.asUint8List(),
  ));

  // 一个空字形：loca(short) = [0, 2]，glyf 4 字节占位（OTS 不收零长度表）。
  tables.add(('glyf', Uint8List(4)));
  tables.add((
    'loca',
    (ByteData(4)
          ..setUint16(0, 0)
          ..setUint16(2, 2))
        .buffer
        .asUint8List(),
  ));

  if (wghtAxis != null) {
    final ByteData fvar = ByteData(36)
      ..setUint16(4, 16)
      ..setUint16(8, 1)
      ..setUint16(10, 20)
      ..setUint32(16, 0x77676874)
      ..setInt32(20, wghtAxis.$1 << 16)
      ..setInt32(24, 400 << 16)
      ..setInt32(28, wghtAxis.$2 << 16);
    tables.add(('fvar', fvar.buffer.asUint8List()));
  }

  if (omitTable != null) {
    tables.removeWhere(((String, Uint8List) t) => t.$1 == omitTable);
  }
  return _assemble(tables);
}

/// 把一个 sfnt 包成只含一个子字体的 TTC（子字体表偏移整体后移 TTC 头的长度）。
Uint8List wrapTestSfntInTtc(Uint8List face) {
  const int headerSize = 16;
  final ByteData header = ByteData(headerSize)
    ..setUint32(0, 0x74746366)
    ..setUint16(4, 1)
    ..setUint32(8, 1)
    ..setUint32(12, headerSize);
  final Uint8List shifted = Uint8List.fromList(face);
  final ByteData view = ByteData.sublistView(shifted);
  final int numTables = view.getUint16(4);
  for (int i = 0; i < numTables; i++) {
    final int at = 12 + i * 16 + 8;
    view.setUint32(at, view.getUint32(at) + headerSize);
  }
  return (BytesBuilder()
        ..add(header.buffer.asUint8List())
        ..add(shifted))
      .toBytes();
}

/// 魔数对、结构坏：TrueType 签名后面跟着垃圾（只看前 4 字节的旧判据会放行它）。
Uint8List corruptTestFontBytes() => Uint8List.fromList(<int>[
  0x00,
  0x01,
  0x00,
  0x00,
  ...List<int>.filled(60, 7),
]);

Uint8List _assemble(List<(String, Uint8List)> tables) {
  final int dirSize = 12 + tables.length * 16;
  final ByteData dir = ByteData(dirSize)
    ..setUint32(0, 0x00010000)
    ..setUint16(4, tables.length);
  final BytesBuilder body = BytesBuilder();
  int offset = dirSize;
  for (int i = 0; i < tables.length; i++) {
    final (String tag, Uint8List data) = tables[i];
    final int rec = 12 + i * 16;
    dir
      ..setUint32(rec, _tag(tag))
      ..setUint32(rec + 8, offset)
      ..setUint32(rec + 12, data.length);
    final int padded = (data.length + 3) & ~3;
    body
      ..add(data)
      ..add(Uint8List(padded - data.length));
    offset += padded;
  }
  return (BytesBuilder()
        ..add(dir.buffer.asUint8List())
        ..add(body.toBytes()))
      .toBytes();
}

int _tag(String s) =>
    (s.codeUnitAt(0) << 24) |
    (s.codeUnitAt(1) << 16) |
    (s.codeUnitAt(2) << 8) |
    s.codeUnitAt(3);
