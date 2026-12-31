// tests-for-changes: fushi/lib/**

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/webview/webview_content_gestures.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';

/// 正文 WebView（查词弹窗 / 复习卡面）的手势认领，在真实的平台视图渲染对象上量：
/// 赢下竞技场之前 WebView 收不到任何触摸，所以「几时收到按下」就是「长按几时开始算」。
class _FakePlatformView extends PlatformViewController {
  final List<PointerEvent> received = <PointerEvent>[];

  @override
  int get viewId => 1;

  @override
  Future<void> dispatchPointerEvent(PointerEvent event) async =>
      received.add(event);

  @override
  Future<void> clearFocus() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  Future<
    ({_FakePlatformView view, ScrollController scroll, List<String> outer})
  >
  pump(WidgetTester tester, {required bool claimsVerticalDrag}) async {
    final _FakePlatformView view = _FakePlatformView();
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    final List<String> outer = <String>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        // 祖先也认长按：正文上的长按必须归网页。
        child: GestureDetector(
          onLongPress: () => outer.add('longPress'),
          onHorizontalDragEnd: (_) => outer.add('horizontalDrag'),
          child: SingleChildScrollView(
            controller: scroll,
            child: SizedBox(
              height: 3000,
              child: PlatformViewSurface(
                controller: view,
                hitTestBehavior: PlatformViewHitTestBehavior.opaque,
                gestureRecognizers: webViewContentGestureRecognizers(
                  claimsVerticalDrag: claimsVerticalDrag,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return (view: view, scroll: scroll, outer: outer);
  }

  for (final bool claims in <bool>[true, false]) {
    testWidgets('按住不动：到时限就把按下交给网页，祖先的长按不触发（纵向拖归网页=$claims）', (
      WidgetTester tester,
    ) async {
      final r = await pump(tester, claimsVerticalDrag: claims);
      final TestGesture finger = await tester.startGesture(
        const Offset(200, 300),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(r.view.received, isEmpty, reason: '这么短还可能是点按 / 滚动');
      await tester.pump(
        kWebViewContentLongPressDuration - const Duration(milliseconds: 90),
      );
      expect(r.view.received.first, isA<PointerDownEvent>());
      // 网页拿到按下之后手指再动，归网页（拖着扩选区）。
      await finger.moveBy(const Offset(0, -60));
      await tester.pump(kLongPressTimeout);
      expect(r.view.received.last, isA<PointerMoveEvent>());
      expect(r.scroll.offset, 0);
      await finger.up();
      expect(r.outer, isEmpty);
    });
  }

  testWidgets('一按下就纵向划：页面跟内容等高时由外层滚动，网页收不到', (WidgetTester tester) async {
    final r = await pump(tester, claimsVerticalDrag: false);
    await tester.timedDragFrom(
      const Offset(200, 300),
      const Offset(0, -120),
      const Duration(milliseconds: 120),
    );
    await tester.pump();
    expect(r.scroll.offset, greaterThan(50));
    expect(r.view.received, isEmpty);
  });

  testWidgets('一按下就横向划：归网页，祖先的横划关闭不触发（TODO-896）', (WidgetTester tester) async {
    final r = await pump(tester, claimsVerticalDrag: false);
    await tester.timedDragFrom(
      const Offset(200, 300),
      const Offset(150, 0),
      const Duration(milliseconds: 120),
    );
    await tester.pump();
    expect(r.view.received.first, isA<PointerDownEvent>());
    expect(r.outer, isEmpty);
  });

  testWidgets('一按下就纵向划：页面自己滚动时归网页', (WidgetTester tester) async {
    final r = await pump(tester, claimsVerticalDrag: true);
    await tester.timedDragFrom(
      const Offset(200, 300),
      const Offset(0, -120),
      const Duration(milliseconds: 120),
    );
    await tester.pump();
    expect(r.scroll.offset, 0);
    expect(r.view.received.first, isA<PointerDownEvent>());
  });

  test('时限短于系统长按、长于点按（BUG-536）', () {
    expect(kWebViewContentLongPressDuration, lessThan(kLongPressTimeout));
    expect(
      kWebViewContentLongPressDuration,
      greaterThanOrEqualTo(const Duration(milliseconds: 150)),
    );
  });

  // 同一个毛病出过两次（BUG-536 弹窗、反馈 NOHiAfmVUx 复习卡），都是各页自己拼识别器、
  // 漏了时限。平台视图的识别器只许从共用的那一份取。
  test('守卫：WebView 的识别器只由 webViewContentGestureRecognizers 给', () {
    final RegExp factory = RegExp(r'Factory<\w*GestureRecognizer>\(');
    final List<String> users = <String>[];
    final List<String> offenders = <String>[];
    for (final SourceFile f in dartSourcesUnder('lib')) {
      final String path = f.path;
      if (path == 'lib/src/webview/webview_content_gestures.dart') continue;
      final String src = f.text;
      if (factory.hasMatch(src)) offenders.add('$path 自己拼识别器');
      if (!src.contains('gestureRecognizers')) continue;
      for (final Expression value in namedArgumentNodes(
        parseString(content: src, throwIfDiagnostics: false).unit,
        'gestureRecognizers',
      )) {
        if (value is MethodInvocation &&
            isBareCall(value) &&
            value.methodName.name == 'webViewContentGestureRecognizers') {
          users.add(path);
        } else {
          offenders.add('$path 传了 ${value.toSource()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
    expect(
      users,
      containsAll(<String>[
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
        'lib/src/pages/implementations/srs/srs_card_face.dart',
      ]),
    );
  });
}
