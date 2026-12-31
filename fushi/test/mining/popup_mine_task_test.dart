import 'dart:async';

import 'package:fushi/src/mining/popup_mine_task.dart';
import 'package:fushi/src/utils/misc/serial_task_queue.dart';
import 'package:test/test.dart';

void main() {
  test('同一热槽重载 WebView，旧文档不再操作查词栈', () async {
    bool sameDocument = true;
    bool owned = false;
    await PopupMineTask.withBridge(
      isCurrent: () => sameDocument,
      write: () async {},
      onOwned: () => owned = true,
      dispatch: () =>
          PopupMineTask(
            isCurrent: () => true,
            onAccepted: () => fail('不应关闭重载后的文档'),
          ).run(() async {
            final current = PopupMineTask.captureOrigin();
            expect(current(), isTrue);
            sameDocument = false;
            expect(current(), isFalse);
            PopupMineTask.accept();
          }),
    );
    expect(owned, isTrue);
  });

  test('两次接收均早于首张落地，旧任务失败不污染新会话的媒体和清理', () async {
    final queue = SerialTaskQueue();
    final gate = Completer<void>();
    final events = <String>[];
    var lookup = 1;
    Future<int> submit(int id) => PopupMineTask.withBridge(
      write: () async => events.add('media$id'),
      onOwned: () => events.add('owned$id'),
      dispatch: () =>
          PopupMineTask(
            isCurrent: () => lookup == id,
            onAccepted: () => events.add('close$id'),
          ).run(() {
            final current = PopupMineTask.captureOrigin();
            PopupMineTask.accept();
            return queue.enqueue(() async {
              try {
                await gate.future;
                await PopupMineTask.mediaReady();
                await PopupMineTask.mediaReady();
                PopupMineTask.accept();
                expect(current(), id == 2);
                if (id == 1) throw StateError('offline');
                return id;
              } finally {
                events.add('clean$id');
              }
            });
          }),
    );
    final failed = expectLater(submit(1), throwsStateError);
    lookup = 2;
    final second = submit(2);
    expect(events, ['owned1', 'close1', 'owned2', 'close2']);
    gate.complete();
    await failed;
    expect(await second, 2);
    expect(events.skip(4), ['media1', 'clean1', 'media2', 'clean2']);
  });

  test('用户选择未完成、取消或切换查词都不操作新弹窗', () async {
    for (final choice in ['cancel', 'hold', 'stale', 'overwrite']) {
      final decision = Completer<void>();
      final landing = Completer<void>();
      final dispatched = Completer<void>();
      bool current = true;
      int accepted = 0;
      final result =
          PopupMineTask(
            isCurrent: () => current,
            onAccepted: () => accepted++,
          ).run(() async {
            await decision.future;
            if (choice == 'cancel') return false;
            if (choice == 'hold') PopupMineTask.suppressAcceptance();
            PopupMineTask.accept();
            dispatched.complete();
            await landing.future;
            return true;
          });
      expect(accepted, 0);
      current = choice != 'stale';
      decision.complete();
      if (choice != 'cancel') {
        await dispatched.future;
        expect(accepted, choice == 'overwrite' ? 1 : 0);
        landing.complete();
      }
      expect(await result, choice != 'cancel');
      expect(accepted, choice == 'overwrite' ? 1 : 0);
    }
  });

  test('字典媒体失败允许重试，成功后复用同一结果', () async {
    int writes = 0;
    await PopupMineTask.withBridge(
      write: () async {
        if (++writes == 1) throw StateError('disk full');
      },
      onOwned: () => fail('不应关闭'),
      dispatch: () async {
        await expectLater(PopupMineTask.mediaReady(), throwsStateError);
        await Future.wait([
          PopupMineTask.mediaReady(),
          PopupMineTask.mediaReady(),
        ]);
      },
    );
    expect(writes, 2);
  });
}
