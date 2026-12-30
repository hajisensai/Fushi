// 反馈 lst0PzQjgG：手机上翻看 AI 长回复，面板被收起。底部弹层按像素轴判断「内容到顶」，
// 倒序列表（FushiLatestList，停在最新一条时像素为 0）往回看被当成下拉关闭。
// 反馈 znCfif_38K：弹层停在全高档时贴底的输入栏被屏幕底边切掉。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_latest_list.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

const Size _window = Size(400, 800);
const double _halfTop = 800 * 0.45;
const double _fullTop = 800 * 0.08;
const Key _bodyKey = ValueKey<String>('sheet-body');
const Key _composerKey = ValueKey<String>('sheet-composer');

Future<void> _open(
  WidgetTester tester, {
  required bool glassDesign,
  required Widget list,
  double bottomInset = 0,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _window;
  tester.view.padding = FakeViewPadding(bottom: bottomInset);
  tester.view.viewPadding = FakeViewPadding(bottom: bottomInset);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        textTheme: Typography.material2021().black,
        glass: FushiGlassMaterial.off,
        glassDesign: glassDesign,
      ).copyWith(platform: TargetPlatform.iOS),
      home: FushiGlassScope(
        child: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: TextButton(
                onPressed: () => adaptiveModalSheet<void>(
                  context: context,
                  expandable: true,
                  builder: (BuildContext _) => Column(
                    key: _bodyKey,
                    children: <Widget>[
                      Expanded(child: list),
                      const SizedBox(key: _composerKey, height: 40),
                    ],
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  expect(_sheetTop(tester), closeTo(_halfTop, 12));
}

/// 弹层上沿 = 内容上沿往上让出拖动条的 22。
double _sheetTop(WidgetTester tester) =>
    tester.getRect(find.byKey(_bodyKey)).top - 22;

/// 手指从 [from] 起分小步拖 [dy]，停住再抬（不带惯性）。
Future<TestGesture> _drag(
  WidgetTester tester,
  Offset from,
  double dy, {
  bool release = true,
}) async {
  final TestGesture finger = await tester.startGesture(from);
  final int steps = (dy.abs() / 8).ceil();
  for (int i = 0; i < steps; i++) {
    await finger.moveBy(
      Offset(0, dy / steps),
      timeStamp: Duration(milliseconds: 16 * (i + 1)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  await finger.moveBy(
    Offset.zero,
    timeStamp: Duration(milliseconds: 16 * steps + 400),
  );
  if (release) {
    await finger.up(timeStamp: Duration(milliseconds: 16 * steps + 420));
    await tester.pumpAndSettle();
  }
  return finger;
}

void main() {
  for (final bool glassDesign in <bool>[false, true]) {
    final String design = glassDesign ? 'Apple' : 'Fushi';

    group('$design 外观', () {
      late FushiLatestListController chat;

      Widget chatList() => FushiLatestList(
        controller: chat,
        itemCount: 40,
        idAt: (int i) => i,
        itemBuilder: (BuildContext context, int i) =>
            SizedBox(height: 60, child: Text('message-$i')),
      );

      setUp(() => chat = FushiLatestListController());
      tearDown(() => chat.dispose());

      testWidgets('半屏档：停在最新一条往下拖 = 看前文，弹层不动', (WidgetTester tester) async {
        await _open(tester, glassDesign: glassDesign, list: chatList());
        expect(chat.position.pixels, 0);

        await _drag(tester, const Offset(200, 480), 240);
        expect(find.byKey(_bodyKey), findsOneWidget);
        expect(_sheetTop(tester), closeTo(_halfTop, 12));
        expect(chat.position.pixels, greaterThan(180));

        // 再拖一次照样滚；往上拖归弹层：展开到全高。
        await _drag(tester, const Offset(200, 480), 200);
        expect(_sheetTop(tester), closeTo(_halfTop, 12));
        expect(chat.position.pixels, greaterThan(340));
        await _drag(tester, const Offset(200, 600), -400);
        expect(_sheetTop(tester), closeTo(_fullTop, 12));
      });

      testWidgets('半屏档：同一次手势里改向，列表跟着手指走，弹层不动', (WidgetTester tester) async {
        await _open(tester, glassDesign: glassDesign, list: chatList());
        final TestGesture finger = await _drag(
          tester,
          const Offset(200, 480),
          240,
          release: false,
        );
        final double back = chat.position.pixels;
        for (int i = 0; i < 10; i++) {
          await finger.moveBy(const Offset(0, -10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(chat.position.pixels, closeTo(back - 100, 2));
        expect(_sheetTop(tester), closeTo(_halfTop, 12));
        await finger.up();
        await tester.pumpAndSettle();
        expect(find.byKey(_bodyKey), findsOneWidget);
      });

      testWidgets('半屏档：甩一下往回看有惯性，弹层不关', (WidgetTester tester) async {
        await _open(tester, glassDesign: glassDesign, list: chatList());
        await tester.flingFrom(
          const Offset(200, 480),
          const Offset(0, 150),
          1500,
        );
        await tester.pumpAndSettle();
        expect(_sheetTop(tester), closeTo(_halfTop, 12));
        expect(chat.position.pixels, greaterThan(200));
      });

      testWidgets('全高档：往下拖先看前文；翻到最早一条后再下拉才收，且不跳', (WidgetTester tester) async {
        await _open(tester, glassDesign: glassDesign, list: chatList());
        await _drag(tester, const Offset(200, 600), -400);
        expect(_sheetTop(tester), closeTo(_fullTop, 12));
        expect(chat.position.pixels, 0);

        await _drag(tester, const Offset(200, 200), 300);
        expect(_sheetTop(tester), closeTo(_fullTop, 12));
        expect(chat.position.pixels, greaterThan(240));

        chat.jumpTo(chat.position.maxScrollExtent - 100);
        await tester.pump();
        // 内容先吃掉剩下的约 100，弹层只跟剩余的行程。
        final double before = _sheetTop(tester);
        final TestGesture finger = await _drag(
          tester,
          const Offset(200, 200),
          240,
          release: false,
        );
        expect(
          chat.position.pixels,
          closeTo(chat.position.maxScrollExtent, 0.5),
        );
        expect(_sheetTop(tester) - before, inInclusiveRange(90, 145));
        await finger.up();
        await tester.pumpAndSettle();

        // 半屏档、已在最早一条：再下拉就关闭。
        if (find.byKey(_bodyKey).evaluate().isNotEmpty) {
          chat.jumpTo(chat.position.maxScrollExtent);
          await tester.pump();
          await _drag(tester, Offset(200, _sheetTop(tester) + 60), 330);
          if (find.byKey(_bodyKey).evaluate().isNotEmpty) {
            chat.jumpTo(chat.position.maxScrollExtent);
            await tester.pump();
            await _drag(tester, Offset(200, _sheetTop(tester) + 60), 330);
          }
        }
        expect(find.byKey(_bodyKey), findsNothing);
      });

      testWidgets('正序列表不变：顶端下拉关闭，滚下去之后下拉先滚回来', (WidgetTester tester) async {
        final ScrollController list = ScrollController();
        addTearDown(list.dispose);
        Widget forward() => ListView.builder(
          controller: list,
          itemCount: 40,
          itemExtent: 60,
          itemBuilder: (BuildContext context, int i) => Text('row-$i'),
        );
        await _open(tester, glassDesign: glassDesign, list: forward());
        await _drag(tester, const Offset(200, 600), -400);
        expect(_sheetTop(tester), closeTo(_fullTop, 12));
        await _drag(tester, const Offset(200, 600), -300);
        final double scrolled = list.position.pixels;
        expect(scrolled, greaterThan(240));
        await _drag(tester, const Offset(200, 300), 150);
        expect(_sheetTop(tester), closeTo(_fullTop, 12));
        expect(list.position.pixels, lessThan(scrolled - 100));

        list.jumpTo(0);
        await tester.pump();
        await _drag(tester, const Offset(200, 200), 260);
        expect(_sheetTop(tester), closeTo(_halfTop, 12));
        await _drag(tester, const Offset(200, 440), 330);
        expect(find.byKey(_bodyKey), findsNothing);
      });

      testWidgets('键盘弹出再收起：贴底的输入栏始终整条可见', (WidgetTester tester) async {
        await _open(
          tester,
          glassDesign: glassDesign,
          list: chatList(),
          bottomInset: 34,
        );
        double composerBottom() =>
            tester.getRect(find.byKey(_composerKey)).bottom;
        expect(composerBottom(), lessThanOrEqualTo(800.5));

        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        tester.view.padding = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        expect(_sheetTop(tester), closeTo(_fullTop, 12));
        expect(composerBottom(), closeTo(500, 1));

        tester.view.viewInsets = FakeViewPadding.zero;
        tester.view.padding = const FakeViewPadding(bottom: 34);
        await tester.pumpAndSettle();
        expect(_sheetTop(tester), closeTo(_fullTop, 12));
        expect(composerBottom(), closeTo(800, 1));
      });
    });
  }
}
