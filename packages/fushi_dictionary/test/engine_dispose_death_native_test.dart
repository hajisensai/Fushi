import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 引擎 isolate 在释放途中死掉：句柄随 isolate 一起没了，释放已经达成——
/// [FushiDicts.disposeInstance] 正常结束，不把判死（[FushiBackgroundLookupException]）
/// 抛给调用方；之后的命令照常重新拉起引擎。
///
/// fushidicts_ffi 动态库是硬依赖（与其余 *_native_test 同一套加载规则），缺库直接失败、不 skip。
void main() {
  tearDownAll(FushiDicts.shutdown);

  test('dispose 发出后引擎 isolate 才死：dispose 正常结束，之后照常重启', () async {
    unawaited(FushiDicts.schedule(const EngineLoadSpec()));
    await FushiDicts.loadPendingAsync();
    // 杀掉后宿主要到下一个事件才收到 onExit；dispose 在那之前已把销毁命令发出去。
    FushiDicts.debugKillEngineIsolate();
    await FushiDicts.disposeInstance();

    unawaited(FushiDicts.schedule(const EngineLoadSpec()));
    await FushiDicts.loadPendingAsync();
    await FushiDicts.disposeInstance();
  });

  test('dispose 之前引擎 isolate 已判死：dispose 正常结束', () async {
    unawaited(FushiDicts.schedule(const EngineLoadSpec()));
    await FushiDicts.loadPendingAsync();
    // 宿主判死时发一个空快照（就是 [EngineSnapshot.empty] 这个对象；引擎发来的快照是跨
    // isolate 的副本，不会与它 identical）。
    final Future<EngineSnapshot> judgedDead = FushiDicts.snapshots.firstWhere(
      (EngineSnapshot s) => identical(s, EngineSnapshot.empty),
    );
    FushiDicts.debugKillEngineIsolate();
    await judgedDead;
    // 客户端已拆掉：dispose 不再为销毁拉起引擎。
    await FushiDicts.disposeInstance();
  });
}
