import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_immersive_mode.dart';

import '../../helpers/dart_decl_ast.dart';

/// LVLfqlFLVA：沉浸锁定时长按画面仍会临时加速。
///
/// 根因：长按临时倍速入口 `_handleVideoLongPressStart`（video_fushi/speed.part.dart）
/// 只判了「是否落在控件上」，从不看沉浸锁定 / 沉浸档位；同为指针播放控制的触摸双击
/// seek、滚轮、右键菜单都早已按档位门控。修法：判据收进纯函数
/// [videoImmersiveAllowsLongPressSpeed]（只有 full 档放行），入口在接管倍速前先过它。
///
/// ① 纯函数真值表（四档 × 锁 / 未锁）；② 接线守卫：入口必须在写恢复位之前判档位
/// （否则 move / end 会拿着残留的恢复位继续改倍速）。
void main() {
  group('videoImmersiveAllowsLongPressSpeed', () {
    test('未锁定：任何档位都放行（长按是普通播放手势）', () {
      for (final VideoImmersiveMode mode in VideoImmersiveMode.values) {
        expect(
          videoImmersiveAllowsLongPressSpeed(
            immersiveLocked: false,
            mode: mode,
          ),
          isTrue,
          reason: '$mode',
        );
      }
    });

    test('锁定：只有 full 档放行', () {
      for (final VideoImmersiveMode mode in VideoImmersiveMode.values) {
        expect(
          videoImmersiveAllowsLongPressSpeed(immersiveLocked: true, mode: mode),
          mode == VideoImmersiveMode.full,
          reason: '$mode：沉浸锁定挡住指针误触，长按加速与双击 seek 同档',
        );
      }
    });
  });

  test('接线：长按入口在接管倍速之前按沉浸档位早退', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );

    final FunctionBody body = page.body('_handleVideoLongPressStart');
    final IfStatement gate = nodesOf<IfStatement>(body).singleWhere(
      (IfStatement s) => sameCode(
        s.expression.toSource(),
        '!videoImmersiveAllowsLongPressSpeed('
        'immersiveLocked: _immersiveLocked.value, mode: _videoImmersiveMode)',
      ),
    );
    expect(hasStatement(gate.thenStatement, 'return;'), isTrue);
    final Statement takeOver = singleStatement(
      body,
      '_longPressPreviousSpeed = _playbackSpeed;',
    );
    expect(takeOver.offset, greaterThan(gate.end), reason: '判据必须先于写恢复位 / 改倍速');
  });
}
