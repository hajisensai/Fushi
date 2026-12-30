import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_lifecycle_source.dart';

/// 解码链刷新原语所在文件（不在视频页 part 语料里，守卫单独读它）。
const String kVideoPlayerControllerPath =
    'lib/src/media/video/video_player_controller.dart';

/// BUG-1863：移动端从后台切回来，画面「静止的地方变成灰色、运动的地方正常」。
///
/// 那个灰是 `#808080`（`1 << (bit_depth - 1)`），libavcodec 在**参考帧缺失**时 error
/// concealment 就填这个值；运动区域正常说明 P 帧残差解得好好的。合起来只有一个含义：
/// 解码器在播放中途被重建过，却没有回到关键帧就继续喂包。移动端在不可见期间被系统
/// 回收硬件解码器（MediaCodec 是有限资源）会造成这个中途重建，画面要等下一个 IDR 才
/// 自愈。media_kit 只在 surface 真被重建时刷新（`widListener` 尾部的
/// `player.seek(currentPosition)`），而 surface 是否重建与解码器是否被回收是两件独立的
/// 事——这就是「有时候才灰」的缺口。
///
/// media_kit 跑不了 headless、系统回收解码器也没法在单测里制造，所以这里测纯判据 +
/// 锁调用点契约。**真机未复测**（报修时手机 adb 离线），见 BUG-1863 的备注。
void main() {
  group('shouldRefreshDecodeOnResume', () {
    test('移动端真进过后台 + 有画面 + 可 seek → 刷新', () {
      expect(
        VideoPlayerController.shouldRefreshDecodeOnResume(
          enteredRealBackground: true,
          hasVideo: true,
          seekable: true,
          isMobile: true,
        ),
        isTrue,
      );
    });

    test('inactive 一瞥（没真进后台）不刷新', () {
      // 通知栏下拉 / 多任务一瞥期间 app 仍持有解码器，刷新只是无谓卡顿。
      expect(
        VideoPlayerController.shouldRefreshDecodeOnResume(
          enteredRealBackground: false,
          hasVideo: true,
          seekable: true,
          isMobile: true,
        ),
        isFalse,
      );
    });

    test('纯音频 / 首帧未出画不刷新', () {
      // 注意 hasVideo 取的是 hasFirstFrame，**只增不减**——它等价于「本次 load 曾经
      // 出过画」，不代表「现在需要刷」。判据整体是「每次真后台返回都刷」，三个入参
      // 只排除「刷了没用 / 刷了有害」的场合（BUG-1863）。
      expect(
        VideoPlayerController.shouldRefreshDecodeOnResume(
          enteredRealBackground: true,
          hasVideo: false,
          seekable: true,
          isMobile: true,
        ),
        isFalse,
      );
    });

    test('duration 未知（=0）不刷新', () {
      // 未知时长流上这一 seek 可能把播放头甩走，宁可留着灰屏。**不要把这条读成**
      // 「挡住直播」：HLS / DASH 滑动窗口直播通常上报非零 duration（= 可 seek 窗口
      // 长度），会正常穿过判据（BUG-1863 备注 1）。
      expect(
        VideoPlayerController.shouldRefreshDecodeOnResume(
          enteredRealBackground: true,
          hasVideo: true,
          seekable: false,
          isMobile: true,
        ),
        isFalse,
      );
    });

    test('桌面一律不刷新', () {
      // 窗口失焦不会让系统回收解码器；桌面切窗后 seek 只会给用户无谓卡顿。
      expect(
        VideoPlayerController.shouldRefreshDecodeOnResume(
          enteredRealBackground: true,
          hasVideo: true,
          seekable: true,
          isMobile: false,
        ),
        isFalse,
      );
    });
  });

  group('BUG-1863 调用点契约', () {
    final VideoLifecycleSource page = VideoLifecycleSource();

    test('只有 paused / hidden 置「真进过后台」标记，inactive 不置', () {
      for (final String state in <String>['paused', 'hidden']) {
        expect(
          page
              .branch(state)
              .any(
                (Statement s) =>
                    sameCode(s.toSource(), '_enteredRealBackground = true;'),
              ),
          isTrue,
          reason: state,
        );
      }
      for (final String state in <String>['inactive', 'resumed', 'detached']) {
        for (final Statement s in page.branch(state)) {
          expect(
            identifiersIn(s),
            isNot(contains('_enteredRealBackground')),
            reason: state,
          );
        }
      }
    });

    test('resumed 分支调用解码链刷新', () {
      expect(
        page
            .branch('resumed')
            .any(
              (Statement s) => sameCode(
                s.toSource(),
                '_refreshDecodeAfterResumeIfNeeded();',
              ),
            ),
        isTrue,
      );
    });

    test('标记无条件清除，不会攒到下一次 resume', () {
      final BlockFunctionBody refresh =
          page.body('_refreshDecodeAfterResumeIfNeeded') as BlockFunctionBody;
      final List<Statement> steps = refresh.block.statements;
      final int read = steps.indexWhere(
        (Statement s) => sameCode(
          s.toSource(),
          'final bool wasBackgrounded = _enteredRealBackground;',
        ),
      );
      final int clear = steps.indexWhere(
        (Statement s) =>
            sameCode(s.toSource(), '_enteredRealBackground = false;'),
      );
      expect(read, isNonNegative);
      expect(clear, greaterThan(read));
      expect(
        steps[clear].end,
        lessThan(nodesOf<ReturnStatement>(refresh).first.offset),
        reason: '标记必须在任何提前返回之前清除（BUG-1863）',
      );
      expect(
        countExpressions(refresh, 'controller.refreshDecodeAfterResume()'),
        greaterThan(0),
      );
    });

    test('刷新判据不在页面里被重新实现一遍', () {
      expect(
        page.body('_refreshDecodeAfterResumeIfNeeded').toSource(),
        contains('VideoPlayerController.shouldRefreshDecodeOnResume('),
      );
    });

    test('刷新不走用户 seek 链路', () {
      final DartSource controller = DartSource.file(kVideoPlayerControllerPath);
      FunctionBody body(String name) =>
          controller.body(name, owner: 'VideoPlayerController');
      final FunctionBody refresh = body('refreshDecodeAfterResume');
      final FunctionBody position = body('_livePlaybackPosition');
      for (final FunctionBody step in <FunctionBody>[
        refresh,
        position,
        body('suspendVideoForBackground'),
        body('resumeVideoAfterBackground'),
      ]) {
        expect(
          callsNamed(step, 'seekMs'),
          isEmpty,
          reason: '解码刷新不得触发用户 seek 的副作用（BUG-1863）',
        );
      }
      expect(
        variableInitializerIn(refresh, 'target').toSource(),
        'await _livePlaybackPosition(player)',
      );
      expect(hasStatement(refresh, 'await player.seek(target);'), isTrue);
      expect(
        countExpressions(position, "_getMpvProperty('time-pos')"),
        greaterThan(0),
      );
    });
  });
}
