import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:fushi/main.dart' show FushiReaderApp;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi/src/media/media_item.dart' show MediaItem;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/pages/implementations/home_page.dart'
    show HomePage, HomeTab;
import 'package:fushi/src/pages/implementations/home_video_page.dart'
    show HomeVideoPage;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show singleVideoBookUid;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart'
    show filteredVideoBookUidsProvider;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart'
    show VideoBooksCompanion, rootRegistry;

import 'generate_test_epub.dart' show EpubGenerator;
import 'media_fixtures.dart';

/// Shared self-provisioning helpers so library-dependent integration tests are
/// hermetic on a fresh install.

Future<AppModel> readyAppModel(WidgetTester tester) async {
  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp).first),
  );
  final AppModel appModel = container.read(appProvider);
  for (int i = 0; i < 120 && !appModel.isInitialised; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  expect(
    appModel.isInitialised,
    isTrue,
    reason: 'AppModel must be initialised before seeding fixtures',
  );
  return appModel;
}

/// 把 home 顶层切到书架 tab（确定性，经 [HomePage.debugSelectTab] 测试钩子）。
///
/// 书架（books）是惰性构建的保活 tab（home_page.dart 的 `_visitedKeepAliveTabs`：
/// 没访问过就不预建），而冷启动初始 tab 是 dashboard（`HomeTab.home`）。不切过去
/// 时 `book_entry_*` / `srt_entry_*` 书卡根本不在 widget 树中。共享播种 helper
/// 自己调用本函数；其它直接写 DB 后等待书卡的测试也必须先调这里。
Future<void> showBooksTab(WidgetTester tester) async {
  expect(
    HomePage.debugSelectTab,
    isNotNull,
    reason: 'HomePage.debugSelectTab 钩子应已注册（debug/profile build）',
  );
  HomePage.debugSelectTab!(HomeTab.books);
  await tester.pump(const Duration(milliseconds: 500));
}

/// 经生产路径打开一本已入库的书：按 bookKey 解析 [MediaItem] →
/// [AppModel.openMedia]（与书卡 onTap 完全同一调用），把 [ReaderFushiPage]
/// 推上 navigator。
///
/// 不依赖书架视口/排序/焦点树：已入库 fixture 可能被书架排序排到当前视口外
/// （abe553a5c 对 reader_pagination_test 的同一解耦理由），书卡的 Enter→activate
/// 绑定也未挂在 FushiFocusRoot 下（TODO-783）。openMedia 的 Future 要等 reader
/// 路由 pop 才 resolve，故不 await，pump 若干帧让路由推入与 _initBook 启动。
Future<void> openBookViaProductionPath(
  WidgetTester tester,
  String bookKey,
) async {
  final MediaItem? item = await ReaderFushiSource.instance.mediaItemForBookKey(
    bookKey,
  );
  expect(
    item,
    isNotNull,
    reason: 'seeded book must resolve to a MediaItem (key=$bookKey)',
  );

  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp).first),
  );
  final AppModel appModel = container.read(appProvider);
  // openMedia 需要 WidgetRef 但 open 路径不解引用它（路由走 app navigatorKey 的
  // context）；根 [FushiReaderApp] 是 ConsumerStatefulWidget，其 element 即 WidgetRef。
  final ConsumerStatefulElement appElement =
      tester.element(find.byType(FushiReaderApp)) as ConsumerStatefulElement;
  final WidgetRef ref = appElement;
  unawaited(
    appModel.openMedia(
      ref: ref,
      mediaSource: ReaderFushiSource.instance,
      item: item,
    ),
  );
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<String> seedReaderBook(
  WidgetTester tester, {
  String fileName = 'test_library.epub',
  bool withRealImages = false,
}) async {
  final AppModel appModel = await readyAppModel(tester);
  await showBooksTab(tester);
  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp).first),
  );

  final Uint8List bytes = EpubGenerator(
    withRealImages: withRealImages,
  ).generate();
  final String bookKey = await EpubImporter.import(
    db: appModel.database,
    bytes: bytes,
    fileName: fileName,
  );
  debugPrint('[fixture] Seeded reader book key=$bookKey ($fileName)');

  container.invalidate(fushiBooksProvider(JapaneseLanguage.instance));

  final Finder bookEntries = find.byWidgetPredicate((Widget w) {
    final Key? key = w.key;
    return key is ValueKey<String> &&
        (key.value.startsWith('book_entry_') ||
            key.value.startsWith('srt_entry_'));
  });
  for (int i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 500));
    if (bookEntries.evaluate().isNotEmpty) {
      debugPrint('[fixture] Book entry visible after ${i * 500}ms');
      return bookKey;
    }
  }
  debugPrint(
    '[fixture] WARNING: seeded book key=$bookKey not visible after 20s',
  );
  return bookKey;
}

Future<bool> seedDictionary(WidgetTester tester) async {
  final AppModel appModel = await readyAppModel(tester);
  if (_hasGeneratedDictionary(appModel)) {
    debugPrint('[fixture] Generated dictionary already installed');
    return true;
  }

  final Directory cacheDir = await getTemporaryDirectory();
  final File dictFile = File('${cacheDir.path}/test_dict.zip');
  if (!dictFile.existsSync()) {
    final File? source = await _findExternalDictionaryFixture();
    if (source == null) {
      await writeGeneratedDictionary(dictFile);
      debugPrint('[fixture] Generated dictionary fixture at ${dictFile.path}');
    } else {
      source.copySync(dictFile.path);
    }
  }

  final ValueNotifier<String> progress = ValueNotifier<String>('');
  bool ok = false;
  try {
    await appModel.dictionaryMaintenance.importDictionary(
      file: dictFile,
      progressNotifier: progress,
      onImportSuccess: () => ok = true,
    );
  } catch (e, stack) {
    debugPrint('[fixture] Dictionary import failed: $e\n$stack');
    return _hasGeneratedDictionary(appModel);
  } finally {
    progress.dispose();
  }

  final bool installed = ok || _hasGeneratedDictionary(appModel);
  debugPrint('[fixture] Dictionary seed success=$installed');
  return installed;
}

/// 装一本只含 [terms]（词形 → 读音）的生成词典，经生产导入路径。
Future<void> seedTermDictionary(
  WidgetTester tester,
  Map<String, String> terms, {
  String title = 'FushiTermFixture',
}) async {
  final AppModel appModel = await readyAppModel(tester);
  final Directory cacheDir = await getTemporaryDirectory();
  final File file = File('${cacheDir.path}/$title.zip');
  await _writeDictionaryZip(
    file,
    title: title,
    terms: <List<dynamic>>[
      for (final (int i, MapEntry<String, String> e) in terms.entries.indexed)
        <dynamic>[
          e.key,
          e.value,
          '',
          '',
          0,
          <String>['${e.key} glossary'],
          i,
          '',
        ],
    ],
  );
  final ValueNotifier<String> progress = ValueNotifier<String>('');
  try {
    await appModel.dictionaryMaintenance.importDictionary(
      file: file,
      progressNotifier: progress,
      onImportSuccess: () {},
    );
  } finally {
    progress.dispose();
  }
  expect(
    appModel.dictRepo.dictionaries.any((d) => d.name == title),
    isTrue,
    reason: '生成词典 $title 须装上：${progress.value}',
  );
}

Future<File> writeGeneratedDictionary(File file) async {
  final List<List<dynamic>> termBank = <List<dynamic>>[
    <dynamic>[
      'testword',
      'testword',
      '',
      '',
      0,
      <String>['Generated dictionary entry used by comprehensive tests.'],
      0,
      '',
    ],
    <dynamic>[
      '\u732b',
      '\u306d\u3053',
      '',
      '',
      0,
      <String>['Generated Japanese lookup entry for comprehensive tests.'],
      1,
      '',
    ],
  ];

  return _writeDictionaryZip(
    file,
    title: 'FushiGeneratedTestDict',
    terms: termBank,
  );
}

Future<File> _writeDictionaryZip(
  File file, {
  required String title,
  required List<List<dynamic>> terms,
}) async {
  final Archive archive = Archive()
    ..addFile(
      _jsonFile('index.json', <String, dynamic>{
        'title': title,
        'format': 3,
        'revision': 'generated-test-1',
        'sequenced': false,
      }),
    )
    ..addFile(_jsonFile('term_bank_1.json', terms));
  final List<int> zipBytes = ZipEncoder().encode(archive)!;
  file.parent.createSync(recursive: true);
  await file.writeAsBytes(zipBytes, flush: true);
  return file;
}

Future<File?> _findExternalDictionaryFixture() async {
  final List<File> candidates = <File>[];

  const String testRoot = String.fromEnvironment('FUSHI_TEST_ROOT');
  if (testRoot.isNotEmpty) {
    candidates.add(
      File(
        '$testRoot${Platform.pathSeparator}fixtures${Platform.pathSeparator}test_dict.zip',
      ),
    );
    candidates.add(File('$testRoot${Platform.pathSeparator}test_dict.zip'));
  }

  candidates.add(File('integration_test/fixtures/test_dict.zip'));

  if (Platform.isAndroid) {
    final Directory? extDir = await getExternalStorageDirectory();
    if (extDir != null) {
      candidates.add(File('${extDir.path}/test_dict.zip'));
    }
    candidates.add(File('/sdcard/Download/test_dict.zip'));
  }

  for (final File file in candidates) {
    if (file.existsSync()) return file;
  }
  return null;
}

bool _hasGeneratedDictionary(AppModel appModel) {
  return appModel.dictRepo.dictionaries.any((dictionary) {
    return dictionary.name == 'FushiGeneratedTestDict' ||
        dictionary.name == 'FushiComprehensiveTestDictionary';
  });
}

ArchiveFile _jsonFile(String name, Object json) {
  final List<int> bytes = utf8.encode(jsonEncode(json));
  return ArchiveFile(name, bytes.length, bytes);
}

/// 落盘目录：`FUSHI_TEST_ROOT/fixtures`（隔离测试根），未设时回退系统临时目录。
///
/// 与 `video_chapter_first_load_test.dart` 同款约定，保证音视频素材落进 e2e
/// 隔离根、可被 runner 取证 / 清理。
Future<Directory> _fixturesDir() async {
  const String testRoot = String.fromEnvironment('FUSHI_TEST_ROOT');
  final Directory dir = testRoot.isEmpty
      ? await Directory.systemTemp.createTemp('fushi_fixtures_')
      : Directory('$testRoot${Platform.pathSeparator}fixtures');
  await dir.create(recursive: true);
  return dir;
}

/// 程序化播种一本有声书（合成 EPUB + cue + 静音音频），返回 bookKey。
///
/// 流程：[buildSampleCues] → [buildAudiobookEpubBytes] → [EpubImporter.import]
/// 拿真实 bookKey → [generateSilentAudio] 落 fixtures → [AudiobookRepository]
/// 写 [Audiobook] 元数据 + [AudiobookRepository.saveCues] cue → invalidate 书架
/// provider → 轮询书卡出现（与 [seedReaderBook] 一致：轮询失败不抛、打 warning）。
///
/// 有声书是「EPUB + 挂载的 cue/音频」，故书架以普通 `book_entry_` 形态呈现
/// （与 [seedReaderBook] 同一 [fushiBooksProvider] 列表）。
Future<String> seedAudiobook(
  WidgetTester tester, {
  String title = 'Fushi Test Audiobook',
  Duration audioDuration = const Duration(seconds: 3),
  int cueCount = 5,
}) async {
  final AppModel appModel = await readyAppModel(tester);
  await showBooksTab(tester);
  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp).first),
  );

  // 先用占位 bookKey 造 cue/EPUB；导入后拿到真实 bookKey 再回填 cue 的 bookKey。
  final List<AudioCue> seedCues = buildSampleCues(
    bookKey: 'pending',
    chapterHref: kFixtureChapterHref,
    count: cueCount,
  );
  final Uint8List epubBytes = await buildAudiobookEpubBytes(
    title: title,
    cues: seedCues,
  );
  final String bookKey = await EpubImporter.import(
    db: appModel.database,
    bytes: epubBytes,
    fileName: '$title.epub',
  );
  debugPrint('[fixture] Seeded audiobook epub key=$bookKey ($title)');

  final Directory dir = await _fixturesDir();
  final String audioPath = '${dir.path}${Platform.pathSeparator}$bookKey.m4a';
  final File audioFile = await generateSilentAudio(
    outPath: audioPath,
    duration: audioDuration,
  );

  // 用真实 bookKey 重建 cue（chapterHref 与 EPUB 内 spine 一致）。
  final List<AudioCue> cues = buildSampleCues(
    bookKey: bookKey,
    chapterHref: kFixtureChapterHref,
    count: cueCount,
  );

  final AudiobookRepository repo = AudiobookRepository(appModel.database);
  // 窄写入：repository 没有「写一整行」的入口（BUG-1678），播种也按动作拆开。
  await repo.replaceAlignment(
    bookKey: bookKey,
    format: 'srt',
    path: rootRegistry.toStored(audioPath),
  );
  await repo.replaceAudio(
    bookKey: bookKey,
    audioPaths: <String>[audioFile.path],
  );
  await repo.saveCues(bookKey: bookKey, cues: cues);
  debugPrint('[fixture] Saved audiobook meta + ${cues.length} cues');

  container.invalidate(fushiBooksProvider(JapaneseLanguage.instance));

  final Finder bookEntries = find.byWidgetPredicate((Widget w) {
    final Key? key = w.key;
    return key is ValueKey<String> &&
        (key.value.startsWith('book_entry_') ||
            key.value.startsWith('srt_entry_'));
  });
  for (int i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 500));
    if (bookEntries.evaluate().isNotEmpty) {
      debugPrint('[fixture] Audiobook entry visible after ${i * 500}ms');
      return bookKey;
    }
  }
  debugPrint(
    '[fixture] WARNING: seeded audiobook key=$bookKey not visible after 20s',
  );
  return bookKey;
}

/// 程序化播种一个视频（ffmpeg 造 mp4），返回 bookUid。
///
/// 流程：[generateTestVideo] 落 fixtures → [singleVideoBookUid] 算 uid →
/// [FushiDatabase.upsertVideoBook] 写元数据 → invalidate（best-effort）→
/// 轮询视频卡出现（与 [seedReaderBook] 一致：轮询失败不抛、打 warning）。
///
/// 视频库列表是 [home_video_page] 页内 `repo.listAll()` 的 FutureBuilder（非
/// Riverpod 列表 provider），仅 `filteredVideoBookUidsProvider` 受 tag 影响；故
/// 视频卡通常在 e2e 打开视频页（`initState` 重新 `listAll`）后才出现，这里轮询
/// 仅作 best-effort，未见也只 warning 返回 uid，不阻断 seed。
Future<String> seedVideo(
  WidgetTester tester, {
  String title = 'Fushi Test Video',
}) async {
  final AppModel appModel = await readyAppModel(tester);
  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp).first),
  );

  final Directory dir = await _fixturesDir();
  final String videoPath = '${dir.path}${Platform.pathSeparator}$title.mp4';
  final File videoFile = await generateTestVideo(outPath: videoPath);
  final String bookUid = singleVideoBookUid(videoFile.path);
  debugPrint('[fixture] Seeded video uid=$bookUid ($title)');

  final VideoBookRepository repo = VideoBookRepository(appModel.database);
  await repo.database.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value(bookUid),
      title: Value(title),
      videoPath: Value(rootRegistry.toStored(videoFile.absolute.path)),
    ),
  );

  // 视频页用 initState 一次性 FutureBuilder（IndexedStack 保活），seed 晚于首次
  // 查询不会自动重查 → 经测试钩子 debugRefreshVideos 强制重查让视频出现；tag 筛选
  // provider 也刷一下（无害 best-effort）。
  container.invalidate(filteredVideoBookUidsProvider);
  HomeVideoPage.debugRefreshVideos?.call();
  await tester.pump();

  final Finder videoCard = find.byKey(ValueKey<String>('home_video_$bookUid'));
  for (int i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 500));
    if (videoCard.evaluate().isNotEmpty) {
      debugPrint('[fixture] Video card visible after ${i * 500}ms');
      return bookUid;
    }
  }
  debugPrint(
    '[fixture] WARNING: seeded video uid=$bookUid not visible after 20s '
    '(expected if video page not yet open)',
  );
  return bookUid;
}
