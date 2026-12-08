// 导出带运行时媒体别名的笔记类型（BUG-5950）：本机文件按原下划线名再放一份进包，卡面脚本在 Anki 里运行时
// 拼出的名字照样找得到；导入 → 导出 → 再导入，别名不丢。夹具全部合成。
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final int t = DateTime.utc(2026, 11, 20, 12).millisecondsSinceEpoch;

  /// 本机媒体库：本机名 → 字节（导入落盘、导出读回共用一份）。
  late Map<String, Uint8List> library;

  setUp(() => library = <String, Uint8List>{});

  Future<String> sink(String name, Uint8List bytes, String digest) async {
    final String stored = await contentAddressedSink(name, bytes, digest);
    library[stored] = bytes;
    return stored;
  }

  Future<SrsImportReport> importInto(SrsDbStore s, Uint8List bytes) =>
      importAnkiPackage(
        store: s,
        bytes: bytes,
        storeMedia: sink,
        options: kFullOptions,
        zstdDecompress: (Uint8List b) => null,
      );

  Future<Uint8List> export(SrsDbStore s) => exportAnkiPackage(
    store: s,
    loadMedia: (String name) async => library[name],
  );

  Future<Map<String, Uint8List>> packageMedia(Uint8List pkg) async {
    final SrsAnkiPackage p = SrsAnkiPackage.open(
      pkg,
      zstd: (Uint8List b) => null,
    );
    return <String, Uint8List>{
      for (final String n in p.mediaIndex.keys) n: (await p.mediaBytes(n))!,
    };
  }

  Future<SrsMediaAliases> aliasesOf(SrsDbStore s, int ankiNum) async =>
      (await s.noteType(s.kernelIds.noteType(ankiNum)))!.mediaAliases;

  test('导出包里有别名的原名条目，字节就是本机那份文件', () async {
    final SrsDbStore a = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront),
          aliasModel(kPlainNt, 'Plain', qfmt: '{{Front}}'),
        ],
        media: <String, List<int>>{
          '_bg_day.webp': <int>[1, 1],
          '_bg_night.webp': <int>[2, 2],
        },
      ),
    );
    final Map<String, Uint8List> media = await packageMedia(await export(a));
    expect(media['_bg_day.webp'], <int>[1, 1]);
    expect(media['_bg_night.webp'], <int>[2, 2]);
  });

  test('导入 → 导出 → 导入另一个 profile：别名原样回来', () async {
    final SrsDbStore a = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    await importInto(
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt, 'Scripted', qfmt: kScriptFront),
        ],
        media: <String, List<int>>{
          '_bg_day.webp': <int>[1, 1],
          '_bg_night.webp': <int>[2, 2],
        },
      ),
    );
    final SrsMediaAliases want = await aliasesOf(a, kScriptNt);
    expect(want.length, 2);
    final Uint8List pkg = await export(a);

    final SrsDbStore b = await openTestStore(
      profileUid: kProfile2,
      deviceId: 'b',
      now: () => t,
    );
    await importInto(b, pkg);
    expect(await aliasesOf(b, kScriptNt), want);
    // 第二轮导出仍带原名条目（没有越导越少）。
    final Map<String, Uint8List> again = await packageMedia(await export(b));
    expect(again.keys, containsAll(want.asMap.keys));
  });

  test('两个笔记类型同一个原名指向不同内容：包里只有一份（先到的），不报错', () async {
    final SrsDbStore a = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    await importInto(
      a,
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
      a,
      aliasApkg(
        models: <Map<String, Object?>>[
          aliasModel(kScriptNt2, 'Deck B type', qfmt: kScriptFront),
        ],
        media: <String, List<int>>{
          '_logo.png': <int>[20],
        },
      ),
    );
    final Uint8List pkg = await export(a);
    final SrsAnkiPackage p = SrsAnkiPackage.open(
      pkg,
      zstd: (Uint8List b) => null,
    );
    final ArchiveFile manifest = ZipDecoder()
        .decodeBytes(pkg)
        .findFile('media')!;
    final Map<String, Object?> names =
        (jsonDecode(utf8.decode(manifest.content as List<int>)) as Map)
            .cast<String, Object?>();
    expect(names.values.where((Object? n) => n == '_logo.png').length, 1);
    // 先到的那个笔记类型的文件（哪个先到随导出顺序）；只要是两份之一、且只有一份。
    expect(
      await p.mediaBytes('_logo.png'),
      anyOf(equals(<int>[10]), equals(<int>[20])),
    );
  });
}
