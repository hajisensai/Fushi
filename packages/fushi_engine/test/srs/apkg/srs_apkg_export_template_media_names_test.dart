// 模板 / CSS 引用的媒体导出时的名字（BUG-5958）：导入把模板 / CSS 里的原名改写成按内容寻址的本机名
// （`<sha1>.<ext>`），导出时要改回原名，至少以下划线开头——Anki「检查媒体」只数笔记字段里的引用，模板 / CSS
// 引用的文件不以下划线开头就列成「未使用」（rslib media/check.rs），用户一删牌组就坏。夹具全部合成。
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg_test_support.dart';
import 'media_alias_fixtures.dart';
import 'srs_apkg_import_test.dart' show kFullOptions;

const String kProfile = '01928c3e-0000-7000-8000-000000000001';
const String kProfile2 = '01928c3e-0000-7000-8000-000000000002';

/// 正面模板：标签属性里的下划线图片、`{{字段}}` 占位的图片、外链样式表（不是脚本：脚本模板另记运行时别名，见 BUG-5950）。
const String kStaticFront =
    '{{Front}}<img src="_x.png"><img src="{{Back}}">'
    '<link rel="stylesheet" href="_card.css">';

/// CSS：下划线字体、不以下划线开头的背景图（genanki 之类生成的牌组会这样写）、远程地址。
const String kStaticCss =
    "@font-face { font-family: f; src: url('_font.woff2'); }\n"
    '.card { background: url(bg.png); }\n'
    '.x { background: url("https://example.invalid/r.png"); }';

final Map<String, List<int>> kStaticMedia = <String, List<int>>{
  '_x.png': <int>[1, 1],
  '_card.css': utf8.encode('.a {}'),
  '_font.woff2': <int>[2, 2],
  'bg.png': <int>[3, 3],
};

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final int t = DateTime.utc(2026, 11, 28, 12).millisecondsSinceEpoch;

  /// 本机媒体库：本机名 → 字节（导入落盘、导出读回共用一份）。
  late Map<String, Uint8List> library;

  setUp(() => library = <String, Uint8List>{});

  Future<String> sink(String name, Uint8List bytes, String digest) async {
    final String stored = await contentAddressedSink(name, bytes, digest);
    library[stored] = bytes;
    return stored;
  }

  Future<SrsDbStore> open([String profile = kProfile]) =>
      openTestStore(profileUid: profile, deviceId: profile, now: () => t);

  Future<SrsImportReport> importInto(
    SrsDbStore s,
    Uint8List bytes, {
    SrsAnkiImportOptions options = kFullOptions,
  }) => importAnkiPackage(
    store: s,
    bytes: bytes,
    storeMedia: sink,
    options: options,
    zstdDecompress: (Uint8List b) => null,
  );

  Future<Uint8List> export(SrsDbStore s) => exportAnkiPackage(
    store: s,
    loadMedia: (String name) async => library[name],
  );

  Future<SrsNoteTypeView> noteType(SrsDbStore s, int ankiNum) async =>
      (await s.noteType(s.kernelIds.noteType(ankiNum)))!;

  /// 导出包里的媒体（包内名 → 字节）与笔记类型（Anki id → models JSON 的那一项）。
  Future<
    ({Map<String, Uint8List> media, Map<int, Map<String, Object?>> models})
  >
  read(Uint8List pkg) async {
    final SrsAnkiPackage p = SrsAnkiPackage.open(
      pkg,
      zstd: (Uint8List b) => null,
    );
    final Map<String, Uint8List> media = <String, Uint8List>{
      for (final String n in p.mediaIndex.keys) n: (await p.mediaBytes(n))!,
    };
    final SrsAnkiCollection col = await SrsAnkiCollection.open(
      p.collectionBytes,
    );
    try {
      final Map<String, Object?> models =
          (jsonDecode(
                    col.db.select('SELECT models FROM col').single['models']
                        as String,
                  )
                  as Map)
              .cast<String, Object?>();
      return (
        media: media,
        models: <int, Map<String, Object?>>{
          for (final Map<String, Object?> m in models.values.map(
            (Object? v) => (v! as Map).cast<String, Object?>(),
          ))
            (m['id']! as num).toInt(): m,
        },
      );
    } finally {
      await col.close();
    }
  }

  String qfmtOf(Map<String, Object?> model) =>
      (((model['tmpls']! as List).first as Map)['qfmt']) as String;

  test('模板 / CSS 引用的媒体按原名导出、引用改回原名；不以下划线开头的原名补 `_`', () async {
    final SrsDbStore a = await open();
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kPlainNt, 'Static', qfmt: kStaticFront, css: kStaticCss),
        ],
        media: kStaticMedia,
      ),
    );
    // 导入后模板 / CSS 引用的是本机名（含以前没改写的 `url(bg.png)`），原名记在别名表里。
    final SrsNoteTypeView nt = await noteType(a, kPlainNt);
    final String bgStored = storedNameOf('bg.png', kStaticMedia['bg.png']!);
    expect(nt.css, contains('url($bgStored)'));
    expect(nt.css, isNot(contains('_font.woff2')));
    expect(nt.templates.single.front, isNot(contains('_x.png')));
    expect(nt.mediaAliases.asMap, <String, String>{
      for (final String n in kStaticMedia.keys)
        n: storedNameOf(n, kStaticMedia[n]!),
    });

    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    pkg = await read(await export(a));
    expect(pkg.media.keys.toSet(), <String>{
      '_x.png',
      '_card.css',
      '_font.woff2',
      '_bg.png',
    });
    for (final MapEntry<String, List<int>> e in kStaticMedia.entries) {
      final String name = e.key.startsWith('_') ? e.key : '_${e.key}';
      expect(pkg.media[name], e.value, reason: name);
    }
    final Map<String, Object?> model = pkg.models[kPlainNt]!;
    expect(
      qfmtOf(model),
      '{{Front}}<img src="_x.png"><img src="{{Back}}">'
      '<link rel="stylesheet" href="_card.css">',
    );
    expect(
      model['css'],
      "@font-face { font-family: f; src: url('_font.woff2'); }\n"
      '.card { background: url(_bg.png); }\n'
      '.x { background: url("https://example.invalid/r.png"); }',
    );
  });

  test('导入 → 导出 → 导入另一个 profile → 再导出：名字与模板 / CSS 不再变', () async {
    final SrsDbStore a = await open();
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kPlainNt, 'Static', qfmt: kStaticFront, css: kStaticCss),
        ],
        media: kStaticMedia,
      ),
    );
    final Uint8List first = await export(a);
    final SrsDbStore b = await open(kProfile2);
    await importInto(b, first);
    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    one = await read(first);
    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    two = await read(await export(b));
    expect(two.media.keys.toSet(), one.media.keys.toSet());
    for (final String n in one.media.keys) {
      expect(two.media[n], one.media[n], reason: n);
    }
    expect(qfmtOf(two.models[kPlainNt]!), qfmtOf(one.models[kPlainNt]!));
    expect(two.models[kPlainNt]!['css'], one.models[kPlainNt]!['css']);
  });

  test('没有别名的笔记类型（本修复以前导入的、Fushi 里建的）：模板 / CSS 引用的本机名导出成 `_<本机名>`', () async {
    final SrsDbStore a = await open();
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kPlainNt, 'Static', qfmt: kStaticFront, css: kStaticCss),
        ],
        media: kStaticMedia,
      ),
    );
    // 抹掉别名表 = 以前导入的牌组：模板 / CSS 里只剩本机名。
    final SrsNoteTypeView nt = await noteType(a, kPlainNt);
    await a.editFields(SrsEntityKind.noteType, nt.id, <String, Object?>{
      SrsFieldKeys.mediaAliases: <Object?>[],
    });
    expect((await noteType(a, kPlainNt)).mediaAliases.isEmpty, isTrue);

    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    pkg = await read(await export(a));
    final Map<String, String> want = <String, String>{
      for (final String n in kStaticMedia.keys)
        '_${storedNameOf(n, kStaticMedia[n]!)}': n,
    };
    // CSS 里只有本机名的字体以前根本没进包（静态扫描只认下划线开头的名字）。
    expect(pkg.media.keys.toSet(), want.keys.toSet());
    for (final MapEntry<String, String> e in want.entries) {
      expect(pkg.media[e.key], kStaticMedia[e.value], reason: e.value);
    }
    final Map<String, Object?> model = pkg.models[kPlainNt]!;
    final String x = '_${storedNameOf('_x.png', kStaticMedia['_x.png']!)}';
    final String font =
        '_${storedNameOf('_font.woff2', kStaticMedia['_font.woff2']!)}';
    expect(qfmtOf(model), contains('<img src="$x">'));
    expect(qfmtOf(model), contains('<img src="{{Back}}">'));
    expect(model['css'] as String, contains("url('$font')"));
  });

  test('没有别名的旧牌组重新导入（不更新笔记类型）：本机模板仍在用的静态引用补上原名', () async {
    final SrsDbStore a = await open();
    final Uint8List deck = aliasApkg(
      models: <Map<String, Object?>>[
        aliasModel(kPlainNt, 'Static', qfmt: kStaticFront, css: kStaticCss),
      ],
      media: kStaticMedia,
    );
    await importInto(a, deck);
    final SrsNoteTypeView nt = await noteType(a, kPlainNt);
    await a.editFields(SrsEntityKind.noteType, nt.id, <String, Object?>{
      SrsFieldKeys.mediaAliases: <Object?>[],
    });
    // kFullOptions 不更新笔记类型：正文不动，只补本机正文引用着的那几个（`bg.png` 不是下划线媒体，不写正文时
    // 不会为它另存媒体，这里也就不记）。
    await importInto(a, deck);
    expect((await noteType(a, kPlainNt)).mediaAliases.asMap.keys, <String>[
      '_card.css',
      '_font.woff2',
      '_x.png',
    ]);
  });

  test('本机正文已不再引用的静态媒体不记别名', () async {
    final SrsDbStore a = await open();
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kPlainNt, 'Static', qfmt: '{{Front}}', mod: 100),
        ],
        media: <String, List<int>>{},
      ),
    );
    // 来源后来在模板里加了 `_x.png`，本机较新（不更新）：本机正文没有它，不记。
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kPlainNt, 'Static', qfmt: kStaticFront, mod: 50),
        ],
        media: kStaticMedia,
      ),
    );
    final SrsNoteTypeView nt = await noteType(a, kPlainNt);
    expect(nt.templates.single.front, isNot(contains('<img')));
    expect(nt.mediaAliases.isEmpty, isTrue);
  });

  test('两个笔记类型同一个原名、内容不同：先到的用原名，另一个改成 `_<本机名>`，各自的引用指向各自的文件', () async {
    final SrsDbStore a = await open();
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kPlainNt, 'A', qfmt: '{{Front}}<img src="_logo.png">'),
        ],
        media: <String, List<int>>{
          '_logo.png': <int>[10],
        },
      ),
    );
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt, 'B', qfmt: '{{Front}}<img src="_logo.png">'),
        ],
        media: <String, List<int>>{
          '_logo.png': <int>[20],
        },
      ),
    );
    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    pkg = await read(await export(a));
    final RegExp src = RegExp(r'src="([^"]+)"');
    final Map<int, List<int>> want = <int, List<int>>{
      kPlainNt: <int>[10],
      kScriptNt: <int>[20],
    };
    final Set<String> names = <String>{};
    for (final MapEntry<int, List<int>> e in want.entries) {
      final String name = src.firstMatch(qfmtOf(pkg.models[e.key]!))!.group(1)!;
      expect(name, startsWith('_'));
      expect(pkg.media[name], e.value, reason: '${e.key}');
      names.add(name);
    }
    expect(names, contains('_logo.png'));
    expect(names, hasLength(2));
  });

  test('两个原名同一份内容：两个名字都在包里，模板引用都改成同一个（下划线开头、原名序第一个）', () async {
    final SrsDbStore a = await open();
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(
            kPlainNt,
            'Same',
            qfmt: '{{Front}}<img src="_b.png"><img src="_a.png">',
          ),
        ],
        media: <String, List<int>>{
          '_a.png': <int>[7],
          '_b.png': <int>[7],
        },
      ),
    );
    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    pkg = await read(await export(a));
    expect(pkg.media['_a.png'], <int>[7]);
    expect(pkg.media['_b.png'], <int>[7]);
    expect(
      qfmtOf(pkg.models[kPlainNt]!),
      '{{Front}}<img src="_a.png"><img src="_a.png">',
    );
  });

  test('字段里的引用照旧用本机名；同一份文件模板也在用时另按原名放一份', () async {
    final SrsDbStore a = await open();
    final Uint8List deck = aliasApkg(
      models: <Map<String, Object?>>[
        aliasModel(kPlainNt, 'Both', qfmt: '{{Front}}<img src="_x.png">'),
      ],
      media: <String, List<int>>{
        '_x.png': <int>[1, 1],
      },
      noteFields: <List<String>>[
        <String>['<img src="_x.png">', ''],
      ],
    );
    await importInto(a, deck);
    final String stored = storedNameOf('_x.png', <int>[1, 1]);
    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    pkg = await read(await export(a));
    expect(pkg.media.keys.toSet(), <String>{stored, '_x.png'});
    expect(qfmtOf(pkg.models[kPlainNt]!), '{{Front}}<img src="_x.png">');
  });

  test('超出别名上限：模板 / CSS 静态引用的先占位，挤掉的是脚本模板的运行时猜测', () async {
    final SrsDbStore s = await open();
    final Map<String, List<int>> media = <String, List<int>>{
      for (int i = 0; i < kSrsMediaAliasesMaxPairs + 3; i++)
        '_m${i.toString().padLeft(5, '0')}.png': <int>[i & 0xff, i >> 8],
      '_zz_static.png': <int>[0xff, 0xff, 0xff],
    };
    final SrsImportReport rep = await importInto(
      s,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(
            kScriptNt,
            'Scripted',
            qfmt: '$kScriptFront<img src="_zz_static.png">',
          ),
        ],
        media: media,
      ),
    );
    final SrsMediaAliases a = (await noteType(s, kScriptNt)).mediaAliases;
    expect(a.length, kSrsMediaAliasesMaxPairs);
    expect(
      a.asMap['_zz_static.png'],
      storedNameOf('_zz_static.png', media['_zz_static.png']!),
    );
    expect(rep.mediaAliasesDropped, <String, int>{'Scripted': 4});
    final ({
      Map<String, Uint8List> media,
      Map<int, Map<String, Object?>> models,
    })
    pkg = await read(await export(s));
    expect(
      qfmtOf(pkg.models[kScriptNt]!),
      endsWith('<img src="_zz_static.png">'),
    );
    expect(pkg.media['_zz_static.png'], <int>[0xff, 0xff, 0xff]);
  });
}
