import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi/src/media/video/download/video_download_error_presentation.dart';
import 'package:fushi/src/pages/implementations/video_download_jobs_panel.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';

import '../helpers/download_task_browser_actions.dart';
import '../helpers/fake_task_snapshot_source.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/shortcut_scope.dart';

final class _MemoryJobsStore implements VideoDownloadJobsPanelStore {
  final StreamController<List<VideoDownloadJobRow>> controller =
      StreamController<List<VideoDownloadJobRow>>.broadcast();

  @override
  Stream<List<VideoDownloadJobRow>> watchJobs() => controller.stream;

  void emit(List<VideoDownloadJobRow> jobs) => controller.add(jobs);

  Future<void> close() => controller.close();
}

VideoDownloadJobRow _job({
  required String id,
  required String title,
  String lifecycle = VideoDownloadJobLifecycle.active,
  String stage = VideoDownloadJobStage.download,
  double progress = 0.4,
  String? error,
  int? completedAt,
  String organizationPolicy = 'library',
}) => VideoDownloadJobRow(
  jobId: id,
  resourceProvider: 'nyaa:default',
  selectedResourceId: 'resource-$id',
  magnetUri: null,
  resourceTitle: 'A-Rather-Long-Release-Group 1080p HEVC',
  torrentHash: null,
  metadataProvider: 'anilist',
  externalId: 'media-$id',
  mediaKind: 'tv',
  discoveryCategory: 'anime',
  title: title,
  year: 2026,
  season: 1,
  coverUrl: null,
  backendKind: 'embedded',
  backendTaskId: null,
  backendProfileId: 'default',
  fingerprint: 'embedded-test',
  category: 'fushi-video',
  targetSourceId: null,
  collectionId: null,
  organizationPolicy: organizationPolicy,
  subtitlePolicy: 'bestEffort',
  observedSavePath: null,
  targetRelativeRoot: null,
  lifecycle: lifecycle,
  stage: stage,
  stageProgress: progress,
  priority: 0,
  attemptCount: 0,
  maxAttempts: 3,
  nextAttemptAt: null,
  claimedBy: null,
  claimExpiresAt: null,
  lastError: error,
  createdAt: 1,
  updatedAt: 2,
  completedAt: completedAt,
);

Future<void> _pumpPanel(
  WidgetTester tester, {
  required VideoDownloadJobsPanel panel,
  Size size = const Size(800, 700),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          // MD3 Expressive 波浪进度在确定态（0<value<1）也持续推相位，pumpAndSettle
          // 永远等不到静止；「减少动态效果」下它退回静止直线，面板行为不受影响。
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(body: panel),
        ),
      ),
    ),
  );
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('classifyVideoDownloadError maps common pipeline diagnostics', () {
    expect(
      classifyVideoDownloadError('The managed video source no longer exists'),
      VideoDownloadErrorCategory.managedSourceMissing,
    );
    // 复合原因以主因归类：未确认种子优先于字幕。
    expect(
      classifyVideoDownloadError(
        'needsAttention: backend torrent was not confirmed by hash, title, '
        'and category; legacy subtitle selection was unavailable',
      ),
      VideoDownloadErrorCategory.backendUnconfirmed,
    );
    expect(
      classifyVideoDownloadError('Required subtitles could not be installed'),
      VideoDownloadErrorCategory.subtitleUnavailable,
    );
    expect(
      classifyVideoDownloadError(
        'The original download backend is not configured on this device',
      ),
      VideoDownloadErrorCategory.backendUnavailable,
    );
    expect(
      classifyVideoDownloadError('Torrent id is missing'),
      VideoDownloadErrorCategory.torrentInfoMissing,
    );
    expect(
      classifyVideoDownloadError(
        'needsAttention: legacy collection is unavailable on this device',
      ),
      VideoDownloadErrorCategory.legacyImport,
    );
    expect(
      classifyVideoDownloadError('ENOSPC: no space left on device, write'),
      VideoDownloadErrorCategory.unknown,
    );
  });

  test('只有「下完但只有孤立音频」的有声书任务才需要补对齐文件', () {
    expect(
      videoDownloadJobNeedsAudiobookPairing(
        _job(
          id: 'a',
          title: 'TMW vol.1',
          lifecycle: VideoDownloadJobLifecycle.completed,
          organizationPolicy: 'download-only-audiobook',
        ),
      ),
      isTrue,
    );
    // 还没下完：文件都不在，补什么都早。
    expect(
      videoDownloadJobNeedsAudiobookPairing(
        _job(
          id: 'b',
          title: 'TMW vol.1',
          organizationPolicy: 'download-only-audiobook',
        ),
      ),
      isFalse,
    );
    // discovery-audiobook 是「包里三件套齐、已自动入库」，无需人工补。
    expect(
      videoDownloadJobNeedsAudiobookPairing(
        _job(
          id: 'c',
          title: 'boxed set',
          lifecycle: VideoDownloadJobLifecycle.completed,
          organizationPolicy: 'discovery-audiobook',
        ),
      ),
      isFalse,
    );
    // 别的域的 download-only 不关有声书的事。
    expect(
      videoDownloadJobNeedsAudiobookPairing(
        _job(
          id: 'd',
          title: 'some game',
          lifecycle: VideoDownloadJobLifecycle.completed,
          organizationPolicy: 'download-only-game',
        ),
      ),
      isFalse,
    );
    // 普通视频任务（本来就是这条管线的主业）不受影响。
    expect(
      videoDownloadJobNeedsAudiobookPairing(
        _job(
          id: 'e',
          title: 'some anime',
          lifecycle: VideoDownloadJobLifecycle.completed,
        ),
      ),
      isFalse,
    );
  });

  testWidgets('孤立音频的有声书任务露出补对齐入口,普通任务不露', (WidgetTester tester) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    final List<String> paired = <String>[];
    await _pumpPanel(
      tester,
      panel: VideoDownloadJobsPanel(
        store: store,
        onPairAudiobook: (VideoDownloadJobRow job) async {
          paired.add(job.jobId);
        },
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(
        id: 'lonely-audio',
        title: 'TMW vol.1',
        lifecycle: VideoDownloadJobLifecycle.completed,
        organizationPolicy: 'download-only-audiobook',
      ),
      _job(
        id: 'plain-video',
        title: 'some anime',
        lifecycle: VideoDownloadJobLifecycle.completed,
      ),
    ]);
    await tester.pumpAndSettle();

    final Finder pairButton = find.byKey(
      const ValueKey<String>('video-download-job-quick-pair-lonely-audio'),
    );
    expect(pairButton, findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-pair-plain-video'),
      ),
      findsNothing,
    );
    // 说明为什么还差一步的提示只跟着那条任务走。
    expect(
      find.textContaining(t.download_task_audiobook_needs_alignment),
      findsOneWidget,
    );

    await tester.tap(pairButton);
    await tester.pumpAndSettle();
    expect(paired, <String>['lonely-audio']);
  });

  testWidgets('watches lifecycle, stage, progress and safe error text', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(tester, panel: VideoDownloadJobsPanel(store: store));
    store.emit(<VideoDownloadJobRow>[
      _job(id: 'active', title: 'Downloading show', progress: 0.37),
      _job(
        id: 'attention',
        title: 'Needs attention show',
        lifecycle: VideoDownloadJobLifecycle.needsAttention,
        stage: VideoDownloadJobStage.subtitle,
        progress: 0.72,
        error: 'Subtitle quota exhausted; credentials were redacted.',
      ),
      _job(
        id: 'done',
        title: 'Completed show',
        lifecycle: VideoDownloadJobLifecycle.completed,
        stage: VideoDownloadJobStage.scrape,
        progress: 0.2,
        completedAt: 3,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Downloading show'), findsOneWidget);
    expect(
      find.textContaining('37%'),
      findsOneWidget,
      reason: '状态列一格写「状态 + 百分比」',
    );
    // BUG-1540：卡片上不再整句铺原始错误串，只显示分类后的一行摘要。
    expect(
      find.text('Subtitle quota exhausted; credentials were redacted.'),
      findsNothing,
    );
    expect(find.text(t.download_task_error_summary_subtitle), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('download-entry-done')),
        matching: find.text(t.download_task_status_completed),
      ),
      findsOneWidget,
    );

    // 详情里才有步骤与大号百分比。
    await openDownloadDetail(tester, 'attention');
    expect(find.text(t.download_task_stage_subtitle), findsOneWidget);
    expect(find.text('72%'), findsOneWidget);
    expect(find.text(t.download_task_error_summary_subtitle), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('retry, resume and cancel actions match their lifecycles', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    final List<String> retried = <String>[];
    final List<String> resumed = <String>[];
    final List<String> cancelled = <String>[];
    await _pumpPanel(
      tester,
      // Five cards, and the list builds lazily: the viewport has to be tall
      // enough for the paused and completed cards to exist at all.
      size: const Size(800, 1800),
      panel: VideoDownloadJobsPanel(
        store: store,
        onRetry: (VideoDownloadJobRow job) async => retried.add(job.jobId),
        onResume: (List<VideoDownloadJobRow> jobs) async {
          resumed.addAll(<String>[
            for (final VideoDownloadJobRow j in jobs) j.jobId,
          ]);
          return const <String, Object>{};
        },
        onCancel: (VideoDownloadJobRow job) async => cancelled.add(job.jobId),
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(id: 'active', title: 'Active'),
      _job(
        id: 'attention',
        title: 'Attention',
        lifecycle: VideoDownloadJobLifecycle.needsAttention,
      ),
      _job(
        id: 'failed',
        title: 'Failed',
        lifecycle: VideoDownloadJobLifecycle.failed,
      ),
      _job(
        id: 'paused',
        title: 'Paused',
        lifecycle: VideoDownloadJobLifecycle.cancelled,
      ),
      _job(
        id: 'done',
        title: 'Done',
        lifecycle: VideoDownloadJobLifecycle.completed,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-pause-active'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-retry-attention'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-retry-failed'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('video-download-job-quick-retry-done')),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-resume-paused'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-resume-active'),
      ),
      findsNothing,
    );

    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-pause-active'),
      ),
    );
    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-retry-attention'),
      ),
    );
    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-download-job-quick-resume-paused'),
      ),
    );
    await tester.pump();
    expect(cancelled, <String>['active']);
    expect(retried, <String>['attention']);
    expect(resumed, <String>['paused']);
  });

  testWidgets('long task content has no overflow at 360 logical pixels', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(
      tester,
      size: const Size(360, 640),
      panel: VideoDownloadJobsPanel(
        store: store,
        onRetry: (VideoDownloadJobRow job) async {},
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(
        id: 'narrow',
        title:
            'A very long anime title that must wrap safely on a narrow phone',
        lifecycle: VideoDownloadJobLifecycle.needsAttention,
        stage: VideoDownloadJobStage.organize,
        error:
            'The configured remote-to-local path cannot be mapped to the target source; review the backend mapping before retrying.',
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.textContaining('A very long anime title'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await openDownloadDetail(tester, 'narrow');
    expect(find.text(t.download_task_stage_organize), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'error area shows one localized summary line and opens a copyable '
    'detail dialog with the raw error (BUG-1540)',
    (WidgetTester tester) async {
      const String rawError =
          'needsAttention: backend torrent was not confirmed by hash, title, '
          'and category; legacy subtitle selection was unavailable';
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      await _pumpPanel(
        tester,
        size: const Size(360, 640),
        panel: VideoDownloadJobsPanel(store: store),
      );
      store.emit(<VideoDownloadJobRow>[
        _job(
          id: 'attention',
          title: 'Hibike! Euphonium',
          lifecycle: VideoDownloadJobLifecycle.needsAttention,
          stage: VideoDownloadJobStage.download,
          error: rawError,
        ),
      ]);
      await tester.pumpAndSettle();

      // 卡片上只有摘要（单行省略），没有整句原文，也没有布局溢出。
      expect(find.text(rawError), findsNothing);
      expect(
        find.text(t.download_task_error_summary_backend_unconfirmed),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // 详情里点「错误详情」弹出对话框，原始错误完整可见且可复制。
      await openDownloadDetail(tester, 'attention');
      await tester.tap(downloadDetailAction('attention', 'error-detail'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey<String>('video-download-job-error-detail-dialog'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>('video-download-job-error-detail-dialog'),
          ),
          matching: find.text(t.download_task_error_detail_title),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(SelectableText),
          matching: find.text(rawError),
        ),
        findsOneWidget,
      );
      expect(find.text(t.copy), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text(t.dialog_close));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey<String>('video-download-job-error-detail-dialog'),
        ),
        findsNothing,
      );
    },
  );

  testWidgets('unknown errors fall back to the generic localized summary', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(tester, panel: VideoDownloadJobsPanel(store: store));
    store.emit(<VideoDownloadJobRow>[
      _job(
        id: 'weird',
        title: 'Unknown failure show',
        lifecycle: VideoDownloadJobLifecycle.failed,
        error: 'ENOSPC: no space left on device, write',
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('ENOSPC: no space left on device, write'), findsNothing);
    expect(find.text(t.download_task_error_summary_generic), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide download task rows fill the width right of the rail', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(
      tester,
      size: const Size(1400, 800),
      panel: VideoDownloadJobsPanel(store: store),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(id: 'wide', title: 'Full width task'),
    ]);
    await tester.pumpAndSettle();

    final Finder card = find.byKey(
      const ValueKey<String>('video-download-job-wide'),
    );
    // 1400 宽：左栏占 288，其余全归列表。
    expect(tester.getSize(card).width, greaterThan(1050));
    expect(tester.getRect(card).right, greaterThan(1360));
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows real torrent size, status, peers, rates, ETA and ratio', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(
      tester,
      size: const Size(1400, 800),
      panel: VideoDownloadJobsPanel(
        store: store,
        snapshotSource: FakeTaskSnapshotSource(
          (Iterable<VideoDownloadJobRow> jobs) async =>
              <String, TorrentSnapshot>{
                'metrics': const TorrentSnapshot(
                  hash: 'hash',
                  name: 'Metrics release',
                  progress: 0.5,
                  phase: TorrentPhase.downloading,
                  savePath: r'D:\Downloads',
                  contentPath: r'D:\Downloads\Metrics release',
                  amountLeft: 10485760,
                  totalSizeBytes: 2147483648,
                  downRateBps: 1048576,
                  upRateBps: 524288,
                  downloadedBytes: 1073741824,
                  uploadedBytes: 536870912,
                  numSeeds: 3,
                  swarmSeeds: 20,
                  numLeechs: 7,
                  swarmLeechs: 42,
                ),
              },
        ),
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(id: 'metrics', title: 'Metrics task'),
    ]);
    await tester.pump();
    await tester.pump();

    // 状态、速度、剩余时间各占一列；大小在副行；总速度在搜索行。
    final Finder row = find.byKey(
      const ValueKey<String>('download-entry-metrics'),
    );
    Finder inRow(Finder matching) =>
        find.descendant(of: row, matching: matching);
    expect(inRow(find.textContaining('50%')), findsOneWidget);
    expect(inRow(find.textContaining('2.0 GB')), findsOneWidget);
    expect(inRow(find.text('1.0 MB/s')), findsOneWidget);
    expect(inRow(find.textContaining('10')), findsWidgets);
    for (final (String key, String speed) in <(String, String)>[
      ('download-summary-down', '1.0 MB/s'),
      ('download-summary-up', '512.0 KB/s'),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey<String>(key)),
          matching: find.text(speed, findRichText: true),
        ),
        findsOneWidget,
        reason: key,
      );
    }
    expect(tester.takeException(), isNull);
  });

  // BUG-5162：引擎回退时已完成任务不再显示「完成色 + 下载中 4%」。
  testWidgets('completed job whose backend regressed shows needs-recheck at '
      '100%, not downloading 4%', (WidgetTester tester) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(
      tester,
      size: const Size(1400, 800),
      panel: VideoDownloadJobsPanel(
        store: store,
        snapshotSource: FakeTaskSnapshotSource(
          (Iterable<VideoDownloadJobRow> jobs) async =>
              <String, TorrentSnapshot>{
                'regressed': const TorrentSnapshot(
                  hash: 'hash',
                  name: 'Regressed release',
                  progress: 0.04,
                  phase: TorrentPhase.downloading,
                  savePath: r'D:\Downloads',
                  contentPath: r'D:\Downloads\Regressed release',
                  amountLeft: 2061584302,
                  totalSizeBytes: 2147483648,
                  downRateBps: 1048576,
                  upRateBps: 0,
                  downloadedBytes: 85899345,
                  uploadedBytes: 0,
                ),
              },
        ),
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(
        id: 'regressed',
        title: 'Regressed task',
        lifecycle: VideoDownloadJobLifecycle.completed,
      ),
    ]);
    await tester.pump();
    await tester.pump();

    expect(find.text(t.download_task_status_needs_recheck), findsOneWidget);
    expect(find.text(t.download_task_status_downloading), findsNothing);
    expect(find.textContaining('4%'), findsNothing);
    // 已完成任务不显示下行速度 / 剩余时间（搜索行的总速度照算）。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('download-entry-regressed')),
        matching: find.textContaining('MB/s'),
      ),
      findsNothing,
    );
    await openDownloadDetail(tester, 'regressed');
    expect(
      find.byKey(
        const ValueKey<String>('video-download-job-needs-recheck-regressed'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('falls back to durable selected file size without live backend', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(
      tester,
      panel: VideoDownloadJobsPanel(
        store: store,
        selectedSizeLoader: (Iterable<VideoDownloadJobRow> jobs) async =>
            <String, int>{'history': 659721721},
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(
        id: 'history',
        title: 'Historical completed task',
        lifecycle: VideoDownloadJobLifecycle.completed,
      ),
    ]);
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('629.2 MB'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('download-entry-history')),
        matching: find.text(t.download_task_status_completed),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  // 删除确认里的「同时删除文件」行由框架 CheckboxListTile 换成了共享 MD3
  // `FushiListItem` + 裸 `Checkbox`（MD3 守卫禁用本地 chrome）。换件必须等价：
  // 勾选框本身可点、整行也可点、默认不删文件、勾选后的取值真的穿到 onDelete。
  testWidgets('delete confirm passes the delete-files choice through', (
    WidgetTester tester,
  ) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    final List<bool> deleteCalls = <bool>[];
    await _pumpPanel(
      tester,
      panel: VideoDownloadJobsPanel(
        store: store,
        onDelete: (VideoDownloadJobRow job, {required bool deleteFiles}) async {
          deleteCalls.add(deleteFiles);
        },
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(
        id: 'gone',
        title: 'Finished task',
        lifecycle: VideoDownloadJobLifecycle.completed,
      ),
    ]);
    await tester.pump();
    await tester.pump();

    Future<void> openDialog() async {
      await openDownloadRowMenu(tester, 'gone');
      await tester.tap(downloadRowMenuItem('gone', 'delete'));
      await tester.pumpAndSettle();
    }

    Finder checkboxRow() => find.byKey(
      const ValueKey<String>('video-download-job-delete-files-gone'),
    );
    bool checked() => tester
        .widget<Checkbox>(
          glassUnwrap<Checkbox>(
            find.descendant(of: checkboxRow(), matching: find.byType(Checkbox)),
          ),
        )
        .value!;

    // ① 不碰勾选框直接确认 ⇒ 默认保留文件。
    await openDialog();
    expect(checked(), isFalse, reason: '删除文件是破坏性选项，默认必须不勾');
    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-download-job-delete-confirm-gone'),
      ),
    );
    await tester.pumpAndSettle();
    expect(deleteCalls, <bool>[false]);

    // ② 点勾选框本身翻转。
    await openDialog();
    await tester.tap(
      find.descendant(of: checkboxRow(), matching: find.byType(Checkbox)),
    );
    await tester.pump();
    expect(checked(), isTrue);
    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-download-job-delete-confirm-gone'),
      ),
    );
    await tester.pumpAndSettle();
    expect(deleteCalls, <bool>[false, true]);

    // ③ 点整行（标题文字）同样翻转——这是 CheckboxListTile 原有的整行命中区，
    //    换成 FushiListItem 后靠 onTap 保住，丢了就是可点区域缩水。
    await openDialog();
    await tester.tap(find.text(t.download_task_delete_files));
    await tester.pump();
    expect(checked(), isTrue, reason: '整行命中区不得随组件替换丢失');
    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-download-job-delete-confirm-gone'),
      ),
    );
    await tester.pumpAndSettle();
    expect(deleteCalls, <bool>[false, true, true]);
    expect(tester.takeException(), isNull);
  });

  // 用户报障：「没办法设置每个任务的优先权」。priority 列和 DAO 侧的
  // `priority DESC` 排序一直都在，缺的就是这个写入口。
  testWidgets('优先级菜单把选中的档位原样交给宿主（绝对值，不是加减）', (WidgetTester tester) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    final List<(String, int)> calls = <(String, int)>[];
    await _pumpPanel(
      tester,
      panel: VideoDownloadJobsPanel(
        store: store,
        onSetPriority: (VideoDownloadJobRow job, int priority) async {
          calls.add((job.jobId, priority));
        },
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(id: 'active', title: 'Downloading show'),
    ]);
    await tester.pumpAndSettle();

    await openDownloadDetail(tester, 'active');
    await tester.tap(
      find.byKey(const ValueKey<String>('video-download-job-priority-active')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.download_task_priority_high).last);
    await tester.pumpAndSettle();

    expect(
      calls,
      <(String, int)>[('active', 1)],
      reason:
          '菜单选「高」必须原样传 1。用加减实现的话反复点会漂，'
          '同一档点两次得到不同结果。',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('已完成的任务不给优先级入口（调了也不会被重新取走）', (WidgetTester tester) async {
    final _MemoryJobsStore store = _MemoryJobsStore();
    addTearDown(store.close);
    await _pumpPanel(
      tester,
      panel: VideoDownloadJobsPanel(
        store: store,
        onSetPriority: (VideoDownloadJobRow job, int priority) async {},
      ),
    );
    store.emit(<VideoDownloadJobRow>[
      _job(
        id: 'done',
        title: 'Finished show',
        lifecycle: VideoDownloadJobLifecycle.completed,
        progress: 1,
        completedAt: 10,
      ),
    ]);
    await tester.pumpAndSettle();
    await openDownloadDetail(tester, 'done');

    expect(
      find.byKey(const ValueKey<String>('video-download-job-priority-done')),
      findsNothing,
      reason: '给一个不会再被取走的任务露出「优先级」，等于骗用户能插队。',
    );
  });

  // 边下边播（videoDownloadJobEarlyImport）：只给正在下载、有后端任务、
  // 还没提前入库过的受管视频任务；入过之后改显示「已入库，可边下边播」。
  testWidgets(
    'import-early entry: only downloading managed jobs not yet imported',
    (WidgetTester tester) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      final List<String> requested = <String>[];
      await _pumpPanel(
        tester,
        size: const Size(1200, 1800),
        panel: VideoDownloadJobsPanel(
          store: store,
          onImportWhileDownloading: (VideoDownloadJobRow job) async {
            requested.add(job.jobId);
          },
        ),
      );
      store.emit(<VideoDownloadJobRow>[
        _job(
          id: 'downloading',
          title: 'Show downloading',
        ).copyWith(torrentHash: const Value<String?>('downloading-hash')),
        _job(id: 'early', title: 'Show early').copyWith(
          torrentHash: const Value<String?>('early-hash'),
          importedEarlyAt: const Value<int?>(5),
        ),
        _job(
          id: 'domain',
          title: 'Show domain',
          organizationPolicy: 'discovery-novel',
        ).copyWith(torrentHash: const Value<String?>('domain-hash')),
        _job(
          id: 'queued',
          title: 'Show queued',
          stage: VideoDownloadJobStage.enqueue,
        ).copyWith(torrentHash: const Value<String?>('queued-hash')),
      ]);
      await tester.pumpAndSettle();

      for (final String id in <String>[
        'downloading',
        'early',
        'domain',
        'queued',
      ]) {
        await openDownloadDetail(tester, id);
        expect(
          downloadDetailAction(id, 'import-early'),
          id == 'downloading' ? findsOneWidget : findsNothing,
          reason: id,
        );
        expect(
          find.byKey(ValueKey<String>('video-download-job-imported-early-$id')),
          id == 'early' ? findsOneWidget : findsNothing,
          reason: id,
        );
      }

      await openDownloadDetail(tester, 'downloading');
      await tester.tap(downloadDetailAction('downloading', 'import-early'));
      await tester.pumpAndSettle();
      expect(requested, <String>['downloading']);
      expect(tester.takeException(), isNull);
    },
  );

  // 标记（imported_early_at）只表示文件已放进来源；库里没有条目时不能说「已入库」，
  // 且入口保留让用户重试入库（admittedLoader 决定库里有没有）。
  testWidgets(
    'placed but not admitted: neutral label and entry kept; admitted: label only',
    (WidgetTester tester) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      final List<String> requested = <String>[];
      await _pumpPanel(
        tester,
        size: const Size(1200, 1800),
        panel: VideoDownloadJobsPanel(
          store: store,
          admittedLoader: (Iterable<VideoDownloadJobRow> jobs) async =>
              <String>{'admitted'},
          onImportWhileDownloading: (VideoDownloadJobRow job) async {
            requested.add(job.jobId);
          },
        ),
      );
      VideoDownloadJobRow placed(String id) =>
          _job(id: id, title: 'Show $id').copyWith(
            torrentHash: Value<String?>('$id-hash'),
            importedEarlyAt: const Value<int?>(5),
          );
      store.emit(<VideoDownloadJobRow>[placed('admitted'), placed('stuck')]);
      await tester.pumpAndSettle();

      Finder byKey(String key) => find.byKey(ValueKey<String>(key));
      await openDownloadDetail(tester, 'admitted');
      expect(
        byKey('video-download-job-imported-early-admitted'),
        findsOneWidget,
      );
      expect(find.text(t.download_task_imported_early), findsOneWidget);
      expect(downloadDetailAction('admitted', 'import-early'), findsNothing);

      await openDownloadDetail(tester, 'stuck');
      expect(byKey('video-download-job-imported-early-stuck'), findsNothing);
      expect(
        byKey('video-download-job-placed-in-source-stuck'),
        findsOneWidget,
      );
      expect(find.text(t.download_task_placed_in_source), findsOneWidget);
      expect(
        downloadDetailAction('stuck', 'import-early'),
        findsOneWidget,
        reason: '库里没有条目，入口必须保留以便重试入库',
      );

      await tester.tap(downloadDetailAction('stuck', 'import-early'));
      await tester.pumpAndSettle();
      expect(requested, <String>['stuck']);
      expect(tester.takeException(), isNull);
    },
  );

  // 改名 / 移动（videoDownloadJobCanRelocate）：行「⋯」菜单与详情里的按钮
  // 两处入口，只给已完成的受管视频任务；按域入库、仅下载、未完成的都不给；busy 时整组动作撤下。
  group('relocate entries', () {
    VideoDownloadJobRow done(String id, {String policy = 'library'}) => _job(
      id: id,
      title: 'Show $id',
      lifecycle: VideoDownloadJobLifecycle.completed,
      progress: 1,
      completedAt: 10,
      organizationPolicy: policy,
    ).copyWith(torrentHash: Value<String?>('$id-hash'));

    List<VideoDownloadJobRow> jobs() => <VideoDownloadJobRow>[
      done('managed'),
      _job(
        id: 'active',
        title: 'Show active',
      ).copyWith(torrentHash: const Value<String?>('active-hash')),
      done('domain', policy: 'discovery-novel'),
      done('dlonly', policy: 'download-only-audiobook'),
    ];

    Finder relocateKey(String id) => downloadDetailAction(id, 'relocate');

    testWidgets('detail: only completed managed jobs, withdrawn while busy', (
      WidgetTester tester,
    ) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      final Completer<void> gate = Completer<void>();
      final List<String> relocated = <String>[];
      await _pumpPanel(
        tester,
        size: const Size(1200, 1800),
        panel: VideoDownloadJobsPanel(
          store: store,
          onRelocate: (VideoDownloadJobRow job) async {
            relocated.add(job.jobId);
            await gate.future;
          },
        ),
      );
      store.emit(jobs());
      await tester.pumpAndSettle();

      for (final String id in <String>[
        'active',
        'domain',
        'dlonly',
        'managed',
      ]) {
        await openDownloadDetail(tester, id);
        expect(
          relocateKey(id),
          id == 'managed' ? findsOneWidget : findsNothing,
          reason: id,
        );
      }

      await tester.tap(relocateKey('managed'));
      await tester.pump();
      expect(relocated, <String>['managed']);
      expect(relocateKey('managed'), findsNothing, reason: 'busy 时不能再点第二次');

      gate.complete();
      await tester.pumpAndSettle();
      expect(relocateKey('managed'), findsOneWidget);
    });

    testWidgets('row overflow menu lists it only for managed jobs', (
      WidgetTester tester,
    ) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      await _pumpPanel(
        tester,
        size: const Size(1100, 1600),
        panel: VideoDownloadJobsPanel(
          store: store,
          onRelocate: (VideoDownloadJobRow job) async {},
          // 删除让每张卡都有「⋯」菜单（没有任何菜单项时不画菜单按钮）。
          onDelete:
              (VideoDownloadJobRow job, {required bool deleteFiles}) async {},
        ),
      );
      store.emit(jobs());
      await tester.pumpAndSettle();

      for (final String id in <String>[
        'managed',
        'active',
        'domain',
        'dlonly',
      ]) {
        await tester.tap(
          find.byKey(ValueKey<String>('download-task-menu-$id')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(t.download_task_relocate),
          id == 'managed' ? findsOneWidget : findsNothing,
          reason: '「⋯」菜单 $id',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
    });
  });

  // 任务列表搜索 + 排序（2026-08-21 用户点名：任务缺排序、缺搜索）。
  group('sort & search', () {
    test('发布名与归一化后的标题都能搜到（全角 / 大小写不挡命中）', () {
      final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
        for (final (String id, String title) in <(String, String)>[
          ('a', 'Fate／stay night'),
          ('b', 'Other Show'),
        ])
          videoDownloadJobTaskEntry(
            _job(id: id, title: title),
            builder: (_) => const SizedBox.shrink(),
          ),
      ];
      List<String> hit(String query) => <String>[
        for (final DownloadTaskEntry task in selectDownloadTasks(
          tasks,
          query: query,
        ))
          task.id,
      ];
      expect(hit('fate stay'), <String>['a']);
      expect(hit('A-Rather-Long-Release-Group'), hasLength(2));
    });

    testWidgets('搜索框过滤任务卡片，无命中给空态', (WidgetTester tester) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      await _pumpPanel(tester, panel: VideoDownloadJobsPanel(store: store));
      store.emit(<VideoDownloadJobRow>[
        _job(id: 'a', title: 'Alpha Show'),
        _job(id: 'b', title: 'Beta Show'),
      ]);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('video-download-job-a')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('video-download-job-b')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('download-task-search')),
        'alpha',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('video-download-job-a')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('video-download-job-b')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('download-task-search')),
        'zzz-no-match',
      );
      await tester.pumpAndSettle();
      expect(
        find.text(t.download_task_no_match),
        findsOneWidget,
        reason: '无命中要说清是搜索没命中，不能复用「没有任务」空态',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('排序菜单切到名称序后卡片顺序变化', (WidgetTester tester) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      await _pumpPanel(tester, panel: VideoDownloadJobsPanel(store: store));
      store.emit(<VideoDownloadJobRow>[
        _job(id: 'new', title: 'Zeta Newest').copyWith(createdAt: 200),
        _job(id: 'old', title: 'Alpha Oldest').copyWith(createdAt: 10),
      ]);
      await tester.pumpAndSettle();

      double topOf(String id) => tester
          .getTopLeft(find.byKey(ValueKey<String>('video-download-job-$id')))
          .dy;
      expect(topOf('new') < topOf('old'), isTrue, reason: '默认按添加时间倒序，最新在上');

      await tapDownloadView(tester, 'sort-title');
      expect(
        topOf('old') < topOf('new'),
        isTrue,
        reason: '名称序 Alpha 在 Zeta 之上',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('kind filter (BUG-1937)', () {
    test('非发现域一律算视频，发现域按名精确匹配', () {
      DownloadTaskKind kindOf(String mediaKind) => videoDownloadJobTaskEntry(
        _job(id: mediaKind, title: mediaKind).copyWith(mediaKind: mediaKind),
        builder: (_) => const SizedBox.shrink(),
      ).kind;
      for (final String value in <String>['tv', 'movie', 'unknown-x']) {
        expect(
          kindOf(value),
          DownloadTaskKind.video,
          reason: '$value：不写白名单免得漏成幽灵',
        );
      }
      expect(kindOf('game'), DownloadTaskKind.game);
      expect(kindOf('novel'), DownloadTaskKind.novel);
      expect(kindOf('audiobook'), DownloadTaskKind.audiobook);
      expect(kindOf('manga'), DownloadTaskKind.manga);
    });

    testWidgets('左栏选「游戏」只剩游戏任务，叠加筛到空给「没有匹配」，再点恢复', (WidgetTester tester) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      await _pumpPanel(
        tester,
        size: const Size(1280, 900),
        panel: VideoDownloadJobsPanel(store: store),
      );
      store.emit(<VideoDownloadJobRow>[
        _job(id: 'tv', title: 'Some Show').copyWith(mediaKind: 'tv'),
        _job(id: 'game', title: 'Some Game').copyWith(mediaKind: 'game'),
      ]);
      await tester.pumpAndSettle();
      Finder job(String id) =>
          find.byKey(ValueKey<String>('video-download-job-$id'));
      Finder rail(String id) =>
          find.byKey(ValueKey<String>('download-task-$id'));
      expect(job('tv'), findsOneWidget);
      expect(job('game'), findsOneWidget);

      await tester.tap(rail('kind-games'));
      await tester.pumpAndSettle();
      expect(job('tv'), findsNothing);
      expect(job('game'), findsOneWidget);

      await tester.tap(rail('status-completed'));
      await tester.pumpAndSettle();
      expect(find.text(t.download_task_no_match), findsOneWidget);

      await tester.tap(rail('status-all'));
      await tester.pumpAndSettle();
      await tester.tap(rail('kind-games'));
      await tester.pumpAndSettle();
      expect(job('tv'), findsOneWidget);
      expect(job('game'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('工具条在 360 逻辑像素宽不溢出', (WidgetTester tester) async {
      final _MemoryJobsStore store = _MemoryJobsStore();
      addTearDown(store.close);
      await _pumpPanel(
        tester,
        panel: VideoDownloadJobsPanel(store: store),
        size: const Size(360, 640),
      );
      store.emit(<VideoDownloadJobRow>[_job(id: 'a', title: 'A')]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
