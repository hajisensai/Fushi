/// 存储占用扫描器（架构重构 D4）：把占用快照投影成一份 [StorageUsageReport]。
///
/// 只读：本文件**不做任何删除**，也**不知道任何所有者的落盘规则**。它只做两件事：
///
/// 1. 把所有者认领的条目（[StorageClaim]）的路径求和；
/// 2. 把登记区域根下「没人认领」的直接子项铺成明细——让漏算在结构上无法隐藏
///    （BUG-2096：删书留下的孤儿目录、导入残留只活在「类目总量 − 明细之和」的差里，
///    页面从不显示那个差）。
///
/// 一条明细是谁的、能不能删、怎么删，都在它的 [StorageEntryOwner] 上；没人认领的子项
/// 归兜底的文件所有者，可删性取所在区域的登记值（[StorageAreaPath.entryDeletability]），
/// 区域之外的根取根的登记值（[StorageRootId.unregisteredEntryDeletability]）。扫描器
/// 自己不写可删性。
///
/// 类目由宿主的受管存储区域登记表（[StorageUsageHost.areas]）派生：每个登记区域归属且
/// 只归属一个类目，support 根整体归「数据库与内部数据」，其中登记到别的类目的区域单独
/// 拆出。平台 support 目录与 [StorageUsageHost.areaOnlyRoots] 里的根只算登记过的区域：
/// 那里没登记的东西不归 Fushi 管。
///
/// 磁盘 IO 全部经 [StorageUsageHost.run] 放后台，且只补快照里缺的部分
/// （`storage_usage_snapshot.dart`）；走树的实现只有 `storage_tree_walk.dart` 一份。
///
/// 受管文件账本登记的区域（[StorageUsageHost.ledger]，BUG-5818）不整树走盘：账本里最外层
/// 条目的字节取账本记的（区域根的直接子项是账本条目时直接用它、认领路径是账本条目时也
/// 一样），只有账本之外的子项（没登记的残留）才量；账本还没测过的条目按 0 计、类目记
/// [StorageCategoryUsage.unmeasured] 并唤醒一次测量。账本字节每轮扫描现取，**不写进占用
/// 快照**：快照只存走盘量出来的数（撤掉账本后的那一轮要整树重量，不能沿用账本给的数）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/storage/storage_ledger_view.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot.dart';
import 'package:path/path.dart' as p;

/// 一个宿主（app / 无头服务端）的存储布局：登记表 + 各个根在哪。
class StorageUsageHost {
  const StorageUsageHost({
    required this.areas,
    required this.documentsRoot,
    required this.supportRoot,
    required this.platformSupportRoot,
    required this.cacheRoots,
    required this.documentsRootIsOwned,
    required this.sharedDocumentsRoots,
    required this.run,
    this.areaOnlyRoots = const <StorageRootId, String>{},
    this.ledger,
  });

  /// 受管存储区域登记表。
  final StorageAreaRegistry areas;

  final Future<Directory> Function() documentsRoot;
  final Future<Directory> Function() supportRoot;

  /// 平台的 Application Support 目录；默认数据根下与 support 根是同一个目录。
  final Future<Directory> Function() platformSupportRoot;

  /// 整根都属于本宿主的缓存 / 临时根（BUG-1905）：根下每个直接子项都会被列成可删的
  /// 缓存明细，所以**只许放确实独占的目录**。例外是根下的进程会话目录
  /// （`fushi_sessions`，fushi_core `scratch_root.dart`）：按会话拆开，还有进程在用的
  /// 会话只读，持锁方已死的才可删。
  final Future<List<Directory>> Function() cacheRoots;

  /// documents 根是不是本宿主专属的容器（老扁平布局下它是用户自己的 Documents，
  /// 「其他未归类」恒为 0）。
  final Future<bool> Function() documentsRootIsOwned;

  /// documents 根**之外**、但整个归本宿主的根（iOS 的平台 Documents）：直接子项全部进
  /// 「其他未归类」。
  final Future<List<Directory>> Function() sharedDocumentsRoots;

  /// 后台执行环境。
  final StorageIsolateRunner run;

  /// 只按登记区域统计的根（根 → 路径）：根本身不整个归存储页管，里面登记过的区域各
  /// 算各的类目（无头服务端数据目录顶层的 `sync_data`、`logs`…）。
  final Map<StorageRootId, String> areaOnlyRoots;

  /// 本宿主的受管文件账本（每轮扫描读一次）；null / 返回 null = 没接账本（没有回收器的
  /// 进程），账本区域也整树测量。
  final Future<StorageLedgerView?> Function()? ledger;
}

/// 类目根的直接子项里已经有条目认领了一部分时，剩下的怎么铺。
enum _Residual {
  /// 认领的条目住在哪个直接子项里，那个子项就不再单列（书 / 词典：一本书就是一个
  /// 子目录）。
  hideClaimedChildren,

  /// 每个直接子项扣掉落在它里面的已认领字节，扣完还有剩就列出剩下的（视频：一个
  /// 下载目录里既有库里认识的视频，也有续传 `.part`、封面、没有库行的残留）。
  subtractClaimedBytes,
}

int _sumBytes(final Iterable<StorageEntryUsage> entries) =>
    entries.fold<int>(0, (int sum, StorageEntryUsage e) => sum + e.bytes);

int _sumChildBytes(final Iterable<StorageChild> children) =>
    children.fold<int>(0, (int sum, StorageChild e) => sum + e.bytes);

/// 没人认领的磁盘子项 → 明细。没有域内主键，用绝对路径当身份。
StorageEntryUsage _childEntry(
  final StorageChild child,
  final StorageEntryOwner files,
  final StorageEntryDeletability deletability, {
  final int? bytes,
}) => StorageEntryUsage(
  id: child.path,
  label: child.label,
  bytes: bytes ?? child.bytes,
  paths: <String>[child.path],
  owner: files,
  deletability: deletability,
);

/// [child]（某个区域根的直接子项）所在的区域。
StorageArea? _areaOfChild(
  final Map<String, StorageArea> areaRoots,
  final StorageChild child,
) {
  // 单文件区域：区域根自己就是那个子项（见 [listChildrenSync]）。
  final String parent = p.dirname(child.path);
  final StorageArea? direct = areaRoots[parent] ?? areaRoots[child.path];
  if (direct != null) return direct;
  for (final MapEntry<String, StorageArea> root in areaRoots.entries) {
    if (p.equals(root.key, parent) || p.equals(root.key, child.path)) {
      return root.value;
    }
  }
  return null;
}

/// 把已认领的路径收敛到「根的直接子项」层级，供求差集用。
///
/// 认领的路径可能深于直接子项（有声书音频在 `fushi_books/<bookKey>/…` 之下），而没人
/// 认领的只能按直接子项铺开——两套口径必须先落到同一层级才能相减，否则整个
/// `fushi_books/<bookKey>` 会被当成没人认领，与那本书的条目重复计一遍。[roots] 之外的
/// 路径不归任何根，自然不参与。
Set<String> _topLevelOwners({
  required final Iterable<String> paths,
  required final Iterable<String> roots,
}) {
  final Set<String> owners = <String>{};
  for (final String path in paths) {
    for (final String root in roots) {
      if (!p.isWithin(root, path)) continue;
      final List<String> segments = p.split(p.relative(path, from: root));
      if (segments.isEmpty) continue;
      owners.add(p.join(root, segments.first));
      break;
    }
  }
  return owners;
}

/// [_ScanContext.listAndSize] 发给后台 isolate 的那段计算。在顶层函数里造闭包：它的
/// 捕获上下文里只有这两个参数（都能跨 isolate），不会把扫描上下文带过去。
({Map<String, List<StorageChild>> listed, Map<String, int> sized}) Function()
_listAndSizeJob(
  final Map<String, Map<String, StorageChild>> missingRoots,
  final List<String> missingPaths,
) => () {
  final Map<String, List<StorageChild>> listed = <String, List<StorageChild>>{
    for (final MapEntry<String, Map<String, StorageChild>> e
        in missingRoots.entries)
      e.key: listChildrenSync(e.key, known: e.value),
  };
  final Map<String, int> fresh = <String, int>{
    for (final List<StorageChild> children in listed.values)
      for (final StorageChild child in children) child.path: child.bytes,
  };
  return (
    listed: listed,
    sized: <String, int>{
      for (final String path in missingPaths)
        path: fresh[path] ?? treeBytesSync(path),
    },
  );
};

/// 一轮扫描的上下文：读写同一份 [StorageUsageSnapshot]，缺什么补什么。
class _ScanContext implements StorageScanContext {
  _ScanContext({
    required this.documents,
    required this.support,
    required this.platformSupport,
    required this.run,
    required this.snapshot,
    required this.cacheRootPaths,
    required this.ledger,
  });

  @override
  final Directory documents;
  @override
  final Directory support;
  @override
  final Directory platformSupport;
  @override
  final StorageIsolateRunner run;

  final StorageUsageSnapshot snapshot;
  final List<String> cacheRootPaths;

  @override
  final StorageLedgerView? ledger;

  /// [path]（[root] 的直接子项）是账本条目时，按账本字节造的子项（不走盘）。
  StorageChild? _ledgerChild(final String root, final String path) {
    final StorageLedgerEntry? e = ledger?.at(path);
    if (e == null) return null;
    return StorageChild(
      path: path,
      label: '${p.basename(root)}/${p.basename(path)}',
      bytes: e.bytes ?? 0,
      isFile: !e.isDir,
    );
  }

  /// [root] 的直接子项里是账本条目的那些（列目录时当已知子项，不走它们的树）。
  Map<String, StorageChild> _ledgerChildrenOf(final String root) =>
      <String, StorageChild>{
        for (final StorageLedgerEntry e
            in ledger?.entries ?? const <StorageLedgerEntry>[])
          if (p.equals(p.dirname(e.path), root))
            e.path: _ledgerChild(root, e.path)!,
      };

  /// 本轮正在列的根（同一个根被两个类目同时要时只列一次）。
  final Map<String, Future<List<StorageChild>>> _listing =
      <String, Future<List<StorageChild>>>{};
  final Map<String, Future<Object>> _measuring = <String, Future<Object>>{};

  @override
  Future<List<StorageChild>> childrenOf(final String root) async =>
      (await listAndSize(<String>[root], const <List<String>>[])).children;

  @override
  Future<List<StorageChild>> cacheChildren() async =>
      (await listAndSize(cacheRootPaths, const <List<String>>[])).children;

  @override
  Future<T> measuredUnder<T extends Object>(
    final String areaPath,
    final Future<T> Function() measure,
  ) async {
    final Object? cached = snapshot.measurementOf(areaPath);
    if (cached is T) return cached;
    final Future<Object> pending = _measuring[areaPath] ??= measure().then((
      T value,
    ) {
      snapshot.putMeasurement(areaPath, value);
      return value;
    });
    return (await pending) as T;
  }

  @override
  Future<T> computedUnder<T extends Object>(
    final String areaPath,
    final T Function() compute,
  ) => measuredUnder<T>(areaPath, () => run(compute));

  /// [roots] 的直接子项与 [pathGroups] 每组路径的字节和。快照里已有的不碰盘；缺的根与
  /// 缺的路径放进**同一次**后台调用（几百本书不起几百个 isolate），而且路径正好是这次
  /// 新列出来的某个直接子项时直接取它的字节数，不把同一棵树走两遍。
  Future<({List<StorageChild> children, List<int> sizes})> listAndSize(
    final List<String> roots,
    final List<List<String>> pathGroups,
  ) async {
    final Map<String, Map<String, StorageChild>> missingRoots =
        <String, Map<String, StorageChild>>{
          for (final String root in roots)
            if (snapshot.childrenOf(root) == null &&
                !_listing.containsKey(root))
              root: <String, StorageChild>{
                ...snapshot.knownChildrenOf(root),
                ..._ledgerChildrenOf(root),
              },
        };
    final List<String> missingPaths = <String>{
      for (final List<String> group in pathGroups)
        for (final String path in group)
          if (ledger?.at(path) == null && snapshot.bytesOf(path) == null) path,
    }.toList();
    if (missingRoots.isNotEmpty || missingPaths.isNotEmpty) {
      final Future<
        ({Map<String, List<StorageChild>> listed, Map<String, int> sized})
      >
      work = run(_listAndSizeJob(missingRoots, missingPaths));
      for (final String root in missingRoots.keys) {
        _listing[root] = work.then((
          ({Map<String, List<StorageChild>> listed, Map<String, int> sized}) r,
        ) {
          final List<StorageChild> children = r.listed[root]!;
          // 账本条目的字节不进快照（见库文档）：只存走盘量出来的子项；有账本子项时这一层
          // 记成不完整，下一轮重新列这个根（已知子项不再量，账本子项照样现取账本）。
          final List<StorageChild> measured = <StorageChild>[
            for (final StorageChild child in children)
              if (ledger?.at(child.path) == null) child,
          ];
          snapshot.putChildren(
            root,
            measured,
            complete: measured.length == children.length,
          );
          return children;
        });
      }
      final ({Map<String, List<StorageChild>> listed, Map<String, int> sized})
      done = await work;
      done.sized.forEach(snapshot.putBytes);
    }
    final List<StorageChild> children = <StorageChild>[];
    for (final String root in roots) {
      final Future<List<StorageChild>>? pending = _listing[root];
      // 快照里沿用的子项也换成本轮账本的字节（账本条目的字节以账本为准）。
      for (final StorageChild child
          in pending != null
              ? await pending
              : snapshot.childrenOf(root) ?? const <StorageChild>[]) {
        children.add(_ledgerChild(root, child.path) ?? child);
      }
    }
    return (
      children: children,
      sizes: <int>[
        for (final List<String> group in pathGroups)
          group.fold<int>(
            0,
            (int sum, String path) => sum + (_bytesOf(path) ?? 0),
          ),
      ],
    );
  }

  /// [path] 的整树字节：账本条目取本轮账本（没测过按 0），否则取快照里走盘量的。
  int? _bytesOf(final String path) {
    final StorageLedgerEntry? e = ledger?.at(path);
    if (e != null) return e.bytes ?? 0;
    return snapshot.bytesOf(path);
  }
}

/// 扫一轮：把 [snapshot] 里缺的测量补齐，产出全部类目的报告。
///
/// 条目由 [owners] 里的所有者枚举。[onEnumerateError] 非 null 时，某个所有者枚举失败
/// （例如库读不出来）只上报、该所有者这一轮没有条目，它的东西照常以「没人认领的子项」
/// 出现在类目里；null = 原样抛出。
///
/// 开扫之前先按调用方的口径丢测量：[retain] 非 null = 只留这些区域的根之下的
/// （其余没人负责失效，重新量）；[drop] 里的区域的根整个丢掉（被通知改动过）。
/// 类目按声明顺序一个一个量，量完一个就经 [onCategory] 交出去。
Future<StorageUsageReport> scanStorageUsage({
  required final StorageUsageHost host,
  required final StorageOwners owners,
  required final StorageUsageSnapshot snapshot,
  required final DateTime now,
  final Set<StorageArea>? retain,
  final Set<StorageArea> drop = const <StorageArea>{},
  final void Function(StorageCategoryUsage category)? onCategory,
  final void Function(Object error)? onEnumerateError,
}) async {
  final StorageLedgerView? ledger = await host.ledger?.call();
  final _ScanContext context = _ScanContext(
    ledger: ledger,
    documents: await host.documentsRoot(),
    support: await host.supportRoot(),
    platformSupport: await host.platformSupportRoot(),
    run: host.run,
    snapshot: snapshot,
    cacheRootPaths: _dedupePaths(<String>[
      for (final Directory d in await host.cacheRoots()) d.path,
    ]),
  );
  final _CategoryScan scan = _CategoryScan(
    host: host,
    context: context,
    owners: owners,
    onEnumerateError: onEnumerateError,
  );
  if (retain != null) snapshot.retainUnder(scan.areaRootsOf(retain));
  if (drop.isNotEmpty) {
    snapshot.invalidate(scan.areaRootsOf(drop), restatFiles: true);
  }
  // 账本条目的字节以账本为准：认领路径正好是账本条目时不走盘（[_ScanContext._bytesOf]，
  // 还没测过的按 0 计，类目记待测数、唤醒一轮测量；不写进快照）。
  final Map<StorageCategoryId, int> unmeasured = <StorageCategoryId, int>{};
  for (final StorageLedgerEntry e
      in ledger?.entries ?? const <StorageLedgerEntry>[]) {
    if (e.bytes != null) continue;
    final StorageArea? area = host.areas.byId(e.areaId);
    if (area == null) continue;
    unmeasured[area.category] = (unmeasured[area.category] ?? 0) + 1;
  }
  if (unmeasured.isNotEmpty) unawaited(ledger!.requestMeasure());
  final bool docsOwned = await host.documentsRootIsOwned();
  // 每个类目自己列它的根（同一个根被两个类目要时只列一次，见 [_ScanContext._listing]），
  // 认领路径正好是这次列出来的某个直接子项时（一本书一个目录）不再走盘。不把所有根攒成
  // 一次后台调用：那样第一个类目的数字要等全盘走完才出得来。
  final List<StorageCategoryUsage> categories = <StorageCategoryUsage>[];
  for (final StorageCategoryId id in StorageCategoryId.values) {
    final StorageCategoryUsage usage = (switch (id) {
      StorageCategoryId.database => await scan.database(),
      StorageCategoryId.cache => await scan.cache(),
      StorageCategoryId.backups => await scan.backups(),
      StorageCategoryId.other => await scan.other(docsOwned: docsOwned),
      StorageCategoryId.videoDownloads => await scan.areas(
        id,
        residual: _Residual.subtractClaimedBytes,
      ),
      _ => await scan.areas(id, residual: _Residual.hideClaimedChildren),
    });
    final int pending = unmeasured[id] ?? 0;
    final StorageCategoryUsage counted = pending == 0
        ? usage
        : StorageCategoryUsage(
            id: usage.id,
            bytes: usage.bytes,
            entries: usage.entries,
            unmeasured: pending,
          );
    categories.add(counted);
    onCategory?.call(counted);
  }
  return StorageUsageReport(categories: categories, scannedAt: now);
}

List<String> _dedupePaths(final List<String> paths) {
  final Set<String> seen = <String>{};
  return <String>[
    for (final String path in paths)
      if (seen.add(p.canonicalize(path))) path,
  ];
}

/// 一轮扫描里各类目的算法。所有者的认领每个类目只枚举一次（缓存类目要用备份包
/// 所有者的认领来排除，两个类目共用同一份）。
class _CategoryScan {
  _CategoryScan({
    required this.host,
    required this.context,
    required this.owners,
    required this.onEnumerateError,
  });

  final StorageUsageHost host;
  final _ScanContext context;
  final StorageOwners owners;
  final void Function(Object error)? onEnumerateError;

  StorageAreaRegistry get _registry => host.areas;

  final Map<StorageCategoryId, Future<List<StorageClaim>>> _claims =
      <StorageCategoryId, Future<List<StorageClaim>>>{};

  Future<List<StorageClaim>> _claimsOf(final StorageCategoryId id) =>
      _claims[id] ??= _enumerate(id);

  Future<List<StorageClaim>> _enumerate(final StorageCategoryId id) async {
    final List<StorageClaim> out = <StorageClaim>[];
    for (final StorageAreaOwner owner in owners.of(id)) {
      final void Function(Object error)? report = onEnumerateError;
      if (report == null) {
        out.addAll(await owner.enumerate(context));
        continue;
      }
      try {
        out.addAll(await owner.enumerate(context));
      } catch (e) {
        // 不吞：上报给调用方；这个所有者的东西本轮以「没人认领的子项」出现。
        report(e);
      }
    }
    return out;
  }

  /// [category] 的区域根 → 区域：documents 根下每个直接挂在根下的区域（嵌在别的区域
  /// 里面的不单列，根下那一项归外层区域）的现名与存量旧名各一个根，
  /// support / 平台 support 根下每个区域一个根。「数据库」类目的 support 半边是整个
  /// support 根，由 [database] 单独处理，不在这里——平台 support 目录与 support 根是
  /// 同一个目录时（默认数据根）同理；数据根搬走以后平台目录下归本类目的区域才单列。
  /// [StorageUsageHost.areaOnlyRoots] 下的区域任何类目都单列。
  Map<String, StorageArea> _areaRoots(final StorageCategoryId category) {
    final bool database = category == StorageCategoryId.database;
    final String supportPath = context.support.path;
    final String platformPath = context.platformSupport.path;
    return <String, StorageArea>{
      for (final StorageArea area in _registry.inCategory(
        category,
        StorageRootId.documents,
      ))
        if (area.isTopLevel)
          for (final String path in area.topLevelPathsUnder(
            context.documents.path,
          ))
            path: area,
      if (!database)
        for (final StorageArea area in _registry.inCategory(
          category,
          StorageRootId.support,
        ))
          area.pathUnder(supportPath): area,
      if (!database || !p.equals(platformPath, supportPath))
        for (final StorageArea area in _registry.inCategory(
          category,
          StorageRootId.platformSupport,
        ))
          area.pathUnder(platformPath): area,
      for (final MapEntry<StorageRootId, String> root
          in host.areaOnlyRoots.entries)
        for (final StorageArea area in _registry.inCategory(category, root.key))
          if (area.isTopLevel) area.pathUnder(root.value): area,
    };
  }

  /// [areas] 这些区域在盘上的根（快照按区域保留 / 失效用）。
  List<String> areaRootsOf(final Set<StorageArea> areas) => <String>[
    if (areas.isNotEmpty)
      for (final StorageCategoryId id in StorageCategoryId.values)
        for (final MapEntry<String, StorageArea> root in _areaRoots(id).entries)
          if (areas.contains(root.value)) root.key,
  ];

  /// 一批认领 → 明细，并量出每条的字节数。[managedRoots] 决定引用路径算不算进来
  /// （[resolveStorageClaimPaths]）。
  Future<({List<StorageEntryUsage> entries, List<StorageChild> children})>
  _measure(
    final List<StorageClaim> claims, {
    required final List<String> managedRoots,
    required final List<String> listRoots,
    final bool claimEachPathOnce = false,
  }) async {
    final Set<String> seen = <String>{};
    final List<StorageClaim> kept = <StorageClaim>[];
    final List<StorageClaimPaths> resolved = <StorageClaimPaths>[];
    for (final StorageClaim claim in claims) {
      StorageClaimPaths paths = resolveStorageClaimPaths(
        claim: claim,
        managedRoots: managedRoots,
      );
      if (claimEachPathOnce) {
        // 同一个文件被多条认领时只归第一条，不重复计数；一条认领什么都没占到
        // （文件在受管根之外、或已归别的条目）就不成明细。
        paths = StorageClaimPaths(
          counted: <String>[
            for (final String path in paths.counted)
              if (seen.add(p.canonicalize(path))) path,
          ],
          external: paths.external,
        );
        if (paths.counted.isEmpty) continue;
        if (paths.counted.length > 1) {
          throw ArgumentError(
            'storage claim ${claim.id}: entries of a category whose leftovers '
            'are computed by subtraction must occupy exactly one path',
          );
        }
      }
      kept.add(claim);
      resolved.add(paths);
    }
    final ({List<StorageChild> children, List<int> sizes}) raw = await context
        .listAndSize(listRoots, <List<String>>[
          for (int i = 0; i < kept.length; i++)
            if (kept[i].bytes == null)
              resolved[i].counted
            else
              const <String>[],
        ]);
    return (
      entries: <StorageEntryUsage>[
        for (int i = 0; i < kept.length; i++)
          StorageEntryUsage(
            id: kept[i].id,
            label: kept[i].label,
            bytes: kept[i].bytes ?? raw.sizes[i],
            paths: resolved[i].counted,
            externalPaths: resolved[i].external,
            owner: kept[i].owner,
            deletability: kept[i].deletability,
            group: kept[i].group,
            itemCount: kept[i].itemCount,
          ),
      ],
      children: raw.children,
    );
  }

  /// 登记区域构成的类目：所有者认领的条目 + 区域根下没人认领的直接子项。
  /// 类目总量 = 区域根整树。
  Future<StorageCategoryUsage> areas(
    final StorageCategoryId id, {
    required final _Residual residual,
  }) async {
    final Map<String, StorageArea> areaRoots = _areaRoots(id);
    final List<String> roots = areaRoots.keys.toList();
    // 所有者整个负责的区域不列直接子项：它的认领已经覆盖了整棵树。
    final Set<StorageArea> exhaustive = <StorageArea>{
      for (final StorageAreaOwner owner in owners.of(id))
        ...owner.exhaustiveAreas,
    };
    final List<String> exhaustiveRoots = <String>[
      for (final MapEntry<String, StorageArea> root in areaRoots.entries)
        if (exhaustive.contains(root.value)) root.key,
    ];
    final ({List<StorageEntryUsage> entries, List<StorageChild> children}) m =
        await _measure(
          await _claimsOf(id),
          managedRoots: roots,
          listRoots: <String>[
            for (final String root in roots)
              if (!exhaustiveRoots.contains(root)) root,
          ],
          claimEachPathOnce: residual == _Residual.subtractClaimedBytes,
        );
    // 类目总量 = 列出来的区域根整树 + 所有者整个负责的区域里的认领之和。
    final int totalBytes =
        _sumChildBytes(m.children) +
        _sumBytes(
          m.entries.where(
            (StorageEntryUsage e) => e.paths.any(
              (String path) => isWithinAnyStorageRoot(exhaustiveRoots, path),
            ),
          ),
        );
    StorageEntryDeletability deletabilityOf(final StorageChild child) =>
        _areaOfChild(areaRoots, child)!.entryDeletability;
    switch (residual) {
      case _Residual.hideClaimedChildren:
        final Set<String> claimed = _topLevelOwners(
          paths: <String>[
            for (final StorageEntryUsage e in m.entries) ...e.paths,
          ],
          roots: roots,
        );
        final List<StorageEntryUsage> entries =
            <StorageEntryUsage>[
              ...m.entries,
              for (final StorageChild child in m.children)
                if (!claimed.contains(child.path))
                  _childEntry(child, owners.files, deletabilityOf(child)),
            ]..sort(
              (StorageEntryUsage a, StorageEntryUsage b) =>
                  b.bytes.compareTo(a.bytes),
            );
        return StorageCategoryUsage(
          id: id,
          bytes: totalBytes,
          entries: entries,
        );
      case _Residual.subtractClaimedBytes:
        // 量不出字节的认领（文件已不在盘上）不成明细。
        final List<StorageEntryUsage> claimed = <StorageEntryUsage>[
          for (final StorageEntryUsage e in m.entries)
            if (e.bytes > 0) e,
        ];
        final List<StorageEntryUsage> rest = <StorageEntryUsage>[];
        for (final StorageChild child in m.children) {
          int owned = 0;
          for (final StorageEntryUsage e in claimed) {
            // 这种类目的认领每条只占一个路径（[_measure] 保证），整条字节都在它里面。
            final String path = e.paths.single;
            if (p.equals(child.path, path) || p.isWithin(child.path, path)) {
              owned += e.bytes;
            }
          }
          final int remaining = child.bytes - owned;
          if (remaining <= 0) continue;
          rest.add(
            _childEntry(
              child,
              owners.files,
              deletabilityOf(child),
              bytes: remaining,
            ),
          );
        }
        return StorageCategoryUsage(
          id: id,
          bytes: totalBytes,
          entries: <StorageEntryUsage>[
            ...orderGroupedStorageEntries(claimed),
            ...rest..sort(
              (StorageEntryUsage a, StorageEntryUsage b) =>
                  b.bytes.compareTo(a.bytes),
            ),
          ],
        );
    }
  }

  /// 「数据库与内部数据」：support 根的直接子项（减去登记到别的类目的区域），加上
  /// documents 根下归本类目的区域。所有者在 support 根里认领的东西（主库快照残留聚成
  /// 一条、互联同步数据按用途拆开）替掉对应的子项。
  Future<StorageCategoryUsage> database() async {
    const StorageCategoryId id = StorageCategoryId.database;
    final String supportPath = context.support.path;
    final List<StorageClaim> claims = await _claimsOf(id);
    final List<StorageChild> supportChildren = await context.childrenOf(
      supportPath,
    );
    final Map<String, StorageArea> documentsAreaRoots = _areaRoots(id);
    final ({List<StorageEntryUsage> entries, List<StorageChild> children}) m =
        await _measure(
          claims,
          managedRoots: <String>[supportPath, ...documentsAreaRoots.keys],
          listRoots: documentsAreaRoots.keys.toList(),
        );
    // support 根的直接子项各归哪个区域。平台 support 目录下的区域也在里面：两个根
    // 是同一个目录时（默认数据根）它们就是 support 根的子项；不是同一个目录时路径
    // 对不上，自然不生效。
    final Map<String, StorageArea> supportAreas = <String, StorageArea>{
      for (final StorageArea area in _registry.under(
        StorageRootId.platformSupport,
      ))
        if (area.isTopLevel) area.pathUnder(context.platformSupport.path): area,
      for (final StorageArea area in _registry.under(StorageRootId.support))
        if (area.isTopLevel) area.pathUnder(supportPath): area,
    };
    final Set<String> claimed = _topLevelOwners(
      paths: <String>[for (final StorageEntryUsage e in m.entries) ...e.paths],
      roots: <String>[supportPath, ...documentsAreaRoots.keys],
    );
    final List<StorageEntryUsage> entries =
        <StorageEntryUsage>[
          for (final StorageChild child in m.children)
            if (!claimed.contains(child.path))
              _childEntry(
                child,
                owners.files,
                _areaOfChild(documentsAreaRoots, child)!.entryDeletability,
              ),
          for (final StorageChild child in supportChildren)
            // 登记到别的类目的 support 区域单列（模型、字幕生成任务、子系统缓存）。
            if (!claimed.contains(child.path) &&
                (supportAreas[child.path]?.category ?? id) == id)
              _childEntry(
                child,
                owners.files,
                supportAreas[child.path]?.entryDeletability ??
                    StorageRootId.support.unregisteredEntryDeletability,
              ),
          ...m.entries,
        ]..sort(
          (StorageEntryUsage a, StorageEntryUsage b) =>
              b.bytes.compareTo(a.bytes),
        );
    return StorageCategoryUsage(
      id: id,
      bytes: _sumBytes(entries),
      entries: entries,
    );
  }

  /// 备份包所有者在缓存 / 临时根里认领的路径（两个类目共用）。
  Future<Set<String>> _backupPaths() async => <String>{
    for (final StorageClaim claim in await _claimsOf(StorageCategoryId.backups))
      ...claim.paths,
  };

  /// 缓存与临时文件，两部分：
  ///
  /// 1. BUG-1905：缓存 / 临时根（[StorageUsageHost.cacheRoots]）的直接子项；备份包
  ///    所有者认领的归「备份」类目，本类目的所有者认领的由所有者展开，这里都排除掉
  ///    不重复计数。
  /// 2. support / 平台 support 根下登记成本类目的区域（子系统自己的缓存：朗读合成
  ///    缓存、插图索引…）——与别的类目同一套「所有者认领 + 区域根下没人认领的子项」，
  ///    可删性取区域 / 所有者的登记值（进不进一键清缓存也由它定）。
  Future<StorageCategoryUsage> cache() async {
    const StorageCategoryId id = StorageCategoryId.cache;
    final Set<String> backups = await _backupPaths();
    final StorageEntryDeletability deletability =
        StorageRootId.temp.unregisteredEntryDeletability;
    final StorageCategoryUsage registered = await areas(
      id,
      residual: _Residual.hideClaimedChildren,
    );
    // 缓存根的直接子项里，有所有者认领了它（或它里面的东西）的不再铺成「没人认领」的
    // 行：那一项怎么展开、每条能不能删由所有者定（进程会话：在用的只读）。
    final Set<String> claimed = _topLevelOwners(
      paths: <String>[
        for (final StorageEntryUsage e in registered.entries) ...e.paths,
      ],
      roots: context.cacheRootPaths,
    );
    final List<StorageEntryUsage> entries =
        <StorageEntryUsage>[
          for (final StorageChild child in await context.cacheChildren())
            if (!backups.contains(child.path) && !claimed.contains(child.path))
              _childEntry(child, owners.files, deletability),
          ...registered.entries,
        ]..sort(
          (StorageEntryUsage a, StorageEntryUsage b) =>
              b.bytes.compareTo(a.bytes),
        );
    return StorageCategoryUsage(
      id: id,
      bytes: _sumBytes(entries),
      entries: entries,
    );
  }

  /// 备份：登记成本类目的区域（无头服务端的 `<data_dir>/backups`），或者——没有这样的
  /// 区域时（app）——临时根里上一次导出遗留的备份包（所有者认领）。
  Future<StorageCategoryUsage> backups() async {
    if (_areaRoots(StorageCategoryId.backups).isNotEmpty) {
      return areas(
        StorageCategoryId.backups,
        residual: _Residual.hideClaimedChildren,
      );
    }
    final ({List<StorageEntryUsage> entries, List<StorageChild> children}) m =
        await _measure(
          await _claimsOf(StorageCategoryId.backups),
          managedRoots: const <String>[],
          listRoots: const <String>[],
        );
    return StorageCategoryUsage(
      id: StorageCategoryId.backups,
      bytes: _sumBytes(m.entries),
      entries: m.entries,
    );
  }

  /// BUG-1905：documents 根下**没登记成区域**的顶层项。
  ///
  /// 让漏算无法隐藏：总计是各类目之和，documents 根下没登记成区域的东西若不在这里
  /// 冒出来，页面自己永远发现不了。documents 根不是专属容器时（桌面老扁平安装下它就是
  /// 用户自己的文档文件夹）那里的东西不是本宿主的占用，只算共享根。
  Future<StorageCategoryUsage> other({required final bool docsOwned}) async {
    final Directory docs = context.documents;
    // 与 documents 根重合 / 嵌套的共享根不另算（否则同一份字节记两遍）。
    final List<String> shared = <String>[
      for (final Directory d in await host.sharedDocumentsRoots())
        if (!p.equals(d.path, docs.path) &&
            !p.isWithin(d.path, docs.path) &&
            !p.isWithin(docs.path, d.path))
          d.path,
    ];
    if (!docsOwned && shared.isEmpty) {
      return const StorageCategoryUsage(id: StorageCategoryId.other, bytes: 0);
    }
    final List<StorageChild> docsChildren = docsOwned
        ? await context.childrenOf(docs.path)
        : const <StorageChild>[];
    final List<StorageChild> sharedChildren = (await context.listAndSize(
      shared,
      const <List<String>>[],
    )).children;
    final Set<String> known = _registry.topLevelNamesUnder(
      StorageRootId.documents,
    );
    final StorageEntryDeletability deletability =
        StorageRootId.documents.unregisteredEntryDeletability;
    final StorageEntryOwner files = owners.files;
    final List<StorageEntryUsage> entries =
        <StorageEntryUsage>[
          for (final StorageChild child in docsChildren)
            if (!known.contains(p.basename(child.path)))
              _childEntry(child, files, deletability),
          // 共享根不是 documents 根，登记表对它不成立：里面的东西（收件箱里的原件、
          // 剪辑导出、搬迁失败留下的旧书库项）全算。
          for (final StorageChild child in sharedChildren)
            _childEntry(child, files, deletability),
        ]..sort(
          (StorageEntryUsage a, StorageEntryUsage b) =>
              b.bytes.compareTo(a.bytes),
        );
    return StorageCategoryUsage(
      id: StorageCategoryId.other,
      bytes: _sumBytes(entries),
      entries: entries,
    );
  }
}
