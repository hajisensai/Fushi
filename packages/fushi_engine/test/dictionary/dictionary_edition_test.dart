import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:fushi_engine/dictionary/dictionary_edition.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

DictionaryEdition _edition(
  String name, {
  String? revision,
  String? index,
  String? content,
  List<DictionaryEdition> over = const <DictionaryEdition>[],
}) => DictionaryEdition(
  name: name,
  revision: revision,
  indexDigest: index,
  contentDigest: content,
  supersedes: over,
);

Map<String, DictionaryEdition> _byName(List<DictionaryEdition> editions) =>
    <String, DictionaryEdition>{
      for (final DictionaryEdition e in editions) e.name: e,
    };

void main() {
  group('compareDictionaryRevisions', () {
    test('写法相同只有数字不同时比数字', () {
      expect(compareDictionaryRevisions('2026-06-01', '2026-05-17'), 1);
      expect(compareDictionaryRevisions('JMdict.3.2', 'JMdict.3.12'), -1);
      expect(compareDictionaryRevisions('5', '5'), 0);
    });

    test('写法不同、没有数字、哈希：分不出先后', () {
      for (final (String?, String?) pair in <(String?, String?)>[
        ('20260601', '2026-05-17'),
        ('1.2', '1.2.1'),
        ('stable', 'beta'),
        ('3fa9', '5fa1'),
        ('1', null),
      ]) {
        expect(
          compareDictionaryRevisions(pair.$1, pair.$2),
          isNull,
          reason: '$pair',
        );
      }
    });
  });

  group('orderAgainst', () {
    test('替代记录定先后，版本号看不出也行', () {
      final DictionaryEdition old = _edition(
        'A',
        revision: 'alpha',
        index: 'i',
      );
      final DictionaryEdition fresh = _edition(
        'A',
        revision: 'beta',
        index: 'j',
      ).replacing(<DictionaryEdition>[old]);
      expect(fresh.orderAgainst(old), DictionaryEditionOrder.newer);
      expect(old.orderAgainst(fresh), DictionaryEditionOrder.older);
    });

    test('版本号相同内容不同：分不出先后，不动', () {
      final DictionaryEdition a = _edition('A', revision: '1', content: 'x');
      final DictionaryEdition b = _edition('A', revision: '1', content: 'y');
      expect(a.orderAgainst(b), DictionaryEditionOrder.undecided);
    });

    test('回退过旧版的两台设备互相说替代了对方：不动', () {
      final DictionaryEdition one = _edition('A', revision: '1');
      final DictionaryEdition two = _edition(
        'A',
        revision: '2',
      ).replacing(<DictionaryEdition>[one]);
      final DictionaryEdition back = one.replacing(<DictionaryEdition>[two]);
      expect(back.supersedes.map((DictionaryEdition e) => e.revision), <String>[
        '2',
      ]);
      expect(back.orderAgainst(two), DictionaryEditionOrder.undecided);
    });

    test('原样重导不留替代记录', () {
      final DictionaryEdition one = _edition('A', revision: '1', index: 'i');
      expect(one.replacing(<DictionaryEdition>[one]).supersedes, isEmpty);
    });
  });

  group('mayRemove', () {
    final DictionaryEdition old = _edition('A [1]', revision: '1', index: 'i');
    final DictionaryEdition fresh = _edition(
      'A [2]',
      revision: '2',
      index: 'j',
    ).replacing(<DictionaryEdition>[old]);

    test('替代记录点名、摘要也相同的旧版可以删', () {
      expect(fresh.mayRemove(old), isTrue);
    });

    test('名字版本号都撞上、内容是另一本的不删；摘要不知道的也不删', () {
      expect(
        fresh.mayRemove(_edition('A [1]', revision: '1', index: 'mine')),
        isFalse,
      );
      expect(fresh.mayRemove(_edition('A [1]', revision: '1')), isFalse);
      expect(
        fresh.mayRemove(_edition('A [0]', revision: '0', index: 'i')),
        isFalse,
      );
    });
  });

  test('版次随元数据与 JSON 来回不变', () {
    final DictionaryEdition fresh = _edition(
      'A [2]',
      revision: '2',
      index: 'j',
    ).replacing(<DictionaryEdition>[_edition('A [1]', revision: '1')]);
    expect(
      DictionaryEdition.fromJson(fresh.toJson()).fingerprint,
      fresh.fingerprint,
    );
    expect(DictionaryEdition.fromMetadata('A', 'not json').supersedes, isEmpty);
  });

  group('planDictionaryTransfer', () {
    final DictionaryEdition oldNamed = _edition('A [1]', revision: '1');
    final DictionaryEdition newNamed = _edition(
      'A [2]',
      revision: '2',
    ).replacing(<DictionaryEdition>[oldNamed]);

    test('同名按新旧定方向', () {
      final DictionaryTransferPlan plan = planDictionaryTransfer(
        local: _byName(<DictionaryEdition>[
          _edition('up', revision: '2'),
          _edition('down', revision: '1'),
          _edition('odd', revision: 'x'),
          _edition('same', revision: '1'),
        ]),
        remote: _byName(<DictionaryEdition>[
          _edition('up', revision: '1'),
          _edition('down', revision: '2'),
          _edition('odd', revision: 'y'),
          _edition('same', revision: '1'),
        ]),
      );
      expect(plan.pushes, <String>['up']);
      expect(plan.updatesRemote, <String>{'up'});
      expect(plan.pulls, <String>['down']);
      expect(plan.undecided, <String>['odd']);
    });

    test('被替代的旧版两个方向都不搬', () {
      final DictionaryTransferPlan onNew = planDictionaryTransfer(
        local: _byName(<DictionaryEdition>[newNamed]),
        remote: _byName(<DictionaryEdition>[oldNamed]),
      );
      expect(onNew.pulls, isEmpty);
      expect(onNew.pushes, <String>['A [2]']);

      final DictionaryTransferPlan onOld = planDictionaryTransfer(
        local: _byName(<DictionaryEdition>[oldNamed]),
        remote: _byName(<DictionaryEdition>[newNamed]),
      );
      expect(onOld.pulls, <String>['A [2]']);
      expect(onOld.pushes, isEmpty);

      final DictionaryTransferPlan onEmpty = planDictionaryTransfer(
        local: const <String, DictionaryEdition>{},
        remote: _byName(<DictionaryEdition>[oldNamed, newNamed]),
      );
      expect(onEmpty.pulls, <String>['A [2]']);
    });

    test('版次读不出来的：同名不动，被点名替代的不拉回来，其余照拉', () {
      final DictionaryTransferPlan plan = planDictionaryTransfer(
        local: _byName(<DictionaryEdition>[newNamed, _edition('B')]),
        remote: _byName(<DictionaryEdition>[
          _edition('A [1]'),
          _edition('B'),
          _edition('C'),
        ]),
        unread: <String>{'A [1]', 'B', 'C'},
      );
      expect(plan.pulls, <String>['C']);
      expect(plan.undecided, isEmpty);
    });

    test('文件丢了的照拉、不推', () {
      final DictionaryTransferPlan plan = planDictionaryTransfer(
        local: _byName(<DictionaryEdition>[
          _edition('A', revision: '1'),
          _edition('ghost'),
        ]),
        lost: <String>{'A', 'ghost'},
        remote: _byName(<DictionaryEdition>[_edition('A', revision: '1')]),
      );
      expect(plan.pulls, <String>['A']);
      expect(plan.pushes, isEmpty);
    });
  });

  test('index.json 摘要不受键序与默认值影响', () {
    expect(
      dictionaryIndexDigest('{"title":"A","revision":"1","isUpdatable":false}'),
      dictionaryIndexDigest('{"revision":"1","author":"","title":"A"}'),
    );
    expect(
      dictionaryIndexDigest('{"title":"A"}'),
      isNot(dictionaryIndexDigest('{"title":"A","author":"me"}')),
    );
  });

  test('来源文件摘要：重新打包不变，内容变了就变', () async {
    final Directory dir = await Directory.systemTemp.createTemp('edition_');
    addTearDown(() => dir.delete(recursive: true));
    Future<String?> digest(String name, List<(String, String)> files) async {
      final Archive archive = Archive();
      for (final (String path, String text) in files) {
        archive.addFile(ArchiveFile.string(path, text));
      }
      final File out = File(p.join(dir.path, name));
      await out.writeAsBytes(ZipEncoder().encode(archive)!);
      return dictionaryArchiveDigest(out);
    }

    final String? first = await digest('a.zip', <(String, String)>[
      ('index.json', '{}'),
      ('term.json', '[1]'),
    ]);
    expect(first, isNotNull);
    expect(
      await digest('b.zip', <(String, String)>[
        ('term.json', '[1]'),
        ('index.json', '{}'),
      ]),
      first,
    );
    expect(
      await digest('c.zip', <(String, String)>[
        ('index.json', '{}'),
        ('term.json', '[2]'),
      ]),
      isNot(first),
    );
  });
}
