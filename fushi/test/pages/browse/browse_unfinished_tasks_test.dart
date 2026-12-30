import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/pages/implementations/browse/browse_unfinished_tasks.dart';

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
}
