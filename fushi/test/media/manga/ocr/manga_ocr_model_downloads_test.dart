import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_model_downloads.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';

/// OCR 模型的按模型视图（MangaOcrModelDownloads）与它的 provider
/// （MangaOcrModelAsset）：单飞 / 进度 / 取消归全应用 ModelAssetManager（I4），
/// 就绪判据是服务的 allReady。
class _ScriptedService implements MangaOcrService {
  _ScriptedService({Stream<MangaOcrDownloadEvent>? stream}) : _stream = stream;

  final Stream<MangaOcrDownloadEvent>? _stream;
  final StreamController<MangaOcrDownloadEvent> events =
      StreamController<MangaOcrDownloadEvent>();
  int downloadCalls = 0;

  /// 下载流结束后该不该算齐全（装完由管理器复核）。
  bool readyAfterDownload = true;
  bool _ready = false;

  @override
  bool get isSupportedPlatform => true;

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() {
    downloadCalls++;
    final Stream<MangaOcrDownloadEvent> source = _stream ?? events.stream;
    return source.transform(
      StreamTransformer<
        MangaOcrDownloadEvent,
        MangaOcrDownloadEvent
      >.fromHandlers(
        handleDone: (EventSink<MangaOcrDownloadEvent> sink) {
          _ready = readyAfterDownload;
          sink.close();
        },
      ),
    );
  }

  @override
  Future<MangaOcrModelStatus> modelStatus() async => MangaOcrModelStatus(
    detectorReady: _ready,
    recognizerReady: _ready,
    diskBytes: 0,
    totalBytes: 100,
    obtainedBytes: 0,
  );

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

void main() {
  test(
    'progress sums per-file bytes instead of the latest event only',
    () async {
      final MangaOcrModelDownloads downloads = MangaOcrModelDownloads(
        assets: ModelAssetManager(),
      );
      final _ScriptedService service = _ScriptedService();
      expect(downloads.start(MangaOcrLocalModel.mangaCtc, service), isTrue);
      await pumpEventQueue();
      service.events
        ..add(
          const MangaOcrDownloadEvent(
            fileName: 'a.onnx',
            receivedBytes: 10,
            totalBytes: 50,
          ),
        )
        ..add(
          const MangaOcrDownloadEvent(
            fileName: 'a.onnx',
            receivedBytes: 30,
            totalBytes: 50,
          ),
        )
        ..add(
          const MangaOcrDownloadEvent(
            fileName: 'b.onnx',
            receivedBytes: 5,
            totalBytes: 50,
          ),
        );
      await pumpEventQueue();
      final ModelAssetProgress? progress = downloads.progressOf(
        MangaOcrLocalModel.mangaCtc,
      );
      expect(progress?.receivedBytes, 35);
      expect(progress?.currentItem, 'b.onnx');
    },
  );

  test('a model already downloading is not started twice', () async {
    final MangaOcrModelDownloads downloads = MangaOcrModelDownloads(
      assets: ModelAssetManager(),
    );
    final _ScriptedService service = _ScriptedService();
    expect(downloads.start(MangaOcrLocalModel.mangaCtc, service), isTrue);
    expect(downloads.start(MangaOcrLocalModel.mangaCtc, service), isFalse);
    // 按模型单飞：同一模型换一个服务实例也不会另开第二个下载。
    expect(
      downloads.start(MangaOcrLocalModel.mangaCtc, _ScriptedService()),
      isFalse,
    );
    await pumpEventQueue();
    expect(service.downloadCalls, 1);
  });

  test('completion and failure are reported (incl. still incomplete after '
      'download); cancellation is not', () async {
    final List<(MangaOcrLocalModel, bool)> finished =
        <(MangaOcrLocalModel, bool)>[];
    final MangaOcrModelDownloads downloads = MangaOcrModelDownloads(
      assets: ModelAssetManager(),
      onFinished: (MangaOcrLocalModel model, {required bool failed}) =>
          finished.add((model, failed)),
    );

    final _ScriptedService ok = _ScriptedService();
    downloads.start(MangaOcrLocalModel.mangaCtc, ok);
    await pumpEventQueue();
    await ok.events.close();
    await pumpEventQueue();
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isFalse);

    final _ScriptedService bad = _ScriptedService();
    downloads.start(MangaOcrLocalModel.mangaCtc, bad);
    await pumpEventQueue();
    bad.events.addError(StateError('network'));
    await pumpEventQueue();
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isFalse);
    expect(
      downloads.lastErrorOf(MangaOcrLocalModel.mangaCtc),
      contains('network'),
    );

    // 下载流正常结束但复核仍不齐（例：上游换档后清单没对上）：算失败，不报完成。
    final _ScriptedService partial = _ScriptedService()
      ..readyAfterDownload = false;
    downloads.start(MangaOcrLocalModel.mangaCtc, partial);
    await pumpEventQueue();
    await partial.events.close();
    await pumpEventQueue();
    expect(
      downloads.lastErrorOf(MangaOcrLocalModel.mangaCtc),
      contains('still incomplete'),
    );

    final _ScriptedService cancelled = _ScriptedService();
    downloads.start(MangaOcrLocalModel.mangaCtc, cancelled);
    await pumpEventQueue();
    await downloads.cancel(MangaOcrLocalModel.mangaCtc);
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isFalse);
    expect(cancelled.events.hasListener, isFalse);

    expect(finished, <(MangaOcrLocalModel, bool)>[
      (MangaOcrLocalModel.mangaCtc, false),
      (MangaOcrLocalModel.mangaCtc, true),
      (MangaOcrLocalModel.mangaCtc, true),
    ]);
  });

  test('cancel keeps the slot until the downloader acknowledges', () async {
    final Completer<void> cleanup = Completer<void>();
    final StreamController<MangaOcrDownloadEvent> events =
        StreamController<MangaOcrDownloadEvent>(onCancel: () => cleanup.future);
    final MangaOcrModelDownloads downloads = MangaOcrModelDownloads(
      assets: ModelAssetManager(),
    );
    downloads.start(
      MangaOcrLocalModel.mangaCtc,
      _ScriptedService(stream: events.stream),
    );
    await pumpEventQueue();
    final Future<void> cancelling = downloads.cancel(
      MangaOcrLocalModel.mangaCtc,
    );
    await pumpEventQueue();
    // 收尾前文件仍归下载器：槽位还在，删除 / 导入入口据此保持禁用。
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isTrue);
    expect(
      downloads.progressOf(MangaOcrLocalModel.mangaCtc)?.cancelling,
      isTrue,
    );
    cleanup.complete();
    await cancelling;
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isFalse);
  });
}
