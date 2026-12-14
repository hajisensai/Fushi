/// 存储占用的数据模型（架构重构 D1 的所有者模型 + D4 的占用报告）。
///
/// 「这块数据是什么、占哪些路径、能不能删、怎么删、删之前问用户什么」是**所有者**的
/// 知识：
///
/// - [StorageAreaOwner] 枚举自己的条目（[StorageClaim]：身份、名字、路径、条目级可删
///   性）。路径来自所有者写盘时用的同一套函数，扫描器不猜。
/// - [StorageEntryOwner] 是一条明细的删除原语与呈现：标题、确认文案、能否此刻执行、
///   删除。明细（[StorageEntryUsage]）直接带着它，各个出口只调它，不按种类分流。
/// - 扫描器（`storage_usage_scanner.dart`）只做两件事：把路径求和，再用「区域根的直接
///   子项减去已认领的」生成没人认领的行。
/// - 一轮扫描的产物是一份 [StorageUsageReport]：设置页、控制通道、管理接口（app 与
///   无头服务端）消费的是**同一份**，没有第二套口径。
///
/// 本文件只有类型，不带文案（标题、图标、确认文案在宿主层）与任何具体所有者。
library;

import 'dart:io';

import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/storage/storage_ledger_view.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:path/path.dart' as p;

export 'package:fushi_engine/foundation/storage_area.dart'
    show StorageCategoryId, StorageEntryDeletability;
export 'package:fushi_engine/storage/storage_tree_walk.dart' show StorageChild;

/// 目录求和 / 列举的执行环境（默认 `Isolate.run`；widget 测试的 FakeAsync 区里真
/// isolate 永不完成，测试注同步执行版 `<R>(f) async => f()`）。
typedef StorageIsolateRunner = Future<R> Function<R>(R Function() computation);

/// 一次删除的结果：[failure] 为 null = 全部成功；[changed] = 磁盘确实变了
/// （部分成功也要重扫）。
class StorageEntryDeleteOutcome {
  const StorageEntryDeleteOutcome({
    required this.failure,
    required this.changed,
  });

  /// 原语只报「失败原因 / null」时的统一换算。
  const StorageEntryDeleteOutcome.of(this.failure) : changed = failure == null;

  final String? failure;
  final bool changed;
}

/// 删除前给用户看的确认内容（文案由所有者给，页面只负责弹框）。
class StorageDeletePrompt {
  const StorageDeletePrompt({required this.body, this.actionLabel});

  /// 确认框正文：说清楚删掉的是什么、还能不能找回。
  final String body;

  /// 动作的名字。非 null = 这不是「删某个对象」而是一次整批动作（例如「立即清理」）：
  /// 明细行给文字按钮、确认框用它当确认键；null = 普通的删除图标与「删除」。
  final String? actionLabel;
}

/// 一条明细的所有者：删除原语与呈现。
///
/// 实现方是各域自己的删除链（书走 `ReaderFushiSource.deleteBook`、词典走
/// `DictionaryMaintenanceService.deleteDictionary`…），页面与控制通道经 [deleteStorageEntry] 调它。
///
/// 是 mixin class：同时是区域所有者的（`extends StorageAreaOwner with
/// StorageEntryOwner`）拿到这里的默认实现，接口上新增一个带默认值的成员不必逐个所有者
/// 补一遍。
abstract mixin class StorageEntryOwner {
  const StorageEntryOwner();

  /// 控制通道 `storage.cli.entries` 的 `kind` 列（线上名，冻结）。
  String wireKindOf(StorageEntryUsage entry);

  /// 显示名。默认用条目自带的 label；聚合条目按个数翻译。
  String titleOf(StorageEntryUsage entry) => entry.label;

  /// 删除前的确认内容。只会对可删的明细调用。
  StorageDeletePrompt promptOf(StorageEntryUsage entry);

  /// 这个所有者的明细「此刻能不能删」的判据连同它的变化通知；null = 永远不拦。
  /// 两者收在一个 [StorageEntryBlock] 里，构造时都必填：给了原因就必须交代它会不会
  /// 变、怎么通知，编译器保证成对。出口不点名任何一个所有者。
  StorageEntryBlock? get deleteBlock => null;

  /// 删除原语就是「把这些路径删掉」，没有库行 / 引用要一起处理。只有这样的所有者的
  /// 明细才允许标成 [StorageEntryDeletability.cacheBulk]（[StorageEntryUsage] 构造期
  /// 校验）：一键清缓存因此在结构上绕不过书 / 词典 / 视频各自的删除链。
  bool get deletesPlainFiles => false;

  /// 删除。只会对可删、且 [deleteBlock] 不拦的明细调用。
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry);
}

/// 所有者「此刻不让删」的判据与它的变化通知（[StorageEntryOwner.deleteBlock]）。
final class StorageEntryBlock {
  /// [reasonOf] 与 [changes] 都必填；原因不随时间变（常量）的显式传 `changes: null`。
  const StorageEntryBlock({required this.reasonOf, required this.changes});

  /// 这条明细此刻不能删的原因（例如互联 host 正在运行）；null = 可以。执行端
  /// （[deleteStorageEntry]）会再判一次，不只靠页面把按钮禁掉。
  final String? Function(StorageEntryUsage entry) reasonOf;

  /// [reasonOf] 的答案可能变化时发事件（互联 host 起停、缓存被钉住 / 放开）：页面据此
  /// 重建这个所有者的明细行。null = 原因是常量。
  final Stream<void>? changes;
}

/// 一个类目内的单条可展开条目（一本书 / 一部词典 / 区域根下的一个子项）。
class StorageEntryUsage {
  /// [deletability] 是所有者对这一条的判定（区域只给默认值，见
  /// [StorageAreaPath.entryDeletability]）。进一键清缓存的只能是「删除 = 删路径」的
  /// 所有者的明细，违反直接抛（release 构建同样生效，不是 assert）。
  StorageEntryUsage({
    required this.id,
    required this.label,
    required this.bytes,
    required this.paths,
    required this.owner,
    required this.deletability,
    this.externalPaths = const <String>[],
    this.group,
    this.itemCount = 0,
  }) {
    if (deletability == StorageEntryDeletability.cacheBulk &&
        !owner.deletesPlainFiles) {
      throw ArgumentError(
        'storage entry $id: only plain-file owners may join bulk cache clearing',
      );
    }
  }

  /// 域内主键（EPUB 书 = bookKey，纯字幕书 = `SrtBooks.uid`，词典 = 词典名，
  /// 通用子项 = 绝对路径）。
  final String id;

  /// 无 i18n 的显示名兜底（书名 / 词典名 / `<顶层目录>/<子项名>`）。给人看的名字用
  /// [StorageEntryOwner.titleOf]。
  final String label;

  /// 所有者：删除原语与呈现。
  final StorageEntryOwner owner;

  /// 能不能删、进不进一键清缓存。存储页的「只读明细」就是
  /// [StorageEntryDeletability.no]，不另有一套编码。
  final StorageEntryDeletability deletability;

  /// 该条目占用字节数（多个目录求和）。
  final int bytes;

  /// 参与求和的绝对路径（诊断用；「删除 = 删路径」的所有者删的就是它们）。
  final List<String> paths;

  /// 「引用原文件」的外部路径：桌面导入勾了「引用原文件」时音频留在 app 目录
  /// 之外，既不占应用空间也删不掉。**不计入 [bytes]**，只用于告诉用户「这本书的音频
  /// 在别处」——否则条目显示 0 字节，用户以为音频丢了（BUG-1893）。
  final List<String> externalPaths;

  /// 明细分组名（目前只有视频：所属作品 / 合集名）。同组条目在
  /// [StorageCategoryUsage] 的明细里连续排列，UI 在组首插组头；null = 不分组。
  final String? group;

  /// 聚合条目内含的对象个数，所有者拿它翻译标题 / 判断部分失败；其余条目恒 0。
  final int itemCount;

  bool get deletable => deletability != StorageEntryDeletability.no;

  /// 控制通道的 `kind` 列。
  String get wireKind => owner.wireKindOf(this);

  /// 给人看的名字。
  String get title => owner.titleOf(this);
}

/// 所有者认领的一条：它在盘上是什么、占哪些路径。扫描器据此求和并生成明细。
class StorageClaim {
  const StorageClaim({
    required this.id,
    required this.label,
    required this.owner,
    this.paths = const <String>[],
    this.referencedPaths = const <String>[],
    this.deletability = StorageEntryDeletability.confirm,
    this.bytes,
    this.group,
    this.itemCount = 0,
  });

  final String id;
  final String label;
  final StorageEntryOwner owner;

  /// 所有者自己建的路径（解压正文、persist 目录…），无条件计入这条的体积。
  final List<String> paths;

  /// 库里**记着**的路径（音频文件、视频文件）。它可能是 app 目录里的副本，也可能是
  /// 用户「引用原文件」留在外面的原件：落在所属类目的受管根之内才计入体积，落在外面
  /// 的成为 [StorageEntryUsage.externalPaths]（不占应用空间，也不归存储页删）。
  final List<String> referencedPaths;

  /// 所有者对这一条的可删性判定。
  final StorageEntryDeletability deletability;

  /// 所有者已经量好的字节数（聚合条目：快照残留、同步数据按用途拆分）；null = 由
  /// 扫描器对路径求和。
  final int? bytes;

  final String? group;
  final int itemCount;
}

/// 一轮扫描的上下文：所有者枚举条目时能拿到的东西。
abstract class StorageScanContext {
  /// 内容 / 书库根。
  Directory get documents;

  /// 数据库 / 模型根。
  Directory get support;

  /// 平台的 Application Support 目录（[StorageRootId.platformSupport]）。默认数据根下
  /// 与 [support] 是同一个目录。
  Directory get platformSupport;

  /// 后台执行环境（列目录 / 求和等同步 IO 放这里跑）。
  StorageIsolateRunner get run;

  /// 本轮读到的受管文件账本（宿主没接账本时为 null）。账本登记的区域里，所有者的明细按
  /// 属主取账本条目（[StorageLedgerView.byOwner]），字节数取账本记的（BUG-5818）。
  StorageLedgerView? get ledger;

  /// [root] 的直接子项（每轮扫描只列一次，所有者与扫描器共用同一份）。
  Future<List<StorageChild>> childrenOf(String root);

  /// 缓存 / 临时根的直接子项（同上，只列一次）。
  Future<List<StorageChild>> cacheChildren();

  /// 所有者自己对 [areaPath] 这棵树做的测量（按用途拆分、按任务列举…）：结果是磁盘
  /// 状态的纯函数，按区域记进快照——[areaPath] 没被失效（[StorageUsageSnapshot.invalidate]）
  /// 就不重新量。[measure] 自己负责不占主 isolate（异步 IO / 自己起 isolate）；同步
  /// 计算用 [computedUnder]。
  Future<T> measuredUnder<T extends Object>(
    String areaPath,
    Future<T> Function() measure,
  );

  /// 同 [measuredUnder]，[compute] 是同步 IO，由上下文经 [run] 放后台。
  ///
  /// [compute] 会被发给另一个 isolate，**只能捕获能跨 isolate 的值**（路径字符串、
  /// const 配置）。所有者不要自己写 `measuredUnder(root, () => context.run(...))`：
  /// 那样外层闭包捕获了 `context`，同一个函数里的内层闭包与它共用捕获上下文，整个扫描
  /// 上下文（里面有进行中的 Future）会被一起发过去，`Isolate.run` 直接抛「unsendable」。
  Future<T> computedUnder<T extends Object>(
    String areaPath,
    T Function() compute,
  );
}

/// 一个存储类目里某类数据的所有者：枚举自己的条目。
///
/// 每条认领指明它的 [StorageEntryOwner]（通常就是实现方自己，或它名下按数据种类分的
/// 几个原语）。
abstract class StorageAreaOwner {
  const StorageAreaOwner();

  /// 认领的条目归哪个类目。
  StorageCategoryId get category;

  /// 这个所有者**整个**负责枚举的区域：区域里的每个文件都落在它的某条认领里（它自己
  /// 决定展开到哪一层、每条能不能删）。扫描器不再列这些区域的直接子项，也不为它们
  /// 生成「没人认领」的行。默认没有：所有者只认领自己认识的条目，剩下的由扫描器铺开。
  Set<StorageArea> get exhaustiveAreas => const <StorageArea>{};

  /// 枚举自己的条目。重活经 [StorageScanContext.run] 放后台。
  Future<List<StorageClaim>> enumerate(StorageScanContext context);
}

/// 一次存储扫描用到的全部所有者（app 由 `StorageUsageActions.owners` 装配，无头服务端
/// 见 fushi_server `server_storage_usage.dart`）。
class StorageOwners {
  const StorageOwners({required this.areaOwners, required this.files});

  /// 枚举条目的所有者。
  final List<StorageAreaOwner> areaOwners;

  /// 没有所有者认领的磁盘子项的兜底所有者（删除 = 删路径；可删与否来自区域登记）。
  final StorageEntryOwner files;

  Iterable<StorageAreaOwner> of(StorageCategoryId category) =>
      areaOwners.where((StorageAreaOwner o) => o.category == category);
}

/// 明细能不能删：所有者在条目上给的可删性（只读子项删它就是绕过护栏的裸删）。
bool isStorageEntryDeletable(StorageEntryUsage entry) => entry.deletable;

/// 删一条明细（页面与控制通道共用，确认由调用方负责）：交给它的所有者。
/// 只读明细抛 [StateError]；所有者此刻不让删（[StorageEntryOwner.deleteBlock]）
/// 时不执行，原因作为失败返回。
Future<StorageEntryDeleteOutcome> deleteStorageEntry(
  StorageEntryUsage entry,
) async {
  if (!entry.deletable) throw StateError('read-only entry');
  final String? blocked = entry.owner.deleteBlock?.reasonOf(entry);
  if (blocked != null) {
    return StorageEntryDeleteOutcome(failure: blocked, changed: false);
  }
  return entry.owner.delete(entry);
}

/// 一个存储类目的占用。
class StorageCategoryUsage {
  const StorageCategoryUsage({
    required this.id,
    required this.bytes,
    this.entries = const <StorageEntryUsage>[],
    this.unmeasured = 0,
  });

  final StorageCategoryId id;

  /// 本类目里受管文件账本还没测过大小的条目数（BUG-5818）：> 0 时 [bytes] 还不全，页面
  /// 显示「测量中」，扫描已唤醒对账去补。
  final int unmeasured;

  /// 类目总字节数 = 类目根整树（孤儿目录、未入库残留也如实计入）。可能大于 [entries]
  /// 之和的唯一情形：所有者认领的路径比直接子项深、同一个子项里还有没人认领的字节。
  final int bytes;

  /// 可展开明细：所有者认领的条目 + 没人认领的直接子项。
  final List<StorageEntryUsage> entries;
}

/// 一轮扫描的完整结果（D4）：全部类目，按登记顺序。设置页、控制通道、管理接口消费的
/// 都是这一个对象。
class StorageUsageReport {
  StorageUsageReport({
    required List<StorageCategoryUsage> categories,
    required this.scannedAt,
  }) : categories = List<StorageCategoryUsage>.unmodifiable(categories);

  /// 全部类目，按 [StorageCategoryId] 的声明顺序（每个类目恰好一项）。
  final List<StorageCategoryUsage> categories;

  /// 这份报告是什么时候出的。有所有者负责失效的类目可能沿用更早的测量
  /// （见 `StorageUsageSnapshotService.track`）。
  final DateTime scannedAt;

  int get totalBytes => categories.fold<int>(
    0,
    (int sum, StorageCategoryUsage u) => sum + u.bytes,
  );

  /// [id] 类目（每个类目都在）。
  StorageCategoryUsage category(StorageCategoryId id) =>
      categories.firstWhere((StorageCategoryUsage u) => u.id == id);

  /// 按体积降序（同体积按声明顺序）——列表出口用。
  List<StorageCategoryUsage> get categoriesBySize =>
      categories.toList()
        ..sort((StorageCategoryUsage a, StorageCategoryUsage b) {
          final int byBytes = b.bytes.compareTo(a.bytes);
          return byBytes != 0 ? byBytes : a.id.index.compareTo(b.id.index);
        });

  /// 管理接口的线上形态（`GET /api/admin/storage/usage`，app 与无头服务端同一条）：
  /// 类目合计。字段只增不改。
  Map<String, Object?> toWire() => <String, Object?>{
    'totalBytes': totalBytes,
    'scannedAt': scannedAt.toUtc().toIso8601String(),
    'categories': <Map<String, Object?>>[
      for (final StorageCategoryUsage u in categories)
        <String, Object?>{
          'id': u.id.name,
          'bytes': u.bytes,
          'entries': u.entries.length,
          'unmeasured': u.unmeasured,
        },
    ],
  };
}

/// 一条认领的路径拆解结果（[resolveStorageClaimPaths] 的产物）。
class StorageClaimPaths {
  const StorageClaimPaths({required this.counted, required this.external});

  /// 计入体积的绝对路径：已去重、去嵌套。
  final List<String> counted;

  /// 落在受管根之外的引用路径。见 [StorageEntryUsage.externalPaths]。
  final List<String> external;
}

/// [path] 是否等于或位于 [roots] 中任一根之内（空路径/空根跳过）。
bool isWithinAnyStorageRoot(final List<String> roots, final String path) {
  if (path.isEmpty) return false;
  final String target = p.canonicalize(path);
  for (final String root in roots) {
    if (root.isEmpty) continue;
    final String base = p.canonicalize(root);
    if (p.equals(base, target) || p.isWithin(base, target)) return true;
  }
  return false;
}

/// 去掉重复路径与**被别的路径包住**的路径（保持原序）。
///
/// 一条认领的路径常常互相重叠：有声书的 `audioRoot` 是目录、`audioPathsJson` 是它下面
/// 的文件，本地导入的 persist 目录又常常与 `audioRoot` 是同一个目录——不去嵌套就会把
/// 同一堆字节数两次三次。
///
/// 复杂度 O(n · 路径深度)：每条路径只 [p.canonicalize] 一次，重复靠 Set 判，
/// 嵌套靠沿规范化路径逐级取父目录查 Set。有声书的文件清单一本几百上千条，两两比较、
/// 每对都重新规范化是 O(n²) 次 canonicalize，开存储页时整窗冻结十秒级
/// （storage-scan-ui-freeze）。
List<String> _dedupeNestedPaths(final List<String> paths) {
  final List<String> kept = <String>[];
  final List<String> canonical = <String>[];
  final Set<String> seen = <String>{};
  for (final String path in paths) {
    if (path.isEmpty) continue;
    final String key = p.canonicalize(path);
    if (!seen.add(key)) continue;
    kept.add(path);
    canonical.add(key);
  }
  return <String>[
    for (int i = 0; i < kept.length; i++)
      if (!_hasProperAncestorIn(seen, canonical[i])) kept[i],
  ];
}

/// 规范化路径 [canonicalPath] 的某个**真祖先**目录是否在 [canonicalSet] 里。
/// 两边都是 [p.canonicalize] 的产物，父目录逐级 [p.dirname] 得到的仍是同一口径，
/// 与 `p.isWithin(祖先, canonicalPath)` 等价。
bool _hasProperAncestorIn(
  final Set<String> canonicalSet,
  final String canonicalPath,
) {
  String current = canonicalPath;
  while (true) {
    final String parent = p.dirname(current);
    if (parent == current) return false;
    if (canonicalSet.contains(parent)) return true;
    current = parent;
  }
}

/// 把一条 [claim] 的路径拆成「计入体积的」与「外部引用的」两组。
///
/// [managedRoots] 是它所属类目的受管根。[StorageClaim.paths] 无条件计入；
/// [StorageClaim.referencedPaths] 只有落在受管根之内才计入——落在外面的是「引用原文件」
/// 导入，本来就不占应用空间、也删不掉，计进去就是假账（而类目总量同样扫不到它，
/// 明细之和就会大于类目总量）。
StorageClaimPaths resolveStorageClaimPaths({
  required final StorageClaim claim,
  required final List<String> managedRoots,
}) {
  final List<String> inside = <String>[];
  final List<String> external = <String>[];
  for (final String path in claim.referencedPaths) {
    if (path.isEmpty) continue;
    (isWithinAnyStorageRoot(managedRoots, path) ? inside : external).add(path);
  }
  return StorageClaimPaths(
    counted: _dedupeNestedPaths(<String>[
      for (final String path in claim.paths)
        if (path.isNotEmpty) path,
      ...inside,
    ]),
    external: _dedupeNestedPaths(external),
  );
}

/// 视频明细的排序：同组（同一部作品）连续排列，组按组内总字节降序；组内按标题
/// 自然序（第 2 集在第 10 集前）；无组的单条视频按自身字节参与组间排序。
List<StorageEntryUsage> orderGroupedStorageEntries(
  final List<StorageEntryUsage> entries,
) {
  final Map<String, List<StorageEntryUsage>> buckets =
      <String, List<StorageEntryUsage>>{};
  final List<List<StorageEntryUsage>> units = <List<StorageEntryUsage>>[];
  for (final StorageEntryUsage e in entries) {
    final String? group = e.group;
    if (group == null) {
      units.add(<StorageEntryUsage>[e]);
      continue;
    }
    final List<StorageEntryUsage>? bucket = buckets[group];
    if (bucket != null) {
      bucket.add(e);
    } else {
      final List<StorageEntryUsage> created = <StorageEntryUsage>[e];
      buckets[group] = created;
      units.add(created);
    }
  }
  int total(List<StorageEntryUsage> unit) =>
      unit.fold<int>(0, (int sum, StorageEntryUsage e) => sum + e.bytes);
  for (final List<StorageEntryUsage> unit in units) {
    unit.sort(
      (StorageEntryUsage a, StorageEntryUsage b) =>
          naturalCompare(a.label, b.label),
    );
  }
  units.sort(
    (List<StorageEntryUsage> a, List<StorageEntryUsage> b) =>
        total(b).compareTo(total(a)),
  );
  return <StorageEntryUsage>[
    for (final List<StorageEntryUsage> unit in units) ...unit,
  ];
}

/// 人类可读字节数（存储页统一口径：1024 进制，两位小数以内）。
String formatStorageBytes(final int bytes) {
  if (bytes < 1024) return '$bytes B';
  const List<String> units = <String>['KB', 'MB', 'GB', 'TB'];
  double v = bytes / 1024;
  int u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v /= 1024;
    u++;
  }
  return '${v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1)} ${units[u]}';
}
