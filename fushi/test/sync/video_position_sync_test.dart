import 'package:fushi_core/fushi_core.dart' show kSyncFutureStampToleranceMs;
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:test/test.dart';

/// TODO-653 视频/有声书播放进度跨设备同步——冲突解决纯函数守卫。
///
/// [resolvePositionLww] 是 host PUT 端点与 client 恢复共用的「取较新时间戳」
/// last-write-wins 仲裁（取较新者，时间戳相等时取较大位置，"看/听得更远者胜"；两侧的戳
/// 都按可信值比较，毒戳按 0）。
void main() {
  group('resolvePositionLww', () {
    test('较新远端时间戳胜出（跨设备：B 设备恢复到 A 的进度）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 120000,
        localUpdatedAtMs: 1000,
        remotePositionMs: 600000,
        remoteUpdatedAtMs: 2000,
        nowMs: _now,
      );
      expect(r.positionMs, 600000);
      expect(r.updatedAtMs, 2000);
    });

    test('较新本地时间戳胜出（旧 host 不回退本端新进度）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 900000,
        localUpdatedAtMs: 3000,
        remotePositionMs: 600000,
        remoteUpdatedAtMs: 2000,
        nowMs: _now,
      );
      expect(r.positionMs, 900000);
      expect(r.updatedAtMs, 3000);
    });

    test('时间戳相等时取较大位置（看得更远者胜）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 300000,
        localUpdatedAtMs: 5000,
        remotePositionMs: 700000,
        remoteUpdatedAtMs: 5000,
        nowMs: _now,
      );
      expect(r.positionMs, 700000);
      expect(r.updatedAtMs, 5000);
    });

    test('两侧都无记录（0/0）返回较大位置（默认 0）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 0,
        localUpdatedAtMs: 0,
        remotePositionMs: 0,
        remoteUpdatedAtMs: 0,
        nowMs: _now,
      );
      expect(r.positionMs, 0);
      expect(r.updatedAtMs, 0);
    });

    test('本地有进度、远端无记录：本地胜出（首次跨设备前不被 0 抹掉）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 450000,
        localUpdatedAtMs: 1700000000000,
        remotePositionMs: 0,
        remoteUpdatedAtMs: 0,
        nowMs: _now,
      );
      expect(r.positionMs, 450000);
      expect(r.updatedAtMs, 1700000000000);
    });

    test('远端有进度、本地无记录：远端胜出（新装设备拉到 host 进度）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 0,
        localUpdatedAtMs: 0,
        remotePositionMs: 360000,
        remoteUpdatedAtMs: 1700000000000,
        nowMs: _now,
      );
      expect(r.positionMs, 360000);
      expect(r.updatedAtMs, 1700000000000);
    });
  });

  group('毒戳（BUG-3367）：两侧都按可信戳比较', () {
    test('host 带毒戳的位置压不过本机真实的较新位置', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 120000,
        localUpdatedAtMs: _now - 1000,
        remotePositionMs: 900000,
        remoteUpdatedAtMs: _poison,
        nowMs: _now,
      );
      expect(r.positionMs, 120000);
      expect(r.updatedAtMs, _now - 1000);
    });

    test('本机已存的毒戳按 0：对端真实的较新位置胜出', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 900000,
        localUpdatedAtMs: _poison,
        remotePositionMs: 120000,
        remoteUpdatedAtMs: _now - 1000,
        nowMs: _now,
      );
      expect(r.positionMs, 120000);
      expect(r.updatedAtMs, _now - 1000);
    });

    test('毒戳一侧只在平局取较远时胜出，且戳落成 0（不把毒戳带进胜者）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 0,
        localUpdatedAtMs: 0,
        remotePositionMs: 900000,
        remoteUpdatedAtMs: _poison,
        nowMs: _now,
      );
      expect(r.positionMs, 900000);
      expect(r.updatedAtMs, 0);
    });

    test('未来余量内的戳照常可信（时钟略快的对端仍按较新胜出）', () {
      final ({int positionMs, int updatedAtMs}) r = resolvePositionLww(
        localPositionMs: 120000,
        localUpdatedAtMs: _now,
        remotePositionMs: 900000,
        remoteUpdatedAtMs: _now + kSyncFutureStampToleranceMs,
        nowMs: _now,
      );
      expect(r.positionMs, 900000);
      expect(r.updatedAtMs, _now + kSyncFutureStampToleranceMs);
    });
  });
}

const int _now = 1700000000000;

/// 超出未来余量的毒戳（时钟走快的设备写下的）。
const int _poison = _now + kSyncFutureStampToleranceMs + 1;
