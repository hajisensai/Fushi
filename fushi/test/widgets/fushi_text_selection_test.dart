import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassEditMenu, GlassTextMagnifier;
import 'package:material_ui/material_ui.dart';

// 拍板台 design-arch-b1-platform-look 选 a：选区菜单 / 手柄 / 放大镜的外观只按
// 设计系统分。MD3 在 iOS / macOS 上也是 Material；Apple 设计在 Android / Windows
// 上也是 Apple 外观。平台只决定形态（触屏工具条 / 桌面上下文菜单）。Apple 触屏
// 形态的菜单 / 放大镜是 liquid_glass_widgets 的 GlassEditMenu / GlassTextMagnifier
// （用户 2026-12-16「液态玻璃新组件都用」），桌面形态仍是 macOS 纵向上下文菜单。

Widget _app(
  TargetPlatform platform, {
  required bool apple,
  required Widget child,
}) {
  return MaterialApp(
    theme: ThemeData(
      platform: platform,
      extensions: <ThemeExtension<dynamic>>[
        FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
      ],
    ),
    // 与生产同构：库的 GlassEditMenu 查的是 SDK 的 CupertinoLocalizations，由 app
    // 根的 LegacyDesignCompatibility 桥出来。
    builder: (BuildContext context, Widget? navigator) =>
        LegacyDesignCompatibility(child: navigator!),
    home: Scaffold(body: Center(child: child)),
  );
}

final List<ContextMenuButtonItem> _items = <ContextMenuButtonItem>[
  ContextMenuButtonItem(type: ContextMenuButtonType.copy, onPressed: () {}),
  ContextMenuButtonItem(label: 'Share', onPressed: () {}),
];

const TextSelectionToolbarAnchors _anchors = TextSelectionToolbarAnchors(
  primaryAnchor: Offset(200, 200),
);

void main() {
  final List<({TargetPlatform platform, bool apple, Type toolbar})> cases =
      <({TargetPlatform platform, bool apple, Type toolbar})>[
        (
          platform: TargetPlatform.iOS,
          apple: false,
          toolbar: TextSelectionToolbar,
        ),
        (
          platform: TargetPlatform.macOS,
          apple: false,
          toolbar: DesktopTextSelectionToolbar,
        ),
        (
          platform: TargetPlatform.android,
          apple: false,
          toolbar: TextSelectionToolbar,
        ),
        (
          platform: TargetPlatform.windows,
          apple: false,
          toolbar: DesktopTextSelectionToolbar,
        ),
        (platform: TargetPlatform.iOS, apple: true, toolbar: GlassEditMenu),
        (platform: TargetPlatform.android, apple: true, toolbar: GlassEditMenu),
        (
          platform: TargetPlatform.macOS,
          apple: true,
          toolbar: CupertinoDesktopTextSelectionToolbar,
        ),
        (
          platform: TargetPlatform.windows,
          apple: true,
          toolbar: CupertinoDesktopTextSelectionToolbar,
        ),
      ];

  for (final c in cases) {
    final String name = '${c.platform.name} / ${c.apple ? 'Apple' : 'MD3'}';

    testWidgets('$name：菜单外观跟设计系统，形态跟平台', (WidgetTester tester) async {
      await tester.pumpWidget(
        _app(
          c.platform,
          apple: c.apple,
          child: Builder(
            builder: (BuildContext context) => FushiTextContextMenu(
              fieldContext: context,
              anchors: _anchors,
              buttonItems: _items,
            ),
          ),
        ),
      );
      expect(find.byType(c.toolbar), findsOneWidget);
      for (final Type other in <Type>{
        TextSelectionToolbar,
        DesktopTextSelectionToolbar,
        CupertinoTextSelectionToolbar,
        CupertinoDesktopTextSelectionToolbar,
        GlassEditMenu,
      }..remove(c.toolbar)) {
        expect(find.byType(other), findsNothing, reason: '$other');
      }
      expect(find.text('Share'), findsOneWidget);
      // Apple 桌面菜单的形态由 SDK 的 Cupertino 自适应工具条按宿主平台
      // （defaultTargetPlatform）选；生产里它与主题平台是同一个值，测试里两边一起设。
    }, variant: TargetPlatformVariant.only(c.platform));

    testWidgets('$name：FushiSelectableText 的手柄与放大镜跟设计系统', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(c.platform, apple: c.apple, child: const FushiSelectableText('a')),
      );
      final SelectableText inner = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      final bool desktop =
          c.platform == TargetPlatform.macOS ||
          c.platform == TargetPlatform.windows;
      final TextSelectionControls expected = c.apple
          ? (desktop
                ? cupertinoDesktopTextSelectionHandleControls
                : cupertinoTextSelectionHandleControls)
          : (desktop
                ? desktopTextSelectionHandleControls
                : materialTextSelectionHandleControls);
      expect(identical(inner.selectionControls, expected), isTrue);
      expect(inner.contextMenuBuilder, isNotNull);

      final TextMagnifierConfiguration magnifier =
          inner.magnifierConfiguration!;
      final Widget? loupe = magnifier.magnifierBuilder(
        tester.element(find.byType(SelectableText)),
        MagnifierController(),
        ValueNotifier<MagnifierInfo>(MagnifierInfo.empty),
      );
      if (desktop) {
        expect(loupe, isNull);
      } else if (c.apple) {
        expect(loupe, isA<GlassTextMagnifier>());
        expect(magnifier.shouldDisplayHandlesInMagnifier, isFalse);
      } else {
        expect(loupe, isA<TextMagnifier>());
      }
    });
  }

  testWidgets('FushiSelectionArea 的 selectionAreaKey 落在内层 SelectionArea 上', (
    WidgetTester tester,
  ) async {
    final GlobalKey<SelectionAreaState> key = GlobalKey<SelectionAreaState>();
    await tester.pumpWidget(
      _app(
        TargetPlatform.iOS,
        apple: false,
        child: FushiSelectionArea(
          selectionAreaKey: key,
          child: const Text('a'),
        ),
      ),
    );
    expect(key.currentState, isNotNull);
    final SelectionArea area = tester.widget<SelectionArea>(
      find.byType(SelectionArea),
    );
    expect(
      identical(area.selectionControls, materialTextSelectionHandleControls),
      isTrue,
    );
  });
}
