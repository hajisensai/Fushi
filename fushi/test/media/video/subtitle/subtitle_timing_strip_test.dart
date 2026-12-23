import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_timing_strip.dart';

void main() {
  const SubtitleTimingSpan line = (startMs: 1000, endMs: 3000);

  SubtitleTimingSpan drag(
    SubtitleTimingHandle handle,
    int deltaMs, {
    int maxMs = 10000,
    List<int> snapMs = const <int>[],
  }) => dragSubtitleTiming(
    origin: line,
    handle: handle,
    deltaMs: deltaMs,
    maxMs: maxMs,
    snapMs: snapMs,
    snapWithinMs: 50,
  );

  test('edges move alone, the body keeps its length', () {
    expect(drag(SubtitleTimingHandle.start, -300), (startMs: 700, endMs: 3000));
    expect(drag(SubtitleTimingHandle.end, 500), (startMs: 1000, endMs: 3500));
    expect(drag(SubtitleTimingHandle.body, 500), (startMs: 1500, endMs: 3500));
  });

  test('stays inside the media and never collapses', () {
    expect(drag(SubtitleTimingHandle.start, -5000).startMs, 0);
    expect(
      drag(SubtitleTimingHandle.start, 5000).startMs,
      3000 - kSubtitleTimingMinDurationMs,
    );
    expect(
      drag(SubtitleTimingHandle.end, -5000).endMs,
      1000 + kSubtitleTimingMinDurationMs,
    );
    expect(drag(SubtitleTimingHandle.end, 90000).endMs, 10000);
    expect(drag(SubtitleTimingHandle.body, 90000), (
      startMs: 8000,
      endMs: 10000,
    ));
    // 片长未知：不限。
    expect(drag(SubtitleTimingHandle.end, 90000, maxMs: 0).endMs, 93000);
  });

  test('snaps to a nearby edge, whichever end of the body is closer', () {
    expect(
      drag(SubtitleTimingHandle.end, 480, snapMs: <int>[3500]).endMs,
      3500,
    );
    expect(
      drag(SubtitleTimingHandle.end, 400, snapMs: <int>[3500]).endMs,
      3400,
    );
    expect(drag(SubtitleTimingHandle.body, 470, snapMs: <int>[1500, 3480]), (
      startMs: 1480,
      endMs: 3480,
    ));
    // 两侧都够近取更近的那个；正好压在上面不动。
    expect(
      drag(
        SubtitleTimingHandle.end,
        500,
        snapMs: <int>[3460, 3510, 9000],
      ).endMs,
      3510,
    );
    expect(
      drag(SubtitleTimingHandle.end, 500, snapMs: <int>[3500, 3510]).endMs,
      3500,
    );
  });
}
