import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi/src/media/discovery/discovery_download_tasks_section.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/download_tasks/manga_download_tasks_section.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/shortcut_scope.dart';

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    ProviderScope(
      child: TranslationProvider(
        child: withShortcutScope(MaterialApp(home: Scaffold(body: child))),
      ),
    ),
  );
}

/// 不 start 的服务：行停在 queued，状态由测试直接写表。时钟单调递增，让
/// `created_at` 与入队顺序一致（同毫秒入队会退化成按 job_id 哈希排序）。
MangaDownloadService _service(FushiDatabase db) {
  int tick = 0;
  return MangaDownloadService(
    database: db,
    serviceFor: (_) => throw UnimplementedError('本测试不跑 worker'),
    clock: () => DateTime.fromMillisecondsSinceEpoch(++tick),
  );
}

void main() {
  test(
    'manga selective cleanup removes only that row and keeps the others',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final MangaDownloadService service = _service(db);
      addTearDown(() async {
        service.dispose();
        await db.close();
      });
      expect(
        await service.enqueueMokuroVolumes(
          seriesName: 'Series',
          volumeNames: <String>['01', '02', '03'],
        ),
        3,
      );
      final List<MangaDownloadJobRow> rows = await service.listJobs();
      final MangaDownloadJobRow running = rows[0];
      final MangaDownloadJobRow removed = rows[1];
      final MangaDownloadJobRow retained = rows[2];
      await db.updateMangaDownloadJobStatus(
        running.jobId,
        status: MangaDownloadJobStatus.running,
        updatedAt: 1,
      );
      await db.updateMangaDownloadJobStatus(
        removed.jobId,
        status: MangaDownloadJobStatus.done,
        updatedAt: 1,
      );
      await db.updateMangaDownloadJobStatus(
        retained.jobId,
        status: MangaDownloadJobStatus.failed,
        updatedAt: 1,
      );
      await service.remove(removed.jobId);
      expect(
        (await service.listJobs())
            .map((MangaDownloadJobRow r) => r.jobId)
            .toList(),
        <String>[running.jobId, retained.jobId],
      );
      // 再删一次是空操作，不影响其它行。
      await service.remove(removed.jobId);
      expect(await service.listJobs(), hasLength(2));
    },
  );

  testWidgets(
    'direct builder includes empty queue, kinds and stable enqueue metadata',
    (WidgetTester tester) async {
      final DiscoveryDownloadQueue queue = DiscoveryDownloadQueue(
        resolvePayload: (DiscoveryResourceItem item) =>
            Completer<DiscoveryPayload>().future,
        importer: (DiscoveryDownloadTask task, File file) async =>
            const DiscoveryImportOutcome(),
      );
      addTearDown(queue.dispose);
      List<DownloadTaskEntry>? entries;
      await _pump(
        tester,
        DiscoveryDownloadTasksSection(
          queueOverride: queue,
          tasksBuilder: (BuildContext context, List<DownloadTaskEntry> tasks) {
            entries = tasks;
            return const SizedBox();
          },
        ),
      );
      expect(entries, isEmpty);
      final int before = DateTime.now().millisecondsSinceEpoch;
      for (final DiscoveryMediaKind kind in DiscoveryMediaKind.values) {
        queue.enqueue(
          DiscoveryResourceItem(
            id: kind.name,
            sourceId: 'source',
            title: 'Shared title Vol 1',
            kind: kind,
            payloadKind: DiscoveryPayloadKind.httpFile,
            payload: const DiscoveryHttpPayload(
              url: 'https://example.com/file',
            ),
          ),
          destinationDir: '',
        );
      }
      await tester.pump();
      expect(entries, hasLength(4));
      expect(
        entries!.map((DownloadTaskEntry entry) => entry.kind),
        <DownloadTaskKind>[
          DownloadTaskKind.novel,
          DownloadTaskKind.audiobook,
          DownloadTaskKind.game,
          DownloadTaskKind.manga,
        ],
      );
      expect(entries!.first.status, DownloadTaskStatus.active);
      expect(entries!.last.status, DownloadTaskStatus.queued);
      expect(
        entries!.every(
          (DownloadTaskEntry entry) => entry.collectionKey == null,
        ),
        isTrue,
      );
      expect(entries!.first.createdAt, greaterThanOrEqualTo(before));
      expect(entries!.first.actions.clear, isNull);
      expect(entries!.first.actions.retry, isNull);
      final String originalId = entries!.last.id;
      final int? originalCreatedAt = entries!.last.createdAt;
      queue.tasks.last.status = DiscoveryDownloadStatus.failed;
      queue.retry(queue.tasks.last);
      await tester.pump();
      expect(entries!.last.id, originalId);
      expect(entries!.last.createdAt, originalCreatedAt);
      queue.tasks.last.status = DiscoveryDownloadStatus.failed;
      await _pump(
        tester,
        DiscoveryDownloadTasksSection(
          queueOverride: queue,
          tasksBuilder: (BuildContext context, List<DownloadTaskEntry> tasks) {
            entries = tasks;
            return const SizedBox();
          },
        ),
      );
      expect(entries!.last.actions.retry, isNotNull);
      await entries!.last.actions.clear!();
      await tester.pump();
      expect(queue.tasks, hasLength(3));
      expect(queue.tasks.first.status, DiscoveryDownloadStatus.running);

      final BuildContext context = tester.element(find.byType(Scaffold));
      expect(entries!.first.builder(context), isA<DownloadTaskCard>());
    },
  );

  testWidgets(
    'manga groups exact series and re-enqueue of a done volume reuses its row',
    (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final MangaDownloadService service = _service(db);
      addTearDown(() async {
        service.dispose();
        await db.close();
      });
      List<DownloadTaskEntry>? entries;
      await _pump(
        tester,
        MangaDownloadTasksSection(
          sourcesOverride: MangaDownloadTaskSources(downloads: service),
          tasksBuilder: (BuildContext context, List<DownloadTaskEntry> tasks) {
            entries = tasks;
            return const SizedBox();
          },
        ),
      );
      await tester.pump();
      expect(entries, isEmpty);
      await service.enqueueMokuroVolumes(
        seriesName: 'Series',
        volumeNames: <String>['01', '02'],
      );
      await service.enqueueMokuroVolumes(
        seriesName: 'Series Special',
        volumeNames: <String>['01'],
      );
      await tester.pump();
      expect(entries, hasLength(3));
      expect(entries![0].collectionKey, entries![1].collectionKey);
      expect(entries![0].collectionKey, isNot(entries![2].collectionKey));
      expect(entries![0].collectionKey, mokuroMoeBookKey('Series'));
      expect(entries![0].collectionTitle, 'Series');
      expect(entries![2].collectionTitle, 'Series Special');
      expect(entries![0].kind, DownloadTaskKind.manga);
      expect(entries![0].status, DownloadTaskStatus.queued);
      expect(entries![0].actions.cancel, isNotNull);
      expect(entries![0].actions.retry, isNull);
      expect(entries![0].actions.clear, isNull);

      // done 后再入队同卷：job_id 由身份派生 → 同一行复位 queued，不新建行。
      final String firstId = entries![0].id;
      final String jobId = firstId.substring('manga:'.length);
      await db.updateMangaDownloadJobStatus(
        jobId,
        status: MangaDownloadJobStatus.done,
        updatedAt: 1,
        completedAt: 1,
      );
      // 表变更 → 信号流 → 重取 → setState：隔着一次异步读，多 pump 一帧。
      await tester.pump();
      await tester.pump();
      expect(entries![0].status, DownloadTaskStatus.completed);
      expect(entries![0].actions.clear, isNotNull);
      final ({MangaDownloadJobRow row, bool added}) again = await service
          .enqueueMokuroVolume(seriesName: 'Series', volumeName: '01');
      expect(again.added, isTrue);
      expect(again.row.jobId, jobId);
      await tester.pump();
      await tester.pump();
      expect(entries, hasLength(3));
      expect(
        entries!.map((DownloadTaskEntry entry) => entry.id).toSet(),
        hasLength(3),
      );
      expect(entries![0].id, firstId);
      expect(entries![0].status, DownloadTaskStatus.queued);

      final BuildContext context = tester.element(find.byType(Scaffold));
      expect(entries!.first.builder(context), isA<DownloadTaskCard>());
    },
  );

  testWidgets(
    'manga card shows cancel on the collapsed card and cancelling flips it to retry (#2720)',
    (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final MangaDownloadService service = _service(db);
      addTearDown(() async {
        service.dispose();
        await db.close();
      });
      await _pump(
        tester,
        MangaDownloadTasksSection(
          sourcesOverride: MangaDownloadTaskSources(downloads: service),
          tasksBuilder: (BuildContext context, List<DownloadTaskEntry> tasks) =>
              Column(
                children: <Widget>[
                  for (final DownloadTaskEntry task in tasks)
                    task.builder(context),
                ],
              ),
        ),
      );
      final String jobId = (await service.enqueueMokuroVolume(
        seriesName: 'Series',
        volumeName: '01',
      )).row.jobId;
      await tester.pump();
      await tester.pump();

      // 卡片默认折叠：取消必须在折叠态的行尾主操作位，不能藏在展开详情里。
      final Finder cancel = find.byKey(
        ValueKey<String>('manga-download-quick-cancel-$jobId'),
      );
      expect(cancel, findsOneWidget);
      await tester.tap(cancel);
      await tester.runAsync(() async {
        final DateTime deadline = DateTime.now().add(
          const Duration(seconds: 5),
        );
        while ((await db.getMangaDownloadJob(jobId))!.status !=
            MangaDownloadJobStatus.cancelled) {
          if (DateTime.now().isAfter(deadline)) fail('cancel 没落库');
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await tester.pump();
      await tester.pump();

      expect(cancel, findsNothing);
      expect(
        find.byKey(ValueKey<String>('manga-download-quick-retry-$jobId')),
        findsOneWidget,
      );
    },
  );

  test('漫画任务条目（拍板台 7LwxAtJ6r0）：排队可暂停，暂停后可恢复、主操作换成恢复、按书精确定位', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final MangaDownloadService service = _service(db);
    addTearDown(() async {
      service.dispose();
      await db.close();
    });
    final MangaDownloadJobRow queued = (await service.enqueueMokuroVolume(
      seriesName: 'Series',
      volumeName: '01',
    )).row;
    DownloadTaskEntry entry = mangaDownloadTaskEntry(queued, service);
    expect(entry.status, DownloadTaskStatus.queued);
    expect(entry.actions.pause, isNotNull);
    expect(entry.actions.resume, isNull);
    expect(entry.actions.cancel, isNotNull);

    await entry.actions.pause!();
    final MangaDownloadJobRow paused = (await db.getMangaDownloadJob(
      queued.jobId,
    ))!;
    expect(paused.status, MangaDownloadJobStatus.paused);
    entry = mangaDownloadTaskEntry(paused, service);
    expect(entry.status, DownloadTaskStatus.paused);
    expect(entry.actions.pause, isNull);
    expect(entry.actions.resume, isNotNull);
    expect(entry.actions.cancel, isNotNull, reason: '暂停的任务仍可取消');
    expect(entry.actions.clear, isNull, reason: '暂停不算结束，不能清除');

    final DownloadTaskWorkFocus focus = mangaDownloadTaskFocus(
      bookKey: queued.bookKey,
      title: 'Series',
    );
    expect(focus.matches(entry), isTrue);
    expect(
      mangaDownloadTaskFocus(
        bookKey: mokuroMoeBookKey('Other'),
        title: 'Series',
      ).matches(entry),
      isFalse,
      reason: '按 bookKey 精确匹配，同名标题不误吸',
    );

    await entry.actions.resume!();
    expect(
      (await db.getMangaDownloadJob(queued.jobId))!.status,
      MangaDownloadJobStatus.queued,
    );
  });
}
