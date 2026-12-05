import 'dart:io';

import 'package:test/test.dart';

/// BUG-823 守卫：本地换集前必须先 pause 旧 controller，杜绝过渡期双音轨。
///
/// 本地播放列表换集走 `pushReplacement` 到兄弟集单视频页。Flutter 语义下旧路由要等
/// 新页入场过渡动画结束才被移除并 `dispose`（旧页 dispose 里才 `_controller?.dispose()`
/// 停播）。过渡窗口内旧页 controller 仍在放音，而新页 `_init` 已新建 player 并 autoPlay
/// 起播 → 两条音轨短暂同响（观感：切集时上一个视频还在播）。
///
/// 修复：本地分支在 `pushReplacement` 前 `await _controller?.pause()`，音轨即刻静音，
/// 不再依赖延迟 dispose。远端分支同样先 pause 再取流（BUG-2609：在线源扩展取流可达
/// 数十秒，旧集不能响着等）。撤掉任一分支的 pause 或挪到 push / 取流之后即转红。
void main() {
  final File episodePart = File(
    'lib/src/pages/implementations/video_fushi/episode.part.dart',
  );

  late String switchBody;
  late String remoteSwitchBody;

  setUpAll(() {
    expect(episodePart.existsSync(), isTrue);
    final String src = episodePart.readAsStringSync().replaceAll('\r\n', '\n');
    final int start = src.indexOf('Future<void> _switchEpisode(');
    expect(start, isNonNegative, reason: '找不到 _switchEpisode 方法');
    // 方法体终点锚：下一个 `\n  /// ` 文档注释（_showEpisodeList 前）。
    final int end = src.indexOf('\n  /// ', start);
    expect(end, greaterThan(start), reason: '找不到 _switchEpisode 方法体终点');
    switchBody = src.substring(start, end);
    // 远端单条目多集的原地换流（[_RemoteStreamPlayerDriver.switchEpisodeInPage] 调它）。
    final int remoteStart = src.indexOf(
      'Future<void> _switchRemoteEpisodeInPage(',
    );
    expect(
      remoteStart,
      isNonNegative,
      reason: '找不到 _switchRemoteEpisodeInPage',
    );
    remoteSwitchBody = src.substring(
      remoteStart,
      src.indexOf('\n  }\n', remoteStart),
    );
  });

  test('local episode switch pauses old controller before pushReplacement', () {
    final int pauseIdx = switchBody.indexOf('await _controller?.pause();');
    final int pushIdx = switchBody.indexOf('navigator.pushReplacement');
    expect(pushIdx, isNonNegative, reason: '本地换集应走 pushReplacement');
    expect(
      pauseIdx,
      isNonNegative,
      reason: '换集前必须 await _controller?.pause() 停旧音轨（BUG-823）',
    );
    expect(
      pauseIdx,
      lessThan(pushIdx),
      reason: 'pause 必须在 pushReplacement 之前，否则过渡期旧音轨仍在放',
    );
  });

  test(
    'both branches pause: remote before _openRemoteEpisode, local after the early return',
    () {
      // BUG-2609：远端分支也要先 pause——视频源扩展取流是秒到几十秒级，这段时间旧集
      // 不能继续响着播（此前「远端靠 open() 顶替天然不双开」的前提只对互联 / 媒体
      // 服务器的亚秒级建流成立）。本地分支的 pause 仍须落在远端早退之后，两处各一份。
      final int remoteOpenIdx = remoteSwitchBody.indexOf(
        '_openRemoteEpisode(remote, index, startIntent: intent, exit: exit)',
      );
      final int remotePauseIdx = remoteSwitchBody.indexOf(
        'await _controller?.pause();',
      );
      final int remoteReturnIdx = switchBody.indexOf(
        'if (await _driver.switchEpisodeInPage(index, intent: intent)) return;',
      );
      final int localPauseIdx = switchBody.lastIndexOf(
        'await _controller?.pause();',
      );
      expect(remoteOpenIdx, isNonNegative, reason: '远端分支应走 _openRemoteEpisode');
      expect(remoteReturnIdx, isNonNegative, reason: '原地换集经 driver 早退');
      expect(remotePauseIdx, isNonNegative);
      expect(
        remotePauseIdx,
        lessThan(remoteOpenIdx),
        reason: '远端换集必须先 pause 旧集再取流（BUG-2609）',
      );
      expect(
        localPauseIdx,
        greaterThan(remoteReturnIdx),
        reason: '本地分支的 pause 必须在远端早退之后，作用于 pushReplacement 路径',
      );
    },
  );
}
