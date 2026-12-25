import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart'
    show downloadGroupProgress;
import 'package:fushi/src/media/download_tasks/download_task_card.dart'
    show DownloadTaskTone;
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/downloads/video_download_job_display.dart';
import 'package:fushi/src/pages/implementations/video_download_jobs_panel.dart'
    show videoDownloadJobTaskEntry;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:material_ui/material_ui.dart';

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

TorrentSnapshot _snapshot(
  TorrentPhase phase, {
  double progress = 0.04,
  bool downloadDone = false,
  int amountLeft = 960,
}) => TorrentSnapshot(
  hash: 'hash',
  name: 'release',
  progress: progress,
  phase: phase,
  downloadDone: downloadDone,
  savePath: '/downloads',
  contentPath: '/downloads/release',
  amountLeft: amountLeft,
  totalSizeBytes: 1000,
  downRateBps: 10,
  upRateBps: 0,
  downloadedBytes: 40,
  uploadedBytes: 0,
);

const String _completed = VideoDownloadJobLifecycle.completed;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  // BUG-5162：已完成任务以 DB lifecycle 为准。引擎回退（重新校验后进度归零、
  // 文件被挪走）时不再显示「完成色 + 下载中 4%」，而是「待校验」+ 满进度。
  group('completed lifecycle is authoritative', () {
    for (final TorrentPhase phase in <TorrentPhase>[
      TorrentPhase.downloading,
      TorrentPhase.stalled,
      TorrentPhase.metadata,
      TorrentPhase.queued,
      TorrentPhase.paused,
      TorrentPhase.error,
      TorrentPhase.unknown,
    ]) {
      test('backend regressed to ${phase.name} at 4% -> needs recheck', () {
        final VideoDownloadJobDisplay display = videoDownloadJobDisplay(
          _job(id: 'j', title: 'T', lifecycle: _completed),
          _snapshot(phase),
        );
        expect(display.backendIncomplete, isTrue);
        expect(display.status, DownloadTaskStatus.completed);
        expect(display.progress, 1);
        expect(display.tone, DownloadTaskTone.warning);
        expect(display.transferring, isFalse);
        expect(display.phase, isNull);
        expect(
          videoDownloadJobDisplayStatusLabel(display),
          t.download_task_status_needs_recheck,
        );
      });
    }

    test('seeding / finished / paused-seed / queued-seed stay completed', () {
      final Map<TorrentSnapshot, String> cases = <TorrentSnapshot, String>{
        _snapshot(TorrentPhase.seeding, progress: 1, amountLeft: 0):
            t.download_task_status_seeding,
        _snapshot(TorrentPhase.finished, progress: 1, amountLeft: 0):
            t.download_task_status_completed,
        _snapshot(TorrentPhase.paused, progress: 1, amountLeft: 0):
            t.download_task_status_paused,
        _snapshot(TorrentPhase.queued, downloadDone: true):
            t.download_task_status_queued,
        _snapshot(TorrentPhase.moving, progress: 1, amountLeft: 0):
            t.download_task_status_moving,
      };
      cases.forEach((TorrentSnapshot snapshot, String label) {
        final VideoDownloadJobDisplay display = videoDownloadJobDisplay(
          _job(id: 'j', title: 'T', lifecycle: _completed),
          snapshot,
        );
        expect(display.backendIncomplete, isFalse, reason: label);
        expect(display.tone, DownloadTaskTone.completed, reason: label);
        expect(display.progress, 1, reason: label);
        expect(videoDownloadJobDisplayStatusLabel(display), label);
      });
    });

    test('a recheck in flight reads as checking, still at full progress', () {
      final VideoDownloadJobDisplay display = videoDownloadJobDisplay(
        _job(id: 'j', title: 'T', lifecycle: _completed),
        _snapshot(TorrentPhase.checking, progress: 0.3),
      );
      expect(display.backendIncomplete, isFalse);
      expect(display.progress, 1);
      expect(display.tone, DownloadTaskTone.completed);
      expect(
        videoDownloadJobDisplayStatusLabel(display),
        t.download_task_status_checking,
      );
    });

    test('no backend torrent left: plain completed', () {
      final VideoDownloadJobDisplay display = videoDownloadJobDisplay(
        _job(id: 'j', title: 'T', lifecycle: _completed, progress: 0.2),
        null,
      );
      expect(display.backendIncomplete, isFalse);
      expect(display.progress, 1);
      expect(
        videoDownloadJobDisplayStatusLabel(display),
        t.download_task_status_completed,
      );
    });
  });

  group('other lifecycles only accept the phases they allow', () {
    test('user-paused job never reads as downloading', () {
      final VideoDownloadJobRow job = _job(
        id: 'j',
        title: 'T',
        lifecycle: VideoDownloadJobLifecycle.cancelled,
      );
      final VideoDownloadJobDisplay racing = videoDownloadJobDisplay(
        job,
        _snapshot(TorrentPhase.downloading, progress: 0.5),
      );
      expect(racing.phase, isNull);
      expect(videoDownloadJobDisplayStatusLabel(racing), isNull);
      expect(racing.tone, DownloadTaskTone.paused);
      expect(racing.status, DownloadTaskStatus.cancelled);
      expect(racing.transferring, isFalse);
      // 进度是已落盘字节的事实，不与「已暂停」矛盾，照实显示。
      expect(racing.progress, 0.5);
      final VideoDownloadJobDisplay paused = videoDownloadJobDisplay(
        job,
        _snapshot(TorrentPhase.paused, progress: 0.5),
      );
      expect(
        videoDownloadJobDisplayStatusLabel(paused),
        t.download_task_status_paused,
      );
    });

    test('failed / needs-attention job never reads as seeding', () {
      for (final String lifecycle in <String>[
        VideoDownloadJobLifecycle.failed,
        VideoDownloadJobLifecycle.needsAttention,
      ]) {
        final VideoDownloadJobDisplay display = videoDownloadJobDisplay(
          _job(id: 'j', title: 'T', lifecycle: lifecycle),
          _snapshot(TorrentPhase.seeding, progress: 1, amountLeft: 0),
        );
        expect(videoDownloadJobDisplayStatusLabel(display), isNull);
        expect(display.tone, DownloadTaskTone.error);
        expect(display.status, DownloadTaskStatus.attention);
        expect(display.seeding, isTrue);
      }
    });

    test('active job follows the live backend phase', () {
      final VideoDownloadJobRow job = _job(id: 'j', title: 'T');
      VideoDownloadJobDisplay of(TorrentSnapshot? snapshot) =>
          videoDownloadJobDisplay(job, snapshot);
      expect(of(null).phase, TorrentPhase.downloading);
      expect(of(null).progress, 0.4);
      expect(of(null).transferring, isTrue);
      expect(
        of(_snapshot(TorrentPhase.paused)).status,
        DownloadTaskStatus.paused,
      );
      expect(of(_snapshot(TorrentPhase.paused)).tone, DownloadTaskTone.paused);
      expect(
        of(_snapshot(TorrentPhase.queued)).status,
        DownloadTaskStatus.queued,
      );
      expect(
        of(_snapshot(TorrentPhase.error)).status,
        DownloadTaskStatus.attention,
      );
      expect(of(_snapshot(TorrentPhase.downloading)).progress, 0.04);
      expect(
        of(_snapshot(TorrentPhase.downloading)).tone,
        DownloadTaskTone.active,
      );
    });
  });

  test('unified entry and group header agree with the card source', () {
    final DownloadTaskEntry regressed = videoDownloadJobTaskEntry(
      _job(id: 'done', title: 'T', lifecycle: _completed),
      snapshot: _snapshot(TorrentPhase.downloading),
      builder: (BuildContext context) => const SizedBox.shrink(),
    );
    expect(regressed.status, DownloadTaskStatus.completed);
    expect(regressed.progress, 1);
    final DownloadTaskEntry running = videoDownloadJobTaskEntry(
      _job(id: 'run', title: 'T'),
      snapshot: _snapshot(TorrentPhase.downloading, progress: 0.5),
      builder: (BuildContext context) => const SizedBox.shrink(),
    );
    expect(running.progress, 0.5);
    expect(
      downloadGroupProgress(<DownloadTaskEntry>[regressed, running]),
      0.75,
    );
  });

  // 守卫：面板不再自己把 lifecycle 与快照揉成状态。`TorrentPhase.` 只许出现在
  // 做种暂停 / 继续的可用性判据里（两处，动作而非显示）；进度不直接读快照。
  test('panel derives display state only through videoDownloadJobDisplay', () {
    final String panel = File(
      'lib/src/pages/implementations/video_download_jobs_panel.dart',
    ).readAsStringSync();
    // 列表条目与卡片各取一次，都走同一个函数。
    expect(
      RegExp(
        r'videoDownloadJobDisplay\(\s*job,\s*_?snapshot,?\s*\)',
      ).allMatches(panel).length,
      2,
    );
    expect('TorrentPhase.'.allMatches(panel).length, 2);
    expect(panel, isNot(contains('snapshot?.progress')));
    expect(panel, isNot(contains('.phase)')));
  });
}
