import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart'
    show
        ComputeOnnxRuntime,
        GpuFallbackReason,
        NativeCudaLease,
        claimForNativeEngine;
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/reader/manga_upscale_controller.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show DownloadableModelFile, ModelDownloadEvent;
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';

/// 只有启用要用的那几个调用的假引擎；同配置不换代，与 native 一致。
class _FakeUpscaleEngine implements FushiComputeUpscale {
  final StreamController<FfcUpscaleEvent> controller =
      StreamController<FfcUpscaleEvent>.broadcast(sync: true);
  final List<FfcUpscaleBackend> configured = <FfcUpscaleBackend>[];
  int generation = 0;

  @override
  Stream<FfcUpscaleEvent> get events => controller.stream;
  @override
  NativeCallException? start({
    required String? ortPath,
    required String cacheDir,
    required int cacheBytes,
  }) => null;
  @override
  bool backendAvailable(FfcUpscaleBackend backend) => true;
  @override
  bool tierSupported(FfcUpscaleTier tier, FfcUpscaleBackend backend) =>
      tier == FfcUpscaleTier.light || backend != FfcUpscaleBackend.cpu;
  @override
  ({NativeCallException? failure, int generation}) configure({
    required FfcUpscaleTier tier,
    required FfcUpscaleBackend backend,
    required String? insideModel,
    required String outsideModel,
  }) {
    if (configured.isEmpty || configured.last != backend) generation++;
    configured.add(backend);
    return (failure: null, generation: generation);
  }

  @override
  String? takeLastError() => 'cuda: out of memory';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 低清页 AI 超分的 Dart 侧纯逻辑：偏好、值不值得做的阈值、缓存键 / 标签、模型清单、页图 URL。
void main() {
  test('aiUpscale preference defaults off and only accepts known tiers', () {
    expect(const MangaReaderPreferences().aiUpscale, 'off');
    expect(
      MangaReaderPreferences.fromJson(<String, Object?>{
        'aiUpscale': 'high',
      }).aiUpscale,
      'high',
    );
    expect(
      MangaReaderPreferences.fromJson(<String, Object?>{
        'aiUpscale': 'ultra',
      }).aiUpscale,
      'off',
    );
    expect(MangaUpscaleTier.fromPreference('off').engineTier, isNull);
    expect(
      MangaUpscaleTier.fromPreference('light').engineTier,
      FfcUpscaleTier.light,
    );
    expect(
      MangaUpscaleTier.fromPreference('high').engineTier,
      FfcUpscaleTier.high,
    );
  });

  test('pages already sharp enough for the display are skipped', () {
    expect(mangaUpscaleWanted(fitWidth: 1000, sourceWidth: 1000), isFalse);
    expect(mangaUpscaleWanted(fitWidth: 1099, sourceWidth: 1000), isFalse);
    expect(mangaUpscaleWanted(fitWidth: 1100, sourceWidth: 1000), isTrue);
    expect(mangaUpscaleWanted(fitWidth: 2000, sourceWidth: 0), isFalse);
  });

  test('tag and key change with tier, text boxes and model version', () {
    final Float32List none = Float32List(0);
    final Float32List boxes = Float32List.fromList(<double>[
      0.1,
      0.1,
      0.3,
      0.4,
    ]);
    final String light = mangaUpscaleTag(FfcUpscaleTier.light, none);
    final String high = mangaUpscaleTag(FfcUpscaleTier.high, none);
    final String lightBoxes = mangaUpscaleTag(FfcUpscaleTier.light, boxes);
    expect(<String>{light, high, lightBoxes}, hasLength(3));
    expect(light, 'l0');
    final String key = mangaUpscaleKey('abcd1234|001.jpg', lightBoxes);
    expect(key, startsWith('$kMangaUpscaleModelsVersion|'));
    expect(key, contains('abcd1234|001.jpg'));
    expect(key, isNot(mangaUpscaleKey('abcd1234|002.jpg', lightBoxes)));
  });

  test('model manifest pins release URLs, sizes and sha256', () {
    final (MangaUpscaleModelFile? lightIn, MangaUpscaleModelFile lightOut) =
        mangaUpscaleModelsFor(FfcUpscaleTier.light);
    expect(lightIn, isNull);
    expect(lightOut.fileName, 'ArtCNN_C4F32.onnx');
    final (MangaUpscaleModelFile? highIn, MangaUpscaleModelFile highOut) =
        mangaUpscaleModelsFor(FfcUpscaleTier.high);
    expect(highIn!.fileName, 'swin_unet_art_scale2x.onnx');
    expect(highOut.fileName, 'swin_unet_art_noise1_scale2x.onnx');
    for (final MangaUpscaleModelFile f in <MangaUpscaleModelFile>[
      lightOut,
      highIn,
      highOut,
    ]) {
      expect(
        f.url,
        'https://github.com/hajisensai/Fushi/releases/download/'
        'upscale-models-v1/${f.fileName}',
      );
      expect(f.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(f.expectedBytes, greaterThan(100000));
    }
  });

  test('page image URL carries the upscale tag only when given', () {
    final String plain = mangaImageUrl(
      'images/001.jpg',
      version: 3,
      scope: 'abcd',
    );
    expect(plain, isNot(contains('$kMangaUpscaleQueryParam=')));
    final String sr = mangaImageUrl(
      'images/001.jpg',
      version: 3,
      scope: 'abcd',
      upscaleTag: 'h2-1f',
    );
    expect(Uri.parse(sr).queryParameters[kMangaUpscaleQueryParam], 'h2-1f');
    expect(Uri.parse(sr).queryParameters['v'], '3');
  });

  group('model download verifies size and sha256', () {
    late HttpServer server;
    late Directory dir;
    final List<int> body = List<int>.generate(4096, (int i) => i % 251);
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('manga_upscale_models_');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest request) async {
        request.response.contentLength = body.length;
        request.response.add(body);
        await request.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
      dir.deleteSync(recursive: true);
    });

    List<String> local(DownloadableModelFile f) => <String>[
      'http://127.0.0.1:${server.port}/${f.fileName}',
    ];

    test('matching sha256 keeps the file', () async {
      final MangaUpscaleModelFile file = MangaUpscaleModelFile(
        fileName: 'm.onnx',
        expectedBytes: body.length,
        sha256: ffcSha256Bytes(body),
      );
      await ModelAssetManager()
          .ensure(
            MangaUpscaleModelAsset(dir: dir, file: file, urlCandidates: local),
          )
          .drain<void>()
          .timeout(const Duration(seconds: 30));
      expect(File(p.join(dir.path, 'm.onnx')).lengthSync(), body.length);
    });

    test('mismatching sha256 deletes the file and throws', () async {
      final MangaUpscaleModelFile file = MangaUpscaleModelFile(
        fileName: 'm.onnx',
        expectedBytes: body.length,
        sha256: '0' * 64,
      );
      await expectLater(
        ModelAssetManager()
            .ensure(
              MangaUpscaleModelAsset(
                dir: dir,
                file: file,
                urlCandidates: local,
              ),
            )
            .drain<void>()
            .timeout(const Duration(seconds: 30)),
        throwsStateError,
      );
      expect(File(p.join(dir.path, 'm.onnx')).existsSync(), isFalse);
    });
  });

  // HBK-AUDIT-006：模型加载失败归属发起加载的那一代引擎配置。换档后旧代迟到的失败（token = 旧代际）
  // 不能把本次启用的新档关掉；只有本代的失败才退回「不可用」。
  test(
    'a late model failure of an older engine generation keeps the active tier',
    () {
      final List<MangaUpscaleNotice> notices = <MangaUpscaleNotice>[];
      final MangaUpscaleController controller = MangaUpscaleController(
        requested: FfcUpscaleTier.high,
        onReady: (int _) {},
        onNotice: notices.add,
        service: MangaUpscaleService.forTesting(
          download: (Directory _, List<MangaUpscaleModelFile> _) =>
              const Stream<ModelDownloadEvent>.empty(),
        ),
      );
      controller.debugActivate(
        const MangaUpscaleActivation(
          tier: FfcUpscaleTier.high,
          backend: FfcUpscaleBackend.directMl,
          downgraded: false,
          generation: 7,
        ),
      );
      controller.handleEvent(
        const FfcUpscaleEvent(FfcUpscaleEventKind.modelsFailed, 6),
      );
      expect(controller.tier, FfcUpscaleTier.high);
      expect(notices, isEmpty);
      controller.handleEvent(
        const FfcUpscaleEvent(FfcUpscaleEventKind.modelsFailed, 7),
      );
      expect(controller.tier, isNull);
      expect(notices, <MangaUpscaleNotice>[MangaUpscaleNotice.unavailable]);
      controller.dispose();
    },
  );

  test(
    'ensureModels completes after the download and shares one in flight',
    () async {
      final Directory dir = Directory.systemTemp.createTempSync(
        'manga_upscale_ensure_',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      const MangaUpscaleModelFile file = MangaUpscaleModelFile(
        fileName: 'm.onnx',
        expectedBytes: 3,
        sha256: '',
      );
      int downloads = 0;
      int notices = 0;
      final MangaUpscaleService service = MangaUpscaleService.forTesting(
        assets: ModelAssetManager(),
        download: (Directory d, List<MangaUpscaleModelFile> files) async* {
          downloads++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          File(
            p.join(d.path, files.single.fileName),
          ).writeAsBytesSync(<int>[1, 2, 3]);
        },
      );
      // 回归：曾经 whenComplete 的回调返回被 await 的 Future 本身，下完也永远不返回。
      await Future.wait(<Future<void>>[
        service.ensureModels(dir, <MangaUpscaleModelFile>[
          file,
        ], onDownload: () => notices++),
        service.ensureModels(dir, <MangaUpscaleModelFile>[
          file,
        ], onDownload: () => notices++),
      ]).timeout(const Duration(seconds: 5));
      expect(downloads, 1);
      expect(notices, 2);
      // 已就绪：不再下载、不再提示。
      await service
          .ensureModels(dir, <MangaUpscaleModelFile>[
            file,
          ], onDownload: () => notices++)
          .timeout(const Duration(seconds: 5));
      expect(downloads, 1);
      expect(notices, 2);
    },
  );

  test(
    'backendFallback updates active/service status to CPU and emits cpuFallback notice for current generation only',
    () {
      final List<MangaUpscaleNotice> notices = <MangaUpscaleNotice>[];
      final MangaUpscaleService service = MangaUpscaleService.forTesting(
        download: (Directory _, List<MangaUpscaleModelFile> _) =>
            const Stream<ModelDownloadEvent>.empty(),
      );
      const MangaUpscaleActivation initial = MangaUpscaleActivation(
        tier: FfcUpscaleTier.light,
        backend: FfcUpscaleBackend.cuda,
        downgraded: false,
        generation: 9,
      );
      service.status.value = initial;
      final MangaUpscaleController controller = MangaUpscaleController(
        requested: FfcUpscaleTier.light,
        onReady: (int _) {},
        onNotice: notices.add,
        service: service,
      );
      controller.debugActivate(initial);

      // 旧代际的退回事件必须被忽略。
      controller.handleEvent(
        const FfcUpscaleEvent(FfcUpscaleEventKind.backendFallback, 8),
      );
      expect(controller.active!.backend, FfcUpscaleBackend.cuda);
      expect(service.status.value!.backend, FfcUpscaleBackend.cuda);
      expect(notices, isEmpty);

      // 本代际退回事件：active 与 service.status 同步转为 CPU，并通知用户。
      controller.handleEvent(
        const FfcUpscaleEvent(FfcUpscaleEventKind.backendFallback, 9),
      );
      expect(controller.tier, FfcUpscaleTier.light);
      expect(controller.active!.backend, FfcUpscaleBackend.cpu);
      expect(controller.active!.fallbackReason, GpuFallbackReason.runtimeError);
      expect(service.status.value!.backend, FfcUpscaleBackend.cpu);
      expect(
        service.status.value!.fallbackReason,
        GpuFallbackReason.runtimeError,
      );
      expect(notices, <MangaUpscaleNotice>[MangaUpscaleNotice.cpuFallback]);
      controller.dispose();
    },
  );

  group('MangaUpscaleService.activate with CUDA', () {
    late Directory root;
    late _FakeUpscaleEngine engine;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('manga_upscale_cuda_');
      AppPaths.debugDataRootReader = () async => root.path;
      engine = _FakeUpscaleEngine();
      final File model = File(
        p.join(
          AppStorageArea.mangaUpscaleModels.pathUnder(
            (await AppPaths.supportRootDirectory()).path,
          ),
          kMangaUpscaleModelsVersion,
          kMangaUpscaleArtCnn.fileName,
        ),
      )..createSync(recursive: true);
      model.writeAsBytesSync(Uint8List(kMangaUpscaleArtCnn.expectedBytes));
    });
    tearDown(() {
      AppPaths.debugDataRootReader = null;
      root.deleteSync(recursive: true);
    });

    MangaUpscaleService service(bool Function() acquire) {
      final NativeCudaLease lease = NativeCudaLease(acquire);
      return MangaUpscaleService.forTesting(
        download: (Directory _, List<MangaUpscaleModelFile> _) =>
            const Stream<ModelDownloadEvent>.empty(),
        resolveRuntime: () async => const ComputeOnnxRuntime(
          ortPath: 'ort.dll',
          gpuBackend: FfcUpscaleBackend.cuda,
        ),
        claim: (ComputeOnnxRuntime r) => claimForNativeEngine(r, lease: lease),
        engine: engine,
      );
    }

    test('takes one lease and keeps it across activations', () async {
      int acquired = 0;
      final MangaUpscaleService s = service(() {
        acquired++;
        return true;
      });
      expect(acquired, 0);
      for (int i = 0; i < 2; i++) {
        final MangaUpscaleActivation? a = await s.activate(
          FfcUpscaleTier.light,
        );
        expect(a!.backend, FfcUpscaleBackend.cuda);
      }
      expect(acquired, 1);
    });

    test(
      'configures the CPU with a reason when the lease is refused',
      () async {
        final MangaUpscaleService s = service(
          () => throw Exception('plugin reload failed'),
        );
        final MangaUpscaleActivation? a = await s.activate(FfcUpscaleTier.high);
        expect(engine.configured, <FfcUpscaleBackend>[FfcUpscaleBackend.cpu]);
        expect(a!.backend, FfcUpscaleBackend.cpu);
        expect(a.downgraded, isTrue);
        expect(a.fallbackReason, GpuFallbackReason.runtimeError);
        expect(a.fallbackDetail, contains('plugin reload failed'));
      },
    );

    test('keeps reporting the CPU after the engine fell back, even with no '
        'reader open', () async {
      final MangaUpscaleService s = service(() => true);
      final MangaUpscaleActivation? first = await s.activate(
        FfcUpscaleTier.light,
      );
      engine.controller.add(
        FfcUpscaleEvent(FfcUpscaleEventKind.backendFallback, first!.generation),
      );
      expect(s.status.value!.backend, FfcUpscaleBackend.cpu);
      final MangaUpscaleActivation? again = await s.activate(
        FfcUpscaleTier.light,
      );
      expect(again!.generation, first.generation);
      expect(again.backend, FfcUpscaleBackend.cpu);
      expect(again.fallbackReason, GpuFallbackReason.runtimeError);
      expect(again.fallbackDetail, 'cuda: out of memory');
      expect(s.status.value!.backend, FfcUpscaleBackend.cpu);
    });
  });
}
