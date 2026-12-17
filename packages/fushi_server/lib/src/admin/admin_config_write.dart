import 'dart:async';

import 'package:fushi_core/entity_write_gate.dart';

/// 一个服务进程只持有一份 config.yaml。库、通用设置和复习配置各改其中一部分，
/// 必须从读取到写盘、替换内存共用同一写队列。Anki 落地开关也从这里进。
final EntityWriteGate<String> _writes = EntityWriteGate<String>();

/// 只有在助手的 capture + 写入、或条件还原期间，进程内被调的配置处理器
/// 才已持有锁。作用域退出立即失效，处理器派生的后台任务不继承许可。
final class _ConfigLease {
  bool active = true;
}

Future<T> adminConfigTransaction<T>(Future<T> Function() operation) =>
    _writes.run('config', () async {
      final _ConfigLease lease = _ConfigLease();
      try {
        return await runZoned(
          operation,
          zoneValues: <Object, Object>{_writes: lease},
        );
      } finally {
        lease.active = false;
      }
    });

/// 所有配置写入口（含 WebUI 和 ctl）在开始读现值前调用。
Future<T> adminConfigMutation<T>(Future<T> Function() write) {
  final Object? lease = Zone.current[_writes];
  if (lease is _ConfigLease && lease.active) {
    return runZoned(write, zoneValues: <Object, Object?>{_writes: null});
  }
  return _writes.run('config', write);
}
