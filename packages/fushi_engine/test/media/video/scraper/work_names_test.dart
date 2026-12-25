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

  // 正名是别的语言：核对不出；另看正名里有没有这个数。
  for (final (String main, String title, int number, bool mentioned)
      in <(String, String, int, bool)>[
        ('巴比伦5号', 'Babylon', 5, true),
        ('怪獣8号', 'Kaiju No.', 8, true),
        ('怪獣８号', 'Kaiju No.', 8, true),
        ('怪獣八号', 'Kaiju No.', 8, true),
        ('怪獸八號', 'Kaiju No.', 8, true),
        ('Kaiju No.8', 'Monster', 8, true),
        ('エリア88', 'Area', 88, true),
        ('十二国記', 'Twelve', 12, false),
        ('某部作品2', 'Show', 2, true),
        ('某部作品 二', 'Show', 2, true),
        ('某部作品II', 'Show', 2, true),
        ('某部作品 Ⅱ', 'Show', 2, true),
        // 季标记不是名字里的数。
        ('某部作品 第2季', 'Show', 2, false),
        ('某部作品 第２期', 'Show', 2, false),
        ('某部作品 第二期', 'Show', 2, false),
        ('某部作品 2期', 'Show', 2, false),
        ('某部作品 Season 2', 'Show', 2, false),
        ('某部作品 2nd Season', 'Show', 2, false),
        ('某部作品 S2', 'Show', 2, false),
        ('某部作品 シーズン2', 'Show', 2, false),
        // 别的数的一截、词里的字不是独立的数。
        ('86', 'Show', 8, false),
        ('2.5次元の誘惑', 'Show', 2, false),
        ('2.5次元の誘惑', 'Show', 5, false),
        ('らんま1/2', 'Ranma', 2, false),
        ('3D彼女', 'Show', 3, false),
        ('三体', 'Santi', 3, false),
        ('キン肉マンII世', 'Kinnikuman', 2, false),
        ('キン肉マンⅡ世', 'Kinnikuman', 2, false),
        ('ルパン三世', 'Lupin', 3, false),
        ('ルパン3世', 'Lupin', 3, false),
        ('五等分の花嫁', 'Gotoubun', 5, false),
        ('SPY×FAMILY', 'Show', 2, false),
        // 正名里有别的数：说明不了末尾这个。
        ('86―エイティシックス―', '86', 2, false),
        // 碰巧同一个数：分不出来。
        ('第2の人生', 'X', 2, true),
      ]) {
    test('正名「$main」里${mentioned ? '有' : '没有'} $number', () {
      final WorkNames names = WorkNames(
        main: <List<String>>[
          <String>[main],
        ],
      );
      expect(names.isSeasonNumber(title, number), isNull);
      expect(names.mentions(number), mentioned);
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
