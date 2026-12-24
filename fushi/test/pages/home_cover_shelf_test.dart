// 首页封面架的排版（纯函数）：竖封面与 16:9 剧照混排，同一行等高、撑满整宽。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_cover_shelf.dart';

void main() {
  const double poster = 1 / 1.5;
  double widthOf(HomeShelfRow row, List<double> aspects) {
    double sum = 16.0 * (row.count - 1);
    for (int i = row.start; i < row.start + row.count; i++) {
      sum += aspects[i] * row.coverHeight;
    }
    return sum;
  }

  test('混排一行：等高、不超宽、尽量撑满', () {
    final List<double> aspects = <double>[
      poster,
      for (int i = 0; i < 12; i++) kHomeStillAspect,
    ];
    final HomeShelfRow row = packHomeShelf(
      aspects,
      width: 1200,
      maxCoverHeight: 180,
      maxRows: 1,
    ).single;
    expect(row.start, 0);
    expect(row.coverHeight, lessThanOrEqualTo(180));
    expect(row.coverHeight, greaterThan(180 * 0.7));
    expect(widthOf(row, aspects), lessThanOrEqualTo(1200.01));
  });

  test('多行接着往下排，不漏不重；条目少时按原高靠起始侧', () {
    final List<double> aspects = <double>[
      for (int i = 0; i < 11; i++) i.isEven ? poster : kHomeStillAspect,
    ];
    final List<HomeShelfRow> rows = packHomeShelf(
      aspects,
      width: 800,
      maxCoverHeight: 150,
      maxRows: 9,
    );
    int next = 0;
    for (final HomeShelfRow row in rows) {
      expect(row.start, next);
      expect(widthOf(row, aspects), lessThanOrEqualTo(800.01));
      next += row.count;
    }
    expect(next, aspects.length);
    expect(
      packHomeShelf(
        <double>[poster, poster],
        width: 800,
        maxCoverHeight: 150,
        maxRows: 2,
      ).single.coverHeight,
      150,
    );
  });

  test('条目少：先全列出来，再把封面放到最大撑满宽度，不缩在角上', () {
    final List<double> aspects = List<double>.filled(6, poster);
    // 6×3 那么大的格子：两行小封面会空出右半边和下半边。
    final List<HomeShelfRow> rows = packHomeShelfToFill(
      aspects,
      width: 1180,
      coverHeightFor: (int rows) => (380 - 16 * (rows - 1)) / rows - 47,
      maxRows: 2,
    );
    expect(rows.fold<int>(0, (int n, HomeShelfRow r) => n + r.count), 6);
    expect(rows.single.coverHeight, greaterThan(220));
  });
}
