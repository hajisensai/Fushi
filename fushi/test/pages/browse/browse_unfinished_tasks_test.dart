import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/browse/browse_unfinished_tasks.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/memory_prefs.dart';
import '../../helpers/test_platform_services.dart';

DownloadTaskEntry _task(DownloadTaskStatus status) => DownloadTaskEntry(
  id: status.name,
  title: status.name,
  kind: DownloadTaskKind.video,
  status: status,
  builder: (_) => const SizedBox.shrink(),
);

/// 「下载」页签角标：未完成任务数，任一来源变了就重读。
void main() {
  test('需要处理 / 进行中 / 排队 / 已暂停算未完成，做完与取消的不算', () {
    expect(
      countUnfinishedDownloadTasks(DownloadTaskStatus.values.map(_task)),
      4,
    );
  });

  test('来源变更后重读；读取期间的多次变更合并成一次补读', () async {
    List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
      _task(DownloadTaskStatus.active),
    ];
    int loads = 0;
    Completer<void>? gate;
    final ChangeNotifier queue = ChangeNotifier();
    final StreamController<Object?> table = StreamController<Object?>();
    final BrowseUnfinishedTaskCount count = BrowseUnfinishedTaskCount(
      load: () async {
        loads++;
        await gate?.future;
        return tasks;
      },
      listenables: <Listenable>[queue],
      streams: <Stream<Object?>>[table.stream],
    );
    await pumpEventQueue();
    expect(count.value, 1);
    expect(loads, 1);

    gate = Completer<void>();
    tasks = <DownloadTaskEntry>[
      _task(DownloadTaskStatus.active),
      _task(DownloadTaskStatus.queued),
    ];
    table.add(null);
    await pumpEventQueue();
    expect(loads, 2);
    queue
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      ..notifyListeners()
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      ..notifyListeners();
    gate.complete();
    gate = null;
    await pumpEventQueue();
    expect(loads, 3);
    expect(count.value, 2);

    count.dispose();
    table.add(null);
    await pumpEventQueue();
    expect(loads, 3, reason: '卸下后不再读');
    await table.close();
    queue.dispose();
  });

  testWidgets('生产接线：任务表多一条未完成任务，角标跟着加', (WidgetTester tester) async {
    final MemoryHost host = await openMemoryHost(tester: tester);
    final AppModel app = AppModel(testPlatformServices());
    wireMemoryHost(app, host);
    app.wireLocalAudioForTesting(
      prefsRepo: host.prefs,
      databaseDirectory: host.appDirectory,
    );
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref _) => app)],
        child: Consumer(
          builder: (BuildContext context, WidgetRef r, Widget? _) {
            ref = r;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      final BrowseUnfinishedTaskCount count = BrowseUnfinishedTaskCount.ofApp(
        appModel: app,
        ref: ref,
      );
      final Completer<void> changed = Completer<void>();
      count.addListener(() {
        if (count.value == 1 && !changed.isCompleted) changed.complete();
      });
      await host.db.upsertVideoDownloadJob(
        VideoDownloadJobsCompanion.insert(
          jobId: 'job',
          resourceProvider: 'nyaa',
          selectedResourceId: 'resource',
          magnetUri: const Value<String?>('magnet:?xt=urn:btih:job'),
          mediaKind: 'tv',
          title: 'Show',
          backendKind: 'embedded',
          fingerprint: 'embedded/default',
          createdAt: 10,
          updatedAt: 10,
        ),
      );
      await changed.future.timeout(const Duration(seconds: 10));
      expect(count.value, 1);
      count.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
