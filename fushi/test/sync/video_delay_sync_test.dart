import 'package:fushi_core/fushi_core.dart' show kSyncFutureStampToleranceMs;
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:test/test.dart';

/// BUG-1620：互联远端视频字幕调轴跨设备同步的纯逻辑守卫。
///
/// - [resolveDelayLww]：「严格较新时间戳者胜、平局保守取 a 侧」。与
///   [resolvePositionLww] 分开的原因（位置的平局规则「取较大位置」对可负调轴
///   无意义）见函数 doc。
/// - 值与戳 F5b 起存 `video_playback_settings`（同一行、同一条语句），不再是
///   `video_remote_delay_*` 偏好键对；表侧读写钉在 fushi_engine 的
///   `video_playback_settings_store_test.dart`。
/// 跨设备时间戳纪律的「现在」：远大于用例里的小戳，用例戳都不是毒戳。
const int _nowMs = 1700000000000;

void main() {
  group('resolveDelayLww', () {
    test('严格较新时间戳者胜（双向），负值保真', () {
      expect(
        resolveDelayLww(
          aDelayMs: -1500,
          aUpdatedAtMs: 100,
          bDelayMs: 2000,
          bUpdatedAtMs: 200,
          nowMs: _nowMs,
        ),
        (delayMs: 2000, updatedAtMs: 200),
      );
      expect(
        resolveDelayLww(
          aDelayMs: -1500,
          aUpdatedAtMs: 300,
          bDelayMs: 2000,
          bUpdatedAtMs: 200,
          nowMs: _nowMs,
        ),
        (delayMs: -1500, updatedAtMs: 300),
      );
    });

    test('平局（含两侧都无戳的旧数据）保守取 a 侧——不适用位置的「较大者胜」', () {
      // 两侧都无戳：a = host 下发值（client 起播决议时），保留 BUG-996 跟随行为。
      expect(
        resolveDelayLww(
          aDelayMs: -700,
          aUpdatedAtMs: 0,
          bDelayMs: 0,
          bUpdatedAtMs: 0,
          nowMs: _nowMs,
        ),
        (delayMs: -700, updatedAtMs: 0),
      );
      // 相同非零戳：a = host 已存值（收 PUT 时），仅严格较新才覆盖。
      expect(
        resolveDelayLww(
          aDelayMs: 111,
          aUpdatedAtMs: 500,
          bDelayMs: 999,
          bUpdatedAtMs: 500,
          nowMs: _nowMs,
        ),
        (delayMs: 111, updatedAtMs: 500),
      );
    });
  });

  test('毒戳（BUG-3367）：两侧都按可信戳比，host 的毒戳压不过本机真实的较新调轴', () {
    const int poison = _nowMs + kSyncFutureStampToleranceMs + 1;
    expect(
      resolveDelayLww(
        aDelayMs: 900,
        aUpdatedAtMs: poison,
        bDelayMs: -300,
        bUpdatedAtMs: _nowMs - 1000,
        nowMs: _nowMs,
      ),
      (delayMs: -300, updatedAtMs: _nowMs - 1000),
    );
    // 毒戳一侧只在平局保守取 a 时留下，戳落成 0（不把毒戳带进胜者）。
    expect(
      resolveDelayLww(
        aDelayMs: 900,
        aUpdatedAtMs: poison,
        bDelayMs: -300,
        bUpdatedAtMs: 0,
        nowMs: _nowMs,
      ),
      (delayMs: 900, updatedAtMs: 0),
    );
  });

  test('clamp 界冻结（页面滑条 / host PUT 共用）', () {
    expect(kVideoSubtitleDelayLimitMs, 600000);
  });

  group('VideoPlaybackSyncState（播放偏好同步泛化批）', () {
    test('merge 逐字段严格较新者胜；平局保守持有侧；带戳 null=显式清除', () {
      const VideoPlaybackSyncState held = VideoPlaybackSyncState(
        delayMs: -1500,
        delayAt: 200,
        audioTrackId: '2',
        audioTrackAt: 300,
        secondaryDelayMs: 100,
        secondaryDelayAt: 400,
      );
      const VideoPlaybackSyncState incoming = VideoPlaybackSyncState(
        delayMs: 999,
        delayAt: 100, // 旧戳 → 不覆盖
        audioTrackId: '5',
        audioTrackAt: 301, // 严格新 → 覆盖
        secondarySubtitleSource: 'embedded:4',
        secondarySubtitleAt: 50, // held 无戳(0) → 覆盖
        secondaryDelayAt: 401, // 带戳 null → 显式清除覆盖
      );
      final VideoPlaybackSyncState merged = VideoPlaybackSyncState.merge(
        held,
        incoming,
        nowMs: _nowMs,
      );
      expect(merged.delayMs, -1500, reason: '旧戳不覆盖');
      expect(merged.audioTrackId, '5', reason: '严格较新覆盖');
      expect(merged.secondarySubtitleSource, 'embedded:4');
      expect(merged.secondaryDelayMs, isNull, reason: '带戳清除必须落地');
      expect(merged.secondaryDelayAt, 401);
      // 平局（同戳）保守持有侧。
      final VideoPlaybackSyncState tie = VideoPlaybackSyncState.merge(
        held,
        const VideoPlaybackSyncState(audioTrackId: '9', audioTrackAt: 300),
        nowMs: _nowMs,
      );
      expect(tie.audioTrackId, '2', reason: '平局不覆盖（严格较新者才胜）');
    });

    test('json 往返：带戳字段保真；带戳 null 与「未设」可区分；空状态零键', () {
      const VideoPlaybackSyncState s = VideoPlaybackSyncState(
        delayMs: -1500,
        delayAt: 10,
        secondaryDelayAt: 20, // 值 null + at>0 = 显式清除
      );
      final Map<String, Object?> json = s.toJson();
      expect(json['delayMs'], -1500);
      expect(json.containsKey('secondaryDelayMs'), isFalse);
      expect(json['secondaryDelayAt'], 20);
      final VideoPlaybackSyncState back = VideoPlaybackSyncState.fromJson(json);
      expect(back, s, reason: '往返必须逐字段保真（含显式清除）');
      expect(const VideoPlaybackSyncState().toJson(), isEmpty);
      expect(const VideoPlaybackSyncState().isEmpty, isTrue);
    });
  });

  group('RemoteVideoInfo delayUpdatedAtMs（wire 契约）', () {
    test('json 往返保真；旧 host 缺键回退 0（向后兼容）', () {
      const RemoteVideoInfo info = RemoteVideoInfo(
        id: 'video/x',
        title: 'X',
        delayMs: -1500,
        delayUpdatedAtMs: 1700000000000,
      );
      final RemoteVideoInfo back = RemoteVideoInfo.fromJson(info.toJson());
      expect(back.delayMs, -1500);
      expect(back.delayUpdatedAtMs, 1700000000000);
      // 旧 host 的 json 没有 delayUpdatedAtMs 键。
      final RemoteVideoInfo legacy = RemoteVideoInfo.fromJson(<String, Object?>{
        'id': 'video/x',
        'title': 'X',
        'delayMs': -1500,
      });
      expect(legacy.delayMs, -1500);
      expect(
        legacy.delayUpdatedAtMs,
        0,
        reason: '缺键 = host 无新主张，client 带戳本地值应在 LWW 胜出',
      );
    });

    test('copyWith 透传新字段', () {
      const RemoteVideoInfo info = RemoteVideoInfo(id: 'a', title: 'A');
      final RemoteVideoInfo updated = info.copyWith(
        delayMs: 250,
        delayUpdatedAtMs: 42,
      );
      expect(updated.delayMs, 250);
      expect(updated.delayUpdatedAtMs, 42);
      expect(info.copyWith().delayUpdatedAtMs, 0);
    });

    test('audioTrackId / completedAt json 往返 + copyWith 不丢（互联完整支持批次）', () {
      const RemoteVideoInfo info = RemoteVideoInfo(
        id: 'video/x',
        title: 'X',
        audioTrackId: '3',
        completedAt: 1700000000000,
      );
      final RemoteVideoInfo back = RemoteVideoInfo.fromJson(info.toJson());
      expect(back.audioTrackId, '3');
      expect(back.completedAt, 1700000000000);
      // copyWith 必须透传（漏字段 = 复制即静默丢数据）。
      expect(info.copyWith().audioTrackId, '3');
      expect(info.copyWith().completedAt, 1700000000000);
      // 旧 host 缺键 → null（向后兼容）。
      final RemoteVideoInfo legacy = RemoteVideoInfo.fromJson(<String, Object?>{
        'id': 'video/x',
        'title': 'X',
      });
      expect(legacy.audioTrackId, isNull);
      expect(legacy.completedAt, isNull);
    });
  });
}
