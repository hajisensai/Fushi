import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show ManagedArea, ManagedAreaTable, kInboxImportsArea, managedLedgerAreaIds;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:test/test.dart';

// 与 app 侧守卫共用同一套扫描口径（只依赖 dart:io 的纯函数）。
import '../../../fushi/test/helpers/source_corpus.dart';
import '../../../fushi/test/helpers/storage_derivation_scan.dart';

/// D1 守卫（服务端半边）：`data_dir` 下的目录从登记表（[kServerStorageAreas]）派生。
///
/// 与 app 侧守卫用**同一条**判据（`storage_derivation_scan.dart` 的 [rootDerivations]：
/// 「根的路径 + 分隔 + 任意段」）。服务端存量的目录已经全部登记成区域（两个宿主都有的
/// 在引擎，服务端独有的在 [ServerStorageArea]）；剩下的派生点按原因列在
/// [_knownRootDerivations]，只许减。
void main() {
  late final List<SourceFile> sources = dartSourcesUnder('lib');

  test('扫描规模哨兵（cwd = packages/fushi_server/）', () {
    expect(sources.length, greaterThanOrEqualTo(80), reason: '实测 110 左右');
  });

  test('已登记区域的目录名不在登记表之外的路径构造里手写', () {
    final Set<String> areaNames = <String>{
      for (final StorageArea a in kServerStorageAreas.areas) ...a.topLevelNames,
    };
    expect(
      registeredNameLiterals(
        sources,
        areaNames: areaNames,
        registryFiles: const <String>{'lib/src/server_paths.dart'},
      ),
      isEmpty,
      reason: '拼路径时手写了已登记区域的目录名，改成从 ServerPaths / 区域取',
    );
  });

  test('没有不经登记表从数据根手拼的目录 / 状态文件', () {
    final ({DerivationCounts added, DerivationCounts stale}) diff = ratchetDiff(
      actual: rootDerivations(sources),
      baseline: _knownRootDerivations,
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '从根的路径后面又手拼了一段。先登记成区域（两个宿主都有的放引擎的 '
          'EngineStorageArea，服务端独有的放 server_paths.dart 的 '
          'ServerStorageArea），再经 ServerPaths.area 取。'
          '_knownRootDerivations 按（文件，所在声明 + 段形态，处数）记，只许减，不是可以往里加的'
          '基线：\n'
          '${describeRootDerivations(sources, diff.added)}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '已经迁走，从 _knownRootDerivations 里删掉：${diff.stale}',
    );
  });

  test('服务端登记表 = 引擎区域 + 服务端独有区域，构造期校验通过', () {
    // 两个宿主共有的区域只有引擎这一份声明（落点与 app 相同），服务端不另给落点。
    expect(
      kServerStorageAreas.areas.whereType<EngineStorageArea>().toSet(),
      EngineStorageArea.values.toSet(),
    );
    // 构造期校验（重复 id / 重复落点 / 缓存根下放非缓存区域）在这里触发。
    expect(kServerStorageAreas.areas, isNotEmpty);
  });

  test('受管文件账本声明的区域都在本宿主的受管区域表里，且不被更深的区域遮住（第 3 批 D3）', () {
    final ManagedAreaTable table = kServerStorageAreas.managedAreas;
    // 账本列声明的区域加按书键派生的持久目录所在区域（BUG-5825）。
    final Set<String> declared = managedLedgerAreaIds();
    expect(declared, isNotEmpty);
    // 服务端不跑 galgame：游戏封面区只在 app 登记，服务端库里即使有同步来的游戏行，
    // 它们的封面也不在服务端的受管区里（账本不登记、不回收）。iOS 收件箱只在 app 上有，
    // 服务端没有那个落点，库里不会有指着它的视频行。只许减。
    const Set<String> appOnly = <String>{'game_covers', kInboxImportsArea};
    for (final String id in declared.difference(appOnly)) {
      final ManagedArea? area = table.byId[id];
      expect(area, isNotNull, reason: '$id 不在受管根上：账本永远登记不到它');
      expect(
        table.areaOf(area!.root, '${area.relativePath}/probe.bin')?.id,
        id,
        reason: '$id 里的文件被认成了别的区域：账本列只收它声明的区域',
      );
    }
  });

  test('账本区域不是 d2/layout_server 的搬迁源或目标：v183 回填按当前布局判区域才成立（第 3 批 D3）', () {
    final ManagedAreaTable table = kServerStorageAreas.managedAreas;
    bool overlaps(String a, String b) =>
        a == b || a.startsWith('$b/') || b.startsWith('$a/');
    for (final String id in managedLedgerAreaIds()) {
      final ManagedArea? area = table.byId[id];
      if (area == null) continue; // app 独有的区域（上一条测试列着）。
      for (final ServerV182Area old in ServerV182Area.values) {
        expect(old.successor.id, isNot(id), reason: '${old.name} 搬进账本区域 $id');
        expect(
          old.root == area.root &&
              overlaps(old.relativePath, area.relativePath),
          isFalse,
          reason: '${old.name} 的旧落点与账本区域 $id 重叠',
        );
      }
    }
  });
}

/// 服务端存量的「根 + 段」派生点，按（文件，键，处数）记；键是 [derivationSiteKey]（所在
/// 声明 + 段形态），不是段原文，改写法不过期（只许减：同一个声明里再写一处同形态的也算
/// 新增）。
///
/// - `server_paths.dart`：根自己的布局——`data_dir` 下的 `documents` / `support` / `tmp` /
///   `cache` 四个根就是在这里定义的，不是根下面的区域。
/// - `backup/server_backup.dart`：`<tmp>/backup-<时间戳>.db` 是备份时主库的一次性快照
///   （临时根整根是缓存）；`p.basename(e.path)` / `name`（两处：换进去的目标与换下来
///   的旧项）是恢复时把暂存目录里的顶层项逐个换进 `data_dir`（搬的是备份包里已有的
///   条目，不是派生新落点）；`...source.split(relative)` 是还原到另一个 `data_dir` 时把
///   落在源数据目录里的来源根（库里已有的根定义）按相对位置接到本机数据目录上。
const DerivationCounts _knownRootDerivations = <String, Map<String, int>>{
  'lib/src/server_paths.dart': <String, int>{
    'ServerPaths.documents（固定名 documents）': 1,
    'ServerPaths.support（固定名 support）': 1,
    'ServerPaths.temp（固定名 tmp）': 1,
    'ServerPaths.appCache（固定名 cache）': 1,
  },
  'lib/src/backup/server_backup.dart': <String, int>{
    'createServerBackup（拼名 backup-…）': 1,
    'restoreServerBackup（表达式）': 3,
    '_rebaseIntoDataDir（表达式）': 1,
  },
};
