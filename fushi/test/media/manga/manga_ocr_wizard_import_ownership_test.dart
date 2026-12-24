// PR #5237 审查（blocker）：OCR 导入向导是「先把没有文字层的卷落库、再用用户在
// 向导里选的引擎自己识别」。「导入后自动识别文字」开着时，入库事件的订阅者看到的
// 是一卷 `manga.json` 为空的新书，会按偏好引擎再排一份同书整卷 OCR——两路并发、
// 互相覆写同一份 `manga.json`。向导的「不识别，直接导入」同样会被排上。
//
// 根因修复：识别归谁是入库事件契约的一部分（`MangaImportedEvent.ocrOwner`），向导
// 落库时声明自理。这里用**真实的落库 + 真实的入库事件 + 与 AppModel 相同的订阅
// 方式**钉住：开关开着时走向导，注册表里没有第二个同书任务。
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/import/manga_import_auto_ocr.dart';
import 'package:fushi/src/media/manga/library/manga_book_ocr.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_dialog.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiOutlinedButton;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/manga/manga_import_events.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart'
    show kLocalMangaOcrEngineSignature;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../helpers/focus_activate.dart';
import '../../helpers/pump_real_until.dart';

/// 内置引擎就绪的 fake：向导前台识别调到 [ocrFolder] 时记一笔，流不结束。
class _FakeOcrService
    implements MangaOcrService, MangaOcrEngineSignatureSource {
  final List<String> ocrFolders = <String>[];
  final StreamController<MangaOcrVolumeEvent> _volume =
      StreamController<MangaOcrVolumeEvent>.broadcast();

  @override
  Future<String> resolveEngineSignature() async =>
      '$kLocalMangaOcrEngineSignature-fake';

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => const MangaOcrModelStatus(
    detectorReady: true,
    recognizerReady: true,
    diskBytes: 1,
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
  }) {
    ocrFolders.add(imageDirPath);
    return _volume.stream;
  }
}

void main() {
  late FushiDatabase db;
  late Directory appDocDir;
  late Directory imageDir;
  late MangaOcrJobRegistry registry;
  late List<MangaImportedEvent> imported;
  late List<int> hookResults;
  late StreamSubscription<MangaImportedEvent> subscription;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    appDocDir = Directory.systemTemp.createTempSync('manga_wizard_own_app');
    imageDir = Directory.systemTemp.createTempSync('manga_wizard_own_src');
    EpubStorage.debugBaseDirectoryOverride = appDocDir.path;
    for (final String page in <String>['1.png', '2.png']) {
      File(
        p.join(imageDir.path, page),
      ).writeAsBytesSync(img.encodePng(img.Image(width: 80, height: 120)));
    }
    registry = MangaOcrJobRegistry();
    imported = <MangaImportedEvent>[];
    hookResults = <int>[];
    // 与 AppModel 的订阅同形：「导入后自动识别文字」开着，每个入库事件都交给导入
    // 钩子；后台引擎可用（内置引擎就绪），所以归订阅者的卷一定会被排上。
    subscription = MangaImportEvents.imported.listen((
      MangaImportedEvent event,
    ) {
      imported.add(event);
      unawaited(
        runAutoMangaOcrForImportedBook(
          database: db,
          imported: event,
          engines: MangaOcrWizardEngines(service: _FakeOcrService()),
          registry: registry,
          preference: MangaOcrEnginePreference.localOnnx,
          lensLanguage: 'ja',
          buildEvents: (_) =>
              StreamController<MangaOcrBackgroundEvent>().stream,
        ).then(hookResults.add),
      );
    });
  });

  tearDown(() async {
    await subscription.cancel();
    await registry.cancelAll();
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    for (final Directory dir in <Directory>[appDocDir, imageDir]) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });

  Future<void> pumpWizard(
    WidgetTester tester,
    _FakeOcrService service,
    void Function(String? bookKey) onClosed,
  ) async {
    final FocusNode openNode = FocusNode(debugLabel: 'open');
    addTearDown(openNode.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (BuildContext context) => TextButton(
                  focusNode: openNode,
                  onPressed: () async {
                    // 生产入口 `MangaModule.openOcrImportWizard` 的形态：
                    // importOverride 为 null，落库走真实的 MangaImporter。
                    onClosed(
                      await showDialog<String>(
                        context: context,
                        builder: (_) => MangaOcrWizardDialog(
                          engines: MangaOcrWizardEngines(service: service),
                          db: db,
                          initialImageDir: imageDir.path,
                          initialFolderStatus: checkOcrFolder(imageDir.path),
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await pressEnterOn(tester, openNode);
    await pumpRealUntil(
      tester,
      () => find
          .widgetWithText(FilledButton, t.manga_ocr_wizard_run)
          .evaluate()
          .isNotEmpty,
      what: 'wizard shows its actions',
    );
    await tester.pump(const Duration(seconds: 1));
  }

  /// 入库事件到了、导入钩子也跑完了。
  Future<void> hooksSettled(WidgetTester tester) => pumpRealUntil(
    tester,
    () => imported.isNotEmpty && hookResults.length == imported.length,
    what: 'import hook finished for every import event',
  );

  testWidgets('对照：同一个文件夹走普通导入，开关开着就排一个后台整卷 OCR', (WidgetTester tester) async {
    final String bookKey = (await tester.runAsync(
      () => MangaImporter.importFromImageFolder(
        db: db,
        imageDirPath: imageDir.path,
      ),
    ))!;
    await hooksSettled(tester);
    expect(imported.single.ocrOwner, MangaImportOcrOwner.subscribers);
    expect(hookResults, <int>[1]);
    expect(registry.entries().map((MangaOcrJobEntry e) => e.bookKey), <String>[
      bookKey,
    ]);
  });

  testWidgets('向导「开始识别」：先落库再自己识别，导入钩子不再排第二个同书任务', (WidgetTester tester) async {
    final _FakeOcrService service = _FakeOcrService();
    await pumpWizard(tester, service, (_) {});

    await activateByFocus(
      tester,
      find.widgetWithText(FilledButton, t.manga_ocr_wizard_run),
    );
    // 向导的前台识别真的开跑了（落库 → 订阅任务流 → 调到引擎）。
    await pumpRealUntil(
      tester,
      () => service.ocrFolders.isNotEmpty,
      what: 'wizard starts its own foreground OCR',
    );
    await hooksSettled(tester);

    final MangaImportedEvent event = imported.single;
    expect(event.ocrOwner, MangaImportOcrOwner.importer);
    final EpubBookRow row = (await tester.runAsync<EpubBookRow?>(
      () => db.getEpubBook(event.bookKey),
    ))!;
    // 向导识别的就是刚落库的那个书目录——导入钩子若再排，排的是同一个目录。
    expect(service.ocrFolders, <String>[
      rootRegistry.localPathOrEmpty(row.extractDir),
    ]);
    expect(hookResults, <int>[0]);
    expect(registry.entries(), isEmpty);
    expect(registry.running(event.bookKey), isNull);

    // 收尾：拆掉向导，前台任务流随之取消。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('向导「不识别，直接导入」：用户明确不识别，导入钩子不替他排', (WidgetTester tester) async {
    final _FakeOcrService service = _FakeOcrService();
    String? closedWith;
    bool closed = false;
    await pumpWizard(tester, service, (String? bookKey) {
      closedWith = bookKey;
      closed = true;
    });

    await activateByFocus(
      tester,
      find.ancestor(
        of: find.text(t.manga_import_direct),
        matching: find.byType(FushiOutlinedButton),
      ),
    );
    await pumpRealUntil(tester, () => closed, what: 'wizard pops the bookKey');
    await hooksSettled(tester);
    await tester.pump(const Duration(seconds: 1));

    final MangaImportedEvent event = imported.single;
    expect(closedWith, event.bookKey);
    expect(event.ocrOwner, MangaImportOcrOwner.importer);
    expect(service.ocrFolders, isEmpty);
    expect(hookResults, <int>[0]);
    expect(registry.entries(), isEmpty);
    // 这一卷确实还没有文字层：不排靠的是归属声明，不是「没有待识别内容」。
    final EpubBookRow row = (await tester.runAsync<EpubBookRow?>(
      () => db.getEpubBook(event.bookKey),
    ))!;
    final List<MangaOcrTarget> pending = (await tester.runAsync(
      () => pendingMangaOcrTargets(row),
    ))!;
    expect(pending, hasLength(1));
  });
}
