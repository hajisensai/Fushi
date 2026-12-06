// 漫画章节导航错误边界（guardMangaChapterNavigation）的两条收尾契约（BUG-5729 审查）：
// - 翻页撞章边界失败时清空翻页队列，长按攒下的步数不再一步一步撞同一个失败；
// - 下载表每变一次就重试装载的入口，同一章同一种失败只提示一次；这一章装上过就重新计。
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/source_guard.dart';

void main() {
  test('撞章边界失败：清空翻页队列，攒下的步数不再逐个撞同一个失败', () async {
    final MangaTurnQueue queue = MangaTurnQueue();
    final Completer<void> edgeRead = Completer<void>();
    int edgeAttempts = 0;

    // 与页面 [_onReachedChapterEdge] 同一种接法（下面的源码断言钉住页面确实这么接）。
    Future<void> applyStep(int step) => guardMangaChapterNavigation(
      'chapterEdge',
      () async {
        edgeAttempts++;
        await edgeRead.future;
        throw const OnlineMangaChapterNotListed('/chapter/gone');
      },
      mounted: () => false,
      onFailure: queue.clear,
    );

    final Future<void> drain = queue.enqueue(
      1,
      maxMagnitude: 10,
      canApply: () => true,
      applyStep: applyStep,
    );
    await Future<void>.delayed(Duration.zero);
    // 第一步正在读章边界时，长按又攒了 4 步。
    for (int i = 0; i < 4; i++) {
      unawaited(
        queue.enqueue(
          1,
          maxMagnitude: 10,
          canApply: () => true,
          applyStep: applyStep,
        ),
      );
    }
    expect(queue.pendingDelta, 4);

    edgeRead.complete();
    await drain;
    expect(edgeAttempts, 1, reason: '失败后攒下的步数被丢掉，不再一步一步撞同一个失败');
    expect(queue.pendingDelta, 0);
    expect(queue.isIdle, isTrue);
  });

  test('页面的章边界入口把清空翻页队列接在失败上', () {
    final String body = methodBody(
      File(
        'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
      ).readAsStringSync(),
      'Future<void> _onReachedChapterEdge(int delta)',
    );
    expect(body, contains('guardMangaChapterNavigation('));
    expect(body, contains('onFailure: _turnQueue.clear'));
  });

  testWidgets('重复触发的入口：同一章同一种失败只提示一次，换一章再提示；装上过一次就重新计', (
    WidgetTester tester,
  ) async {
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navigator;
    addTearDown(FushiToast.debugReset);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const SizedBox()),
    );
    final MangaNavigationNoticeOnce notice = MangaNavigationNoticeOnce();
    // 模拟页面的「本章未下载」态：装载成功才翻成 false。
    bool chapterNotDownloaded = true;

    // 与页面 _reloadIfCurrentChapterArrived 同一种接法（下面的源码断言钉住页面的 succeeded 判据）。
    Future<void> attempt(String chapterKey, {required bool loads}) =>
        guardMangaChapterNavigation(
          'reloadArrivedChapter',
          () async {
            if (!loads) throw OnlineMangaChapterNotListed(chapterKey);
            chapterNotDownloaded = false;
          },
          mounted: () => true,
          notice: notice,
          noticeScope: chapterKey,
          succeeded: () => !chapterNotDownloaded,
        );

    Future<void> dismiss() async {
      FushiToast.debugReset();
      await tester.pumpAndSettle();
    }

    Finder toast() => find.text(t.manga_reader_chapter_not_listed);

    await attempt('/c/1', loads: false);
    await tester.pump();
    expect(toast(), findsOneWidget);
    await dismiss();

    // 下载表又变了一次，同一章同一种失败：不再提示。
    await attempt('/c/1', loads: false);
    await tester.pump();
    expect(toast(), findsNothing);

    // 换到另一章：照常提示。
    await attempt('/c/2', loads: false);
    await tester.pump();
    expect(toast(), findsOneWidget);
    await dismiss();

    // /c/1 这次装上了；之后（比如源刷新后它又被移出章表）再失败照常提示。
    await attempt('/c/1', loads: true);
    chapterNotDownloaded = true;
    await attempt('/c/1', loads: false);
    await tester.pump();
    expect(toast(), findsOneWidget);
    await dismiss();
  });

  test('页面的自动装载按「已不是本章未下载态」判装上了', () {
    final String body = methodBody(
      File(
        'lib/src/media/manga/reader/page/manga_chapter_loader.dart',
      ).readAsStringSync(),
      'Future<void> _reloadIfCurrentChapterArrived()',
    );
    expect(body, contains('notice: _arrivedReloadNotice'));
    expect(
      body,
      contains(
        'succeeded: () =>\n'
        '        _host.loaderHostAlive && !_host.loaderHostChapterNotDownloaded,',
      ),
    );
  });
}
