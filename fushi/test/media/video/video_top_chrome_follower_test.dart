import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_top_chrome_follower.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_card.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_stack.dart';
import 'package:fushi/src/utils/misc/notice_placement.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:material_ui/material_ui.dart';

const Duration _fade = Duration(milliseconds: 150);
const Offset _picture = Offset(500, 300);
final Finder _undo = find.byKey(const ValueKey<String>('mine-notice-action'));

/// 用与 media_kit 桌面控制条相同的 MouseRegion 进出语义，不启动解码器。
/// 顶栏避让、命中、过渡、制卡队列和撤销按钮都用生产组件。
class _VideoSurface {
  final ValueNotifier<bool> visible = ValueNotifier<bool>(false);
  final MineNoticeController notices = MineNoticeController();
  int holds = 0;
  int exits = 0;
  int undos = 0;
  int pictureDowns = 0;

  void show() {
    notices.show(
      MineNotice(
        status: MineToastStatus.added,
        term: '雪',
        reading: 'ゆき',
        message: '日语',
        action: MineNoticeAction(label: '撤销', onPressed: () => undos++),
      ),
    );
  }

  VoidCallback holdControls() {
    holds++;
    visible.value = true;
    return () => holds--;
  }

  Widget _overlay(BuildContext context, double presence) {
    final double top = noticeTopOffset(
      fallback: kNoticeChromeGap,
      obstacles: <NoticeObstacle>[
        (
          edge: NoticeObstacleEdge.top,
          rect: const Rect.fromLTWH(0, 0, 1, 48),
          presence: presence,
        ),
      ],
      laneLeft: 0,
      laneRight: 1,
      gap: 8,
    );
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: EdgeInsets.only(left: 16, right: 16, top: top),
        child: FushiMineNoticeStack(
          controller: notices,
          anchor: MineNoticeStackAnchor.top,
          compact: true,
          maxWidth: 360,
        ),
      ),
    );
  }

  Future<TestGesture> mount(WidgetTester tester, {bool hidden = false}) async {
    addTearDown(notices.dispose);
    addTearDown(visible.dispose);
    show();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        home: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              MouseRegion(
                onEnter: (_) => visible.value = true,
                onExit: (_) {
                  exits++;
                  if (holds == 0) visible.value = false;
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (_) => pictureDowns++,
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: visible,
                builder: (BuildContext context, bool shown, Widget? _) =>
                    VideoTopChromeFollower(
                      visible: shown,
                      duration: _fade,
                      holdControls: holdControls,
                      builder: _overlay,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: _picture);
    addTearDown(mouse.removePointer);
    await tester.pump();
    await tester.pump(_fade);
    if (hidden) {
      visible.value = false;
      await tester.pump();
      await tester.pump(_fade);
    }
    return mouse;
  }
}

void main() {
  testWidgets('鼠标从画面移到撤销后停住，位置不动、不再反复交还命中；撤销后下一张照常计时', (
    WidgetTester tester,
  ) async {
    final _VideoSurface surface = _VideoSurface();
    final TestGesture mouse = await surface.mount(tester);
    final Rect button = tester.getRect(_undo);
    final Offset point = button.center;
    await mouse.moveTo(point);
    await tester.pump();
    for (int i = 0; i < 32; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(_undo), button, reason: '第 $i 帧');
    }
    expect(surface.exits, 1, reason: '只在首次命中气泡时离开下层一次');
    expect(surface.holds, 1);
    expect(surface.visible.value, isTrue);
    expect(surface.notices.paused, isTrue);
    await tester.pump(kMineNoticeActionVisibleFor);
    expect(_undo.hitTestable(), findsOneWidget);

    await mouse.down(point);
    await mouse.up();
    await tester.pump();
    expect(surface.undos, 1);
    expect(surface.pictureDowns, 0, reason: '不能穿透到播放区');
    expect(surface.holds, 0);
    expect(surface.notices.paused, isFalse);
    await mouse.moveTo(_picture);
    surface.show();
    await tester.pump();
    await tester.pump(kMineNoticeActionVisibleFor);
    expect(surface.notices.isEmpty, isTrue);
    await mouse.down(point);
    await mouse.up();
    expect(surface.pictureDowns, 1, reason: '空白处仍归播放区');
  });

  testWidgets('过渡途中移入，锁定实际命中的那一帧，离开后接着过渡并恢复计时', (WidgetTester tester) async {
    final _VideoSurface surface = _VideoSurface();
    final TestGesture mouse = await surface.mount(tester, hidden: true);
    final double hiddenTop = tester.getTopLeft(_undo).dy;
    surface.visible.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final Rect moving = tester.getRect(_undo);
    expect(moving.top, greaterThan(hiddenTop));
    await mouse.moveTo(moving.center);
    await tester.pump();
    await tester.pump(_fade);
    expect(tester.getRect(_undo), moving);
    await mouse.moveTo(_picture);
    await tester.pump();
    await tester.pump(_fade);
    expect(tester.getTopLeft(_undo).dy, greaterThan(moving.top));
    expect(surface.holds, 0);
    expect(surface.notices.paused, isFalse);
    await tester.pump(kMineNoticeActionVisibleFor);
    expect(surface.notices.isEmpty, isTrue);
  });

  testWidgets('已收起的顶栏不因命中气泡而被唤醒', (WidgetTester tester) async {
    final _VideoSurface surface = _VideoSurface();
    final TestGesture mouse = await surface.mount(tester, hidden: true);
    final Rect button = tester.getRect(_undo);
    await mouse.moveTo(button.center);
    await tester.pump();
    await tester.pump(_fade);
    expect(surface.holds, 0);
    expect(surface.visible.value, isFalse);
    expect(surface.notices.paused, isTrue);
    expect(tester.getRect(_undo), button);
    await mouse.moveTo(_picture);
    await tester.pump();
    surface.notices.clear();
    await tester.pump();
  });

  testWidgets('悬停中卸载整个浮层也释放按住', (WidgetTester tester) async {
    final _VideoSurface surface = _VideoSurface();
    final TestGesture mouse = await surface.mount(tester);
    await mouse.moveTo(tester.getCenter(_undo));
    await tester.pump();
    expect(surface.holds, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(surface.holds, 0);
    expect(surface.notices.paused, isFalse);
    await tester.pump(kMineNoticeActionVisibleFor);
    expect(surface.notices.isEmpty, isTrue);
  });
}
