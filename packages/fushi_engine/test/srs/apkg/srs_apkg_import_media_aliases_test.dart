// 笔记类型的运行时媒体别名（BUG-5618）：Anki 模板在脚本里运行时拼出下划线开头的媒体名，Fushi 媒体库按内容
// 存成 `<sha1>.<ext>`，导入时要按笔记类型记下「原名 → 本机名」，卡面请求原名时才找得到文件。
//
// 夹具全部是合成的（模板、媒体字节都是测试自己造的），不含任何第三方牌组内容。
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg_test_support.dart';
import 'media_alias_fixtures.dart';
import 'srs_apkg_import_test.dart' show kFullOptions;

const String kProfile = '01928c3e-0000-7000-8000-000000000001';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final int t = DateTime.utc(2026, 11, 20, 12).millisecondsSinceEpoch;

  Future<SrsDbStore> open() =>
      openTestStore(profileUid: kProfile, deviceId: 'a', now: () => t);

  Future<SrsImportReport> importInto(
    SrsDbStore s,
    Uint8List bytes, {
    SrsAnkiImportOptions options = kFullOptions,
  }) => importAnkiPackage(
    store: s,
    bytes: bytes,
    storeMedia: contentAddressedSink,
    options: options,
    zstdDecompress: (Uint8List b) => null,
  );

  Future<SrsNoteTypeView> noteType(SrsDbStore s, int ankiNum) async =>
      (await s.noteType(s.kernelIds.noteType(ankiNum)))!;

  test('脚本模板：包里下划线媒体全部记成别名（共享样式文件与普通媒体不记），值是本机名', () async {
    final SrsDbStore s = await open();
    final Map<String, List<int>> media = <String, List<int>>{
      '_bg_day.webp': <int>[1, 1],
      '_bg_night.webp': <int>[2, 2],
      '_font.woff': <int>[3],
      'plain.png': <int>[4],
      '$kSrsStyleMediaPrefix${'0' * 40}.css': utf8.encode('.x{}'),
    };
    await importInto(
      s,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront),
        ],
        media: media,
      ),
    );
    final SrsMediaAliases a = (await noteType(s, kScriptNt)).mediaAliases;
    expect(a.asMap, <String, String>{
      '_bg_day.webp': storedNameOf('_bg_day.webp', media['_bg_day.webp']!),
      '_bg_night.webp': storedNameOf(
        '_bg_night.webp',
        media['_bg_night.webp']!,
      ),
      '_font.woff': storedNameOf('_font.woff', media['_font.woff']!),
    });
    // 卡面按运行时拼出的原名查得到本机文件。
    expect(
      a.storedNameOf('_bg_night.webp'),
      '${sha1.convert(<int>[2, 2])}.webp',
    );
  });

  test('行内事件处理器（onclick=）也算脚本模板', () async {
    final SrsDbStore s = await open();
    await importInto(
      s,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(
            kScriptNt,
            'Inline handler',
            qfmt: '{{Front}}<div onClick="flip(this)">x</div>',
          ),
        ],
        media: <String, List<int>>{
          '_flip.svg': <int>[9],
        },
      ),
    );
    expect((await noteType(s, kScriptNt)).mediaAliases.asMap.keys, <String>[
      '_flip.svg',
    ]);
  });

  test(
    '不跑脚本的笔记类型只记模板 / CSS 静态引用的（BUG-5629），不记包里其余下划线媒体；什么都不引用就不写这个键',
    () async {
      final SrsDbStore s = await open();
      await importInto(
        s,
        aliasApkg(
          models: <Map<String, Object?>>[
            aliasModel(
              kPlainNt,
              'Plain',
              qfmt: '{{Front}}<img src="_logo.png">',
            ),
            aliasModel(kPlainNt + 10, 'Bare', qfmt: '{{Front}}'),
            aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront),
          ],
          media: <String, List<int>>{
            '_logo.png': <int>[5],
            '_other.png': <int>[6],
          },
        ),
      );
      final SrsNoteTypeView plain = await noteType(s, kPlainNt);
      expect(plain.mediaAliases.asMap, <String, String>{
        '_logo.png': '${sha1.convert(<int>[5])}.png',
      });
      final SrsNoteTypeView bare = await noteType(s, kPlainNt + 10);
      expect(bare.mediaAliases.isEmpty, isTrue);
      expect(bare.edits[SrsFieldKeys.mediaAliases], isNull);
      expect((await noteType(s, kScriptNt)).mediaAliases.length, 2);
    },
  );

  test('同一个包再导入一次：别名不变、不写新的修改记录；也不算「更新了笔记类型」', () async {
    final SrsDbStore s = await open();
    final Uint8List pkg = aliasApkg(
      models: <Map<String, Object?>>[
        aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront),
      ],
      media: <String, List<int>>{
        '_a.webp': <int>[1],
        '_b.webp': <int>[2],
      },
    );
    await importInto(s, pkg);
    final SrsNoteTypeView before = await noteType(s, kScriptNt);
    final String hlcBefore =
        '${before.edits[SrsFieldKeys.mediaAliases]!.winner!.hlc}';
    for (final SrsAnkiImportOptions o in <SrsAnkiImportOptions>[
      kFullOptions,
      kFullOptions.copyWith(updateNoteTypes: SrsImportUpdateCondition.always),
    ]) {
      final SrsImportReport rep = await importInto(s, pkg, options: o);
      expect(rep.noteTypesUpdated, 0);
      expect(rep.mediaAliasesDropped, isEmpty);
      final SrsNoteTypeView after = await noteType(s, kScriptNt);
      expect(after.mediaAliases, before.mediaAliases);
      expect(
        '${after.edits[SrsFieldKeys.mediaAliases]!.winner!.hlc}',
        hlcBefore,
      );
    }
  });

  test('更新笔记类型时来源别名覆盖同名的、本机旧别名保留；不更新时只补本机没有的', () async {
    final SrsDbStore s = await open();
    await importInto(
      s,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront, mod: 100),
        ],
        media: <String, List<int>>{
          '_a.webp': <int>[1],
          '_old.webp': <int>[7],
        },
      ),
    );
    // 第二版：`_a.webp` 换了内容、`_old.webp` 不再带、新加 `_c.webp`。
    final Uint8List v2 = aliasApkg(
      models: <Map<String, Object?>>[
        aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront, mod: 200),
      ],
      media: <String, List<int>>{
        '_a.webp': <int>[1, 2],
        '_c.webp': <int>[3],
      },
    );

    // 「从不更新」：已有的不改，只补 `_c.webp`。
    await importInto(s, v2);
    expect((await noteType(s, kScriptNt)).mediaAliases.asMap, <String, String>{
      '_a.webp': '${sha1.convert(<int>[1])}.webp',
      '_c.webp': '${sha1.convert(<int>[3])}.webp',
      '_old.webp': '${sha1.convert(<int>[7])}.webp',
    });

    // 「总是更新」：模板正文写入，来源的 `_a.webp` 胜出；`_old.webp` 留着。
    await importInto(
      s,
      v2,
      options: kFullOptions.copyWith(
        updateNoteTypes: SrsImportUpdateCondition.always,
      ),
    );
    expect((await noteType(s, kScriptNt)).mediaAliases.asMap, <String, String>{
      '_a.webp': '${sha1.convert(<int>[1, 2])}.webp',
      '_c.webp': '${sha1.convert(<int>[3])}.webp',
      '_old.webp': '${sha1.convert(<int>[7])}.webp',
    });
  });

  test('两个牌组各带内容不同的 _logo.png：两个笔记类型各记各的', () async {
    final SrsDbStore s = await open();
    await importInto(
      s,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt, 'Deck A type', qfmt: kScriptFront),
        ],
        media: <String, List<int>>{
          '_logo.png': <int>[10],
        },
      ),
    );
    await importInto(
      s,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt2, 'Deck B type', qfmt: kScriptFront),
        ],
        media: <String, List<int>>{
          '_logo.png': <int>[20],
        },
      ),
    );
    expect(
      (await noteType(s, kScriptNt)).mediaAliases.storedNameOf('_logo.png'),
      '${sha1.convert(<int>[10])}.png',
    );
    expect(
      (await noteType(s, kScriptNt2)).mediaAliases.storedNameOf('_logo.png'),
      '${sha1.convert(<int>[20])}.png',
    );
  });

  test('超出单个笔记类型的别名上限：按原名序留前面的，丢掉的个数进导入报告', () async {
    final SrsDbStore s = await open();
    const int extra = 3;
    final Map<String, List<int>> media = <String, List<int>>{
      for (int i = 0; i < kSrsMediaAliasesMaxPairs + extra; i++)
        '_m${i.toString().padLeft(5, '0')}.png': <int>[i & 0xff, i >> 8],
    };
    final SrsImportReport rep = await importInto(
      s,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront),
        ],
        media: media,
      ),
    );
    final SrsMediaAliases a = (await noteType(s, kScriptNt)).mediaAliases;
    expect(a.length, kSrsMediaAliasesMaxPairs);
    expect(
      a.asMap.keys.last,
      '_m${(kSrsMediaAliasesMaxPairs - 1).toString().padLeft(5, '0')}.png',
    );
    expect(rep.mediaAliasesDropped, <String, int>{'Scripted': extra});
    expect(rep.toJson()['mediaAliasesDropped'], <String, int>{
      'Scripted': extra,
    });
  });
}
