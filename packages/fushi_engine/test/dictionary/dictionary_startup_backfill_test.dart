import 'dart:async';

import 'package:fushi_engine/dictionary/dictionary_startup_backfill.dart';
import 'package:test/test.dart';

/// BUG：启动期补建途中用户导入一本词典，剩下的几十本整轮被推迟到「下次启动」，翻阅里一直
/// 显示「正在建立索引」。被推迟的要等那次导入结束接着做。
void main() {
  test('途中被导入 / 删除推迟的，等映射可用后接着做完，失败的累计', () async {
    final List<List<String>> passes = <List<String>>[];
    Completer<void> usable = Completer<void>()..complete();
    final Future<List<String>> done = runDeferredMaintenance(
      <String>['a', 'b', 'c', 'd'],
      (List<String> dirs) async {
        passes.add(dirs);
        if (passes.length == 1) {
          usable = Completer<void>(); // 做完 a、b 时有一次导入开始了
          return (failed: <String>['b'], deferred: <String>['c', 'd']);
        }
        return (failed: <String>['d'], deferred: <String>[]);
      },
      whenUsable: () => usable.future,
    );
    await pumpEventQueue();
    expect(passes, <List<String>>[
      <String>['a', 'b', 'c', 'd'],
    ], reason: '导入没结束前不空转');
    usable.complete();
    expect(await done, <String>['b', 'd']);
    expect(passes.last, <String>['c', 'd']);
  });

  test('没有要做的就不等', () async {
    expect(
      await runDeferredMaintenance(
        <String>[],
        (_) => fail('不该跑'),
        whenUsable: () => Completer<void>().future,
      ),
      isEmpty,
    );
  });
}
