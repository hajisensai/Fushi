import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// 查词卡的软键盘避让（PR #5330 跟进）：卡内搜索框聚焦弹出软键盘时，手机上的浮卡曾被
/// 键盘整块盖住。几何收口在 [avoidKeyboardInset]（纯函数）+ 落位原语
/// [KeyboardAvoidingPositioned] / [parkedPopupLayer]：宿主只交「无键盘」矩形，键盘
/// 弹起时整卡上移到键盘之上、必要时收矮，收起即回原位原尺寸。
void main() {
  const Size kScreen = Size(400, 800);

  group('avoidKeyboardInset 纯几何', () {
    const Rect card = Rect.fromLTWH(20, 500, 300, 250);

    test('无键盘：原样返回（既有几何零改动）', () {
      expect(
        avoidKeyboardInset(rect: card, screen: kScreen, keyboardInset: 0),
        card,
      );
    });

    test('键盘不挡卡片：原样返回', () {
      const Rect high = Rect.fromLTWH(20, 40, 300, 200);
      expect(
        avoidKeyboardInset(rect: high, screen: kScreen, keyboardInset: 300),
        high,
      );
    });

    test('键盘挡住且上方够放：整卡上移、尺寸不变，底边贴键盘上沿', () {
      final Rect placed = avoidKeyboardInset(
        rect: card,
        screen: kScreen,
        keyboardInset: 300,
        minTop: 30,
      );
      // 键盘上沿 = 800 - 300 = 500，留白 6 → 底边 494。
      expect(placed.bottom, 494);
      expect(placed.height, card.height);
      expect(placed.left, card.left);
      expect(placed.width, card.width);
    });

    test('上移到顶仍装不下：顶到 minTop，高度收成剩下那截', () {
      const Rect tall = Rect.fromLTWH(10, 300, 380, 480);
      final Rect placed = avoidKeyboardInset(
        rect: tall,
        screen: kScreen,
        keyboardInset: 400,
        minTop: 30,
      );
      expect(placed.top, 30);
      expect(placed.bottom, 800 - 400 - kPopupKeyboardGap);
      expect(placed.height, 364);
      expect(placed.left, tall.left);
      expect(placed.width, tall.width);
    });

    test('卡片原本比 minTop 还高：以原位为顶，绝不往下挪', () {
      const Rect top = Rect.fromLTWH(10, 4, 380, 700);
      final Rect placed = avoidKeyboardInset(
        rect: top,
        screen: kScreen,
        keyboardInset: 300,
        minTop: 30,
      );
      expect(placed.top, 4);
      expect(placed.bottom, 494);
    });

    test('键盘占满：高度收到 0，不抛、不出负值', () {
      final Rect placed = avoidKeyboardInset(
        rect: card,
        screen: kScreen,
        keyboardInset: 800,
        minTop: 30,
      );
      expect(placed.height, 0);
    });
  });

  group('落位原语跟随 MediaQuery 键盘 inset', () {
    const Key kCard = ValueKey<String>('card');
    const Key kInner = ValueKey<String>('inner');
    const Key kPlaceholder = ValueKey<String>('placeholder');
    const Rect pos = Rect.fromLTWH(20, 500, 300, 250);
    const Rect upper = Rect.fromLTWH(40, 520, 200, 200);

    Widget host({required double keyboard, bool visible = true}) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData(
            size: kScreen,
            padding: const EdgeInsets.only(top: 24),
            viewInsets: EdgeInsets.only(bottom: keyboard),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              parkedPopupLayer(
                pos: pos,
                visible: visible,
                screen: kScreen,
                occluders: const <Rect>[upper],
                child: Builder(
                  key: kCard,
                  builder: (BuildContext context) => SizedBox.expand(
                    child: Text(
                      '${MediaQuery.viewInsetsOf(context).bottom}',
                      key: kInner,
                    ),
                  ),
                ),
              ),
              const KeyboardAvoidingPositioned(
                rect: Rect.fromLTWH(0, 600, 100, 100),
                screen: kScreen,
                child: SizedBox.expand(key: kPlaceholder),
              ),
            ],
          ),
        ),
      );
    }

    Future<void> setScreen(WidgetTester tester) async {
      tester.view.physicalSize = kScreen;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
    }

    testWidgets('无键盘 → 键盘弹起 → 收起：上移到键盘之上，再回原位原尺寸', (WidgetTester tester) async {
      await setScreen(tester);
      await tester.pumpWidget(host(keyboard: 0));
      expect(tester.getRect(find.byKey(kCard)), pos);
      expect(
        tester.getRect(find.byKey(kPlaceholder)),
        const Rect.fromLTWH(0, 600, 100, 100),
      );

      await tester.pumpWidget(host(keyboard: 300));
      final Rect up = tester.getRect(find.byKey(kCard));
      expect(up.bottom, 494, reason: '底边贴键盘上沿（800-300）减留白 6');
      expect(up.height, pos.height);
      expect(up.left, pos.left);
      expect(
        tester.getRect(find.byKey(kPlaceholder)).bottom,
        494,
        reason: '搜索占位卡与弹窗卡同一原语，一起避让',
      );

      await tester.pumpWidget(host(keyboard: 560));
      final Rect squeezed = tester.getRect(find.byKey(kCard));
      expect(squeezed.top, 24 + kPopupKeyboardGap, reason: '最高顶到状态栏下');
      expect(squeezed.bottom, 234);
      expect(squeezed.height, lessThan(pos.height), reason: '放不下就收矮');

      await tester.pumpWidget(host(keyboard: 0));
      expect(tester.getRect(find.byKey(kCard)), pos, reason: '键盘收起回原位原尺寸');
    });

    testWidgets('卡内 viewInsets.bottom 已被消费：嵌套落位不会二次避让', (
      WidgetTester tester,
    ) async {
      await setScreen(tester);
      await tester.pumpWidget(host(keyboard: 300));
      expect(find.text('0.0'), findsOneWidget);
    });

    testWidgets('裁洞的上层矩形与本层同口径换算（玻璃叠玻璃对准实际落点）', (WidgetTester tester) async {
      await setScreen(tester);
      await tester.pumpWidget(host(keyboard: 300));
      final PopupOccluderClip clip = tester.widget<PopupOccluderClip>(
        find.byType(PopupOccluderClip),
      );
      expect(clip.layerRect, tester.getRect(find.byKey(kCard)));
      expect(clip.occluders, <Rect>[
        avoidKeyboardInset(
          rect: upper,
          screen: kScreen,
          keyboardInset: 300,
          minTop: 24 + kPopupKeyboardGap,
        ),
      ]);
    });

    testWidgets('隐藏层照旧停屏外，不受键盘影响', (WidgetTester tester) async {
      await setScreen(tester);
      await tester.pumpWidget(host(keyboard: 300, visible: false));
      final Rect parked = tester.getRect(find.byKey(kCard));
      expect(parked.left, kScreen.width + 8);
      expect(parked.top, 0);
      expect(parked.size, pos.size);
    });

    testWidgets('resizeToAvoidBottomInset 的 Scaffold 里：inset 已被收走，零改动', (
      WidgetTester tester,
    ) async {
      await setScreen(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: kScreen,
              viewInsets: EdgeInsets.only(bottom: 300),
            ),
            child: Scaffold(
              body: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints c) {
                  final Size screen = Size(c.maxWidth, c.maxHeight);
                  return Stack(
                    children: <Widget>[
                      KeyboardAvoidingPositioned(
                        // 缩后的 body 高 500：底边 480 在 body 内。若 inset 没被
                        // Scaffold 收走，这里会再按 300 的键盘上移一次。
                        rect: const Rect.fromLTWH(0, 380, 100, 100),
                        screen: screen,
                        child: const SizedBox.expand(key: kPlaceholder),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getRect(find.byKey(kPlaceholder)),
        const Rect.fromLTWH(0, 380, 100, 100),
      );
    });
  });

  group('宿主不绕过落位原语（按类守住：漏接一个宿主就红）', () {
    String read(String path) => File(path).readAsStringSync();

    test('parkedPopupLayer 落位体经键盘避让', () {
      final String src = read(
        'lib/src/pages/implementations/dictionary_popup_layer.dart',
      );
      expect(
        methodBody(src, 'Widget parkedPopupLayer('),
        contains('_ParkedPopupPositioned('),
      );
      expect(
        DartSource.file(
          'lib/src/pages/implementations/dictionary_popup_layer.dart',
        ).typeCode('_ParkedPopupPositioned'),
        contains('_popupKeyboardAvoider(context, screen)'),
      );
    });

    test('独立查词窗的卡片一律经 _framedCard 落位', () {
      final String body = methodBody(
        read('lib/src/pages/implementations/popup_dictionary_page.dart'),
        'Widget _buildPositionedCardFor(',
      );
      expect('_framedCard('.allMatches(body), hasLength(2));
      expect(
        RegExp(r'(?<![.\w])Positioned(\.fromRect)?\(').hasMatch(body),
        isFalse,
      );
    });

    for (final (String path, String signature) in <(String, String)>[
      (
        'lib/src/pages/implementations/dictionary_popup_layer.dart',
        'Widget buildLookupSearchPlaceholder(',
      ),
      (
        'lib/src/pages/implementations/popup_dictionary_page.dart',
        'Widget _framedCard(',
      ),
      (
        'lib/src/pages/implementations/popup_dictionary_loading_view.dart',
        'Widget build(BuildContext context)',
      ),
    ]) {
      test('$signature（$path）经 KeyboardAvoidingPositioned 落位', () {
        final String body = methodBody(read(path), signature);
        expect(body, contains('KeyboardAvoidingPositioned('));
        expect(
          RegExp(r'(?<![.\w])Positioned(\.fromRect)?\(').hasMatch(body),
          isFalse,
          reason: '查词卡 / 占位卡不得用裸 Positioned 落位，否则键盘弹起时被盖住',
        );
      });
    }

    for (final (String path, String signature) in <(String, String)>[
      (
        'lib/src/pages/base_source_page.dart',
        'Widget _buildLoadingPlaceholder(',
      ),
      (
        'lib/src/pages/implementations/dictionary_page_mixin.dart',
        'Widget buildPopupLoadingPlaceholder(',
      ),
    ]) {
      test('$signature（$path）委托共享 buildLookupSearchPlaceholder 落位', () {
        final String body = methodBody(read(path), signature);
        expect(body, contains('buildLookupSearchPlaceholder('));
        expect(
          RegExp(r'(?<![.\w])Positioned(\.fromRect)?\(').hasMatch(body),
          isFalse,
          reason: '两车道搜索占位卡必须共用 buildLookupSearchPlaceholder，不得各写裸 Positioned',
        );
      });
    }
  });
}
