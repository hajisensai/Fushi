import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';

import 'package:fushi/src/media/discovery/direct_link_download.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi/src/ops/ctl_locked_downloads.dart';

import '../helpers/source_guard.dart';

/// #6293（Feedback: 2-wrrHhZSs）：手动添加的磁力 / 直链下载任务按记录的作品归属过滤，
/// 不按标题猜；直链队列任务与非视频手动导入任务同样记录归属并在控制通道按归属遮盖。
void main() {
  late FushiDatabase db;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'locked-vid',
        title: '秘密の作品',
        videoPath: StoredPath.external('/v/locked.mkv'),
      ),
    );
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'locked-book',
        title: '秘密の本',
        epubPath: '/b/locked.epub',
        extractDir: rootRegistry.toStored('/b/locked'),
        chapterCount: 1,
        chaptersJson: '["ch1"]',
        importedAt: 1,
      ),
    );
    await db.setMediaLocked(TagHostKind.video, 'locked-vid', true);
    await db.setMediaLocked(TagHostKind.epub, 'locked-book', true);
  });

  tearDown(() => db.close());

  test('不按标题猜：没有记录作品归属的手动任务与直链任务即使标题同名也不应被按标题误猜隐藏', () async {
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: 'manual-unowned-same-title',
        resourceProvider: 'manual',
        selectedResourceId: 'hash-unowned',
        mediaKind: 'movie',
        title: '秘密の作品',
        backendKind: 'qbittorrent',
        fingerprint: 'fp-unowned',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    final DiscoveryDownloadTask directUnowned =
        DiscoveryDownloadTask.forTesting(
          item: buildDirectLinkDiscoveryItem(
            url: 'https://example.com/books/secret.epub',
            kind: DiscoveryMediaKind.novel,
            title: '秘密の本',
          ),
        );

    final CtlLockedDownloads locked = await CtlLockedDownloads.load(
      db,
      directTasks: <DiscoveryDownloadTask>[directUnowned],
    );
    expect(
      locked.hidesJob('manual-unowned-same-title'),
      isFalse,
      reason: '没有记录作品归属的手动任务不得按标题猜测过滤',
    );
    expect(
      locked.hidesJob('$kCtlDirectDownloadIdPrefix${directUnowned.taskId}'),
      isFalse,
      reason: '没有记录作品归属的直链任务不得按标题猜测过滤',
    );
    final Map<String, Object?> maskedWire = locked.works.row(
      directDownloadTaskToWire(directUnowned),
      hidden: locked.hidesJob(
        '$kCtlDirectDownloadIdPrefix${directUnowned.taskId}',
      ),
      matchContent: false,
      keep: const <String>{'mediaKind'},
    );
    expect(maskedWire['locked'], isNull);
    expect(maskedWire['title'], '秘密の本');
  });

  test('手动磁力任务按 identityJson 记录的作品归属过滤，而非按发布标题猜', () async {
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: 'manual-owned-release-name',
        resourceProvider: 'manual',
        selectedResourceId: 'hash-owned',
        mediaKind: 'movie',
        title: '[SubGroup] Release - 01 [1080p].mkv',
        identityJson: Value<String?>(
          encodeDownloadWorkOwnership(const <String>['video:locked-vid']),
        ),
        backendKind: 'qbittorrent',
        fingerprint: 'fp-owned',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: 'manual-book-imported-backfill',
        resourceProvider: 'manual',
        selectedResourceId: 'hash-book',
        mediaKind: 'novel',
        title: '[Pack] Novel Vol 01.zip',
        identityJson: Value<String?>(
          withDownloadWorkOwnership(null, const <String>['locked-book']),
        ),
        backendKind: 'qbittorrent',
        fingerprint: 'fp-book',
        createdAt: 1,
        updatedAt: 1,
      ),
    );

    final CtlLockedDownloads locked = await CtlLockedDownloads.load(db);
    expect(
      locked.hidesJob('manual-owned-release-name'),
      isTrue,
      reason: '任务上记录了上锁作品归属，即使标题是发布名也必须隐藏',
    );
    expect(
      locked.hidesJob('manual-book-imported-backfill'),
      isTrue,
      reason: '非视频手动任务导入落库回写作品归属后，必须按归属隐藏',
    );
  });

  test('直链任务按显式 ownerWorkKey 或导入结果 importedKeys 隐藏', () async {
    final DiscoveryDownloadTask directByOwner =
        DiscoveryDownloadTask.forTesting(
          item: buildDirectLinkDiscoveryItem(
            url: 'https://example.com/dl/a.epub',
            kind: DiscoveryMediaKind.novel,
            title: 'release-a.epub',
            ownerWorkKey: 'book:locked-book',
          ),
        );
    final DiscoveryDownloadTask directByImported =
        DiscoveryDownloadTask.forTesting(
          item: buildDirectLinkDiscoveryItem(
            url: 'https://example.com/dl/b.epub',
            kind: DiscoveryMediaKind.novel,
            title: 'release-b.epub',
          ),
          status: DiscoveryDownloadStatus.done,
          importOutcome: const DiscoveryImportOutcome(
            importedCount: 1,
            summary: 'locked-book',
            importedKeys: <String>['locked-book'],
          ),
        );

    final CtlLockedDownloads locked = await CtlLockedDownloads.load(
      db,
      directTasks: <DiscoveryDownloadTask>[directByOwner, directByImported],
    );
    expect(
      locked.hidesJob('$kCtlDirectDownloadIdPrefix${directByOwner.taskId}'),
      isTrue,
    );
    expect(
      locked.hidesJob('$kCtlDirectDownloadIdPrefix${directByImported.taskId}'),
      isTrue,
    );
  });

  test('withDownloadWorkOwnership 与 VideoMediaReference 编解码兼容互不破坏', () {
    final VideoMediaReference ref = VideoMediaReference(
      providerId: 'tmdb',
      mediaId: '42',
      mediaKind: VideoMetadataMediaKind.tv,
      discoveryCategory: VideoDiscoveryCategory.anime,
      title: 'Show',
    );
    final String base = encodeVideoMediaReference(ref);
    final String merged = withDownloadWorkOwnership(base, const <String>[
      'video:locked-vid',
      'book:locked-book',
    ])!;
    expect(decodeDownloadWorkOwnership(merged), <String>[
      'video:locked-vid',
      'book:locked-book',
    ]);
    final VideoMediaReference? decodedRef = decodeVideoMediaReference(merged);
    expect(decodedRef?.providerId, 'tmdb');
    expect(decodedRef?.mediaId, '42');
    // 只有归属键没有媒体引用时，decodeVideoMediaReference 安全退回 null。
    expect(
      decodeVideoMediaReference(
        encodeDownloadWorkOwnership(const <String>['book:locked-book']),
      ),
      isNull,
    );
  });

  test('控制通道下载门面把直链队列传给 CtlLockedDownloads，并按归属而非标题遮盖', () {
    final String routes = compactCode(
      maskComments(
        File('lib/src/ops/ctl_download_job_routes.dart').readAsStringSync(),
      ),
    );
    expect(
      routes,
      contains(
        'directTasks:_appModel.discoveryHost.discoveryDownloadQueue.tasks',
      ),
      reason: '直链任务必须参与 CtlLockedDownloads 归属过滤',
    );
    expect(
      routes,
      contains('matchContent:false'),
      reason: '控制通道列下载任务只按归属遮盖，不按标题猜',
    );

    final String lockedSrc = compactCode(
      maskComments(
        File('lib/src/ops/ctl_locked_downloads.dart').readAsStringSync(),
      ),
    );
    expect(
      lockedSrc,
      isNot(contains('works.names(job.title)')),
      reason: 'CtlLockedDownloads 不得按 job.title 猜作品归属',
    );
  });
}
