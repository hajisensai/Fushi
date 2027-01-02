import 'package:flutter/gestures.dart'
    show PointerEnterEvent, PointerHoverEvent;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/page/manga_barrier_forwarder.dart';
import 'package:material_ui/material_ui.dart';

/// 只实现 `evaluateJavascript` 的假 WebView：记下脚本，按 [verdict] 回点按判定。
class _FakeWebView implements InAppWebViewController {
  _FakeWebView({this.verdict = 'miss'});

  final Object? verdict;
  final List<String> scripts = <String>[];

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    scripts.add(source);
    return verdict;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Host implements MangaBarrierHost {
  _Host({this.webView});

  InAppWebViewController? webView;
  bool lookupOnHover = false;
  bool modifierPressed = false;
  int clears = 0;

  @override
  bool get barrierHostAlive => true;

  @override
  InAppWebViewController? get barrierHostWebView => webView;

  @override
  bool get barrierHostLookupOnHover => lookupOnHover;

  @override
  bool get barrierHostHoverModifierPressed => modifierPressed;

  @override
  void barrierHostClearPopups() => clears++;
}

/// WebView 宿主子树放在 (100, 50) 起、200×200：全局 (130, 80) 换算成局部 (30, 30)。
Future<void> _mountHost(WidgetTester tester, MangaBarrierForwarder f) {
  return tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(left: 100, top: 50),
          child: SizedBox(key: f.hostKey, width: 200, height: 200),
        ),
      ),
    ),
  );
}

void main() {
  group('MangaBarrierForwarder.tap（BUG-2553）', () {
    testWidgets('全局坐标按 WebView 宿主 RenderBox 逆映后转发；命中新字不关栈', (
      WidgetTester tester,
    ) async {
      final _FakeWebView web = _FakeWebView(verdict: 'hit');
      final _Host host = _Host(webView: web);
      final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
      await _mountHost(tester, f);

      f.tap(const Offset(130, 80));
      await tester.pump();

      expect(web.scripts, hasLength(1));
      expect(web.scripts.single, contains('__mangaBarrierTapAt(30.0, 30.0)'));
      expect(host.clears, 0, reason: "'hit' 由覆盖层换词，不能关栈");
    });

    testWidgets("点空白（'miss'）/ 再点同一个字（'same'）关栈", (WidgetTester tester) async {
      for (final String verdict in <String>['miss', '"same"']) {
        final _Host host = _Host(webView: _FakeWebView(verdict: verdict));
        final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
        await _mountHost(tester, f);
        f.tap(const Offset(130, 80));
        await tester.pump();
        expect(host.clears, 1, reason: verdict);
      }
    });

    testWidgets('WebView 不在 / 宿主子树没挂上时退回默认关栈，不转发', (WidgetTester tester) async {
      final _Host noWeb = _Host();
      final MangaBarrierForwarder a = MangaBarrierForwarder(host: noWeb);
      await _mountHost(tester, a);
      a.tap(const Offset(130, 80));
      expect(noWeb.clears, 1);

      final _FakeWebView web = _FakeWebView(verdict: 'hit');
      final _Host unmounted = _Host(webView: web);
      MangaBarrierForwarder(host: unmounted).tap(const Offset(130, 80));
      expect(unmounted.clears, 1);
      expect(web.scripts, isEmpty);
    });
  });

  group('MangaBarrierForwarder.hover（Shift 悬停连查）', () {
    testWidgets('没开悬停查词也没按修饰键：不转发', (WidgetTester tester) async {
      final _FakeWebView web = _FakeWebView();
      final _Host host = _Host(webView: web);
      final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
      await _mountHost(tester, f);

      f.hover(const PointerHoverEvent(position: Offset(130, 80)));
      await tester.pump();
      expect(web.scripts, isEmpty);
    });

    testWidgets('按住修饰键时转发局部坐标；4px 内的抖动不重复 eval', (WidgetTester tester) async {
      final _FakeWebView web = _FakeWebView();
      final _Host host = _Host(webView: web)..modifierPressed = true;
      final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
      await _mountHost(tester, f);

      f.hover(const PointerHoverEvent(position: Offset(130, 80)));
      f.hover(const PointerHoverEvent(position: Offset(132, 81)));
      f.hover(const PointerHoverEvent(position: Offset(140, 80)));
      await tester.pump();

      expect(web.scripts, hasLength(2));
      expect(web.scripts.first, contains('__mangaBarrierHoverAt(30.0, 30.0)'));
      expect(web.scripts.last, contains('__mangaBarrierHoverAt(40.0, 30.0)'));
    });

    testWidgets('「悬停即查词」开着时不必按修饰键', (WidgetTester tester) async {
      final _FakeWebView web = _FakeWebView();
      final _Host host = _Host(webView: web)..lookupOnHover = true;
      final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
      await _mountHost(tester, f);

      f.hover(const PointerHoverEvent(position: Offset(130, 80)));
      await tester.pump();
      expect(web.scripts, hasLength(1));
    });

    testWidgets('鼠标停住后按下修饰键就地查词；同一位置不重复查；clearHover 后不误查', (
      WidgetTester tester,
    ) async {
      final _FakeWebView web = _FakeWebView();
      final _Host host = _Host(webView: web);
      final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
      await _mountHost(tester, f);

      // 未按修饰键停在 (130, 80) → 换算局部 (30, 30)，记下位置但不立刻查词。
      f.hover(const PointerHoverEvent(position: Offset(130, 80)));
      await tester.pump();
      expect(web.scripts, isEmpty);
      expect(f.lastHoverLocal, const Offset(30, 30));

      // 按下修饰键触发就地查词一次。
      expect(f.triggerHostHoverLookup(), isTrue);
      await tester.pump();
      expect(web.scripts, hasLength(1));
      expect(web.scripts.single, contains('__mangaBarrierHoverAt(30.0, 30.0)'));

      // 同一位置重复触发不重复查。
      expect(f.triggerHostHoverLookup(), isFalse);
      expect(web.scripts, hasLength(1));

      // 翻页 / macOS 关弹窗：只复位去重锚，鼠标没动，同一点可重查。
      f.resetHoverAnchor();
      expect(f.lastHoverLocal, const Offset(30, 30));
      expect(f.triggerHostHoverLookup(), isTrue);
      await tester.pump();
      expect(web.scripts, hasLength(2));
      web.scripts.removeLast();

      // 离开（移进弹窗 / 移出窗口）清坐标后不误查。
      f.clearHover();
      expect(f.lastHoverLocal, isNull);
      expect(f.triggerHostHoverLookup(), isFalse);
      expect(web.scripts, hasLength(1));
    });

    testWidgets('遮罩在静止的鼠标底下出现：记下位置但不查词，按修饰键才查', (WidgetTester tester) async {
      final _FakeWebView web = _FakeWebView();
      // 悬停即查词开着也一样：出现不是移动，不能弹窗一开 / 一关就自己换词。
      final _Host host = _Host(webView: web)..lookupOnHover = true;
      final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
      await _mountHost(tester, f);

      f.enter(const PointerEnterEvent(position: Offset(130, 80)));
      await tester.pump();
      expect(web.scripts, isEmpty);
      expect(f.lastHoverLocal, const Offset(30, 30));
      expect(f.triggerHostHoverLookup(), isTrue);
    });

    testWidgets('遮罩上落在 WebView 盒外（顶栏 / 底栏）：不是正文，位置作废、不转发', (
      WidgetTester tester,
    ) async {
      final _FakeWebView web = _FakeWebView();
      final _Host host = _Host(webView: web)..modifierPressed = true;
      final MangaBarrierForwarder f = MangaBarrierForwarder(host: host);
      await _mountHost(tester, f);

      f.hover(const PointerHoverEvent(position: Offset(130, 80)));
      expect(f.lastHoverLocal, const Offset(30, 30));
      f.hover(const PointerHoverEvent(position: Offset(130, 20)));
      await tester.pump();
      expect(f.lastHoverLocal, isNull);
      expect(web.scripts, hasLength(1));
    });
  });
}
