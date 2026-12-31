import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/manga_json_writeback.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart'
    show SystemOcrUnavailableException, kSystemOcrModelUnavailableReason;
import 'package:fushi_engine/media/manga/manga_volume_update.dart'
    show carryMangaVolumeState;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart' show MangaOcrPageFocus;
import 'package:fushi_engine/ocr/manga_ocr_service_impl.dart'
    show ocrIntraOpNumThreads;
import 'package:fushi_engine/ocr/ocr_inference.dart' show OcrPlatform;

/// 可观察取消的底层事件流：`cancelled` 为 true 才代表执行器真的收到了中止。
class _FakeSource {
  _FakeSource() {
    controller = StreamController<MangaOcrBackgroundEvent>(
      onCancel: () => cancelled = true,
    );
  }

  late final StreamController<MangaOcrBackgroundEvent> controller;
  bool cancelled = false;

  MangaOcrBackgroundJob job(
    String bookKey,
    String dir, {
    MangaOcrPageFocus? focus,
    MangaOcrBackgroundJob Function()? resume,
    String? title,
    MangaOcrEngineId engine = MangaOcrEngineId.localOnnx,
  }) => MangaOcrBackgroundJob(
    bookKey: bookKey,
    managedDirectory: dir,
    engine: engine,
    events: controller.stream,
    focus: focus,
    resume: resume,
    title: title,
  );
}

class _FakeSession implements MangaReaderSession {
  bool closed = false;

  @override
  int get pageCount => 0;

  @override
  Future<MangaPageBytes> page(int index) => throw UnimplementedError();

  @override
  Future<File?> localFile(int index) async => null;

  @override
  String cacheIdentity(int index) => 'p$index';

  @override
  Future<void> close() async {
    closed = true;
  }
}

String _resultJson(int pages) => jsonEncode(<String, Object?>{
  'pages': <Map<String, Object?>>[
    for (int i = 0; i < pages; i++)
      <String, Object?>{
        'url': 'images/p$i.jpg',
        'width': 100,
        'height': 150,
        'blocks': <Object?>[],
      },
  ],
});

/// BUG-4705 用例：A 在跑，后面排着同书 / 别的书 / 别的引擎各一个。
typedef _QueuedUp = ({
  MangaOcrJobRegistry registry,
  _FakeSource first,
  Future<MangaOcrRunningJob?> sameBook,
  Future<MangaOcrRunningJob?> otherBook,
  Future<MangaOcrRunningJob?> otherEngine,
  String dirB,
  String dirC,
});

MangaOcrBackgroundEvent _progress(int done, int total) =>
    MangaOcrBackgroundEvent.progress(pagesDone: done, pagesTotal: total);

void main() {
  late Directory tmp;
  late String mangaJsonPath;
  late String resultPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ocr_job_registry_');
    mangaJsonPath = p.join(tmp.path, 'manga.json');
    resultPath = p.join(tmp.path, 'manga_ocr_out', 'manga.json');
    File(resultPath).createSync(recursive: true);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('MangaOcrJobRegistry（BUG-2449：任务所有权在 app 级，不在页面 State）', () {
    test('观察者取消订阅不会中止底层任务；事件继续到达后来的观察者', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
      );
      final List<int> seenByPage = <int>[];
      final StreamSubscription<MangaOcrBackgroundEvent> pageSub = running.events
          .listen((MangaOcrBackgroundEvent e) {
            seenByPage.add(e.pagesDone);
          });
      source.controller.add(_progress(1, 5));
      await Future<void>.delayed(Duration.zero);
      expect(seenByPage, <int>[1]);

      // 模拟阅读页 dispose：只取消观察。
      await pageSub.cancel();
      source.controller.add(_progress(2, 5));
      await Future<void>.delayed(Duration.zero);

      expect(source.cancelled, isFalse, reason: '退出页面不得杀任务');
      expect(registry.running('book'), same(running));
      expect(running.lastEvent?.pagesDone, 2, reason: '快照给晚到的观察者补 HUD');

      // 重进同书：拿到同一个任务，接着收后续事件。
      final List<int> seenAgain = <int>[];
      registry.running('book')!.events.listen((MangaOcrBackgroundEvent e) {
        seenAgain.add(e.pagesDone);
      });
      source.controller.add(_progress(3, 5));
      await Future<void>.delayed(Duration.zero);
      expect(seenAgain, <int>[3]);
      await registry.cancelAll();
    });

    test('HUD 取消才真停：底层流收到 cancel、会话关闭、注册表移除', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final _FakeSession session = _FakeSession();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
        sessions: <MangaReaderSession>[session],
      );
      expect(running.ownsSession(session), isTrue);
      expect(running.ownsSession(_FakeSession()), isFalse);

      await registry.cancel('book');

      expect(source.cancelled, isTrue);
      expect(session.closed, isTrue);
      expect(running.isCancelled, isTrue);
      expect(running.isEnded, isTrue);
      expect(registry.running('book'), isNull);
      await registry.cancel('book'); // 幂等
    });

    test('零观察者时完成：产物仍落进书根 manga.json，result 可供重进的页面读', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final _FakeSession session = _FakeSession();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
        sessions: <MangaReaderSession>[session],
      );
      File(resultPath).writeAsStringSync(_resultJson(3));
      final Future<void> done = running.events.drain<void>();
      source.controller.add(
        MangaOcrBackgroundEvent.finished(
          pagesTotal: 3,
          resultPath: resultPath,
          sources: await MangaPageSnapshot.take(tmp.path),
          external: false,
        ),
      );
      await source.controller.close();
      await done;

      expect(File(mangaJsonPath).existsSync(), isTrue, reason: '页面不在也要落盘');
      final MokuroPayload written = parseMangaJson(
        File(mangaJsonPath).readAsStringSync(),
      );
      expect(written.images, hasLength(3));
      expect(running.result?.pageCount, 3);
      expect(running.isEnded, isTrue);
      expect(session.closed, isTrue, reason: '任务结束由注册表关会话');
      expect(registry.running('book'), isNull);
    });

    test('BUG-5384 结果按页身份并进书的页表：目录多一张图时页数不变、每页落在自己那页', () async {
      // 书的页表 2 页；任务目录里多一张排在最前的图，结果 3 页、页号整体错开一位。
      Map<String, Object?> page(String url, String? text) => <String, Object?>{
        'url': url,
        'width': 100,
        'height': 150,
        'blocks': <Object?>[
          if (text != null)
            <String, Object?>{
              'box': <int>[10, 20, 60, 120],
              'vertical': true,
              'font_size': 20,
              'z_index': 0,
              'lines': <String>[text],
            },
        ],
      };
      File(mangaJsonPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pages': <Object?>[
            page('images/p001.jpg', null),
            page('images/p002.jpg', null),
          ],
        }),
      );
      File(resultPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pages': <Object?>[
            page('images/000_cover.jpg', '封面'),
            page('images/p001.jpg', '一页'),
            page('images/p002.jpg', '二页'),
          ],
        }),
      );
      for (final String name in <String>['000_cover', 'p001', 'p002']) {
        File(p.join(tmp.path, 'images', '$name.jpg'))
          ..createSync(recursive: true)
          ..writeAsStringSync(name);
      }
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
      );
      final Future<void> done = running.events.drain<void>();
      source.controller.add(
        MangaOcrBackgroundEvent.finished(
          pagesTotal: 3,
          resultPath: resultPath,
          sources: await MangaPageSnapshot.take(tmp.path),
          external: false,
        ),
      );
      await source.controller.close();
      await done;

      final MokuroPayload written = parseMangaJson(
        File(mangaJsonPath).readAsStringSync(),
      );
      List<String> texts(MokuroPayload payload) => <String>[
        for (final MokuroImage image in payload.images)
          image.blocks.map((MokuroBlock b) => b.lines.join()).join(),
      ];
      expect(written.images.map((MokuroImage image) => image.url), <String>[
        'images/p001.jpg',
        'images/p002.jpg',
      ], reason: '页表以书的 manga.json 为准，多出的图不进页表');
      expect(texts(written), <String>['一页', '二页']);
      expect(texts(running.result!.toPayload()), <String>['一页', '二页']);
    });

    test('BUG-6329 识别期间书被就地换成新版本：旧图的字不写到同名新图上，并补排一轮', () async {
      // 旧版 001=A、002=B；识别期间来源中间插了一页，后面的文件顺次改名：
      // 001=A、002=新图、003=B。
      void write(String root, Map<String, String> pages) {
        for (final MapEntry<String, String> page in pages.entries) {
          File(p.join(root, 'images', page.key))
            ..createSync(recursive: true)
            ..writeAsStringSync(page.value);
        }
        File(p.join(root, 'manga.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'pages': <Object?>[
              for (final String name in pages.keys)
                <String, Object?>{
                  'url': 'images/$name',
                  'width': 100,
                  'height': 150,
                  'blocks': <Object?>[],
                },
            ],
          }),
        );
      }

      final String book = p.join(tmp.path, 'book');
      final String staged = p.join(tmp.path, 'staged');
      write(book, <String, String>{'001.jpg': 'A', '002.jpg': 'BB'});
      write(staged, <String, String>{
        '001.jpg': 'A',
        '002.jpg': 'new',
        '003.jpg': 'BB',
      });
      final String bookJson = p.join(book, 'manga.json');
      final MangaPageSnapshot sources = await MangaPageSnapshot.take(book);

      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final _FakeSource again = _FakeSource();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', book, resume: () => again.job('book', book)),
        mangaJsonPath: bookJson,
      );
      // 就地更新：与 MangaImporter._rebuildInPlace 同一把锁、同一个合并。
      await runExclusiveOnMangaJson<void>(bookJson, () async {
        await carryMangaVolumeState(oldDir: book, stagedDir: staged);
        Directory(book).deleteSync(recursive: true);
        Directory(staged).renameSync(book);
      });
      File(resultPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pages': <Object?>[
            for (final (String name, String text) in <(String, String)>[
              ('001.jpg', '字A'),
              ('002.jpg', '字B'),
            ])
              <String, Object?>{
                'url': 'images/$name',
                'width': 100,
                'height': 150,
                'blocks': <Object?>[
                  <String, Object?>{
                    'box': <int>[10, 20, 60, 120],
                    'vertical': true,
                    'font_size': 20,
                    'z_index': 0,
                    'lines': <String>[text],
                  },
                ],
              },
          ],
        }),
      );
      final Future<void> done = running.events.drain<void>();
      source.controller.add(
        MangaOcrBackgroundEvent.finished(
          pagesTotal: 2,
          resultPath: resultPath,
          sources: sources,
          external: false,
        ),
      );
      await source.controller.close();
      await done;

      final MokuroPayload written = parseMangaJson(
        File(bookJson).readAsStringSync(),
      );
      expect(
        <String>[
          for (final MokuroImage page in written.images)
            page.blocks.map((MokuroBlock b) => b.lines.join()).join(),
        ],
        <String>['字A', '', ''],
        reason: '没换过的页照收；002 现在是另一张图，不能写上 B 的字',
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        again.controller.hasListener,
        isTrue,
        reason: '换过 / 新加的页没识别到：接着补一轮，不报完成了事',
      );
      await registry.cancelAll();
    });

    test('finished 在落盘之后才转发：观察者收到时文件已在盘上', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
      );
      File(resultPath).writeAsStringSync(_resultJson(2));
      bool existedOnFinish = false;
      final Completer<void> got = Completer<void>();
      running.events.listen((MangaOcrBackgroundEvent e) {
        if (e.finished) {
          existedOnFinish = File(mangaJsonPath).existsSync();
          got.complete();
        }
      });
      source.controller.add(
        MangaOcrBackgroundEvent.finished(
          pagesTotal: 2,
          resultPath: resultPath,
          sources: await MangaPageSnapshot.take(tmp.path),
          external: false,
        ),
      );
      await got.future;
      expect(existedOnFinish, isTrue);
      await source.controller.close();
    });

    test('底层报错：观察者收到 error，任务从注册表移除、会话关闭', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final _FakeSession session = _FakeSession();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
        sessions: <MangaReaderSession>[session],
      );
      Object? seen;
      final Completer<void> got = Completer<void>();
      running.events.listen(
        (_) {},
        onError: (Object e) {
          seen = e;
          got.complete();
        },
      );
      source.controller.addError(StateError('engine died'));
      await got.future;
      await Future<void>.delayed(Duration.zero);
      expect(seen, isA<StateError>());
      expect(running.error, isA<StateError>());
      expect(registry.running('book'), isNull);
      expect(session.closed, isTrue);
    });

    test('同书重复启动返回已在跑的任务，不并发跑第二份', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final MangaOcrRunningJob a = registry.start(
        job: first.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
      );
      final MangaOcrRunningJob b = registry.start(
        job: second.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
      );
      expect(b, same(a));
      expect(
        second.controller.hasListener,
        isFalse,
        reason: '第二份根本不该被订阅（订阅即启动）',
      );
      await registry.cancelAll();
      expect(first.cancelled, isTrue);
    });

    test(
      'changes / queuedDirectories：入队、轮到、结束都发信号，排队目录按序可查（BUG-2481）',
      () async {
        final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
        int changes = 0;
        final StreamSubscription<void> watch = registry.changes.listen(
          (_) => changes++,
        );
        final _FakeSource first = _FakeSource();
        final _FakeSource second = _FakeSource();
        final String dirA = p.join(tmp.path, 'a');
        final String dirB = p.join(tmp.path, 'b');

        final Future<MangaOcrRunningJob?> startedA = registry.enqueue(
          job: first.job('book', dirA),
          mangaJsonPath: mangaJsonPath,
        );
        final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
          job: second.job('book', dirB),
          mangaJsonPath: mangaJsonPath,
        );
        await startedA;
        await Future<void>.delayed(Duration.zero);
        // A 在跑、B 排队：排队目录只有 B。
        expect(registry.running('book')!.job.managedDirectory, dirA);
        expect(registry.queuedDirectories('book'), <String>[dirB]);
        expect(changes, greaterThan(0));
        final int beforeEnd = changes;

        // A 结束 → B 轮到：排队清空、running 换成 B、又有信号。
        await first.controller.close();
        await startedB;
        await Future<void>.delayed(Duration.zero);
        expect(registry.running('book')!.job.managedDirectory, dirB);
        expect(registry.queuedDirectories('book'), isEmpty);
        expect(changes, greaterThan(beforeEnd));

        await registry.cancelAll();
        await watch.cancel();
      },
    );

    test('cancel(bookKey) 连排队的一起放弃：A 停后 B 不启动、enqueue 以 null 完成', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      final String dirB = p.join(tmp.path, 'b');
      final Future<MangaOcrRunningJob?> startedA = registry.enqueue(
        job: first.job('book', dirA),
        mangaJsonPath: mangaJsonPath,
      );
      final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
        job: second.job('book', dirB),
        mangaJsonPath: mangaJsonPath,
      );
      expect(await startedA, isNotNull);
      expect(registry.queuedDirectories('book'), <String>[dirB]);

      await registry.cancel('book');
      expect(first.cancelled, isTrue);
      expect(registry.queuedDirectories('book'), isEmpty);
      expect(await startedB, isNull, reason: '排队者被放弃，不该启动');
      await Future<void>.delayed(Duration.zero);
      expect(registry.running('book'), isNull);
      expect(second.controller.hasListener, isFalse, reason: '订阅即启动：B 根本不该被订阅');
      // 另一本书不受影响；同书再 enqueue 仍能正常启动。
      final _FakeSource third = _FakeSource();
      final MangaOcrRunningJob? c = await registry.enqueue(
        job: third.job('book', dirA),
        mangaJsonPath: mangaJsonPath,
      );
      expect(c, isNotNull);
      await registry.cancelAll();
    });

    test('cancelAll 整体拆栈也放弃排队者：运行中的停掉后排队的不启动', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      final String dirB = p.join(tmp.path, 'b');
      final Future<MangaOcrRunningJob?> startedA = registry.enqueue(
        job: first.job('book', dirA),
        mangaJsonPath: mangaJsonPath,
      );
      final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
        job: second.job('book', dirB),
        mangaJsonPath: mangaJsonPath,
      );
      expect(await startedA, isNotNull);
      expect(registry.queuedDirectories('book'), <String>[dirB]);

      await registry.cancelAll();
      expect(first.cancelled, isTrue);
      expect(registry.entries(), isEmpty);
      expect(await startedB, isNull, reason: '拆栈后排队者不该启动');
      await Future<void>.delayed(Duration.zero);
      expect(registry.running('book'), isNull);
      expect(second.controller.hasListener, isFalse, reason: '订阅即启动：B 根本不该被订阅');
    });

    test('跨书全局名额：上限 1 时第二本书等第一本结束才启动，等名额期间算排队中', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry(
        maxConcurrentJobs: () => 1,
      );
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      final String dirB = p.join(tmp.path, 'b');
      final Future<MangaOcrRunningJob?> startedA = registry.enqueue(
        job: first.job('book-a', dirA),
        mangaJsonPath: mangaJsonPath,
      );
      final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
        job: second.job('book-b', dirB),
        mangaJsonPath: mangaJsonPath,
      );
      expect(await startedA, isNotNull);
      await Future<void>.delayed(Duration.zero);
      expect(registry.running('book-b'), isNull, reason: '名额被 A 占着');
      expect(second.controller.hasListener, isFalse, reason: '订阅即启动');
      expect(registry.queuedDirectories('book-b'), <String>[dirB]);

      await first.controller.close();
      expect(await startedB, isNotNull);
      expect(registry.running('book-b')!.job.managedDirectory, dirB);
      await registry.cancelAll();
    });

    group('BUG-4705：系统 OCR 报 model_unavailable 后放弃同引擎排队任务', () {
      const SystemOcrUnavailableException modelUnavailable =
          SystemOcrUnavailableException(kSystemOcrModelUnavailableReason);

      Future<_QueuedUp> queueUp(MangaOcrEngineId firstEngine) async {
        final MangaOcrJobRegistry registry = MangaOcrJobRegistry(
          maxConcurrentJobs: () => 1,
        );
        final _FakeSource first = _FakeSource();
        final String dirB = p.join(tmp.path, 'b');
        final String dirC = p.join(tmp.path, 'c');
        final Future<MangaOcrRunningJob?> startedA = registry.enqueue(
          job: first.job('book-a', p.join(tmp.path, 'a'), engine: firstEngine),
          mangaJsonPath: mangaJsonPath,
        );
        // 同书下一卷 / 另一本书 / 另一引擎，全排在 A 后面。
        final Future<MangaOcrRunningJob?> sameBook = registry.enqueue(
          job: _FakeSource().job(
            'book-a',
            dirB,
            engine: MangaOcrEngineId.systemOcr,
          ),
          mangaJsonPath: mangaJsonPath,
        );
        final Future<MangaOcrRunningJob?> otherBook = registry.enqueue(
          job: _FakeSource().job(
            'book-c',
            dirC,
            engine: MangaOcrEngineId.systemOcr,
          ),
          mangaJsonPath: mangaJsonPath,
        );
        final Future<MangaOcrRunningJob?> otherEngine = registry.enqueue(
          job: _FakeSource().job(
            'book-d',
            p.join(tmp.path, 'd'),
            engine: MangaOcrEngineId.localOnnx,
          ),
          mangaJsonPath: mangaJsonPath,
        );
        final MangaOcrRunningJob? a = await startedA;
        expect(a, isNotNull);
        a!.events.listen((_) {}, onError: (Object _) {});
        return (
          registry: registry,
          first: first,
          sameBook: sameBook,
          otherBook: otherBook,
          otherEngine: otherEngine,
          dirB: dirB,
          dirC: dirC,
        );
      }

      test('同引擎排队的（同书 / 别的书）都不启动，别的引擎照常排到', () async {
        final _QueuedUp q = await queueUp(MangaOcrEngineId.systemOcr);
        q.first.controller.addError(modelUnavailable);

        // 名额顺序：book-c、book-d 先等名额，同书的 B 排在 A 的链尾之后。A 失败后
        // C 已被摘（拿到名额即放弃、把名额让给 D），D 照常启动。
        expect(await q.otherBook, isNull);
        expect(await q.otherEngine, isNotNull);
        expect(q.registry.queuedDirectories('book-a'), isEmpty);
        expect(q.registry.queuedDirectories('book-c'), isEmpty);
        expect(q.registry.running('book-a'), isNull);
        expect(q.registry.running('book-c'), isNull);
        expect(q.registry.running('book-d'), isNotNull);
        // B 被摘后仍要等到一个名额才落定：D 停掉、名额回来，它以 null 结束、不启动。
        await q.registry.cancel('book-d');
        expect(await q.sameBook, isNull);
        expect(q.registry.running('book-a'), isNull);
        await q.registry.cancelAll();
      });

      test('其它失败不连坐：排队的照常启动 / 留在队里', () async {
        final _QueuedUp q = await queueUp(MangaOcrEngineId.systemOcr);
        q.first.controller.addError(StateError('one bad page'));

        final MangaOcrRunningJob? next = await q.otherBook;
        expect(next, isNotNull, reason: '名额轮到的 C 照常启动');
        expect(next!.job.managedDirectory, q.dirC);
        expect(q.registry.queuedDirectories('book-a'), <String>[q.dirB]);
        await q.registry.cancelAll();
      });

      test('别的引擎借同一原因码（本机模型未下载）不算：系统 OCR 排队任务不动', () async {
        final _QueuedUp q = await queueUp(MangaOcrEngineId.localOnnx);
        q.first.controller.addError(modelUnavailable);

        expect(await q.otherBook, isNotNull);
        expect(q.registry.queuedDirectories('book-a'), <String>[q.dirB]);
        await q.registry.cancelAll();
      });
    });

    test('等名额期间被 cancel 的书不启动，名额顺延给下一本', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry(
        maxConcurrentJobs: () => 1,
      );
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final _FakeSource third = _FakeSource();
      final Future<MangaOcrRunningJob?> startedA = registry.enqueue(
        job: first.job('book-a', p.join(tmp.path, 'a')),
        mangaJsonPath: mangaJsonPath,
      );
      final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
        job: second.job('book-b', p.join(tmp.path, 'b')),
        mangaJsonPath: mangaJsonPath,
      );
      final Future<MangaOcrRunningJob?> startedC = registry.enqueue(
        job: third.job('book-c', p.join(tmp.path, 'c')),
        mangaJsonPath: mangaJsonPath,
      );
      expect(await startedA, isNotNull);
      await registry.cancel('book-b');
      await first.controller.close();
      expect(await startedB, isNull);
      expect(second.controller.hasListener, isFalse);
      expect(await startedC, isNotNull, reason: 'B 放弃后名额必须顺延，不能卡死');
      await registry.cancelAll();
    });

    test('并发从 1 调到 3：原任务未结束也立即启动两个排队任务', () async {
      int limit = 1;
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry(
        maxConcurrentJobs: () => limit,
      );
      final List<_FakeSource> sources = List<_FakeSource>.generate(
        4,
        (int _) => _FakeSource(),
      );
      final List<Future<MangaOcrRunningJob?>> started =
          <Future<MangaOcrRunningJob?>>[
            for (int i = 0; i < sources.length; i++)
              registry.enqueue(
                job: sources[i].job('book-$i', p.join(tmp.path, '$i')),
                mangaJsonPath: mangaJsonPath,
              ),
          ];
      final MangaOcrRunningJob first = (await started[0])!;
      await Future<void>.delayed(Duration.zero);
      expect(
        sources.skip(1).every((_FakeSource s) => !s.controller.hasListener),
        isTrue,
      );

      limit = 3;
      registry.refreshConcurrencyLimit();
      expect(await started[1], isNotNull);
      expect(await started[2], isNotNull);
      expect(first.isEnded, isFalse, reason: '扩容不得靠先结束原任务来放行');
      expect(sources[0].cancelled, isFalse);
      expect(registry.all, hasLength(3));
      expect(sources[3].controller.hasListener, isFalse);

      await sources[0].controller.close();
      expect(await started[3], isNotNull);
      for (final _FakeSource source in sources.skip(1)) {
        await source.controller.close();
      }
      await registry.cancelAll();
    });

    test('并发从 3 调到 1：保留已运行任务，归还足够名额后才启动后续任务', () async {
      int limit = 3;
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry(
        maxConcurrentJobs: () => limit,
      );
      final List<_FakeSource> sources = List<_FakeSource>.generate(
        5,
        (int _) => _FakeSource(),
      );
      final List<Future<MangaOcrRunningJob?>> started =
          <Future<MangaOcrRunningJob?>>[
            for (int i = 0; i < sources.length; i++)
              registry.enqueue(
                job: sources[i].job('book-$i', p.join(tmp.path, '$i')),
                mangaJsonPath: mangaJsonPath,
              ),
          ];
      final List<MangaOcrRunningJob> running = <MangaOcrRunningJob>[
        for (int i = 0; i < 3; i++) (await started[i])!,
      ];

      limit = 1;
      registry.refreshConcurrencyLimit();
      expect(running.every((MangaOcrRunningJob job) => !job.isEnded), isTrue);
      expect(sources.take(3).every((_FakeSource s) => !s.cancelled), isTrue);
      expect(registry.all, hasLength(3));

      for (int i = 0; i < 2; i++) {
        await sources[i].controller.close();
        await running[i].whenEnded;
        await Future<void>.delayed(Duration.zero);
        expect(
          sources[3].controller.hasListener,
          isFalse,
          reason: '缩容后仍有运行任务时，不得用旧上限启动第四本书',
        );
        expect(sources[4].controller.hasListener, isFalse);
      }
      await sources[2].controller.close();
      expect(await started[3], isNotNull);
      expect(
        sources[4].controller.hasListener,
        isFalse,
        reason: '归还全部旧名额后也只应按新上限启动一本',
      );
      await sources[3].controller.close();
      expect(await started[4], isNotNull);
      await sources[4].controller.close();
      await registry.cancelAll();
    });

    test('不给上限（默认）：两本书同时跑', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      expect(
        await registry.enqueue(
          job: first.job('book-a', p.join(tmp.path, 'a')),
          mangaJsonPath: mangaJsonPath,
        ),
        isNotNull,
      );
      expect(
        await registry.enqueue(
          job: second.job('book-b', p.join(tmp.path, 'b')),
          mangaJsonPath: mangaJsonPath,
        ),
        isNotNull,
      );
      await registry.cancelAll();
    });
  });

  group('暂停 / 继续（OCR 任务管理页，反馈 iuv4-jWC8S）', () {
    test('暂停排队中的任务：摘出队列不启动，原任务原样留着；继续后照常排到并启动', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      final String dirB = p.join(tmp.path, 'b');
      expect(
        await registry.enqueue(
          job: first.job('book', dirA),
          mangaJsonPath: mangaJsonPath,
        ),
        isNotNull,
      );
      final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
        job: second.job('book', dirB, title: 'Ch 2'),
        mangaJsonPath: mangaJsonPath,
      );

      expect(await registry.pause('book', dirB), isTrue);
      expect(registry.queuedDirectories('book'), isEmpty);
      final MangaOcrJobEntry paused = registry.entries().singleWhere(
        (MangaOcrJobEntry e) => e.status == MangaOcrJobStatus.paused,
      );
      expect(paused.directory, dirB);
      expect(paused.title, 'Ch 2');
      expect(paused.canPause, isFalse);

      await first.controller.close();
      expect(await startedB, isNull, reason: '暂停的排队者轮到时不启动');
      await Future<void>.delayed(Duration.zero);
      expect(second.controller.hasListener, isFalse, reason: '订阅即启动');

      expect(registry.resume('book', dirB), isTrue);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(registry.running('book')?.job.managedDirectory, dirB);
      expect(second.controller.hasListener, isTrue, reason: '继续用的是原任务');
      expect(
        registry.entries().where(
          (MangaOcrJobEntry e) => e.status == MangaOcrJobStatus.paused,
        ),
        isEmpty,
      );
      await registry.cancelAll();
    });

    test('暂停运行中的任务：真停底层流、释放名额给下一个；继续用重建的新任务', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry(
        maxConcurrentJobs: () => 1,
      );
      final _FakeSource first = _FakeSource();
      final _FakeSource rebuilt = _FakeSource();
      final _FakeSource other = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      final String dirB = p.join(tmp.path, 'b');
      int rebuilds = 0;
      final MangaOcrRunningJob? a = await registry.enqueue(
        job: first.job(
          'book-a',
          dirA,
          resume: () {
            rebuilds += 1;
            return rebuilt.job('book-a', dirA);
          },
        ),
        mangaJsonPath: mangaJsonPath,
      );
      expect(a, isNotNull);
      final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
        job: other.job('book-b', dirB),
        mangaJsonPath: mangaJsonPath,
      );
      first.controller.add(_progress(3, 10));
      await Future<void>.delayed(Duration.zero);
      expect(
        registry.entries().first.canPause,
        isTrue,
        reason: '有重建口的运行中任务可暂停',
      );

      expect(await registry.pause('book-a', dirA), isTrue);
      expect(first.cancelled, isTrue, reason: '暂停 = 真停执行器（逐页缓存保留）');
      expect(rebuilds, 0, reason: '重建推迟到继续时：暂停期间改的偏好要在继续时生效');
      expect(registry.running('book-a'), isNull);
      expect(await startedB, isNotNull, reason: '名额让给排队的下一本');
      final MangaOcrJobEntry paused = registry.entries().singleWhere(
        (MangaOcrJobEntry e) => e.status == MangaOcrJobStatus.paused,
      );
      expect(paused.lastEvent?.pagesDone, 3, reason: '暂停那一刻的进度快照');
      expect(rebuilt.controller.hasListener, isFalse);

      expect(registry.resume('book-a', dirA), isTrue);
      expect(rebuilds, 1);
      await Future<void>.delayed(Duration.zero);
      expect(rebuilt.controller.hasListener, isFalse, reason: '名额被 B 占着');
      await other.controller.close();
      for (int i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(registry.running('book-a')?.job.managedDirectory, dirA);
      expect(rebuilt.controller.hasListener, isTrue, reason: '继续跑的是重建的任务');
      await registry.cancelAll();
    });

    test('没有重建口的运行中任务不能暂停', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
      );
      expect(registry.entries().single.canPause, isFalse);
      expect(await registry.pause('book', tmp.path), isFalse);
      expect(source.cancelled, isFalse);
      expect(registry.running('book'), isNotNull);
      await registry.cancelAll();
    });

    test('批量暂停先摘排队的再停运行中的：停掉 A 不会放出同批的 B', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      final String dirB = p.join(tmp.path, 'b');
      await registry.enqueue(
        job: first.job(
          'book',
          dirA,
          resume: () => _FakeSource().job('book', dirA),
        ),
        mangaJsonPath: mangaJsonPath,
      );
      final Future<MangaOcrRunningJob?> startedB = registry.enqueue(
        job: second.job('book', dirB),
        mangaJsonPath: mangaJsonPath,
      );

      final int paused = await registry.pauseAll(<MangaOcrJobRef>[
        (bookKey: 'book', directory: dirA),
        (bookKey: 'book', directory: dirB),
      ]);
      expect(paused, 2);
      expect(await startedB, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(second.controller.hasListener, isFalse);
      expect(registry.running('book'), isNull);
      expect(
        registry.entries().map((MangaOcrJobEntry e) => e.status),
        everyElement(MangaOcrJobStatus.paused),
      );

      expect(
        registry.resumeAll(<MangaOcrJobRef>[
          (bookKey: 'book', directory: dirA),
          (bookKey: 'book', directory: dirB),
        ]),
        2,
      );
      for (int i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(registry.running('book')?.job.managedDirectory, dirA);
      expect(registry.queuedDirectories('book'), <String>[dirB]);
      await registry.cancelAll();
    });

    test('别处重新排上同一目录：暂停项作废，不会出现两份', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      await registry.enqueue(
        job: first.job(
          'book',
          dirA,
          resume: () => _FakeSource().job('book', dirA),
        ),
        mangaJsonPath: mangaJsonPath,
      );
      expect(await registry.pause('book', dirA), isTrue);

      final _FakeSource again = _FakeSource();
      expect(
        await registry.enqueue(
          job: again.job('book', dirA),
          mangaJsonPath: mangaJsonPath,
        ),
        isNotNull,
      );
      expect(registry.entries(), hasLength(1));
      expect(registry.entries().single.status, MangaOcrJobStatus.running);
      expect(registry.resume('book', dirA), isFalse);
      await registry.cancelAll();
    });

    test('cancel(bookKey)（删书）连暂停项一起作废', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource first = _FakeSource();
      final _FakeSource second = _FakeSource();
      final String dirA = p.join(tmp.path, 'a');
      final String dirB = p.join(tmp.path, 'b');
      await registry.enqueue(
        job: first.job('book', dirA),
        mangaJsonPath: mangaJsonPath,
      );
      unawaited(
        registry.enqueue(
          job: second.job('book', dirB),
          mangaJsonPath: mangaJsonPath,
        ),
      );
      expect(await registry.pause('book', dirB), isTrue);
      int changes = 0;
      final StreamSubscription<void> watch = registry.changes.listen(
        (_) => changes += 1,
      );

      await registry.cancel('book');
      await Future<void>.delayed(Duration.zero);
      expect(registry.entries(), isEmpty);
      expect(registry.resume('book', dirB), isFalse);
      expect(changes, greaterThan(0));
      await watch.cancel();
    });
  });

  group('focusPage（读者翻页让任务改道）', () {
    test('转给任务的改道通道；任务结束后不再转发', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final MangaOcrPageFocus focus = MangaOcrPageFocus();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path, focus: focus),
        mangaJsonPath: mangaJsonPath,
      );
      running.focusPage('images/p4.jpg');
      expect(focus.take(), 'images/p4.jpg');

      await registry.cancel('book');
      running.focusPage('images/p6.jpg');
      expect(focus.take(), isNull);
    });

    test('不支持改道的任务（无通道）：focusPage 什么都不做', () async {
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final _FakeSource source = _FakeSource();
      final MangaOcrRunningJob running = registry.start(
        job: source.job('book', tmp.path),
        mangaJsonPath: mangaJsonPath,
      );
      running.focusPage('images/p2.jpg');
      await registry.cancelAll();
    });
  });

  group('resolveMangaOcrJobConcurrency（按设备自适应）', () {
    test('手动并发 1～4 覆盖桌面自动值，0 恢复按核数自动选择', () {
      for (int requested = 1; requested <= 4; requested++) {
        expect(
          resolveMangaOcrJobConcurrency(
            isMobile: false,
            lowMemoryMode: false,
            processors: 2,
            requestedTasks: requested,
          ),
          requested,
        );
      }
      expect(
        resolveMangaOcrJobConcurrency(
          isMobile: false,
          lowMemoryMode: false,
          processors: 16,
          requestedTasks: 0,
        ),
        2,
      );
    });

    test('显式选择 4 也不能越过手机和低内存模式的单任务限制', () {
      for (final (bool mobile, bool lowMemory) in <(bool, bool)>[
        (true, false),
        (false, true),
        (true, true),
      ]) {
        expect(
          resolveMangaOcrJobConcurrency(
            isMobile: mobile,
            lowMemoryMode: lowMemory,
            processors: 32,
            requestedTasks: 4,
          ),
          1,
        );
      }
    });

    test('手机与低内存模式只跑 1 卷', () {
      expect(
        resolveMangaOcrJobConcurrency(
          isMobile: true,
          lowMemoryMode: false,
          processors: 8,
        ),
        1,
      );
      expect(
        resolveMangaOcrJobConcurrency(
          isMobile: false,
          lowMemoryMode: true,
          processors: 16,
        ),
        1,
      );
    });

    test('桌面按核数给 1～2 卷', () {
      int desktop(int processors) => resolveMangaOcrJobConcurrency(
        isMobile: false,
        lowMemoryMode: false,
        processors: processors,
      );
      expect(desktop(2), 1);
      expect(desktop(4), 1);
      expect(desktop(8), 2);
      expect(desktop(32), 2);
    });

    test('手动档超过 4 时按本机上限收，不再写死 4', () {
      int manual(int requested, int maxTasks) => resolveMangaOcrJobConcurrency(
        isMobile: false,
        lowMemoryMode: false,
        processors: 16,
        requestedTasks: requested,
        maxTasks: maxTasks,
      );
      expect(manual(8, 8), 8);
      expect(manual(12, 8), 8, reason: '从核数更多的机器同步来的选择按本机上限收');
    });
  });

  group('mangaOcrMaxParallelTasks（按每任务线程数推导）', () {
    test('Windows 每任务 2 线程：上限 = 逻辑核 / 2，至少 4、至多硬顶', () {
      int windows(int processors) => mangaOcrMaxParallelTasks(
        processors: processors,
        threadsPerJob: ocrIntraOpNumThreads(
          platform: OcrPlatform.windows,
          processorCount: processors,
        ),
      );
      expect(windows(4), kMangaOcrMinSelectableTasks);
      expect(windows(8), 4);
      expect(windows(16), 8);
      expect(windows(24), 12);
      expect(windows(64), kMangaOcrMaxSelectableTasks);
    });

    test('ORT 默认吃满核的平台多开只会互抢，保持 4', () {
      for (final OcrPlatform platform in <OcrPlatform>[
        OcrPlatform.macos,
        OcrPlatform.linux,
      ]) {
        expect(
          mangaOcrMaxParallelTasks(
            processors: 32,
            threadsPerJob: ocrIntraOpNumThreads(
              platform: platform,
              processorCount: 32,
            ),
          ),
          kMangaOcrMinSelectableTasks,
        );
      }
    });
  });
}
