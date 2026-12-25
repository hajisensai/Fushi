import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi_engine/sync/fushi_screen_ocr_host.dart';
import 'package:image/image.dart' as img;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// 空闲计时由测试拨：[run] 里建的、时长为 [timeout] 的计时器不走真实时钟，[elapse] 才到点。
/// 机器再慢，两次请求之间也不会自己过期。
class _IdleClock {
  static const Duration timeout = Duration(minutes: 5);

  final List<_ManualTimer> _timers = <_ManualTimer>[];

  late final Zone _zone = Zone.current.fork(
    specification: ZoneSpecification(
      createTimer:
          (
            Zone self,
            ZoneDelegate parent,
            Zone zone,
            Duration duration,
            void Function() callback,
          ) {
            if (duration != timeout) {
              return parent.createTimer(zone, duration, callback);
            }
            final _ManualTimer timer = _ManualTimer(callback);
            _timers.add(timer);
            return timer;
          },
    ),
  );

  T run<T>(T Function() body) => _zone.run(body);

  /// 过了 [timeout]：还没取消的计时器全部到点，并等它们引起的收尾做完。
  Future<void> elapse() async {
    for (final _ManualTimer timer in List<_ManualTimer>.of(_timers)) {
      timer.fire();
    }
    await pumpEventQueue();
  }
}

class _ManualTimer implements Timer {
  _ManualTimer(this._callback);

  final void Function() _callback;

  @override
  bool isActive = true;

  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick = 1;
    _callback();
  }
}

/// 记录收到的文字图尺寸，按 [result] 回结果。
class _FakeSession implements MangaOcrPageSession, MangaOcrTextImageSession {
  _FakeSession(this.result);

  final OcrRecognition result;
  final List<(int, int)> sizes = <(int, int)>[];
  bool closed = false;

  /// 非 null 时识别挂在它上面，测试手动放行（模拟一次很慢的识别）。
  Completer<void>? gate;

  /// 开始识别时调。
  void Function()? onRecognize;

  @override
  Future<OcrRecognition> recognizeTextImage(
    Uint8List rgba, {
    required int width,
    required int height,
  }) async {
    expect(rgba.length, width * height * 4);
    sizes.add((width, height));
    onRecognize?.call();
    final Completer<void>? pending = gate;
    if (pending != null) await pending.future;
    if (closed) throw StateError('session closed while recognizing');
    return result;
  }

  @override
  Future<OcrPageResult> ocrPage(String relativeUrl) =>
      Future<OcrPageResult>.error(StateError('text images only'));

  @override
  Future<void> close() async => closed = true;
}

class _FakeService implements MangaOcrService, MangaOcrPageService {
  _FakeService(this.result, {this.ready = true});

  final OcrRecognition result;
  bool ready;
  final List<_FakeSession> sessions = <_FakeSession>[];
  final List<bool> textImagesOnlyFlags = <bool>[];

  /// 非 null 时 [modelStatus] 抛它（模型目录解析不了等）。
  Object? statusError;
  int statusCalls = 0;

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async {
    statusCalls++;
    final Object? error = statusError;
    // 测试替身：按调用方注入的对象原样抛出。
    // ignore: only_throw_errors
    if (error != null) throw error;
    return _status();
  }

  MangaOcrModelStatus _status() => MangaOcrModelStatus(
    detectorReady: ready,
    recognizerReady: ready,
    diskBytes: 0,
    totalBytes: 0,
  );

  @override
  Future<MangaOcrPageSession> openPageSession({
    required String imageDirPath,
    void Function(MangaOcrAcceleration acceleration)? onAcceleration,
    bool textImagesOnly = false,
  }) async {
    textImagesOnlyFlags.add(textImagesOnly);
    final _FakeSession session = _FakeSession(result);
    sessions.add(session);
    return session;
  }

  @override
  Future<String> resolveEngineSignature() => throw UnimplementedError();

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() => throw UnimplementedError();

  @override
  Future<int> deleteModels() => throw UnimplementedError();

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => throw UnimplementedError();
}

/// 外部引擎替身：记下收到的图，按 [blocked] / [error] 拒绝或失败，否则回 [page]。
class _FakeEngine implements ScreenOcrExternalEngine {
  _FakeEngine(this.page);

  final MokuroImage page;
  String? blocked;
  Object? error;
  final List<Uint8List> images = <Uint8List>[];

  @override
  String get id => 'googleLens';

  @override
  Future<String?> blockedReason() async => blocked;

  @override
  Future<MokuroImage> recognize(Uint8List image) async {
    images.add(image);
    // ignore: only_throw_errors
    if (error != null) throw error!;
    return page;
  }
}

/// Lens 形状：一段 = 一块，逐字区间按块内文字记。
final MokuroImage _lensPage = MokuroImage(
  url: 'screen',
  size: const MokuroSize(40, 20),
  blocks: <MokuroBlock>[
    MokuroBlock(
      rectangle: const MokuroRect.fromLTRB(2, 4, 22, 14),
      isVertical: false,
      fontSize: 10,
      zIndex: 0,
      lines: const <String>['誰も'],
      regions: const <MangaOcrTextRegion>[
        MangaOcrTextRegion(
          rectangle: MokuroRect.fromLTRB(2, 4, 12, 14),
          utf16Start: 0,
          utf16End: 1,
        ),
        MangaOcrTextRegion(
          rectangle: MokuroRect.fromLTRB(12, 4, 22, 14),
          utf16Start: 1,
          utf16End: 2,
        ),
        // 越界区间（坏数据）要丢掉，不能让对端切出错位的字。
        MangaOcrTextRegion(
          rectangle: MokuroRect.fromLTRB(0, 0, 1, 1),
          utf16Start: 1,
          utf16End: 9,
        ),
      ],
    ),
    MokuroBlock(
      rectangle: const MokuroRect.fromLTRB(0, 0, 1, 1),
      isVertical: false,
      fontSize: 1,
      zIndex: 1,
      lines: const <String>[' '],
    ),
  ],
);

OcrRect _rect(double l, double t, double r, double b) =>
    OcrRect(left: l, top: t, right: r, bottom: b);

/// 两行「ab」「cde」，逐字框按拼接后的文字记区间。
final OcrRecognition _twoLines = OcrRecognition(
  text: 'abcde',
  vertical: false,
  lines: const <String>['ab', 'cde'],
  lineBoxes: <OcrRect>[_rect(0, 0, 20, 10), _rect(0, 12, 30, 22)],
  glyphBoxes: <OcrGlyphBox>[
    OcrGlyphBox(start: 0, end: 1, rect: _rect(0, 0, 10, 10)),
    OcrGlyphBox(start: 1, end: 2, rect: _rect(10, 0, 20, 10)),
    OcrGlyphBox(start: 2, end: 3, rect: _rect(0, 12, 10, 22)),
    OcrGlyphBox(start: 3, end: 4, rect: _rect(10, 12, 20, 22)),
    OcrGlyphBox(start: 4, end: 5, rect: _rect(20, 12, 30, 22)),
  ],
);

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

shelf.Request _post(Uint8List body, {String query = ''}) => shelf.Request(
  'POST',
  Uri.parse('http://localhost$kScreenOcrPath$query'),
  body: body,
);

void main() {
  late Directory work;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('screen_ocr_test');
  });

  tearDown(() async {
    if (await work.exists()) await work.delete(recursive: true);
  });

  group('ScreenOcrRegion.tryParse', () {
    test('accepts x,y,w,h', () {
      final ScreenOcrRegion? r = ScreenOcrRegion.tryParse('10, 20,300,40');
      expect((r!.x, r.y, r.width, r.height), (10, 20, 300, 40));
      expect(r.fitsIn(310, 60), isTrue);
      expect(r.fitsIn(309, 60), isFalse);
    });

    test('rejects malformed or empty regions', () {
      for (final String bad in <String>[
        '',
        '1,2,3',
        '1,2,3,4,5',
        'a,2,3,4',
        '-1,0,5,5',
        '0,0,0,5',
      ]) {
        expect(ScreenOcrRegion.tryParse(bad), isNull, reason: bad);
      }
    });
  });

  group('screenOcrLines', () {
    test('splits glyph boxes per line with line-relative offsets', () {
      final List<ScreenOcrLine> lines = screenOcrLines(
        _twoLines,
        fallbackBox: _rect(0, 0, 100, 100),
        dx: 100,
        dy: 50,
      );
      expect(lines.map((ScreenOcrLine l) => l.text), <String>['ab', 'cde']);
      expect(lines[1].box.left, 100);
      expect(lines[1].box.top, 62);
      final List<OcrGlyphBox> second = lines[1].glyphs!;
      expect(second.map((OcrGlyphBox g) => (g.start, g.end)), <(int, int)>[
        (0, 1),
        (1, 2),
        (2, 3),
      ]);
      expect(second.last.rect.left, 120);
      expect(second.last.rect.top, 62);
    });

    test('whole-block text without line geometry becomes one line', () {
      final List<ScreenOcrLine> lines = screenOcrLines(
        const OcrRecognition(text: '縦書き', vertical: true),
        fallbackBox: _rect(0, 0, 40, 90),
      );
      expect(lines, hasLength(1));
      expect(lines.single.text, '縦書き');
      expect(lines.single.box.bottom, 90);
      expect(lines.single.glyphs, isNull);
    });

    test('empty recognition gives no lines', () {
      expect(
        screenOcrLines(
          const OcrRecognition(text: '', vertical: false),
          fallbackBox: _rect(0, 0, 1, 1),
        ),
        isEmpty,
      );
    });
  });

  group('screenOcrLinesFromMokuro', () {
    test('one line per block with shifted glyph boxes; blanks dropped', () {
      final List<ScreenOcrLine> lines = screenOcrLinesFromMokuro(
        _lensPage,
        dx: 100,
        dy: 50,
      );
      expect(lines.map((ScreenOcrLine l) => l.text), <String>['誰も']);
      expect((lines.single.box.left, lines.single.box.top), (102.0, 54.0));
      expect(
        lines.single.glyphs!.map((OcrGlyphBox g) => (g.start, g.end)),
        <(int, int)>[(0, 1), (1, 2)],
      );
      expect(lines.single.glyphs!.last.rect.left, 112);
    });
  });

  group('ScreenOcrHost with an external engine', () {
    test('uses the engine without local models and reports it', () async {
      final _FakeService local = _FakeService(_twoLines, ready: false);
      final _FakeEngine engine = _FakeEngine(_lensPage);
      final ScreenOcrHost host = ScreenOcrHost(
        service: local,
        workDir: work,
        externalEngine: () => engine,
      );
      addTearDown(host.dispose);

      expect(await host.isAvailable(), isTrue);
      final Uint8List frame = _png(64, 32);
      final shelf.Response res = await host.handle(_post(frame));
      expect(res.statusCode, 200);
      final Map<String, dynamic> json =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(json['engine'], 'googleLens');
      expect((json['width'], json['height']), (64, 32));
      expect(
        (json['lines'] as List<dynamic>).map(
          (dynamic l) => (l as Map<String, dynamic>)['text'],
        ),
        <String>['誰も'],
      );
      // Whole frame goes out as sent; the local models are never touched.
      expect(engine.images.single, frame);
      expect(local.sessions, isEmpty);
    });

    test('region sends a cropped PNG and shifts boxes back', () async {
      final _FakeEngine engine = _FakeEngine(_lensPage);
      final ScreenOcrHost host = ScreenOcrHost(
        service: _FakeService(_twoLines),
        workDir: work,
        externalEngine: () => engine,
      );
      addTearDown(host.dispose);

      final shelf.Response res = await host.handle(
        _post(_png(200, 100), query: '?region=50,60,40,30'),
      );
      expect(res.statusCode, 200);
      final img.Image? sent = img.decodePng(engine.images.single);
      expect((sent!.width, sent.height), (40, 30));
      final Map<String, dynamic> box =
          ((jsonDecode(await res.readAsString())
                          as Map<String, dynamic>)['lines']
                      as List<dynamic>)
                  .first['box']
              as Map<String, dynamic>;
      expect((box['left'], box['top']), (52.0, 64.0));
    });

    test('blocked engine answers 403 with the reason', () async {
      final _FakeEngine engine = _FakeEngine(_lensPage)
        ..blocked = 'lens_consent';
      final ScreenOcrHost host = ScreenOcrHost(
        service: _FakeService(_twoLines),
        workDir: work,
        externalEngine: () => engine,
      );
      addTearDown(host.dispose);

      final shelf.Response res = await host.handle(_post(_png(8, 8)));
      expect(res.statusCode, 403);
      expect(jsonDecode(await res.readAsString()), <String, dynamic>{
        'reason': 'lens_consent',
      });
      expect(engine.images, isEmpty);
    });

    test('engine failure answers 502 engine_failed', () async {
      final _FakeEngine engine = _FakeEngine(_lensPage)
        ..error = const SocketException('offline');
      final ScreenOcrHost host = ScreenOcrHost(
        service: _FakeService(_twoLines),
        workDir: work,
        externalEngine: () => engine,
      );
      addTearDown(host.dispose);

      final shelf.Response res = await host.handle(_post(_png(8, 8)));
      expect(res.statusCode, 502);
      expect(
        (jsonDecode(await res.readAsString())
            as Map<String, dynamic>)['reason'],
        'engine_failed',
      );
    });

    // 对方返回的 JSON 形状不对时解析抛的是 Error，不是 Exception。
    test('engine parse Error also answers 502 engine_failed', () async {
      final _FakeEngine engine = _FakeEngine(_lensPage)
        ..error = RangeError.index(3, <int>[]);
      final ScreenOcrHost host = ScreenOcrHost(
        service: _FakeService(_twoLines),
        workDir: work,
        externalEngine: () => engine,
      );
      addTearDown(host.dispose);

      final shelf.Response res = await host.handle(_post(_png(8, 8)));
      expect(res.statusCode, 502);
      expect(
        (jsonDecode(await res.readAsString())
            as Map<String, dynamic>)['reason'],
        'engine_failed',
      );
    });

    test('selector returning null falls back to local models', () async {
      final _FakeService local = _FakeService(_twoLines);
      final ScreenOcrHost host = ScreenOcrHost(
        service: local,
        workDir: work,
        externalEngine: () => null,
      );
      addTearDown(host.dispose);

      final shelf.Response res = await host.handle(_post(_png(8, 8)));
      expect(res.statusCode, 200);
      expect(
        (jsonDecode(await res.readAsString())
            as Map<String, dynamic>)['engine'],
        'local',
      );
      expect(local.sessions, hasLength(1));
    });
  });

  group('ScreenOcrHost.handle', () {
    test('returns lines and reuses one text-image session', () async {
      final _FakeService service = _FakeService(_twoLines);
      final ScreenOcrHost host = ScreenOcrHost(service: service, workDir: work);
      addTearDown(host.dispose);

      for (int i = 0; i < 2; i++) {
        final shelf.Response res = await host.handle(_post(_png(64, 32)));
        expect(res.statusCode, 200);
        final Map<String, dynamic> json =
            jsonDecode(await res.readAsString()) as Map<String, dynamic>;
        expect((json['width'], json['height']), (64, 32));
        final List<dynamic> lines = json['lines'] as List<dynamic>;
        expect(
          lines.map((dynamic l) => (l as Map<String, dynamic>)['text']),
          <String>['ab', 'cde'],
        );
        expect(
          ((lines[1] as Map<String, dynamic>)['glyphs'] as List).length,
          3,
        );
      }
      expect(service.sessions, hasLength(1));
      expect(service.textImagesOnlyFlags, <bool>[true]);
    });

    test('a JPEG with EXIF orientation is read upright', () async {
      final _FakeService service = _FakeService(_twoLines);
      final ScreenOcrHost host = ScreenOcrHost(service: service, workDir: work);
      addTearDown(host.dispose);

      final img.Image stored = img.Image(width: 64, height: 32);
      stored.exif.imageIfd.orientation = 6; // 顺时针 90°：摆正后 32×64。
      final Uint8List frame = img.encodeJpg(stored);

      final shelf.Response whole = await host.handle(_post(frame));
      expect(whole.statusCode, 200);
      final Map<String, dynamic> json =
          jsonDecode(await whole.readAsString()) as Map<String, dynamic>;
      expect((json['width'], json['height']), (32, 64));

      // 区域按摆正后的坐标系：y 可以到 64，x 不能超过 32。
      final shelf.Response inside = await host.handle(
        _post(frame, query: '?region=0,40,32,24'),
      );
      expect(inside.statusCode, 200);
      expect(service.sessions.single.sizes, <(int, int)>[(32, 64), (32, 24)]);
      final shelf.Response outside = await host.handle(
        _post(frame, query: '?region=40,0,24,32'),
      );
      expect(outside.statusCode, 400);
    });

    test('region crops the frame and shifts boxes back', () async {
      final _FakeService service = _FakeService(_twoLines);
      final ScreenOcrHost host = ScreenOcrHost(service: service, workDir: work);
      addTearDown(host.dispose);

      final shelf.Response res = await host.handle(
        _post(_png(200, 100), query: '?region=50,60,40,30'),
      );
      expect(res.statusCode, 200);
      expect(service.sessions.single.sizes.single, (40, 30));
      final Map<String, dynamic> json =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect((json['width'], json['height']), (200, 100));
      final Map<String, dynamic> box =
          ((json['lines'] as List<dynamic>).first
                  as Map<String, dynamic>)['box']
              as Map<String, dynamic>;
      expect((box['left'], box['top']), (50.0, 60.0));
    });

    test('rejects bad requests', () async {
      final ScreenOcrHost host = ScreenOcrHost(
        service: _FakeService(_twoLines),
        workDir: work,
      );
      addTearDown(host.dispose);

      expect(
        (await host.handle(
          shelf.Request('GET', Uri.parse('http://localhost$kScreenOcrPath')),
        )).statusCode,
        405,
      );
      expect((await host.handle(_post(Uint8List(0)))).statusCode, 400);
      expect(
        (await host.handle(
          _post(Uint8List.fromList(utf8.encode('not an image'))),
        )).statusCode,
        400,
      );
      expect(
        (await host.handle(
          _post(_png(20, 20), query: '?region=bad'),
        )).statusCode,
        400,
      );
      expect(
        (await host.handle(
          _post(_png(20, 20), query: '?region=10,10,20,20'),
        )).statusCode,
        400,
      );
    });

    test('503 while models are missing, then works once ready', () async {
      final _FakeService service = _FakeService(_twoLines, ready: false);
      final ScreenOcrHost host = ScreenOcrHost(service: service, workDir: work);
      addTearDown(host.dispose);

      expect(await host.isAvailable(), isFalse);
      expect((await host.handle(_post(_png(8, 8)))).statusCode, 503);
      expect(service.sessions, isEmpty);

      service.ready = true;
      expect(await host.isAvailable(), isTrue);
      expect((await host.handle(_post(_png(8, 8)))).statusCode, 200);
    });

    test(
      'a failing model probe reports unavailable instead of throwing',
      () async {
        final _FakeService service = _FakeService(_twoLines)
          ..statusError = StateError('enginePaths not installed');
        final ScreenOcrHost host = ScreenOcrHost(
          service: service,
          workDir: work,
        );
        addTearDown(host.dispose);

        // capabilities 探测：报不可用，不把异常抛进 /api/capabilities。
        expect(await host.isAvailable(), isFalse);
        // 真发帧时异常照旧上抛，由 server 记录并回 500。
        await expectLater(host.handle(_post(_png(8, 8))), throwsStateError);
        expect(service.sessions, isEmpty);
      },
    );

    test('checks models only when it has to open a session', () async {
      final _FakeService service = _FakeService(_twoLines);
      final ScreenOcrHost host = ScreenOcrHost(service: service, workDir: work);
      addTearDown(host.dispose);

      for (int i = 0; i < 3; i++) {
        expect((await host.handle(_post(_png(8, 8)))).statusCode, 200);
      }
      expect(service.statusCalls, 1);
      expect(service.sessions, hasLength(1));
    });

    test(
      'idle timeout never closes a session that is still recognizing',
      () async {
        final _FakeService service = _FakeService(_twoLines);
        final ScreenOcrHost host = ScreenOcrHost(
          service: service,
          workDir: work,
          idleTimeout: _IdleClock.timeout,
        );
        addTearDown(host.dispose);
        final _IdleClock idle = _IdleClock();

        expect(
          (await idle.run(() => host.handle(_post(_png(8, 8))))).statusCode,
          200,
        );
        final _FakeSession session = service.sessions.single;
        final Completer<void> gate = Completer<void>();
        final Completer<void> started = Completer<void>();
        session
          ..gate = gate
          ..onRecognize = started.complete;
        final Future<shelf.Response> slow = idle.run(
          () => host.handle(_post(_png(8, 8))),
        );
        await started.future;
        // 第一次请求留下的计时若还在，就会在这里到点、把会话关掉。
        await idle.elapse();
        expect(session.closed, isFalse);
        gate.complete();
        expect((await slow).statusCode, 200);
        expect(service.sessions, hasLength(1));
        // 最后一个请求结束后才开始计空闲。
        await idle.elapse();
        expect(session.closed, isTrue);
      },
    );

    test('closes the session when idle and on dispose', () async {
      final _FakeService service = _FakeService(_twoLines);
      final ScreenOcrHost host = ScreenOcrHost(
        service: service,
        workDir: work,
        idleTimeout: _IdleClock.timeout,
      );
      final _IdleClock idle = _IdleClock();

      await idle.run(() => host.handle(_post(_png(8, 8))));
      expect(service.sessions.single.closed, isFalse, reason: '还没到点');
      await idle.elapse();
      expect(service.sessions.single.closed, isTrue);

      await idle.run(() => host.handle(_post(_png(8, 8))));
      expect(service.sessions, hasLength(2));
      await host.dispose();
      expect(service.sessions.last.closed, isTrue);
      expect((await host.handle(_post(_png(8, 8)))).statusCode, 503);
    });
  });
}
