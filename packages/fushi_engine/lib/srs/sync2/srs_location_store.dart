/// 同步 v2 的存储位置（docs/specs/2026-10-25-srs-sync-v2-design.md §6.1、§6.5、§11）：只会「列目录 / 读 / 写 /
/// 删文件」的哑存储。协议保证每台设备只写自己的文件、文件写一次后不可变（清除重写的段例外：同名、同链值），
/// 所以这里不需要锁、原子比较交换或一致的列目录。
///
/// 路径一律相对于一个 profile 集合的根（`fushi-srs/<profileUid>/v3/`，[kSrsSync2Folder]），用 `/` 分隔：
/// `meta.json`、`devices/<DeviceId>/{head-*.json, seg-*.bin, rly-*.bin, profile.json}`、内容寻址媒体
/// `media/<sha256 前 2 位>/<sha256>`（加密时 `media-e/<密钥指纹>/<前 2 位>/<sha256>`）。
///
/// 协议 1 的集合根是 `fushi-srs/<profileUid>/v2/`（[kSrsSync2V1Folder]）：2026-10-30 断代后只剩一份让旧版本停下的
/// `meta.json`（文件夹位置另有一个同名普通文件 `media`，srs_v1_fence.dart）；只有它的位置新代一律拒绝（D21）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show scratchSessionDirectory;
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsKernelIds;
import 'package:path/path.dart' as p;

/// 目录里的一项。
class SrsLocationEntry {
  const SrsLocationEntry(
    this.name, {
    this.isFolder = false,
    this.size,
    this.modifiedAt,
  });

  final String name;
  final bool isFolder;
  final int? size;

  /// 服务端修改时间（毫秒）；拿不到为 null。
  final int? modifiedAt;
}

/// 一个存储位置的最小接口。
abstract interface class SrsLocationStore {
  /// [dir] 下的直接子项；目录不存在 = 空列表。
  Future<List<SrsLocationEntry>> list(String dir);

  /// 读文件；不存在返回 null。
  Future<Uint8List?> get(String path);

  /// 文件在不在（按名查一次，不下载内容、不列整个目录）。
  Future<bool> exists(String path);

  /// 写文件（同名覆盖；中间目录按需创建）。
  Future<void> put(String path, Uint8List bytes);

  /// 写不可变对象（内容寻址媒体：名字就是内容哈希）：已在就什么都不做，不在才写。**从不先删再写**——覆盖写在云盘
  /// 上是「删旧的 → 传新的」两步，中间被打断（或别的设备正好来读）就只剩半截 / 什么都没有。
  Future<void> putNew(String path, Uint8List bytes);

  /// 删文件（不存在视为成功）。
  Future<void> delete(String path);
}

/// 能按文件读写的位置（审查 S-9）：大媒体从文件传、下载到文件，不整份读进内存。三个内置实现都支持；只实现了
/// [SrsLocationStore] 的位置经 [srsLocationGetFile] / [srsLocationPutNewFile] 退回按字节读写。
abstract interface class SrsLocationFileStore {
  /// 把 [path] 下载到 [dst]（覆盖）；不存在返回 false（[dst] 不动）。
  Future<bool> getFile(String path, File dst);

  /// 同 [SrsLocationStore.putNew]，内容来自 [src]（调用期间 [src] 不得改动）。
  Future<void> putNewFile(String path, File src);

  /// 同 [SrsLocationStore.put]（同名覆盖），内容来自 [src]，流式、不整份读进内存（调用期间 [src] 不得改动）。原子性
  /// 与 [SrsLocationStore.put] 相同：文件夹位置先写同目录临时文件再改名（读者看不到半截）；网盘位置用后端自己的覆盖
  /// 语义。只有可疑内容对象的覆盖重传用它（srs_media_sync.dart `putContent`）。
  Future<void> putFile(String path, File src);
}

/// 把 [path] 下载到 [dst]；不存在返回 false。
Future<bool> srsLocationGetFile(
  SrsLocationStore location,
  String path,
  File dst,
) async {
  if (location is SrsLocationFileStore) {
    return (location as SrsLocationFileStore).getFile(path, dst);
  }
  final Uint8List? bytes = await location.get(path);
  if (bytes == null) return false;
  await dst.writeAsBytes(bytes, flush: true);
  return true;
}

/// 把 [src] 覆盖写到 [path]（见 [SrsLocationFileStore.putFile]）；只实现了 [SrsLocationStore] 的位置退回按字节写。
Future<void> srsLocationPutFile(
  SrsLocationStore location,
  String path,
  File src,
) async {
  if (location is SrsLocationFileStore) {
    return (location as SrsLocationFileStore).putFile(path, src);
  }
  await location.put(path, await src.readAsBytes());
}

/// 把 [src] 写成不可变对象 [path]（见 [SrsLocationStore.putNew]）。
Future<void> srsLocationPutNewFile(
  SrsLocationStore location,
  String path,
  File src,
) async {
  if (location is SrsLocationFileStore) {
    return (location as SrsLocationFileStore).putNewFile(path, src);
  }
  await location.putNew(path, await src.readAsBytes());
}

/// 一个位置同时在途的读 / 写 / 删 / 列目录请求数上限。
const int kSrsSync2Concurrency = 6;

/// 对 [items] 逐个跑 [task]，同时最多 [limit] 个在途，结果按 [items] 的顺序返回。任一个失败：不再开新的，
/// 等在途的跑完后抛出第一个错误（与逐个 await 时一样，这一轮就此中止）。
Future<List<R>> srsRunPooled<T, R>(
  List<T> items,
  int limit,
  Future<R> Function(T item) task,
) async {
  final List<R?> out = List<R?>.filled(items.length, null);
  int next = 0;
  Object? error;
  StackTrace? stack;
  Future<void> worker() async {
    while (error == null && next < items.length) {
      final int i = next++;
      try {
        out[i] = await task(items[i]);
      } catch (e, s) {
        error ??= e;
        stack ??= s;
      }
    }
  }

  await Future.wait(<Future<void>>[
    for (int w = 0; w < min(limit, items.length); w++) worker(),
  ]);
  final Object? failure = error;
  if (failure != null) Error.throwWithStackTrace(failure, stack!);
  return <R>[for (final R? r in out) r as R];
}

/// 位置上读来的说明 / meta / 提示 / 清单文件最多读多大（外来数据，不可信）：都是几十到几百字节的 JSON。
const int kSrsLocationJsonMaxBytes = 64 * 1024;

/// 位置上一个 JSON 小文件 [a] 的原样字节；太大 / 列出来之后不见了为 null。读失败原样抛。
///
/// 上限按**真的收到的字节**判：后端可以不报大小（[AssetEntry.sizeBytes] 为 null = 不知道，不是 0），也可以报错；报了的只用来
/// 提前拒。`getBytesAsset` 自己按块计数、有硬上限，不会把整块内存喂给坏的远端。
Future<Uint8List?> srsReadSmallAsset(SyncAssetStore store, AssetEntry a) async {
  final int? size = a.sizeBytes;
  if (size != null && size > kSrsLocationJsonMaxBytes) return null;
  final Uint8List? bytes;
  try {
    bytes = await store.getBytesAsset(a.id);
  } on SyncAssetTooLarge {
    return null;
  }
  return bytes == null || bytes.length > kSrsLocationJsonMaxBytes
      ? null
      : bytes;
}

/// 集合根在现有同步后端上的位置：`fushi-srs/<目录名>/v3/`（协议 2）；目录名见 [srsLocationDirOf]。
const String kSrsSync2Namespace = 'fushi-srs';

/// 重建出来的集合（拍板 pr5320-ask2，srs_library_rebuild.dart）的命名空间：与 [kSrsSync2Namespace] 并列、布局相同
/// （`<目录名>/v4/`）。旧客户端只列 `fushi-srs/`，看不见这里，不会把重建库当候选并进去；`__x__` 形状是旧版本也认的
/// 保留名（sync_reserved_namespaces.dart），不会被当成书文件夹列出来 / 清掉。
const String kSrsRebuiltNamespace = '__fushi_srs_rebuilt__';

/// 重建出来的集合的目录名前缀（后面跟集合标识）；与内核 `cmd/collection_rebuild.rs` `REBUILT_DIR_PREFIX` 相同。
const String kSrsRebuiltDirPrefix = 'r1-';

/// 全部集合命名空间。
const List<String> kSrsNamespaces = <String>[
  kSrsSync2Namespace,
  kSrsRebuiltNamespace,
];

/// 目录名 [dir] 是不是重建出来的集合的。
bool srsIsRebuiltDir(String dir) => dir.startsWith(kSrsRebuiltDirPrefix);

/// 集合目录 [dir] 在哪个命名空间下：只由目录名定，凡是要拼集合路径的地方都问它，不各自写死 `fushi-srs`。
String srsNamespaceOfDir(String dir) =>
    srsIsRebuiltDir(dir) ? kSrsRebuiltNamespace : kSrsSync2Namespace;

/// [profileUid] 的集合根在同步位置上的目录名（`fushi-srs/<它>/`）：向内核要（[SrsKernelIds.locationDir]），
/// Dart 不按 uid 自己拼（docs/specs/2026-11-11-srs-generation-break.md §5.1）。G7 之前内核答的就是 uid 本身。
String srsLocationDirOf(String profileUid) =>
    SrsKernelIds(profileUid).locationDir;
const String kSrsSync2Folder = 'v3';

/// 协议 1 的集合根（`fushi-srs/<profileUid>/v2/`）：旧版本只认这里。新版本只在这里写一份让旧版本停下的 `meta.json`
/// （srs_v1_fence.dart）；只有它的位置一律拒绝（D21）。
const String kSrsSync2V1Folder = 'v2';

/// 各后端身份上在途的「确保子文件夹」（`<父定位符>\0<名字>` → 结果）。只记在途的：跑完就移走，下一次照常问后端
/// （缓存跨轮的定位符会在文件夹被删 / 换掉之后一直指向不存在的地方）。
final Expando<Map<String, Future<String>>> _srsEnsuring =
    Expando<Map<String, Future<String>>>('srsEnsureFolder');

/// 在 [parentId] 下确保有子文件夹 [name]（[SyncAssetStore.ensureFolder]），同一 [backendIdentity] 上同一
/// （父, 名字）进程内单飞：并发的调用共用同一次，后端「先查后建」不原子（Google Drive）也不会因为本进程里的
/// 并发建出同名文件夹。失败不留：下一次重新问后端。
Future<String> srsEnsureFolderShared(
  SyncAssetStore store,
  Object backendIdentity,
  String parentId,
  String name,
) => _srsEnsureOnce(
  backendIdentity,
  'f\u0000$parentId\u0000$name',
  () => store.ensureFolder(parentId, name),
);

/// 同 [srsEnsureFolderShared]，确保的是后端根下的顶层命名空间（[SyncAssetStore.ensureNamespace]）。
Future<String> srsEnsureNamespaceShared(
  SyncAssetStore store,
  Object backendIdentity,
  String name,
) => _srsEnsureOnce(
  backendIdentity,
  'n\u0000$name',
  () => store.ensureNamespace(name),
);

Future<String> _srsEnsureOnce(
  Object backendIdentity,
  String key,
  Future<String> Function() ensure,
) {
  final Map<String, Future<String>> inFlight = _srsEnsuring[backendIdentity] ??=
      <String, Future<String>>{};
  final Future<String>? running = inFlight[key];
  if (running != null) return running;
  final Future<String> f = ensure();
  inFlight[key] = f;
  void settle() {
    if (identical(inFlight[key], f)) inFlight.remove(key);
  }

  return f.then(
    (String id) {
      settle();
      return id;
    },
    onError: (Object e, StackTrace s) {
      settle();
      Error.throwWithStackTrace(e, s);
    },
  );
}

/// [SyncAssetStore]（各云盘后端 / 互联 / 本机 host 目录）上的位置。后端的文件夹定位符是不透明 id，
/// 这里按路径段逐级解析并缓存；正文经字节接口（开了「防扫盘混淆」时同样被混淆）。
///
/// 列过的目录记下「文件名 → 定位符」：一轮同步先列各设备目录再读写其中的文件，读直接用列出来的定位符、写新文件
/// 不再先按名查一遍——每个文件少一次网盘请求。实例按一轮同步建（不跨轮复用），列表过期的代价只是退回按名查：
/// 定位符失效（文件刚被别的设备删掉 / 重写）就按名重查。
///
/// 一轮同步会并发读写（[srsSync2Round]）；[maxConcurrentWrites] 给同一命名空间并发写会互相锁冲突的后端（Dropbox：
/// `too_many_write_operations`）限流写 / 删，读不受限。
///
/// **同名文件夹**（Google Drive 允许同名文件夹，`ensureFolder` 是「先查后建」、不原子）：
/// - 建：同一后端（[backendIdentity]）上「在某个父目录下建某个名字」进程内单飞（[srsEnsureFolderShared]），
///   不只是本实例——一轮同步、发段前的媒体上传、后台旧根迁移各自建实例，并发往新根的 `media/<前2>/` 建目录时
///   以前会各建一个（PR #2768 审查）。
/// - 读：一个路径解析成**全部**同名文件夹（别的设备 / 旧版本已经建重了的照样在），列目录取并集、读 / 查 / 删在
///   每一个里找；按路径只认第一个会让另一个里的对象对所有读者都不可见。集合根 `<profileUid>/<folder>` 两级同样（[_rootDirs]）；
///   顶层 `fushi-srs` 例外：[SyncAssetStore] 没有列后端根目录的接口，只能认 `ensureNamespace` 给的那一个。
class SrsAssetLocationStore implements SrsLocationStore, SrsLocationFileStore {
  SrsAssetLocationStore({
    required this.store,
    required this.profileUid,
    this.folder = kSrsSync2Folder,
    this.maxConcurrentWrites,
    this.locationDir,
    Object? backendIdentity,
    Directory? tempDir,
  }) : backendIdentity = backendIdentity ?? store,
       _temp = tempDir ?? scratchSessionDirectory();

  final SyncAssetStore store;

  /// 后端身份：同一身份上建文件夹进程内单飞（[srsEnsureFolderShared]）。缺省为 [store] 本身；调用方每次给的是包装
  /// （防扫盘混淆每次新建一层、`ensureFolder` 原样透传给里层的单例后端）时传里层那个。
  final Object backendIdentity;
  final String profileUid;

  /// 集合在位置上的目录名（`fushi-srs/<它>/`），调用方已经从内核 `identity` 的 `dir` 拿到时直接给（新代一轮同步，
  /// srs_location_runner.dart）；null = 按 [profileUid] 向内核要（[srsLocationDirOf]）。给了就原样用，不再映射一次。
  final String? locationDir;

  /// 集合根目录名（`fushi-srs/<profileUid>/<folder>/`）：[kSrsSync2Folder]，迁移时也开一个 [kSrsSync2V1Folder] 的。
  final String folder;

  /// 同时在途的写 / 删上限；null = 不限（由调用方的并发上限决定）。
  final int? maxConcurrentWrites;
  final Directory _temp;
  final Map<String, Future<String>> _folders = <String, Future<String>>{};
  final Random _rand = Random();
  int _writing = 0;
  final List<Completer<void>> _writeWaiters = <Completer<void>>[];

  /// 列过的目录 → (文件名 → 全部同名文件的定位符；空 = 本实例写过、定位符未知)。没有这个名字 = 列的时候不在。
  final Map<String, Map<String, List<String>>> _listed =
      <String, Map<String, List<String>>>{};

  /// 父文件夹定位符 → 直接子文件夹（按名分组，单飞缓存，不跨轮）。
  /// 解析多个同级子目录（如 `media/00`..`media/ff`）时，父目录只列一次；失败不缓存。
  final Map<String, Future<Map<String, List<String>>>> _childFolders =
      <String, Future<Map<String, List<String>>>>{};

  /// 本轮经 [exists] 确认不存在的规范化路径：紧随其后的 `putNew` / `putNewFile`
  /// 不再重复按名查一遍（写入成功后移出）。
  final Set<String> _absent = <String>{};

  static Map<String, List<String>> _indexChildFolders(
    List<AssetEntry> entries,
  ) {
    final Map<String, List<String>> byName = <String, List<String>>{};
    for (final AssetEntry e in entries) {
      if (!e.isFolder) continue;
      final List<String> ids = byName.putIfAbsent(e.name, () => <String>[]);
      if (!ids.contains(e.id)) ids.add(e.id);
    }
    return byName;
  }

  Future<Map<String, List<String>>> _childFoldersOf(String parentId) {
    final Future<Map<String, List<String>>>? cached = _childFolders[parentId];
    if (cached != null) return cached;
    final Future<Map<String, List<String>>> f = store
        .listChildren(parentId)
        .then(_indexChildFolders);
    _childFolders[parentId] = f;
    f.ignore();
    return f.catchError((Object e, StackTrace s) {
      if (identical(_childFolders[parentId], f)) _childFolders.remove(parentId);
      Error.throwWithStackTrace(e, s);
    });
  }

  Future<void> _storeNewFile(String folderId, String name, File src) {
    if (store case final SyncAssetCreateStore creator) {
      return creator.createAsset(folderId, name, src);
    }
    return store.putAsset(folderId, name, src);
  }

  /// 同一 [key] 的解析 / 创建只跑一次（并发调用共用同一个 future）；失败不缓存。
  Future<String> _once(String key, Future<String> Function() resolve) {
    final Future<String>? inFlight = _folders[key];
    if (inFlight != null) return inFlight;
    final Future<String> f = resolve();
    _folders[key] = f;
    f.ignore();
    return f.catchError((Object e, StackTrace s) {
      if (identical(_folders[key], f)) _folders.remove(key);
      Error.throwWithStackTrace(e, s);
    });
  }

  /// 集合根 `fushi-srs/<profileUid>/<folder>` 的全部同名文件夹（按定位符排序，第一个是写目标）；在途的也在这里，
  /// 失败不缓存。
  Future<List<String>>? _roots;

  Future<List<String>> _rootDirs() {
    final Future<List<String>>? known = _roots;
    if (known != null) return known;
    final Future<List<String>> f = _resolveRootDirs();
    _roots = f;
    f.ignore();
    return f.catchError((Object e, StackTrace s) {
      if (identical(_roots, f)) _roots = null;
      Error.throwWithStackTrace(e, s);
    });
  }

  /// 根下这两级（`<profileUid>`、`<folder>`）和集合根以下同一规则：两台设备首次同步并发建出的同名文件夹全都认，
  /// 不按 `ensureFolder` 只取一个（Google Drive 取 `files.list` 的第一个，各设备、各轮选中哪个不确定）。
  ///
  /// 顶层命名空间 `fushi-srs` 仍只认 [SyncAssetStore.ensureNamespace] 给的那一个：契约没有列后端根目录的接口。
  Future<List<String>> _resolveRootDirs() async {
    final String dir = locationDir ?? srsLocationDirOf(profileUid);
    final String ns = await srsEnsureNamespaceShared(
      store,
      backendIdentity,
      srsNamespaceOfDir(dir),
    );
    final List<String> profiles = await _childFoldersOrCreate(<String>[
      ns,
    ], dir);
    return _childFoldersOrCreate(profiles, folder);
  }

  /// [parents] 下所有名为 [name] 的子文件夹（并集，按定位符排序：各设备、各轮对同一组同名文件夹选同一个写目标，
  /// 不依赖后端列目录的顺序）；一个都没有就在第一个父目录下建（后端上进程内单飞）。
  Future<List<String>> _childFoldersOrCreate(
    List<String> parents,
    String name,
  ) async {
    final List<String> ids = <String>[];
    for (final String parent in parents) {
      for (final AssetEntry e in await store.listChildren(parent)) {
        if (e.isFolder && e.name == name && !ids.contains(e.id)) ids.add(e.id);
      }
    }
    if (ids.isNotEmpty) return ids..sort();
    return <String>[
      await srsEnsureFolderShared(store, backendIdentity, parents.first, name),
    ];
  }

  /// 集合根的写目标：全部同名集合根里排第一的那个。
  Future<String> _root() => _rootDirs().then((List<String> ids) => ids.first);

  Future<T> _write<T>(Future<T> Function() body) async {
    final int? cap = maxConcurrentWrites;
    if (cap == null) return body();
    while (_writing >= cap) {
      final Completer<void> turn = Completer<void>();
      _writeWaiters.add(turn);
      await turn.future;
    }
    _writing++;
    try {
      return await body();
    } finally {
      _writing--;
      if (_writeWaiters.isNotEmpty) _writeWaiters.removeAt(0).complete();
    }
  }

  /// 已解析出的目录（路径 → 全部同名文件夹的定位符，非空）；在途的也在这里（解析出空 / 失败时移走，不缓存「不在」）。
  final Map<String, Future<List<String>>> _found =
      <String, Future<List<String>>>{};

  /// 本实例建好的目录（路径 → 定位符）：刚建的文件夹后端列目录可能还看不到，读的时候并进去。
  final Map<String, String> _made = <String, String>{};

  /// [dir]（已规范化）的全部同名文件夹定位符；不存在为空列表。
  Future<List<String>> _dirs(String key) {
    if (key.isEmpty) return _rootDirs();
    final Future<List<String>>? known = _found[key];
    if (known != null) return known;
    final Future<List<String>> f = _resolveDirs(key);
    _found[key] = f;
    f.ignore();
    return f.then(
      (List<String> ids) {
        if (ids.isEmpty && identical(_found[key], f)) _found.remove(key);
        return ids;
      },
      onError: (Object e, StackTrace s) {
        if (identical(_found[key], f)) _found.remove(key);
        Error.throwWithStackTrace(e, s);
      },
    );
  }

  Future<List<String>> _resolveDirs(String key) async {
    final (String parentKey, String name) = _split(key);
    final List<String> ids = <String>[];
    for (final String parent in await _dirs(parentKey)) {
      final List<String>? matching = (await _childFoldersOf(parent))[name];
      if (matching != null) {
        for (final String id in matching) {
          if (!ids.contains(id)) ids.add(id);
        }
      }
    }
    final String? made = _made[key];
    if (made != null && !ids.contains(made)) ids.add(made);
    return ids;
  }

  /// 写的目标目录（已规范化的 [key]）：已有就用第一个，没有才建（后端上进程内单飞）。
  Future<String> _ensureDir(String key) {
    if (key.isEmpty) return _root();
    return _once(key, () async {
      final List<String> ids = await _dirs(key);
      if (ids.isNotEmpty) return ids.first;
      final (String parentKey, String name) = _split(key);
      final String parent = await _ensureDir(parentKey);
      final String id = await srsEnsureFolderShared(
        store,
        backendIdentity,
        parent,
        name,
      );
      _made[key] = id;
      return id;
    });
  }

  /// [path] 所在目录里名为 [name] 的文件（在每个同名文件夹里按名查，第一个找到的）。
  Future<AssetEntry?> _findIn(String dir, String name) async {
    for (final String id in await _dirs(_norm(dir))) {
      final AssetEntry? a = await store.findAsset(id, name);
      if (a != null) return a;
    }
    return null;
  }

  /// [dir] 里所有名为 [name] 的文件的定位符：每个同名文件夹里各按名查一次，每个文件夹里的同名文件全都算。
  Future<List<String>> _findAllIn(String dir, String name) async => <String>[
    for (final String id in await _dirs(_norm(dir)))
      for (final AssetEntry a in await store.findAssetsNamed(id, name)) a.id,
  ];

  (String, String) _split(String path) {
    final int i = path.lastIndexOf('/');
    return i < 0 ? ('', path) : (path.substring(0, i), path.substring(i + 1));
  }

  File _tmp() => File(
    p.join(
      _temp.path,
      'fushi_srs2_${DateTime.now().microsecondsSinceEpoch}_${_rand.nextInt(1 << 30)}',
    ),
  );

  @override
  Future<List<SrsLocationEntry>> list(String dir) async {
    final List<String> ids = await _dirs(_norm(dir));
    if (ids.isEmpty) return const <SrsLocationEntry>[];
    // 同名文件夹取并集；同名的项（子文件夹、同一个内容对象）只列一次，读的时候取第一个找到的。
    final Map<(bool, String), AssetEntry> children =
        <(bool, String), AssetEntry>{};
    // 删 / 覆盖写要用全部同名文件的定位符（同一个文件夹里也可能有几份），不能只留第一份。
    final Map<String, List<String>> files = <String, List<String>>{};
    for (final String id in ids) {
      final List<AssetEntry> entries = await store.listChildren(id);
      _childFolders[id] = Future<Map<String, List<String>>>.value(
        _indexChildFolders(entries),
      );
      for (final AssetEntry e in entries) {
        children.putIfAbsent((e.isFolder, e.name), () => e);
        if (!e.isFolder) (files[e.name] ??= <String>[]).add(e.id);
      }
    }
    _listed[_norm(dir)] = files;
    return <SrsLocationEntry>[
      for (final AssetEntry e in children.values)
        SrsLocationEntry(
          e.name,
          isFolder: e.isFolder,
          size: e.sizeBytes,
          modifiedAt: e.modifiedAt,
        ),
    ];
  }

  String _norm(String dir) =>
      dir.split('/').where((String s) => s.isNotEmpty).join('/');

  Future<Uint8List> _download(String assetId) async {
    final File f = _tmp();
    try {
      await store.getAsset(assetId, f);
      return await f.readAsBytes();
    } finally {
      try {
        await f.delete();
      } on FileSystemException {
        // 临时文件留给系统清理。
      }
    }
  }

  @override
  Future<Uint8List?> get(String path) async {
    final (String dir, String name) = _split(path);
    final String? known = _listed[_norm(dir)]?[name]?.firstOrNull;
    if (known != null) {
      try {
        return await _download(known);
      } on Object {
        // 列出来之后被删 / 被重写（定位符变了），或只是这次下载失败：这份列表不再可信，整份丢掉、按名重查。只划掉
        // 这一个名字会让它读成「列过、没有」，之后的写就不查重直接新建，留下同名副本。
        _listed.remove(_norm(dir));
      }
    }
    final AssetEntry? a = await _findIn(dir, name);
    if (a == null) return null;
    return _download(a.id);
  }

  @override
  Future<bool> getFile(String path, File dst) async {
    final (String dir, String name) = _split(path);
    final String? known = _listed[_norm(dir)]?[name]?.firstOrNull;
    if (known != null) {
      try {
        await store.getAsset(known, dst);
        return true;
      } on Object {
        // 列出来之后被删 / 被重写（定位符变了），或只是这次下载失败：这份列表不再可信，整份丢掉、按名重查。只划掉
        // 这一个名字会让它读成「列过、没有」，之后的写就不查重直接新建，留下同名副本。
        _listed.remove(_norm(dir));
      }
    }
    final AssetEntry? a = await _findIn(dir, name);
    if (a == null) return false;
    await store.getAsset(a.id, dst);
    return true;
  }

  @override
  Future<bool> exists(String path) async {
    final (String dir, String name) = _split(path);
    final String normDir = _norm(dir);
    final Map<String, List<String>>? listed = _listed[normDir];
    if (listed != null && listed.containsKey(name)) return true;
    final bool found = await _findIn(dir, name) != null;
    final String normPath = normDir.isEmpty ? name : '$normDir/$name';
    if (found) {
      _absent.remove(normPath);
    } else {
      _absent.add(normPath);
    }
    return found;
  }

  @override
  Future<void> put(String path, Uint8List bytes) => _write(() async {
    final File f = _tmp();
    try {
      await f.writeAsBytes(bytes, flush: true);
      await _putFile(path, f);
    } finally {
      try {
        await f.delete();
      } on FileSystemException {
        // 临时文件留给系统清理。
      }
    }
  });

  @override
  Future<void> putFile(String path, File src) =>
      _write(() => _putFile(path, src));

  /// 覆盖写：后端本来就是「从文件传」，直接传 [src]，不经内存。
  Future<void> _putFile(String path, File src) async {
    final (String dir, String name) = _split(path);
    final String normDir = _norm(dir);
    final String normPath = normDir.isEmpty ? name : '$normDir/$name';
    final String id = await _ensureDir(normDir);
    // 允许同名多文件的后端（Google Drive）先把旧的全删掉，免得读到旧的那份（只有清除重写的段与说明文件会覆盖）；
    // 同名文件夹里的旧份一样删（读的时候每个都找）。删干净了 [_storeNewFile] 的「不查重直接建」才成立，所以这里总是
    // 按名重查，不只信列表。这一轮列过这个目录且其中没有这个名字（新段、新 head 的名字都是新的）就不必再查。
    final Map<String, List<String>>? listed = _listed[normDir];
    if (listed == null || listed.containsKey(name)) {
      await _deleteAll(<String>{
        ...?listed?[name],
        ...await _findAllIn(dir, name),
      });
    }
    await _storeNewFile(id, name, src);
    _absent.remove(normPath);
    listed?[name] = const <String>[];
  }

  @override
  Future<void> putNew(String path, Uint8List bytes) => _write(() async {
    final File f = _tmp();
    try {
      await f.writeAsBytes(bytes, flush: true);
      await _putNewFile(path, f);
    } finally {
      try {
        await f.delete();
      } on FileSystemException {
        // 临时文件留给系统清理。
      }
    }
  });

  @override
  Future<void> putNewFile(String path, File src) =>
      _write(() => _putNewFile(path, src));

  /// 后端本来就是「从文件传」：直接传 [src]，不经内存、不再落一份临时文件。
  Future<void> _putNewFile(String path, File src) async {
    final (String dir, String name) = _split(path);
    final String normDir = _norm(dir);
    final String normPath = normDir.isEmpty ? name : '$normDir/$name';
    final Map<String, List<String>>? listed = _listed[normDir];
    if (listed != null && listed.containsKey(name)) return;
    final String id = await _ensureDir(normDir);
    if (listed == null &&
        !_absent.contains(normPath) &&
        await _findIn(dir, name) != null) {
      return;
    }
    await _storeNewFile(id, name, src);
    _absent.remove(normPath);
    listed?[name] = const <String>[];
  }

  @override
  Future<void> delete(String path) => _write(() => _delete(path));

  Future<void> _delete(String path) async {
    final (String dir, String name) = _split(path);
    final Map<String, List<String>>? listed = _listed[_norm(dir)];
    // 列目录时已经记下每个同名文件夹里的全部同名文件：有就直接删，不再按名查。
    final List<String> cached = listed?[name] ?? const <String>[];
    await _deleteAll(cached.isNotEmpty ? cached : await _findAllIn(dir, name));
    // 删成了才划掉：半途失败时留着，后面的写不会把它当「列过、没有」而新建出同名副本。
    listed?.remove(name);
  }

  Future<void> _deleteAll(Iterable<String> ids) async {
    for (final String id in ids) {
      await store.deleteAsset(id);
    }
  }
}

/// 本地文件夹位置（桌面任意目录、U 盘、NAS 挂载盘、Syncthing / 坚果云 / iCloud Drive 同步目录；设计 §6.5）。
/// 写先落临时文件再改名，读者永远看不到半截文件。
class SrsDirectoryLocationStore
    implements SrsLocationStore, SrsLocationFileStore {
  SrsDirectoryLocationStore(this.root);

  final Directory root;
  final Random _rand = Random();

  File _file(String path) => File(
    p.joinAll(<String>[
      root.path,
      ...path.split('/').where((String s) => s.isNotEmpty),
    ]),
  );

  @override
  Future<List<SrsLocationEntry>> list(String dir) async {
    final Directory d = Directory(
      p.joinAll(<String>[
        root.path,
        ...dir.split('/').where((String s) => s.isNotEmpty),
      ]),
    );
    final List<SrsLocationEntry> out = <SrsLocationEntry>[];
    try {
      await for (final FileSystemEntity e in d.list(followLinks: false)) {
        final String name = p.basename(e.path);
        if (name.startsWith('.srs2tmp-')) continue;
        if (e is Directory) {
          out.add(SrsLocationEntry(name, isFolder: true));
        } else if (e is File) {
          final FileStat st = await e.stat();
          // 列出来之后被别的设备 / 同步工具删了：当不在。
          if (st.type == FileSystemEntityType.notFound) continue;
          out.add(
            SrsLocationEntry(
              name,
              size: st.size,
              modifiedAt: st.modified.millisecondsSinceEpoch,
            ),
          );
        }
      }
    } on PathNotFoundException {
      // 目录不在，或列到一半被别的设备删掉（迁移收尾删空目录、同步工具）：与云盘上列一个不存在的目录同义——空。
      return const <SrsLocationEntry>[];
    }
    return out;
  }

  @override
  Future<Uint8List?> get(String path) async {
    final File f = _file(path);
    try {
      return await _whileReplaced(f.readAsBytes);
    } on PathNotFoundException {
      return null;
    }
  }

  /// Windows 平台语义：别的句柄（另一台设备 / 同步工具）正把这个路径改名替换的那一瞬间，打开它报共享冲突
  /// （ERROR_SHARING_VIOLATION，errno 32）——文件既不是不在、也不是坏了，替换完就能读到新的那份（POSIX 上改名替换
  /// 对读者原子，没有这一态）。只对这一个错误码、有界地重新打开；别的错误、以及超过上限的共享冲突原样抛出。
  /// 不可控的平台限制，没有清理条件（只要位置可能在 Windows 上被并发替换就需要）。
  static Future<T> _whileReplaced<T>(Future<T> Function() open) async {
    for (int attempt = 0; ; attempt++) {
      try {
        return await open();
      } on FileSystemException catch (e) {
        if (e.osError?.errorCode != _kSharingViolation ||
            attempt >= _kSharingViolationAttempts) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    }
  }

  static const int _kSharingViolation = 32;
  static const int _kSharingViolationAttempts = 200;

  @override
  Future<bool> exists(String path) => _file(path).exists();

  File _tempNextTo(File f) =>
      File(p.join(f.parent.path, '.srs2tmp-${_rand.nextInt(1 << 30)}'));

  /// 把写好的临时文件 [tmp] 改名成 [f]。几台设备同时写同一个路径（两台新版本同时迁移同一个位置、内容寻址的同一个
  /// 对象）时，Windows 上改名盖一个正被别人改名 / 读的目标会报 errno 5 / 32。这时重新看目标：
  /// - [onlyIfAbsent]（putNew 系列：只在不在时创建）：目标已经在了 = 别人先建了，正是这个调用的约定，不再盖；
  /// - 覆盖写：目标已经是我们要写的这份字节，结果就是我们要的；
  /// 否则原样抛出。临时文件总是删掉。
  Future<void> _land(File tmp, File f, {required bool onlyIfAbsent}) async {
    try {
      // 写临时文件期间别人已经建好了：不再去替换它（替换会让正在读它的设备撞上共享冲突）。
      if (onlyIfAbsent && await f.exists()) return;
      await tmp.rename(f.path);
    } on FileSystemException {
      if (!await f.exists()) rethrow;
      if (!onlyIfAbsent && !await _sameBytes(tmp, f)) rethrow;
    } finally {
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // 临时名不会被列出来（list 跳过 `.srs2tmp-`），留给下次清理。
      }
    }
  }

  static Future<bool> _sameBytes(File a, File b) async {
    try {
      final Uint8List x = await a.readAsBytes();
      final Uint8List y = await b.readAsBytes();
      if (x.length != y.length) return false;
      for (int i = 0; i < x.length; i++) {
        if (x[i] != y[i]) return false;
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Future<void> put(String path, Uint8List bytes) =>
      _putBytes(path, bytes, false);

  @override
  Future<void> putNew(String path, Uint8List bytes) async {
    if (await _file(path).exists()) return;
    await _putBytes(path, bytes, true);
  }

  Future<void> _putBytes(
    String path,
    Uint8List bytes,
    bool onlyIfAbsent,
  ) async {
    final File f = _file(path);
    await f.parent.create(recursive: true);
    final File tmp = _tempNextTo(f);
    await tmp.writeAsBytes(bytes, flush: true);
    await _land(tmp, f, onlyIfAbsent: onlyIfAbsent);
  }

  /// 先流式拷成同目录临时文件再改名盖上去（读者看不到半截；改名失败不留临时文件）。
  @override
  Future<void> putFile(String path, File src) => _putCopy(path, src, false);

  Future<void> _putCopy(String path, File src, bool onlyIfAbsent) async {
    final File f = _file(path);
    await f.parent.create(recursive: true);
    final File tmp = _tempNextTo(f);
    try {
      await src.copy(tmp.path);
    } on Object {
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // 同 _land。
      }
      rethrow;
    }
    await _land(tmp, f, onlyIfAbsent: onlyIfAbsent);
  }

  @override
  Future<bool> getFile(String path, File dst) async {
    try {
      await _whileReplaced(() => _file(path).copy(dst.path));
      return true;
    } on PathNotFoundException {
      return false;
    }
  }

  /// 先流式拷成同目录临时文件再改名（读者看不到半截）。
  @override
  Future<void> putNewFile(String path, File src) async {
    if (await _file(path).exists()) return;
    await _putCopy(path, src, true);
  }

  @override
  Future<void> delete(String path) async {
    try {
      await _file(path).delete();
    } on PathNotFoundException {
      // 已经不在。
    }
  }
}

/// 内存位置（测试 / 模拟哑存储的故障注入）。
class SrsMemoryLocationStore implements SrsLocationStore, SrsLocationFileStore {
  final Map<String, Uint8List> files = <String, Uint8List>{};

  @override
  Future<List<SrsLocationEntry>> list(String dir) async {
    final String prefix = dir.isEmpty ? '' : '$dir/';
    final Map<String, bool> out = <String, bool>{};
    for (final String path in files.keys) {
      if (!path.startsWith(prefix)) continue;
      final String rest = path.substring(prefix.length);
      final int i = rest.indexOf('/');
      if (i < 0) {
        out[rest] = false;
      } else {
        out[rest.substring(0, i)] = true;
      }
    }
    return <SrsLocationEntry>[
      for (final MapEntry<String, bool> e in out.entries)
        SrsLocationEntry(
          e.key,
          isFolder: e.value,
          size: e.value ? null : files['$prefix${e.key}']!.length,
        ),
    ];
  }

  @override
  Future<Uint8List?> get(String path) async => files[path];

  @override
  Future<bool> exists(String path) async => files.containsKey(path);

  @override
  Future<void> put(String path, Uint8List bytes) async =>
      files[path] = Uint8List.fromList(bytes);

  @override
  Future<void> putNew(String path, Uint8List bytes) async {
    if (files.containsKey(path)) return;
    await put(path, bytes);
  }

  @override
  Future<bool> getFile(String path, File dst) async {
    final Uint8List? bytes = await get(path);
    if (bytes == null) return false;
    await dst.writeAsBytes(bytes, flush: true);
    return true;
  }

  @override
  Future<void> putNewFile(String path, File src) async =>
      putNew(path, await src.readAsBytes());

  @override
  Future<void> putFile(String path, File src) async =>
      put(path, await src.readAsBytes());

  @override
  Future<void> delete(String path) async => files.remove(path);
}
