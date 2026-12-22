import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_ui/fushi_ui.dart';

const Color _white = Color(0xFFFFFFFF);

/// 真的把着色器跑一遍，读回像素。
Future<Color Function(Offset)> _render(
  WidgetTester tester,
  SoftBody body, {
  bool quiet = true,
}) async {
  await tester.runAsync(SoftBodyProgram.instance.ensureLoaded);
  final GlobalKey key = GlobalKey();
  final SpringDriver driver = SpringDriver(tester);
  addTearDown(driver.dispose);
  await tester.pumpWidget(
    Align(
      alignment: Alignment.topLeft,
      child: FushiUiTheme(
        palette: FushiPalette.shallows,
        quiet: quiet,
        child: RepaintBoundary(
          key: key,
          child: SoftSurface(
            driver: driver,
            bodies: (_, _) => <SoftBody>[body],
            child: const SizedBox(width: 200, height: 100),
          ),
        ),
      ),
    ),
  );
  final RenderRepaintBoundary box =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData data = (await tester.runAsync<ByteData>(() async {
    final ui.Image image = await box.toImage();
    final ByteData? bytes = await image.toByteData();
    image.dispose();
    return bytes!;
  }))!;
  return (Offset p) {
    final int i = (p.dy.toInt() * 200 + p.dx.toInt()) * 4;
    return Color.fromARGB(
      data.getUint8(i + 3),
      data.getUint8(i),
      data.getUint8(i + 1),
      data.getUint8(i + 2),
    );
  };
}

SoftBody _pair(double gap, {double goo = 24, double dent = 0}) => SoftBody(
  goo: goo,
  dentAt: const Offset(60, 26),
  dentDepth: dent,
  dentRadius: 14,
  blobs: <SoftBlob>[
    SoftBlob(
      center: Offset(100 - 20 - gap / 2, 50),
      halfWidth: 20,
      halfHeight: 20,
      color: _white,
    ),
    SoftBlob(
      center: Offset(100 + 20 + gap / 2, 50),
      halfWidth: 20,
      halfHeight: 20,
      color: _white,
    ),
  ],
);

void main() {
  testWidgets('靠近的两块融在一起，离远就断开', (WidgetTester tester) async {
    final Color Function(Offset) near = await _render(tester, _pair(6));
    expect(near(const Offset(100, 50)).a, greaterThan(0.95));
    final Color Function(Offset) far = await _render(tester, _pair(40));
    expect(far(const Offset(100, 50)).a, lessThan(0.05));
    expect(far(const Offset(60, 50)).a, greaterThan(0.95));
  });

  testWidgets('按下去的地方轮廓凹进去，靠近时鼓出来', (WidgetTester tester) async {
    // 左边那块的上沿在 y = 30，手指在 (60, 26)。
    final Color Function(Offset) rest = await _render(tester, _pair(40));
    expect(rest(const Offset(60, 34)).a, greaterThan(0.95));
    expect(rest(const Offset(60, 27)).a, lessThan(0.05));
    final Color Function(Offset) pressed = await _render(
      tester,
      _pair(40, dent: 8),
    );
    expect(pressed(const Offset(60, 34)).a, lessThan(0.3));
    final Color Function(Offset) near = await _render(
      tester,
      _pair(40, dent: -5),
    );
    expect(near(const Offset(60, 27)).a, greaterThan(0.7));
  });

  testWidgets('安静模式没有影子，平常有', (WidgetTester tester) async {
    const Offset below = Offset(60, 76);
    final Color Function(Offset) flat = await _render(tester, _pair(40));
    expect(flat(below).a, 0);
    final Color Function(Offset) lit = await _render(
      tester,
      _pair(40),
      quiet: false,
    );
    expect(lit(below).a, greaterThan(0.02));
  });
}
