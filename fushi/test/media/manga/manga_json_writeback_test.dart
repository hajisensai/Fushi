// tests-for-changes: fushi/lib/src/media/manga/**
/// manga.json 写侧：字号估算 + 并发写串行化 + 原子落盘 + 锁覆盖守卫。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/manga_json_writeback.dart';
import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';

String _mangaJson() {
  return jsonEncode(<String, Object?>{
    'ocr': <String, Object?>{
      'engine': 'local_onnx',
      'engine_signature': 'sig-abc',
      'schema_version': 2,
    },
    'pages': <Map<String, Object?>>[
      <String, Object?>{
        'url': 'p001.jpg',
        'width': 1000,
        'height': 1600,
        'blocks': <Object?>[],
      },
      <String, Object?>{
        'url': 'sub/p002.jpg',
        'width': 900,
        'height': 1200,
        'blocks': <Object?>[
          <String, Object?>{
            'box': <double>[10, 20, 110, 220],
            'vertical': true,
            'font_size': 24,
            'z_index': 0,
            'lines': <String>['既存ブロック'],
            'lines_coords': <Object?>[
              <Object?>[
                <double>[10, 20],
                <double>[110, 20],
              ],
            ],
          },
        ],
      },
    ],
  });
}

MokuroBlock _block(MokuroRect rect, String text) {
  return MokuroBlock(
    rectangle: rect,
    isVertical: rect.height > rect.width,
    fontSize: 24,
    zIndex: 0,
    lines: <String>[text],
  );
}

File _writeTempMangaJson() {
  final Directory dir = Directory.systemTemp.createTempSync('manga_writeback_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final File file = File(p.join(dir.path, 'manga.json'));
  file.writeAsStringSync(_mangaJson());
  return file;
}

void main() {
  group('estimateMangaBlockFontSize', () {
    test('面积均摊 + clamp [8, min(宽,高)]', () {
      // 100x100、4 字 → sqrt(10000/4) = 50。
      expect(
        estimateMangaBlockFontSize(width: 100, height: 100, charCount: 4),
        50,
      );
      // 上限：不超 min(宽, 高)（单列竖排不超框宽）。
      expect(
        estimateMangaBlockFontSize(width: 30, height: 300, charCount: 1),
        30,
      );
      // 下限 8。
      expect(
        estimateMangaBlockFontSize(width: 20, height: 20, charCount: 100),
        8,
      );
      // 空文本按 1 字符算，不除零。
      expect(
        estimateMangaBlockFontSize(width: 40, height: 40, charCount: 0),
        40,
      );
    });
  });

  group('writeMangaJsonAtomically', () {
    test('rename 直接覆盖已存在的目标：绝不先 delete（那是唯一的原子性缺口）', () async {
      final File file = _writeTempMangaJson();
      final MokuroPayload payload = parseMangaJson(file.readAsStringSync());
      // 目标已存在时照样写成功。若实现改回「先 delete 再 rename」，delete 与
      // rename 之间目标完全不存在，崩在那个窗口整本 OCR 全丢。
      await writeMangaJsonAtomically(file.path, payload);
      expect(file.existsSync(), isTrue);
      expect(parseMangaJson(file.readAsStringSync()).images, hasLength(2));
      expect(File('${file.path}.tmp').existsSync(), isFalse);
    });

    test('写失败：旧文件原样，临时文件清掉，锁照常放行', () async {
      final File file = _writeTempMangaJson();
      final String source = file.readAsStringSync();
      final MokuroPayload payload = parseMangaJson(source);
      // `.tmp` 被一个目录占住：写不进去。
      final Directory blocker = Directory('${file.path}.tmp')..createSync();
      await expectLater(
        runExclusiveOnMangaJson<void>(
          file.path,
          () => writeMangaJsonAtomically(file.path, payload),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(file.readAsStringSync(), source);
      blocker.deleteSync();
      await runExclusiveOnMangaJson<void>(
        file.path,
        () => writeMangaJsonAtomically(
          file.path,
          MokuroPayload(images: <MokuroImage>[payload.images.first]),
        ),
      );
      expect(parseMangaJson(file.readAsStringSync()).images, hasLength(1));
    });

    test('rename 失败：临时文件不留在书目录里', () {
      final File file = _writeTempMangaJson();
      final Directory target = Directory(p.join(file.parent.path, 'taken'))
        ..createSync();
      File(p.join(target.path, 'x')).writeAsStringSync('x');
      expect(
        () => replaceMangaJsonBytes(target.path, file.readAsBytesSync()),
        throwsA(isA<FileSystemException>()),
      );
      expect(File('${target.path}.tmp').existsSync(), isFalse);
      expect(target.existsSync(), isTrue);
    });

    test('源码守卫：换整卷的唯一实现里，不删目标、只删自己的临时文件', () {
      // 行为断言证不了「中途没有不存在窗口」（测不到崩溃时刻），只能钉源码。
      final FunctionBody body = DartSource.file(
        '../packages/fushi_engine/lib/media/manga/manga_json_background.dart',
      ).body('replaceMangaJsonBytes');
      final List<MethodInvocation> calls = nodesOf<MethodInvocation>(body);
      expect(
        <String>[
          for (final MethodInvocation call in calls)
            if (call.methodName.name == 'renameSync')
              '${receiverOf(call)}${call.argumentList}',
        ],
        <String>['prepared(path)'],
      );
      expect(
        <String>[
          for (final MethodInvocation call in calls)
            if (call.methodName.name.startsWith('delete'))
              '${receiverOf(call)}',
        ],
        <String>['prepared'],
        reason:
            'rename 已能覆盖已存在目标（Windows 实测 RENAME_OVER_EXISTING: OK）；'
            '先 delete 再 rename 会开出一个目标不存在的窗口',
      );
    });
  });

  group('patchMangaJsonPages', () {
    MokuroImage patched(MokuroImage page, String text) => MokuroImage(
      url: page.url,
      size: page.size,
      blocks: <MokuroBlock>[
        _block(const MokuroRect.fromLTRB(0, 0, 50, 50), text),
      ],
    );

    MangaJsonPagePatch patchOf(MokuroImage page, String text, {String? base}) =>
        (
          url: page.url,
          base: base ?? mangaPageSignature(page),
          page: mangaPageSignature(patched(page, text)),
        );

    test('没动的页逐字节不变，连本 app 不认识的字段也留着', () async {
      final File file = _writeTempMangaJson();
      file.writeAsStringSync(
        '{ "note" : "外部工具写的",\n "pages": [\n'
        ' {"url":"a.jpg","width":10,"height":20,"blocks":[],"extra":1},\n'
        ' {"url":"b.jpg","width":10,"height":20,"blocks":[]}\n] }',
      );
      final MokuroPayload before = parseMangaJson(file.readAsStringSync());
      final MangaJsonPagePatch patch = patchOf(before.images[1], '字');
      expect(
        await patchMangaJsonPages(file.path, <MangaJsonPagePatch>[patch]),
        <int, int>{1: 0},
      );
      expect(
        file.readAsStringSync(),
        '{ "note" : "外部工具写的",\n "pages": [\n'
        ' {"url":"a.jpg","width":10,"height":20,"blocks":[],"extra":1},\n'
        ' ${patch.page}\n] }',
      );
    });

    test('连续快速写 + 中途外部改文件：每次都从盘上现读，谁的改动都不丢', () async {
      final File file = _writeTempMangaJson();
      const int pages = 12;
      List<MokuroImage> images(String text) => <MokuroImage>[
        for (int i = 0; i < pages; i++)
          MokuroImage(
            url: 'p$i.jpg',
            size: const MokuroSize(100, 100),
            blocks: <MokuroBlock>[
              _block(const MokuroRect.fromLTRB(0, 0, 9, 9), text),
            ],
          ),
      ];
      final List<MokuroImage> before = images('旧');
      file.writeAsStringSync(
        jsonEncode(mangaPayloadToJson(MokuroPayload(images: before))),
      );
      Future<Map<int, int>> patch(int i) => runExclusiveOnMangaJson(
        file.path,
        () => patchMangaJsonPages(file.path, <MangaJsonPagePatch>[
          patchOf(before[i], '新$i'),
        ]),
      );
      final List<Future<Map<int, int>>> first = <Future<Map<int, int>>>[
        for (int i = 0; i < 5; i++) patch(i),
      ];
      // 别的程序直接改盘上的第 6 页（拿锁只为让它落在两批之间）。
      final Future<void> external = runExclusiveOnMangaJson(
        file.path,
        () async {
          final List<MokuroImage> now = List<MokuroImage>.of(
            parseMangaJson(file.readAsStringSync()).images,
          );
          now[5] = patched(now[5], '外部');
          file.writeAsStringSync(
            jsonEncode(mangaPayloadToJson(MokuroPayload(images: now))),
          );
        },
      );
      final List<Future<Map<int, int>>> second = <Future<Map<int, int>>>[
        for (int i = 5; i < 9; i++) patch(i),
      ];
      expect((await Future.wait(first)).every((m) => m.length == 1), isTrue);
      await external;
      final List<Map<int, int>> late = await Future.wait(second);
      expect(late.first, isEmpty, reason: '第 6 页已被外部改过，不拿旧快照盖');
      expect(
        <String>[
          for (final MokuroImage page in parseMangaJson(
            file.readAsStringSync(),
          ).images)
            page.blocks.single.lines.single,
        ],
        <String>[
          for (int i = 0; i < 5; i++) '新$i',
          '外部',
          for (int i = 6; i < 9; i++) '新$i',
          for (int i = 9; i < pages; i++) '旧',
        ],
      );
    });

    test('只换盘上没变的页，回报盘上序号；其余页与署名原样', () async {
      final File file = _writeTempMangaJson();
      final MokuroPayload before = parseMangaJson(file.readAsStringSync());
      final Map<int, int> written = await patchMangaJsonPages(
        file.path,
        <MangaJsonPagePatch>[
          patchOf(before.images[0], 'x', base: 'stale'),
          patchOf(before.images[1], '改寫'),
        ],
      );
      expect(written, <int, int>{1: 1});
      final MokuroPayload after = parseMangaJson(file.readAsStringSync());
      expect(after.images[0].blocks, isEmpty);
      expect(after.images[1].blocks.single.lines, <String>['改寫']);
      expect(after.ocr!.engineSignature, 'sig-abc');
      expect(File('${file.path}.tmp').existsSync(), isFalse);
    });

    test('一页都没换 / 文件不在：不写', () async {
      final File file = _writeTempMangaJson();
      final MokuroPayload before = parseMangaJson(file.readAsStringSync());
      final String source = file.readAsStringSync();
      final List<MangaJsonPagePatch> stale = <MangaJsonPagePatch>[
        patchOf(before.images[0], 'x', base: 'stale'),
      ];
      expect(await patchMangaJsonPages(file.path, stale), isEmpty);
      expect(file.readAsStringSync(), source);
      final String missing = p.join(file.parent.path, 'none.json');
      expect(await patchMangaJsonPages(missing, stale), isEmpty);
      expect(File(missing).existsSync(), isFalse);
    });
  });

  // 锁的价值全在「一个写者都不许漏」。行为测试只能验已经进锁的那些；漏进锁的
  // 调用点必须靠源码扫描抓——这条守卫与文件头的调用点清单是同一份真相。
  group('锁覆盖守卫：书根 manga.json 的每个写/删都在锁内', () {
    const List<String> consumers = <String>[
      // 2026-09-12 起阅读器不再写任何 manga.json（在线几何回填 / 章节引导重写随
      // 「先下载再读」一起删除）；章 manga.json 由下载服务落盘。
      'lib/src/media/manga/download/manga_download_service.dart',
    ];
    // 整卷 OCR 结果只有一个落盘口（persistMangaOcrResult：锁内读-合并-写）。绕过它就
    // 会漏掉「识别期间页图换过」的核对，把旧图的字写到同名新图上（BUG-6329）。
    const List<String> ocrResultWriters = <String>[
      'lib/src/media/manga/manga_ocr_wizard_dialog.dart',
      'lib/src/media/manga/ocr/manga_ocr_job_registry.dart',
    ];

    test('整卷 OCR 结果都经 persistMangaOcrResult，且它整段在锁内', () {
      for (final String path in ocrResultWriters) {
        final String body = File(path).readAsStringSync();
        expect(body, contains('persistMangaOcrResult('), reason: path);
        expect(
          body,
          isNot(contains('writeMangaJsonAtomically(')),
          reason: '$path 不得绕过 persistMangaOcrResult 自己落盘',
        );
      }
      final String fn = DartSource.file(
        'lib/src/media/manga/manga_json_writeback.dart',
      ).bodyCode('persistMangaOcrResult');
      final int lock = fn.indexOf('runExclusiveOnMangaJson');
      expect(lock, greaterThan(0));
      expect(fn.indexOf('mergeMangaOcrResultDocument('), greaterThan(lock));
      expect(fn.indexOf('replaceMangaJson('), greaterThan(lock));
    });

    test('按页回写 / 文字层回写的调用方也持锁', () {
      for (final (String path, String write) in const <(String, String)>[
        (
          'lib/src/media/manga/ocr/manga_ai_ocr_stream.dart',
          'await patchMangaJsonPages(',
        ),
        (
          'lib/src/media/manga/library/manga_block_text_store.dart',
          'await patchMangaJsonPages(',
        ),
        (
          'lib/src/media/manga/pdf_text_layer_backfill.dart',
          'await writeMangaJsonAtomically(',
        ),
      ]) {
        final String body = File(path).readAsStringSync();
        final int at = body.indexOf(write);
        expect(at, greaterThan(0), reason: path);
        expect(
          body.lastIndexOf('runExclusiveOnMangaJson', at),
          greaterThan(0),
          reason: path,
        );
      }
    });

    test('UI isolate 上不整份编解码 manga.json：阅读器侧只经后台入口', () {
      final RegExp onUi = RegExp(
        r'\bparseMangaJson\(|\bparseMokuro\(|mangaPayloadToJson\(|'
        r'\bmergeMokuroSidecar\(',
      );
      final List<String> offenders = <String>[
        for (final FileSystemEntity f in Directory(
          'lib/src/media/manga',
        ).listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              onUi.hasMatch(f.readAsStringSync()))
            p.basename(f.path),
      ];
      expect(offenders, isEmpty);
    });

    // 结果对不对的用例分不出活在哪个 isolate 上做，这几处只能钉源码：整卷对象图发给
    // 后台是发送方同步深拷贝，整份在后台造对象又会逼出整组回收，两种旧写法都会停 UI。
    test('整卷对象不进出 isolate：写分片编码、读分片造对象、向导不同步校验目录', () {
      final String write = DartSource.file(
        'lib/src/media/manga/manga_json_writeback.dart',
      ).bodyCode('writeMangaJsonAtomically');
      expect(write, contains('encodeMangaJsonInSlices(payload)'));
      expect(write, isNot(contains('runIsolateWithRoots')));
      expect(
        DartSource.file(
          '../packages/fushi_engine/lib/media/manga/manga_json_background.dart',
        ).bodyCode('readMangaJsonInBackground'),
        contains('decodeMangaJsonInSlices('),
      );
      final String wizard = File(
        'lib/src/media/manga/manga_ocr_wizard_dialog.dart',
      ).readAsStringSync();
      expect(
        RegExp(r'(?<!\[)\bcheckOcrFolder\(').allMatches(wizard),
        hasLength(2),
        reason: '只剩声明与 checkOcrFolderOffUi 里那次',
      );
    });

    test('每处 writeMangaJsonAtomically 调用都由 runExclusiveOnMangaJson 包住', () {
      for (final String path in consumers) {
        final String body = File(path).readAsStringSync();
        int at = body.indexOf('writeMangaJsonAtomically(');
        expect(at, greaterThan(0), reason: '$path 应当经本模块落盘');
        while (at >= 0) {
          final String preceding = body.substring(at < 400 ? 0 : at - 400, at);
          expect(
            preceding,
            contains('runExclusiveOnMangaJson'),
            reason:
                '$path 偏移 $at 处的落盘不在 per-path 写锁内：'
                '与另一写者交叠会整份覆写、吞掉对方刚落盘的改动',
          );
          at = body.indexOf('writeMangaJsonAtomically(', at + 1);
        }
      }
    });

    test('删章目录（连带其 manga.json）也在锁内', () {
      final String body = File(
        'lib/src/media/manga/library/manga_chapter_storage.dart',
      ).readAsStringSync();
      final int start = body.indexOf('Future<void> deleteChapterDownload(');
      expect(start, greaterThan(0));
      final int end = body.indexOf('\nFuture<', start + 1);
      final String fn = body.substring(start, end > start ? end : body.length);
      expect(
        fn,
        contains('runExclusiveOnMangaJson'),
        reason: '无锁 delete 会落在整卷 OCR 落盘的读-改-写之间，让删掉的目录被写回一半',
      );
    });

    test('阅读器页不再写书根 manga.json（写侧只剩下载服务 / 向导 / 注册表）', () {
      final String body = File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync();
      expect(body, isNot(contains('writeMangaJsonAtomically(')));
    });

    test('阅读器页不得再自己拼书根 manga.json 的落盘（绕过锁与原子写）', () {
      // 只钉阅读器页：它对书根 manga.json 的写全部应经本模块。向导那边还留着一处
      // 合法的 mangaPayloadToJson——写的是 `manga_ocr_out/` 里的 OCR 中间产物，
      // 与书根 manga.json 不同路径，不在这把锁的语义范围内。
      final String body = File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync();
      expect(
        body,
        isNot(contains('mangaPayloadToJson(')),
        reason: '直接序列化 payload 就等于绕过 writeMangaJsonAtomically 与 per-path 写锁',
      );
    });

    test('向导对书根 manga.json 的落盘经本模块（其余 mangaPayloadToJson 是 OCR 中间产物）', () {
      final String body = File(
        'lib/src/media/manga/manga_ocr_wizard_dialog.dart',
      ).readAsStringSync();
      final int at = body.indexOf('MangaStorage.kMangaJsonFileName');
      expect(at, greaterThan(0));
      final String after = body.substring(at, at + 400);
      expect(after, contains('persistMangaOcrResult('));
      expect(after, isNot(contains('.tmp')));
    });
  });

  group('runExclusiveOnMangaJson', () {
    test('同路径严格串行：临界区不重入', () async {
      final File file = _writeTempMangaJson();
      int active = 0;
      int maxActive = 0;
      Future<void> critical() async {
        active++;
        maxActive = maxActive > active ? maxActive : active;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        active--;
      }

      await Future.wait(<Future<void>>[
        for (int i = 0; i < 4; i++)
          runExclusiveOnMangaJson<void>(file.path, critical),
      ]);
      expect(maxActive, 1, reason: '同一 manga.json 路径上临界区任何时刻只能有一个执行者');
    });

    test('不同路径互不阻塞（锁按路径分桶，不是全局单锁）', () async {
      final File a = _writeTempMangaJson();
      final File b = _writeTempMangaJson();
      final Completer<void> holdA = Completer<void>();
      final Future<void> first = runExclusiveOnMangaJson<void>(
        a.path,
        () => holdA.future,
      );
      // b 的临界区不该等 a 释放。
      await runExclusiveOnMangaJson<void>(
        b.path,
        () async {},
      ).timeout(const Duration(seconds: 2));
      holdA.complete();
      await first;
    });

    // 整卷 OCR 落盘与在线几何回填都是整份覆写，两者都必须经这把锁，否则交叠会
    // 互相覆盖、留下半份 + 半份的拼接。
    test('两个整份覆写者共用一把锁：交叠不丢更新、文件仍合法', () async {
      final File file = _writeTempMangaJson();
      final MokuroPayload baseline = parseMangaJson(file.readAsStringSync());
      final List<MokuroImage> images = List<MokuroImage>.of(baseline.images);
      images[0] = MokuroImage(
        url: images[0].url,
        size: images[0].size,
        blocks: <MokuroBlock>[
          _block(const MokuroRect.fromLTRB(0, 0, 50, 50), 'replaced'),
        ],
      );
      final MokuroPayload edited = MokuroPayload(
        images: images,
        ocr: baseline.ocr,
      );
      await Future.wait(<Future<void>>[
        runExclusiveOnMangaJson<void>(
          file.path,
          () => writeMangaJsonAtomically(file.path, edited),
        ),
        runExclusiveOnMangaJson<void>(
          file.path,
          () => writeMangaJsonAtomically(file.path, baseline),
        ),
      ]);
      // 两个写者都跑完且文件仍是合法 JSON（不是半份 + 半份的拼接）。
      final MokuroPayload after = parseMangaJson(file.readAsStringSync());
      expect(after.images, hasLength(2));
      expect(File('${file.path}.tmp').existsSync(), isFalse);
    });
  });
}
