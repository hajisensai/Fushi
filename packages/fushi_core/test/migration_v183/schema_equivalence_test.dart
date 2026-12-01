import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/schema_shape.dart';

/// 结构等价守卫（设计 §7.2）：每个入库冻结的发版 fixture 用当前代码升级后，结构与
/// `onCreate` 新装的库等价（列、类型、非空、默认值、主键、CHECK、COLLATE、索引、外键、
/// 触发器、视图）。
///
/// - v182（v3.4.2）：第 3 批 v183 台阶的真实输入；
/// - v104（v2.7.0）：`fushi_core` 成为纯 Dart 后的第一个正式版；
/// - v94（v2.2.4）：支持范围（`kMinSupportedSchemaVersion` = 75）内最老的正式版，
///   走完现有阶梯 94 → 182 再进 v183。
///
/// 失败时把全部差异逐条列出：升级库少一列 / 多一个索引 / 默认值不同，都意味着「老用户
/// 的库」与「新用户的库」从此是两种形状，代码只按其中一种写。
///
/// 唯一的例外是 [kKnownLadderResidue]：已登记 bug、修复前的阶梯残留。豁免是双向的——
/// 残留必须**恰好**出现、且表里没有任何数据；修好后残留消失，守卫会红，提醒删豁免。
void main() {
  late Directory tmp;
  late SchemaShape fresh;
  late int codeVersion;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_v183_shape_');
    fresh = readShape(await freshInstall(tmp));
    final FushiDatabase probe = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    codeVersion = probe.schemaVersion;
    await probe.close();
  });

  tearDownAll(() => deleteTempDir(tmp));

  for (final ReleaseFixture fixture in ReleaseFixture.values) {
    test(
      '${fixture.releaseTag}（schema ${fixture.schemaVersion}）升级后与新装库结构等价',
      () async {
        final Directory dir = Directory(p.join(tmp.path, fixture.name))
          ..createSync();
        final String dbPath = materializeFixture(fixture, dir);
        expect(readUserVersion(dbPath), fixture.schemaVersion);

        await openWithCurrentCode(dir);

        expect(readUserVersion(dbPath), codeVersion);
        final List<String> diff = fresh.diff(readShape(dbPath));

        for (final LadderResidue residue
            in kKnownLadderResidue[fixture] ?? const <LadderResidue>[]) {
          final List<String> residueLines = residue.diffLines;
          expect(
            diff,
            containsAll(residueLines),
            reason:
                '${residue.bug} 的阶梯残留没再出现：bug 修好了就删掉 '
                'kKnownLadderResidue 里 ${fixture.name} 的这一条',
          );
          diff.removeWhere(residueLines.contains);
          final sqlite3.Database db = sqlite3.sqlite3.open(
            dbPath,
            mode: sqlite3.OpenMode.readOnly,
          );
          try {
            for (final String t in residue.extraTables) {
              expect(
                db.select('SELECT count(*) AS n FROM "$t"').first['n'],
                0,
                reason: '${residue.bug} 的残留表 $t 里不该有数据',
              );
            }
          } finally {
            db.close();
          }
        }

        expect(
          diff,
          isEmpty,
          reason:
              '${fixture.releaseTag} 升级出来的库与新装库结构不同（${diff.length} 处）：\n'
              '${diff.join('\n')}',
        );
      },
    );
  }
}

/// 一条已登记 bug 的阶梯残留：升级库比新装库**多出**这些（空）表 / 这些索引。
final class LadderResidue {
  const LadderResidue({
    required this.bug,
    this.extraTables = const <String>{},
    this.extraIndexes = const <String, Set<String>>{},
  });

  /// 登记的 bug 号。
  final String bug;

  /// 新装库没有、升级库多出来的表（必须为空）。
  final Set<String> extraTables;

  /// 表 → 新装库没有、升级库多出来的索引。
  final Map<String, Set<String>> extraIndexes;

  /// 这些残留在 [SchemaShape.diff] 里对应的差异行。
  List<String> get diffLines => <String>[
    for (final String t in extraTables) 'table $t: 新装库没有，升级库多出来',
    for (final MapEntry<String, Set<String>> e in extraIndexes.entries)
      for (final String index in e.value)
        'table ${e.key} index $index: 新装库没有，升级库多出来',
  ];
}

/// v117 步给从来没有 SRS 数据的老库建出 9 张协议 1 的 SRS 空表。
final LadderResidue _legacySrsTables = LadderResidue(
  bug: 'BUG-5717',
  extraTables: kLegacySrsTableDdl.keys.toSet(),
);

/// 已登记 bug、修复前的阶梯残留：该 fixture 升级后比新装库**多出且只多出**这些。
final Map<ReleaseFixture, List<LadderResidue>> kKnownLadderResidue =
    <ReleaseFixture, List<LadderResidue>>{
      ReleaseFixture.v104: <LadderResidue>[_legacySrsTables],
      ReleaseFixture.v94: <LadderResidue>[
        _legacySrsTables,
        // v102 步只在升级路径上建这两条索引，新装库没有。
        const LadderResidue(
          bug: 'BUG-5752',
          extraIndexes: <String, Set<String>>{
            'update_feed_entries': <String>{
              'idx_update_feed_discovered',
              'idx_update_feed_kind_seen',
            },
          },
        ),
      ],
    };
