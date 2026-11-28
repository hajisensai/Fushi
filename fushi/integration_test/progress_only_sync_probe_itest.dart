// Progress-only records on an interconnect host: real-app probe (Windows
// off-screen runner). Design: docs/specs/2026-11-28-progress-only-books-design.md.
//
// One run = one client step against a real, separately running host
// (`fushi_server` built from the branch under test). Several runs make the
// scenario; reuse the same `-RunId` to come back to the same client database.
//
//   1. import the local `.mokuro` volume when this client does not have it yet
//      (the app's own importer, `MangaModule.importMokuro`);
//   2. pair with the host when a pair link is given;
//   3. run a manual full sync (the "Sync now" path, `runManualFullSync`) and
//      print the user-visible summary, peer gaps and errors;
//   4. with FUSHI_PROBE_EXPECT_PAGE: the local reading position must now be that
//      page, and the reader must open on it;
//   5. with FUSHI_PROBE_TARGET_PAGE: open the reader, turn pages with PageDown
//      until the target page, close the reader (exit-book sync), sync again.
//
// Every environment value comes from a dart-define; there are no local defaults:
//   FUSHI_PROBE_MOKURO          absolute path of the `.mokuro` file (optional)
//   FUSHI_PROBE_VIDEO           absolute path of a local video file (optional):
//                               kept as a single-file library video
//   FUSHI_PROBE_VIDEO_SET_MS    playback position to record for it before the
//                               first sync, written like the player does
//   FUSHI_PROBE_VIDEO_EXPECT_MS position the first sync must land (optional)
//   FUSHI_PROBE_PAIR_LINK_FILE  text file with a `fushi://pair?...` link
//                               (optional; the runner cuts `&` in dart-defines)
//   FUSHI_PROBE_EXPECT_PAGE     0-based page the first sync must land (optional)
//   FUSHI_PROBE_TARGET_PAGE     0-based page to read to (optional)
//   FUSHI_PROBE_EXPECT_PEER_GAP `progressOnly` to require that peer gap in the
//                               last sync's report (optional)
//
// Interaction is focus / key driven only (PageDown in the reader); no taps.
// The reader in a wide window shows spreads, so PageDown moves two pages after
// the cover: pick odd target pages (1, 3, 5, ...) to land exactly.
//
// Example, client A then client B (PowerShell, in fushi/; pass several
// dart-defines as one array, `powershell -File` cannot):
//   & .\tool\run_windows_itest.ps1 -RunId po-client-a `
//     -Target integration_test/progress_only_sync_probe_itest.dart `
//     -DartDefine @('FUSHI_PROBE_MOKURO=<dir>/<volume>.mokuro',
//                   'FUSHI_PROBE_PAIR_LINK_FILE=<pair-link.txt>',
//                   'FUSHI_PROBE_TARGET_PAGE=5')
//   & .\tool\run_windows_itest.ps1 -RunId po-client-b `
//     -Target integration_test/progress_only_sync_probe_itest.dart `
//     -DartDefine @('FUSHI_PROBE_MOKURO=<dir>/<volume>.mokuro',
//                   'FUSHI_PROBE_PAIR_LINK_FILE=<pair-link.txt>',
//                   'FUSHI_PROBE_EXPECT_PAGE=5')
// Host side: `fushi_server ctl pairing link` (single use, 5 minutes) and
// `fushi_server ctl progress-only ls`.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_module.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/sync/book_exit_sync_scope.dart';
import 'package:fushi/src/sync/interconnect_link_pairing.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/sync/sync_message_dialog.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_import.dart'
    show singleVideoBookUid;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show videoRemotePositionEpisodeAtPrefKey, videoRemotePositionEpisodePrefKey;
import 'package:fushi_engine/sync/interconnect_device_name.dart'
    show resolveInterconnectDeviceName;
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _kTag = '[progress-only-probe]';

const String _kMokuro = String.fromEnvironment('FUSHI_PROBE_MOKURO');
const String _kPairLinkFile = String.fromEnvironment(
  'FUSHI_PROBE_PAIR_LINK_FILE',
);
const int _kExpectPage = int.fromEnvironment(
  'FUSHI_PROBE_EXPECT_PAGE',
  defaultValue: -1,
);
const int _kTargetPage = int.fromEnvironment(
  'FUSHI_PROBE_TARGET_PAGE',
  defaultValue: -1,
);
const String _kExpectPeerGap = String.fromEnvironment(
  'FUSHI_PROBE_EXPECT_PEER_GAP',
);

const String _kVideo = String.fromEnvironment('FUSHI_PROBE_VIDEO');
const int _kVideoSetMs = int.fromEnvironment(
  'FUSHI_PROBE_VIDEO_SET_MS',
  defaultValue: -1,
);
const int _kVideoExpectMs = int.fromEnvironment(
  'FUSHI_PROBE_VIDEO_EXPECT_MS',
  defaultValue: -1,
);

const Key _kContentReadyKey = ValueKey<String>('manga_content_ready');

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

/// The reading position row of [book] as one evidence line.
Future<String> _positionLine(AppModel appModel, EpubBookRow book) async {
  final ReaderPositionRow? row = await appModel.database.getReaderPosition(
    book.uid,
  );
  return row == null
      ? 'none'
      : 'section=${row.sectionIndex} norm=${row.normCharOffset} '
            'char=${row.charOffset} updatedAt=${row.updatedAt}';
}

Future<EpubBookRow> _ensureBook(AppModel appModel) async {
  for (final EpubBookRow b in await appModel.database.getAllEpubBooks()) {
    if (b.format == 'manga' && b.title.startsWith('Probe Manga')) {
      debugPrint('$_kTag book already local: key=${b.bookKey} uid=${b.uid}');
      return b;
    }
  }
  final String key = await MangaModule.importMokuro(
    db: appModel.database,
    path: _kMokuro,
  );
  final EpubBookRow book = (await appModel.database.getEpubBook(key))!;
  debugPrint('$_kTag imported mokuro: key=$key uid=${book.uid}');
  return book;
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
    'limit=${report.progressOnlyLimitReached} '
    'conflicts=${report.conflicts.length}',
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
    await captureFlutterFrame(tester, 'progress-only-$label');
  }
  return report;
}

Future<void> _openReader(
  WidgetTester tester,
  AppModel appModel,
  EpubBookRow book,
) async {
  final NavigatorState navigator = appModel.navigatorKey.currentState!;
  final BuildContext navContext = navigator.context;
  unawaited(
    navigator.push(
      adaptivePageRoute<void>(
        context: navContext,
        builder: (BuildContext context) => FushiAppUiScaleNeutralizer(
          child: MangaFushiPage(item: null, bookKey: book.bookKey),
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
  debugPrint(
    '$_kTag reader open: page=${_snapshot()?.pageIndex} '
    'of ${_snapshot()?.pageCount}',
  );
}

Future<void> _closeReader(WidgetTester tester, AppModel appModel) async {
  await appModel.navigatorKey.currentState!.maybePop();
  await _waitFor(tester, () => find.byType(MangaFushiPage).evaluate().isEmpty);
  // The exit-book sync is fire-and-forget; let it land before the next step.
  await BookExitSyncScope.instance.drain();
  await _pumpFor(tester, const Duration(seconds: 1));
}

/// The local single-file video row for [_kVideo], created the way the video import
/// dialog does (`singleVideoBookUid` + `saveVideoBook`) when missing.
Future<VideoBookRow> _ensureVideo(AppModel appModel) async {
  final VideoBookRepository repo = VideoBookRepository(appModel.database);
  final String uid = singleVideoBookUid(_kVideo);
  final VideoBookRow? existing = await repo.getByBookUid(uid);
  if (existing != null) {
    debugPrint('$_kTag video already local: uid=$uid');
    return existing;
  }
  await repo.saveVideoBook(
    VideoBooksCompanion(
      bookUid: Value<String>(uid),
      title: Value<String>(p.basenameWithoutExtension(_kVideo)),
      videoPath: const Value<String>(_kVideo),
      subtitleSource: const Value<String?>(null),
      subtitleFormat: const Value<String?>(null),
      embeddedSubtitleTrack: const Value<int?>(0),
      importedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
    ),
  );
  debugPrint('$_kTag video imported: uid=$uid');
  return (await repo.getByBookUid(uid))!;
}

/// Records [positionMs] for [uid] exactly like the video player's
/// `_persistLibraryPosition` (row mirror + whole-item position prefs).
Future<void> _recordVideoPosition(
  AppModel appModel,
  String uid,
  int positionMs,
) async {
  await VideoBookRepository(appModel.database).updatePosition(uid, positionMs);
  await appModel.prefsRepo.setPref(
    videoRemotePositionEpisodePrefKey(uid, 0),
    positionMs,
  );
  await appModel.prefsRepo.setPref(
    videoRemotePositionEpisodeAtPrefKey(uid, 0),
    DateTime.now().millisecondsSinceEpoch,
  );
}

Future<String> _videoLine(AppModel appModel, String uid) async {
  final VideoBookRow? row = await VideoBookRepository(
    appModel.database,
  ).getByBookUid(uid);
  final String? pos = await appModel.database.getPref(
    videoRemotePositionEpisodePrefKey(uid, 0),
  );
  final String? at = await appModel.database.getPref(
    videoRemotePositionEpisodeAtPrefKey(uid, 0),
  );
  return 'pref=$pos at=$at row=${row?.lastPositionMs}';
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('progress-only records sync local-only items through a host', (
    WidgetTester tester,
  ) async {
    if (_kMokuro.isEmpty && _kVideo.isEmpty) {
      fail('give --dart-define FUSHI_PROBE_MOKURO and/or FUSHI_PROBE_VIDEO');
    }
    await runFushiItest(
      label: 'progress-only-probe',
      body: () async {
        await launchFushiTestApp();
        expect(await waitForHome(tester), isTrue);
        await tester.pump(const Duration(seconds: 2));
        final AppModel appModel = await enableFocusNavigation(tester);

        final EpubBookRow? book = _kMokuro.isEmpty
            ? null
            : await _ensureBook(appModel);
        if (book != null) {
          debugPrint('$_kTag before: ${await _positionLine(appModel, book)}');
        }
        String? videoUid;
        if (_kVideo.isNotEmpty) {
          videoUid = (await _ensureVideo(appModel)).bookUid;
          if (_kVideoSetMs >= 0) {
            await _recordVideoPosition(appModel, videoUid, _kVideoSetMs);
          }
          debugPrint(
            '$_kTag video before: ${await _videoLine(appModel, videoUid)}',
          );
        }
        await _pairIfAsked(appModel);

        final SyncRunReport first = await _sync(tester, appModel, 'sync-1');
        if (book != null) {
          debugPrint(
            '$_kTag after sync-1: ${await _positionLine(appModel, book)}',
          );
        }
        if (videoUid != null) {
          debugPrint(
            '$_kTag video after sync-1: ${await _videoLine(appModel, videoUid)}',
          );
          if (_kVideoExpectMs >= 0) {
            expect(
              await appModel.database.getPrefTyped<int>(
                videoRemotePositionEpisodePrefKey(videoUid, 0),
                -1,
              ),
              _kVideoExpectMs,
              reason: 'synced video position',
            );
          }
        }
        SyncRunReport last = first;

        if (book != null && _kExpectPage >= 0) {
          final ReaderPositionRow? row = await appModel.database
              .getReaderPosition(book.uid);
          expect(row?.sectionIndex, _kExpectPage, reason: 'synced position');
          await _openReader(tester, appModel, book);
          await captureFlutterFrame(tester, 'progress-only-reader-open');
          expect(
            _snapshot()?.pageIndex,
            _kExpectPage,
            reason: 'reader must open on the synced page',
          );
          if (_kTargetPage < 0) await _closeReader(tester, appModel);
        }

        if (book != null && _kTargetPage >= 0) {
          if (find.byType(MangaFushiPage).evaluate().isEmpty) {
            await _openReader(tester, appModel, book);
          }
          for (int i = 0; i < 30; i++) {
            final int page = _snapshot()?.pageIndex ?? -1;
            if (page >= _kTargetPage) break;
            await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
            await _pumpFor(tester, const Duration(milliseconds: 600));
          }
          final int reached = _snapshot()?.pageIndex ?? -1;
          debugPrint('$_kTag reached page=$reached target=$_kTargetPage');
          await captureFlutterFrame(tester, 'progress-only-reader-read');
          expect(
            reached,
            greaterThanOrEqualTo(_kTargetPage),
            reason: 'PageDown reached the target (spreads advance by two)',
          );
          await _closeReader(tester, appModel);
          debugPrint(
            '$_kTag after reading: ${await _positionLine(appModel, book)}',
          );
          last = await _sync(tester, appModel, 'sync-2');
          debugPrint(
            '$_kTag after sync-2: ${await _positionLine(appModel, book)}',
          );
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
