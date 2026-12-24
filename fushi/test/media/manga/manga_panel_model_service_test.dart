import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart'
    show GpuFallbackReason;
import 'package:fushi/src/media/manga/manga_panel_model_service.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';

import '../../helpers/engine_storage_sandbox.dart';
import '../../helpers/real_until.dart';

/// 把模型下载的 GET 改发到本机回环上的假服务器，其余成员不实现（下载只用到
/// `getUrl` 与 `close`）。
class _LoopbackClient implements HttpClient {
  _LoopbackClient(this._port);

  final int _port;
  final HttpClient _inner = HttpClient();
  bool closed = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) =>
      _inner.getUrl(Uri.parse('http://127.0.0.1:$_port/model.onnx'));

  @override
  void close({bool force = false}) {
    closed = true;
    _inner.close(force: force);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 只认会话的假工厂：[failGpuRunAt] = GPU 会话第几次 run（从 1 数）起开始失败。
class _FakeSessions implements OcrSessionFactory {
  _FakeSessions({
    this.failGpuCreate = false,
    this.failGpuRunAt,
    this.failCpu = false,
  });

  final bool failGpuCreate;
  final int? failGpuRunAt;
  final bool failCpu;
  final List<_FakeSession> sessions = <_FakeSession>[];

  /// 建 CPU 后备会话之前等它（测「建的过程中关掉」）。
  Future<void> Function()? beforeCpu;

  @override
  Future<OcrSession> createSession(
    String modelPath, {
    required List<OcrExecutionProvider> providers,
    void Function(OcrProviderResolution resolution)? onProviderResolved,
    int? intraOpNumThreads,
    Map<String, int>? freeDimensionOverrides,
  }) => createOcrSessionWithProviderFallback<OcrSession>(
    providers: providers,
    onResolved: onProviderResolved,
    create: (List<OcrExecutionProvider> effective) async {
      final OcrExecutionProvider first = effective.first;
      if (first == OcrExecutionProvider.cpu) {
        await beforeCpu?.call();
      } else if (failGpuCreate) {
        throw Exception('no cuda device');
      }
      final _FakeSession session = _FakeSession(
        first,
        failFrom: first == OcrExecutionProvider.cpu
            ? (failCpu ? 1 : null)
            : failGpuRunAt,
      );
      sessions.add(session);
      return session;
    },
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements OcrSession {
  _FakeSession(this.provider, {this.failFrom});

  final OcrExecutionProvider provider;
  final int? failFrom;
  final List<List<int>> shapes = <List<int>>[];
  int closes = 0;

  @override
  Future<Map<String, OcrTensor>> run(Map<String, OcrTensor> inputs) async {
    shapes.add(inputs['images']!.shape);
    if (failFrom != null && shapes.length >= failFrom!) {
      throw Exception('${provider.name} run failed');
    }
    return <String, OcrTensor>{};
  }

  @override
  Future<void> close() async => closes++;
}

void main() {
  group('downloadMangaPanelModel', () {
    useEngineStorageSandbox();

    late HttpServer server;
    late ModelAssetManager assets;
    final List<HttpResponse> held = <HttpResponse>[];

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      assets = ModelAssetManager();
    });
    tearDown(() async {
      for (final HttpResponse response in held) {
        unawaited(response.close().catchError((Object _) {}));
      }
      held.clear();
      await server.close(force: true);
    });

    Future<File> partFile() async =>
        File('${(await mangaPanelModelFile()).path}.part');

    test('a body that stalls ends with a timeout, closes the client and leaves '
        'no .part', () async {
      // 发出响应头和一块数据后不再写、也不关：旧实现的 await for 会永远等下去。
      server.listen((HttpRequest request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..bufferOutput = false
          ..add(List<int>.filled(4096, 7));
        await request.response.flush();
        held.add(request.response);
      });
      late _LoopbackClient client;
      final List<int> progress = <int>[];
      Object? error;
      try {
        await for (final int received in downloadMangaPanelModel(
          clientFactory: () => client = _LoopbackClient(server.port),
          stallTimeout: const Duration(milliseconds: 300),
          assets: assets,
        )) {
          progress.add(received);
        }
      } on Object catch (e) {
        error = e;
      }
      expect(error, isA<TimeoutException>());
      expect(progress, isNotEmpty, reason: 'the first chunk did arrive');
      expect(client.closed, isTrue);
      expect((await partFile()).existsSync(), isFalse);
      expect((await mangaPanelModelFile()).existsSync(), isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));

    // 离开页面（监听方取消订阅）不停下载：下载归进程，回到页面接得回来。
    test('a listener leaving does not stop the download; it can be attached '
        'again', () async {
      int requests = 0;
      server.listen((HttpRequest request) async {
        requests++;
        request.response
          ..statusCode = HttpStatus.ok
          ..bufferOutput = false
          ..add(List<int>.filled(4096, 7));
        await request.response.flush();
        held.add(request.response);
      });
      final Completer<void> firstChunk = Completer<void>();
      final StreamSubscription<int> page =
          downloadMangaPanelModel(
            clientFactory: () => _LoopbackClient(server.port),
            stallTimeout: const Duration(seconds: 20),
            assets: assets,
          ).listen((int _) {
            if (!firstChunk.isCompleted) firstChunk.complete();
          }, onError: (Object _) {});
      await firstChunk.future;
      await page.cancel();
      expect(assets.isInstalling(kMangaPanelModelAssetId), isTrue);
      final Stream<int>? again = attachMangaPanelModelDownload(assets: assets);
      expect(again, isNotNull);
      expect(await again!.first, 4096);
      expect(requests, 1);
      await cancelMangaPanelModelDownload(assets: assets);
    }, timeout: const Timeout(Duration(seconds: 30)));

    // 路线图 #3722 c12 遗留：设置页、高级制卡、制卡对话框三个入口共用一个 `.part`，
    // 旧实现每调一次各起一次下载，往同一个暂存文件交错写。
    test('a second caller joins the running download instead of starting '
        'another', () async {
      int requests = 0;
      server.listen((HttpRequest request) async {
        requests++;
        request.response
          ..statusCode = HttpStatus.ok
          ..bufferOutput = false
          ..add(List<int>.filled(4096, 7));
        await request.response.flush();
        held.add(request.response);
      });
      final List<int> firstProgress = <int>[];
      final Completer<void> firstChunk = Completer<void>();
      Object? firstError;
      final Future<void> first =
          downloadMangaPanelModel(
                clientFactory: () => _LoopbackClient(server.port),
                stallTimeout: const Duration(milliseconds: 500),
                assets: assets,
              )
              .forEach((int received) {
                firstProgress.add(received);
                if (!firstChunk.isCompleted) firstChunk.complete();
              })
              .catchError((Object e) => firstError = e);
      await firstChunk.future;

      final List<int> secondProgress = <int>[];
      Object? secondError;
      await downloadMangaPanelModel(
        clientFactory: () => _LoopbackClient(server.port),
        assets: assets,
      ).forEach(secondProgress.add).catchError((Object e) => secondError = e);
      await first;

      expect(requests, 1, reason: 'only one GET for both callers');
      expect(secondProgress, isNotEmpty, reason: 'joins with current progress');
      expect(secondProgress.first, firstProgress.last);
      expect(firstError, isA<TimeoutException>());
      expect(secondError, isA<TimeoutException>());
      expect((await partFile()).existsSync(), isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));

    // 取消后马上再点下载，新那次不能在旧那次清理完之前就开写同一个 `.part`
    // （否则旧那次的清理删掉新那次正在写的暂存文件）；也不能挂到那份注定以取消
    // 结束的下载上白白收到「已取消」。
    test('a download started right after a cancel waits for the cancelled '
        'one to clean up its .part', () async {
      final File part = await partFile();
      final List<bool> partExistedAtRequest = <bool>[];
      server.listen((HttpRequest request) async {
        partExistedAtRequest.add(part.existsSync());
        request.response
          ..statusCode = HttpStatus.ok
          ..bufferOutput = false
          ..add(List<int>.filled(4096, 7));
        await request.response.flush();
        held.add(request.response);
      });
      final Completer<void> firstChunk = Completer<void>();
      Object? firstError;
      downloadMangaPanelModel(
        clientFactory: () => _LoopbackClient(server.port),
        // 首次下载由取消结束；不能让模拟的停顿超时抢在文件创建前触发。
        stallTimeout: const Duration(seconds: 20),
        assets: assets,
      ).listen((int _) {
        if (!firstChunk.isCompleted) firstChunk.complete();
      }, onError: (Object e) => firstError = e);
      await firstChunk.future;
      // sink.add 后的进度只表示收到数据，openWrite 可能还没有创建文件。
      await untilReal(part.existsSync, what: '首个下载创建 .part 后才取消');
      expect(part.existsSync(), isTrue, reason: 'the first one is writing');
      final Future<void> cancelled = cancelMangaPanelModelDownload(
        assets: assets,
      );

      Object? secondError;
      await downloadMangaPanelModel(
        clientFactory: () => _LoopbackClient(server.port),
        stallTimeout: const Duration(milliseconds: 300),
        assets: assets,
      ).forEach((int _) {}).catchError((Object e) => secondError = e);
      await cancelled;
      expect(firstError, isA<ModelAssetCancelled>());

      expect(partExistedAtRequest, <bool>[false, false]);
      expect(secondError, isA<TimeoutException>());
      expect(part.existsSync(), isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));

    // 拍板台 design-nmv-fyi-tail ⑤：取消时强关旧连接。以前卡在等数据的下载体要等到下一块
    // 或一个停顿超时（生产 30 秒）才退出，取消后马上重下的那次一直排在它后面。
    test('cancelling a stalled download force-closes its connection and '
        'finishes cleanup right away, not after the stall timeout', () async {
      final File part = await partFile();
      server.listen((HttpRequest request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..bufferOutput = false
          ..add(List<int>.filled(4096, 7));
        await request.response.flush();
        held.add(request.response);
      });
      late _LoopbackClient client;
      final Completer<void> firstChunk = Completer<void>();
      downloadMangaPanelModel(
        clientFactory: () => client = _LoopbackClient(server.port),
        stallTimeout: const Duration(seconds: 20),
        assets: assets,
      ).listen((int _) {
        if (!firstChunk.isCompleted) firstChunk.complete();
      }, onError: (Object _) {});
      await firstChunk.future;
      // sink.add 后的进度只表示收到数据，openWrite 可能还没有创建文件。
      await untilReal(part.existsSync, what: '首个下载创建 .part 后才取消');
      expect(part.existsSync(), isTrue);

      final Stopwatch watch = Stopwatch()..start();
      await cancelMangaPanelModelDownload(assets: assets);
      watch.stop();
      expect(assets.isInstalling(kMangaPanelModelAssetId), isFalse);

      expect(client.closed, isTrue);
      expect(
        part.existsSync(),
        isFalse,
        reason: 'cleanup ran before cancel returned',
      );
      expect(
        watch.elapsed,
        lessThan(const Duration(seconds: 5)),
        reason: 'cancel must not wait for the 20 s stall timeout',
      );
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a body that fails validation leaves no .part', () async {
      server.listen((HttpRequest request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..add(<int>[1, 2, 3]);
        await request.response.close();
      });
      await expectLater(
        downloadMangaPanelModel(
          clientFactory: () => _LoopbackClient(server.port),
          assets: assets,
        ).drain<void>(),
        throwsA(isA<StateError>()),
      );
      expect((await partFile()).existsSync(), isFalse);
      expect((await mangaPanelModelFile()).existsSync(), isFalse);
    });
  });

  group('selectMangaPanelProviders', () {
    test('Windows CUDA 可用时优先 CUDA + CPU 兜底', () {
      final picked = selectMangaPanelProviders(
        isWindows: true,
        isLinux: false,
        available: const <OcrExecutionProvider>{
          OcrExecutionProvider.cuda,
          OcrExecutionProvider.directml,
        },
      );
      expect(picked.providers, const <OcrExecutionProvider>[
        OcrExecutionProvider.cuda,
        OcrExecutionProvider.cpu,
      ]);
      expect(picked.cpuReason, isNull);
    });

    test('Windows 只有 DirectML：有意留 CPU 并标明原因（建会话会卡住 UI isolate）', () {
      final picked = selectMangaPanelProviders(
        isWindows: true,
        isLinux: false,
        available: const <OcrExecutionProvider>{OcrExecutionProvider.directml},
      );
      expect(picked.providers, const <OcrExecutionProvider>[
        OcrExecutionProvider.cpu,
      ]);
      expect(picked.cpuReason, GpuFallbackReason.directMlNotUsed);
    });

    test('Linux 有 CUDA 走 CUDA；无 CUDA 与其他平台走 CPU 并标注 platformCpuOnly', () {
      final linuxCuda = selectMangaPanelProviders(
        isWindows: false,
        isLinux: true,
        available: const <OcrExecutionProvider>{OcrExecutionProvider.cuda},
      );
      expect(linuxCuda.providers, const <OcrExecutionProvider>[
        OcrExecutionProvider.cuda,
        OcrExecutionProvider.cpu,
      ]);
      expect(linuxCuda.cpuReason, isNull);

      final linuxCpu = selectMangaPanelProviders(
        isWindows: false,
        isLinux: true,
        available: const <OcrExecutionProvider>{},
      );
      expect(linuxCpu.providers, const <OcrExecutionProvider>[
        OcrExecutionProvider.cpu,
      ]);
      expect(linuxCpu.cpuReason, GpuFallbackReason.platformCpuOnly);

      final macos = selectMangaPanelProviders(
        isWindows: false,
        isLinux: false,
        available: const <OcrExecutionProvider>{OcrExecutionProvider.coreml},
      );
      expect(macos.providers, const <OcrExecutionProvider>[
        OcrExecutionProvider.cpu,
      ]);
      expect(macos.cpuReason, GpuFallbackReason.platformCpuOnly);
    });
  });

  group('openMangaPanelSession', () {
    const List<OcrExecutionProvider> cuda = <OcrExecutionProvider>[
      OcrExecutionProvider.cuda,
      OcrExecutionProvider.cpu,
    ];
    final Map<String, OcrTensor> page = <String, OcrTensor>{
      'images': OcrTensor.float32(Float32List(3), const <int>[1, 3, 1, 1]),
    };

    void expectCpu(String detail) {
      final MangaPanelBackendStatus status = mangaPanelBackendStatus.value!;
      expect(status.effective, OcrExecutionProvider.cpu);
      expect(status.fallbackReason, GpuFallbackReason.runtimeError);
      expect(status.detail, contains(detail));
    }

    test('CUDA 正常：空白页预跑一次，之后都在 GPU 上', () async {
      final _FakeSessions f = _FakeSessions();
      final OcrSession s = await openMangaPanelSession(f, 'm', providers: cuda);
      await s.run(page);
      expect(f.sessions.single.provider, OcrExecutionProvider.cuda);
      expect(f.sessions.single.shapes, <List<int>>[
        <int>[1, 3, 640, 640],
        <int>[1, 3, 1, 1],
      ]);
      expect(
        mangaPanelBackendStatus.value!.effective,
        OcrExecutionProvider.cuda,
      );
      await s.close();
      expect(f.sessions.single.closes, 1);
    });

    test('建会话就失败 / 预跑失败：换 CPU、关掉 GPU 会话、记原因', () async {
      final _FakeSessions create = _FakeSessions(failGpuCreate: true);
      await openMangaPanelSession(create, 'm', providers: cuda);
      expect(create.sessions.single.provider, OcrExecutionProvider.cpu);
      expect(create.sessions.single.shapes, isEmpty, reason: 'CPU 不预跑');
      expectCpu('no cuda device');

      final _FakeSessions warm = _FakeSessions(failGpuRunAt: 1);
      final OcrSession s = await openMangaPanelSession(
        warm,
        'm',
        providers: cuda,
      );
      expect(warm.sessions.map((_FakeSession s) => s.provider), cuda);
      expect(warm.sessions.first.closes, 1);
      expectCpu('cuda run failed');
      await s.run(page);
      expect(warm.sessions.first.shapes, hasLength(1), reason: '不再碰 GPU');
      await s.close();
      expect(warm.sessions.last.closes, 1);
    });

    test('翻到一半 GPU 才失败：那一页在 CPU 上重跑，之后都用 CPU', () async {
      final _FakeSessions f = _FakeSessions(failGpuRunAt: 3);
      final OcrSession s = await openMangaPanelSession(f, 'm', providers: cuda);
      await s.run(page);
      expect(f.sessions, hasLength(1));
      await s.run(page);
      await s.run(page);
      expect(f.sessions, hasLength(2));
      expect(f.sessions.first.closes, 1);
      expect(f.sessions.last.shapes, <List<int>>[
        <int>[1, 3, 1, 1],
        <int>[1, 3, 1, 1],
      ]);
      expectCpu('cuda run failed');
    });

    test('CPU 也跑不了：失败照抛，会话都关掉', () async {
      final _FakeSessions f = _FakeSessions(failGpuRunAt: 1, failCpu: true);
      await expectLater(
        openMangaPanelSession(f, 'm', providers: cuda),
        throwsA(isA<Exception>()),
      );
      expect(f.sessions.map((_FakeSession s) => s.closes), <int>[1, 1]);
    });

    test('换 CPU 的过程中关掉：新建的会话当场关，不泄漏', () async {
      final _FakeSessions f = _FakeSessions(failGpuRunAt: 2);
      final OcrSession s = await openMangaPanelSession(f, 'm', providers: cuda);
      f.beforeCpu = s.close;
      await expectLater(s.run(page), throwsA(isA<Exception>()));
      expect(f.sessions.map((_FakeSession s) => s.closes), <int>[1, 1]);
    });
  });
}
