// 漫画章节导航错误边界（guardMangaChapterNavigation）的两条收尾契约（BUG-5729 审查）：
// - 翻页撞章边界失败时清空翻页队列，长按攒下的步数不再一步一步撞同一个失败；
// - 下载表每变一次就重试装载的入口，同一章同一种失败只提示一次；这一章装上过就重新计。
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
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
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync(),
      'Future<void> _onReachedChapterEdge(int delta)',
    );
    expect(body, contains('guardMangaChapterNavigation('));
    expect(body, contains('onFailure: _turnQueue.clear'));
  });

  testWidgets('重复触发的入口：同一章同一种失败只提示一次，换一章再提示', (WidgetTester tester) async {
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navigator;
    addTearDown(FushiToast.debugReset);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const SizedBox()),
    );
    final MangaNavigationNoticeOnce notice = MangaNavigationNoticeOnce();

    Future<void> attempt(String chapterKey) => guardMangaChapterNavigation(
      'reloadArrivedChapter',
      () async => throw OnlineMangaChapterNotListed(chapterKey),
      mounted: () => true,
      notice: notice,
      noticeScope: chapterKey,
    );

    Future<void> dismiss() async {
      FushiToast.debugReset();
      await tester.pumpAndSettle();
    }

    await attempt('/c/1');
    await tester.pump();
    expect(find.text(t.manga_reader_chapter_not_listed), findsOneWidget);
    await dismiss();

    // 下载表又变了一次，同一章同一种失败：不再提示。
    await attempt('/c/1');
    await tester.pump();
    expect(find.text(t.manga_reader_chapter_not_listed), findsNothing);

    // 换到另一章：照常提示。
    await attempt('/c/2');
    await tester.pump();
    expect(find.text(t.manga_reader_chapter_not_listed), findsOneWidget);
    await dismiss();

    // /c/1 装上过一次（页面在装载成功后 forget）：之后再失败照常提示。
    notice.forget('/c/1');
    await attempt('/c/1');
    await tester.pump();
    expect(find.text(t.manga_reader_chapter_not_listed), findsOneWidget);
    await dismiss();
  });

  test('页面的自动装载在这一章装上后清掉它的失败记录', () {
    final String body = methodBody(
      File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync(),
      'Future<void> _reloadIfCurrentChapterArrivedUnguarded()',
    );
    final int open = body.indexOf('_openShelfChapter(');
    final int forget = body.indexOf('_arrivedReloadNotice.forget(chapterKey)');
    expect(open, greaterThanOrEqualTo(0));
    expect(forget, greaterThan(open), reason: '装载成功之后才清');
  });
}
