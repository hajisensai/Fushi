/// 存储页读受管文件账本（第 3 批 D3，BUG-5818）：账本登记的区域（书解压目录、有声书持久
/// 目录、视频封面 / 字幕副本、游戏封面）的总量与明细取账本记的字节，不再整树走盘；
/// 账本字节沿用到属主行变动为止（属主行一写，库触发器把它引用的条目清成待测）：待测的
/// 条目让存储页显示「测量中」；存储页打开时经 [StorageLedgerView.requestMeasure] 让回收器
/// 只补量待测的条目，写回了再重读。
///
/// 账本之外的东西（区域里没登记的残留、非受管区域）照旧由扫描器整树测量。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

/// 账本里一条最外层的在盘条目，路径已换成本机绝对路径。
class StorageLedgerEntry {
  const StorageLedgerEntry({
    required this.path,
    required this.areaId,
    required this.isDir,
    required this.bytes,
    required this.owners,
  });

  /// 本机绝对路径。
  final String path;

  /// 所在区域（`StorageArea.id`）。
  final String areaId;

  final bool isDir;

  /// 整棵树的字节数；null = 还没测过。
  final int? bytes;

  /// 引用它（或它里面登记过的文件）的属主。
  final Set<ManagedFileOwner> owners;
}

/// 一轮扫描读到的账本快照。
class StorageLedgerView {
  StorageLedgerView({
    required this.areaIds,
    required List<StorageLedgerEntry> entries,
    required this.requestMeasure,
  }) : entries = List<StorageLedgerEntry>.unmodifiable(entries);

  /// 占用由账本给出的区域（[managedLedgerAreaIds]）。
  final Set<String> areaIds;

  final List<StorageLedgerEntry> entries;

  /// 让回收器补量待测的账本条目（`ManagedFileKeeper.requestMeasure`）；返回是否改了账本
  /// （改了，调用方重读一次就拿到新字节）。
  final Future<bool> Function() requestMeasure;

  late final Map<String, StorageLedgerEntry> _byPath =
      <String, StorageLedgerEntry>{
        for (final StorageLedgerEntry e in entries) p.normalize(e.path): e,
      };

  /// [path] 处的账本条目（按规范化路径比，列目录得到的路径与根表解析出的路径分隔符
  /// 写法可以不同）。
  StorageLedgerEntry? at(String path) => _byPath[p.normalize(path)];

  /// [owner] 引用的条目（存储页按属主聚合明细）。
  late final Map<ManagedFileOwner, List<StorageLedgerEntry>> byOwner = () {
    final Map<ManagedFileOwner, List<StorageLedgerEntry>> out =
        <ManagedFileOwner, List<StorageLedgerEntry>>{};
    for (final StorageLedgerEntry e in entries) {
      for (final ManagedFileOwner owner in e.owners) {
        (out[owner] ??= <StorageLedgerEntry>[]).add(e);
      }
    }
    return out;
  }();
}

/// 读 [ledger] 的最外层在盘条目（经 [rootRegistry] 换成本机路径；解析不了的根跳过）。
Future<StorageLedgerView> readStorageLedgerView(
  ManagedFileLedger ledger, {
  required Future<bool> Function() requestMeasure,
}) async => StorageLedgerView(
  areaIds: managedLedgerAreaIds(),
  entries: <StorageLedgerEntry>[
    for (final ManagedUsageEntry e in await ledger.usageEntries())
      if (rootRegistry.tryResolve(e.key.stored) case final String path)
        StorageLedgerEntry(
          path: path,
          areaId: e.areaId,
          isDir: e.isDir,
          bytes: e.bytes,
          owners: e.owners,
        ),
  ],
  requestMeasure: requestMeasure,
);
