/// 占用快照（架构重构 D4）：磁盘测量结果的**唯一**一份缓存，按区域分层、按区域失效。
///
/// 以前设置页、控制通道 `storage.cli.*`、管理接口 `/api/admin/storage/usage` 各自起一轮
/// 全量遍历：同一棵 GB 级的树一次会话里被反复走，删一条明细之后整页从头扫。现在测量
/// 结果记在 [StorageUsageSnapshot] 里，三个出口拿到的报告都是它的投影
/// （`storage_usage_scanner.dart`）：
///
/// - **一层 = 一个根的直接子项表**（子项路径 → 整棵子树的字节数）。扫描只补缺的那几层 /
///   那几个子项，已有的不再碰盘。
/// - **按区域失效**（[invalidate]）：删掉 / 改动了某些路径，只丢「包含它的那个直接子项」
///   与落在它里面的测量，同一个根里别的子项、别的根原样保留。
/// - 留多久不看时间：有所有者负责失效的类目留到被通知为止，其余的每次报告前丢掉
///   （[retainUnder]，`StorageUsageSnapshotService.track`）。**不做** mtime 子树复用——
///   目录的 mtime 不随深层文件变化，拿它判「这棵子树没变」会漏算（审计核验已否定）。
library;

import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:path/path.dart' as p;

/// 一个根的直接子项表。
class StorageRootListing {
  StorageRootListing(this.children, {required this.complete});

  /// 子项路径 → 子项。
  final Map<String, StorageChild> children;

  /// false = 有子项被失效过，表里缺它（下次扫描重新列这个根，只量缺的子项）。
  bool complete;
}

class StorageUsageSnapshot {
  final Map<String, StorageRootListing> _roots = <String, StorageRootListing>{};
  final Map<String, int> _pathBytes = <String, int>{};
  final Map<String, Object> _measurements = <String, Object>{};

  bool get isEmpty =>
      _roots.isEmpty && _pathBytes.isEmpty && _measurements.isEmpty;

  /// 整份丢掉（调用方要求全量重扫）。
  void clear() {
    _roots.clear();
    _pathBytes.clear();
    _measurements.clear();
  }

  /// 只留 [roots] 这些根自己与落在它们里面的测量，其余全丢（没人负责失效的区域每次
  /// 报告前重量）。
  void retainUnder(Iterable<String> roots) {
    final List<String> keep = <String>[
      for (final String root in roots) p.canonicalize(root),
    ];
    bool dropped(String key) {
      final String k = p.canonicalize(key);
      for (final String root in keep) {
        if (k == root || p.isWithin(root, k)) return false;
      }
      return true;
    }

    _roots.removeWhere((String key, _) => dropped(key));
    _pathBytes.removeWhere((String key, _) => dropped(key));
    _measurements.removeWhere((String key, _) => dropped(key));
  }

  /// [root] 的完整子项表；没有或不完整返回 null。
  List<StorageChild>? childrenOf(String root) {
    final StorageRootListing? listing = _roots[root];
    return listing == null || !listing.complete
        ? null
        : listing.children.values.toList(growable: false);
  }

  /// [root] 里还留着的子项（重新列举时不必再量的那些）。
  Map<String, StorageChild> knownChildrenOf(String root) =>
      _roots[root]?.children ?? const <String, StorageChild>{};

  /// 记下 [root] 走盘量出来的子项。[complete] 为 false = 表里缺了这个根的某些子项（字节
  /// 不由快照存的账本条目），下次扫描重新列这个根、只量缺的。
  void putChildren(
    String root,
    List<StorageChild> children, {
    bool complete = true,
  }) {
    _roots[root] = StorageRootListing(<String, StorageChild>{
      for (final StorageChild child in children) child.path: child,
    }, complete: complete);
  }

  /// [path] 的整树字节数：单独量过的，或者它正好是某个已列根的直接子项。
  int? bytesOf(String path) =>
      _pathBytes[path] ?? _roots[p.dirname(path)]?.children[path]?.bytes;

  void putBytes(String path, int bytes) => _pathBytes[path] = bytes;

  Object? measurementOf(String areaPath) => _measurements[areaPath];

  void putMeasurement(String areaPath, Object value) =>
      _measurements[areaPath] = value;

  /// [paths] 这些路径在盘上变了（删了 / 写了）：丢掉所有可能受影响的测量。
  ///
  /// - 根等于或位于某条路径之内：整张子项表丢掉；
  /// - 路径位于某个根之内：只丢包含它的那个直接子项，别的子项保留；
  /// - 单独量过的路径、所有者的区域测量：与任一路径相等或互相包含的都丢。
  ///
  /// [restatFiles] 为真时连带丢掉每张表里的**文件**子项——删除原语除了删路径还动了库
  /// （书 / 词典 / 视频的删除链），库文件与它的 WAL 变了多少只有重新 stat 才知道，而
  /// 重新 stat 文件几乎不花时间。
  void invalidate(Iterable<String> paths, {bool restatFiles = false}) {
    final List<String> targets = <String>[
      for (final String path in paths)
        if (path.isNotEmpty) p.canonicalize(path),
    ];
    bool touches(String key) {
      final String k = p.canonicalize(key);
      for (final String t in targets) {
        if (k == t || p.isWithin(t, k) || p.isWithin(k, t)) return true;
      }
      return false;
    }

    final List<String> droppedRoots = <String>[];
    for (final MapEntry<String, StorageRootListing> e in _roots.entries) {
      final String root = p.canonicalize(e.key);
      final StorageRootListing listing = e.value;
      if (restatFiles) {
        final int before = listing.children.length;
        listing.children.removeWhere((_, StorageChild c) => c.isFile);
        if (listing.children.length != before) listing.complete = false;
      }
      for (final String t in targets) {
        if (root == t || p.isWithin(t, root)) {
          droppedRoots.add(e.key);
          break;
        }
        if (!p.isWithin(root, t)) continue;
        final String child = p.join(
          root,
          p.split(p.relative(t, from: root)).first,
        );
        listing.children.removeWhere(
          (String path, _) => p.canonicalize(path) == child,
        );
        // 子项本来就不在表里（新建的）也要重列。
        listing.complete = false;
      }
    }
    droppedRoots.forEach(_roots.remove);
    _pathBytes.removeWhere((String key, _) => touches(key));
    _measurements.removeWhere((String key, _) => touches(key));
  }
}
