import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/backdrop_subject.dart';
import 'package:fushi/src/utils/misc/image_provider_rgba.dart'
    show ImageLoadFailure;
import 'package:material_ui/material_ui.dart';

// 主体判据本身（底色、边缘一致率、列质量、各阈值）在 Rust：
// native/fushi_compute/src/image/backdrop.rs 的单测与
// packages/fushi_compute/test/image_backdrop_subject_test.dart。这里只验 Dart 这一段：
// 结果类型，以及「ImageProvider → 缩图 → 内核」整条路径。
void main() {
  test('mirrored：左右缘对调、重心镜像', () {
    const BackdropSubject s = BackdropSubject(
      center: 0.4,
      start: 0.3,
      end: 0.6,
    );
    expect(
      s.mirrored,
      const BackdropSubject(center: 0.6, start: 0.4, end: 0.7),
    );
  });

  group('analyzeBackdropSubject', () {
    testWidgets('默认实现：真实解码 → 缩图 → 定位', (WidgetTester tester) async {
      final BackdropSubject? s = await tester.runAsync<BackdropSubject?>(
        () async {
          // 960 × 320（3:1）粉底，人物在 360～540 列。
          final ui.PictureRecorder recorder = ui.PictureRecorder();
          Canvas(recorder)
            ..drawRect(
              const Rect.fromLTWH(0, 0, 960, 320),
              Paint()..color = const Color(0xFFFF2D78),
            )
            ..drawRect(
              const Rect.fromLTWH(360, 30, 180, 290),
              Paint()..color = const Color(0xFF2B3A4A),
            );
          final ui.Image image = await recorder.endRecording().toImage(
            960,
            320,
          );
          final ByteData? png = await image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          image.dispose();
          return analyzeBackdropSubject(
            MemoryImage(png!.buffer.asUint8List()),
            null,
          );
        },
      );
      expect(s, isNotNull);
      expect(s!.center, moreOrLessEquals(450 / 960, epsilon: 0.015));
    });

    testWidgets('满幅渐变图：没有清楚的主体', (WidgetTester tester) async {
      final BackdropSubject? s = await tester.runAsync<BackdropSubject?>(
        () async {
          final ui.PictureRecorder recorder = ui.PictureRecorder();
          Canvas(recorder).drawRect(
            const Rect.fromLTWH(0, 0, 640, 360),
            Paint()
              ..shader = ui.Gradient.linear(
                Offset.zero,
                const Offset(640, 360),
                const <Color>[Color(0xFF102040), Color(0xFFF0C020)],
              ),
          );
          final ui.Image image = await recorder.endRecording().toImage(
            640,
            360,
          );
          final ByteData? png = await image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          image.dispose();
          return analyzeBackdropSubject(
            MemoryImage(png!.buffer.asUint8List()),
            null,
          );
        },
      );
      expect(s, isNull);
    });

    testWidgets('解不开的图：抛 ImageLoadFailure（不是「没有主体」）', (
      WidgetTester tester,
    ) async {
      final Object? error = await tester.runAsync<Object?>(() async {
        try {
          await analyzeBackdropSubject(
            MemoryImage(Uint8List.fromList(<int>[1, 2, 3, 4])),
            null,
          );
          return null;
        } on ImageLoadFailure catch (e) {
          return e;
        }
      });
      expect(error, isA<ImageLoadFailure>());
    });
  });
}
