// fushi-ext 读取端（BUG-5750）：只扫结构、按需建日志索引、按卡懒解码。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';
import 'package:fushi_engine/srs/apkg/srs_fushi_ext.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsIds;
import 'package:test/test.dart';

import 'apkg_test_support.dart';

/// 一条最小的 fushi-ext 日志 JSON（字段与 SrsReviewLog.toJson 同形）。
Map<String, Object?> _log(String id, String card, int at, {String? note}) =>
    <String, Object?>{
      'id': id,
      'p': 'p1',
      'card': card,
      'kind': 'review',
      'rating': 3,
      'hlc': '$at:0:anki',
      'at': at,
      'ts': 'wall',
      'origin': 'anki',
      'rtype': 'review',
      'dur': 1000,
      'alg': 'anki',
      'utcOff': 0,
      'rollover': 4,
      'res': <String, Object?>{
        'queue': 'review',
        'dueDay': 20000,
        'ivl': 3,
        'step': 0,
        'lastReviewedAt': at,
        'reps': 1,
        'lapses': 0,
        'scheduler': 'fushi',
        'ease': 500,
      },
      'fv': 1,
      // 结构扫描必须跳过字符串里的引号、括号与转义。
      'note': ?note,
    };

const String _cardA = '11111111-1111-5111-8111-111111111111';
const String _cardB = '22222222-2222-5222-8222-222222222222';

Map<String, Object?> _ext({List<Object?>? logs}) => <String, Object?>{
  'format': 'fushi-ext',
  'version': 1,
  'profileUid': 'p1',
  'logs':
      logs ??
      <Object?>[
        _log('l1', _cardA, 1000, note: 'he said "hi" [ok] {x} \\ é 日本'),
        _log('l2', _cardB, 2000),
        _log('l3', _cardA, 3000),
        'not a map',
        _log('l4', _cardB, 4000),
      ],
  'revlogIds': <String, Object?>{'l1': 1000, 'l3': 3000, 'zz': 99},
  'notes': <String, Object?>{
    'g1': <String, Object?>{'kind': 'book'},
  },
  'noteCreatedAt': <String, Object?>{'g1': 123, 'bad': 'x'},
  'decks': <Object?>[
    <String, Object?>{
      'name': 'Default',
      'values': <String, Object?>{'k': 1},
    },
    <String, Object?>{'name': 'Plain'},
  ],
  // l4 是前身卡日志：归到 Anki 卡 777（不按它自己的卡 UUID 派生）。
  'logCards': <String, Object?>{'l4': 777},
};

/// 带随意空白的编码（扫描不能假设紧凑输出）。
Uint8List _bytes(Map<String, Object?> j) => Uint8List.fromList(
  utf8.encode(const JsonEncoder.withIndent(' \t').convert(j)),
);

void main() {
  test('不要日志：小部分照常解码，日志索引不建', () {
    final SrsFushiExt e = SrsFushiExt.parse(_bytes(_ext()), withLogs: false)!;
    expect(e.usable, isTrue);
    expect(e.profileUid, 'p1');
    expect(e.logs, isNull);
    expect(e.notes, <String, Object?>{
      'g1': <String, Object?>{'kind': 'book'},
    });
    expect(e.noteCreatedAt, <String, int>{'g1': 123});
    expect(e.decks, <String, Map<String, Object?>>{
      'Default': <String, Object?>{'k': 1},
      'Plain': <String, Object?>{},
    });
  });

  test('要日志：按 Anki 卡分组、组内原顺序，revlogId 与 logCards 标记逐条对上', () async {
    final SrsFushiExt e = SrsFushiExt.parse(_bytes(_ext()), withLogs: true)!;
    final SrsFushiExtLogs logs = e.logs!;
    expect(logs.length, 4, reason: '不是对象的元素跳过（同以前）');
    final int a = SrsIds.ankiNumericId(_cardA);
    final List<SrsFushiExtLog> forA = await logs.forCard(a);
    expect(forA.map((SrsFushiExtLog x) => x.log.id), <String>['l1', 'l3']);
    expect(forA.map((SrsFushiExtLog x) => x.revlogId), <int?>[1000, 3000]);
    expect(forA.every((SrsFushiExtLog x) => !x.inLogCards), isTrue);
    expect(forA.first.log.occurredAt, 1000);
    final List<SrsFushiExtLog> forB = await logs.forCard(
      SrsIds.ankiNumericId(_cardB),
    );
    expect(forB.map((SrsFushiExtLog x) => x.log.id), <String>['l2']);
    expect(forB.single.revlogId, isNull);
    final List<SrsFushiExtLog> moved = await logs.forCard(777);
    expect(moved.single.log.id, 'l4');
    expect(moved.single.inLogCards, isTrue);
    expect(await logs.forCard(1), isEmpty);
    // revlogIds 的全部值（含不对应任何日志的）都参与判重。
    expect(logs.containsRevlogId(99), isTrue);
    expect(logs.containsRevlogId(3000), isTrue);
    expect(logs.containsRevlogId(2000), isFalse);
  });

  test('format / 版本不认识：不可用，什么都不读', () {
    final Map<String, Object?> j = _ext()..['version'] = 99;
    final SrsFushiExt e = SrsFushiExt.parse(_bytes(j), withLogs: true)!;
    expect(e.usable, isFalse);
    expect(e.logs, isNull);
    expect(e.notes, isEmpty);
  });

  test('坏 JSON：结构坏或日志元素坏都判 FormatException', () {
    expect(
      () => SrsFushiExt.parse(
        Uint8List.fromList(utf8.encode('{"format":"fushi-ext","logs":[')),
        withLogs: false,
      ),
      throwsFormatException,
    );
    expect(
      () => SrsFushiExt.parse(
        Uint8List.fromList(
          utf8.encode('{"format":"fushi-ext","version":1,"logs":[{"id":tru}]}'),
        ),
        withLogs: true,
      ),
      throwsFormatException,
    );
    expect(
      () => SrsFushiExt.parse(
        Uint8List.fromList(utf8.encode('{"format":"fushi-ext"} trailing')),
        withLogs: false,
      ),
      throwsFormatException,
    );
  });

  test('skipped fields and logs must still be valid JSON in both modes', () {
    for (final String invalid in <String>[
      'tru',
      'falsee',
      'nul',
      '01',
      '+1',
      '--1',
      '1.',
      '1e-',
      '1 2',
      '[true,]',
      '{"a":1,}',
      '{0:2}',
      '{"a" 2}',
      '[1}',
      '{"a":[]]',
      r'"\v"',
      r'"\u12x4"',
      '"\u001f"',
    ]) {
      for (final bool withLogs in <bool>[false, true]) {
        final Uint8List bytes = utf8.encode(
          '{"format":"fushi-ext","version":1,"extra":[{"k":$invalid}]}',
        );
        expect(
          () => SrsFushiExt.parse(bytes, withLogs: withLogs),
          throwsFormatException,
          reason: invalid,
        );
      }
    }
    expect(
      () => SrsFushiExt.parse(utf8.encode('{} null'), withLogs: false),
      throwsFormatException,
    );
  });

  test('skipped strings reject invalid UTF-8', () {
    for (final List<int> malformed in <List<int>>[
      [0x80],
      [0xC0, 0x80],
      [0xC2],
      [0xE0, 0x80, 0x80],
      [0xED, 0xA0, 0x80],
      [0xF0, 0x80, 0x80, 0x80],
      [0xF4, 0x90, 0x80, 0x80],
      [0xF5, 0x80, 0x80, 0x80],
    ]) {
      final Uint8List bytes = Uint8List.fromList([
        ...utf8.encode('{"logs":["'),
        ...malformed,
        ...utf8.encode('"]}'),
      ]);
      expect(
        () => SrsFushiExt.parse(bytes, withLogs: false),
        throwsFormatException,
        reason: malformed.toString(),
      );
    }
  });

  test('valid BOM, escapes, Unicode and nested values can be skipped', () {
    final Uint8List bytes = utf8.encode(
      '\uFEFF'
      r'{"format":"fushi-ext","version":1,"extra":{"escaped":"\"\\\/\b\f\n\r\t\u001F",'
      '"unicode":"é日本🌱","primitives":[true,false,null,0,-12,0.1,-1E+2,1e-2]}}',
    );
    expect(SrsFushiExt.parse(bytes, withLogs: false)!.usable, isTrue);
    final String brackets = '[' * 20000;
    final String closing = ']' * brackets.length;
    final Uint8List deep = utf8.encode('{"extra":$brackets{}$closing}');
    expect(SrsFushiExt.parse(deep, withLogs: false)!.usable, isFalse);
  });

  test('both package readers ignore a valid non-object extension', () {
    final Directory dir = Directory.systemTemp.createTempSync(
      'fushi_ext_root_',
    );
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final String value in ['null', '42', '"value"', '[{"x":false}]']) {
      final Uint8List bytes = zipOf(<String, List<int>>{
        'collection.anki21': utf8.encode('not inspected here'),
        'fushi-ext': utf8.encode(value),
      });
      final File file = File('${dir.path}/p.apkg')..writeAsBytesSync(bytes);
      expect(SrsAnkiPackage.open(bytes, zstd: (_) => null).fushiExt, isNull);
      final SrsAnkiPackage package = SrsAnkiPackage.openFile(
        file.path,
        zstd: (_) => null,
        zstdFile: (_, _) => false,
        workDir: dir.path,
        extLogs: true,
      );
      expect(package.fushiExt, isNull);
      expect(File('${dir.path}/fushi-ext.json').existsSync(), isFalse);
    }
    for (final String invalid in ['[}', 'null true', '', ' ']) {
      expect(
        () => SrsFushiExt.parse(utf8.encode(invalid), withLogs: false),
        throwsFormatException,
      );
    }
  });

  test('openFile reports corrupt skipped review logs on a default import', () {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_ext_bad_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File pkg = File('${dir.path}/p.apkg')
      ..writeAsBytesSync(
        zipOf(<String, List<int>>{
          'collection.anki21': utf8.encode('not inspected here'),
          'media': utf8.encode('{}'),
          'fushi-ext': utf8.encode(
            '{"format":"fushi-ext","version":1,"logs":[{"id":tru}]}',
          ),
        }),
      );
    expect(
      () => SrsAnkiPackage.openFile(
        pkg.path,
        zstd: (Uint8List _) => null,
        zstdFile: (String _, String _) => false,
        workDir: dir.path,
        extLogs: false,
      ),
      throwsA(
        isA<SrsImportException>().having(
          (SrsImportException e) => e.code,
          'code',
          SrsImportException.corrupt,
        ),
      ),
    );
  });

  test('文件来源：按区间读，与内存来源同结果', () async {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_ext_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final Uint8List b = _bytes(_ext());
    final File f = File('${dir.path}/fushi-ext.json')..writeAsBytesSync(b);
    final SrsFushiExtLogs logs = SrsFushiExt.parse(
      b,
      withLogs: true,
      logSource: SrsFushiExtLogSource.file(f.path),
    )!.logs!;
    addTearDown(logs.close);
    final List<SrsFushiExtLog> forA = await logs.forCard(
      SrsIds.ankiNumericId(_cardA),
    );
    expect(forA.map((SrsFushiExtLog x) => x.log.id), <String>['l1', 'l3']);
  });

  test('openFile：不含学习进度时不建日志索引、解出的 fushi-ext 文件随即删掉', () {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_ext_pkg_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File pkg = File('${dir.path}/p.apkg')
      ..writeAsBytesSync(
        zipOf(<String, List<int>>{
          'collection.anki21': utf8.encode('not inspected here'),
          'media': utf8.encode('{}'),
          'fushi-ext': _bytes(_ext()),
        }),
      );
    for (final bool withLogs in <bool>[false, true]) {
      final Directory work = Directory('${dir.path}/w$withLogs')..createSync();
      final SrsAnkiPackage p = SrsAnkiPackage.openFile(
        pkg.path,
        zstd: (Uint8List _) => null,
        zstdFile: (String _, String _) => false,
        workDir: work.path,
        extLogs: withLogs,
      );
      expect(p.fushiExt!.usable, isTrue);
      expect(p.fushiExt!.logs == null, !withLogs);
      expect(File('${work.path}/fushi-ext.json').existsSync(), withLogs);
      p.fushiExt!.logs?.close();
    }
  });
}
