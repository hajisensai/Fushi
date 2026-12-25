// 拍板 xermqKZnVP：OCR 入口上移到合集右键菜单 / 合集页（整套或勾选卷），外加
// 「导入后自动识别文字」设置项（默认关）。
//
// 这里钉三件事：
//   · 入库事件（MangaImportEvents）由落库口发出，载荷带「这一卷的识别归谁」；导入
//     钩子按它给没有文字层的新卷排后台 OCR；导入方自理的卷、自带文字层的卷、偏好
//     是 Google Lens 时不排；
//   · 一本漫画的识别状态（待识别目标 / 可识别数）只读一次 manga.json 得出；
//   · 入口接线（合集菜单 / 合集页 / 书卡 / 设置项 / 事件订阅）的源码守卫。
// 勾选面板与各入口的行为测试在 manga_ocr_volume_picker_test.dart，OCR 导入向导的
// 识别归属在 manga_ocr_wizard_import_ownership_test.dart。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/import/manga_import_auto_ocr.dart';
import 'package:fushi/src/media/manga/library/manga_book_ocr.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart'
    show SystemOcrModelStatus;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/manga/manga_import_events.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../helpers/dart_decl_ast.dart' show DartSource;

/// 两页的 `.mokuro` 样本；[recognized] = 第一页带一个文字块（自带文字层）。
String _writeMokuro(String srcDir, {required bool recognized}) {
  final Directory images = Directory(p.join(srcDir, 'images'))
    ..createSync(recursive: true);
  File(p.join(images.path, 'p001.jpg')).writeAsBytesSync(<int>[1, 2, 3]);
  File(p.join(images.path, 'p002.jpg')).writeAsBytesSync(<int>[4, 5, 6]);
  Map<String, Object?> page(String name, {required bool blocks}) =>
      <String, Object?>{
        'img_width': 1200,
        'img_height': 1700,
        'img_path': 'images/$name',
        'blocks': blocks
            ? <Object?>[
                <String, Object?>{
                  'box': <int>[10, 20, 110, 220],
                  'vertical': true,
                  'font_size': 32,
                  'lines': <String>['一行目'],
                },
              ]
            : <Object?>[],
      };
  final String mokuroPath = p.join(srcDir, 'vol.mokuro');
  File(mokuroPath).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'version': '0.2.0',
      'title': p.basename(srcDir),
      'pages': <Object?>[
        page('p001.jpg', blocks: recognized),
        page('p002.jpg', blocks: false),
      ],
    }),
  );
  return mokuroPath;
}

class _FakeOcrService implements MangaOcrService {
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
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

class _FakeSystemOcrRunner implements SystemOcrMangaRunner {
  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<SystemOcrModelStatus> modelStatus({required String language}) async =>
      SystemOcrModelStatus.ready;

  @override
  Future<MokuroImage> recognizePageBytes(
    Uint8List bytes, {
    required String relativeUrl,
    required String language,
  }) async => MokuroImage(
    url: relativeUrl,
    size: const MokuroSize(10, 10),
    blocks: const <MokuroBlock>[],
  );

  @override
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  }) async => MokuroImage(
    url: relativeUrl,
    size: const MokuroSize(10, 10),
    blocks: const <MokuroBlock>[],
  );
}

String _source(String path) => File(path).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory appDocDir;
  late Directory srcRoot;
  late FushiDatabase db;

  setUp(() async {
    appDocDir = await Directory.systemTemp.createTemp('manga_import_ocr_app');
    srcRoot = await Directory.systemTemp.createTemp('manga_import_ocr_src');
    EpubStorage.debugBaseDirectoryOverride = appDocDir.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    for (final Directory d in <Directory>[appDocDir, srcRoot]) {
      if (d.existsSync()) await d.delete(recursive: true);
    }
  });

  Future<String> importVolume(String name, {required bool recognized}) =>
      MangaImporter.importFromMokuroPath(
        db: db,
        mokuroPath: _writeMokuro(
          p.join(srcRoot.path, name),
          recognized: recognized,
        ),
      );

  /// 两页真图的文件夹（`importFromImageFolder` 要读得出页图尺寸）。
  String imageFolder(String name) {
    final Directory dir = Directory(p.join(srcRoot.path, name))
      ..createSync(recursive: true);
    for (final String page in <String>['1.png', '2.png']) {
      File(
        p.join(dir.path, page),
      ).writeAsBytesSync(img.encodePng(img.Image(width: 80, height: 120)));
    }
    return dir.path;
  }

  test('落库口发入库事件：载荷是新卷的 bookKey，识别默认归订阅者', () async {
    final List<MangaImportedEvent> seen = <MangaImportedEvent>[];
    final StreamSubscription<MangaImportedEvent> sub = MangaImportEvents
        .imported
        .listen(seen.add);
    addTearDown(sub.cancel);
    final String bookKey = await importVolume('raw', recognized: false);
    final String folderKey = await MangaImporter.importFromImageFolder(
      db: db,
      imageDirPath: imageFolder('folder'),
    );
    await pumpEventQueue();
    expect(seen.map((MangaImportedEvent e) => e.bookKey), <String>[
      bookKey,
      folderKey,
    ]);
    expect(
      seen.map((MangaImportedEvent e) => e.ocrOwner),
      everyElement(MangaImportOcrOwner.subscribers),
    );
  });

  test('导入方声明识别自理：事件带 importer，导入钩子不排（卷同样没有文字层）', () async {
    final List<MangaImportedEvent> seen = <MangaImportedEvent>[];
    final StreamSubscription<MangaImportedEvent> sub = MangaImportEvents
        .imported
        .listen(seen.add);
    addTearDown(sub.cancel);
    final String bookKey = await MangaImporter.importFromImageFolder(
      db: db,
      imageDirPath: imageFolder('owned'),
      ocrOwner: MangaImportOcrOwner.importer,
    );
    await pumpEventQueue();
    expect(seen.single.bookKey, bookKey);
    expect(seen.single.ocrOwner, MangaImportOcrOwner.importer);

    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    Future<int> hook(MangaImportedEvent imported) =>
        runAutoMangaOcrForImportedBook(
          database: db,
          imported: imported,
          engines: MangaOcrWizardEngines(service: _FakeOcrService()),
          registry: registry,
          preference: MangaOcrEnginePreference.auto,
          lensLanguage: 'ja',
          buildEvents: (_) => const Stream<MangaOcrBackgroundEvent>.empty(),
        );
    expect(await hook(seen.single), 0);
    expect(registry.entries(), isEmpty);
    // 对照：同一卷若归订阅者，钩子是会排的——上面的 0 来自归属声明，不是别的原因。
    expect(await hook(MangaImportedEvent(bookKey: bookKey)), 1);
    await registry.cancelAll();
  });

  test('导入钩子：没有文字层的新卷排一个后台整卷 OCR（目录 = 书目录）', () async {
    final String bookKey = await importVolume('raw', recognized: false);
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    final StreamController<MangaOcrBackgroundEvent> events =
        StreamController<MangaOcrBackgroundEvent>();
    addTearDown(events.close);
    final List<MangaOcrJobSpec> specs = <MangaOcrJobSpec>[];

    final int queued = await runAutoMangaOcrForImportedBook(
      database: db,
      imported: MangaImportedEvent(bookKey: bookKey),
      engines: MangaOcrWizardEngines(service: _FakeOcrService()),
      registry: registry,
      preference: MangaOcrEnginePreference.auto,
      lensLanguage: 'ja',
      buildEvents: (MangaOcrJobSpec spec) {
        specs.add(spec);
        return events.stream;
      },
    );
    await pumpEventQueue();

    expect(queued, 1);
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final String bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
    expect(specs.single.imageDirPath, bookDir);
    expect(specs.single.onlyMissing, isTrue);
    final MangaOcrRunningJob? running = registry.running(bookKey);
    expect(running, isNotNull);
    expect(running!.job.engine, MangaOcrEngineId.localOnnx);
    expect(running.mangaJsonPath, p.join(bookDir, 'manga.json'));
    await registry.cancelAll();
  });

  test(
    '导入钩子：未设漫画 OCR 语言且默认内容语言或书语言为 hi 时，系统 OCR 走 hi（system_ocr_v2_hi）',
    () async {
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      addTearDown(prefs.dispose);
      await prefs.setDefaultContentLanguage('hi');

      final String defaultLangBookKey = await importVolume(
        'hindi_default_vol',
        recognized: false,
      );
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final StreamController<MangaOcrBackgroundEvent> events =
          StreamController<MangaOcrBackgroundEvent>.broadcast();
      addTearDown(events.close);
      final List<MangaOcrJobSpec> specs = <MangaOcrJobSpec>[];

      final int queued = await runAutoMangaOcrForImportedBook(
        database: db,
        imported: MangaImportedEvent(bookKey: defaultLangBookKey),
        engines: MangaOcrWizardEngines(
          service: _FakeOcrService(),
          systemOcrRunner: _FakeSystemOcrRunner(),
          initialLensLanguage: prefs.mangaOcrLensLanguage,
        ),
        registry: registry,
        preference: MangaOcrEnginePreference.systemOcr,
        lensLanguage: prefs.mangaOcrLensLanguage,
        resolveLanguage: (String? lang) =>
            prefs.mangaOcrLanguageFor(bookLanguage: lang),
        buildEvents: (MangaOcrJobSpec spec) {
          specs.add(spec);
          return events.stream;
        },
      );
      await pumpEventQueue();

      expect(queued, 1);
      expect(specs.single.engine, MangaOcrEngineId.systemOcr);
      expect(specs.single.lensLanguage, 'hi');
      expect(
        specs.single.engine.languageSignature(specs.single.lensLanguage),
        'system_ocr_v2_hi',
      );
      await registry.cancelAll();

      // Per-book language also resolves to 'hi' when defaultContentLanguage is unset.
      await prefs.setDefaultContentLanguage('');
      final String bookLangKey = await importVolume(
        'hindi_book_lang_vol',
        recognized: false,
      );
      await (db.update(db.epubBooks)
            ..where((EpubBooks tbl) => tbl.bookKey.equals(bookLangKey)))
          .write(const EpubBooksCompanion(language: Value<String>('hi')));
      specs.clear();

      final int queuedBookLang = await runAutoMangaOcrForImportedBook(
        database: db,
        imported: MangaImportedEvent(bookKey: bookLangKey),
        engines: MangaOcrWizardEngines(
          service: _FakeOcrService(),
          systemOcrRunner: _FakeSystemOcrRunner(),
          initialLensLanguage: prefs.mangaOcrLanguageFor(bookLanguage: 'hi'),
        ),
        registry: registry,
        preference: MangaOcrEnginePreference.systemOcr,
        lensLanguage: prefs.mangaOcrLensLanguage,
        resolveLanguage: (String? lang) =>
            prefs.mangaOcrLanguageFor(bookLanguage: lang),
        buildEvents: (MangaOcrJobSpec spec) {
          specs.add(spec);
          return events.stream;
        },
      );
      await pumpEventQueue();

      expect(queuedBookLang, 1);
      expect(specs.single.lensLanguage, 'hi');
      expect(
        specs.single.engine.languageSignature(specs.single.lensLanguage),
        'system_ocr_v2_hi',
      );
      await registry.cancelAll();
    },
  );

  test('导入钩子：自带文字层的卷不排；偏好是 Google Lens 也不排', () async {
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    Future<int> run(String bookKey, MangaOcrEnginePreference preference) =>
        runAutoMangaOcrForImportedBook(
          database: db,
          imported: MangaImportedEvent(bookKey: bookKey),
          engines: MangaOcrWizardEngines(service: _FakeOcrService()),
          registry: registry,
          preference: preference,
          lensLanguage: 'ja',
          buildEvents: (_) => const Stream<MangaOcrBackgroundEvent>.empty(),
        );

    final String withText = await importVolume('done', recognized: true);
    expect(await run(withText, MangaOcrEnginePreference.auto), 0);

    final String raw = await importVolume('raw', recognized: false);
    expect(
      await run(raw, MangaOcrEnginePreference.googleLens),
      0,
      reason: '后台不能替用户同意上传',
    );
    expect(await run('no-such-book', MangaOcrEnginePreference.auto), 0);
    expect(registry.entries(), isEmpty);
  });

  test('识别状态：未识别有待识别目标、已识别没有；非漫画 / 不在库的略过，顺序与去重照给定', () async {
    final String raw = await importVolume('raw', recognized: false);
    final String done = await importVolume('done', recognized: true);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'novel',
        title: 'novel',
        epubPath: 'book.epub',
        extractDir: rootRegistry.toStored(appDocDir.path),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 0,
        format: const Value<String>('epub'),
      ),
    );

    final List<MangaBookOcrStatus> volumes = await loadMangaOcrStatusesForBooks(
      db,
      <String>[done, 'novel', raw, done, 'missing'],
    );

    expect(volumes.map((MangaBookOcrStatus v) => v.bookKey), <String>[
      done,
      raw,
    ]);
    expect(volumes[0].hasPending, isFalse);
    expect(volumes[0].recognizableCount, 1);
    expect(volumes[0].targets(), isEmpty);
    // 整卷重跑：已识别的卷也算，目标丢逐页缓存。
    expect(volumes[0].targets(force: true).single.onlyMissing, isFalse);
    expect(volumes[1].hasPending, isTrue);
    expect(volumes[1].pending.single.bookKey, raw);
    expect(volumes[1].pending.single.onlyMissing, isTrue);
    expect(volumes[1].recognizableCount, 1);
  });

  test('识别状态：manga.json 读不出的卷没有可识别内容（不排、也不能整卷重跑）', () async {
    final String broken = await importVolume('broken', recognized: false);
    final EpubBookRow row = (await db.getEpubBook(broken))!;
    File(
      p.join(rootRegistry.localPathOrEmpty(row.extractDir), row.epubPath),
    ).writeAsStringSync('{not json');
    final MangaBookOcrStatus status = (await loadMangaOcrStatusesForBooks(
      db,
      <String>[broken],
    )).single;
    expect(status.units.single.state, MangaOcrResultState.unreadable);
    expect(status.recognizableCount, 0);
    expect(status.hasPending, isFalse);
    expect(status.targets(force: true), isEmpty);
  });

  test('识别状态：每份 manga.json 只读一次，整批在后台 isolate 上读（源码守卫）', () {
    final String body = DartSource.library(
      'lib/src/media/manga/library/manga_ocr_status.dart',
    ).bodyCode('readMangaOcrStatuses');
    expect(body, contains('computeWithRoots('));
    // 主 isolate 这一侧不读、不解析 manga.json。
    expect(body, isNot(contains('readMangaOcrResultState(')));
    expect(body, isNot(contains('parseMangaJson(')));
    // 面板不另算一遍状态：直接用共享的那一份。
    final String picker = _source(
      'lib/src/media/manga/library/manga_ocr_volume_picker.dart',
    );
    expect(picker, contains('loadMangaOcrStatusesForBooks('));
    expect(picker, isNot(contains('mangaOcrTargetsForBook(')));
    expect(picker, isNot(contains('pendingMangaOcrTargets(')));
  });

  test('入库事件只由落库口发：MangaImporter 拷图插行 + PDF 直进漫画库（源码守卫）', () {
    final String importer = _source(
      '../packages/fushi_engine/lib/media/manga/manga_importer.dart',
    );
    // 新卷插行只有 _copyAndInsert 一处（另一处 insertEpubBook 是孤儿目录重新登记，
    // 不算导入）；它返回前发事件。新增第三个插行口时要决定发不发事件。
    expect('db.insertEpubBook('.allMatches(importer), hasLength(2));
    expect(
      'MangaImportEvents.notifyImported('.allMatches(importer),
      hasLength(1),
    );
    final int copyAndInsert = importer.indexOf(
      'static Future<String> _copyAndInsert(',
    );
    final int rebuildInPlace = importer.indexOf(
      'static Future<String> _rebuildInPlace(',
    );
    final int notify = importer.indexOf('MangaImportEvents.notifyImported(');
    expect(copyAndInsert, greaterThanOrEqualTo(0));
    expect(notify, inInclusiveRange(copyAndInsert, rebuildInPlace));
    expect(
      _source('lib/src/media/manga/import/manga_pdf_importer.dart'),
      contains(
        'MangaImportEvents.notifyImported(MangaImportedEvent(bookKey: bookKey));',
      ),
    );
  });

  test('导入钩子与设置项接线：默认关，订阅只在 AppModel 一处（源码守卫）', () {
    final String appModel = _source('lib/src/models/app_model.dart');
    expect(
      'MangaImportEvents.imported.listen('.allMatches(appModel),
      hasLength(1),
    );
    expect(
      appModel,
      contains('if (!prefsRepo.mangaImportAutoOcr) return;'),
      reason: '开关关着时入库事件什么都不做',
    );
    expect(appModel, contains('await runAutoMangaOcrForImportedBook('));
    expect(
      _source('lib/src/models/preferences_repository.dart'),
      contains("prefOf<bool>('manga_import_auto_ocr', false)"),
    );
    final String settings = _source(
      'lib/src/settings/settings_schema_manga_ocr.dart',
    );
    expect(settings, contains("id: 'manga.import_auto_ocr'"));
    expect(settings, contains('setMangaImportAutoOcr(value)'));
    // 下载 / 导入两个后台钩子共用一个排队口，各自不再探测引擎。
    for (final String hook in <String>[
      'lib/src/media/manga/download/manga_download_auto_ocr.dart',
      'lib/src/media/manga/import/manga_import_auto_ocr.dart',
    ]) {
      final String source = _source(hook);
      expect(source, contains('enqueueAutoMangaOcrTargets('), reason: hook);
      expect(source, isNot(contains('probeMangaOcrEngines(')), reason: hook);
    }
  });

  test('OCR 入口上移：合集菜单（整套 / 勾选）、合集页头部、漫画书卡（源码守卫）', () {
    final String shelf = _source(
      'lib/src/pages/implementations/reader_fushi_history_page.dart',
    );
    final String books = _source(
      'lib/src/pages/implementations/reader_history/books.part.dart',
    );
    final String detail = _source(
      'lib/src/pages/implementations/media_collection_grid_detail_page.dart',
    );
    // 合集右键菜单：一个「识别文字」入口下挂整套 / 勾选两项。
    expect(shelf, contains('t.manga_collection_ocr_all_action'));
    expect(shelf, contains('t.manga_collection_ocr_pick_action'));
    expect(
      RegExp(
        r'_recognizeCollectionText\(collection, pickVolumes: false\)',
      ).hasMatch(shelf),
      isTrue,
    );
    // 合集页：头部按钮打开勾选面板；两套页头都有这颗按钮。
    expect(
      RegExp(
        r'onRecognizeText: _collectionOcrAvailable\s*'
        r'\? \(\) => _recognizeCollectionText\(collection, pickVolumes: true\)',
      ).hasMatch(shelf),
      isTrue,
    );
    expect(detail, contains("ValueKey<String>('collection_detail_ocr')"));
    expect(
      detail,
      contains("ValueKey<String>('collection_detail_header_ocr')"),
    );
    // 合集的两条路由一个共享入口分派（行为在 manga_ocr_volume_picker_test.dart
    // 里测：整套 = 排全部未识别的卷，勾选 = 只排勾中的卷）。
    expect(books, contains('await recognizeMangaTextForBooks('));
    expect(books, contains('case BookMenuAction.mangaOcr:'));
  });
}
