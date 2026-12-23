import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_horizontal_edge_fade.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-6352：渐隐遮罩把子树画进离屏图层，里面的玻璃透镜取不到背景、折射出黑块。
void main() {
  final GlobalKey inside = GlobalKey();

  Future<void> pump(
    WidgetTester tester, {
    required double content,
    ScrollController? controller,
    bool glass = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
          glassDesign: glass,
        ),
        home: FushiGlassScope(
          child: Center(
            child: SizedBox(
              width: 300,
              height: 40,
              child: FushiHorizontalEdgeFade(
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(key: inside, width: content, height: 40),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  bool masked(WidgetTester tester) {
    bool found = false;
    void visit(ContainerLayer layer) {
      for (Layer? l = layer.firstChild; l != null; l = l.nextSibling) {
        if (l is ShaderMaskLayer) found = true;
        if (l is ContainerLayer) visit(l);
      }
    }

    visit(tester.binding.renderViews.first.debugLayer! as ContainerLayer);
    return found;
  }

  bool avoidsBackdrop() =>
      inside.currentContext!
          .getInheritedWidgetOfExactType<InheritedLiquidGlass>()
          ?.avoidsRefraction ??
      false;

  testWidgets('放得下时不进离屏图层，玻璃照常折射背景', (WidgetTester tester) async {
    await pump(tester, content: 200);
    expect(masked(tester), isFalse);
    expect(avoidsBackdrop(), isFalse);
  });

  testWidgets('溢出时才渐隐，期间子树里的玻璃不取背景；内容状态不重建', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    await pump(tester, content: 900, controller: scroll);
    final Element before = inside.currentContext! as Element;
    expect(masked(tester), isTrue);
    expect(avoidsBackdrop(), isTrue);

    await pump(tester, content: 250, controller: scroll);
    await tester.pump();
    expect(masked(tester), isFalse);
    expect(avoidsBackdrop(), isFalse);
    expect(inside.currentContext, same(before));
  });

  testWidgets('非玻璃设计不挂玻璃作用域', (WidgetTester tester) async {
    await pump(tester, content: 900, glass: false);
    expect(masked(tester), isTrue);
    expect(find.byType(FushiGlassNoBackdropScope), findsNothing);
  });
}
