import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video_controls/media_kit_video_controls.dart';

import '../helpers/source_guard.dart';

/// 墨水屏 / 减弱动态效果把控制条淡出时长压成 0：隐式动画的 `onEnd` 在构建途中同步
/// 触发，那时对控制条 `setState` 会断言。vendored 控制条因此在隐藏的同一次
/// `setState` 里就卸下子树（见 third_party/media_kit_video/PATCHES.md）。
void main() {
  Future<_ControlsState> pump(WidgetTester tester, Duration duration) async {
    await tester.pumpWidget(_Controls(duration: duration));
    return tester.state<_ControlsState>(find.byType(_Controls));
  }

  testWidgets('零时长：隐藏即卸下，构建途中不标脏', (WidgetTester tester) async {
    final _ControlsState state = await pump(tester, Duration.zero);
    state.show(false);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(state.mount, isFalse);

    state.show(true);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(state.mount, isTrue);
  });

  testWidgets('有时长：淡出走完才卸下', (WidgetTester tester) async {
    final _ControlsState state = await pump(
      tester,
      const Duration(milliseconds: 150),
    );
    state.show(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(state.mount, isTrue);
    await tester.pumpAndSettle();
    expect(state.mount, isFalse);
  });

  testWidgets('淡出途中又显示：不卸下', (WidgetTester tester) async {
    final _ControlsState state = await pump(
      tester,
      const Duration(milliseconds: 150),
    );
    state.show(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    state.show(true);
    await tester.pumpAndSettle();
    expect(state.mount, isTrue);
  });

  for (final String file in <String>[
    'material.dart',
    'material_desktop.dart',
  ]) {
    test('$file 的控制条用同一份 mount / visible', () {
      final String source = maskCommentsAndStrings(
        File(
          '../third_party/media_kit_video/lib/media_kit_video_controls/'
          'src/controls/$file',
        ).readAsStringSync(),
      );
      expect(source, contains('with VideoControlsMountState<'));
      expect(source, contains('onEnd: onControlsFadeEnd,'));
      expect(source, isNot(contains('late bool mount;')));
    });
  }
}

class _Controls extends StatefulWidget {
  const _Controls({required this.duration});

  final Duration duration;

  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls>
    with VideoControlsMountState<_Controls> {
  @override
  Duration get controlsFadeDuration => widget.duration;

  @override
  void initState() {
    super.initState();
    mount = true;
    visible = true;
  }

  void show(bool value) => setState(() {
    if (value) mount = true;
    visible = value;
  });

  // 真控制条与淡出动画之间隔着好几层组件；隔一层就足以让构建途中的 setState 断言。
  @override
  Widget build(BuildContext context) => _Layer(
    child: TweenAnimationBuilder<double>(
      tween: Tween<double>(end: visible ? 1 : 0),
      duration: widget.duration,
      onEnd: onControlsFadeEnd,
      builder: (BuildContext context, double opacity, Widget? child) =>
          Opacity(opacity: opacity, child: child),
      child: mount ? const SizedBox.expand() : null,
    ),
  );
}

class _Layer extends StatelessWidget {
  const _Layer({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
