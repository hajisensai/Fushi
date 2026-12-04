/// 播放位置（视频断点 / 有声书位置）的次序语义与「取较新时间戳」LWW 的唯一定义。
///
/// 位置的比较器只有一个：寄存器内核的 [compareRegisterLww] 配本文件的
/// [kPlaybackPositionRegister]（严格较新者胜，同戳看 / 听得更远者胜）。互联三方判定、
/// host 写入判定（`resolveRegisterWrite`）与本文件的 [resolvePositionLww] 都经它比较，
/// 不再各写一份平局规则（此前 [resolvePositionLww] 另比一次戳，且不看戳是否可信）。
///
/// 视频进度的唯一读写口 `VideoProgressStore`（续播点 `resumePoint`、`mergeFrom`）、互联
/// host 的位置端点（`fushi_library_host_service.dart`，经那里 re-export）、client 的卡片
/// 判定都从这里取。守卫 `fushi/test/sync/position_lww_single_definition_guard_test.dart`
/// 钉住「位置 LWW 不另比戳」。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';

/// 视频 / 有声书播放位置的寄存器语义（BUG-3367）：位置是单维毫秒，基线就是位置
/// （`sync_baselines` 一行，负值夹到 0）。无时间戳的旧数据仍带位置：两端都无戳时取较远者。
/// 同戳时看 / 听得更远者胜。
final class PlaybackPositionRegister
    extends RegisterSemantics<({int positionMs, int updatedAtMs}), int> {
  const PlaybackPositionRegister();

  @override
  int stampOf(({int positionMs, int updatedAtMs}) v) => v.updatedAtMs;

  @override
  ({int positionMs, int updatedAtMs}) withStamp(
    ({int positionMs, int updatedAtMs}) v,
    int stamp,
  ) => (positionMs: v.positionMs, updatedAtMs: stamp);

  @override
  bool get stamplessCarriesValue => true;

  @override
  bool samePosition(
    ({int positionMs, int updatedAtMs}) a,
    ({int positionMs, int updatedAtMs}) b,
  ) => a.positionMs == b.positionMs;

  @override
  bool sameValue(
    ({int positionMs, int updatedAtMs}) a,
    ({int positionMs, int updatedAtMs}) b,
  ) => a.positionMs == b.positionMs;

  @override
  int compareContent(
    ({int positionMs, int updatedAtMs}) a,
    ({int positionMs, int updatedAtMs}) b,
  ) => a.positionMs.compareTo(b.positionMs);

  @override
  int baselineOf(({int positionMs, int updatedAtMs}) v) =>
      v.positionMs < 0 ? 0 : v.positionMs;

  @override
  bool atBaseline(int base, ({int positionMs, int updatedAtMs}) v) =>
      v.positionMs == base;

  @override
  int encodeBaseline(int base) => base;

  @override
  int decodeBaseline(int raw) => raw;

  @override
  ({int positionMs, int updatedAtMs}) normalized(
    ({int positionMs, int updatedAtMs}) v,
  ) => v.positionMs < 0 ? (positionMs: 0, updatedAtMs: v.updatedAtMs) : v;
}

/// [PlaybackPositionRegister] 的唯一实例。
const PlaybackPositionRegister kPlaybackPositionRegister =
    PlaybackPositionRegister();

/// 两份带戳播放位置取较新（视频 TODO-653 / 有声书 BUG-471 共用）。纯函数。
///
/// 两侧的戳先按 [trustedStoredSyncStamp] 看（超出未来余量的毒戳按 0，BUG-3367）：任一侧
/// 带着时钟走快的设备写下的毒戳都压不过另一侧真实的较新值，也不会被原样带进胜者。再按
/// [compareRegisterLww]（[kPlaybackPositionRegister]）比：可信戳严格较新者胜；可信戳相等
/// （含都为 0 的旧数据）取较大位置（看 / 听得更远者胜），同位时保留 local 一侧。
///
/// 返回胜者的 (位置, **可信**戳)：毒戳一侧胜出（只可能是平局取较远）时戳落成 0，调用方
/// 拿它展示 / 落地都不会把毒戳续下去。[nowMs] 是判定毒戳的此刻。
({int positionMs, int updatedAtMs}) resolvePositionLww({
  required int localPositionMs,
  required int localUpdatedAtMs,
  required int remotePositionMs,
  required int remoteUpdatedAtMs,
  required int nowMs,
}) {
  final ({int positionMs, int updatedAtMs}) local = (
    positionMs: localPositionMs,
    updatedAtMs: trustedStoredSyncStamp(localUpdatedAtMs, nowMs: nowMs),
  );
  final ({int positionMs, int updatedAtMs}) remote = (
    positionMs: remotePositionMs,
    updatedAtMs: trustedStoredSyncStamp(remoteUpdatedAtMs, nowMs: nowMs),
  );
  return compareRegisterLww(
            kPlaybackPositionRegister,
            remote,
            local,
            nowMs: nowMs,
          ) >
          0
      ? remote
      : local;
}
