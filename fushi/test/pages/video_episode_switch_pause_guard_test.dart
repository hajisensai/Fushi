import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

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
  final DartSource episode = DartSource.file(
    'lib/src/pages/implementations/video_fushi/episode.part.dart',
  );
  test('local episode switch pauses old controller before pushReplacement', () {
    final FunctionBody local = episode.body('_switchEpisode');
    final Statement early = singleStatement(
      local,
      'if (await _driver.switchEpisodeInPage(index, intent: intent)) return;',
    );
    final Statement pause = singleStatement(
      local,
      'await _controller?.pause();',
    );
    final Expression push = callsNamed(local, 'pushReplacement').single;
    expect(receiverOf(push)?.toSource(), 'navigator');
    // 暂停必须是换集 try 块的直接语句：放进条件分支或没人等的闭包，双音轨照样回来。
    final Statement flag = singleStatement(
      local,
      '_localEpisodeSwitchInFlight = true;',
    );
    final TryStatement guarded = statementsAfter(flag).first as TryStatement;
    expect(pause.parent, same(guarded.body));
    expect(pause.offset, greaterThan(early.end), reason: '本地暂停应在原地换集早退之后');
    expect(pause.end, lessThan(push.offset), reason: '换页前必须停旧音轨（BUG-823）');
  });
  test('remote episode switch pauses before fetching the new stream', () {
    final FunctionBody remote = episode.body('_switchRemoteEpisodeInPage');
    final Statement pause = singleStatement(
      remote,
      'await _controller?.pause();',
    );
    final Statement open = singleStatement(
      remote,
      'await _openRemoteEpisode(remote, index, startIntent: intent, exit: exit);',
    );
    expect(pause.parent, same(open.parent));
    expect(pause.end, lessThan(open.offset), reason: '远端取流前必须停旧音轨（BUG-2609）');
  });
}
