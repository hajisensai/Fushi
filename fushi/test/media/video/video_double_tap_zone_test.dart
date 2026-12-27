import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_double_tap_zone.dart';

void main() {
  VideoDoubleTapZone at(double dx, int percent) =>
      resolveVideoDoubleTapZone(dx: dx, width: 900, percent: percent);

  test('默认 33% 就是原来的三等分', () {
    expect(at(299.9, 33), VideoDoubleTapZone.backward);
    expect(at(300, 33), VideoDoubleTapZone.center);
    expect(at(600, 33), VideoDoubleTapZone.center);
    expect(at(600.1, 33), VideoDoubleTapZone.forward);
  });

  test('收窄后边缘两侧仍快进快退，中间更宽', () {
    // 15% = 135 px。
    expect(at(134, 15), VideoDoubleTapZone.backward);
    expect(at(136, 15), VideoDoubleTapZone.center);
    expect(at(764, 15), VideoDoubleTapZone.center);
    expect(at(766, 15), VideoDoubleTapZone.forward);
    // 每一档左右对称。
    for (final int percent in kVideoDoubleTapZonePercents) {
      final double side = 900 * videoDoubleTapZoneFraction(percent);
      expect(at(side - 1, percent), VideoDoubleTapZone.backward);
      expect(at(side + 1, percent), VideoDoubleTapZone.center);
      expect(at(900 - side - 1, percent), VideoDoubleTapZone.center);
      expect(at(900 - side + 1, percent), VideoDoubleTapZone.forward);
    }
  });

  testWidgets('改宽度时左右两块闪一下，平时不显示、不拦指针', (WidgetTester tester) async {
    int taps = 0;
    Widget host(int percent) => Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
            ),
          ),
          Positioned.fill(
            child: VideoDoubleTapZoneFlash(
              percent: percent,
              color: const Color(0x52FF0000),
            ),
          ),
        ],
      ),
    );
    double opacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;

    await tester.pumpWidget(host(33));
    expect(opacity(), 0);
    await tester.pumpWidget(host(33));
    expect(opacity(), 0, reason: '别的设置重建不该闪');

    await tester.pumpWidget(host(20));
    expect(opacity(), 1);
    final Size block = tester.getSize(find.byType(ColoredBox).first);
    expect(block.width, closeTo(800 * 0.2, 0.01));
    await tester.tapAt(const Offset(10, 10));
    expect(taps, 1);

    await tester.pump(VideoDoubleTapZoneFlash.hold);
    await tester.pump();
    expect(opacity(), 0);
    await tester.pumpAndSettle();
  });
}
