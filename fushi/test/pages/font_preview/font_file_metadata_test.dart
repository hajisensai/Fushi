import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_file_metadata.dart';
import 'package:fushi/src/reader/font_variation_axes.dart';

/// 拼一个最小 sfnt：表目录 + OS/2（v1，带 code page）+ post + 可选 fvar。
Uint8List _buildSfnt({
  required int weight,
  required int codePages,
  bool fixedPitch = false,
  int panoseSerif = 0,
  (int, int)? wghtAxis,
}) {
  final List<(int, Uint8List)> tables = <(int, Uint8List)>[];
  final ByteData os2 = ByteData(86);
  os2.setUint16(0, 1); // version
  os2.setUint16(4, weight);
  os2.setUint8(32, panoseSerif == 0 ? 0 : 2); // bFamilyType = Latin text
  os2.setUint8(33, panoseSerif);
  os2.setUint32(78, codePages);
  tables.add((0x4F532F32, os2.buffer.asUint8List()));
  final ByteData post = ByteData(32);
  post.setUint32(12, fixedPitch ? 1 : 0);
  tables.add((0x706F7374, post.buffer.asUint8List()));
  if (wghtAxis != null) {
    final ByteData fvar = ByteData(16 + 20);
    fvar.setUint16(4, 16); // axesArrayOffset
    fvar.setUint16(8, 1); // axisCount
    fvar.setUint16(10, 20); // axisSize
    fvar.setUint32(16, 0x77676874); // 'wght'
    fvar.setInt32(20, wghtAxis.$1 << 16);
    fvar.setInt32(24, 400 << 16);
    fvar.setInt32(28, wghtAxis.$2 << 16);
    tables.add((0x66766172, fvar.buffer.asUint8List()));
  }
  final int dirSize = 12 + tables.length * 16;
  final BytesBuilder out = BytesBuilder();
  final ByteData head = ByteData(dirSize);
  head.setUint32(0, 0x00010000);
  head.setUint16(4, tables.length);
  int offset = dirSize;
  for (int i = 0; i < tables.length; i++) {
    final (int tag, Uint8List data) = tables[i];
    head.setUint32(12 + i * 16, tag);
    head.setUint32(12 + i * 16 + 8, offset);
    head.setUint32(12 + i * 16 + 12, data.length);
    offset += data.length;
  }
  out.add(head.buffer.asUint8List());
  for (final (int _, Uint8List data) in tables) {
    out.add(data);
  }
  return out.toBytes();
}

/// 拼一个可变字体：OS/2 + fvar（任意多根轴）+ name（各轴的 Windows 英语名字）。
/// 每根轴：(tag, min, default, max, hidden, 名字或 null)。
Uint8List _buildVariableSfnt(
  List<(String, double, double, double, bool, String?)> axes,
) {
  int fixed(double v) => (v * 65536).round();
  final ByteData fvar = ByteData(16 + axes.length * 20);
  fvar.setUint16(4, 16);
  fvar.setUint16(8, axes.length);
  fvar.setUint16(10, 20);
  final List<(int, String)> names = <(int, String)>[];
  for (int i = 0; i < axes.length; i++) {
    final (
      String tag,
      double min,
      double def,
      double max,
      bool hidden,
      String? name,
    ) = axes[i];
    final int base = 16 + i * 20;
    for (int b = 0; b < 4; b++) {
      fvar.setUint8(base + b, tag.codeUnitAt(b));
    }
    fvar.setInt32(base + 4, fixed(min));
    fvar.setInt32(base + 8, fixed(def));
    fvar.setInt32(base + 12, fixed(max));
    fvar.setUint16(base + 16, hidden ? 1 : 0);
    fvar.setUint16(base + 18, 256 + i);
    if (name != null) names.add((256 + i, name));
  }
  final BytesBuilder strings = BytesBuilder();
  final ByteData nameHead = ByteData(6 + names.length * 12);
  nameHead.setUint16(2, names.length);
  nameHead.setUint16(4, 6 + names.length * 12);
  for (int i = 0; i < names.length; i++) {
    final (int nameId, String text) = names[i];
    final List<int> utf16 = <int>[
      for (final int unit in text.codeUnits) ...<int>[unit >> 8, unit & 0xFF],
    ];
    final int rec = 6 + i * 12;
    nameHead.setUint16(rec, 3); // Windows
    nameHead.setUint16(rec + 2, 1);
    nameHead.setUint16(rec + 4, 0x409);
    nameHead.setUint16(rec + 6, nameId);
    nameHead.setUint16(rec + 8, utf16.length);
    nameHead.setUint16(rec + 10, strings.length);
    strings.add(utf16);
  }
  final ByteData os2 = ByteData(86)
    ..setUint16(0, 1)
    ..setUint16(4, 400);
  final List<(int, Uint8List)> tables = <(int, Uint8List)>[
    (0x4F532F32, os2.buffer.asUint8List()),
    (0x66766172, fvar.buffer.asUint8List()),
    (
      0x6E616D65,
      Uint8List.fromList(<int>[
        ...nameHead.buffer.asUint8List(),
        ...strings.toBytes(),
      ]),
    ),
  ];
  final int dirSize = 12 + tables.length * 16;
  final ByteData head = ByteData(dirSize);
  head.setUint32(0, 0x00010000);
  head.setUint16(4, tables.length);
  int offset = dirSize;
  final BytesBuilder out = BytesBuilder();
  for (int i = 0; i < tables.length; i++) {
    final (int tag, Uint8List data) = tables[i];
    head.setUint32(12 + i * 16, tag);
    head.setUint32(12 + i * 16 + 8, offset);
    head.setUint32(12 + i * 16 + 12, data.length);
    offset += data.length;
  }
  out.add(head.buffer.asUint8List());
  for (final (int _, Uint8List data) in tables) {
    out.add(data);
  }
  return out.toBytes();
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('font_meta_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<FontFileMetadata?> read(String name, Uint8List bytes) async {
    final File file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    return readFontFileMetadata(file.path);
  }

  test('可变字体：fvar 的每根轴都读出范围 / 默认值 / 名字 / 隐藏标志', () async {
    final FontFileMetadata? meta = await read(
      'roboto_serif.ttf',
      _buildVariableSfnt(<(String, double, double, double, bool, String?)>[
        ('wght', 100, 400, 900, false, 'Weight'),
        ('opsz', 8, 14, 144, false, 'Optical Size'),
        ('wdth', 50, 100, 150, false, 'Width'),
        ('GRAD', -50, 0, 100, false, 'Grade'),
        ('slnt', -10, 0, 0, false, null),
        ('XTRA', 323, 468, 603, true, 'Parametric Counter Width'),
        ('BNCE', 0, 0.5, 1, false, 'Bounce'),
      ]),
    );
    expect(meta, isNotNull);
    expect(meta!.variableWeightRange, (100, 900));
    expect(meta.axes.map((FontVariationAxis a) => a.tag), <String>[
      'wght',
      'opsz',
      'wdth',
      'GRAD',
      'slnt',
      'XTRA',
      'BNCE',
    ]);
    final FontVariationAxis opsz = meta.axes[1];
    expect(opsz.min, 8);
    expect(opsz.defaultValue, 14);
    expect(opsz.max, 144);
    expect(opsz.name, 'Optical Size');
    expect(meta.axes[4].name, isNull);
    expect(meta.axes[5].hidden, isTrue);
    expect(meta.axes[6].defaultValue, 0.5);
    // 可调轴：不含字重轴（由字重设置驱动）与字体标成隐藏的轴。
    expect(meta.adjustableAxes.map((FontVariationAxis a) => a.tag), <String>[
      'opsz',
      'wdth',
      'GRAD',
      'slnt',
      'BNCE',
    ]);
  });

  test('只有字重轴的可变字体 / 静态字体：没有可调轴', () async {
    final FontFileMetadata? variable = await read(
      'wght_only.ttf',
      _buildSfnt(weight: 400, codePages: 0, wghtAxis: (200, 800)),
    );
    expect(variable!.axes.single.tag, 'wght');
    expect(variable.adjustableAxes, isEmpty);
    final FontFileMetadata? fixed = await read(
      'static.ttf',
      _buildSfnt(weight: 400, codePages: 0),
    );
    expect(fixed!.axes, isEmpty);
    expect(fixed.adjustableAxes, isEmpty);
  });

  test('坏轴记录（标签非法 / 范围颠倒）被丢弃，不拖垮其余轴', () async {
    final FontFileMetadata? meta = await read(
      'broken.ttf',
      _buildVariableSfnt(<(String, double, double, double, bool, String?)>[
        ('a"\\b', 0, 0, 1, false, null),
        ('wdth', 150, 100, 50, false, null),
        ('opsz', 8, 200, 144, false, null),
      ]),
    );
    expect(meta!.axes.map((FontVariationAxis a) => a.tag), <String>['opsz']);
    // 默认值越界时夹进轴范围。
    expect(meta.axes.single.defaultValue, 144);
  });

  test('静态 TTF：字重、JIS code page、PANOSE 衬线', () async {
    final FontFileMetadata? meta = await read(
      'mincho.ttf',
      _buildSfnt(weight: 700, codePages: 1 << 17, panoseSerif: 3),
    );
    expect(meta, isNotNull);
    expect(meta!.format, 'TTF');
    expect(meta.weights, <int>[700]);
    expect(meta.weightCount, 1);
    expect(meta.japanese, isTrue);
    expect(meta.simplifiedChinese, isFalse);
    expect(meta.styleClass, FontStyleClass.serif);
    expect(meta.sizeBytes, greaterThan(0));
  });

  test('可变字体：wght 轴范围换成标准字重档', () async {
    final FontFileMetadata? meta = await read(
      'var.ttf',
      _buildSfnt(weight: 400, codePages: 1 << 18, wghtAxis: (100, 900)),
    );
    expect(meta!.variableWeightRange, (100, 900));
    expect(meta.weightCount, 9);
    expect(meta.displayWeights.first, 100);
    expect(meta.simplifiedChinese, isTrue);
  });

  test('post.isFixedPitch → 等宽', () async {
    final FontFileMetadata? meta = await read(
      'mono.otf',
      _buildSfnt(weight: 400, codePages: 0, fixedPitch: true),
    );
    expect(meta!.format, 'OTF');
    expect(meta.styleClass, FontStyleClass.monospace);
  });

  test('读不出表时按名字推断语言与风格', () {
    final FontLibraryTraits ja = fontLibraryTraitsFor(name: 'Yu Mincho');
    expect(ja.japanese, isTrue);
    expect(ja.styleClass, FontStyleClass.serif);

    final FontLibraryTraits zh = fontLibraryTraitsFor(name: 'Noto Sans SC');
    expect(zh.chinese, isTrue);
    expect(zh.styleClass, FontStyleClass.sansSerif);

    final FontLibraryTraits mono = fontLibraryTraitsFor(name: 'JetBrains Mono');
    expect(mono.styleClass, FontStyleClass.monospace);

    // 系统清单给出的日文判定优先于名字。
    expect(
      fontLibraryTraitsFor(
        name: 'Arial',
        systemSupportsJapanese: true,
      ).japanese,
      isTrue,
    );
  });

  test('筛选：来源与特征', () {
    const FontLibraryTraits traits = FontLibraryTraits(
      japanese: true,
      chinese: false,
      styleClass: FontStyleClass.serif,
    );
    bool match(FontLibraryFilter f, {bool isFile = true}) =>
        fontLibraryFilterMatches(f, isFile: isFile, traits: traits);
    expect(match(FontLibraryFilter.all), isTrue);
    expect(match(FontLibraryFilter.imported), isTrue);
    expect(match(FontLibraryFilter.system), isFalse);
    expect(match(FontLibraryFilter.system, isFile: false), isTrue);
    expect(match(FontLibraryFilter.japanese), isTrue);
    expect(match(FontLibraryFilter.chinese), isFalse);
    expect(match(FontLibraryFilter.serif), isTrue);
    expect(match(FontLibraryFilter.sansSerif), isFalse);
  });
}
