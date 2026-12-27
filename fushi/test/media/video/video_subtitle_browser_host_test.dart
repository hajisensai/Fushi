import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_host.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late List<String> log;
  late VideoSubtitleBrowserController controller;

  setUp(() {
    log = <String>[];
    controller = VideoSubtitleBrowserController(
      onEnter: () => log.add('enter'),
      onExit: () => log.add('exit'),
    );
  });
  tearDown(() => controller.dispose());

  test('拉起过 15% 松手才打开；没过退回去并续播', () {
    controller
      ..dragStart()
      ..dragBy(0.14)
      ..dragEnd(0);
    expect(controller.isShown, isFalse);
    expect(log, <String>['enter', 'exit']);

    controller.dragStart();
    controller.dragBy(0.16);
    expect(controller.willOpen, isTrue);
    controller.dragEnd(0);
    expect(controller.isOpen, isTrue);
    expect(log, <String>['enter', 'exit', 'enter']);
  });

  test('快速一甩按方向定', () {
    controller
      ..dragStart()
      ..dragBy(0.05)
      ..dragEnd(900);
    expect(controller.isOpen, isTrue);
    controller
      ..dragStart()
      ..dragBy(-0.05)
      ..dragEnd(-900);
    expect(controller.isOpen, isFalse);
    expect(log, <String>['enter', 'exit']);
  });

  test('打开着往下拉一点松手仍开着，不重复进出', () {
    controller
      ..open()
      ..open()
      ..dragStart()
      ..dragBy(-0.1)
      ..dragEnd(0);
    expect(controller.isOpen, isTrue);
    expect(log, <String>['enter']);
    controller
      ..close()
      ..close();
    expect(log, <String>['enter', 'exit']);
  });

  testWidgets('页面跟手升起、收起后拆掉；不该画的宿主不画', (WidgetTester tester) async {
    Future<void> pump({required bool enabled}) => tester.pumpWidget(
      MaterialApp(
        home: VideoSubtitleBrowserHost(
          controller: controller,
          enabled: () => enabled,
          builder: (BuildContext _) =>
              const ColoredBox(key: Key('page'), color: Colors.black),
          child: const SizedBox.expand(key: Key('picture')),
        ),
      ),
    );
    await pump(enabled: true);
    expect(find.byKey(const Key('page')), findsNothing);

    controller
      ..dragStart()
      ..dragBy(0.5);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const Key('page'))).dy, 300);
    controller.dragEnd(0);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(const Key('page'))).dy, 0);

    await pump(enabled: false);
    expect(find.byKey(const Key('page')), findsNothing);
    await pump(enabled: true);
    controller.close();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page')), findsNothing);
    expect(find.byKey(const Key('picture')), findsOneWidget);
  });
}
