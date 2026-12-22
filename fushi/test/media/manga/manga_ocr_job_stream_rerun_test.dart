import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/manga_ocr_volume_runner.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:path/path.dart' as p;

import '../../sync/temp_dir_cleanup.dart';

/// 「识别本章」对已有结果的章 = 重新识别（`onlyMissing=false`）。整卷编排只有一份
/// （[MangaOcrVolume]），重新识别的语义对所有逐页引擎相同：先清掉本引擎签名的逐页
/// 缓存再跑。以前系统 OCR 不清（只在 runner 里不读缓存），重新识别中途取消后重开书，
/// 没覆盖到的旧页会被恢复逻辑当成本轮成果收回来。
class _NoService extends Fake implements MangaOcrService {}

/// Lens / 系统 OCR 的「识别一页」fake：每页记一次请求，回一页带文字的结果。
class _CountingPageEngine
    implements GoogleLensMangaOcrRunner, SystemOcrMangaRunner {
  final List<String> requests = <String>[];

  @override
  Future<MokuroImage> recognizePageBytes(
    Uint8List bytes, {
    required String relativeUrl,
    required String language,
  }) async {
    requests.add(relativeUrl);
    return _page(relativeUrl, '新');
  }

  @override
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  }) => throw UnimplementedError();

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<SystemOcrModelStatus> modelStatus({required String language}) async =>
      SystemOcrModelStatus.ready;
}

MokuroImage _page(String url, String text) => MokuroImage(
  url: url,
  size: const MokuroSize(10, 10),
  blocks: <MokuroBlock>[
    MokuroBlock(
      rectangle: const MokuroRect.fromLTWH(1, 1, 5, 5),
      isVertical: true,
      fontSize: 5,
      zIndex: 0,
      lines: <String>[text],
    ),
  ],
);

void main() {
  late Directory tmp;
  late List<MangaOcrPageFile> pages;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('manga_ocr_rerun_');
    for (int i = 0; i < 2; i++) {
      File(p.join(tmp.path, 'p$i.png')).writeAsBytesSync(<int>[i, 1, 2]);
    }
    pages = enumerateMangaPages(tmp);
  });

  tearDown(() => cleanupTempDir(tmp));

  for (final MangaOcrEngineId engine in <MangaOcrEngineId>[
    MangaOcrEngineId.googleLens,
    MangaOcrEngineId.systemOcr,
  ]) {
    group(engine.wireName, () {
      Future<void> seedStaleCache() async {
        final MangaOcrImagePageCache cache = MangaOcrImagePageCache(
          directory: mangaOcrPageCacheDirectory(
            tmp.path,
            engine.languageSignature('ja'),
          ),
          pages: pages,
        );
        for (int i = 0; i < pages.length; i++) {
          await cache.fill(i, () async => _page(pages[i].relativeUrl, '旧'));
        }
      }

      MangaOcrJobSpec spec(_CountingPageEngine runner, bool onlyMissing) =>
          MangaOcrJobSpec(
            engine: engine,
            engines: MangaOcrWizardEngines(
              service: _NoService(),
              lensRunner: runner,
              systemOcrRunner: runner,
            ),
            imageDirPath: tmp.path,
            lensLanguage: 'ja',
            onlyMissing: onlyMissing,
          );

      test('重新识别：旧逐页缓存先作废，每页都重认，产物里没有旧文字', () async {
        await seedStaleCache();
        final _CountingPageEngine runner = _CountingPageEngine();

        final List<MangaOcrBackgroundEvent> events =
            await mangaOcrBackgroundEvents(spec(runner, false)).toList();

        expect(runner.requests, hasLength(2));
        final MokuroPayload payload = parseMangaJson(
          File(events.last.resultPath!).readAsStringSync(),
        );
        expect(payload.ocr?.engine, engine.wireName);
        for (final MokuroImage image in payload.images) {
          expect(image.blocks.single.lines.single, '新');
        }
      });

      test('只补缺页：整卷都在缓存里直接回放，一页不识别', () async {
        await seedStaleCache();
        final _CountingPageEngine runner = _CountingPageEngine();

        final List<MangaOcrBackgroundEvent> events =
            await mangaOcrBackgroundEvents(spec(runner, true)).toList();

        expect(runner.requests, isEmpty);
        expect(events.last.finished, isTrue);
        expect(
          events
              .where((MangaOcrBackgroundEvent e) => !e.finished)
              .map(
                (MangaOcrBackgroundEvent e) =>
                    e.page?.blocks.single.lines.single,
              ),
          <String>['旧', '旧'],
        );
      });
    });
  }

  test('discardPageCaches 只删本签名（与同源旧签名）的目录，兄弟签名目录保留', () async {
    final MangaOcrVolume volume = MangaOcrVolume.open(
      engine: MangaOcrEngineId.systemOcr,
      imageDirPath: tmp.path,
      engineSignature: MangaOcrEngineId.systemOcr.languageSignature('ja'),
    );
    final Directory mine = volume.store.directory..createSync(recursive: true);
    final Directory other = mangaOcrPageCacheDirectory(
      tmp.path,
      MangaOcrEngineId.systemOcr.languageSignature('en'),
    )..createSync(recursive: true);

    await volume.discardPageCaches();

    expect(mine.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    // 目录不存在时无事发生。
    await volume.discardPageCaches();
  });

  test('本地 ONNX 重新识别连「只缺行几何」的旧版缓存一起作废（BUG-2813）', () async {
    const String signature = '$kLocalMangaOcrEngineSignature-0123456789ab';
    final MangaOcrVolume volume = MangaOcrVolume.open(
      engine: MangaOcrEngineId.localOnnx,
      imageDirPath: tmp.path,
      engineSignature: signature,
    );
    final List<Directory> legacy = <Directory>[
      for (final String old in volume.relatedSignatures)
        mangaOcrPageCacheDirectory(tmp.path, old)..createSync(recursive: true),
    ];
    expect(legacy, isNotEmpty);

    await volume.discardPageCaches();

    for (final Directory dir in legacy) {
      expect(dir.existsSync(), isFalse);
    }
  });

  // 本地 ONNX 的签名只有一个来源：执行任务的服务自己报（与会话 isolate 读写缓存同
  // 口径）。报不出就报错，不按默认模型去猜——猜出的签名漏了读法开关 / 自定义模型。
  test('本地 ONNX：服务报不出引擎签名时直接报错，不按默认模型猜', () async {
    final MangaOcrJobSpec spec = MangaOcrJobSpec(
      engine: MangaOcrEngineId.localOnnx,
      engines: MangaOcrWizardEngines(service: _NoService()),
      imageDirPath: tmp.path,
      lensLanguage: 'ja',
    );

    await expectLater(
      mangaOcrBackgroundEvents(spec).toList(),
      throwsA(isA<StateError>()),
    );
    expect(
      Directory(p.join(tmp.path, kMangaOcrOutDirName)).existsSync(),
      isFalse,
    );
  });
}
