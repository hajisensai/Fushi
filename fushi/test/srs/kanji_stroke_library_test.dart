// 汉字笔顺数据（拍板台 MrB2IVwbj_）：经 ModelAssetManager 下载 → 校验 → 解包 → 标记就绪；
// 校验不过不落位；库按字读、删除后通知并回到未就绪；任何发起方装完，库都会自己刷新就绪。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/kanji_stroke_data_asset.dart';
import 'package:fushi/src/srs/kanji_stroke_library.dart';
import 'package:fushi/src/srs/kanji_strokes.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:path/path.dart' as p;

Uint8List _zip() {
  final Archive a = Archive();
  for (final String f in <String>['05e73.svg', '065e5.svg']) {
    final List<int> bytes = File(
      'test/srs/fixtures/kanjivg_$f',
    ).readAsBytesSync();
    a.addFile(ArchiveFile('kanji/$f', bytes.length, bytes));
  }
  // 异体字与杂项文件不解出。
  a.addFile(ArchiveFile('kanji/05e73-Kaisho.svg', 3, utf8.encode('bad')));
  a.addFile(ArchiveFile('README.md', 2, utf8.encode('hi')));
  return Uint8List.fromList(ZipEncoder().encode(a)!);
}

void main() {
  late Directory tmp;
  late HttpServer server;
  late Uint8List body;
  int hits = 0;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('kanji_strokes_');
    body = _zip();
    hits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest r) {
      hits++;
      r.response
        ..statusCode = 200
        ..add(body);
      r.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  KanjiVgManifest manifest({String? digest}) => KanjiVgManifest(
    release: kKanjiVgRelease,
    url: 'http://127.0.0.1:${server.port}/kanjivg.zip',
    bytes: body.length,
    sha256: digest ?? sha256.convert(body).toString(),
  );

  test('下载校验通过：只解出单字 SVG、写就绪标记、清掉暂存', () async {
    final ModelAssetManager assets = ModelAssetManager();
    await assets
        .ensure(KanjiStrokeDataAsset(root: tmp.path, manifest: manifest()))
        .drain<void>();
    expect(await kanjiStrokeDataReady(tmp.path), isTrue);
    final Directory svgs = Directory(kanjiStrokeSvgDirOf(tmp.path));
    expect(
      svgs.listSync().map((FileSystemEntity e) => p.basename(e.path)).toSet(),
      <String>{'05e73.svg', '065e5.svg'},
    );
    // 暂存包与暂存目录都不留。
    expect(
      tmp.listSync().map((FileSystemEntity e) => p.basename(e.path)).toList(),
      <String>[kKanjiVgRelease],
    );
  });

  test('sha256 对不上：失败、不落位、不留暂存', () async {
    final ModelAssetManager assets = ModelAssetManager();
    await expectLater(
      assets
          .ensure(
            KanjiStrokeDataAsset(
              root: tmp.path,
              manifest: manifest(digest: '0' * 64),
            ),
          )
          .drain<void>(),
      throwsA(isA<StateError>()),
    );
    expect(await kanjiStrokeDataReady(tmp.path), isFalse);
    expect(tmp.listSync(), isEmpty);
    expect(assets.lastErrorOf(kKanjiStrokeAssetId), isNotNull);
  });

  test('库：未就绪时不读；装好后（不论谁发起）自动刷新并通知；按字读、删除后回到未就绪', () async {
    final ModelAssetManager assets = ModelAssetManager();
    final KanjiStrokeLibrary lib = KanjiStrokeLibrary(
      rootResolver: () async => tmp.path,
      assets: assets,
    );
    addTearDown(lib.dispose);
    int notified = 0;
    lib.addListener(() => notified++);
    expect(await lib.isReady(), isFalse);
    expect(await lib.strokesFor('平'), isNull);

    // 另一个发起方（例如设置页）装好：库自己监听管理器，装完重读标记并通知。
    final Completer<void> becameReady = Completer<void>();
    lib.addListener(() {
      if (lib.readyHint == true && !becameReady.isCompleted) {
        becameReady.complete();
      }
    });
    await assets
        .ensure(KanjiStrokeDataAsset(root: tmp.path, manifest: manifest()))
        .drain<void>();
    await becameReady.future.timeout(const Duration(seconds: 10));
    expect(lib.readyHint, isTrue);
    expect(notified, greaterThan(0));

    final KanjiStrokes? s = await lib.strokesFor('平');
    expect(s?.paths, hasLength(5));
    expect(await lib.strokesFor('和'), isNull, reason: 'KanjiVG 包里没有的字');
    expect((await lib.svgBytes('日'))!.length, greaterThan(100));
    expect(hits, 1);

    await lib.delete();
    expect(lib.readyHint, isFalse);
    expect(await lib.strokesFor('平'), isNull);
  });

  test('路径穿越条目：原生解包整包拒绝、不写到目标外、不留暂存', () async {
    final Archive evil = Archive()
      ..addFile(ArchiveFile('../evil.svg', 3, utf8.encode('bad')))
      ..addFile(ArchiveFile('kanji/05e73.svg', 3, utf8.encode('svg')));
    body = Uint8List.fromList(ZipEncoder().encode(evil)!);
    final ModelAssetManager assets = ModelAssetManager();
    await expectLater(
      assets
          .ensure(KanjiStrokeDataAsset(root: tmp.path, manifest: manifest()))
          .drain<void>(),
      throwsA(isA<Exception>()),
    );
    expect(await kanjiStrokeDataReady(tmp.path), isFalse);
    expect(File(p.join(tmp.path, 'evil.svg')).existsSync(), isFalse);
    expect(tmp.listSync(), isEmpty);
  });
}
