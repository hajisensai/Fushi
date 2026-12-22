import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_apple_seek_glyph.dart';

void main() {
  test('SF numbered glyphs are used exactly for the seconds SF ships', () {
    expect(
      videoAppleNumberedSeekIcon(forward: false, seconds: 10),
      CupertinoIcons.gobackward_10,
    );
    expect(
      videoAppleNumberedSeekIcon(forward: true, seconds: 30),
      CupertinoIcons.goforward_30,
    );
    for (final int seconds in kVideoAppleNumberedSeekSeconds) {
      expect(
        videoAppleNumberedSeekIcon(forward: true, seconds: seconds),
        isNotNull,
      );
      expect(
        videoAppleNumberedSeekIcon(forward: false, seconds: seconds),
        isNotNull,
      );
    }
    for (final int seconds in <int>[5, 20, 120, 300]) {
      expect(
        videoAppleNumberedSeekIcon(forward: true, seconds: seconds),
        isNull,
      );
    }
  });

  testWidgets('seconds without an SF glyph draw the number over the arrow', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: VideoAppleSeekGlyph(
            forward: true,
            seconds: 120,
            size: 24,
            color: Color(0xFFFFFFFF),
            semanticLabel: '+120s',
          ),
        ),
      ),
    );
    expect(find.text('120'), findsOneWidget);
  });

  testWidgets('a fractional step is written in full and stays in the box', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: VideoAppleSeekGlyph(
            forward: false,
            seconds: 0.125,
            size: 24,
            color: Color(0xFFFFFFFF),
            semanticLabel: '−0.125s',
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(VideoAppleSeekGlyph)),
      const Size(24, 24),
    );
    final Rect box = tester.getRect(find.byType(VideoAppleSeekGlyph));
    final Rect text = tester.getRect(find.text('0.125'));
    expect(text.left, greaterThanOrEqualTo(box.left - 0.01));
    expect(text.right, lessThanOrEqualTo(box.right + 0.01));
    expect(text.bottom, lessThanOrEqualTo(box.bottom + 0.01));
  });

  testWidgets('seconds with an SF glyph draw no extra number', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: VideoAppleSeekGlyph(
            forward: false,
            seconds: 30,
            size: 24,
            color: Color(0xFFFFFFFF),
          ),
        ),
      ),
    );
    expect(find.text('30'), findsNothing);
  });
}
