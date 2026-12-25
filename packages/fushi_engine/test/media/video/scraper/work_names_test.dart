import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:test/test.dart';

/// 名字末尾的裸数字是季号还是作品名（BUG-6452）：刮削与下载共用的三值判据。
void main() {
  for (final (
        String what,
        List<List<String>> main,
        List<String> aliases,
        bool? expected,
      )
      in <(String, List<List<String>>, List<String>, bool?)>[
        (
          '正名就带着数字',
          <List<String>>[
            <String>['Show 2'],
          ],
          <String>['Show'],
          false,
        ),
        (
          '正名没有数字，别名列着续作',
          <List<String>>[
            <String>['Show'],
          ],
          <String>['Show 2'],
          true,
        ),
        (
          '标题与原名各是一种：带数字的算数',
          <List<String>>[
            <String>['Show', 'SHOW 2'],
          ],
          <String>[],
          false,
        ),
        (
          '前一层说得出就不看后一层',
          <List<String>>[
            <String>['Show'],
            <String>['Show 2'],
          ],
          <String>[],
          true,
        ),
        (
          '正名对不上，别名两种都有',
          <List<String>>[
            <String>['某部作品'],
          ],
          <String>['Show', 'Show 2'],
          null,
        ),
        (
          '正名对不上，别名只有带数字的',
          <List<String>>[
            <String>['某部作品'],
          ],
          <String>['Show 2'],
          null,
        ),
        (
          '正名对不上，别名只有不带数字的',
          <List<String>>[
            <String>['某部作品'],
          ],
          <String>['Show'],
          null,
        ),
        (
          '都对不上',
          <List<String>>[
            <String>['某部作品'],
          ],
          <String>[],
          null,
        ),
      ]) {
    test(what, () {
      final WorkNames names = WorkNames(main: main, aliases: aliases);
      expect(names.isSeasonNumber('Show', 2), expected);
      expect(names.headsBefore(3), isEmpty);
    });
  }

  test('以某个数字结尾的名字：正名、别名都列出来', () {
    final WorkNames names = WorkNames(
      main: <List<String>>[
        <String>['Show 2'],
      ],
      aliases: <String>['Other 2', 'Third 22', '2'],
    );
    expect(names.headsBefore(2), <String>['show', 'other']);
  });

  test('正名里写着某个数：不管在哪，小数的一截不算', () {
    bool mentions(String title, int number) => WorkNames(
      main: <List<String>>[
        <String>[title],
      ],
    ).mentions(number);
    expect(mentions('怪獣8号', 8), isTrue);
    expect(mentions('Kaiju No. 8', 8), isTrue);
    expect(mentions('86', 8), isFalse);
    expect(mentions('2.5次元の誘惑', 2), isFalse);
    expect(mentions('2.5次元の誘惑', 5), isFalse);
    expect(
      WorkNames(aliases: <String>['Show 2']).mentions(2),
      isFalse,
      reason: '别名里有续作的叫法',
    );
  });
}
