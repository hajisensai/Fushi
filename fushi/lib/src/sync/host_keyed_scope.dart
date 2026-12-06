/// 按 host 记账的状态唯一的读-改-写入口（批 3 B5 复审）。
///
/// 写入方（来源共享、词典目录对账、远端书隐藏清单、有声书版本记录……）往往在会话
/// 开头拿到 host 键（`InterconnectSyncBackend.connectedHostIdentity`），隔了网络往返才
/// 落库。这期间配对写口（`SyncRepository._updatePairing`）可能已在自己的库事务里把
/// 这个键并进了别的键（学到 hostId、规范键随老地址增删而变，见 `host_keyed_state.dart`）。
/// 写入方再按旧键整份写回，就会抹掉刚并进去的数据、把旧键写回来成为孤儿。
///
/// 所以按 host 记账的状态一律在 [HostKeyedScope] 里读写：[runInHostKeyedScope] 开一个
/// 库事务（与配对写口互斥），按事务内现读的配对账本把调用方传入的键规范化
/// （[HostIdentityBook.canonicalKeyOf]），对不上任何一台现存 host 就放弃这一次（返回
/// null）。存储层按 host 写的 API 只收 [HostKeyedScope]，构造器私有，没有绕开核对的写法。
///
/// 本文件是叶子（只依赖 fushi_core / fushi_engine）：账本、词典目录、偏好仓库都能
/// import 它。入口由 `SyncRepository.updateHostKeyedState` 提供配对账本的读法；守卫
/// `host_keyed_state_registry_guard_test.dart` 只许那里调用 [runInHostKeyedScope]。
library;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/sync/host_identity.dart';

/// 一次按 host 记账的读-改-写：[db] 上已开着库事务，[key] 是按事务内的配对账本规范化
/// 过的 host 键。只由 [runInHostKeyedScope] 构造。
final class HostKeyedScope {
  const HostKeyedScope._(this.db, this.key);

  /// 测试直接构造（不经配对账本核对）：只测存储层按键读写的语义时用。
  @visibleForTesting
  const HostKeyedScope.forTesting(this.db, this.key);

  final FushiDatabase db;

  /// 规范化后的 host 键（`HostIdentity.key`）。
  final String key;
}

/// 在 [db] 的一个库事务里，把 [hostKey] 按 [readBook] 现读的配对账本规范化后交给
/// [body]；对不上任何一台现存 host（被忘记、来源不可考）→ 不调 [body]，返回 null。
///
/// 只由 `SyncRepository.updateHostKeyedState` 调用（守卫）。
Future<R?> runInHostKeyedScope<R>(
  FushiDatabase db, {
  required String hostKey,
  required Future<HostIdentityBook<HostAddressFacts>> Function() readBook,
  required Future<R> Function(HostKeyedScope scope) body,
}) => db.transaction<R?>(() async {
  final String? key = (await readBook()).canonicalKeyOf(hostKey);
  if (key == null) return null;
  return body(HostKeyedScope._(db, key));
});
