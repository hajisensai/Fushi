import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_sfnt.dart';

/// BUG-6284：「这个字体文件能不能用」只有 [FontFileHealth] 一个判据，按 Chromium OTS
/// 的拒绝条件写；BUG-6285：引擎 / CSS 家族名按文件身份派生（[fontEntryFamilyName]）。
void main() {
  late Directory dir;

  setUp(() {
    FontFileHealth.resetForTesting();
    dir = Directory.systemTemp.createTempSync('font_health_');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  String write(String name, List<int> bytes) {
    final File f = File(p.join(dir.path, name))..writeAsBytesSync(bytes);
    return f.path;
  }

  /// 把 [font] 里 [tag] 表的目录项改掉（造越界 / 截断）。
  Uint8List patchTable(Uint8List font, String tag, {int? offset, int? length}) {
    final Uint8List out = Uint8List.fromList(font);
    final ByteData view = ByteData.sublistView(out);
    final int numTables = view.getUint16(4);
    final int code =
        (tag.codeUnitAt(0) << 24) |
        (tag.codeUnitAt(1) << 16) |
        (tag.codeUnitAt(2) << 8) |
        tag.codeUnitAt(3);
    for (int i = 0; i < numTables; i++) {
      final int rec = 12 + i * 16;
      if (view.getUint32(rec) != code) continue;
      if (offset != null) view.setUint32(rec + 8, offset);
      if (length != null) view.setUint32(rec + 12, length);
      return out;
    }
    throw StateError('no $tag table');
  }

  group('判定', () {
    test('结构合法的 sfnt / TTC → ok，已完整校验', () {
      final FontFileHealth ttf = FontFileHealth.of(
        write('a.ttf', buildTestSfnt(family: 'A')),
      );
      expect(ttf.isOk, isTrue, reason: '$ttf');
      expect(ttf.verified, isTrue);
      expect(ttf.container, FontContainer.sfnt);
      expect(ttf.faceFamily, 'A');

      final FontFileHealth ttc = FontFileHealth.of(
        write('c.ttc', wrapTestSfntInTtc(buildTestSfnt())),
      );
      expect(ttc.isOk, isTrue, reason: '$ttc');
      expect(ttc.container, FontContainer.collection);
    });

    test('魔数对、结构坏 → undecodable（旧的 4 字节判据会放行）', () {
      final FontFileHealth h = FontFileHealth.of(
        write('bad.ttf', corruptTestFontBytes()),
      );
      expect(h.problem, FontFileProblem.undecodable);
    });

    test('缺 OTS 必需表 / 没有字形数据 → undecodable', () {
      for (final String tag in <String>[
        'cmap',
        'head',
        'hhea',
        'hmtx',
        'maxp',
        'name',
        'OS/2',
        'post',
      ]) {
        final FontFileHealth h = FontFileHealth.of(
          write(
            'no_${tag.replaceAll('/', '')}.ttf',
            buildTestSfnt(omitTable: tag),
          ),
        );
        expect(h.problem, FontFileProblem.undecodable, reason: tag);
        expect(h.reason, contains('missing required table'), reason: tag);
      }
      final FontFileHealth noGlyf = FontFileHealth.of(
        write('no_glyf.ttf', buildTestSfnt(omitTable: 'glyf')),
      );
      expect(noGlyf.reason, 'no glyph data table');
    });

    test('表越界 / 截断 / 零长度 / 小表太短 → undecodable', () {
      final Uint8List good = buildTestSfnt();
      expect(
        FontFileHealth.of(
          write('trunc.ttf', good.sublist(0, good.length - 8)),
        ).problem,
        FontFileProblem.undecodable,
      );
      expect(
        FontFileHealth.of(
          write('zero.ttf', patchTable(good, 'post', length: 0)),
        ).reason,
        contains('zero-length'),
      );
      expect(
        FontFileHealth.of(
          write('over.ttf', patchTable(good, 'glyf', length: 1 << 20)),
        ).reason,
        contains('overruns'),
      );
      expect(
        FontFileHealth.of(
          write('misaligned.ttf', patchTable(good, 'glyf', offset: 13)),
        ).problem,
        FontFileProblem.undecodable,
      );
      expect(
        FontFileHealth.of(
          write('short_head.ttf', patchTable(good, 'head', length: 20)),
        ).reason,
        'invalid head table',
      );
    });

    test('TTC 任一子字体坏 → undecodable，原因带子字体序号', () {
      final Uint8List ttc = wrapTestSfntInTtc(buildTestSfnt(omitTable: 'cmap'));
      final FontFileHealth h = FontFileHealth.of(write('bad.ttc', ttc));
      expect(h.problem, FontFileProblem.undecodable);
      expect(h.reason, startsWith('TTC face 0:'));
    });

    // 判据只取 OTS 也会拒的条件（OTS 宽松处跟 OTS，界面字体同样走这份判定）。
    group('与 Chromium OTS 对齐', () {
      int dirIndex(Uint8List font, String tag) {
        final ByteData view = ByteData.sublistView(font);
        for (int i = 0; i < view.getUint16(4); i++) {
          if (String.fromCharCodes(font.sublist(12 + i * 16, 16 + i * 16)) ==
              tag) {
            return i;
          }
        }
        throw StateError('no $tag');
      }

      int tableOffset(Uint8List font, String tag) => ByteData.sublistView(
        font,
      ).getUint32(12 + dirIndex(font, tag) * 16 + 8);

      test('maxp 版本号不是 1.0 但读得满 32 字节 → ok；0.5 版配 glyf → 拒', () {
        final Uint8List odd = buildTestSfnt();
        ByteData.sublistView(
          odd,
        ).setUint32(tableOffset(odd, 'maxp'), 0x00010001);
        expect(FontFileHealth.of(write('odd_maxp.ttf', odd)).isOk, isTrue);

        final Uint8List half = buildTestSfnt();
        ByteData.sublistView(
          half,
        ).setUint32(tableOffset(half, 'maxp'), 0x00005000);
        expect(
          FontFileHealth.of(write('half_maxp.ttf', half)).reason,
          'maxp version does not match glyf outlines',
        );
      });

      test('OS/2 只有 68 字节（旧 0 版）→ 拒（OTS 要读到 usWinDescent）', () {
        expect(
          FontFileHealth.of(
            write(
              'os2_68.ttf',
              patchTable(buildTestSfnt(), 'OS/2', length: 68),
            ),
          ).reason,
          'OS/2 table too short',
        );
        expect(
          FontFileHealth.of(
            write(
              'os2_78.ttf',
              patchTable(buildTestSfnt(), 'OS/2', length: 78),
            ),
          ).isOk,
          isTrue,
        );
      });

      test('重复 tag 指向不同区间 → ok（OTS 只警告）；区间重叠 → 拒', () {
        final Uint8List font = buildTestSfnt(wghtAxis: (100, 900));
        final ByteData view = ByteData.sublistView(font);
        final int fvar = 12 + dirIndex(font, 'fvar') * 16;
        // fvar 目录项改名成第二个 'post'（另一段区间、36 字节）：OTS 按 tag 建表时后一条
        // 覆盖前一条，照样接受。
        final Uint8List dup = Uint8List.fromList(font);
        ByteData.sublistView(dup).setUint32(fvar, 0x706F7374); // 'post'
        final FontFileHealth dupHealth = FontFileHealth.of(
          write('dup.ttf', dup),
        );
        expect(dupHealth.isOk, isTrue, reason: '$dupHealth');

        final Uint8List overlap = Uint8List.fromList(font);
        final int post = 12 + dirIndex(font, 'post') * 16;
        ByteData.sublistView(overlap)
          ..setUint32(fvar + 8, view.getUint32(post + 8))
          ..setUint32(fvar + 12, view.getUint32(post + 12));
        expect(
          FontFileHealth.of(write('overlap.ttf', overlap)).reason,
          'overlapping tables',
        );
      });

      test('WOFF2 头的 reserved 非 0 → 同步检查不拒（woff2 解码器不读它）', () {
        final Uint8List real = File(
          'test/fixtures/fonts/Roboto-Regular.woff2',
        ).readAsBytesSync();
        final Uint8List patched = Uint8List.fromList(real);
        ByteData.sublistView(patched).setUint16(14, 1);
        expect(
          FontFileHealth.of(write('reserved.woff2', patched)).isOk,
          isTrue,
        );
      });
    });

    test('不在 → missing；扩展名 / 文件头不是字体 → unsupportedFormat', () {
      expect(
        FontFileHealth.of(p.join(dir.path, 'nope.ttf')).problem,
        FontFileProblem.missing,
      );
      expect(
        FontFileHealth.peek(p.join(dir.path, 'nope.ttf'))?.problem,
        FontFileProblem.missing,
        reason: '字体库按 peek 显示具体原因',
      );
      expect(
        FontFileHealth.of(write('a.txt', buildTestSfnt())).problem,
        FontFileProblem.unsupportedFormat,
      );
      expect(
        FontFileHealth.of(
          write('zip.ttf', <int>[0x50, 0x4B, 3, 4, 0, 0]),
        ).problem,
        FontFileProblem.unsupportedFormat,
      );
    });

    test('缓存按 (size, mtime) 失效：原地覆盖后重新判定', () {
      final String path = write('swap.ttf', buildTestSfnt());
      expect(FontFileHealth.of(path).isOk, isTrue);
      final File f = File(path)..writeAsBytesSync(corruptTestFontBytes());
      f.setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
      expect(FontFileHealth.of(path).problem, FontFileProblem.undecodable);
    });

    test('判定从好变坏 bump revision（字体 CSS memo 据此重建）', () {
      final String path = write('rev.ttf', buildTestSfnt());
      final FontFileHealth ok = FontFileHealth.of(path);
      final int before = FontFileHealth.revision.value;
      FontFileHealth.markUndecodable(ok, 'engine rejected');
      expect(FontFileHealth.revision.value, before + 1);
      expect(FontFileHealth.of(path).problem, FontFileProblem.undecodable);
    });

    test('WOFF2：同步只查容器头，verify 在后台解码后给完整结论', () async {
      final Uint8List real = File(
        'test/fixtures/fonts/Roboto-Regular.woff2',
      ).readAsBytesSync();
      final String good = write('r.woff2', real);
      final FontFileHealth quick = FontFileHealth.of(good);
      expect(quick.isOk, isTrue, reason: '$quick');
      expect(quick.verified, isFalse);
      final FontFileHealth full = await FontFileHealth.verify(good);
      expect(full.isOk, isTrue, reason: '$full');
      expect(full.verified, isTrue);
      expect(FontFileHealth.of(good).verified, isTrue, reason: '结论回写缓存');
      final ({FontFileHealth health, Uint8List? sfnt}) loaded =
          await FontFileHealth.loadSfnt(good);
      expect(checkFontBytes(loaded.sfnt!), isNull);

      // 压缩流中段被破坏：容器头 / 表目录都对，只有解码才发现。
      final Uint8List broken = Uint8List.fromList(real);
      for (int i = broken.length ~/ 2; i < broken.length ~/ 2 + 256; i++) {
        broken[i] = 0xFF;
      }
      final String bad = write('bad.woff2', broken);
      expect(FontFileHealth.of(bad).isOk, isTrue, reason: '同步检查看不出来');
      final int before = FontFileHealth.revision.value;
      final FontFileHealth badFull = await FontFileHealth.verify(bad);
      expect(badFull.problem, FontFileProblem.undecodable, reason: '$badFull');
      expect(FontFileHealth.of(bad).isOk, isFalse);
      expect(FontFileHealth.revision.value, before + 1);
    });

    test('WOFF 容器头坏（长度对不上）→ undecodable，不必解码', () {
      final ByteData woff = ByteData(64)
        ..setUint32(0, 0x774F4646)
        ..setUint32(4, 0x00010000)
        ..setUint32(8, 9999)
        ..setUint16(12, 1);
      expect(
        FontFileHealth.of(write('x.woff', woff.buffer.asUint8List())).reason,
        'WOFF length mismatch',
      );
    });
  });

  group('家族名派生（BUG-6285）', () {
    test('系统字体用显示名；文件字体 = 显示名 + 文件身份', () {
      expect(
        fontEntryFamilyName(name: ' Noto_Sans_JP ', file: null),
        'Noto Sans JP',
      );
      final FontFileHealth a = FontFileHealth.of(
        write('a.ttf', buildTestSfnt()),
      );
      final FontFileHealth b = FontFileHealth.of(
        write('b.ttf', buildTestSfnt()),
      );
      final String fa = fontEntryFamilyName(name: 'Klee_One', file: a)!;
      final String fb = fontEntryFamilyName(name: 'Klee One', file: b)!;
      expect(fa, startsWith('Klee One #'));
      expect(fa, isNot(fb), reason: '同显示名的两个文件不能共用一个引擎家族');
      expect(
        fontEntryFamilyName(name: 'Klee One', file: FontFileHealth.of(a.path)),
        fa,
        reason: '同一文件、内容未变：家族名稳定',
      );
      expect(fontEntryFamilyName(name: '  ', file: a), isNull);
    });

    test('同一路径被换成另一个文件：家族名跟着变', () {
      final String path = write('re.ttf', buildTestSfnt(weight: 400));
      final String before = FontFileHealth.of(path).familyNameFor('X');
      File(path)
        ..writeAsBytesSync(buildTestSfnt(weight: 700, family: 'Other'))
        ..setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
      expect(FontFileHealth.of(path).familyNameFor('X'), isNot(before));
    });

    test('CSS：同名同字重的两个不相干文件不合成一个家族', () {
      final String a = write('a.ttf', buildTestSfnt(family: 'Alpha'));
      final String b = write('b.ttf', buildTestSfnt(family: 'Beta'));
      final ReaderFontCss css = ReaderCustomFontCss.build(
        <Map<String, dynamic>>[
          <String, dynamic>{'name': 'Mine', 'path': a},
          <String, dynamic>{'name': 'Mine', 'path': b},
        ],
        fontUrlBuilder: (String path) => 'https://x/${p.basename(path)}',
      );
      final String fa = FontFileHealth.of(a).familyNameFor('Mine');
      final String fb = FontFileHealth.of(b).familyNameFor('Mine');
      expect(css.fontFamily, '"$fa", "$fb"');
      expect(
        css.fontFaces,
        contains('font-family: "$fa"; src: url("https://x/a.ttf?v='),
      );
      expect(
        css.fontFaces,
        contains('font-family: "$fb"; src: url("https://x/b.ttf?v='),
      );
    });

    test('CSS：name 表家族相同、字重不同的文件并成一个家族（各自声明字重）', () {
      final String r = write(
        'r.ttf',
        buildTestSfnt(weight: 400, typographicFamily: 'Klee One'),
      );
      final String sb = write(
        'sb.ttf',
        buildTestSfnt(weight: 600, typographicFamily: 'Klee One'),
      );
      final ReaderFontCss css = ReaderCustomFontCss.build(
        <Map<String, dynamic>>[
          <String, dynamic>{'name': 'Klee One', 'path': r},
          <String, dynamic>{'name': 'Klee One', 'path': sb},
        ],
        fontUrlBuilder: (String path) => 'https://x/${p.basename(path)}',
      );
      final String family = FontFileHealth.of(r).familyNameFor('Klee One');
      expect(css.fontFamily, '"$family"');
      final List<String> faces = css.fontFaces.split('\n');
      expect(faces, hasLength(2));
      expect(faces[0], contains('font-family: "$family"'));
      expect(faces[0], contains('font-weight: 400;'));
      expect(faces[1], contains('font-family: "$family"'));
      expect(faces[1], contains('font-weight: 600;'));
    });

    test('CSS：坏文件 / 不在的文件不出 @font-face，也不进链', () {
      final String good = write('good.ttf', buildTestSfnt());
      final String bad = write('bad.ttf', corruptTestFontBytes());
      final ReaderFontCss css = ReaderCustomFontCss.build(
        <Map<String, dynamic>>[
          <String, dynamic>{'name': 'Bad', 'path': bad},
          <String, dynamic>{'name': 'Gone', 'path': p.join(dir.path, 'g.ttf')},
          <String, dynamic>{'name': 'Good', 'path': good},
        ],
        fontUrlBuilder: (String path) => 'https://x/${p.basename(path)}',
      );
      expect(
        css.fontFamily,
        '"${FontFileHealth.of(good).familyNameFor('Good')}"',
      );
      expect(css.fontFaces, isNot(contains('bad.ttf')));
      expect(css.fontFaces, isNot(contains('g.ttf')));
    });
  });
}
