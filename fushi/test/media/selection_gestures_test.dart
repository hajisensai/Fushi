import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/selection/media_selection_controller.dart';
import 'package:fushi/src/media/selection/selection_gestures.dart';

/// 多选手势层：长按扫选的命中反查、启用门控，以及修饰键判定。
///
/// 这些是「长按 = 进多选 / 扫选」这套手势归属重划里最容易悄悄坏掉的部分——
/// 命中测试走真实渲染树，改布局、加遮挡层都可能让它反查不到卡片。
void main() {
  /// 竖排 5 张卡的最小库页：每张贴 [SelectionSlotTarget] 身份标记，整体包在
  /// [SelectionDragArea] 里。
  Widget buildHarness({
    required MediaSelectionController controller,
    required bool enabled,
    required VoidCallback onChanged,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SelectionDragArea(
          enabled: enabled,
          onDragBegin: (SelectionSlot slot) {
            controller.beginRangeDrag(slot);
            onChanged();
          },
          onDragUpdate: (SelectionSlot slot) {
            controller.updateRangeDrag(slot);
            onChanged();
          },
          onDragEnd: () {
            controller.endRangeDrag();
            onChanged();
          },
          onBoxSelectBegin: () {
            controller.beginBoxSelect();
            onChanged();
          },
          onBoxSelectUpdate: (Set<SelectionSlot> slots) {
            controller.updateBoxSelect(slots);
            onChanged();
          },
          child: Column(
            children: <Widget>[
              for (int i = 0; i < 5; i++)
                SelectionSlotTarget(
                  slot: SelectionSlot.loose('card-$i'),
                  child: SizedBox(
                    key: ValueKey<String>('card-$i'),
                    height: 60,
                    width: 200,
                    child: ColoredBox(color: Colors.blue.shade100),
                  ),
                ),
              // 尾部留白：长按落在这里不该起手扫选。
              const SizedBox(key: ValueKey<String>('blank'), height: 120),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> longPressDrag(
    WidgetTester tester, {
    required String from,
    String? to,
  }) async {
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(ValueKey<String>(from))),
    );
    // 过长按判定时限，长按识别器才宣布胜出。
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    if (to != null) {
      await gesture.moveTo(tester.getCenter(find.byKey(ValueKey<String>(to))));
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();
  }

  testWidgets('长按起手后滑动，刷出起点到落点的整段', (WidgetTester tester) async {
    final MediaSelectionController controller = MediaSelectionController();
    controller.setVisibleOrder(
      loose: <String>['card-0', 'card-1', 'card-2', 'card-3', 'card-4'],
      collections: const <int>[],
    );
    await tester.pumpWidget(
      buildHarness(controller: controller, enabled: true, onChanged: () {}),
    );

    await longPressDrag(tester, from: 'card-0', to: 'card-2');

    expect(controller.looseKeys, <String>{'card-0', 'card-1', 'card-2'});
    expect(controller.isRangeDragging, isFalse);
  });

  testWidgets('反向扫选同样成段', (WidgetTester tester) async {
    final MediaSelectionController controller = MediaSelectionController();
    controller.setVisibleOrder(
      loose: <String>['card-0', 'card-1', 'card-2', 'card-3', 'card-4'],
      collections: const <int>[],
    );
    await tester.pumpWidget(
      buildHarness(controller: controller, enabled: true, onChanged: () {}),
    );

    await longPressDrag(tester, from: 'card-3', to: 'card-1');

    expect(controller.looseKeys, <String>{'card-1', 'card-2', 'card-3'});
  });

  testWidgets('长按落在空白处不起手，滑过卡片也不选中', (WidgetTester tester) async {
    final MediaSelectionController controller = MediaSelectionController();
    controller.setVisibleOrder(
      loose: <String>['card-0', 'card-1', 'card-2', 'card-3', 'card-4'],
      collections: const <int>[],
    );
    await tester.pumpWidget(
      buildHarness(controller: controller, enabled: true, onChanged: () {}),
    );

    await longPressDrag(tester, from: 'blank', to: 'card-2');

    expect(controller.looseKeys, isEmpty);
  });

  testWidgets('非多选态（enabled=false）不接管长按', (WidgetTester tester) async {
    final MediaSelectionController controller = MediaSelectionController();
    controller.setVisibleOrder(
      loose: <String>['card-0', 'card-1', 'card-2', 'card-3', 'card-4'],
      collections: const <int>[],
    );
    await tester.pumpWidget(
      buildHarness(controller: controller, enabled: false, onChanged: () {}),
    );

    // 刻意**不**断言「树里没有 GestureDetector」：那是在钉实现形状，而恰恰是
    // 那个形状（enabled=false 时 early-return child）导致进/退多选态整棵子树重建、
    // 把列表滚动位置冲回顶部。唯一该钉的是行为——长按不产生任何选中。
    await longPressDrag(tester, from: 'card-0', to: 'card-2');
    expect(controller.looseKeys, isEmpty);
  });

  testWidgets('扫选期间每跨一张卡才回调一次（同卡内的高频移动被去重）', (WidgetTester tester) async {
    final MediaSelectionController controller = MediaSelectionController();
    controller.setVisibleOrder(
      loose: <String>['card-0', 'card-1', 'card-2', 'card-3', 'card-4'],
      collections: const <int>[],
    );
    int changes = 0;
    await tester.pumpWidget(
      buildHarness(
        controller: controller,
        enabled: true,
        onChanged: () => changes++,
      ),
    );

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey<String>('card-0'))),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    // 在同一张卡内挪动三次：begin 之后不应再产生 update 回调。
    final Offset within = tester.getCenter(
      find.byKey(const ValueKey<String>('card-0')),
    );
    await gesture.moveTo(within + const Offset(0, 4));
    await tester.pump();
    await gesture.moveTo(within + const Offset(0, 8));
    await tester.pump();
    await gesture.moveTo(within + const Offset(0, 12));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    // begin + end 各一次，中间零次 update。
    expect(changes, 2);
    expect(controller.looseKeys, <String>{'card-0'});
  });

  group('鼠标拖动框选（bFtYB0_Arl）', () {
    MediaSelectionController seeded() {
      final MediaSelectionController controller = MediaSelectionController();
      controller.setVisibleOrder(
        loose: <String>['card-0', 'card-1', 'card-2', 'card-3', 'card-4'],
        collections: const <int>[],
      );
      return controller;
    }

    Rect cardRect(WidgetTester tester, int i) =>
        tester.getRect(find.byKey(ValueKey<String>('card-$i')));

    /// 卡片下方留白处：框选从空白起手（卡片之间 / 之外的空白也要能起框）。
    Offset blank(WidgetTester tester) =>
        tester.getCenter(find.byKey(const ValueKey<String>('blank')));

    /// 鼠标左键从 [from] 按下、拖到 [to]（途经 [via]）后松开。
    Future<void> mouseDrag(
      WidgetTester tester, {
      required Offset from,
      required Offset to,
      List<Offset> via = const <Offset>[],
    }) async {
      final TestGesture gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      for (final Offset point in <Offset>[...via, to]) {
        await gesture.moveTo(point);
        await tester.pump();
      }
      await gesture.up();
      await tester.pump();
    }

    testWidgets('从空白处拖框，框碰到的卡全部选中', (WidgetTester tester) async {
      final MediaSelectionController controller = seeded();
      await tester.pumpWidget(
        buildHarness(controller: controller, enabled: true, onChanged: () {}),
      );

      // 起点在卡片下方留白，向上拖到 card-2 中部：框住 card-2..card-4。
      await mouseDrag(
        tester,
        from: blank(tester),
        to: cardRect(tester, 2).center,
      );

      expect(controller.looseKeys, <String>{'card-2', 'card-3', 'card-4'});
      expect(controller.isRangeDragging, isFalse);
    });

    testWidgets('框缩回去，离开框的卡恢复原状；已选的卡不被框选抹掉', (WidgetTester tester) async {
      final MediaSelectionController controller = seeded()
        ..toggle(const SelectionSlot.loose('card-0'));
      await tester.pumpWidget(
        buildHarness(controller: controller, enabled: true, onChanged: () {}),
      );

      // 先拖到 card-1（框住 1..4），再缩回 card-4（只框住 4）。
      await mouseDrag(
        tester,
        from: blank(tester),
        via: <Offset>[cardRect(tester, 1).center],
        to: cardRect(tester, 4).center,
      );

      expect(controller.looseKeys, <String>{'card-0', 'card-4'});
    });

    testWidgets('触屏按下即拖不起框（触屏的拖动归滚动，扫选走长按）', (WidgetTester tester) async {
      final MediaSelectionController controller = seeded();
      await tester.pumpWidget(
        buildHarness(controller: controller, enabled: true, onChanged: () {}),
      );

      final TestGesture gesture = await tester.startGesture(
        cardRect(tester, 0).center,
      );
      await gesture.moveTo(cardRect(tester, 3).center);
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(controller.looseKeys, isEmpty);
      expect(controller.isRangeDragging, isFalse);
    });

    testWidgets('点击手抖（小于点击容差）不起框，点击仍归卡片', (WidgetTester tester) async {
      final MediaSelectionController controller = seeded();
      int changes = 0;
      await tester.pumpWidget(
        buildHarness(
          controller: controller,
          enabled: true,
          onChanged: () => changes++,
        ),
      );

      final Offset center = cardRect(tester, 1).center;
      await mouseDrag(
        tester,
        from: center,
        to: center + const Offset(kTouchSlop - 4, 0),
      );

      expect(changes, 0, reason: '手抖几像素就被当成拖框，会吃掉取消勾选的点击');
      expect(controller.looseKeys, isEmpty);
    });

    testWidgets('非多选态（enabled=false）鼠标拖动不起框', (WidgetTester tester) async {
      final MediaSelectionController controller = seeded();
      await tester.pumpWidget(
        buildHarness(controller: controller, enabled: false, onChanged: () {}),
      );

      await mouseDrag(
        tester,
        from: blank(tester),
        to: cardRect(tester, 0).center,
      );

      expect(controller.looseKeys, isEmpty);
    });

    testWidgets('框内命中每次集合变化才回调一次', (WidgetTester tester) async {
      final MediaSelectionController controller = seeded();
      int changes = 0;
      await tester.pumpWidget(
        buildHarness(
          controller: controller,
          enabled: true,
          onChanged: () => changes++,
        ),
      );

      final Rect last = cardRect(tester, 4);
      // 三次移动都只框住 card-4：begin + 一次 update + end。
      await mouseDrag(
        tester,
        from: blank(tester),
        via: <Offset>[
          Offset(last.center.dx, last.bottom - 10),
          Offset(last.center.dx, last.bottom - 15),
        ],
        to: Offset(last.center.dx, last.bottom - 20),
      );

      expect(changes, 3);
      expect(controller.looseKeys, <String>{'card-4'});
    });

    testWidgets('松手后选框淡出并清掉（不残留在画面上）', (WidgetTester tester) async {
      final MediaSelectionController controller = seeded();
      await tester.pumpWidget(
        buildHarness(controller: controller, enabled: true, onChanged: () {}),
      );

      final Color fill = Theme.of(
        tester.element(find.byType(SelectionDragArea)),
      ).colorScheme.primary.withValues(alpha: 0.16);
      final TestGesture gesture = await tester.startGesture(
        blank(tester),
        kind: PointerDeviceKind.mouse,
      );
      // 横向也拉开一段：纯竖线的框面积为零，不画。
      await gesture.moveTo(cardRect(tester, 2).center + const Offset(40, 0));
      await tester.pump();
      // 拖动中：前景层画着选框。卡片自身也是 drawRect 且先于前景层画出，而
      // `paints..rect(color:)` 只比对遇到的第一个 drawRect（颜色不符直接判失败、
      // 不往后找），所以按「任意一次 drawRect 用了选框填充色」来认。
      // Paint 内部按 float32 存色，取回的分量与 double 算出的 fill 不再逐位相等，
      // 按 8 位 ARGB 比。
      bool boxFill(Symbol method, List<dynamic> args) =>
          method == #drawRect &&
          (args[1] as Paint).color.toARGB32() == fill.toARGB32();
      expect(find.byType(SelectionDragArea), paints..something(boxFill));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(SelectionDragArea), isNot(paints..something(boxFill)));
    });
  });

  group('边拖边滚（KWNTa51odc）', () {
    const int count = 60;
    late MediaSelectionController selection;
    late ScrollController scroll;

    /// 可滚动的长列表：每张卡高 100，一屏（600）放 6 张。
    Future<void> pumpList(WidgetTester tester) async {
      selection = MediaSelectionController()
        ..setVisibleOrder(
          loose: <String>[for (int i = 0; i < count; i++) 'card-$i'],
          collections: const <int>[],
        );
      scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionDragArea(
              enabled: true,
              onDragBegin: selection.beginRangeDrag,
              onDragUpdate: selection.updateRangeDrag,
              onDragEnd: selection.endRangeDrag,
              onBoxSelectBegin: selection.beginBoxSelect,
              onBoxSelectUpdate: selection.updateBoxSelect,
              child: ListView.builder(
                controller: scroll,
                itemCount: count,
                itemExtent: 100,
                itemBuilder: (BuildContext _, int i) => Align(
                  alignment: Alignment.topLeft,
                  child: SelectionSlotTarget(
                    slot: SelectionSlot.loose('card-$i'),
                    child: const SizedBox(
                      width: 200,
                      height: 80,
                      child: ColoredBox(color: Colors.blue),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Set<String> cards(int first, int last) => <String>{
      for (int i = first; i <= last; i++) 'card-$i',
    };

    Future<void> wheel(WidgetTester tester, Offset at, double dy) async {
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: Offset(0, dy)),
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets('滚轮滚动后已框住的不掉，新滚进来的被框住，滚回去退选', (WidgetTester tester) async {
      await pumpList(tester);
      const Offset pointer = Offset(100, 250);
      final TestGesture gesture = await tester.startGesture(
        const Offset(400, 110),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(pointer);
      await tester.pump();
      expect(selection.looseKeys, cards(1, 2));

      // 鼠标不动，只滚滚轮：滚过好几屏，起手那几张已被列表回收。
      for (int i = 0; i < 6; i++) {
        await wheel(tester, pointer, 300);
      }
      expect(scroll.offset, 1800);
      expect(selection.looseKeys, cards(1, 20));

      // 鼠标再动一下也不掉。
      await gesture.moveTo(const Offset(100, 260));
      await tester.pump();
      expect(selection.looseKeys, cards(1, 20));

      // 往回滚：框缩短，离开框的退选。
      for (int i = 0; i < 5; i++) {
        await wheel(tester, pointer, -300);
      }
      expect(selection.looseKeys, cards(1, 5));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(selection.looseKeys, cards(1, 5));
      expect(selection.isRangeDragging, isFalse);
    });

    testWidgets('滚动与鼠标移动落在同一帧里也不错位', (WidgetTester tester) async {
      await pumpList(tester);
      final TestGesture gesture = await tester.startGesture(
        const Offset(400, 110),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(const Offset(100, 250));
      await tester.pump();
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(100, 250),
          scrollDelta: Offset(0, 300),
        ),
      );
      // 列表还没重排，鼠标先动了。
      await gesture.moveTo(const Offset(100, 255));
      expect(selection.looseKeys, cards(1, 2));
      await tester.pump();
      await tester.pump();
      expect(selection.looseKeys, cards(1, 5));
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('框拖到底边，页面自动往下滚并接着框', (WidgetTester tester) async {
      await pumpList(tester);
      final TestGesture gesture = await tester.startGesture(
        const Offset(400, 110),
        kind: PointerDeviceKind.mouse,
      );
      // 已拖出列表底边：按贴着底边算。
      await gesture.moveTo(const Offset(100, 640));
      for (int i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scroll.offset, greaterThan(200));
      expect(selection.looseKeys, containsAll(cards(1, 7)));
      await gesture.up();
      await tester.pumpAndSettle();
      final double stopped = scroll.offset;
      await tester.pump(const Duration(seconds: 1));
      expect(scroll.offset, stopped, reason: '松手后不再滚');
    });

    testWidgets('长按扫选拖到底边自动滚动，区间接到指针下的卡', (WidgetTester tester) async {
      await pumpList(tester);
      final TestGesture gesture = await tester.startGesture(
        const Offset(100, 140),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(selection.looseKeys, cards(1, 1));
      await gesture.moveTo(const Offset(100, 590));
      for (int i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scroll.offset, greaterThan(200));
      expect(selection.looseKeys, containsAll(cards(1, 7)));
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('修饰键判定', () {
    testWidgets('按住 Shift 时点击 = 区间扩选，否则普通切换', (WidgetTester tester) async {
      expect(selectionTapKind(), SelectionTapKind.toggle);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      expect(selectionTapKind(), SelectionTapKind.extend);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(selectionTapKind(), SelectionTapKind.toggle);
    });

    testWidgets('Windows/Linux 用 Ctrl 进多选，⌘ 不算', (WidgetTester tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Builder(
            builder: (BuildContext context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      );

      expect(selectionEntryModifierPressed(ctx), isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      expect(selectionEntryModifierPressed(ctx), isTrue);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      expect(selectionEntryModifierPressed(ctx), isFalse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    });

    testWidgets('macOS 用 ⌘ 进多选，Ctrl 不算', (WidgetTester tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.macOS),
          home: Builder(
            builder: (BuildContext context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      expect(selectionEntryModifierPressed(ctx), isTrue);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      expect(selectionEntryModifierPressed(ctx), isFalse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    });

    testWidgets('Android/iOS/Fuchsia 外接键盘修饰键也不能绕过明确选择入口', (
      WidgetTester tester,
    ) async {
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.fuchsia,
      ]) {
        late BuildContext ctx;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Builder(
              builder: (BuildContext context) {
                ctx = context;
                return const SizedBox();
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final LogicalKeyboardKey key in <LogicalKeyboardKey>[
          LogicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.metaLeft,
        ]) {
          await tester.sendKeyDownEvent(key);
          expect(
            selectionEntryModifierPressed(ctx),
            isFalse,
            reason: '$platform + $key 必须先点明确的「选择」入口',
          );
          await tester.sendKeyUpEvent(key);
        }
      }
    });
  });

  group('进/退多选态不重建子树（滚动位置守卫）', () {
    /// 一条长列表包在 [SelectionDragArea] 里；[enabled] 由外部 setState 翻转，
    /// 模拟用户点工具栏进/退多选。
    Widget buildScrollHarness({
      required ValueNotifier<bool> enabled,
      required ScrollController scrollController,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: enabled,
            builder: (BuildContext context, bool on, Widget? _) {
              return SelectionDragArea(
                enabled: on,
                onDragBegin: (SelectionSlot _) {},
                onDragUpdate: (SelectionSlot _) {},
                onDragEnd: () {},
                child: ListView.builder(
                  controller: scrollController,
                  itemCount: 200,
                  itemBuilder: (BuildContext _, int i) =>
                      SizedBox(height: 50, child: Text('item $i')),
                ),
              );
            },
          ),
        ),
      );
    }

    // 用户正翻到列表中段，点「选择」进多选——不该被弹回顶部。旧实现在
    // `!enabled` 时 early-return `child`，翻转 enabled 会让这一层的子 widget
    // runtimeType 从 GestureDetector 变成业务子树（或反过来），Element 无法复用，
    // 整棵 body 连同 Scrollable 一起重建，滚动位置归零（两个库页都没有
    // PageStorageKey / 外挂 ScrollController 兜底）。
    testWidgets('进多选（false→true）保持滚动位置', (WidgetTester tester) async {
      final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
      addTearDown(enabled.dispose);
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      await tester.pumpWidget(
        buildScrollHarness(
          enabled: enabled,
          scrollController: scrollController,
        ),
      );

      final ScrollableState before = tester.state(find.byType(Scrollable));
      before.position.jumpTo(2000);
      await tester.pump();
      expect(before.position.pixels, 2000);

      enabled.value = true;
      await tester.pump();

      final ScrollableState after = tester.state(find.byType(Scrollable));
      // 同一个 State 实例 = Element 被复用 = 子树没被重建。
      expect(
        identical(after, before),
        isTrue,
        reason: 'SelectionDragArea 翻转 enabled 时重建了子树',
      );
      expect(after.position.pixels, 2000, reason: '进多选把列表滚回了顶部');
    });

    // 反方向同样要守：批量操作落库后自动退出多选，也不该把用户弹回顶部。
    testWidgets('退出多选（true→false）保持滚动位置', (WidgetTester tester) async {
      final ValueNotifier<bool> enabled = ValueNotifier<bool>(true);
      addTearDown(enabled.dispose);
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      await tester.pumpWidget(
        buildScrollHarness(
          enabled: enabled,
          scrollController: scrollController,
        ),
      );

      final ScrollableState before = tester.state(find.byType(Scrollable));
      before.position.jumpTo(1500);
      await tester.pump();
      expect(before.position.pixels, 1500);

      enabled.value = false;
      await tester.pump();

      final ScrollableState after = tester.state(find.byType(Scrollable));
      expect(
        identical(after, before),
        isTrue,
        reason: 'SelectionDragArea 翻转 enabled 时重建了子树',
      );
      expect(after.position.pixels, 1500, reason: '退出多选把列表滚回了顶部');
    });

    // 恒建 GestureDetector 之后，未点「选择」时必须仍然完全不接管长按——否则
    // 触屏卡片的上下文菜单会被祖先扫选识别器抢走。
    testWidgets('未进入选择态时常驻 GestureDetector 不接管长按', (WidgetTester tester) async {
      final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
      addTearDown(enabled.dispose);
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      await tester.pumpWidget(
        buildScrollHarness(
          enabled: enabled,
          scrollController: scrollController,
        ),
      );

      // 长按后拖动：非多选态下这一串必须仍然被 Scrollable 当成普通拖动消费，
      // 而不是被 SelectionDragArea 截走。
      final TestGesture gesture = await tester.startGesture(
        const Offset(200, 300),
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, -200));
      await tester.pump();
      await gesture.up();
      await tester.pump();

      final ScrollableState state = tester.state(find.byType(Scrollable));
      expect(
        state.position.pixels,
        greaterThan(0),
        reason: '非多选态的长按后拖动应当仍然滚动列表',
      );
    });
  });
}
