/// 视频「已归档」标记的跨设备同步（拍板台 design-video-archive-sync-ask1，选 a）。
///
/// 默认归档只在本机。用户归档 / 取消归档时选了「同步到其他设备」，那一次选择记进同步账本
/// （fushi_core `video_archive_marks.dart`），经清单类种类 `VideoArchiveMarksManifestKind`
/// （登记表 `SyncKindId.videoArchiveMarks`）在设备之间按「严格较新的戳胜」合并，取消归档同样
/// 收敛。载体与书的读完标记同一个清单内核：
/// - 互联：`GET / POST /api/library/video-archive-marks`；老 host 没有这条路由（404）→ 同步报告
///   记一条「对端版本过旧」，标记留在本机账本里，host 升级后再推；
/// - 文件箱：各设备在清单命名空间里写自己的 `video-archive-marks-<deviceId>.json`，不认识它的
///   旧版本按文件名前缀跳过、不删。
///
/// **收到标记之后怎么显示**（[settleVideoArchiveMarks]）：
/// - 本机还有原件 → 照常显示和播放，标记只存账；之后原件没了，下一轮再落；
/// - 本机没有原件 → 条目标成已归档（或取消归档）；
/// - 原件此刻够不着（盘没挂、库根空着）→ 不判，保持原样；
/// - 不是本机文件的条目（网络流、原盘标题、受管副本）→ 不套用。
/// 任何情况下都**不删、不动文件**。
///
/// 归档并同步过标记的那台设备重新导入了文件：入库只清本机标记，账本记一笔待问
/// （`VideoArchiveMark.recallPending`），界面问用户要不要把取消归档也同步出去（拍板台
/// design-video-archive-reimport，选 a），不自动取消。
///
/// 视频的跨端身份是 `VideoBooks.bookUid`（与观看进度、标签同一套）。对端 / 本机没有这条视频时
/// 标记照存：它要转给别的设备，条目到了本机之后也自然接上。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/source_library/library_prune_guard.dart'
    show directoriesBetween;
import 'package:fushi_engine/media/video/intake/video_storage_presence.dart'
    show videoStorageVolumeRoot;
import 'package:fushi_engine/media/video/media_path_probe.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show localVideoFileCandidates;
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';

/// 归档标记清单（见库文档）。
class VideoArchiveMarkManifest implements CanonicalJsonManifest {
  const VideoArchiveMarkManifest({
    this.version = currentVersion,
    this.marks = const <VideoArchiveMarkEntry>[],
  });

  static const int currentVersion = 1;
  static const String _label = 'video archive mark manifest';

  final int version;

  /// 按 [VideoArchiveMarkEntry.key] 排序、键唯一。
  final List<VideoArchiveMarkEntry> marks;

  /// 严格解码：结构非法 / 版本过新抛 [FormatException]（调用方把这份当损坏跳过）；不认识的
  /// 字段忽略。戳不为正的条目没有意义，丢弃；同一个键出现多次取较新的戳。
  @remoteJsonParser
  factory VideoArchiveMarkManifest.fromJson(Object? json) {
    final Map<String, dynamic> map = requireManifestObject(json, _label);
    final int version = requireManifestVersion(
      map,
      currentVersion: currentVersion,
      label: _label,
    );
    return VideoArchiveMarkManifest(
      version: version,
      marks: _normalized(<VideoArchiveMarkEntry>[
        for (final Object? e in requireManifestList(map, 'marks', _label))
          VideoArchiveMarkEntry.fromJson(e),
      ]),
    );
  }

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'marks': <Map<String, dynamic>>[
      for (final VideoArchiveMarkEntry e in marks) e.toJson(),
    ],
  };

  @override
  Map<String, dynamic> contentJson() => toJson();

  @override
  String canonicalJson() => canonicalManifestJson(this);

  static List<VideoArchiveMarkEntry> _normalized(
    Iterable<VideoArchiveMarkEntry> entries,
  ) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, VideoArchiveMarkEntry> byKey =
        <String, VideoArchiveMarkEntry>{};
    for (final VideoArchiveMarkEntry e in entries) {
      if (e.key.isEmpty || e.markedAtMs <= 0) continue;
      final VideoArchiveMarkEntry? held = byKey[e.key];
      if (held == null ||
          compareSyncStamps(e.markedAtMs, held.markedAtMs, nowMs: now) > 0) {
        byKey[e.key] = e;
      }
    }
    final List<String> keys = byKey.keys.toList()..sort();
    return List<VideoArchiveMarkEntry>.unmodifiable(<VideoArchiveMarkEntry>[
      for (final String k in keys) byKey[k]!,
    ]);
  }
}

/// 一条视频的归档标记：视频 uid [key] + 归档时刻 [archivedAtMs]（null = 取消归档）+ 它的戳
/// [markedAtMs]（> 0）。
class VideoArchiveMarkEntry {
  const VideoArchiveMarkEntry({
    required this.key,
    required this.archivedAtMs,
    required this.markedAtMs,
  });

  final String key;
  final int? archivedAtMs;
  final int markedAtMs;

  @remoteJsonParser
  factory VideoArchiveMarkEntry.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('video archive mark: not a JSON object');
    }
    final Object? key = json['key'];
    if (key is! String) {
      throw const FormatException('video archive mark: bad key');
    }
    int? intOf(String field) => switch (json[field]) {
      final int v => v,
      final num v when v == v.truncate() => v.toInt(),
      null => null,
      _ => throw FormatException('video archive mark: bad "$field"'),
    };
    final int? markedAt = intOf('markedAt');
    if (markedAt == null) {
      throw const FormatException('video archive mark: missing "markedAt"');
    }
    final int? archivedAt = intOf('archivedAt');
    return VideoArchiveMarkEntry(
      key: key,
      archivedAtMs: archivedAt != null && archivedAt > 0 ? archivedAt : null,
      markedAtMs: markedAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'key': key,
    if (archivedAtMs != null) 'archivedAt': archivedAtMs,
    'markedAt': markedAtMs,
  };

  @override
  bool operator ==(Object other) =>
      other is VideoArchiveMarkEntry &&
      other.key == key &&
      other.archivedAtMs == archivedAtMs &&
      other.markedAtMs == markedAtMs;

  @override
  int get hashCode => Object.hash(key, archivedAtMs, markedAtMs);

  @override
  String toString() =>
      'VideoArchiveMarkEntry($key, archivedAt=$archivedAtMs, '
      'markedAt=$markedAtMs)';
}

/// 本机账本里要同步的标记（只在本机的归档不在里面）。
Future<VideoArchiveMarkManifest> loadLocalVideoArchiveMarkManifest(
  FushiDatabase db,
) async => VideoArchiveMarkManifest(
  marks: VideoArchiveMarkManifest._normalized(<VideoArchiveMarkEntry>[
    for (final MapEntry<String, VideoArchiveMark> e
        in (await db.videoArchiveMarks()).entries)
      if (e.value.isShared)
        VideoArchiveMarkEntry(
          key: e.key,
          archivedAtMs: e.value.sharedArchivedAt,
          markedAtMs: e.value.sharedAt,
        ),
  ]),
);

/// 把 [remote] 并进本机账本，返回收下的条数。只写库、不看文件（host 在后台 isolate 里跑它）；
/// 落到条目上是 [settleVideoArchiveMarks] 的事。
Future<int> applyVideoArchiveMarkManifest(
  FushiDatabase db,
  VideoArchiveMarkManifest remote, {
  int? nowMs,
}) => db
    .mergeSharedVideoArchiveMarks(<String, ({int? archivedAtMs, int stampAt})>{
      for (final VideoArchiveMarkEntry e in remote.marks)
        e.key: (archivedAtMs: e.archivedAtMs, stampAt: e.markedAtMs),
    }, nowMs: nowMs);

/// [remote] 是否已包含 [local] 的全部标记（同键、戳不比它旧，[syncStampCovers]）。true ⇒
/// client 不必 POST。
bool videoArchiveMarkManifestCovers(
  VideoArchiveMarkManifest remote,
  VideoArchiveMarkManifest local, {
  int? nowMs,
}) {
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final Map<String, int> stamps = <String, int>{
    for (final VideoArchiveMarkEntry e in remote.marks) e.key: e.markedAtMs,
  };
  return local.marks.every(
    (VideoArchiveMarkEntry e) =>
        syncStampCovers(stamps[e.key], e.markedAtMs, nowMs: now),
  );
}

/// 一条视频的原件此刻在不在本机。
enum VideoOriginalPresence {
  /// 至少一个原件在盘上。
  present,

  /// 原件都不在，且所在的库根 / 磁盘够得着。
  gone,

  /// 说不准：盘没挂、库根不在或空着；或这条根本没有本机原件（网络流 / 原盘标题 / 受管副本）。
  unknown,
}

/// [probeVideoOriginals] 的签名（测试注入用）。
typedef VideoOriginalsProbe =
    Future<VideoOriginalPresence> Function(
      List<String> paths, {
      String? sourceRoot,
    });

/// [paths]（一条视频的全部本机原件候选）此刻的在位情况。[sourceRoot] 是它所属本地来源的根
/// （没有归属给 null，按 [videoOriginalStorage] 找它所在的存储）。
///
/// 全程经 `media_path_probe.dart` 的有界异步探测：原件常在网络盘上，这里跑在 app / host 的主
/// isolate。卷没答复就是 [VideoOriginalPresence.unknown]，这一轮不判，下一轮同步再看。
Future<VideoOriginalPresence> probeVideoOriginals(
  List<String> paths, {
  String? sourceRoot,
}) async {
  if (paths.isEmpty) return VideoOriginalPresence.unknown;
  bool unavailable = false;
  for (final String path in paths) {
    switch (await probeMediaPath(path)) {
      case MediaPathPresence.present:
        return VideoOriginalPresence.present;
      case MediaPathPresence.unavailable:
        unavailable = true;
      case MediaPathPresence.missing:
        break;
    }
  }
  if (unavailable) return VideoOriginalPresence.unknown;
  // 同一个目录里的各集所在存储相同，只查一次。
  final Set<String> seen = <String>{};
  for (final String path in paths) {
    if (seen.add(p.dirname(path)) &&
        !await _storageReachable(path, sourceRoot)) {
      return VideoOriginalPresence.unknown;
    }
  }
  return VideoOriginalPresence.gone;
}

/// 一个原件所在的存储：[root] 是它的根，[appOwned] = 原件在 Fushi 自己的受管区域里。
typedef VideoOriginalStorage = ({String root, bool appOwned});

/// [path] 在哪块存储上；判不出（不是绝对路径）为 null。依次认：
///
/// 1. 条目自己的本地来源根 [sourceRoot]；
/// 2. 根注册表里的受管存储根 / 别的来源根（安卓 / iOS 上 app 自己的目录在 `/data`、`/var`
///    下面，只有受管根列得出来）；
/// 3. 所在的存储卷（[videoStorageVolumeRoot]：安卓 `/storage/<卷号>`、`/Volumes/<卷名>`、
///    盘符……）；可插拔存储之外的 POSIX 路径是 `/`。
VideoOriginalStorage? videoOriginalStorage(String path, {String? sourceRoot}) {
  if (sourceRoot != null && p.isWithin(sourceRoot, path)) {
    return (root: sourceRoot, appOwned: false);
  }
  if (rootRegistry.isRegistered) {
    final StoredPathMapper mapper = rootRegistry.mapper;
    switch (mapper.classify(path)) {
      case RootedPath(root: final StorageRootId id, :final String rel):
        if (mapper.roots.pathOf(id) case final String root) {
          return (
            root: root,
            appOwned:
                rootRegistry.hostRoots.managedAreas.areaOf(id, rel) != null,
          );
        }
      case SourcePath(:final int sourceId):
        if (mapper.sources[sourceId] case final String root) {
          return (root: root, appOwned: false);
        }
      case ExternalPath() || UriPath():
        break;
    }
  }
  final String? volume = videoStorageVolumeRoot(path);
  return volume == null ? null : (root: volume, appOwned: false);
}

/// 「[path] 不在」此刻说不说明它真的没了：所在存储够得着、又不像掉了挂载。判据与库对账同一条
/// 护栏（`isPathInDetachedSubtree`）：空挂载点与「用户删光了」长得一样，宁可不判。
Future<bool> _storageReachable(String path, String? sourceRoot) async {
  final VideoOriginalStorage? storage = videoOriginalStorage(
    path,
    sourceRoot: sourceRoot,
  );
  if (storage == null) return false;
  // 文件系统根 `/` 恒在，而安卓 / iOS 上列不出来：不问它，只看下面最近的现存目录。
  final bool fileSystemRoot = storage.root == '/';
  if (!fileSystemRoot &&
      await probeMediaDirectory(storage.root) !=
          MediaDirectoryState.populated) {
    return false;
  }
  // 受管区域是 app 自己建的目录，里面不会有别的挂载点：删到只剩空目录就是删光了。
  if (storage.appOwned) return true;
  for (final String dir in directoriesBetween(path, storage.root)) {
    switch (await probeMediaDirectory(dir)) {
      case MediaDirectoryState.populated:
        return true;
      case MediaDirectoryState.missing:
        continue;
      case MediaDirectoryState.empty || MediaDirectoryState.unavailable:
        return false;
    }
  }
  // 根以下一级都不剩：根自己列得出、有东西就算数；`/` 说明不了什么（挂载点可能连目录一起没了）。
  return !fileSystemRoot;
}

/// 把账本里的同步标记落到本机条目（规则见库文档），返回改到的条目数。幂等；每轮同步都跑一次
/// ——原件是同步之后才没的（或又回来的），也在这里跟上。
///
/// 要看文件，只能在装好存储根表的 isolate 里跑，且**不在同步状态锁内**：探测可能要等网络盘
/// （每个卷至多等到探测超时一次，之后同卷立刻答「不知道」）。等的期间账本可能变，落库时按判定
/// 前读的账逐条核对（[FushiDatabase.landVideoBooksArchivedAt] 的 `basis`），变过的跳过、下一轮
/// 再判。只动「同步标记比本机最近一次决定更新」的条目：
/// 本机后来自己归档 / 取消过的，保持本机的决定。
Future<int> settleVideoArchiveMarks(
  FushiDatabase db, {
  int? nowMs,
  VideoOriginalsProbe probe = probeVideoOriginals,
}) async {
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final Map<String, VideoArchiveMark> basis = await db.videoArchiveMarks();
  final Map<String, VideoArchiveMark> effective = <String, VideoArchiveMark>{
    for (final MapEntry<String, VideoArchiveMark> e in basis.entries)
      if (e.value.isShared &&
          syncStampNewer(e.value.sharedAt, e.value.localAt, nowMs: now))
        e.key: e.value,
  };
  if (effective.isEmpty) return 0;
  final Map<int, String> roots = <int, String>{
    for (final MediaSourceRow s in await db.select(db.mediaSources).get())
      if (s.transport == 'local') s.id: s.rootPath,
  };
  final Map<String, int?> target = <String, int?>{};
  // 同一个卷上的条目逐条探（一次压一批会让排队的探测自己等到超时、误记成卷卡住），不同的卷
  // 并行（一个卷卡住不拖住别的）。
  final Map<String, List<_ArchiveCandidate>> byVolume =
      <String, List<_ArchiveCandidate>>{};
  for (final VideoBookRow row in await VideoBookRepository(
    db,
  ).getByBookUids(effective.keys)) {
    final int? sharedAt = effective[row.bookUid]!.sharedArchivedAt;
    if (sharedAt == null) {
      if (row.archivedAt != null) target[row.bookUid] = null;
      continue;
    }
    final List<String> paths = _originalsOf(row);
    if (paths.isEmpty) continue; // 没有本机原件：不套用。
    (byVolume[mediaVolumeKeyOf(paths.first)] ??= <_ArchiveCandidate>[]).add((
      row: row,
      paths: paths,
      sharedAt: sharedAt,
    ));
  }
  await Future.wait(<Future<void>>[
    for (final List<_ArchiveCandidate> volume in byVolume.values)
      () async {
        for (final _ArchiveCandidate c in volume) {
          switch (await probe(c.paths, sourceRoot: roots[c.row.sourceId])) {
            case VideoOriginalPresence.present:
              // 原件优先：之前按标记落成了已归档，原件又回来了 → 照常显示。
              if (c.row.archivedAt != null) target[c.row.bookUid] = null;
            case VideoOriginalPresence.gone:
              if (c.row.archivedAt == null) target[c.row.bookUid] = c.sharedAt;
            case VideoOriginalPresence.unknown:
              break;
          }
        }
      }(),
  ]);
  return db.landVideoBooksArchivedAt(target, basis: basis);
}

/// [settleVideoArchiveMarks] 里要看原件才能定的一条。
typedef _ArchiveCandidate = ({
  VideoBookRow row,
  List<String> paths,
  int sharedAt,
});

List<String> _originalsOf(VideoBookRow row) => localVideoFileCandidates(
  videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
  playlistJson: row.playlistJson,
);

/// 已归档的条目 [row] 原件其实在盘上（同步标记落下时盘没挂、文件又被放了回来）→ 清掉本机的
/// 归档标记、返回 true（打开入口据此照常播放）。原件不在 → 什么都不做，返回 false。看到文件
/// 不是用户的新决定，不记戳：之后原件又没了，同步标记照样能再落。
Future<bool> unarchiveVideoIfOriginalPresent(
  FushiDatabase db,
  VideoBookRow row,
) async {
  if (row.archivedAt == null) return false;
  final Map<String, VideoArchiveMark> basis = await db.videoArchiveMarks();
  if (await probeVideoOriginals(_originalsOf(row)) !=
      VideoOriginalPresence.present) {
    return false;
  }
  await db.landVideoBooksArchivedAt(<String, int?>{
    row.bookUid: null,
  }, basis: basis);
  return true;
}
