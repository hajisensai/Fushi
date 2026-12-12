/// 存储占用的**唯一**一份目录遍历实现（架构重构 D4）。
///
/// 以前同一棵树有四个各写各的递归遍历器：存储页扫描器的整树求和、启动诊断
/// `storage_footprint_log` 的分层求和、字幕任务所有者的逐任务求和、随包组件的求和。
/// 口径（跟不跟符号链接、读不了的项怎么算）各自一份，性能问题也只能逐个抠。现在走树
/// 只有 [walkStorageTreeSync] 一处，别的都是它的投影：
///
/// - [treeBytesSync] / [pathsBytesSync] / [treesBytesSync]：整树字节数；
/// - [treeFilesSync] / [measureTreeFiles]：逐个文件的大小与修改时刻（缓存的容量整理）；
/// - [listChildrenSync]：一个根的直接子项与各自的整树字节数（占用快照的一层）；
/// - [measureTreeDetailSync]：总量 + 浅层目录分项 + 大文件（启动诊断日志）。
///
/// 带 `Sync` 的全是同步 IO：调用方放后台 isolate 跑（`Isolate.run`），不在 UI isolate
/// 调；只要一个数的调用方（「这个模型占多少」「这部词典多大」）用 [measureTreeBytes]。
/// analyzer 规则 `fushi_tree_bytes_via_storage_walk`（按数据流认「列目录 + 累加列出来的
/// 文件的大小」）与 `fushi/test/storage/storage_usage_snapshot_guard_test.dart`（规则
/// 作用域外的包）钉住「没有第二个列目录求占用的实现」。
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 根目录下的一个直接子项（列举的原始结果）。
class StorageChild {
  const StorageChild({
    required this.path,
    required this.label,
    required this.bytes,
    required this.isFile,
  });

  final String path;

  /// `<根目录名>/<子项名>`。
  final String label;

  /// 整棵子树的字节数。
  final int bytes;

  final bool isFile;
}

/// 走一遍 [root] 这棵树（不跟随符号链接），返回整树字节数。
///
/// 每个目录项单独容错：扫描中途被删 / 无权限的文件与目录跳过（计入 [onUnreadable]），
/// 不炸整棵树。[onFile] 对每个文件调一次，带它的 `stat`（一次系统调用同时拿到大小与
/// 修改时刻）；[onDirectory] 在一个目录走完后调，带它的整树字节数与它在 [root] 下的层数
/// （[root] 自己 = 0）。
int walkStorageTreeSync(
  Directory root, {
  void Function(File file, FileStat stat)? onFile,
  void Function(Directory directory, int depth, int bytes)? onDirectory,
  void Function()? onUnreadable,
}) {
  int walk(Directory dir, int depth) {
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      // 目录被并发删除 / 无权限：这棵子树按 0 算。
      onUnreadable?.call();
      return 0;
    }
    int sum = 0;
    for (final FileSystemEntity e in entries) {
      if (e is Directory) {
        sum += walk(e, depth + 1);
      } else if (e is File) {
        final FileStat stat = e.statSync();
        if (stat.type == FileSystemEntityType.notFound) {
          // 竞态删除 / 无权限：stat 不抛，给 notFound；跳过该文件。
          onUnreadable?.call();
          continue;
        }
        sum += stat.size;
        onFile?.call(e, stat);
      }
    }
    onDirectory?.call(dir, depth, sum);
    return sum;
  }

  return walk(root, 0);
}

/// [path] 的整树字节数：目录按整棵树，文件按它自己，不存在 / 量不出来按 0（占用展示的
/// 口径：读不了的部分不计）。要分清「量不出来」和「真是 0 字节」的用 [exactTreeBytesSync]。
int treeBytesSync(final String path) => _treeBytesSync(path, exact: false) ?? 0;

/// [path] 的整树字节数，量不出来给 null：根路径不在（量的时候刚被删 / 挪走），或树里有
/// 读不了的项（被并发删除、无权限，[walkStorageTreeSync] 的 `onUnreadable`）。受管文件账本
/// 的测量用它：null 原样交给 `ManagedFileLedger.recordMeasured`（保留原值、下一轮再量），
/// 不把「这次没量出来」记成 0 字节（BUG-5818 第三轮复审）。
int? exactTreeBytesSync(final String path) => _treeBytesSync(path, exact: true);

int? _treeBytesSync(final String path, {required bool exact}) {
  final Directory dir = Directory(path);
  if (dir.existsSync()) {
    bool unreadable = false;
    final int bytes = walkStorageTreeSync(
      dir,
      onUnreadable: () => unreadable = true,
    );
    return exact && unreadable ? null : bytes;
  }
  final File file = File(path);
  try {
    if (file.existsSync()) return file.lengthSync();
  } on FileSystemException {
    return exact ? null : 0;
  }
  return exact ? null : 0;
}

/// [path] 的整树字节数，在后台 isolate 里量（[treeBytesSync] 的异步入口）。
Future<int> measureTreeBytes(final String path) =>
    runIsolateWithRoots(() => treeBytesSync(path), debugName: 'tree-bytes');

/// 逐条量 [paths] 的整树字节数（[exactTreeBytesSync] 的口径：量不出来的给 null），结果与
/// [paths] 一一对应。
List<int?> treesBytesSync(final List<String> paths) => <int?>[
  for (final String path in paths) exactTreeBytesSync(path),
];

/// [treesBytesSync] 的异步入口：一批路径在**同一个**后台 isolate 里量完（受管文件账本的
/// 一轮测量，不是每条路径起一个 isolate）。
Future<List<int?>> measureTreesBytes(final List<String> paths) => paths.isEmpty
    ? Future<List<int?>>.value(const <int?>[])
    : runIsolateWithRoots(
        () => treesBytesSync(paths),
        debugName: 'trees-bytes',
      );

/// 多路径求和（每条路径独立容错）。
int pathsBytesSync(final Iterable<String> paths) {
  int total = 0;
  for (final String path in paths) {
    total += treeBytesSync(path);
  }
  return total;
}

/// 树里的一个文件（[treeFilesSync] 的结果，纯数据，可跨 isolate 发送）。
class StorageFileEntry {
  const StorageFileEntry({
    required this.path,
    required this.bytes,
    required this.modified,
    required this.accessed,
  });

  final String path;
  final int bytes;

  /// 最后修改时刻。
  final DateTime modified;

  /// 最后访问时刻（按访问淘汰的缓存命中时自己 `setLastAccessed`，不依赖系统更新 atime）。
  final DateTime accessed;
}

/// [root] 这棵树里的全部文件（不跟随符号链接，读不了的跳过；[root] 不在返回空表）。
///
/// 给容量整理用：按修改 / 访问时刻淘汰到预算以内的缓存要的是逐个文件的大小与时刻，总量
/// 就是它们的 [StorageFileEntry.bytes] 之和——与存储页同一个口径，不再自己列目录量一遍。
List<StorageFileEntry> treeFilesSync(final String root) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return <StorageFileEntry>[];
  final List<StorageFileEntry> out = <StorageFileEntry>[];
  walkStorageTreeSync(
    dir,
    onFile: (File file, FileStat stat) => out.add(
      StorageFileEntry(
        path: file.path,
        bytes: stat.size,
        modified: stat.modified,
        accessed: stat.accessed,
      ),
    ),
  );
  return out;
}

/// [treeFilesSync] 的后台入口（在后台 isolate 里走树）。
Future<List<StorageFileEntry>> measureTreeFiles(final String root) =>
    runIsolateWithRoots(() => treeFilesSync(root), debugName: 'tree-files');

/// 列出 [root] 的**直接子项**并逐个求整树大小。label 带根目录名前缀
/// （`videos/Foo.mkv`、`mpv_shaders/Anime4K_Clamp.glsl`），跨根重名不会混淆。
///
/// 子项之和恒等于整树之和（根目录自身不占字节）。[root] 是单个文件（登记成区域的
/// 状态文件）时，它自己就是唯一的子项。
///
/// [known] 里已有的子项（按路径）不重新量：按区域失效之后，一个根里只有被失效的那几个
/// 子项要重走（`StorageUsageSnapshot`）；已经不在盘上的自然不出现在结果里。
List<StorageChild> listChildrenSync(
  final String root, {
  final Map<String, StorageChild> known = const <String, StorageChild>{},
}) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) {
    final File file = File(root);
    if (!file.existsSync()) return const <StorageChild>[];
    return <StorageChild>[
      known[root] ??
          StorageChild(
            path: root,
            label: p.basename(root),
            bytes: treeBytesSync(root),
            isFile: true,
          ),
    ];
  }
  final List<FileSystemEntity> children;
  try {
    children = dir.listSync(followLinks: false);
  } on FileSystemException {
    // 列举失败（并发删除 / 无权限）：该根没有明细。
    return const <StorageChild>[];
  }
  return <StorageChild>[
    for (final FileSystemEntity child in children)
      known[child.path] ??
          StorageChild(
            path: child.path,
            label: '${p.basename(root)}/${p.basename(child.path)}',
            bytes: treeBytesSync(child.path),
            isFile: child is File,
          ),
  ];
}

/// [measureTreeDetailSync] 的结果（纯数据，可跨 isolate 发送）。
class StorageTreeDetail {
  const StorageTreeDetail({
    required this.totalBytes,
    required this.fileCount,
    required this.unreadable,
    required this.dirs,
    required this.bigFiles,
  });

  final int totalBytes;
  final int fileCount;

  /// 列不了 / stat 不了的目录项个数（权限、竞态删除）。
  final int unreadable;

  /// 浅层且不小于门槛的目录：相对根的路径（`/` 分隔）→ 字节，按大小降序。
  final List<(String, int)> dirs;

  /// 不小于门槛的文件：相对根的路径（`/` 分隔）→ 字节，按大小降序、有条数上限。
  final List<(String, int)> bigFiles;
}

/// 走一遍 [root]，给出总量、根下第 1～[dirDepth] 层里不小于 [dirMinBytes] 的目录、
/// 不小于 [bigFileBytes] 的文件（最多 [bigFileLimit] 条）。
StorageTreeDetail measureTreeDetailSync(
  Directory root, {
  required int dirDepth,
  required int dirMinBytes,
  required int bigFileBytes,
  required int bigFileLimit,
}) {
  final String sep = Platform.pathSeparator;
  final int base = root.path.endsWith(sep)
      ? root.path.length
      : root.path.length + 1;
  String relative(String path) =>
      (path.length > base ? path.substring(base) : path).replaceAll(sep, '/');

  final List<(String, int)> dirs = <(String, int)>[];
  final List<(String, int)> big = <(String, int)>[];
  int files = 0;
  int unreadable = 0;
  final int total = walkStorageTreeSync(
    root,
    onFile: (File file, FileStat stat) {
      final int bytes = stat.size;
      files++;
      if (bytes >= bigFileBytes) big.add((relative(file.path), bytes));
    },
    onDirectory: (Directory dir, int depth, int bytes) {
      if (depth >= 1 && depth <= dirDepth && bytes >= dirMinBytes) {
        dirs.add((relative(dir.path), bytes));
      }
    },
    onUnreadable: () => unreadable++,
  );
  // 大小降序；同样大（父目录只含一个子目录）按路径升序，父目录在前——`List.sort` 不稳定。
  int bySizeDesc((String, int) a, (String, int) b) {
    final int bySize = b.$2.compareTo(a.$2);
    return bySize != 0 ? bySize : a.$1.compareTo(b.$1);
  }

  dirs.sort(bySizeDesc);
  big.sort(bySizeDesc);
  return StorageTreeDetail(
    totalBytes: total,
    fileCount: files,
    unreadable: unreadable,
    dirs: dirs,
    bigFiles: big.length > bigFileLimit ? big.sublist(0, bigFileLimit) : big,
  );
}
