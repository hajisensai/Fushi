import 'dart:io';

import 'package:test/test.dart';

import '../../helpers/source_guard.dart';

/// BUG-4461：远端播放的「释放服务端资源」（互联 host 的流票）与「播放停止上报」
/// （Jellyfin / Plex 的 Stopped）是两件事，页面在不同边界上调：
///
/// - 自然播完只**上报**停止：播放器 `keep-open`，页面停在本集，用户还能回拖 /
///   重看——此时释放流票会让之后的 Range / 分段请求 403 / 410（评审 correctness-1）。
/// - 退出 / 换集 / 换档 / 换线路重载之前**同步**释放（不 await），且在新流取流之前，
///   否则互联 backend 按视频 id 摘会话会摘掉新会话；释放不阻塞换档（compat-2）。
/// - 一程收尾（[VideoEpisodeSession.close]）先落库、后报停止：Jellyfin / Plex 的最后
///   一次 Progress 不能排在 Stopped 之后（correctness-2）。这条次序与「换集 / 重载先
///   同步释放」都是会话契约，由 `video_episode_session_test.dart` 行为测试钉住；这里
///   只核页面的各条路都经过会话契约、没有绕开它自己拼次序。
/// - 外链跳转只在确定关页后才释放：之前任一处取消导航，本页留下且流仍可用
///   （correctness-3）。
void main() {
  String read(String path) => File(path).readAsStringSync();
  final String page = read(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final String episode = read(
    'lib/src/pages/implementations/video_fushi/episode.part.dart',
  );
  final String quality = read(
    'lib/src/pages/implementations/video_fushi/quality.part.dart',
  );
  final String driver = read(
    'lib/src/pages/implementations/video_fushi/playback_driver.part.dart',
  );

  /// [source] 里 [signature] 起到函数体结束（下一个两格缩进的 `}`）的代码，注释抹掉。
  String body(String source, String signature) {
    final int start = source.indexOf(signature);
    expect(start, isNot(-1), reason: '找不到 $signature');
    final int end = source.indexOf('\n  }\n', start);
    expect(end, isNot(-1));
    return maskComments(source.substring(start, end));
  }

  test('释放 helper 同步调用、不等结果', () {
    final String b = body(page, 'void _releaseRemotePlayback(');
    expect(b, contains('RemoteVideoPlaybackRelease'));
    expect(b, contains('unawaited('));
    expect(b, isNot(contains('await ')));
    expect(page, isNot(contains('await _releaseRemotePlayback(')));
    expect(episode, isNot(contains('await _releaseRemotePlayback(')));
    expect(quality, isNot(contains('await _releaseRemotePlayback(')));
  });

  test('自然播完只上报停止、不释放流', () {
    // #4007 起 EOF 入口先分流断流换线路，真正「播完」的收尾在
    // [_finishPlaybackCompleted]：入口与收尾都不许释放流。
    final String entry = body(episode, 'void _handlePlaybackCompleted(');
    expect(entry, contains('_finishPlaybackCompleted('));
    final String finish = body(episode, 'void _finishPlaybackCompleted(');
    expect(finish, contains('session.reportRemoteStopped('));
    for (final String b in <String>[entry, finish]) {
      expect(b, isNot(contains('releaseRemote(')));
      expect(b, isNot(contains('_releaseRemotePlayback(')));
      expect(b, isNot(contains('releaseRemoteVideoPlayback(')));
    }
  });

  // 换集经 [VideoEpisodeSlot.open]（旧一程收尾：同步释放 → 落库 → 报停止），同一集
  // 重载经 [VideoEpisodeSlot.reload]（同步释放 → 报停止 → 复核仍是当前）——两者都排在
  // 新一程取流之前。
  // 同一集重载的重新取流经来源 driver（[_RemoteStreamPlayerDriver.reloadStream] 进
  // `_loadRemoteStream`，见下一条）。
  for (final (String name, String signature, String contract, String reload)
      in <(String, String, String, String)>[
        (
          '换集',
          'Future<void> _openRemoteEpisode(',
          '_episodeSlot.open(',
          '_loadRemoteStream(',
        ),
        (
          '同一集重载',
          'Future<bool> _reloadRemoteEpisode(',
          '_episodeSlot.reload(',
          '_driver.reloadStream(',
        ),
      ]) {
    test('$name：经会话契约收尾旧一程，排在重新取流之前', () {
      final String b = body(page, signature);
      final int closed = b.indexOf(contract);
      final int load = b.indexOf(reload);
      expect(closed, isNot(-1), reason: '$name 必须经 $contract');
      expect(load, isNot(-1));
      expect(closed, lessThan(load));
      expect(b, isNot(contains('_releaseRemotePlayback(')));
      expect(b, isNot(contains('_reportRemotePlaybackStopped(')));
    });
  }

  test('远端流 driver 的同一集重载进唯一的取流入口', () {
    final int remote = driver.indexOf('final class _RemoteStreamPlayerDriver');
    expect(remote, isNot(-1));
    final String b = body(
      driver.substring(remote),
      'Future<bool> reloadStream(',
    );
    expect(b, contains('_state._loadRemoteStream('));
  });

  test('换集入口不自己拼收尾：旧一程的身份与位置交给 _remoteEpisodeExit', () {
    final String b = body(episode, 'Future<void> _switchRemoteEpisodeInPage(');
    expect(b, contains('_remoteEpisodeExit(remote)'));
    expect(b, isNot(contains('_releaseRemotePlayback(')));
    expect(b, isNot(contains('_reportRemotePlaybackStopped(')));
  });

  test('退出页面在 pop 之前经一程收尾同步释放', () {
    final String b = body(page, 'void _exitVideoPage(');
    final int close = b.indexOf('_episodeSlot.current.close(');
    expect(close, isNot(-1));
    expect(close, lessThan(b.indexOf('exitAfterPersist(')));
  });

  test('外链跳转在确定关页之后才释放', () {
    final String b = body(page, 'Future<bool> _closeForExternalNavigation(');
    final int release = b.indexOf('session.releaseRemote()');
    expect(release, isNot(-1), reason: '外链跳转关页也要释放');
    expect(
      b.lastIndexOf('if (!route.isCurrent) return false;'),
      lessThan(release),
      reason: '释放之前的取消导航分支会留下本页，流不能已作废',
    );
    expect(release, lessThan(b.indexOf('navigator.pop();')));
  });

  test('外链跳转：先落库、后报停止（同一程）', () {
    final String b = body(page, 'Future<bool> _closeForExternalNavigation(');
    final int persist = b.indexOf('flushPosition()');
    final int stop = b.indexOf('session.reportRemoteStopped(');
    expect(persist, isNot(-1));
    expect(stop, isNot(-1));
    expect(persist, lessThan(stop), reason: 'Progress 不能排在 Stopped 之后');
  });
}
