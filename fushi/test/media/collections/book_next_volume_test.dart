import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/collections/book_continue.dart';
import 'package:fushi/src/media/collections/book_next_volume.dart';
import 'package:fushi/src/media/discovery/discovery_shelf_match.dart';

NextVolumeBook<String> _book(
  String title, {
  int percent = 0,
  bool done = false,
  int readAt = 0,
}) => NextVolumeBook<String>(
  item: title,
  title: title,
  facts: BookContinueFacts(
    position: percent,
    duration: 100,
    completed: done,
    readAt: readAt,
  ),
);

List<String> _queries(List<NextVolumeBook<String>> books) => <String>[
  for (final NextVolumeSuggestion<String> s in nextVolumeSuggestions(books))
    s.query,
];

void main() {
  test('书架是空的 / 没有系列：不出', () {
    expect(_queries(<NextVolumeBook<String>>[]), isEmpty);
    expect(
      _queries(<NextVolumeBook<String>>[_book('人間失格', done: true, readAt: 9)]),
      isEmpty,
    );
  });

  test('读完最新一卷：给下一卷，锚点是读完的那卷', () {
    final NextVolumeSuggestion<String> s = nextVolumeSuggestions(
      <NextVolumeBook<String>>[
        _book('無職転生 24', done: true, readAt: 1),
        _book('無職転生 25', done: true, readAt: 2),
      ],
    ).single;
    expect(s.query, '無職転生 26');
    expect(s.anchor.title, '無職転生 25');
    expect(bookVolumeSlotLabel(s.anchorSlot), '25');
  });

  test('读到一半也给下一卷', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('葬送のフリーレン 1', percent: 50, readAt: 1),
      ]),
      <String>['葬送のフリーレン 2'],
    );
  });

  test('一卷都没开读：不出', () {
    expect(_queries(<NextVolumeBook<String>>[_book('無職転生 1')]), isEmpty);
  });

  test('中间缺卷：给缺的那一卷', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('無職転生 1', done: true, readAt: 1),
        _book('無職転生 2', done: true, readAt: 2),
        _book('無職転生 4'),
      ]),
      <String>['無職転生 3'],
    );
  });

  test('下一卷已在书架还没读：该读它，不用找', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('無職転生 1', done: true, readAt: 2),
        _book('無職転生 2'),
      ]),
      isEmpty,
    );
  });

  test('回头重读第 1 卷：跳过后面读完的卷', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('無職転生 1', percent: 30, readAt: 9),
        _book('無職転生 2', done: true, readAt: 2),
        _book('無職転生 3', done: true, readAt: 3),
      ]),
      <String>['無職転生 4'],
    );
  });

  test('卷号认不出 / 特典册 / 年份：不出', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('ようこそ実力至上主義の教室へ 外伝', done: true, readAt: 1),
        _book('イラスト年鑑 2023', done: true, readAt: 1),
      ]),
      isEmpty,
    );
  });

  test('分册：上 → 下，出现过中卷则 上 → 中；下册读完且没有卷号不出', () {
    expect(
      _queries(<NextVolumeBook<String>>[_book('海辺のカフカ 上', done: true)]),
      <String>['海辺のカフカ 下'],
    );
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('罪と罰 上', done: true, readAt: 2),
        _book('罪と罰 中', done: true, readAt: 1),
      ]),
      <String>['罪と罰 下'],
    );
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('海辺のカフカ 上', done: true, readAt: 1),
        _book('海辺のカフカ 下', done: true, readAt: 2),
      ]),
      isEmpty,
    );
  });

  test('半卷之后接整卷', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('俺ガイル 6.5', done: true, readAt: 1),
      ]),
      <String>['俺ガイル 7'],
    );
  });

  test('没写卷号的第 1 卷认回系列', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('ソードアート・オンライン アインクラッド', done: true, readAt: 5),
        _book('ソードアート・オンライン2 アインクラッド', done: true, readAt: 1),
      ]),
      <String>['ソードアート・オンライン 3'],
    );
  });

  test('几套书按最近阅读时刻倒序', () {
    expect(
      _queries(<NextVolumeBook<String>>[
        _book('A物語 1', done: true, readAt: 1),
        _book('B物語 3', done: true, readAt: 5),
      ]),
      <String>['B物語 4', 'A物語 2'],
    );
  });

  group('已在书架', () {
    final DiscoveryShelfIndex index = DiscoveryShelfIndex(<String>[
      '無職転生 ～異世界行ったら本気だす～ 25',
      '人間失格',
    ]);
    test('同系列同卷 / 整名相等命中', () {
      expect(index.containsTitle('無職転生 ～異世界行ったら本気だす～ 25.epub'), isTrue);
      expect(index.containsTitle('人間失格.epub'), isTrue);
    });
    test('「Vol.10」的 .10 是卷号不是扩展名；只剥已知的文件扩展名', () {
      final DiscoveryShelfIndex shelf = DiscoveryShelfIndex(<String>[
        'X Vol.10',
        'Dr.STONE',
      ]);
      expect(shelf.containsTitle('X Vol.10'), isTrue);
      expect(shelf.containsTitle('X Vol.10.epub'), isTrue);
      expect(shelf.containsTitle('X Vol. 10'), isTrue);
      expect(shelf.containsTitle('X Vol.11'), isFalse);
      expect(shelf.containsTitle('X Vol.11.cbz'), isFalse);
      expect(shelf.containsTitle('Dr.STONE.azw3'), isTrue);
      expect(shelf.containsTitle('Dr.Slump'), isFalse);
    });
    test('书架名导入时清掉的 CRC 标签，发现结果带着也认得', () {
      expect(index.containsTitle('人間失格 [3574f94a].epub'), isTrue);
    });
    test('别的卷、合集包、空书架不命中', () {
      expect(index.containsTitle('無職転生 ～異世界行ったら本気だす～ 26.epub'), isFalse);
      expect(index.containsTitle('無職転生 ～異世界行ったら本気だす～ 01-25'), isFalse);
      expect(DiscoveryShelfIndex.empty.containsTitle('人間失格'), isFalse);
    });
  });
}
