import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_ocr_models_storage_section.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_local_model_labels.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_model_downloads.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import '../../helpers/model_assets_test_support.dart';

class _FakeService implements MangaOcrService {
  _FakeService({this.ready = false, this.diskBytes = 0});

  bool ready;
  int diskBytes;
  int deleteCalls = 0;
  final StreamController<MangaOcrDownloadEvent> events =
      StreamController<MangaOcrDownloadEvent>();

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => MangaOcrModelStatus(
    detectorReady: ready,
    recognizerReady: ready,
    diskBytes: diskBytes,
    totalBytes: 4096,
    obtainedBytes: ready ? 4096 : 0,
  );

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() async* {
    // 逐个转发，不用 `yield*`：FakeAsync 里 `yield*` 转来的错误到不了带 cancelOnError
    // 的订阅方（管理器），见 model_assets_test_support.dart。
    await for (final MangaOcrDownloadEvent e in events.stream) {
      yield e;
    }
    ready = true;
    diskBytes = 4096;
  }

  @override
  Future<int> deleteModels() async {
    deleteCalls++;
    final int freed = diskBytes;
    ready = false;
    diskBytes = 0;
    return freed;
  }

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

void main() {
  expectModelAssetsIdleAfterEachTest();
  late ProviderContainer container;
  late Map<MangaOcrLocalModel, _FakeService> services;

  setUp(() {
    container = ProviderContainer();
    // 本机模型目前只有逐列 CTC。
    services = <MangaOcrLocalModel, _FakeService>{
      MangaOcrLocalModel.mangaCtc: _FakeService(),
    };
  });

  tearDown(() {
    container.dispose();
    for (final _FakeService service in services.values) {
      if (!service.events.isClosed) unawaited(service.events.close());
    }
  });

  Future<void> pumpSection(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MangaOcrModelsStorageSection(
                  models: services.keys.toList(),
                  serviceFor: (MangaOcrLocalModel model) => services[model]!,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists every model with its own status and actions', (
    WidgetTester tester,
  ) async {
    await pumpSection(tester);
    for (final MangaOcrLocalModel model in services.keys) {
      expect(
        find.byKey(ValueKey<String>('ocr-models-row-${model.key}')),
        findsOneWidget,
      );
      expect(find.text(localModelLabel(model)), findsOneWidget);
    }
    // 未下载的给下载、不给删除。
    expect(
      find.byKey(const ValueKey<String>('ocr-models-download-manga_ctc')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ocr-models-delete-manga_ctc')),
      findsNothing,
    );
  });

  testWidgets('download goes through the shared background registry', (
    WidgetTester tester,
  ) async {
    await pumpSection(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('ocr-models-download-manga_ctc')),
    );
    await tester.pump();
    final MangaOcrModelDownloads downloads = container.read(
      mangaOcrModelDownloadsProvider,
    );
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isTrue);
    expect(
      find.byKey(const ValueKey<String>('ocr-models-cancel-manga_ctc')),
      findsOneWidget,
    );

    // 离开存储页，下载照跑。
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SizedBox.shrink(),
      ),
    );
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isTrue);
    await services[MangaOcrLocalModel.mangaCtc]!.events.close();
    await tester.pump();
    expect(downloads.isActive(MangaOcrLocalModel.mangaCtc), isFalse);

    await pumpSection(tester);
    expect(
      find.byKey(const ValueKey<String>('ocr-models-delete-manga_ctc')),
      findsOneWidget,
    );
  });

  testWidgets('delete uses the service primitive after confirmation', (
    WidgetTester tester,
  ) async {
    final _FakeService notReady = services[MangaOcrLocalModel.mangaCtc]!;
    unawaited(notReady.events.close());
    services[MangaOcrLocalModel.mangaCtc] = _FakeService(
      ready: true,
      diskBytes: 4096,
    );
    await pumpSection(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('ocr-models-delete-manga_ctc')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    await tester.pumpAndSettle();
    expect(services[MangaOcrLocalModel.mangaCtc]!.deleteCalls, 1);
    expect(
      find.byKey(const ValueKey<String>('ocr-models-download-manga_ctc')),
      findsOneWidget,
    );
  });
}
