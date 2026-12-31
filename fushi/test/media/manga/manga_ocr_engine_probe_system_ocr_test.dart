// BUG：统一引擎探测漏了系统 OCR（Apple Vision / Android ML Kit）。
//
// `resolveMangaOcrEngine` 的 auto 回退顺序里排着 systemOcr，但
// `MangaOcrEngineAvailability.capabilities` 从不列它，于是 auto 永远落不到它上：
// Apple 上没下本地模型时，「装完即用」的 Vision 只有手动选才用得上。反过来
// `isUsable(systemOcr)` 恒真，显式选了它的阅读器 / 作品页 / 下载钩子任务不经可用
// 性校验，没有原生侧的平台（Windows / Linux）会直接排一个必失败的任务。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/manga/manga_ocr_engine_probe.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/manga/mokuro_geometry.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';

class _FakeOcrService implements MangaOcrService {
  _FakeOcrService({required this.modelsReady});

  final bool modelsReady;

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => MangaOcrModelStatus(
    detectorReady: modelsReady,
    recognizerReady: modelsReady,
    diskBytes: modelsReady ? 1 : 0,
    totalBytes: 1,
  );

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() =>
      const Stream<MangaOcrDownloadEvent>.empty();

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

class _FakeSystemOcr implements SystemOcrMangaRunner {
  final List<String> recognizedLanguages = <String>[];

  @override
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  }) async {
    recognizedLanguages.add(language);
    return MokuroImage(
      url: relativeUrl,
      size: MokuroSize(image.width.toDouble(), image.height.toDouble()),
      blocks: const <MokuroBlock>[],
    );
  }

  _FakeSystemOcr({
    this.available = true,
    this.throws = false,
    this.hangs = false,
    this.status = SystemOcrModelStatus.ready,
    this.statusThrows = false,
    this.statusHangs = false,
  });

  final bool available;
  final bool throws;

  /// [modelStatus] 的回答（BUG-4705）。
  final SystemOcrModelStatus status;
  final bool statusThrows;
  final bool statusHangs;
  final List<String> statusLanguages = <String>[];

  /// 模拟原生侧永不应答（平台通道回复丢失）。
  final bool hangs;

  @override
  Future<bool> isAvailable() async {
    if (hangs) return Completer<bool>().future;
    if (throws) throw StateError('channel exploded');
    return available;
  }

  @override
  Future<SystemOcrModelStatus> modelStatus({required String language}) async {
    statusLanguages.add(language);
    if (statusHangs) return Completer<SystemOcrModelStatus>().future;
    if (statusThrows) throw StateError('modelStatus exploded');
    return status;
  }

  @override
  Future<MokuroImage> recognizePageBytes(
    Uint8List bytes, {
    required String relativeUrl,
    required String language,
  }) => throw UnimplementedError();
}

MangaOcrWizardEngines _engines({
  bool modelsReady = false,
  SystemOcrMangaRunner? systemOcr,
  String? lensLanguage,
}) => MangaOcrWizardEngines(
  service: _FakeOcrService(modelsReady: modelsReady),
  systemOcrRunner: systemOcr,
  initialLensLanguage: lensLanguage,
);

MangaOcrEngineId? _resolve(
  MangaOcrEngineAvailability availability,
  MangaOcrEnginePreference preference,
) => resolveMangaOcrEngine(
  preference: preference,
  hasExistingMetadata: false,
  capabilities: availability.capabilities,
);

void main() {
  test('扫描页沿用引擎语言，本机模型不可用时走系统 OCR，不询问或启用远程重读', () async {
    final _FakeSystemOcr system = _FakeSystemOcr();
    final MangaStreamOcrSetup setup = await prepareOfflinePageOcr(
      imageDirPath: '.',
      engines: MangaOcrWizardEngines(
        service: _FakeOcrService(modelsReady: false),
        systemOcrRunner: system,
        initialEnginePreference: MangaOcrEnginePreference.googleLens.key,
        initialLensLanguage: 'zh',
        decideAiDefault: () async => fail('offline'),
        aiRefinerFactory: () => fail('offline'),
      ),
    );
    expect(setup, isA<MangaStreamOcrReady>());
    final MangaStreamOcrReady ready = setup as MangaStreamOcrReady;
    addTearDown(ready.recognizer.close);
    expect(ready.engine, MangaOcrEngineId.systemOcr);
    expect(ready.ai, isNull);
    expect(system.statusLanguages, <String>['zh']);
  });
  test('auto 在本地模型未就绪、系统 OCR 可用时落到系统 OCR', () async {
    final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
      _engines(systemOcr: _FakeSystemOcr()),
    );

    expect(availability.systemOcrOffered, isTrue);
    expect(availability.systemOcrReady, isTrue);
    expect(
      _resolve(availability, MangaOcrEnginePreference.auto),
      MangaOcrEngineId.systemOcr,
    );
    expect(availability.isUsable(MangaOcrEngineId.systemOcr), isTrue);
    // 后台（下载完成钩子）读同一份判据：零上传、零下载，可以自动跑。
    expect(
      resolveBackgroundMangaOcrEngine(
        preference: MangaOcrEnginePreference.auto,
        availability: availability,
      ),
      MangaOcrEngineId.systemOcr,
    );
  });

  test('本地模型就绪时 auto 仍优先本地模型（质量优先）', () async {
    final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
      _engines(modelsReady: true, systemOcr: _FakeSystemOcr()),
    );

    expect(
      _resolve(availability, MangaOcrEnginePreference.auto),
      MangaOcrEngineId.localOnnx,
    );
  });

  test('原生侧回「不可用」时系统 OCR 不算可用，显式偏好也不放行', () async {
    final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
      _engines(systemOcr: _FakeSystemOcr(available: false)),
    );

    expect(availability.systemOcrOffered, isTrue);
    expect(availability.systemOcrReady, isFalse);
    expect(_resolve(availability, MangaOcrEnginePreference.auto), isNull);
    expect(availability.isUsable(MangaOcrEngineId.systemOcr), isFalse);
    expect(
      resolveBackgroundMangaOcrEngine(
        preference: MangaOcrEnginePreference.systemOcr,
        availability: availability,
      ),
      isNull,
    );
  });

  test('探测抛异常按不可用处理，不拖垮整次探测', () async {
    final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
      _engines(modelsReady: true, systemOcr: _FakeSystemOcr(throws: true)),
    );

    expect(availability.systemOcrReady, isFalse);
    expect(availability.isUsable(MangaOcrEngineId.systemOcr), isFalse);
    expect(availability.builtinReady, isTrue);
  });

  test('原生侧不应答时超时按不可用，其余引擎照常出结果', () {
    fakeAsync((FakeAsync async) {
      MangaOcrEngineAvailability? availability;
      probeMangaOcrEngines(
        _engines(modelsReady: true, systemOcr: _FakeSystemOcr(hangs: true)),
      ).then((MangaOcrEngineAvailability value) => availability = value);

      async.elapse(kSystemOcrProbeTimeout - const Duration(milliseconds: 1));
      expect(availability, isNull);
      async.elapse(const Duration(milliseconds: 2));

      expect(availability, isNotNull);
      expect(availability!.systemOcrReady, isFalse);
      expect(availability!.builtinReady, isTrue);
    });
  });

  group('BUG-4705：没有 Play 服务时 auto 不选系统 OCR，选项与显式选择保留', () {
    for (final SystemOcrModelStatus absent in <SystemOcrModelStatus>[
      SystemOcrModelStatus.playServicesMissing,
      SystemOcrModelStatus.playServicesInvalid,
      SystemOcrModelStatus.playServicesUnavailable,
    ]) {
      test('$absent', () async {
        final _FakeSystemOcr runner = _FakeSystemOcr(status: absent);
        final MangaOcrEngineAvailability availability =
            await probeMangaOcrEngines(
              _engines(systemOcr: runner, lensLanguage: 'zh'),
            );

        expect(runner.statusLanguages, <String>['zh'], reason: '按 OCR 语言查');
        expect(availability.systemOcrPlayServicesAbsent, isTrue);
        expect(availability.systemOcrOffered, isTrue, reason: '选项保留');
        expect(availability.systemOcrReady, isTrue, reason: '选项不置灰');
        expect(_resolve(availability, MangaOcrEnginePreference.auto), isNull);
        expect(
          resolveBackgroundMangaOcrEngine(
            preference: MangaOcrEnginePreference.auto,
            availability: availability,
          ),
          isNull,
        );
        // 显式选了它仍能跑：失败后由引导弹窗说明，而不是悄悄不跑。
        expect(availability.isUsable(MangaOcrEngineId.systemOcr), isTrue);
        expect(
          _resolve(availability, MangaOcrEnginePreference.systemOcr),
          MangaOcrEngineId.systemOcr,
        );
      });
    }

    test('能修好的 Play 服务问题 / 缺模型不拦 auto', () async {
      for (final SystemOcrModelStatus status in <SystemOcrModelStatus>[
        SystemOcrModelStatus.ready,
        SystemOcrModelStatus.missing,
        SystemOcrModelStatus.playServicesDisabled,
        SystemOcrModelStatus.playServicesUpdateRequired,
        SystemOcrModelStatus.playServicesUpdating,
      ]) {
        final MangaOcrEngineAvailability availability =
            await probeMangaOcrEngines(
              _engines(systemOcr: _FakeSystemOcr(status: status)),
            );
        expect(availability.systemOcrPlayServicesAbsent, isFalse);
        expect(
          _resolve(availability, MangaOcrEnginePreference.auto),
          MangaOcrEngineId.systemOcr,
          reason: '$status',
        );
      }
    });

    test('有本地模型时仍是本地模型，没有 Play 服务也不影响', () async {
      final MangaOcrEngineAvailability availability =
          await probeMangaOcrEngines(
            _engines(
              modelsReady: true,
              systemOcr: _FakeSystemOcr(
                status: SystemOcrModelStatus.playServicesMissing,
              ),
            ),
          );
      expect(
        _resolve(availability, MangaOcrEnginePreference.auto),
        MangaOcrEngineId.localOnnx,
      );
    });

    test('平台本就不可用时不再多问一次 modelStatus', () async {
      final _FakeSystemOcr runner = _FakeSystemOcr(available: false);
      await probeMangaOcrEngines(_engines(systemOcr: runner));
      expect(runner.statusLanguages, isEmpty);
    });

    test('modelStatus 抛异常按「不确定」处理，不拦 auto；未配语言按 ja 查', () async {
      final _FakeSystemOcr runner = _FakeSystemOcr(statusThrows: true);
      final MangaOcrEngineAvailability availability =
          await probeMangaOcrEngines(_engines(systemOcr: runner));
      expect(runner.statusLanguages, <String>['ja']);
      expect(availability.systemOcrPlayServicesAbsent, isFalse);
      expect(
        _resolve(availability, MangaOcrEnginePreference.auto),
        MangaOcrEngineId.systemOcr,
      );
    });

    test('modelStatus 不应答时超时按「不确定」，不吊死整次探测', () {
      fakeAsync((FakeAsync async) {
        MangaOcrEngineAvailability? availability;
        probeMangaOcrEngines(
          _engines(systemOcr: _FakeSystemOcr(statusHangs: true)),
        ).then((MangaOcrEngineAvailability value) => availability = value);
        async.elapse(kSystemOcrProbeTimeout + const Duration(milliseconds: 1));
        expect(availability, isNotNull);
        expect(availability!.systemOcrPlayServicesAbsent, isFalse);
      });
    });
  });

  test('没给 runner（隔离入口）时系统 OCR 既不提供也不可用', () async {
    final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
      _engines(),
    );

    expect(availability.systemOcrOffered, isFalse);
    expect(availability.isUsable(MangaOcrEngineId.systemOcr), isFalse);
  });

  test('系统 OCR 的直读与整卷跟随步骤都把识别语言（hi）透传给 AI 重读上下文', () async {
    final AiProviderConfig provider = AiProviderConfig(
      id: 'p',
      presetId: kAiCustomPresetId,
      name: 'p',
      baseUrl: Uri.parse('https://example.com/v1'),
      apiKey: 'k',
      model: 'vision',
    );
    final MangaAiOcrRefiner streamRefiner = MangaAiOcrRefiner(
      provider: provider,
      mode: MangaAiOcrMode.lowConfidence,
    );
    final MangaStreamOcrSetup setup = await prepareMangaStreamOcr(
      imageDirPath: '.',
      engines: MangaOcrWizardEngines(
        service: _FakeOcrService(modelsReady: false),
        systemOcrRunner: _FakeSystemOcr(),
        aiRefinerFactory: () => streamRefiner,
      ),
      preference: MangaOcrEnginePreference.systemOcr,
      lensLanguage: 'hi',
      confirmLensUpload: () async => false,
    );
    expect(setup, isA<MangaStreamOcrReady>());
    final MangaStreamOcrReady ready = setup as MangaStreamOcrReady;
    addTearDown(ready.recognizer.close);
    expect(streamRefiner.context.language, 'hi');

    final MangaAiOcrRefiner volumeRefiner = MangaAiOcrRefiner(
      provider: provider,
      mode: MangaAiOcrMode.lowConfidence,
    );
    final follower = mangaOcrJobFollower(
      MangaOcrJobSpec(
        engine: MangaOcrEngineId.systemOcr,
        engines: MangaOcrWizardEngines(
          service: _FakeOcrService(modelsReady: false),
          systemOcrRunner: _FakeSystemOcr(),
          aiRefinerFactory: () => volumeRefiner,
        ),
        imageDirPath: '.',
        lensLanguage: 'hi',
        volumeTitle: 'Hindi Vol 1',
      ),
    );
    expect(follower, isNotNull);
    expect(volumeRefiner.context.language, 'hi');
    expect(volumeRefiner.context.title, 'Hindi Vol 1');
  });

  test('没有依据的语言：识别按日语，但不当作 AI 重读的期望语言（没标语言的英文漫画不整卷外送）', () async {
    MangaAiOcrRefiner newRefiner() => MangaAiOcrRefiner(
      provider: AiProviderConfig(
        id: 'p',
        presetId: kAiCustomPresetId,
        name: 'p',
        baseUrl: Uri.parse('https://example.com/v1'),
        apiKey: 'k',
        model: 'vision',
      ),
      mode: MangaAiOcrMode.lowConfidence,
    );
    MokuroBlock english() => const MokuroBlock(
      rectangle: MokuroRect.fromLTRB(0, 0, 10, 10),
      isVertical: false,
      fontSize: 12,
      zIndex: 0,
      lines: <String>['WHERE ARE YOU GOING?'],
    );

    for (final (String? evidence, String recognized, bool sent)
        in <(String?, String, bool)>[
          (null, 'ja', false),
          ('en', 'en', false),
          ('ja', 'ja', true),
        ]) {
      final _FakeSystemOcr systemOcr = _FakeSystemOcr();
      final MangaAiOcrRefiner streamRefiner = newRefiner();
      final MangaStreamOcrSetup setup = await prepareMangaStreamOcr(
        imageDirPath: '.',
        engines: MangaOcrWizardEngines(
          service: _FakeOcrService(modelsReady: false),
          systemOcrRunner: systemOcr,
          aiRefinerFactory: () => streamRefiner,
        ),
        preference: MangaOcrEnginePreference.systemOcr,
        lensLanguage: evidence,
        confirmLensUpload: () async => false,
      );
      final MangaStreamOcrReady ready = setup as MangaStreamOcrReady;
      addTearDown(ready.recognizer.close);
      await ready.recognizer.recognizePixels(
        OcrRgbaImage(width: 2, height: 2, rgba: Uint8List(16)),
        url: 'page',
      );
      expect(systemOcr.recognizedLanguages, <String>[recognized]);

      final MangaAiOcrRefiner volumeRefiner = newRefiner();
      final MangaOcrJobSpec spec = MangaOcrJobSpec(
        engine: MangaOcrEngineId.googleLens,
        engines: MangaOcrWizardEngines(
          service: _FakeOcrService(modelsReady: false),
          aiRefinerFactory: () => volumeRefiner,
        ),
        imageDirPath: '.',
        lensLanguage: evidence,
        volumeTitle: 'Vol 1',
      );
      expect(mangaOcrJobFollower(spec), isNotNull);
      expect(spec.recognitionLanguage, recognized);
      expect(volumeRefiner.context.title, 'Vol 1');

      for (final MangaAiOcrRefiner refiner in <MangaAiOcrRefiner>[
        streamRefiner,
        volumeRefiner,
      ]) {
        expect(refiner.context.language, evidence);
        expect(refiner.wants(english()), sent, reason: '$evidence');
      }
    }
  });

  test('PDF 离线识别（prepareOfflinePageOcr）透传书语言给系统 OCR 与探测', () async {
    final _FakeSystemOcr systemOcr = _FakeSystemOcr();
    final MangaStreamOcrSetup setup = await prepareOfflinePageOcr(
      imageDirPath: '.',
      engines: MangaOcrWizardEngines(
        service: _FakeOcrService(modelsReady: false),
        systemOcrRunner: systemOcr,
        initialEnginePreference: MangaOcrEnginePreference.systemOcr.key,
        initialLensLanguage: 'hi',
      ),
    );
    expect(setup, isA<MangaStreamOcrReady>());
    final MangaStreamOcrReady ready = setup as MangaStreamOcrReady;
    addTearDown(ready.recognizer.close);
    expect(systemOcr.statusLanguages, <String>['hi']);

    await ready.recognizer.recognizePixels(
      OcrRgbaImage(width: 2, height: 2, rgba: Uint8List(16)),
      url: 'pdf-page-0',
    );
    expect(systemOcr.recognizedLanguages, <String>['hi']);
  });

  test('PDF 与视频图形字幕 OCR 入口均将书语言 / 字幕轨语言透传给引擎装配与语言回退', () {
    final String pdfSource = File(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    ).readAsStringSync();
    expect(
      RegExp(
        r'prepareOfflinePageOcr\([\s\S]{0,220}resolveMangaOcrWizardEngines\([\s\S]{0,160}bookLanguage:\s*_bookRow\?\.language',
      ).hasMatch(pdfSource),
      isTrue,
      reason:
          'ReaderPdfPage must pass _bookRow?.language to resolveMangaOcrWizardEngines',
    );

    final String videoSource = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();
    final int videoStart = videoSource.indexOf(
      'Future<MangaStreamOcrSetup> _prepareGraphicSubtitleOcr(',
    );
    expect(videoStart, greaterThan(-1));
    final String videoBody = videoSource.substring(
      videoStart,
      videoStart + 1200,
    );
    expect(
      videoBody,
      contains(
        'final String? trackLanguage = normalizeSubtitleLanguageCode(language);',
      ),
    );
    expect(videoBody, contains('bookLanguage: trackLanguage'));
    expect(
      videoBody,
      contains(
        'appModel.prefsRepo.mangaOcrLanguageFor(\n        bookLanguage: trackLanguage,',
      ),
    );

    final String fillSource = File(
      'lib/src/media/video/subtitle/library_subtitle_fill_entry.dart',
    ).readAsStringSync();
    expect(fillSource, contains('normalizeSubtitleLanguageCode('));
    expect(fillSource, contains('bookLanguage: trackLanguage'));
    expect(fillSource, contains('mangaOcrLanguageFor('));
  });
}
