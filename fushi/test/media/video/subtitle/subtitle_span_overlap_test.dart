import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_span_overlap.dart';

/// BUG-5935：主轨每句与副轨重叠句的配对。单趟扫描必须与「逐句比整条副轨」的定义
/// 逐项一致（含顺序），只是不再 O(主 × 副)。
void main() {
  SubtitleTimeSpan span(int startMs, int endMs) =>
      (startMs: startMs, endMs: endMs);

  /// 定义本身：半开区间相交，按副轨起点、再按下标排序。
  List<List<int>> reference(
    List<SubtitleTimeSpan> primary,
    List<SubtitleTimeSpan> secondary,
  ) => <List<int>>[
    for (final SubtitleTimeSpan p in primary)
      <int>[
        for (int s = 0; s < secondary.length; s++)
          if (secondary[s].startMs < p.endMs && p.startMs < secondary[s].endMs)
            s,
      ]..sort((int a, int b) {
        final int c = secondary[a].startMs.compareTo(secondary[b].startMs);
        return c != 0 ? c : a.compareTo(b);
      }),
  ];

  test('pairs each primary line with the secondary lines shown with it', () {
    expect(
      overlappingSubtitleSpans(
        primary: <SubtitleTimeSpan>[
          span(0, 1000),
          span(1000, 2000),
          span(5000, 6000),
        ],
        secondary: <SubtitleTimeSpan>[
          span(0, 1500),
          span(1500, 1800),
          span(9000, 9500),
        ],
      ),
      <List<int>>[
        <int>[0],
        <int>[0, 1],
        <int>[],
      ],
    );
  });

  test('lines that only touch end to start do not overlap', () {
    expect(
      overlappingSubtitleSpans(
        primary: <SubtitleTimeSpan>[span(1000, 2000)],
        secondary: <SubtitleTimeSpan>[span(0, 1000), span(2000, 3000)],
      ),
      <List<int>>[<int>[]],
    );
  });

  test(
    'a long secondary line (sign / song) pairs with every line it spans',
    () {
      expect(
        overlappingSubtitleSpans(
          primary: <SubtitleTimeSpan>[
            span(100, 200),
            span(300, 400),
            span(900, 1200),
          ],
          secondary: <SubtitleTimeSpan>[span(0, 1000), span(350, 360)],
        ),
        <List<int>>[
          <int>[0],
          <int>[0, 1],
          <int>[0],
        ],
      );
    },
  );

  test('order follows the secondary timeline, not list order', () {
    expect(
      overlappingSubtitleSpans(
        primary: <SubtitleTimeSpan>[span(0, 1000)],
        secondary: <SubtitleTimeSpan>[
          span(600, 900),
          span(100, 300),
          span(100, 200),
        ],
      ),
      <List<int>>[
        <int>[1, 2, 0],
      ],
    );
  });

  test('empty inputs give one empty list per primary line', () {
    expect(
      overlappingSubtitleSpans(
        primary: <SubtitleTimeSpan>[span(0, 10), span(10, 20)],
        secondary: const <SubtitleTimeSpan>[],
      ),
      <List<int>>[<int>[], <int>[]],
    );
    expect(
      overlappingSubtitleSpans(
        primary: const <SubtitleTimeSpan>[],
        secondary: <SubtitleTimeSpan>[span(0, 10)],
      ),
      isEmpty,
    );
  });

  test(
    'matches the pairwise definition on random tracks (unsorted, zero-length, '
    'negative delays, overlaps within a track)',
    () {
      final math.Random random = math.Random(5826);
      List<SubtitleTimeSpan> track(int n) => <SubtitleTimeSpan>[
        for (int i = 0; i < n; i++)
          () {
            final int start = random.nextInt(4000) - 500;
            final int length = random.nextInt(10) == 0
                ? 0
                : random.nextInt(900);
            return span(start, start + length);
          }(),
      ];
      for (int round = 0; round < 200; round++) {
        final List<SubtitleTimeSpan> primary = track(random.nextInt(40));
        final List<SubtitleTimeSpan> secondary = track(random.nextInt(40));
        expect(
          overlappingSubtitleSpans(primary: primary, secondary: secondary),
          reference(primary, secondary),
          reason: 'round $round',
        );
      }
    },
  );

  test('two full-length tracks pair in one pass', () {
    // 两条各 2 万句、每句 2 秒的轨：逐句比整条副轨是 4 亿次比较，单趟扫描是线性的。
    final List<SubtitleTimeSpan> primary = <SubtitleTimeSpan>[
      for (int i = 0; i < 20000; i++) span(i * 2000, i * 2000 + 1800),
    ];
    final List<SubtitleTimeSpan> secondary = <SubtitleTimeSpan>[
      for (int i = 0; i < 20000; i++) span(i * 2000 + 900, i * 2000 + 2700),
    ];
    final List<List<int>> pairs = overlappingSubtitleSpans(
      primary: primary,
      secondary: secondary,
    );
    expect(pairs.first, <int>[0]);
    expect(pairs[1], <int>[0, 1]);
    expect(pairs.last, <int>[19998, 19999]);
  });
}
