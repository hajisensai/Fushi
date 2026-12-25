import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:test/test.dart';

/// 名字末尾的裸数字是季号还是作品名（BUG-6452）：刮削与下载共用的三值判据。
void main() {
  for (final (String what, List<List<String>> main, bool? expected)
      in <(String, List<List<String>>, bool?)>[
        (
          '正名就带着数字',
          <List<String>>[
            <String>['Show 2'],
          ],
          false,
        ),
        (
          '正名没有数字',
          <List<String>>[
            <String>['Show'],
          ],
          true,
        ),
        (
          '标题与原名各是一种：带数字的算数',
          <List<String>>[
            <String>['Show', 'SHOW 2'],
          ],
          false,
        ),
        (
          '前一层说得出就不看后一层',
          <List<String>>[
            <String>['Show'],
            <String>['Show 2'],
          ],
          true,
        ),
        (
          '都对不上',
          <List<String>>[
            <String>['某部作品'],
          ],
          null,
        ),
      ]) {
    test(what, () {
      final WorkNames names = WorkNames(main: main);
      expect(names.isSeasonNumber('Show', 2), expected);
    });
  }

  // 正名是别的语言：看正名里有没有这个数，有就是名字的一部分，没有就说不出。
  for (final (String main, String title, int number, bool? expected)
      in <(String, String, int, bool?)>[
        ('巴比伦5号', 'Babylon', 5, false),
        ('怪獣8号', 'Kaiju No.', 8, false),
        ('怪獣８号', 'Kaiju No.', 8, false),
        ('怪獣八号', 'Kaiju No.', 8, false),
        ('怪獸八號', 'Kaiju No.', 8, false),
        ('Kaiju No.8', 'Monster', 8, false),
        ('エリア88', 'Area', 88, false),
        ('十二国記', 'Twelve', 12, null),
        ('某部作品2', 'Show', 2, false),
        ('某部作品 二', 'Show', 2, false),
        ('某部作品II', 'Show', 2, false),
        ('某部作品 Ⅱ', 'Show', 2, false),
        // 季标记不是名字里的数。
        ('某部作品 第2季', 'Show', 2, null),
        ('某部作品 第２期', 'Show', 2, null),
        ('某部作品 第二期', 'Show', 2, null),
        ('某部作品 2期', 'Show', 2, null),
        ('某部作品 Season 2', 'Show', 2, null),
        ('某部作品 2nd Season', 'Show', 2, null),
        ('某部作品 S2', 'Show', 2, null),
        ('某部作品 シーズン2', 'Show', 2, null),
        // 别的数的一截、词里的字不是独立的数。
        ('86', 'Show', 8, null),
        ('2.5次元の誘惑', 'Show', 2, null),
        ('2.5次元の誘惑', 'Show', 5, null),
        ('らんま1/2', 'Ranma', 2, null),
        ('3D彼女', 'Show', 3, null),
        ('三体', 'Santi', 3, null),
        ('五等分の花嫁', 'Gotoubun', 5, null),
        ('SPY×FAMILY', 'Show', 2, null),
        // 正名里有别的数：说明不了末尾这个。
        ('86―エイティシックス―', '86', 2, null),
        // 碰巧同一个数：分不出来，按名字的一部分。
        ('第2の人生', 'X', 2, false),
      ]) {
    test('正名「$main」、文件写「$title $number」→ $expected', () {
      final WorkNames names = WorkNames(
        main: <List<String>>[
          <String>[main],
        ],
      );
      expect(names.isSeasonNumber(title, number), expected);
      expect(names.mentions(number), expected == false);
    });
  }

  test('译名碰巧有这个数，正名里另有不带数字的写法：是季号', () {
    expect(
      WorkNames(
        main: <List<String>>[
          <String>['第2の人生', 'X'],
        ],
      ).isSeasonNumber('X', 2),
      isTrue,
    );
  });
}
