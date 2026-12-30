// BUG-5897：Windows 上滚滚轮时指针不动、内容在它底下走，经过指针的每一张卡 /
// 每一行都收到一对 enter / exit。悬停反馈（卡片抬升、音乐曲目行铺色 + 封面抬起
// 偏转）在滚动期间必须压住，且压住期间**不重建**：旧实现指针底下那张卡逐帧整卡
// 重建，曲目行逐行起铺色 / 抬起 / 偏转缓动，音乐页滚动掉帧。
//
// 判据是重建次数（debugOnRebuildDirtyWidget 数被 setState 弄脏的 element）与
// 每一帧屏上的悬停外观，不是耗时：耗时在测试环境里不可比。
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart' as widgets show debugOnRebuildDirtyWidget;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/music/music_track_row_surface.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_scroll_motion.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';
import 'package:material_ui/material_ui.dart';

/// 与生产同形：滚轮补间由根部 [SmoothWheelScrollScope] 给，Scaffold 提供
/// [ScrollNotificationObserver]。
Widget _app(Widget body) => MaterialApp(
  theme: ThemeData(useMaterial3: true),
  builder: (BuildContext context, Widget? child) =>
      SmoothWheelScrollScope(child: child!),
  home: Scaffold(body: body),
);

/// 让桌面粗滚轮补间生效的视口（200% 缩放，一档 50 逻辑 px = 100 物理 px）。
void _desktopView(WidgetTester tester) {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(1600, 1400);
  addTearDown(tester.view.reset);
}

/// 一直转滚轮：每 4 帧拨一档，共 [notches] 档；每帧之后跑 [eachFrame]。
Future<void> _spinWheel(
  WidgetTester tester,
  TestPointer wheel, {
  required int notches,
  required void Function(int frame) eachFrame,
}) async {
  for (int frame = 0; frame < notches * 4; frame++) {
    if (frame % 4 == 0) {
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, 50)));
    }
    await tester.pump(const Duration(milliseconds: 16));
    eachFrame(frame);
  }
}

/// 数已挂在树上的 element 被弄脏后的重建（按 widget 类型）；新挂上的 element
/// 首次 build 不算（滚进视口的新行本来就要建）。[_RebuildCounter.reset] 时把当时
/// 树上已有的 element 记为「旧的」。
class _RebuildCounter {
  _RebuildCounter(this.tester) {
    widgets.debugOnRebuildDirtyWidget = _onRebuild;
    addTearDown(stop);
    reset();
  }

  final WidgetTester tester;
  final Set<Element> _known = Set<Element>.identity();
  final Map<Type, int> counts = <Type, int>{};

  void reset() {
    counts.clear();
    _known.clear();
    void visit(Element e) {
      _known.add(e);
      e.visitChildren(visit);
    }

    tester.binding.rootElement?.visitChildren(visit);
  }

  void stop() => widgets.debugOnRebuildDirtyWidget = null;

  void _onRebuild(Element e, bool _) {
    if (!_known.add(e) && e.dirty) {
      final Type type = e.widget.runtimeType;
      counts[type] = (counts[type] ?? 0) + 1;
    }
  }
}

/// 曲目行此刻铺了色块底（悬停 / 焦点 / 按下 / 正在播放）的行标题。
List<String> _tintedRows(WidgetTester tester) => <String>[
  for (final Element row in find.byType(MusicTrackRowSurface).evaluate())
    if (_rowFill(tester, row) != Colors.transparent)
      (row.widget as MusicTrackRowSurface).title,
];

Color? _rowFill(WidgetTester tester, Element row) {
  final AnimatedContainer strip = tester.widget<AnimatedContainer>(
    find
        .descendant(
          of: find.byElementPredicate((Element e) => identical(e, row)),
          matching: find.byType(AnimatedContainer),
        )
        .first,
  );
  return (strip.decoration as ShapeDecoration?)?.color;
}

void main() {
  for (final bool cancel in <bool>[false, true]) {
    testWidgets('按住曲目时行被移除，迟到的指针事件不再刷新旧行 cancel=$cancel', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          Center(
            child: MusicTrackRowSurface(
              title: 'Song',
              subtitle: 'Singer',
              durationText: '3:05',
              onTap: () {},
            ),
          ),
        ),
      );
      final TestGesture finger = await tester.startGesture(
        tester.getCenter(find.byType(MusicTrackRowSurface)),
      );
      await tester.pump();
      expect(_tintedRows(tester), ['Song']);
      await tester.pumpWidget(_app(const SizedBox.shrink()));
      if (cancel) {
        await finger.cancel();
      } else {
        await finger.up();
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('音乐曲目行：滚轮滚动全程不铺色、不重建；停稳后指针底下那行铺色', (WidgetTester tester) async {
    _desktopView(tester);
    await tester.pumpWidget(
      _app(
        ListView.builder(
          itemCount: 200,
          itemBuilder: (BuildContext context, int i) => MusicTrackRowSurface(
            key: ValueKey<int>(i),
            title: 'Song $i',
            subtitle: 'Singer',
            durationText: '3:05',
            onTap: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Offset pointerAt = tester.getCenter(find.byType(Scaffold));
    final TestPointer wheel = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(wheel.hover(pointerAt));
    await tester.pumpAndSettle();
    expect(_tintedRows(tester), hasLength(1), reason: '前置：悬停的那一行铺色');

    final ScrollableState scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable),
    );
    final _RebuildCounter counter = _RebuildCounter(tester);
    final Map<Type, int> rebuilds = counter.counts;
    await _spinWheel(
      tester,
      wheel,
      notches: 14,
      eachFrame: (int frame) {
        // 起步那一帧悬停那行落色（一次重建 + 一段淡出缓动）；淡出走完之后才开始
        // 数，窗口内（约 40 帧、10 行经过指针）一次都不许重建。
        if (frame == 15) counter.reset();
        if (frame == 0) return;
        expect(
          _tintedRows(tester),
          isEmpty,
          reason: '第 $frame 帧：滚动中仍有行铺着悬停色块（铺色落在滚走 / 刚滚到的行上）',
        );
      },
    );
    counter.stop();

    expect(
      scrollable.position.pixels,
      greaterThan(300),
      reason: '视口没滚起来，本用例是空壳',
    );
    for (final Type type in <Type>[
      MusicTrackRowSurface,
      AnimatedContainer,
      RotationTransition,
    ]) {
      expect(
        rebuilds[type] ?? 0,
        0,
        reason:
            '滚动中 $type 被重建：每经过指针一行就整行重建、起铺色 / 抬起 / 偏转'
            '缓动（BUG-5897）。实际 $rebuilds',
      );
    }

    await tester.pumpAndSettle();
    final List<String> tinted = _tintedRows(tester);
    expect(tinted, hasLength(1), reason: '停稳后指针仍在某行上：压制只压视觉，不能吃掉悬停真值');
    final Element under = find
        .byType(MusicTrackRowSurface)
        .evaluate()
        .firstWhere((Element e) {
          final RenderBox box = e.renderObject! as RenderBox;
          return (box.localToGlobal(Offset.zero) & box.size).contains(
            pointerAt,
          );
        });
    expect(tinted.single, (under.widget as MusicTrackRowSurface).title);
  });

  testWidgets('卡片悬停抬升：滚轮滚动全程卡片 builder 不重跑；停稳后指针底下的卡抬起', (
    WidgetTester tester,
  ) async {
    _desktopView(tester);
    final Map<int, int> builds = <int, int>{};
    final Map<int, bool> lifted = <int, bool>{};
    await tester.pumpWidget(
      _app(
        ListView.builder(
          itemCount: 200,
          itemExtent: 90,
          itemBuilder: (BuildContext context, int i) => FushiHoverLift(
            key: ValueKey<int>(i),
            builder: (BuildContext context, bool hovering) {
              builds[i] = (builds[i] ?? 0) + 1;
              lifted[i] = hovering;
              return ColoredBox(
                color: const Color(0xFF335577),
                child: SizedBox(height: 80, child: Text('Card $i')),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Offset pointerAt = tester.getCenter(find.byType(Scaffold));
    final TestPointer wheel = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(wheel.hover(pointerAt));
    await tester.pumpAndSettle();
    expect(
      lifted.entries.where((MapEntry<int, bool> e) => e.value),
      hasLength(1),
      reason: '前置：悬停的卡抬起',
    );

    builds.clear();
    await _spinWheel(tester, wheel, notches: 10, eachFrame: (int _) {});
    final ScrollableState scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable),
    );
    expect(scrollable.position.pixels, greaterThan(300));

    // 起步那一帧原本悬停的卡落回一次；其余每张卡最多是滚进视口时的那一次建。
    final Map<int, int> extra = <int, int>{
      for (final MapEntry<int, int> e in builds.entries)
        if (e.value > 1) e.key: e.value,
    };
    expect(
      extra,
      isEmpty,
      reason:
          '滚动中卡片 builder 被反复重跑（指针底下的卡逐帧整卡重建 / 滚到指针'
          '底下的卡进出各重建一次，BUG-5897）',
    );
    expect(
      lifted.entries.where((MapEntry<int, bool> e) => e.value),
      isEmpty,
      reason: '滚动中不该有卡处于抬升态',
    );

    await tester.pumpAndSettle();
    final List<int> up = <int>[
      for (final MapEntry<int, bool> e in lifted.entries)
        if (e.value) e.key,
    ];
    expect(up, hasLength(1), reason: '停稳后指针底下的卡要重新抬起');
    expect(
      tester.getRect(find.byKey(ValueKey<int>(up.single))).contains(pointerAt),
      isTrue,
    );
  });

  testWidgets('FushiScrollMotion：位移一来立刻 moving，连续一帧没有位移才落回，只翻转两次', (
    WidgetTester tester,
  ) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    late BuildContext inside;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (BuildContext context) {
            inside = context;
            return ListView(
              controller: controller,
              children: const <Widget>[SizedBox(height: 5000)],
            );
          },
        ),
      ),
    );
    final FushiScrollMotion motion = FushiScrollMotion.maybeOf(inside)!;
    expect(identical(FushiScrollMotion.maybeOf(inside), motion), isTrue);
    int flips = 0;
    motion.addListener(() => flips++);
    expect(motion.moving, isFalse);

    for (int i = 0; i < 10; i++) {
      controller.jumpTo(controller.offset + 10);
      expect(motion.moving, isTrue);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(motion.moving, isTrue, reason: '最后一帧刚滚过，还没满一整帧静止');
    await tester.pump(const Duration(milliseconds: 16));
    expect(motion.moving, isFalse, reason: '一整帧没有位移就落回');
    expect(flips, 2, reason: '滚动全程只在起止各通知一次');
    await tester.pumpAndSettle();
    expect(motion.moving, isFalse);
    expect(flips, 2, reason: '落回之后不再自己翻转');
  });
}
