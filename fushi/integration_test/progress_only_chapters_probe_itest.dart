// Progress-only chapter states of online-source manga on an interconnect host:
// real-app probe (Windows off-screen runner). Design:
// docs/specs/2026-11-28-progress-only-books-design.md section 7.
// Sibling of progress_only_sync_probe_itest.dart (books / videos).
//
// One run = one client step against a real, separately running host
// (`fushi_server` built from the branch under test). Several runs make the
// scenario; reuse the same `-RunId` to come back to the same client database.
// No website or extension is contacted: chapter sync never talks to the source,
// and the chapters the reader opens are laid out as downloaded chapters.
//
//   1. put the probe series on the shelf when it is missing, one shelf row per
//      runtime in FUSHI_PROBE_RUNTIMES, through the app's "add to library" path
//      (`AppModel.onlineMangaLibraryService(runtime).add(entry)`); the Mihon row
//      also gets its chapters laid out on disk like finished downloads;
//   2. pair with the host when a pair link is given;
//   3. manual full sync (the "Sync now" path, `runManualFullSync`);
//   4. check FUSHI_PROBE_EXPECT_* against the eligible rows (Mihon / web), and
//      open the Mihon row's reader on the expected chapter: it must resume on
//      the synced page;
//   5. FUSHI_PROBE_MARK_READ: mark chapters 1..N read on every row the way the
//      series page's "mark this and earlier read" does
//      (`FushiDatabase.markMangaChaptersRead`);
//   6. FUSHI_PROBE_READS: read chapters. Mihon row: the real reader
//      (`MangaFushiPage` with the shelf `MediaItem`, chapter chosen through
//      `OnlineMangaLibraryService.selectChapter` like the series page), PageDown
//      to the page, Back = the reader's own exit (position + chapter state write,
//      then the exit-book sync). Other rows: the same chapter-state write the
//      reader makes (`FushiDatabase.saveMangaChapterState`);
//   7. manual full sync again unless FUSHI_PROBE_SKIP_SYNC2 is set.
//
// Every environment value comes from a dart-define; there are no local defaults:
//   FUSHI_PROBE_RUNTIMES        `+`-separated shelf rows to keep: mihon, web,
//                               kavita, aidoku (default mihon)
//   FUSHI_PROBE_PAIR_LINK_FILE  text file with a `fushi://pair?...` link
//   FUSHI_PROBE_EXPECT_READ     chapters 1..N must be read, N+1 unread
//   FUSHI_PROBE_EXPECT_CHAPTER  chapter number whose page is checked
//   FUSHI_PROBE_EXPECT_PAGE     0-based page that chapter must be on
//   FUSHI_PROBE_MARK_READ       mark chapters 1..N read
//   FUSHI_PROBE_READS           `+`-separated `<chapter>:<page|end>` steps
//   FUSHI_PROBE_SKIP_SYNC2      1 = no manual sync after the actions (the
//                               reader's exit-book sync is the only push)
//   FUSHI_PROBE_EXPECT_PEER_GAP peer gap the last sync must report
//
// Interaction is focus / key driven only (PageDown and Back); no taps. A wide
// window shows spreads, so PageDown moves two pages after the first page: pick
// odd target pages (1, 3, 5) to land exactly.
//
// Example (PowerShell, in fushi/; several dart-defines as one array):
//   & .\tool\run_windows_itest.ps1 -RunId poc-client-a `
//     -Target integration_test/progress_only_chapters_probe_itest.dart `
//     -DartDefine @('FUSHI_PROBE_RUNTIMES=mihon+web',
//                   'FUSHI_PROBE_PAIR_LINK_FILE=<pair-link.txt>',
//                   'FUSHI_PROBE_MARK_READ=3', 'FUSHI_PROBE_READS=4:3')
// Host side: `fushi_server ctl pairing link` and `ctl progress-only ls`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/kavita/kavita_library_adapter.dart'
    show kKavitaMangaPackage;
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/sync/book_exit_sync_scope.dart';
import 'package:fushi/src/sync/interconnect_link_pairing.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_message_dialog.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/sync/interconnect_device_name.dart'
    show resolveInterconnectDeviceName;
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/generate_test_image.dart';
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _kTag = '[progress-only-chapters-probe]';

const String _kRuntimes = String.fromEnvironment(
  'FUSHI_PROBE_RUNTIMES',
  defaultValue: 'mihon',
);
const String _kPairLinkFile = String.fromEnvironment(
  'FUSHI_PROBE_PAIR_LINK_FILE',
);
const int _kExpectRead = int.fromEnvironment(
  'FUSHI_PROBE_EXPECT_READ',
  defaultValue: -1,
);
const int _kExpectChapter = int.fromEnvironment(
  'FUSHI_PROBE_EXPECT_CHAPTER',
  defaultValue: -1,
);
const int _kExpectPage = int.fromEnvironment(
  'FUSHI_PROBE_EXPECT_PAGE',
  defaultValue: -1,
);
const int _kMarkRead = int.fromEnvironment(
  'FUSHI_PROBE_MARK_READ',
  defaultValue: 0,
);
const String _kReads = String.fromEnvironment('FUSHI_PROBE_READS');
const bool _kSkipSync2 =
    String.fromEnvironment('FUSHI_PROBE_SKIP_SYNC2') == '1';
const String _kExpectPeerGap = String.fromEnvironment(
  'FUSHI_PROBE_EXPECT_PEER_GAP',
);

const int _kChapterCount = 6;
const int _kPagesPerChapter = 8;
const Key _kContentReadyKey = ValueKey<String>('manga_content_ready');

/// Chapters newest first, the order sources return them in.
List<OnlineMangaChapter> _chapters(String Function(int number) keyOf) =>
    <OnlineMangaChapter>[
      for (int n = _kChapterCount; n >= 1; n--)
        OnlineMangaChapter(
          key: keyOf(n),
          name: 'Chapter $n',
          number: n.toDouble(),
          raw: <String, Object?>{'url': keyOf(n)},
        ),
    ];

/// The same series identity on every device, per runtime.
OnlineMangaLibraryEntry _entryFor(OnlineMangaRuntimeKind runtime) {
  switch (runtime) {
    case OnlineMangaRuntimeKind.mihon:
      return OnlineMangaLibraryEntry(
        runtime: runtime,
        extensionPackage: 'eu.kanade.tachiyomi.extension.all.probe',
        sourceId: '7300000000000000001',
        series: const OnlineMangaSeries(
          key: '/manga/probe-series',
          title: 'Probe Online Manga (Mihon)',
          raw: <String, Object?>{'url': '/manga/probe-series'},
        ),
        chapters: _chapters((int n) => '/manga/probe-series/chapter-$n'),
      );
    case OnlineMangaRuntimeKind.web:
      return OnlineMangaLibraryEntry(
        runtime: runtime,
        extensionPackage: kWebComicMangaPackage,
        sourceId: 'comic.example.org',
        series: const OnlineMangaSeries(
          key: 'comic.example.org/probe',
          title: 'Probe Online Manga (Web)',
          raw: <String, Object?>{},
        ),
        chapters: _chapters((int n) => 'comic.example.org/probe/$n'),
      );
    case OnlineMangaRuntimeKind.kavita:
      return OnlineMangaLibraryEntry(
        runtime: runtime,
        extensionPackage: kKavitaMangaPackage,
        sourceId: 'probe-kavita-server',
        series: const OnlineMangaSeries(
          key: '4242',
          title: 'Probe Online Manga (Kavita)',
          raw: <String, Object?>{},
        ),
        chapters: _chapters((int n) => '${9000 + n}'),
      );
    case OnlineMangaRuntimeKind.aidoku:
      return OnlineMangaLibraryEntry(
        runtime: runtime,
        extensionPackage: 'org.example.aidoku.probe',
        sourceId: 'org.example.aidoku.probe',
        series: const OnlineMangaSeries(
          key: 'probe-series',
          title: 'Probe Online Manga (Aidoku)',
          raw: <String, Object?>{},
        ),
        chapters: _chapters((int n) => 'aidoku-chapter-$n'),
      );
    case OnlineMangaRuntimeKind.interconnect:
      throw ArgumentError('interconnect rows come from the host');
  }
}

List<OnlineMangaRuntimeKind> _runtimes() => <OnlineMangaRuntimeKind>[
  for (final String name in _kRuntimes.split('+'))
    if (name.trim().isNotEmpty) OnlineMangaRuntimeKind.fromWire(name.trim())!,
];

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  final DateTime end = DateTime.now().add(total);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<bool> _waitFor(
  WidgetTester tester,
  bool Function() ready, {
  int polls = 120,
}) async {
  for (int i = 0; i < polls; i++) {
    if (ready()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return ready();
}

ReaderSessionSnapshot? _snapshot() =>
    readerSessionRemotes.current.value?.snapshot();

/// Lays a chapter out like a finished download, so the reader opens it from
/// disk without the source.
Future<void> _writeDownloadedChapter(
  String bookDir,
  String chapterKey,
  int seed,
) async {
  final Directory chapterDir = mangaChapterDirectory(bookDir, chapterKey);
  final Directory images = mangaChapterImagesDirectory(chapterDir);
  if (mangaChapterJsonFile(chapterDir).existsSync()) return;
  await images.create(recursive: true);
  const TestImageGenerator generator = TestImageGenerator();
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
  for (int i = 0; i < _kPagesPerChapter; i++) {
    final String name = 'page-${(i + 1).toString().padLeft(6, '0')}.png';
    await File(
      p.join(images.path, name),
    ).writeAsBytes(generator.pngBytes(width: 600, height: 900, seed: seed + i));
    pages.add(<String, Object?>{
      'url': '${MangaStorage.kImagesDirName}/$name',
      'width': 600,
      'height': 900,
      'blocks': <Object?>[],
    });
  }
  await mangaChapterJsonFile(
    chapterDir,
  ).writeAsString(jsonEncode(<String, Object?>{'pages': pages}));
}

/// The shelf row of [runtime], added through the library service when missing.
Future<EpubBookRow> _ensureShelfRow(
  AppModel appModel,
  OnlineMangaRuntimeKind runtime,
) async {
  final OnlineMangaLibraryService service = appModel.onlineMangaLibraryService(
    runtime,
  );
  final OnlineMangaLibraryEntry entry = _entryFor(runtime);
  EpubBookRow? row = await service.find(entry);
  if (row == null) {
    row = await service.add(entry);
    debugPrint('$_kTag added ${runtime.wireValue}: key=${row.bookKey}');
  } else {
    debugPrint('$_kTag already on shelf ${runtime.wireValue}: ${row.bookKey}');
  }
  if (runtime == OnlineMangaRuntimeKind.mihon) {
    for (final OnlineMangaChapter c in entry.chapters) {
      await _writeDownloadedChapter(
        row.extractDir,
        c.key,
        (c.number! * 100).round(),
      );
    }
    await appModel.database.setMangaReaderOverride(row.uid, <String, Object?>{
      'ocrTrigger': 'manual',
      'direction': 'ltr',
      'mode': 'spread',
      'autoMode': false,
      'downloadAhead': false,
      'skipRead': false,
    });
  }
  debugPrint(
    '$_kTag row ${runtime.wireValue} uid=${row.uid} title="${row.title}" '
    'eligible=${progressOnlyEligibleMangaChapters(row)}',
  );
  return row;
}

String _chapterKey(OnlineMangaRuntimeKind runtime, int number) => _entryFor(
  runtime,
).chapters.firstWhere((OnlineMangaChapter c) => c.number == number).key;

/// One evidence line per chapter state of [row].
Future<Map<String, MangaChapterStateRow>> _printStates(
  AppModel appModel,
  OnlineMangaRuntimeKind runtime,
  EpubBookRow row,
  String label,
) async {
  final Map<String, MangaChapterStateRow> states = await appModel.database
      .getMangaChapterStates(row.uid);
  for (int n = 1; n <= _kChapterCount; n++) {
    final MangaChapterStateRow? s = states[_chapterKey(runtime, n)];
    if (s == null) continue;
    debugPrint(
      '$_kTag $label ${runtime.wireValue} ch$n page=${s.lastPage} '
      'pageCount=${s.pageCount} read=${s.readAt != null} '
      'updatedAt=${s.updatedAt}',
    );
  }
  debugPrint('$_kTag $label ${runtime.wireValue} states=${states.length}');
  return states;
}

Future<void> _pairIfAsked(AppModel appModel) async {
  if (_kPairLinkFile.isEmpty) return;
  final FushiPairLink? link = FushiPairLink.tryParse(
    File(_kPairLinkFile).readAsStringSync().trim(),
  );
  expect(link, isNotNull, reason: 'pair link must parse');
  final InterconnectLinkPairingResult pairing = await pairWithInterconnectLink(
    repo: SyncRepository(appModel.database),
    link: link!,
    localDeviceName: await resolveInterconnectDeviceName(
      appModel.platformServices.deviceInfo,
    ),
    pinProvider: () async => null,
  );
  debugPrint('$_kTag pairing result: $pairing');
  expect(pairing, isA<InterconnectLinkPaired>());
}

Future<SyncRunReport> _sync(
  WidgetTester tester,
  AppModel appModel,
  String label,
) async {
  final Future<ManualSyncResult> running = runManualFullSync(
    db: appModel.database,
    dictionaryResourceRoot: appModel.dictionaryResourceDirectory,
    audioDatabaseRoot: Directory('${appModel.appDirectory.path}/audiobooks'),
    tempDir: appModel.temporaryDirectory,
    localAudioEntries: appModel.localAudioDbsOnThisDevice,
    onLocalAudioImported: appModel.importSyncedLocalAudioDb,
    onPostRun: appModel.refreshAfterSyncRun,
  );
  ManualSyncResult? result;
  unawaited(running.then((ManualSyncResult r) => result = r));
  for (int i = 0; i < 600 && result == null; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  expect(result, isNotNull, reason: '$label: sync did not finish in 120 s');
  debugPrint('$_kTag $label outcome=${result!.outcome}');
  expect(result!.outcome, ManualSyncOutcome.completed);
  final SyncRunReport report = result!.report!;
  debugPrint(
    '$_kTag $label summary="${summarizeSyncReport(report)}" '
    'bookSent=${report.bookProgressSent} '
    'bookReceived=${report.bookProgressReceived} '
    'pulled=${report.localBookProgressPulled} '
    'limit=${report.progressOnlyLimitReached}',
  );
  for (final SyncPeerGap g in report.peerGaps) {
    debugPrint(
      '$_kTag $label peerGap ${g.dimension.name} outdated=${g.outdated}',
    );
  }
  for (final String e in report.errors) {
    debugPrint('$_kTag $label error | $e');
  }
  final BuildContext? ctx = appModel.navigatorKey.currentContext;
  if (ctx != null && ctx.mounted) {
    showSyncMessage(ctx, summarizeSyncReport(report));
    await _pumpFor(tester, const Duration(milliseconds: 800));
    await captureFlutterFrame(tester, 'progress-only-chapters-$label');
  }
  return report;
}

/// Opens the Mihon row on chapter [number] the way the series page does
/// (`selectChapter`, then the reader with the shelf `MediaItem`); returns the
/// page it opened on.
Future<int> _openChapter(
  WidgetTester tester,
  AppModel appModel,
  EpubBookRow row,
  int number,
) async {
  final OnlineMangaLibraryService service = appModel.onlineMangaLibraryService(
    OnlineMangaRuntimeKind.mihon,
  );
  final EpubBookRow current = (await appModel.database.getEpubBook(
    row.bookKey,
  ))!;
  final OnlineMangaLibraryEntry entry = OnlineMangaLibraryEntry.tryParse(
    current.sourceMetadata,
  )!;
  final OnlineMangaLibraryEntry selected = await service.selectChapter(
    bookKey: row.bookKey,
    entry: entry,
    chapterKey: _chapterKey(OnlineMangaRuntimeKind.mihon, number),
  );
  final MediaItem? item = await ReaderFushiSource.instance.mediaItemForBookKey(
    row.bookKey,
  );
  expect(item, isNotNull, reason: 'shelf MediaItem for the Mihon row');
  final NavigatorState navigator = appModel.navigatorKey.currentState!;
  final BuildContext navContext = navigator.context;
  unawaited(
    navigator.push(
      adaptivePageRoute<void>(
        context: navContext,
        builder: (BuildContext context) =>
            MangaFushiSource.instance.buildChapterLaunchPage(
              item: item,
              chapterIndex: selected.currentChapterIndex,
            ),
      ),
    ),
  );
  final bool ready = await _waitFor(
    tester,
    () => find.byKey(_kContentReadyKey).evaluate().isNotEmpty,
  );
  expect(ready, isTrue, reason: 'manga reader content never became ready');
  final bool hasSnapshot = await _waitFor(tester, () {
    final ReaderSessionSnapshot? s = _snapshot();
    return s != null && s.contentReady && s.pageIndex != null;
  });
  expect(hasSnapshot, isTrue, reason: 'reader session remote missing');
  await _pumpFor(tester, const Duration(seconds: 2));
  final int page = _snapshot()?.pageIndex ?? -1;
  debugPrint(
    '$_kTag reader open ch$number: page=$page of ${_snapshot()?.pageCount}',
  );
  await captureFlutterFrame(tester, 'progress-only-chapters-open-ch$number');
  return page;
}

/// Back out of the reader: its own exit (position flush, then the exit-book
/// sync, which is awaited here through [BookExitSyncScope]).
Future<void> _closeReader(WidgetTester tester, AppModel appModel) async {
  await appModel.navigatorKey.currentState!.maybePop();
  await _waitFor(tester, () => find.byType(MangaFushiPage).evaluate().isEmpty);
  await _pumpFor(tester, const Duration(milliseconds: 500));
  await BookExitSyncScope.instance.drain();
  await _pumpFor(tester, const Duration(seconds: 1));
}

Future<void> _readInReader(
  WidgetTester tester,
  AppModel appModel,
  EpubBookRow row,
  int number,
  int? target,
) async {
  await _openChapter(tester, appModel, row, number);
  int last = -1;
  int stuck = 0;
  for (int i = 0; i < 30; i++) {
    final int page = _snapshot()?.pageIndex ?? -1;
    final int count = _snapshot()?.pageCount ?? 0;
    if (target != null && page >= target) break;
    if (target == null && count > 0 && page >= count - 2) {
      // A spread ending on the last page counts as the last page; one more
      // PageDown here would cross into the next chapter.
      if (page >= count - 1 || stuck > 0) break;
    }
    stuck = page == last ? stuck + 1 : 0;
    if (stuck >= 3) break;
    last = page;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _pumpFor(tester, const Duration(milliseconds: 700));
  }
  debugPrint(
    '$_kTag reached ch$number page=${_snapshot()?.pageIndex} '
    'target=${target ?? 'end'}',
  );
  await captureFlutterFrame(tester, 'progress-only-chapters-read-ch$number');
  await _closeReader(tester, appModel);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('online manga chapter states sync through host records', (
    WidgetTester tester,
  ) async {
    await runFushiItest(
      label: 'progress-only-chapters-probe',
      body: () async {
        await launchFushiTestApp();
        expect(await waitForHome(tester), isTrue);
        await tester.pump(const Duration(seconds: 2));
        final AppModel appModel = await enableFocusNavigation(tester);

        final Map<OnlineMangaRuntimeKind, EpubBookRow> rows =
            <OnlineMangaRuntimeKind, EpubBookRow>{
              for (final OnlineMangaRuntimeKind r in _runtimes())
                r: await _ensureShelfRow(appModel, r),
            };
        for (final MapEntry<OnlineMangaRuntimeKind, EpubBookRow> e
            in rows.entries) {
          await _printStates(appModel, e.key, e.value, 'before');
        }
        await _pairIfAsked(appModel);

        SyncRunReport last = await _sync(tester, appModel, 'sync-1');
        for (final MapEntry<OnlineMangaRuntimeKind, EpubBookRow> e
            in rows.entries) {
          final Map<String, MangaChapterStateRow> states = await _printStates(
            appModel,
            e.key,
            e.value,
            'after sync-1',
          );
          if (!progressOnlyEligibleMangaChapters(e.value)) continue;
          if (_kExpectRead >= 0) {
            for (int n = 1; n <= _kChapterCount; n++) {
              final bool read = states[_chapterKey(e.key, n)]?.readAt != null;
              expect(
                read,
                n <= _kExpectRead,
                reason: '${e.key.wireValue} chapter $n read mark',
              );
            }
          }
          if (_kExpectChapter > 0 && _kExpectPage >= 0) {
            expect(
              states[_chapterKey(e.key, _kExpectChapter)]?.lastPage,
              _kExpectPage,
              reason: '${e.key.wireValue} chapter $_kExpectChapter page',
            );
          }
        }
        final EpubBookRow? mihon = rows[OnlineMangaRuntimeKind.mihon];
        if (mihon != null && _kExpectChapter > 0 && _kExpectPage >= 0) {
          final int opened = await _openChapter(
            tester,
            appModel,
            mihon,
            _kExpectChapter,
          );
          expect(
            opened,
            _kExpectPage,
            reason: 'the reader must resume on the synced page',
          );
          await _closeReader(tester, appModel);
        }

        bool acted = false;
        if (_kMarkRead > 0) {
          acted = true;
          for (final MapEntry<OnlineMangaRuntimeKind, EpubBookRow> e
              in rows.entries) {
            await appModel.database.markMangaChaptersRead(
              bookUid: e.value.uid,
              chapterKeys: <String>[
                for (int n = 1; n <= _kMarkRead; n++) _chapterKey(e.key, n),
              ],
            );
          }
          debugPrint('$_kTag marked chapters 1..$_kMarkRead read');
        }
        for (final String step in _kReads.split('+')) {
          if (step.trim().isEmpty) continue;
          acted = true;
          final List<String> parts = step.split(':');
          final int number = int.parse(parts[0]);
          final int? target = parts[1] == 'end' ? null : int.parse(parts[1]);
          if (mihon != null) {
            await _readInReader(tester, appModel, mihon, number, target);
          }
          final MangaChapterStateRow? reached = mihon == null
              ? null
              : await appModel.database.getMangaChapterState(
                  bookUid: mihon.uid,
                  chapterKey: _chapterKey(OnlineMangaRuntimeKind.mihon, number),
                );
          final int page = reached?.lastPage ?? target ?? _kPagesPerChapter - 1;
          final bool readToEnd = target == null;
          for (final MapEntry<OnlineMangaRuntimeKind, EpubBookRow> e
              in rows.entries) {
            if (e.key == OnlineMangaRuntimeKind.mihon) continue;
            await appModel.database.saveMangaChapterState(
              bookUid: e.value.uid,
              chapterKey: _chapterKey(e.key, number),
              lastPage: page,
              pageCount: _kPagesPerChapter,
              readAt: readToEnd ? DateTime.now().millisecondsSinceEpoch : null,
            );
          }
        }
        if (acted) {
          for (final MapEntry<OnlineMangaRuntimeKind, EpubBookRow> e
              in rows.entries) {
            await _printStates(appModel, e.key, e.value, 'after actions');
          }
          if (!_kSkipSync2) {
            last = await _sync(tester, appModel, 'sync-2');
            for (final MapEntry<OnlineMangaRuntimeKind, EpubBookRow> e
                in rows.entries) {
              await _printStates(appModel, e.key, e.value, 'after sync-2');
            }
          }
        }
        if (_kExpectPeerGap.isNotEmpty) {
          expect(
            last.peerGaps.map((SyncPeerGap g) => g.dimension.name),
            contains(_kExpectPeerGap),
            reason: 'the last sync must report the peer gap',
          );
        }
      },
    );
  });
}
