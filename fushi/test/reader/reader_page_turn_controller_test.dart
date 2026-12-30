import 'package:transparent_image/transparent_image.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_page_turn_controller.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';

/// G6：阅读器 State 拆出的翻页输入与动画子域 [ReaderPageTurnController]，直接行为测试。
///
/// 页面怎么编排（`_paginate` / 跨章 / 截图 / 卷页手势）由阅读器页合并语料的源码守卫钉住
/// （`chapter_turn_queue_test` / `reader_mouse_paging_boundary_guard_static_test` 等）；
/// 这里钉对象自身的语义。
void main() {
  // curlSize 经 GlobalKey.currentContext 查渲染树，要有 binding。
  TestWidgetsFlutterBinding.ensureInitialized();

  int curlsCreated = 0;
  DateTime clock = DateTime(2026, 12, 5);

  ReaderPageTurnController controller() => ReaderPageTurnController(
    createCurl: () {
      curlsCreated++;
      throw StateError('卷页控制器不该在这些用例里被创建');
    },
    now: () => clock,
  );

  void elapse(int ms) => clock = clock.add(Duration(milliseconds: ms));

  setUp(() {
    curlsCreated = 0;
    clock = DateTime(2026, 12, 5);
  });

  group('TODO-737 翻页输入节流', () {
    test('throttleMs <= 0 恒放行且不占配额', () {
      final ReaderPageTurnController turn = controller();
      expect(turn.acceptPageTurnInput(0), isTrue);
      expect(turn.acceptPageTurnInput(0), isTrue);
      expect(
        turn.acceptPageTurnInput(450),
        isTrue,
        reason: '不节流的输入（键盘 / 重放）不 stamp，不吃掉滚轮的第一格',
      );
    });

    test('被接受的输入立即 stamp，窗口内的后续输入被丢弃', () {
      final ReaderPageTurnController turn = controller();
      expect(turn.acceptPageTurnInput(450), isTrue);
      elapse(200);
      expect(turn.acceptPageTurnInput(450), isFalse);
      elapse(260);
      expect(turn.acceptPageTurnInput(450), isTrue);
      expect(turn.acceptPageTurnInput(450), isFalse);
    });

    test('音量键句子导航的节流与翻页节流互不相干', () {
      final ReaderPageTurnController turn = controller();
      expect(turn.acceptPageTurnInput(100), isTrue);
      expect(turn.acceptVolumeSentenceStep(100), isTrue);
      expect(turn.acceptVolumeSentenceStep(100), isFalse);
      elapse(100);
      expect(turn.acceptVolumeSentenceStep(100), isTrue);
      expect(turn.acceptVolumeSentenceStep(0), isTrue);
    });
  });

  group('BUG-2424 在飞翻页意图', () {
    test('翻页导航保留积压意图，非翻页导航作废', () {
      final ReaderPageTurnController turn = controller();
      turn.enqueue(ReaderNavigationDirection.forward);
      turn.markPageTurnNavigation();
      turn.beginNavigation(
        fromChapter: 3,
        toChapter: 4,
        chapterFadeInEnabled: () => true,
      );
      expect(turn.takeQueued(), ReaderNavigationDirection.forward);
      expect(turn.takeQueued(), isNull);

      turn.enqueue(ReaderNavigationDirection.forward);
      turn.beginNavigation(
        fromChapter: 4,
        toChapter: 9,
        chapterFadeInEnabled: () => true,
      );
      expect(turn.takeQueued(), isNull, reason: '目录 / 书签跳转换了目的地');
    });

    test('「由翻页触发」消费一次即复位', () {
      final ReaderPageTurnController turn = controller();
      turn.markPageTurnNavigation();
      turn.beginNavigation(
        fromChapter: 1,
        toChapter: 2,
        chapterFadeInEnabled: () => true,
      );
      expect(turn.chapterFadeInPending, isTrue);
      expect(turn.takeEinkTurnPending(), isTrue);
      expect(turn.takeEinkTurnPending(), isFalse);
      turn.endChapterFadeIn();
      expect(turn.chapterFadeInPending, isFalse);

      turn.beginNavigation(
        fromChapter: 2,
        toChapter: 2,
        chapterFadeInEnabled: () => true,
      );
      expect(turn.chapterFadeInPending, isFalse, reason: '换字号重排不淡入');
      expect(turn.takeEinkTurnPending(), isFalse);
    });

    test('翻页跨章但效果不淡入时只计墨水屏页', () {
      final ReaderPageTurnController turn = controller();
      turn.markPageTurnNavigation();
      turn.beginNavigation(
        fromChapter: 1,
        toChapter: 2,
        chapterFadeInEnabled: () => false,
      );
      expect(turn.chapterFadeInPending, isFalse);
      expect(turn.takeEinkTurnPending(), isTrue);
    });

    test('淡入判据只在翻页触发的导航上求值', () {
      final ReaderPageTurnController turn = controller();
      int evaluated = 0;
      turn.beginNavigation(
        fromChapter: 1,
        toChapter: 2,
        chapterFadeInEnabled: () {
          evaluated++;
          return true;
        },
      );
      expect(evaluated, 0);
      turn.markPageTurnNavigation();
      turn.beginNavigation(
        fromChapter: 2,
        toChapter: 3,
        chapterFadeInEnabled: () {
          evaluated++;
          return true;
        },
      );
      expect(evaluated, 1);
    });

    test('重放闸不重入', () {
      final ReaderPageTurnController turn = controller();
      expect(turn.beginReplay(), isTrue);
      expect(turn.beginReplay(), isFalse);
      turn.endReplay();
      expect(turn.beginReplay(), isTrue);
    });
  });

  test('阅读方向：换章采样、同章重恢复不改、无缝换章采样并作废积压', () {
    final ReaderPageTurnController turn = controller();
    expect(turn.advanceDirection, 1);
    turn.beginNavigation(
      fromChapter: 5,
      toChapter: 4,
      chapterFadeInEnabled: () => false,
    );
    expect(turn.advanceDirection, -1);
    turn.beginNavigation(
      fromChapter: 4,
      toChapter: 4,
      chapterFadeInEnabled: () => false,
    );
    expect(turn.advanceDirection, -1);
    turn.enqueue(ReaderNavigationDirection.backward);
    turn.enterSeamlessSection(fromChapter: 4, toChapter: 5);
    expect(turn.advanceDirection, 1);
    expect(turn.takeQueued(), isNull);
  });

  test('翻页动画开关：首次只记录，之后变了才要热下发', () {
    final ReaderPageTurnController turn = controller();
    expect(turn.adoptPageTurnMotion(true), isFalse);
    expect(turn.adoptPageTurnMotion(true), isFalse);
    expect(turn.adoptPageTurnMotion(false), isTrue);
    expect(turn.adoptPageTurnMotion(false), isFalse);
  });

  test('BUG-2015 跨章快照的截图在途闸', () {
    final ReaderPageTurnController turn = controller();
    expect(turn.transitionSnapshot, isNull);
    expect(turn.beginSnapshotCapture(), isTrue);
    expect(turn.beginSnapshotCapture(), isFalse);
    turn.endSnapshotCapture();
    expect(turn.beginSnapshotCapture(), isTrue);
    turn.discardTransitionSnapshot();
    expect(turn.transitionSnapshot, isNull);
  });

  test('没有淡出时长：就绪即收尾，淡入旗与旧视口一起清掉', () {
    final ReaderPageTurnController turn = controller();
    turn.markPageTurnNavigation();
    turn.beginNavigation(
      fromChapter: 0,
      toChapter: 1,
      chapterFadeInEnabled: () => true,
    );
    turn.adoptTransitionSnapshot(MemoryImage(kTransparentImage));
    turn.finishChapterTransitionWithoutFade();
    expect(turn.chapterFadeInPending, isFalse);
    expect(turn.transitionSnapshot, isNull);
  });

  test('手柄 A：500ms 算长按，松开交出「已长按」并复位', () {
    fakeAsync((FakeAsync async) {
      final ReaderPageTurnController turn = controller();
      int longPresses = 0;
      expect(turn.gamepadAPressInFlight, isFalse);
      turn.beginGamepadAHold(() => longPresses++);
      expect(turn.gamepadAPressInFlight, isTrue);
      turn.beginGamepadAHold(() => longPresses += 100);
      async.elapse(const Duration(milliseconds: 499));
      expect(longPresses, 0);
      async.elapse(const Duration(milliseconds: 1));
      expect(longPresses, 1, reason: '重复 KeyDown 不重启计时');
      expect(turn.gamepadAPressInFlight, isTrue);
      expect(turn.endGamepadAHold(), isTrue);
      expect(turn.gamepadAPressInFlight, isFalse);

      turn.beginGamepadAHold(() => longPresses++);
      async.elapse(const Duration(milliseconds: 200));
      expect(turn.endGamepadAHold(), isFalse, reason: '短按');
      async.elapse(const Duration(milliseconds: 500));
      expect(longPresses, 1, reason: '松开取消计时');
    });
  });

  test('卷页控制器懒建：没用到卷页时 dispose 不创建它', () {
    final ReaderPageTurnController turn = controller();
    expect(turn.curlDrag, isNull);
    expect(turn.takeCurlDrag(), isNull);
    turn.cancelCurlDrag();
    turn.dispose();
    expect(curlsCreated, 0);
  });

  test('卷页覆盖层未布局时尺寸为零', () {
    final ReaderPageTurnController turn = controller();
    expect(turn.curlSize, Size.zero);
    expect(turn.curlOverlayKey, isNotNull);
  });
}
