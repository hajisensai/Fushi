import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// 跨章两条回归（用户反馈 qMRtA75fhO）：
///
/// - BUG-3221：换章装载期间多滑的几下，新章装好后被逐页消费（「加载完后它还真给
///   往后翻几页」）。
/// - BUG-3222：翻回上一章时先闪一下上一章开头，再跳到末尾。
void main() {
  final String source = File(
    'lib/src/media/manga/reader/manga_fushi_page.dart',
  ).readAsStringSync();
  // 翻页队列 / 换章归 MangaReaderNavigator（L4 第三轮 2/2）。
  final String navSource = File(
    'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
  ).readAsStringSync();
  final String loaderSource = File(
    'lib/src/media/manga/reader/page/manga_chapter_loader.dart',
  ).readAsStringSync();

  String body(String signature, String nextSignature) {
    final int start = navSource.indexOf(signature);
    expect(start, greaterThanOrEqualTo(0), reason: signature);
    final int end = navSource.indexOf(nextSignature, start);
    expect(end, greaterThan(start), reason: nextSignature);
    return navSource.substring(start, end);
  }

  group('BUG-3221 换章期间的翻页输入', () {
    test('换章开始时清空队列：撞到章尾之前攒下的步数不会在新章上继续消费', () async {
      final MangaTurnQueue queue = MangaTurnQueue();
      final Completer<void> chapterLoaded = Completer<void>();
      final List<int> applied = <int>[];
      bool switching = false;
      bool canApply() => !switching;

      // 第一步撞到章尾 → 换章：与生产一致，先置 switching、清队列，再 await 装载。
      Future<void> applyStep(int step) async {
        applied.add(step);
        if (applied.length == 1) {
          switching = true;
          queue.clear();
          await chapterLoaded.future;
          switching = false;
        }
      }

      final Future<void> first = queue.enqueue(
        1,
        maxMagnitude: 100,
        canApply: canApply,
        applyStep: applyStep,
      );
      await Future<void>.delayed(Duration.zero);
      expect(applied, <int>[1]);
      // 换章装载期间用户嫌卡又滑了三下：生产里 _onMangaTurn 在 _switchingChapter
      // 时直接 return，不进队列（这里不 enqueue 就是那条早退）。
      chapterLoaded.complete();
      await first;
      expect(applied, <int>[1], reason: '新章装好后不得自己往后翻');
      expect(queue.pendingDelta, 0);
    });

    test('长按攒下的步数撞到章尾：换章后剩余步数被丢弃', () async {
      final MangaTurnQueue queue = MangaTurnQueue();
      final Completer<void> stepInFlight = Completer<void>();
      final Completer<void> chapterLoaded = Completer<void>();
      final List<int> applied = <int>[];
      bool switching = false;

      // 第一步在飞（翻页 / 窗口装载）时长按又攒了 4 步；第一步随后撞到章尾换章。
      Future<void> applyStep(int step) async {
        applied.add(step);
        if (applied.length == 1) {
          await stepInFlight.future;
          switching = true;
          queue.clear();
          await chapterLoaded.future;
          switching = false;
        }
      }

      final Future<void> first = queue.enqueue(
        1,
        maxMagnitude: 100,
        canApply: () => !switching,
        applyStep: applyStep,
      );
      for (int i = 0; i < 4; i++) {
        unawaited(
          queue.enqueue(
            1,
            maxMagnitude: 100,
            canApply: () => !switching,
            applyStep: applyStep,
          ),
        );
      }
      expect(queue.pendingDelta, 4);
      stepInFlight.complete();
      await Future<void>.delayed(Duration.zero);
      chapterLoaded.complete();
      await first;
      await Future<void>.delayed(Duration.zero);
      expect(applied, <int>[1], reason: '攒下的步数属于旧章，换章时丢弃');
    });

    test('接线：turn 换章中早退；switchToChapter 置位后立刻清队列', () {
      final String turn = body(
        'Future<void> turn(String dir) async {',
        'Future<void> _applyTurnStep(int delta) async {',
      );
      final int guard = turn.indexOf('if (_switchingChapter) return;');
      expect(guard, greaterThanOrEqualTo(0));
      expect(turn.indexOf('_turnQueue.enqueue('), greaterThan(guard));

      final String switchBody = body(
        'Future<void> switchToChapter(',
        'Future<void> goToAdjacentChapter(',
      );
      final int flag = switchBody.indexOf('_switchingChapter = true;');
      final int clear = switchBody.indexOf('_turnQueue.clear();');
      expect(flag, greaterThanOrEqualTo(0));
      expect(clear, greaterThan(flag));
    });

    test('换章装载中有可见的加载指示（接线）', () {
      // 界面层拆到 MangaReaderChromeLayer（L4 第 6 批），加载指示在那里画。
      final String layer = File(
        'lib/src/media/manga/reader/page/manga_reader_chrome_layer.dart',
      ).readAsStringSync();
      expect(
        source,
        contains('Positioned.fill(child: MangaReaderChromeLayer(host: this))'),
      );
      expect(
        layer,
        contains('Positioned.fill(child: _buildChapterSwitchingOverlay())'),
      );
      expect(layer, contains('visible: host.chromeHostSwitchingChapter,'));
      expect(
        source,
        contains(
          'bool get chromeHostSwitchingChapter => _nav.switchingChapter;',
        ),
      );
    });

    test('章末不再弹「下一章」卡片', () {
      expect(source, isNot(contains('MangaChapterEndCard')));
      expect(source, isNot(contains('manga_chapter_end_card')));
    });
  });

  group('BUG-3222 翻回上一章直接落在末页', () {
    test('换章往回翻：末页作为装载起始页传下去，装好后不再二次跳页', () {
      final String switchBody = body(
        'Future<void> switchToChapter(',
        'Future<void> goToAdjacentChapter(',
      );
      expect(
        switchBody,
        isNot(contains('jumpToPage(')),
        reason: '「先按第 0 页装好再跳末页」就是那一下闪回',
      );
      // 书签跳章（PR #2485）加了显式起始页：点名了页码时以它为准，没点名时
      // 「往回翻落末页」照旧原样传下去。
      expect(
        switchBody,
        contains('landOnLastPage: initialPage == null && landOnLastPage,'),
      );
      expect(switchBody, contains('explicitInitialPage: initialPage,'));

      final int openStart = loaderSource.indexOf(
        'Future<void> openShelfChapter({',
      );
      expect(openStart, greaterThanOrEqualTo(0));
      final String open = loaderSource.substring(
        openStart,
        loaderSource.indexOf('Future<bool> _openStreamingChapter({', openStart),
      );
      expect(open, contains('landOnLastPage ? kMangaLandOnLastPage : 0'));
      expect(loaderSource, contains('clampMangaChapterStart('));
      expect(loaderSource, contains('restoredPage = landing.page;'));
      expect(
        loaderSource,
        contains('final int landing = start.page.clamp(0, pages.length - 1);'),
      );
      expect(
        clampMangaChapterStart(
          mangaPageStart(kMangaLandOnLastPage),
          pageCount: 42,
          continuous: true,
        ),
        mangaPageStart(41),
      );
      expect(kMangaLandOnLastPage.clamp(0, 41), 41);
    });

    String doc({required String direction, required int current}) =>
        mangaWindowDocument(
          <MokuroImage>[
            for (int i = 0; i < 6; i++)
              const MokuroImage(
                url: 'p.png',
                size: MokuroSize(1000, 1414),
                blocks: <MokuroBlock>[],
              ),
          ],
          <String>[for (int i = 0; i < 6; i++) 'p$i.png'],
          mode: MangaReadingMode.spread,
          spreadDirection: direction,
          inlineSelectionJs: '',
          pageSpreadIndices: <int>[0, 1, 2, 3, 4, 5],
          currentSpread: current,
        );

    test('首帧就停在落点跨页：strip 的初始 transform 写在文档里，不等脚本重投影', () {
      // LTR：DOM 正序，末跨页（5）在第 5 个槽位。此前首帧是 transform:none，
      // 屏上是 DOM 最左的跨页 0——即上一章的开头。
      expect(
        doc(direction: 'ltr', current: 5),
        contains('<div id="manga-root" style="transform:translateX(-500vw)">'),
      );
      // RTL：DOM 倒序，末跨页在槽位 0。
      expect(
        doc(direction: 'rtl', current: 5),
        contains('<div id="manga-root" style="transform:translateX(-0vw)">'),
      );
      expect(
        doc(direction: 'rtl', current: 0),
        contains('<div id="manga-root" style="transform:translateX(-500vw)">'),
      );
    });

    test('落在末页时第 0 页的图不抢先加载（不会被画出来，也不占首屏带宽）', () {
      final String d = doc(direction: 'ltr', current: 5);
      final RegExp page0 = RegExp(
        r'data-page="0"[^>]*>.*?<img [^>]*loading="(\w+)"',
      );
      final RegExp page5 = RegExp(
        r'data-page="5"[^>]*>.*?<img [^>]*loading="(\w+)"',
      );
      expect(page0.firstMatch(d)!.group(1), 'lazy');
      expect(page5.firstMatch(d)!.group(1), 'eager');
    });
  });

  group('BUG-3219 横滑松手的答复要等进行中的 drain', () {
    test('连滑：第二下 enqueue 立即返回，whenIdle 等到它排进去的那一步真正翻完', () async {
      final MangaTurnQueue queue = MangaTurnQueue();
      final Completer<void> firstStep = Completer<void>();
      final List<int> applied = <int>[];
      Future<void> applyStep(int step) async {
        applied.add(step);
        if (applied.length == 1) await firstStep.future;
      }

      final Future<void> first = queue.enqueue(
        1,
        maxMagnitude: 100,
        canApply: () => true,
        applyStep: applyStep,
      );
      await Future<void>.delayed(Duration.zero);
      // 第一下还在飞：第二下 enqueue 撞上进行中的 drain，立刻返回。
      bool secondAnswered = false;
      final Future<void> second = queue
          .enqueue(
            1,
            maxMagnitude: 100,
            canApply: () => true,
            applyStep: applyStep,
          )
          .then((void _) => queue.whenIdle)
          .then((void _) => secondAnswered = true);
      await Future<void>.delayed(Duration.zero);
      expect(applied, <int>[1]);
      expect(
        secondAnswered,
        isFalse,
        reason: '第二下排进去的步数还没翻，JS 此刻收到答复就会先回弹再被翻过去',
      );
      firstStep.complete();
      await first;
      await second;
      expect(applied, <int>[1, 1]);
      expect(secondAnswered, isTrue);
    });

    test('没在 drain 时 whenIdle 立即完成', () async {
      await expectLater(MangaTurnQueue().whenIdle, completes);
    });

    test('生产接线：onMangaTurn 处理器答复前等 whenIdle', () {
      // 页内 JS 消息归 MangaWebViewBridge（L4 第三轮），whenIdle 经宿主口取。
      final String bridge = File(
        'lib/src/media/manga/reader/page/manga_webview_bridge.dart',
      ).readAsStringSync();
      expect(bridge, contains('.then((void _) => _host.webViewHostTurnsIdle)'));
      expect(
        source,
        contains('Future<void> get webViewHostTurnsIdle => _nav.turnsIdle;'),
      );
    });
  });
}
