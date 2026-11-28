import 'dart:io';
import 'dart:isolate';

import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:path/path.dart' as p;

export 'package:fushi_engine/foundation/storage_area.dart'
    show StorageCategoryId, StorageEntryDeletability;
export 'package:fushi/src/storage/storage_area_owner.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/storage_area_owner.dart';

/// 存储占用扫描服务（设置 → 存储）。
///
/// 只读扫描：本文件**不做任何删除**，也**不知道任何所有者的落盘规则**。它只做两件事：
///
/// 1. 把所有者认领的条目（[StorageClaim]，见 `storage_area_owner.dart`）的路径求和；
/// 2. 把登记区域根下「没人认领」的直接子项铺成明细——让漏算在结构上无法隐藏
///    （BUG-2096：删书留下的孤儿目录、导入残留只活在「类目总量 − 明细之和」的差里，
///    页面从不显示那个差）。
///
/// 一条明细是谁的、能不能删、怎么删，都在它的 [StorageEntryOwner] 上；没人认领的子项
/// 归兜底的文件所有者，可删性取所在区域的登记值（[StorageAreaPath.entryDeletability]），
/// 区域之外的根取根的登记值（[StorageRootId.unregisteredEntryDeletability]）。扫描器
/// 自己不写可删性。
///
/// 类目由受管存储区域登记表派生（D1，`app_storage_areas.dart`）：每个登记区域归属且只
/// 归属一个类目（[StorageArea.category]），support 根整体归「数据库与内部数据」，其中
/// 登记到别的类目的区域（各种模型、字幕生成任务、子系统自己的缓存）单独拆出。平台
/// support 目录（[StorageRootId.platformSupport]）下只算登记过的区域：数据根搬走以后
/// 它不再是 Fushi 的数据根，里面没登记的东西不归这里管。
///
/// 目录求和递归 stat 整棵树（词典是 GB 级），全部经 [Isolate.run] 隔离跑，
/// 绝不在 UI isolate 同步扫。
///
/// 两个兜底类目：
/// - [StorageCategoryId.cache]（BUG-1905）：缓存 / 临时根。iOS 上 `path_provider` 的
///   `getTemporaryDirectory()` 是 `Library/Caches`、`Directory.systemTemp` 是沙盒 `tmp`，
///   两个都要算（系统「文稿与数据」= Documents + Library/* + tmp）；桌面的临时目录全系统
///   共享，不算。判据见 [resolveStorageCacheRoots]。
/// - [StorageCategoryId.other]（BUG-1905）：documents 根下**未登记**的顶层项；只在
///   documents 根是 Fushi 专属容器时才算（老扁平布局下 documents 根是用户自己的
///   Documents，恒为 0）。
class StorageCategoryUsage {
  const StorageCategoryUsage({
    required this.id,
    required this.bytes,
    this.entries = const <StorageEntryUsage>[],
  });

  final StorageCategoryId id;

  /// 类目总字节数 = 类目根整树（孤儿目录、未入库残留也如实计入）。可能大于 [entries]
  /// 之和的唯一情形：所有者认领的路径比直接子项深、同一个子项里还有没人认领的字节。
  final int bytes;

  /// 可展开明细：所有者认领的条目 + 没人认领的直接子项。
  final List<StorageEntryUsage> entries;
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
bool _isWithinAny(final List<String> roots, final String path) {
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
    (_isWithinAny(managedRoots, path) ? inside : external).add(path);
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

/// 随包组件（安装目录内、随安装包携带）的一条展示项。
class BundledComponentUsage {
  const BundledComponentUsage({
    required this.name,
    required this.bytes,
    required this.path,
  });

  /// 目录/文件名（不翻译——它就是磁盘上的名字）。
  final String name;
  final int bytes;
  final String path;
}

/// 同步递归求目录字节数（isolate 入口；每个 entry 单独容错——扫描中途被删/
/// 无权限的文件跳过不炸整树）。
int directorySizeSync(final String path) {
  final Directory dir = Directory(path);
  if (!dir.existsSync()) {
    // 不是目录时按文件算（随包组件里有单文件项）。
    final File f = File(path);
    try {
      return f.existsSync() ? f.lengthSync() : 0;
    } on FileSystemException {
      return 0;
    }
  }
  int total = 0;
  try {
    for (final FileSystemEntity e in dir.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (e is! File) continue;
      try {
        total += e.lengthSync();
      } on FileSystemException {
        // 竞态删除/无权限：跳过该文件。
      }
    }
  } on FileSystemException {
    // 整树列举失败（目录被并发删除等）：返回已累计部分。
  }
  return total;
}

/// isolate 入口：多路径求和（每条路径独立容错）。
int _pathsSizeSync(final List<String> paths) {
  int total = 0;
  for (final String path in paths) {
    total += directorySizeSync(path);
  }
  return total;
}

/// isolate 入口：列出一个根目录的**直接子项**并逐个求大小。label 带根目录名前缀
/// （`videos/Foo.mkv`、`mpv_shaders/Anime4K_Clamp.glsl`），跨根重名不会混淆。
///
/// 子项之和恒等于整树之和（根目录自身不占字节），所以类目总量直接由子项求和得出，
/// 不再额外扫一遍整树。
///
/// 根是单个文件（登记成区域的状态文件）时，它自己就是唯一的子项。
List<StorageChild> _childrenSync(final String root) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) {
    final File file = File(root);
    if (!file.existsSync()) return const <StorageChild>[];
    return <StorageChild>[
      StorageChild(
        path: root,
        label: p.basename(root),
        bytes: directorySizeSync(root),
        isFile: true,
      ),
    ];
  }
  List<FileSystemEntity> children;
  try {
    children = dir.listSync(followLinks: false);
  } on FileSystemException {
    // 整树列举失败（并发删除/无权限）：该根没有明细。
    return const <StorageChild>[];
  }
  return <StorageChild>[
    for (final FileSystemEntity child in children)
      StorageChild(
        path: child.path,
        label: '${p.basename(root)}/${p.basename(child.path)}',
        bytes: directorySizeSync(child.path),
        isFile: child is File,
      ),
  ];
}

/// 一轮扫描的上下文：直接子项清单每个根只列一次，所有者与扫描器共用。
class _ScanContext implements StorageScanContext {
  _ScanContext({
    required this.documents,
    required this.support,
    required this.platformSupport,
    required this.run,
    required Future<List<Directory>> Function() cacheRoots,
  }) : _cacheRoots = cacheRoots;

  @override
  final Directory documents;
  @override
  final Directory support;
  @override
  final Directory platformSupport;
  @override
  final StorageIsolateRunner run;

  final Future<List<Directory>> Function() _cacheRoots;
  final Map<String, Future<List<StorageChild>>> _children =
      <String, Future<List<StorageChild>>>{};
  Future<List<StorageChild>>? _cacheChildren;

  @override
  Future<List<StorageChild>> childrenOf(final String root) =>
      _children[root] ??= run(() => _childrenSync(root));

  @override
  Future<List<StorageChild>> cacheChildren() =>
      _cacheChildren ??= _listCacheChildren();

  Future<List<StorageChild>> _listCacheChildren() async {
    final List<String> roots = <String>[
      for (final Directory d in await _cacheRoots()) d.path,
    ];
    if (roots.isEmpty) return const <StorageChild>[];
    // 缓存 / 临时树是 iOS 上的 GB 级大头：几个根放进同一次后台调用。
    return run(
      () => <StorageChild>[
        for (final String root in roots) ..._childrenSync(root),
      ],
    );
  }

  /// [roots] 的直接子项与 [pathGroups] 每组路径的字节和，尽量放进**同一次**后台调用
  /// （几百本书不起几百个 isolate，也不把同一棵树 stat 两遍）。
  Future<({List<StorageChild> children, List<int> sizes})> listAndSize(
    final List<String> roots,
    final List<List<String>> pathGroups,
  ) async {
    final List<String> missing = <String>[
      for (final String root in roots)
        if (!_children.containsKey(root)) root,
    ];
    final Future<({Map<String, List<StorageChild>> listed, List<int> sizes})>
    work = run(
      () => (
        listed: <String, List<StorageChild>>{
          for (final String root in missing) root: _childrenSync(root),
        },
        sizes: <int>[
          for (final List<String> paths in pathGroups) _pathsSizeSync(paths),
        ],
      ),
    );
    for (final String root in missing) {
      _children[root] = work.then(
        (({Map<String, List<StorageChild>> listed, List<int> sizes}) r) =>
            r.listed[root]!,
      );
    }
    final List<int> sizes = (await work).sizes;
    return (
      children: <StorageChild>[
        for (final String root in roots) ...await _children[root]!,
      ],
      sizes: sizes,
    );
  }
}

class StorageUsageService {
  StorageUsageService({
    Future<Directory> Function()? documentsRoot,
    Future<Directory> Function()? supportRoot,
    Future<Directory> Function()? platformSupportRoot,
    Future<List<Directory>> Function()? cacheRoots,
    Future<bool> Function()? documentsRootIsFushiOwned,
    Future<List<Directory>> Function()? sharedDocumentsRoots,
    StorageIsolateRunner? isolateRunner,
  }) : _documentsRoot = documentsRoot ?? AppPaths.documentsRootDirectory,
       _supportRoot = supportRoot ?? AppPaths.supportRootDirectory,
       // 注入了 support 根（测试 / 无平台通道的调用方）却没给平台目录时，两者按同一个
       // 目录处理——默认数据根下本来就是。
       _platformSupportRoot =
           platformSupportRoot ??
           supportRoot ??
           (() => AppPaths.rootDirectory(StorageRootId.platformSupport)),
       _cacheRoots = cacheRoots ?? _defaultCacheRoots,
       _documentsRootIsFushiOwned =
           documentsRootIsFushiOwned ?? AppPaths.documentsRootIsFushiOwned,
       _sharedDocumentsRoots =
           sharedDocumentsRoots ?? _defaultSharedDocumentsRoots,
       _run = isolateRunner ?? Isolate.run;

  final Future<Directory> Function() _documentsRoot;
  final Future<Directory> Function() _supportRoot;
  final Future<Directory> Function() _platformSupportRoot;

  /// BUG-1905：此前完全没被扫过的第三类根（缓存/临时）。见 [resolveStorageCacheRoots]。
  final Future<List<Directory>> Function() _cacheRoots;

  /// BUG-1905：见 [AppPaths.documentsRootIsFushiOwned]——决定「其他未归类」敢不敢算。
  final Future<bool> Function() _documentsRootIsFushiOwned;

  /// documents 根**之外**、但整个归 app 的根（拍板台 nLXhu0d7gV）：iOS 书库搬出平台
  /// Documents 后，Documents 本身（导入收件箱、剪辑导出 `video_clips`、Hibiki 导出）
  /// 不再落在任何类目里。它的直接子项全部进「其他未归类」（BUG-1905 的兜底口径）。
  final Future<List<Directory>> Function() _sharedDocumentsRoots;

  static Future<List<Directory>> _defaultSharedDocumentsRoots() async =>
      Platform.isIOS
      ? <Directory>[await AppPaths.importInboxDirectory()]
      : const <Directory>[];

  final StorageIsolateRunner _run;

  /// 多路径求和（isolate 隔离）。
  Future<int> sizeOfPaths(final List<String> paths) =>
      _run(() => _pathsSizeSync(paths));

  /// 逐类目扫描，每算完一类就产出一个结果（UI 渐进刷新，慢的词典类目不挡快的类目）。
  ///
  /// 条目由 [owners] 里的所有者枚举。[onEnumerateError] 非 null 时，某个所有者枚举失败
  /// （例如库读不出来）只上报、该所有者这一轮没有条目，它的东西照常以「没人认领的
  /// 子项」出现在类目里；null = 原样抛出。
  Stream<StorageCategoryUsage> scanCategories({
    required final StorageOwners owners,
    final void Function(Object error)? onEnumerateError,
  }) async* {
    final _ScanContext context = _ScanContext(
      documents: await _documentsRoot(),
      support: await _supportRoot(),
      platformSupport: await _platformSupportRoot(),
      run: _run,
      cacheRoots: _cacheRoots,
    );
    final _CategoryScan scan = _CategoryScan(
      context: context,
      owners: owners,
      onEnumerateError: onEnumerateError,
    );
    for (final StorageCategoryId id in StorageCategoryId.values) {
      switch (id) {
        case StorageCategoryId.database:
          yield await scan.database();
        case StorageCategoryId.cache:
          yield await scan.cache();
        case StorageCategoryId.backups:
          yield await scan.backups();
        case StorageCategoryId.other:
          yield await _scanOther(context, owners.files);
        case StorageCategoryId.videoDownloads:
          yield await scan.areas(id, residual: _Residual.subtractClaimedBytes);
        default:
          yield await scan.areas(id, residual: _Residual.hideClaimedChildren);
      }
    }
  }

  /// BUG-1905：要统计的缓存/临时根。判据与理由见 [resolveStorageCacheRoots]。
  static Future<List<Directory>> _defaultCacheRoots() =>
      resolveStorageCacheRoots(
        platform: Platform.isIOS || Platform.isAndroid
            ? StorageCacheRootPlatform.sandboxedMobile
            : Platform.isMacOS
            ? StorageCacheRootPlatform.macOS
            : StorageCacheRootPlatform.sharedTempDesktop,
        tempRoot: AppPaths.tempRootDirectory,
        systemTemp: () => Directory.systemTemp,
        appCacheRoot: AppPaths.appCacheRootDirectory,
      );

  /// BUG-1905：documents 根下**没登记成区域**的顶层项。
  ///
  /// 让漏算无法隐藏：总计是各类目之和，documents 根下没登记成区域的东西若不在这里
  /// 冒出来，页面自己永远发现不了。
  ///
  /// 桌面老扁平安装下 documents 根就是用户自己的文档文件夹，那里的东西不是 app 的
  /// 占用，本类目直接返回 0（见 [AppPaths.documentsRootIsFushiOwned]）。
  Future<StorageCategoryUsage> _scanOther(
    final _ScanContext context,
    final StorageEntryOwner files,
  ) async {
    final Directory docs = context.documents;
    final bool docsOwned = await _documentsRootIsFushiOwned();
    // 与 documents 根重合 / 嵌套的共享根不另算（否则同一份字节记两遍）。
    final List<String> shared = <String>[
      for (final Directory d in await _sharedDocumentsRoots())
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
    final List<StorageChild> sharedChildren = <StorageChild>[
      for (final String root in shared) ...await context.childrenOf(root),
    ];
    final Set<String> known = kAppStorageAreas.topLevelNamesUnder(
      StorageRootId.documents,
    );
    final StorageEntryDeletability deletability =
        StorageRootId.documents.unregisteredEntryDeletability;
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

  /// 随包组件占用（桌面端安装目录内、随安装包携带；**只展示不可删**——
  /// 更新 = 安装器整体重写安装目录，删掉的必然回来）。移动端返回空。
  Future<List<BundledComponentUsage>> scanBundledComponents() async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return const <BundledComponentUsage>[];
    }
    final String exeDir = File(Platform.resolvedExecutable).parent.path;
    // 已知的可选大件；不存在的项直接不出现（不显示 0 字节噪音行）。
    // voice_hook / galgame_helper / magpie* 见 galgame_helper_installer.dart
    // 与 magpie_installer.dart 的目录名常量；mihon_bridge 见
    // desktop_mihon_runtime.dart。
    const List<String> candidates = <String>[
      'voice_hook',
      'galgame_helper',
      'magpie',
      'magpie_bundle',
      'mihon_bridge',
      'ffmpeg.exe',
    ];
    final List<String> paths = <String>[
      for (final String name in candidates) p.join(exeDir, name),
    ];
    final List<int> sizes = await _run(
      () => <int>[for (final String path in paths) directorySizeSync(path)],
    );
    return <BundledComponentUsage>[
      for (int i = 0; i < candidates.length; i++)
        if (sizes[i] > 0)
          BundledComponentUsage(
            name: candidates[i],
            bytes: sizes[i],
            path: paths[i],
          ),
    ];
  }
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
  // 单文件区域：区域根自己就是那个子项（见 [_childrenSync]）。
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

/// 一轮扫描里各类目的算法。所有者的认领每个类目只枚举一次（缓存类目要用备份包
/// 所有者的认领来排除，两个类目共用同一份）。
class _CategoryScan {
  _CategoryScan({
    required this.context,
    required this.owners,
    required this.onEnumerateError,
  });

  final _ScanContext context;
  final StorageOwners owners;
  final void Function(Object error)? onEnumerateError;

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
  Map<String, StorageArea> _areaRoots(final StorageCategoryId category) {
    final bool database = category == StorageCategoryId.database;
    final String supportPath = context.support.path;
    final String platformPath = context.platformSupport.path;
    return <String, StorageArea>{
      for (final StorageArea area in kAppStorageAreas.inCategory(
        category,
        StorageRootId.documents,
      ))
        if (area.isTopLevel)
          for (final String path in area.topLevelPathsUnder(
            context.documents.path,
          ))
            path: area,
      if (!database)
        for (final StorageArea area in kAppStorageAreas.inCategory(
          category,
          StorageRootId.support,
        ))
          area.pathUnder(supportPath): area,
      if (!database || !p.equals(platformPath, supportPath))
        for (final StorageArea area in kAppStorageAreas.inCategory(
          category,
          StorageRootId.platformSupport,
        ))
          area.pathUnder(platformPath): area,
    };
  }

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
              (String path) => _isWithinAny(exhaustiveRoots, path),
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
      for (final StorageArea area in kAppStorageAreas.under(
        StorageRootId.platformSupport,
      ))
        if (area.isTopLevel) area.pathUnder(context.platformSupport.path): area,
      for (final StorageArea area in kAppStorageAreas.under(
        StorageRootId.support,
      ))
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
  /// 1. BUG-1905：缓存 / 临时根的直接子项。根的选取与理由见
  ///    [resolveStorageCacheRoots]；备份包所有者认领的归「备份」类目，这里排除掉不
  ///    重复计数。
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
    final List<StorageEntryUsage> entries =
        <StorageEntryUsage>[
          for (final StorageChild child in await context.cacheChildren())
            if (!backups.contains(child.path))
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

  /// 临时根里上一次导出遗留的备份包（所有者认领，见 `BackupArchivesOwner`）。
  Future<StorageCategoryUsage> backups() async {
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

/// [resolveStorageCacheRoots] 按平台分的三种情况。
enum StorageCacheRootPlatform {
  /// iOS / Android：临时与缓存目录都在 app 沙盒内。
  sandboxedMobile,

  /// macOS（未沙盒）。
  macOS,

  /// Windows / Linux：临时目录全系统共享。
  sharedTempDesktop,
}

/// BUG-1905：存储页「缓存与临时文件」要扫的根。
///
/// **只在这些目录确实属于本 app 时才统计** —— 这是本类目唯一的正确性红线：根下的
/// 每个直接子项都会被列成可删除的缓存明细，根选错了不只是数字偏高，用户点「删除」
/// 删的是别的程序的数据。
/// * **iOS / Android**：两个目录都在 app 沙盒内，且**互不相同**——
///   `path_provider` 的 `getTemporaryDirectory()` 在 Apple 平台返回
///   `Library/Caches`（见 `PathProviderPlugin.swift` 的
///   `case .temp: return .cachesDirectory`），而 Dart 的 `Directory.systemTemp`
///   读 `TMPDIR` 指向 `<沙盒>/tmp`。两个都要算，去重后扫。
/// * **macOS**：发布版已去沙盒（`Release.entitlements`），`getTemporaryDirectory()`
///   （path_provider_foundation 2.5.1）给的是**全用户共享**的 `~/Library/Caches`
///   ——不带 bundle id，里面是 Spotify、Chrome 等所有程序的缓存（反馈 UjgERnk4jd：
///   别的 app 的缓存被算进 Fushi 且可删）。`systemTemp`（`/var/folders/…/T`）同样
///   共享。只扫 [appCacheRoot]：`getApplicationCacheDirectory()` 在 macOS 上
///   追加 bundle id（`~/Library/Caches/app.fushi.reader`），沙盒与否都只属于本 app。
///   代价是直接写在共享临时根下的 Fushi 临时文件 / 遗留备份包不进统计——与
///   Windows / Linux 同一取舍：少报，绝不把别人的东西算成（并删成）自己的。
/// * **Windows / Linux**：临时目录是**全系统共享**的（`%TEMP%` / `/tmp`），
///   里面装着别的程序的文件。把它算进 app 占用会严重高报——宁可这一类为 0，
///   也绝不报一个假的大数。要在桌面统计 Fushi 自己的临时文件，只能再引入一份
///   「哪些子目录是我们的」白名单，而白名单漂移正是本 bug 的成因，不再重蹈。
///
/// 三个目录都是回调：只解析当前平台要用的那个（`getApplicationCacheDirectory()`
/// 会顺手建目录，不该在用不到它的平台上被调用）。
Future<List<Directory>> resolveStorageCacheRoots({
  required StorageCacheRootPlatform platform,
  required Future<Directory> Function() tempRoot,
  required Directory Function() systemTemp,
  required Future<Directory> Function() appCacheRoot,
}) async {
  switch (platform) {
    case StorageCacheRootPlatform.sharedTempDesktop:
      return const <Directory>[];
    case StorageCacheRootPlatform.macOS:
      return <Directory>[await appCacheRoot()];
    case StorageCacheRootPlatform.sandboxedMobile:
      final Directory temp = await tempRoot();
      final Directory system = systemTemp();
      return <Directory>[
        temp,
        if (p.canonicalize(system.path) != p.canonicalize(temp.path)) system,
      ];
  }
}
