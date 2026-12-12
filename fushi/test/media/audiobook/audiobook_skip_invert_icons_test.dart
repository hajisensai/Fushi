import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

/// #4543 守卫：「反转底栏前进后退按钮」（invertSkip）只换两颗跳转键**做什么**
/// （动作 + tooltip / 读屏标签），箭头图标钉在屏幕左右不动——左键永远指向左
/// （⏮ / ⏪），右键永远指向右（⏭ / ⏩）。竖排日文从右往左读，用户要的是指向左的
/// 键去下一句；以前图标跟着换，屏幕上变成 ⏭ ▶ ⏮。
///
/// 两颗键在 [AudiobookPlayBar] 与 [AudiobookMiniPlayer]（MD3 与 Apple 两个分支）
/// 共用同一实现，这里逐个形态 × 跳转方式 × 开关验：图标、tooltip、实际动作。

/// 记录跳转调用的 spy 控制器。
class _SpyController extends AudiobookPlayerController {
  final List<String> calls = <String>[];

  @override
  Future<void> skipToPrevCue() async => calls.add('prevCue');

  @override
  Future<void> skipToNextCue() async => calls.add('nextCue');

  @override
  Future<void> seekRelative(int deltaSeconds) async =>
      calls.add('seek($deltaSeconds)');
}

enum _Surface { playBar, miniPlayer }

ThemeData _theme({required bool apple}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: apple ? FushiGlassMaterial.minimal : FushiGlassMaterial.off,
  glassDesign: apple,
);

Widget _surface(
  _Surface surface,
  AudiobookPlayerController controller, {
  required int skipActionSeconds,
  required bool invertSkip,
}) {
  return switch (surface) {
    _Surface.playBar => AudiobookPlayBar(
      controller: controller,
      onOpenSettings: () {},
      skipActionSeconds: skipActionSeconds,
      invertSkip: invertSkip,
    ),
    _Surface.miniPlayer => AudiobookMiniPlayer(
      controller: controller,
      showPlayButton: true,
      skipActionSeconds: skipActionSeconds,
      invertSkip: invertSkip,
    ),
  };
}

/// 键上画的语义图标（[FushiIcon] 的入参）。Apple 设计系统下 [FushiIcon] 把字形换成
/// Cupertino 符号，所以按入参比，不按最终渲染的 [Icon] 比。
Finder _iconIn(Finder key, IconData icon) => find.descendant(
  of: key,
  matching: find.byWidgetPredicate(
    (Widget widget) => widget is FushiIcon && widget.icon == icon,
  ),
);

Finder _key(String id) => find.byWidgetPredicate(
  (Widget widget) => widget is FushiFocusTarget && widget.id.value == id,
);

/// 某颗键上的按钮控件（读 tooltip）。
FushiIconButtonControl _button(WidgetTester tester, String id) =>
    tester.widget<FushiIconButtonControl>(
      find.descendant(
        of: _key(id),
        matching: find.byType(FushiIconButtonControl),
      ),
    );

/// 焦点驱动激活（不 tap、不点坐标）：从键的焦点目标发 ActivateIntent，走的是
/// 键外层的 Actions（确认键按键的同一路径）。
Future<void> _activate(WidgetTester tester, String id) async {
  Actions.invoke<ActivateIntent>(
    tester.element(_key(id)),
    const ActivateIntent(),
  );
  await tester.pump();
}

void main() {
  for (final _Surface surface in _Surface.values) {
    for (final bool apple in <bool>[false, true]) {
      for (final int seconds in <int>[0, 10]) {
        for (final bool invert in <bool>[false, true]) {
          final String design = apple ? 'Apple' : 'MD3';
          final String mode = seconds == 0 ? 'by sentence' : 'by ${seconds}s';
          testWidgets(
            '${surface.name} ($design, $mode, invertSkip=$invert): arrows '
            'stay on their side, only the action and tooltip swap',
            (WidgetTester tester) async {
              tester.view.physicalSize = const Size(720, 800);
              tester.view.devicePixelRatio = 1;
              addTearDown(tester.view.reset);
              final _SpyController controller = _SpyController();
              addTearDown(controller.dispose);
              await tester.pumpWidget(
                MaterialApp(
                  theme: _theme(apple: apple),
                  home: Scaffold(
                    body: Center(
                      child: _surface(
                        surface,
                        controller,
                        skipActionSeconds: seconds,
                        invertSkip: invert,
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump();

              final IconData backIcon = seconds == 0
                  ? FushiIcons.skipPrevious
                  : FushiIcons.fastRewind;
              final IconData forwardIcon = seconds == 0
                  ? FushiIcons.skipNext
                  : FushiIcons.fastForward;
              final String backTip = seconds == 0
                  ? t.prev_sentence
                  : '-${seconds}s';
              final String forwardTip = seconds == 0
                  ? t.next_sentence
                  : '+${seconds}s';
              final String backCall = seconds == 0
                  ? 'prevCue'
                  : 'seek(-$seconds)';
              final String forwardCall = seconds == 0
                  ? 'nextCue'
                  : 'seek($seconds)';

              // 图标：开关怎么拨，左键都指向左、右键都指向右，且左键真在左边。
              final Finder left = _key('audiobook_prev');
              final Finder right = _key('audiobook_next');
              expect(
                _iconIn(left, backIcon),
                findsOneWidget,
                reason: 'the left key keeps the left-pointing arrow (#4543)',
              );
              expect(
                _iconIn(right, forwardIcon),
                findsOneWidget,
                reason: 'the right key keeps the right-pointing arrow (#4543)',
              );
              expect(
                tester.getCenter(left).dx,
                lessThan(tester.getCenter(right).dx),
              );

              // tooltip（也是读屏标签）跟动作走，不跟图标走。
              expect(
                _button(tester, 'audiobook_prev').tooltip,
                invert ? forwardTip : backTip,
              );
              expect(
                _button(tester, 'audiobook_next').tooltip,
                invert ? backTip : forwardTip,
              );

              // 动作：开关打开时左键前进、右键后退。
              await _activate(tester, 'audiobook_prev');
              await _activate(tester, 'audiobook_next');
              expect(
                controller.calls,
                invert
                    ? <String>[forwardCall, backCall]
                    : <String>[backCall, forwardCall],
              );
              expect(tester.takeException(), isNull);
              await tester.pumpWidget(const SizedBox.shrink());
            },
          );
        }
      }
    }
  }
}
