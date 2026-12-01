/// 互联 host 作为进度类寄存器远端（[PreconditionedRegisterRemote]）的共用绑定：书进度与
/// 播放位置的远端适配只写各自的读 / 写端点，绑定作用域、领养旧基线、核对 host 都在这里。
library;

import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_baseline_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';

/// 互联 live 端点上的寄存器远端。一个实例一生只绑一台 host（BUG-4434）：[bind] 取会话
/// 此刻的作用域、领养升级前的无后缀旧行与同一 host 先前作用域的行，给出挂上 host 标签的
/// 存储维度；之后读写都钉住 [pin]，会话中途换了 host 时抛
/// [InterconnectHostChangedException]，不拿这台 host 的基线去判另一台 host 的值。
abstract base class InterconnectRegisterRemote<K, V, B>
    implements PreconditionedRegisterRemote<K, V, B> {
  InterconnectRegisterRemote({
    required FushiDatabase db,
    required this.backend,
    required this.logicalDimension,
    required this.logicalPendingDimension,
  }) : _db = db;

  final FushiDatabase _db;

  /// 会话所用的互联客户端。
  final InterconnectSyncBackend backend;

  /// 基线的逻辑维度（冻结键，冲突上报 / 裁决簿用；落库用挂了 host 标签的存储维度）。
  final String logicalDimension;

  /// 「待确认」行的逻辑维度（冻结键）。
  final String logicalPendingDimension;

  InterconnectHostPin? _pin;

  /// 绑定的 host（[bind] 之前为 null）。
  InterconnectHostPin? get pin => _pin;

  @override
  Future<RegisterSlot> bind() async {
    final InterconnectHostScope scope = await backend.liveHostScope();
    final String? tag = scope.pin.tag;
    await ensureBaselinesAdopted(
      _db,
      logicalDimensions: <String>[logicalDimension, logicalPendingDimension],
      tag: tag,
      adoption: scope.adoption,
      predecessorTags: scope.predecessorTags,
    );
    _pin = scope.pin;
    return RegisterSlot(
      baseDimension: baselineStorageDimension(logicalDimension, tag),
      pendingDimension: baselineStorageDimension(logicalPendingDimension, tag),
    );
  }

  @override
  void checkBound() => backend.checkHostPin(_pin!);

  @override
  Future<void> verifyBound() => backend.verifyHostPin(_pin!);
}
