// BUG-1288：恢复起播位置改走 libmpv `start` 加载参数后的纯函数 + 源码契约守卫。
//
// 真正的行为验证在真机集成测试 `integration_test/video_resume_seek_lands_test.dart`
// （headless 跑不了真实 libmpv loadfile）。本文件守住两件可在 host 验的事：
//   ① `start` 值的格式化（喂给 mpv 的字符串）；
//   ② `load()` 里的**顺序契约**——`start` 必须在 `player.open(` 之前下发、且必须复位。
//      顺序一旦被后来的重构挪动，修复就静默失效（回到「open 后 seek 被 loadfile 覆盖」），
//      而任何 host 侧行为测试都抓不到，故用源码扫描守卫钉死。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/remote_video_resume.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

class _StubRemoteClient implements RemoteVideoClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 被守卫的源文件（相对 `fushi/` 包根，`flutter test` 的 cwd）。
const String _kControllerPath =
    'lib/src/media/video/video_player_controller.dart';
const String _kVideoPagePath =
    'lib/src/pages/implementations/video_fushi_page.dart';
const String _kEpisodePartPath =
    'lib/src/pages/implementations/video_fushi/episode.part.dart';

void main() {
  group('BUG-1288 formatMpvStartSeconds', () {
    test('毫秒转 mpv 秒值字符串', () {
      expect(formatMpvStartSeconds(45000), '45.000');
      expect(formatMpvStartSeconds(0), '0.000');
      expect(formatMpvStartSeconds(1), '0.001');
      expect(formatMpvStartSeconds(3661500), '3661.500');
    });

    test('负值 clamp 到 0（不给 mpv 喂负 start）', () {
      expect(formatMpvStartSeconds(-1), '0.000');
      expect(formatMpvStartSeconds(-45000), '0.000');
    });
  });

  group('BUG-1288 load() 顺序契约（源码守卫）', () {
    late String source;

    setUpAll(() {
      final File f = File(_kControllerPath);
      expect(
        f.existsSync(),
        isTrue,
        reason: '守卫目标不存在：$_kControllerPath（测试 cwd 应为 fushi/ 包根）',
      );
      source = f.readAsStringSync();
    });

    test('start 下发排在 player.open( 之前', () {
      final int armIdx = source.indexOf('applyMpvStartPosition(');
      final int openIdx = source.indexOf('player.open(');
      expect(
        armIdx,
        greaterThanOrEqualTo(0),
        reason:
            'load() 必须经 applyMpvStartPosition 把恢复位置作为加载参数下发；'
            '缺失即回退到「open 后 seek」，Android 上必被 loadfile 覆盖。',
      );
      expect(openIdx, greaterThanOrEqualTo(0), reason: '找不到 player.open( 调用');
      expect(
        armIdx,
        lessThan(openIdx),
        reason:
            'applyMpvStartPosition 必须在 player.open( **之前**调用。'
            'mpv 的 `start` 只对随后的 loadfile 生效，写在 open 之后等于没写。',
      );
    });

    test('start 用完必须复位（否则下一集继承上一集的起播秒数）', () {
      expect(
        source.contains('clearMpvStartPosition('),
        isTrue,
        reason:
            '`start` 是全局选项，换集/画质切档复用同一 Player；'
            '不复位会让下一次 loadfile 从上一集断点起播。',
      );
    });

    test('near-end 复核翻转时把 mpv 拉回 0', () {
      // open 前按断点设了 start（startArmed），若真实 duration 显示已快看完
      // （resolvedStartMs == 0），mpv 已停在断点，不显式 seek 回 0 就会「从结尾几秒开始」。
      // 对齐 seek 的条件必须含 startArmed，目标是 resolvedStartMs（此时为 0）。
      final int at = source.indexOf('if (resolvedStartMs > 0 || startArmed) {');
      expect(
        at,
        greaterThanOrEqualTo(0),
        reason:
            'near-end 复核翻转时必须把已按 start 定位的 mpv 拉回开头，'
            '否则 near-end 语义在 start 路径下失效。',
      );
      expect(
        source
            .substring(at, at + 1400)
            .contains('player.seek(Duration(milliseconds: resolvedStartMs))'),
        isTrue,
      );
    });

    test('BUG-6246：慢流打开超时（duration == 0）时不提前清 start 或丢守护，'
        '改为等首个非零 duration 再收尾，且新 load 从头起播前先清残留 start', () {
      expect(source.contains('_deferredRestoreSub'), isTrue);
      expect(source.contains('_mpvStartOptionArmed'), isTrue);
      final int waitIdx = source.indexOf('await _waitUntilSeekable(player);');
      expect(waitIdx, isNonNegative);
      final String afterWait = source.substring(waitIdx, waitIdx + 1200);
      expect(afterWait.contains('if (readyDurationMs > 0)'), isTrue);
      expect(
        afterWait.contains('_deferredRestoreSub = player.stream.duration'),
        isTrue,
      );
    });

    test('BUG-6246：退出 / 换集 / 暂停上报统一读 persistablePositionMs，'
        '不在未打开或恢复未落地时报 0', () {
      expect(source.contains('int? get persistablePositionMs'), isTrue);
      final String page = File(_kVideoPagePath).readAsStringSync();
      final String episode = File(_kEpisodePartPath).readAsStringSync();
      for (final String fn in <String>[
        'void _syncRemotePlaybackPausedState()',
        'VideoEpisodeExit _remoteEpisodeExit(',
        'void _exitVideoPage()',
        'Future<bool> _closeForExternalNavigation()',
      ]) {
        final int at = page.indexOf(fn);
        expect(at, isNonNegative, reason: fn);
        final String slice = page.substring(at, at + 1400);
        expect(
          slice.contains('persistablePositionMs'),
          isTrue,
          reason: '$fn 必须用 persistablePositionMs 门控未打开/恢复中的 0 位置',
        );
      }
      expect(
        episode.contains(
          'final int? curPos = _controller?.persistablePositionMs;',
        ),
        isTrue,
      );
    });
  });

  group('BUG-6246 媒体服务器断点 LWW 与重看保护', () {
    test('mediaServerResumePositionUpdatedAtMs：未看完且 0 位置时间戳归 0', () {
      expect(
        mediaServerResumePositionUpdatedAtMs(
          positionMs: 0,
          played: false,
          lastPlayedAtMs: 1700000000000,
        ),
        0,
      );
      expect(
        mediaServerResumePositionUpdatedAtMs(
          positionMs: 42000,
          played: false,
          lastPlayedAtMs: 1700000000000,
        ),
        1700000000000,
      );
      expect(
        mediaServerResumePositionUpdatedAtMs(
          positionMs: 0,
          played: true,
          lastPlayedAtMs: 1700000000000,
        ),
        1700000000000,
      );
    });

    test('已看剧集在本机重看时，不被服务器 Played=true + position=0 的更新戳覆盖', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final VideoProgressStore store = VideoProgressStore.of(db);
      final int now = DateTime.now().millisecondsSinceEpoch;

      // 本机已看过 ep1，现在重看到 120s（低于 Emby 5% 门槛）。
      await store.setWatched(<String>['ep1'], watched: true, at: now - 100000);
      await store.putPosition(
        const VideoProgressKey('ep1'),
        positionMs: 120000,
        at: now - 5000,
      );

      final int resumed = await resolveRemoteVideoResumeMs(
        db: db,
        client: _StubRemoteClient(),
        uid: 'ep1',
        episodeIndex: HostEpisodeIndex.single,
        listed: (positionMs: 0, updatedAtMs: now - 1000),
        listedCompleted: true,
      );
      expect(resumed, 120000);

      final RemoteVideoInfo card =
          (await withLocalRemoteVideoPositions(db, <RemoteVideoInfo>[
            RemoteVideoInfo(
              id: 'ep1',
              title: 'Ep 1',
              completedAt: now - 1000,
              positionMs: 0,
              positionUpdatedAtMs: now - 1000,
            ),
          ])).single;
      expect(card.positionMs, 120000);

      // 对比：尚未看过的集 ep2 在另一端看完了（local.completedAt == null），照常归零。
      await store.putPosition(
        const VideoProgressKey('ep2'),
        positionMs: 600000,
        at: now - 5000,
      );
      final int completedElsewhere = await resolveRemoteVideoResumeMs(
        db: db,
        client: _StubRemoteClient(),
        uid: 'ep2',
        episodeIndex: HostEpisodeIndex.single,
        listed: (positionMs: 0, updatedAtMs: now - 1000),
        listedCompleted: true,
      );
      expect(completedElsewhere, 0);
    });
  });
}
