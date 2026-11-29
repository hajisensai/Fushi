// BUG-5623 real-app probe (Windows off-screen runner): opening a manga chapter
// or volume and closing it without turning a page must not re-stamp its
// progress. Chapter states (`manga_chapter_states`) and book positions
// (`reader_positions`) sync last-writer-wins on `updatedAt`, so a re-stamp on a
// device that only peeked at a chapter overrides further reading elsewhere.
//
// One run on a fresh database (a new -RunId each time; the runner's isolated
// root, database included, is kept per run id):
//   - an online (Mihon) shelf row through the app's "add to library" path, its
//     chapters laid out as finished downloads (no source is contacted), chapter
//     states and the book position seeded with old timestamps;
//   - two local volumes (spread and webtoon) with old saved positions.
// The reader is opened the way the series page does (`selectChapter`, then
// `MangaFushiSource.buildChapterLaunchPage` with the shelf `MediaItem`) and
// closed with Escape (the reader's own back-or-exit path, PopScope flush).
// Pages are turned with PageDown. Every step prints the DB values before and
// after; failures are collected and asserted at the end so one run reports all.
//
// A wide window shows spreads ([0], [1,2], [3,4], [5,6], [7]); a chapter saved
// on the second page of a spread (page 4) is the "synced from a single-page
// device" case.
//
//   & .\tool\run_windows_itest.ps1 `
//     -Target integration_test/manga_chapter_close_restamp_probe_itest.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/sync/book_exit_sync_scope.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/generate_test_image.dart';
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _kTag = '[manga-restamp-probe]';
const int _kChapterCount = 6;
const int _kPages = 8;
const Key _kContentReadyKey = ValueKey<String>('manga_content_ready');

String _chapterKey(int n) => '/manga/restamp-probe/chapter-$n';

OnlineMangaLibraryEntry _entry() => OnlineMangaLibraryEntry(
  runtime: OnlineMangaRuntimeKind.mihon,
  extensionPackage: 'eu.kanade.tachiyomi.extension.all.restampprobe',
  sourceId: '7300000000000005623',
  series: const OnlineMangaSeries(
    key: '/manga/restamp-probe',
    title: 'Restamp Probe (online)',
    raw: <String, Object?>{'url': '/manga/restamp-probe'},
  ),
  chapters: <OnlineMangaChapter>[
    for (int n = _kChapterCount; n >= 1; n--)
      OnlineMangaChapter(
        key: _chapterKey(n),
        name: 'Chapter $n',
        number: n.toDouble(),
        raw: <String, Object?>{'url': _chapterKey(n)},
      ),
  ],
);

final List<String> _failures = <String>[];

void _check(bool ok, String what) {
  debugPrint('$_kTag CHECK ${ok ? 'PASS' : 'FAIL'} | $what');
  if (!ok) _failures.add(what);
}

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  final DateTime end = DateTime.now().add(total);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<bool> _waitFor(
  WidgetTester tester,
  bool Function() ready, {
  int polls = 160,
}) async {
  for (int i = 0; i < polls; i++) {
    if (ready()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return ready();
}

ReaderSessionSnapshot? _snapshot() =>
    readerSessionRemotes.current.value?.snapshot();

Future<List<Map<String, Object?>>> _writePages(
  Directory images,
  int seed,
) async {
  await images.create(recursive: true);
  const TestImageGenerator generator = TestImageGenerator();
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
  for (int i = 0; i < _kPages; i++) {
    final String name = 'page-${(i + 1).toString().padLeft(6, '0')}.png';
    await File(
      p.join(images.path, name),
    ).writeAsBytes(generator.pngBytes(width: 600, height: 900, seed: seed + i));
    pages.add(<String, Object?>{
      'url': name,
      'width': 600,
      'height': 900,
      'blocks': <Object?>[],
    });
  }
  return pages;
}

Future<void> _writeDownloadedChapter(
  String bookDir,
  String key,
  int seed,
) async {
  final Directory chapterDir = mangaChapterDirectory(bookDir, key);
  final List<Map<String, Object?>> pages = await _writePages(
    mangaChapterImagesDirectory(chapterDir),
    seed,
  );
  for (final Map<String, Object?> page in pages) {
    page['url'] = '${MangaStorage.kImagesDirName}/${page['url']}';
  }
  await mangaChapterJsonFile(
    chapterDir,
  ).writeAsString(jsonEncode(<String, Object?>{'pages': pages}));
}

Future<EpubBookRow> _addLocalVolume(
  AppModel appModel,
  String bookKey,
  String title,
  String mode,
  int seed,
) async {
  final String bookDir = await MangaStorage.bookPath(bookKey);
  final List<Map<String, Object?>> pages = await _writePages(
    Directory(p.join(bookDir, MangaStorage.kImagesDirName)),
    seed,
  );
  await File(
    p.join(bookDir, MangaStorage.kMangaJsonFileName),
  ).writeAsString(jsonEncode(<String, Object?>{'pages': pages}));
  await appModel.database.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: title,
      epubPath: MangaStorage.kMangaJsonFileName,
      extractDir: bookDir,
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: DateTime.now().millisecondsSinceEpoch,
      format: const Value<String>('manga'),
    ),
  );
  final EpubBookRow row = (await appModel.database.getEpubBook(bookKey))!;
  await appModel.database.setMangaReaderOverride(row.uid, <String, Object?>{
    'ocrTrigger': 'manual',
    'direction': 'ltr',
    'mode': mode,
    'autoMode': false,
    'downloadAhead': false,
  });
  return row;
}

Future<void> _seedPosition(
  AppModel appModel,
  String uid,
  int page,
  int charOffset,
  int updatedAt,
) => appModel.database.upsertReaderPosition(
  ReaderPositionsCompanion(
    bookUid: Value<String>(uid),
    sectionIndex: Value<int>(page),
    normCharOffset: const Value<int>(0),
    charOffset: Value<int>(charOffset),
    updatedAt: Value<int>(updatedAt),
  ),
);

Future<void> _seedState(
  AppModel appModel,
  String uid,
  int n, {
  required int lastPage,
  required int updatedAt,
  int lastFraction = -1,
  int? readAt,
}) => appModel.database.upsertMangaChapterStatesWhere(
  bookUid: uid,
  rows: <MangaChapterStateRow>[
    MangaChapterStateRow(
      bookUid: uid,
      chapterKey: _chapterKey(n),
      lastPage: lastPage,
      lastFraction: lastFraction,
      pageCount: _kPages,
      readAt: readAt,
      updatedAt: updatedAt,
    ),
  ],
  replaces: (_, _) => true,
);

String _fmtState(MangaChapterStateRow? s) => s == null
    ? '<no row>'
    : 'lastPage=${s.lastPage} lastFraction=${s.lastFraction} '
          'pageCount=${s.pageCount} readAt=${s.readAt} updatedAt=${s.updatedAt}';

String _fmtPos(ReaderPositionRow? r) => r == null
    ? '<no row>'
    : 'sectionIndex=${r.sectionIndex} charOffset=${r.charOffset} '
          'updatedAt=${r.updatedAt}';

Future<MangaChapterStateRow?> _state(AppModel appModel, String uid, int n) =>
    appModel.database.getMangaChapterState(
      bookUid: uid,
      chapterKey: _chapterKey(n),
    );

Future<void> _pushReader(
  WidgetTester tester,
  AppModel appModel,
  Widget Function() build,
  String shot,
) async {
  final NavigatorState navigator = appModel.navigatorKey.currentState!;
  final BuildContext navContext = navigator.context;
  unawaited(
    navigator.push(
      adaptivePageRoute<void>(
        context: navContext,
        builder: (BuildContext context) => build(),
      ),
    ),
  );
  final bool ready = await _waitFor(
    tester,
    () => find.byKey(_kContentReadyKey).evaluate().isNotEmpty,
  );
  expect(ready, isTrue, reason: 'manga reader content never became ready');
  await _waitFor(tester, () {
    final ReaderSessionSnapshot? s = _snapshot();
    return s != null && s.contentReady && s.pageIndex != null;
  });
  // Longer than the 600 ms progress debounce: a window-ready / restore report
  // of the landing position has had its chance to write.
  await _pumpFor(tester, const Duration(seconds: 3));
  await captureFlutterFrame(tester, shot);
}

Future<int> _openChapter(
  WidgetTester tester,
  AppModel appModel,
  EpubBookRow row,
  int n,
) async {
  final OnlineMangaLibraryService service = appModel.onlineMangaLibraryService(
    OnlineMangaRuntimeKind.mihon,
  );
  final EpubBookRow current = (await appModel.database.getEpubBook(
    row.bookKey,
  ))!;
  final OnlineMangaLibraryEntry selected = await service.selectChapter(
    bookKey: row.bookKey,
    entry: OnlineMangaLibraryEntry.tryParse(current.sourceMetadata)!,
    chapterKey: _chapterKey(n),
  );
  final MediaItem? item = await ReaderFushiSource.instance.mediaItemForBookKey(
    row.bookKey,
  );
  expect(item, isNotNull, reason: 'shelf MediaItem for the online row');
  await _pushReader(
    tester,
    appModel,
    () => MangaFushiSource.instance.buildChapterLaunchPage(
      item: item,
      chapterIndex: selected.currentChapterIndex,
    ),
    'restamp-open-ch$n',
  );
  final int page = _snapshot()?.pageIndex ?? -1;
  debugPrint('$_kTag opened ch$n on page $page of ${_snapshot()?.pageCount}');
  return page;
}

Future<int> _openVolume(
  WidgetTester tester,
  AppModel appModel,
  EpubBookRow row,
  String shot,
) async {
  final MediaItem? item = await ReaderFushiSource.instance.mediaItemForBookKey(
    row.bookKey,
  );
  expect(item, isNotNull, reason: 'shelf MediaItem for ${row.title}');
  await _pushReader(
    tester,
    appModel,
    () => MangaFushiSource.instance.buildChapterLaunchPage(item: item),
    shot,
  );
  final int page = _snapshot()?.pageIndex ?? -1;
  debugPrint('$_kTag opened "${row.title}" on page $page');
  return page;
}

/// Escape = the reader's back-or-exit action (PopScope flush, then pop).
Future<void> _closeWithEscape(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  final bool closed = await _waitFor(
    tester,
    () => find.byType(MangaFushiPage).evaluate().isEmpty,
    polls: 60,
  );
  _check(closed, 'Escape closes the reader');
  if (!closed) {
    // Keep the run going so later steps still report.
    final NavigatorState navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    await navigator.maybePop();
    await _waitFor(
      tester,
      () => find.byType(MangaFushiPage).evaluate().isEmpty,
    );
  }
  await _pumpFor(tester, const Duration(milliseconds: 500));
  await BookExitSyncScope.instance.drain();
  await _pumpFor(tester, const Duration(seconds: 1));
}

Future<void> _pageDown(WidgetTester tester, int times) async {
  for (int i = 0; i < times; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _pumpFor(tester, const Duration(milliseconds: 900));
  }
  // Past the progress debounce.
  await _pumpFor(tester, const Duration(seconds: 1));
}

Future<int> _pageToEnd(WidgetTester tester) async {
  int last = -1;
  int stuck = 0;
  for (int i = 0; i < 20; i++) {
    final int page = _snapshot()?.pageIndex ?? -1;
    if (page >= _kPages - 1) break;
    stuck = page == last ? stuck + 1 : 0;
    if (stuck >= 3) break;
    last = page;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _pumpFor(tester, const Duration(milliseconds: 900));
  }
  await _pumpFor(tester, const Duration(seconds: 1));
  return _snapshot()?.pageIndex ?? -1;
}

/// Shelf "recent" proxy: book positions newest first.
Future<List<String>> _recentOrder(
  AppModel appModel,
  Map<String, String> titleByUid,
) async {
  final List<ReaderPositionRow> all = await appModel.database
      .getAllReaderPositions();
  all.sort(
    (ReaderPositionRow a, ReaderPositionRow b) =>
        b.updatedAt.compareTo(a.updatedAt),
  );
  return <String>[
    for (final ReaderPositionRow r in all)
      if (titleByUid.containsKey(r.bookUid)) titleByUid[r.bookUid]!,
  ];
}

Future<int> _resumeChapterNumber(AppModel appModel, EpubBookRow row) async {
  final EpubBookRow current = (await appModel.database.getEpubBook(
    row.bookKey,
  ))!;
  final OnlineMangaLibraryEntry entry = OnlineMangaLibraryEntry.tryParse(
    current.sourceMetadata,
  )!;
  final int index = OnlineMangaLibraryService.resumeChapterIndex(
    entry,
    await appModel.database.getMangaChapterStates(row.uid),
    target: MangaResumeTargetKey.fromKey(appModel.mangaResumeTarget),
  );
  return index < 0 ? -1 : entry.chapters[index].number!.round();
}

Future<void> _shotSeriesPage(
  WidgetTester tester,
  AppModel appModel,
  EpubBookRow row,
  String shot,
) async {
  final MediaItem? item = await ReaderFushiSource.instance.mediaItemForBookKey(
    row.bookKey,
  );
  final NavigatorState navigator = appModel.navigatorKey.currentState!;
  unawaited(
    navigator.push(
      MaterialPageRoute<void>(
        builder: (BuildContext _) => MangaSeriesPage(
          target: ShelfMangaSeriesTarget(row.bookKey, item: item),
        ),
      ),
    ),
  );
  await _waitFor(
    tester,
    () => find.byType(MangaSeriesPage).evaluate().isNotEmpty,
  );
  await _pumpFor(tester, const Duration(seconds: 3));
  await captureFlutterFrame(tester, shot);
  await navigator.maybePop();
  await _waitFor(tester, () => find.byType(MangaSeriesPage).evaluate().isEmpty);
  await _pumpFor(tester, const Duration(seconds: 1));
}

Future<void> _shotShelf(WidgetTester tester, String shot) async {
  HomePage.debugSelectTab?.call(HomeTab.manga);
  await _pumpFor(tester, const Duration(seconds: 2));
  await captureFlutterFrame(tester, '$shot-manga-tab');
  HomePage.debugSelectTab?.call(HomeTab.home);
  await _pumpFor(tester, const Duration(seconds: 2));
  await captureFlutterFrame(tester, '$shot-home-tab');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('BUG-5623: open + close without paging keeps progress clocks', (
    WidgetTester tester,
  ) async {
    await runFushiItest(
      label: 'manga-restamp-probe',
      body: () async {
        await launchFushiTestApp();
        expect(await waitForHome(tester), isTrue);
        await tester.pump(const Duration(seconds: 2));
        final AppModel appModel = await enableFocusNavigation(tester);
        final FushiDatabase db = appModel.database;
        debugPrint(
          '$_kTag window=${tester.view.physicalSize} '
          'resumeTarget=${appModel.mangaResumeTarget}',
        );

        // ── fixtures ────────────────────────────────────────────────────
        final OnlineMangaLibraryService service = appModel
            .onlineMangaLibraryService(OnlineMangaRuntimeKind.mihon);
        // The seeded clocks are the baseline of every check: a database left
        // by an earlier run (same -RunId) would not start from them.
        expect(
          await service.find(_entry()),
          isNull,
          reason: 'needs a fresh database: pass a new -RunId',
        );
        final EpubBookRow online = await service.add(_entry());
        for (int n = 1; n <= _kChapterCount; n++) {
          await _writeDownloadedChapter(
            online.extractDir,
            _chapterKey(n),
            n * 100,
          );
        }
        Future<void> setOnlineMode(String mode) =>
            db.setMangaReaderOverride(online.uid, <String, Object?>{
              'ocrTrigger': 'manual',
              'direction': 'ltr',
              'mode': mode,
              'autoMode': false,
              'downloadAhead': false,
              'skipRead': false,
            });
        await setOnlineMode('spread');
        final String uid = online.uid;
        // ch1 finished, ch2 half-read on a first-of-spread page, ch3 half-read
        // on a second-of-spread page, ch4 never read, ch5 webtoon later.
        await _seedState(
          appModel,
          uid,
          1,
          lastPage: 7,
          readAt: 2000,
          updatedAt: 2000,
        );
        await _seedState(appModel, uid, 2, lastPage: 3, updatedAt: 3000);
        await _seedState(appModel, uid, 3, lastPage: 4, updatedAt: 3500);
        await _seedPosition(appModel, uid, 4, 0, 3500);

        final EpubBookRow volume = await _addLocalVolume(
          appModel,
          'restamp-probe-volume',
          'Restamp Probe (volume)',
          'spread',
          900,
        );
        await _seedPosition(appModel, volume.uid, 3, 0, 5000);
        final EpubBookRow strip = await _addLocalVolume(
          appModel,
          'restamp-probe-webtoon',
          'Restamp Probe (webtoon volume)',
          'webtoon',
          1700,
        );
        await _seedPosition(appModel, strip.uid, 2, 500, 4000);
        final Map<String, String> titles = <String, String>{
          uid: 'online',
          volume.uid: 'volume',
          strip.uid: 'webtoon-volume',
        };
        for (int n = 1; n <= 4; n++) {
          debugPrint(
            '$_kTag seed ch$n ${_fmtState(await _state(appModel, uid, n))}',
          );
        }
        debugPrint(
          '$_kTag seed online pos ${_fmtPos(await db.getReaderPosition(uid))}',
        );
        final List<String> recentBefore = await _recentOrder(appModel, titles);
        final int resumeBefore = await _resumeChapterNumber(appModel, online);
        debugPrint(
          '$_kTag recent before: $recentBefore; continue -> ch$resumeBefore',
        );
        await _shotSeriesPage(
          tester,
          appModel,
          online,
          'restamp-series-before',
        );
        await _shotShelf(tester, 'restamp-shelf-before');

        Future<void> openCloseChapter(
          int n,
          String label, {
          int? expectPage,
        }) async {
          final MangaChapterStateRow? before = await _state(appModel, uid, n);
          final ReaderPositionRow? posBefore = await db.getReaderPosition(uid);
          debugPrint(
            '$_kTag [$label] before ch$n ${_fmtState(before)} | pos ${_fmtPos(posBefore)}',
          );
          final int landed = await _openChapter(tester, appModel, online, n);
          if (expectPage != null) {
            _check(
              landed == expectPage,
              '[$label] ch$n lands on page $expectPage (got $landed)',
            );
          }
          await _closeWithEscape(tester);
          final MangaChapterStateRow? after = await _state(appModel, uid, n);
          final ReaderPositionRow? posAfter = await db.getReaderPosition(uid);
          debugPrint(
            '$_kTag [$label] after  ch$n ${_fmtState(after)} | pos ${_fmtPos(posAfter)}',
          );
          _check(
            _fmtState(before) == _fmtState(after),
            '[$label] ch$n chapter state unchanged',
          );
          _check(
            _fmtPos(posBefore) == _fmtPos(posAfter),
            '[$label] online book position unchanged',
          );
        }

        // 1. half-read chapter, saved on the first page of a spread.
        await openCloseChapter(2, 'check1-half-read', expectPage: 3);
        // 1b. half-read chapter saved on the second page of a spread (page 4,
        // as a single-page device would sync it): lands on spread [3,4].
        await openCloseChapter(3, 'check1b-half-read-second-of-spread');
        // 2. never-read chapter: no row.
        await openCloseChapter(4, 'check2-never-read', expectPage: 0);
        // 3. finished chapter: reopens on page 0.
        await openCloseChapter(1, 'check3-finished', expectPage: 0);

        // 7 (part 1). nothing moved: recent order and continue reading.
        final List<String> recentAfterPeeks = await _recentOrder(
          appModel,
          titles,
        );
        final int resumeAfterPeeks = await _resumeChapterNumber(
          appModel,
          online,
        );
        debugPrint(
          '$_kTag recent after peeks: $recentAfterPeeks; continue -> ch$resumeAfterPeeks',
        );
        _check(
          recentAfterPeeks.join(',') == recentBefore.join(','),
          '[check7] recent order unchanged after peeks',
        );
        _check(
          resumeAfterPeeks == resumeBefore,
          '[check7] continue reading unchanged after peeks (ch$resumeBefore)',
        );
        await _shotSeriesPage(
          tester,
          appModel,
          online,
          'restamp-series-after-peeks',
        );
        await _shotShelf(tester, 'restamp-shelf-after-peeks');

        // 6. local volume: open at saved page, close; then page and close.
        {
          final ReaderPositionRow? before = await db.getReaderPosition(
            volume.uid,
          );
          final int landed = await _openVolume(
            tester,
            appModel,
            volume,
            'restamp-open-volume',
          );
          _check(
            landed == 3,
            '[check6] volume lands on saved page 3 (got $landed)',
          );
          await _closeWithEscape(tester);
          final ReaderPositionRow? after = await db.getReaderPosition(
            volume.uid,
          );
          debugPrint(
            '$_kTag [check6-peek] volume ${_fmtPos(before)} -> ${_fmtPos(after)}',
          );
          _check(
            _fmtPos(before) == _fmtPos(after),
            '[check6] volume position unchanged on peek',
          );
        }

        // 8. webtoon: local volume with a saved in-page offset, then an online
        // chapter in webtoon mode.
        {
          final ReaderPositionRow? before = await db.getReaderPosition(
            strip.uid,
          );
          final int landed = await _openVolume(
            tester,
            appModel,
            strip,
            'restamp-open-webtoon-volume',
          );
          debugPrint('$_kTag [check8] webtoon volume landed page $landed');
          await _closeWithEscape(tester);
          final ReaderPositionRow? after = await db.getReaderPosition(
            strip.uid,
          );
          debugPrint(
            '$_kTag [check8-volume] ${_fmtPos(before)} -> ${_fmtPos(after)}',
          );
          _check(
            _fmtPos(before) == _fmtPos(after),
            '[check8] webtoon volume position unchanged on peek',
          );
        }
        await setOnlineMode('webtoon');
        await _seedState(
          appModel,
          uid,
          5,
          lastPage: 2,
          lastFraction: 0,
          updatedAt: 3200,
        );
        await openCloseChapter(5, 'check8-webtoon-chapter', expectPage: 2);
        await setOnlineMode('spread');

        // 4. one page turn: writes, clock moves.
        {
          final MangaChapterStateRow? before = await _state(appModel, uid, 2);
          final ReaderPositionRow? posBefore = await db.getReaderPosition(uid);
          final int landed = await _openChapter(tester, appModel, online, 2);
          await _pageDown(tester, 1);
          final int reached = _snapshot()?.pageIndex ?? -1;
          await _closeWithEscape(tester);
          final MangaChapterStateRow? after = await _state(appModel, uid, 2);
          final ReaderPositionRow? posAfter = await db.getReaderPosition(uid);
          debugPrint(
            '$_kTag [check4] ch2 $landed -> $reached: ${_fmtState(before)} -> ${_fmtState(after)}',
          );
          debugPrint(
            '$_kTag [check4] pos ${_fmtPos(posBefore)} -> ${_fmtPos(posAfter)}',
          );
          _check(
            after != null && after.lastPage == reached && reached != landed,
            '[check4] ch2 lastPage moved to $reached',
          );
          _check(
            after != null && after.updatedAt > before!.updatedAt,
            '[check4] ch2 updatedAt moved',
          );
          _check(
            posAfter != null && posAfter.updatedAt > posBefore!.updatedAt,
            '[check4] online book position updatedAt moved',
          );
        }

        // 5a. first finish: never-read ch4 read to the last page.
        {
          final int t0 = DateTime.now().millisecondsSinceEpoch;
          await _openChapter(tester, appModel, online, 4);
          final int reached = await _pageToEnd(tester);
          await _closeWithEscape(tester);
          final MangaChapterStateRow? after = await _state(appModel, uid, 4);
          debugPrint(
            '$_kTag [check5-first] ch4 reached $reached: ${_fmtState(after)}',
          );
          _check(
            after != null && after.readAt != null && after.readAt! >= t0,
            '[check5] ch4 readAt set on first finish',
          );
          _check(
            after != null && after.updatedAt >= t0,
            '[check5] ch4 updatedAt moved',
          );
        }
        // 5b. re-read of the finished ch1 (reopens on page 0, read to the end).
        {
          final MangaChapterStateRow? before = await _state(appModel, uid, 1);
          final int t0 = DateTime.now().millisecondsSinceEpoch;
          await _openChapter(tester, appModel, online, 1);
          final int reached = await _pageToEnd(tester);
          await _closeWithEscape(tester);
          final MangaChapterStateRow? after = await _state(appModel, uid, 1);
          debugPrint(
            '$_kTag [check5-reread] ch1 reached $reached: ${_fmtState(before)} -> ${_fmtState(after)}',
          );
          _check(
            after != null && after.readAt != null && after.readAt! >= t0,
            '[check5] ch1 readAt updated on re-read',
          );
          _check(
            after != null && after.updatedAt >= t0,
            '[check5] ch1 updatedAt moved on re-read',
          );
        }

        // 6 (part 2). local volume: page then close moves the clock.
        {
          final ReaderPositionRow? before = await db.getReaderPosition(
            volume.uid,
          );
          await _openVolume(tester, appModel, volume, 'restamp-open-volume-2');
          await _pageDown(tester, 1);
          final int reached = _snapshot()?.pageIndex ?? -1;
          await _closeWithEscape(tester);
          final ReaderPositionRow? after = await db.getReaderPosition(
            volume.uid,
          );
          debugPrint(
            '$_kTag [check6-page] volume reached $reached: ${_fmtPos(before)} -> ${_fmtPos(after)}',
          );
          _check(
            after != null &&
                after.updatedAt > before!.updatedAt &&
                after.sectionIndex == reached,
            '[check6] volume position written after paging',
          );
        }

        final List<String> recentEnd = await _recentOrder(appModel, titles);
        final int resumeEnd = await _resumeChapterNumber(appModel, online);
        debugPrint(
          '$_kTag recent at end: $recentEnd; continue -> ch$resumeEnd',
        );
        await _shotSeriesPage(tester, appModel, online, 'restamp-series-end');
        await _shotShelf(tester, 'restamp-shelf-end');

        debugPrint('$_kTag failures: ${_failures.length}');
        for (final String f in _failures) {
          debugPrint('$_kTag FAILED | $f');
        }
        expect(_failures, isEmpty);
      },
    );
  });
}
