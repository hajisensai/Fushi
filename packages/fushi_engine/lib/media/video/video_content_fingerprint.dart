/// 视频内容指纹：来源扫描认「同名文件挪了位置」是不是同一个文件的直接证据（拍板台
/// design-nmv-video-move-fingerprint，表 `video_content_fingerprints`，schema v165）。
///
/// 指纹必须在文件**还在原处时**算好存下——搬家之后旧路径已经没有文件。所以有两个入口：
/// 来源扫描新建 / 改指一行时当场记（[recordVideoContentFingerprint]）、扫描复查本轮文件
/// （[backfillVideoContentFingerprints] 的 `recheckUids`），以及入库后增强队列的指纹作业
/// （`library_enrichment/video_fingerprint_enrichment.dart`）给其余入口落的行补算。
///
/// 两级指纹（拍板台 hbk-audit-004-video-move-full-hash）：
///
/// - `osh:`（采样）：不小于 128 KiB 的文件入库当场算 OpenSubtitles 文件哈希（大小 +
///   首尾各 64 KiB 的 64 位累加和，[computeOpenSubtitlesMovieHash]）——只读 128 KiB，
///   网络盘上几千个文件也读得起。但它**只能排除、不能认定**：同大小、首尾 64 KiB 相同
///   而中间不同的两个文件算出同一个值；
/// - `sha256:`（整文件）：不足 128 KiB 的小文件当场整份算；大文件由
///   [VideoContentFullHashUpgrader] 在后台把 `osh:` 逐个升级（[computeVideoContentFullHash]，
///   读盘与哈希都在原生库、后台 isolate，与制卡 / 互联回跳的 [VideoSourceFingerprint]
///   共用在途去重与缓存，已算过的不重读）。
///
/// 搬家判定（[matchVideoContent]）只有 `sha256:` 对上才算同一个文件；新文件的整文件
/// 哈希只在「旧行有 `sha256:` 且新文件字节数相等」时才算，算出来的结果随改指记回去，
/// 不再重读。
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart'
    show computeOpenSubtitlesMovieHash;
import 'package:fushi_engine/media/media_playback_activity.dart';
import 'package:fushi_engine/media/video/intake/video_storage_presence.dart'
    show videoStorageVolumeOnline, videoStorageVolumeRoot;
import 'package:fushi_engine/media/video/video_source_fingerprint.dart';
import 'package:fushi_engine/platform/media_disk_identity.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// OpenSubtitles 哈希要求的最小文件大小（首尾各 64 KiB）。
const int _kOpenSubtitlesHashMinBytes = 128 * 1024;

/// 整文件 SHA-256 指纹的前缀。
const String _kFullHashPrefix = 'sha256:';

/// [fingerprint]（库里存的值）是不是整文件哈希（能认定同一个文件）。
bool isFullVideoContentHash(String fingerprint) =>
    fingerprint.startsWith(_kFullHashPrefix);

/// [fingerprint] 里整文件 SHA-256 的十六进制（制卡写进出处的就是它，不带算法前缀）；没有整文件哈希时 null。
String? fullVideoContentHashOf(String? fingerprint) =>
    fingerprint != null && isFullVideoContentHash(fingerprint)
    ? fingerprint.substring(_kFullHashPrefix.length)
    : null;

/// 一个文件此刻的内容指纹。
@immutable
class VideoContentFingerprint {
  const VideoContentFingerprint({
    required this.sizeBytes,
    required this.modifiedAtMs,
    required this.value,
  });

  final int sizeBytes;
  final int modifiedAtMs;

  /// `osh:<16 位十六进制>` 或 `sha256:<64 位十六进制>`。
  final String value;

  /// 是不是整文件哈希（见 [isFullVideoContentHash]）。
  bool get isFullHash => isFullVideoContentHash(value);

  /// 与库里记下的 [row] 指纹相等（字节数与指纹都相等）。两边都是整文件哈希才说明是
  /// 同一份内容；`osh:` 相等只说明采样处相同，见 [matchVideoContent]。
  bool sameContentAs(VideoContentFingerprintRow row) =>
      row.fileSizeBytes == sizeBytes && row.fingerprint == value;

  VideoContentFingerprintsCompanion toCompanion(String bookUid, int nowMs) =>
      VideoContentFingerprintsCompanion.insert(
        bookUid: bookUid,
        fileSizeBytes: sizeBytes,
        fileModifiedAt: modifiedAtMs,
        fingerprint: value,
        computedAt: nowMs,
      );
}

/// 算 [path] 的内容指纹。不是普通文件、读不了、或者算的期间文件变了（还在下载 /
/// 被改写）时为 null——拿不准就不给证据。async：库根常在网络盘上（BUG-3756）。
Future<VideoContentFingerprint?> computeVideoContentFingerprint(
  String path,
) async {
  try {
    final File file = File(path);
    final FileStat before = await file.stat();
    if (before.type != FileSystemEntityType.file) return null;
    final String value;
    if (before.size >= _kOpenSubtitlesHashMinBytes) {
      final String? osh = await computeOpenSubtitlesMovieHash(path);
      if (osh == null) return null;
      value = 'osh:$osh';
    } else {
      value = '$_kFullHashPrefix${sha256.convert(await file.readAsBytes())}';
    }
    final FileStat after = await file.stat();
    if (after.type != FileSystemEntityType.file ||
        after.size != before.size ||
        after.modified != before.modified) {
      return null;
    }
    return VideoContentFingerprint(
      sizeBytes: before.size,
      modifiedAtMs: before.modified.millisecondsSinceEpoch,
      value: value,
    );
  } on FileSystemException {
    return null;
  }
}

/// 算 [path] 的整文件 SHA-256 指纹（`sha256:`）。读盘与哈希在原生库、后台 isolate 里做
/// （[VideoSourceFingerprint.instance]：与制卡 / 互联回跳共用在途去重、内存与落盘缓存，
/// 同一文件同一状态只读一遍）。不是普通文件、读不了、或者算的期间文件变了时为 null。
Future<VideoContentFingerprint?> computeVideoContentFullHash(
  String path, {
  VideoFingerprintCancellation? cancel,
}) async {
  try {
    final File file = File(path);
    final FileStat before = await file.stat();
    if (before.type != FileSystemEntityType.file) return null;
    final String digest = await VideoSourceFingerprint.instance.fingerprint(
      path,
      cancel: cancel,
    );
    final FileStat after = await file.stat();
    if (after.type != FileSystemEntityType.file ||
        after.size != before.size ||
        after.modified != before.modified) {
      return null;
    }
    return VideoContentFingerprint(
      sizeBytes: before.size,
      modifiedAtMs: before.modified.millisecondsSinceEpoch,
      value: '$_kFullHashPrefix$digest',
    );
  } on FileSystemException {
    return null;
  }
}

/// [matchVideoContent] 的结论。
enum VideoContentMatch {
  /// 整文件哈希相等：同一个文件。
  same,

  /// 字节数或指纹不等：不是同一个文件。
  different,

  /// 旧行只有采样指纹（`osh:`，整文件哈希还没在后台算到），新文件采样相同：既不能
  /// 认定也不能排除。
  unconfirmed,

  /// 新文件读不了 / 算的期间在变：没有结论。
  unknown,
}

/// 新路径 [newPath] 上的文件与旧行记下的指纹 [known] 是不是同一份内容。
///
/// - [known] 是整文件哈希：先比字节数（stat，不读内容），相等才整文件哈希新文件
///   （[fullHashOf]）——同大小的候选才付整份读盘的代价；
/// - [known] 是采样指纹：只算新文件的采样指纹（[sampledOf]），不等即
///   [VideoContentMatch.different]，相等为 [VideoContentMatch.unconfirmed]。
///
/// [fullHashOf] / [sampledOf] 由调用方传入带缓存的版本，算过的结果可以原样记回库里。
Future<VideoContentMatch> matchVideoContent(
  VideoContentFingerprintRow known,
  String newPath, {
  Future<VideoContentFingerprint?> Function(String path) sampledOf =
      computeVideoContentFingerprint,
  Future<VideoContentFingerprint?> Function(String path) fullHashOf =
      computeVideoContentFullHash,
}) async {
  if (isFullVideoContentHash(known.fingerprint)) {
    final FileStat stat;
    try {
      stat = await File(newPath).stat();
    } on FileSystemException {
      return VideoContentMatch.unknown;
    }
    if (stat.type != FileSystemEntityType.file) {
      return VideoContentMatch.unknown;
    }
    if (stat.size != known.fileSizeBytes) return VideoContentMatch.different;
    final VideoContentFingerprint? now = await fullHashOf(newPath);
    if (now == null) return VideoContentMatch.unknown;
    return now.isFullHash && now.sameContentAs(known)
        ? VideoContentMatch.same
        : VideoContentMatch.different;
  }
  final VideoContentFingerprint? now = await sampledOf(newPath);
  if (now == null) return VideoContentMatch.unknown;
  if (!now.sameContentAs(known)) return VideoContentMatch.different;
  return VideoContentMatch.unconfirmed;
}

/// 给 [bookUid] 记下 [fingerprint]（同键覆盖）。
Future<void> recordVideoContentFingerprint(
  FushiDatabase db,
  String bookUid,
  VideoContentFingerprint fingerprint,
) => db.upsertVideoContentFingerprint(
  fingerprint.toCompanion(bookUid, DateTime.now().millisecondsSinceEpoch),
);

/// [row] 是不是能记内容指纹的视频：本地普通文件（不是流媒体 / 播放列表 / URL）、
/// 绝对路径。
bool isVideoContentFingerprintCandidate(VideoBookRow row) {
  if (row.playlistJson != null || row.streamSpecJson != null) return false;
  // 判「是不是本地文件」只看库内形态，不看本宿主此刻能否解析：解析不了的本地文件之后按
  // 「文件不在」记失败，不被当成流静默放过（BUG-5788）。
  return switch (row.videoPath) {
    null || UriPath() => false,
    ExternalPath(:final String absolute) =>
      !absolute.contains('://') && p.isAbsolute(absolute),
    RootedPath() || SourcePath() => true,
  };
}

final Expando<StreamController<Set<String>>> _videoFilesReplaced =
    Expando<StreamController<Set<String>>>('videoFilesReplaced');

StreamController<Set<String>> _videoFilesReplacedOf(FushiDatabase db) =>
    _videoFilesReplaced[db] ??= StreamController<Set<String>>.broadcast();

void _reportVideoFilesReplaced(FushiDatabase db, Set<String> paths) =>
    _videoFilesReplacedOf(db).add(paths);

/// 库里的视频文件在原地被换掉了（路径没变、大小或修改时刻变了）：每次给出这些文件的本机
/// 路径。按路径缓存文件内容派生物（技术规格等）的服务据此作废那几条。
///
/// 发现的时机就是本文件复查指纹的时机：来源重扫扫到它、下载管线确认刚写完、后台升级成
/// 整文件哈希。产品里没有文件监视，这三处之外换文件不会立刻知道（那些缓存落库时带着大小 /
/// 修改时刻，下次启动读到会自己判过期）。以前没记过指纹的不报：不知道原来是什么。
Stream<Set<String>> videoFilesReplaced(FushiDatabase db) =>
    _videoFilesReplacedOf(db).stream;

/// 给库里的视频行补算 / 重算内容指纹，返回写入的行数。
///
/// - 还没有指纹的行：文件在就算一次（升级后第一次、手动导入或别的入口进来的行）；
/// - 已有指纹的行只在 [recheckUids] 里才 stat 比对，大小或修改时刻变了（文件原地被
///   换掉）就重算。默认不复查：书架后台补算只管缺的，来源扫描只复查本轮扫到的文件，
///   不为全库每个文件每次都 stat 一遍网络盘。
/// - 所在存储卷不在线（移动硬盘没插、网络盘没挂、SD 卡没装上；卷根判据
///   [videoStorageVolumeRoot]）的行整卷跳过，每个卷只探一次。
/// - 最后清掉已经没有对应视频行的指纹。
///
/// 按需查（BUG-5785）：缺指纹的行是一条反联接查询（[FushiDatabase.
/// videoBooksWithoutContentFingerprint]），复查的行按 [recheckUids] 主键分批取，不整表
/// 读视频行与指纹表。[fingerprintOf] 供测试替换。
Future<int> backfillVideoContentFingerprints(
  FushiDatabase db, {
  Set<String> recheckUids = const <String>{},
  Future<VideoContentFingerprint?> Function(String path) fingerprintOf =
      computeVideoContentFingerprint,
  bool Function()? isCancelled,
}) async {
  final List<({VideoBookRow row, VideoContentFingerprintRow? have})> todo =
      <({VideoBookRow row, VideoContentFingerprintRow? have})>[
        for (final VideoBookRow row
            in await db.videoBooksWithoutContentFingerprint())
          (row: row, have: null),
      ];
  final Set<String> missing = <String>{
    for (final ({VideoBookRow row, VideoContentFingerprintRow? have}) t in todo)
      t.row.bookUid,
  };
  todo.addAll(await _rowsWithFingerprint(db, recheckUids.difference(missing)));
  final int written = await _refreshVideoContentFingerprints(
    db,
    todo,
    fingerprintOf: fingerprintOf,
    isCancelled: isCancelled,
  );
  await db.pruneOrphanVideoContentFingerprints();
  return written;
}

/// 只复查 [uids] 这几行的内容指纹，返回写入的行数：没有指纹的补算，已有的 stat 比对、
/// 大小或修改时刻变了就重算（判据与 [backfillVideoContentFingerprints] 的 `recheckUids`
/// 同一份）。不碰库里其余行。
///
/// 给「明知这几份文件刚写完」的入口用：边下边播提前入库时文件还没下完，当时记下的是
/// 半截内容的指纹（或之后来源扫描补算的半截指纹），下完那次入库同路径复用、不重算，
/// 要在这里按完整文件改正，否则按内容认搬家对它认不出来。
Future<int> recheckVideoContentFingerprints(
  FushiDatabase db,
  Set<String> uids, {
  Future<VideoContentFingerprint?> Function(String path) fingerprintOf =
      computeVideoContentFingerprint,
}) async => _refreshVideoContentFingerprints(
  db,
  await _rowsWithFingerprint(db, uids),
  fingerprintOf: fingerprintOf,
);

/// [uids] 这些视频行连同已记的指纹（没记过为 null），按 [uids] 的次序；库里没有的跳过。
/// 重扫要复查来源里的每个文件，逐行各查两次就是文件数的两倍往返。
Future<List<({VideoBookRow row, VideoContentFingerprintRow? have})>>
_rowsWithFingerprint(FushiDatabase db, Set<String> uids) async {
  final Map<String, VideoBookRow> rows = await db.videoBooksByUids(uids);
  final Map<String, VideoContentFingerprintRow> have = await db
      .videoContentFingerprintsOf(rows.keys);
  return <({VideoBookRow row, VideoContentFingerprintRow? have})>[
    for (final String uid in uids)
      if (rows[uid] case final VideoBookRow row) (row: row, have: have[uid]),
  ];
}

/// [backfillVideoContentFingerprints] / [recheckVideoContentFingerprints] 共用的逐行
/// 补算：卷不在线整卷跳过，文件不在跳过，已有指纹且大小 / 修改时刻没变的跳过。
Future<int> _refreshVideoContentFingerprints(
  FushiDatabase db,
  List<({VideoBookRow row, VideoContentFingerprintRow? have})> todo, {
  required Future<VideoContentFingerprint?> Function(String path) fingerprintOf,
  bool Function()? isCancelled,
}) async {
  final Map<String, bool> volumeOnline = <String, bool>{};
  int written = 0;
  final Set<String> replaced = <String>{};
  // 攒一批再写，不逐个文件开事务；读文件慢（网络盘）时最多攒一秒，中途停下不白算。
  final List<VideoContentFingerprintsCompanion> pending =
      <VideoContentFingerprintsCompanion>[];
  final Stopwatch waiting = Stopwatch()..start();
  Future<void> flush() async {
    await db.upsertVideoContentFingerprints(pending);
    written += pending.length;
    pending.clear();
    waiting.reset();
    if (replaced.isEmpty) return;
    _reportVideoFilesReplaced(db, replaced.toSet());
    replaced.clear();
  }

  for (final (:VideoBookRow row, :VideoContentFingerprintRow? have) in todo) {
    if (isCancelled?.call() ?? false) break;
    if (!isVideoContentFingerprintCandidate(row)) continue;
    final String path = rootRegistry.localPathOrEmpty(row.videoPath);
    final String? volume = videoStorageVolumeRoot(path);
    if (volume == null) continue;
    final bool online = volumeOnline[volume] ??= await videoStorageVolumeOnline(
      volume,
    );
    if (!online) continue;
    final FileStat stat;
    try {
      stat = await File(path).stat();
    } on FileSystemException {
      continue;
    }
    if (stat.type != FileSystemEntityType.file) continue;
    if (have != null &&
        have.fileSizeBytes == stat.size &&
        have.fileModifiedAt == stat.modified.millisecondsSinceEpoch) {
      continue;
    }
    final VideoContentFingerprint? now = await fingerprintOf(path);
    if (now == null) continue;
    // 以前记过、现在大小 / 时间不同：文件在原地被换掉了。
    if (have != null) replaced.add(path);
    pending.add(
      now.toCompanion(row.bookUid, DateTime.now().millisecondsSinceEpoch),
    );
    if (pending.length >= 200 ||
        waiting.elapsed >= const Duration(seconds: 1)) {
      await flush();
    }
  }
  await flush();
  return written;
}

/// 把库里的采样指纹（`osh:`）逐个升级成整文件 SHA-256，返回写入的行数。
///
/// - 只处理还有视频行、能记指纹（[isVideoContentFingerprintCandidate]）的行；
/// - 所在存储卷不在线的整卷跳过（卷根判据 [videoStorageVolumeRoot]，每个卷只探一次），
///   文件不在 / 读不了 / 算的期间在变的跳过，下一轮再试；
/// - 一次只算一个文件，每个文件前后查 [isCancelled]（原生整文件哈希本身不可打断，最多
///   等当前这一个）；
/// - 文件原地换过（大小 / 修改时刻与旧指纹不同）照样算：记下的是它现在的内容；
/// - **网络卷**（[isRemoteMediaVolume]：SMB 共享、rclone 云盘挂载…）上的文件排在本机盘
///   之后，且只在没有视频播放会话（[MediaPlaybackActivity]）时读：整文件哈希要把整集从
///   网上拉一遍，和正在播的流抢带宽会让播放卡缓冲（BUG-5890）。读到一半有播放开始就
///   经取消信号停下，等播放结束再从头算这一个。
///
/// [fullHashOf]、[playback] 供测试替换。
Future<int> upgradeVideoContentFingerprintsToFullHash(
  FushiDatabase db, {
  VideoContentFullHashOf fullHashOf = _defaultFullHashOf,
  bool Function()? isCancelled,
  MediaPlaybackActivity? playback,
}) async {
  final MediaPlaybackActivity activity =
      playback ?? MediaPlaybackActivity.instance;
  final Map<String, VideoContentFingerprintRow> existing = await db
      .allVideoContentFingerprints();
  final Set<String> pending = <String>{
    for (final VideoContentFingerprintRow row in existing.values)
      if (!isFullVideoContentHash(row.fingerprint)) row.bookUid,
  };
  if (pending.isEmpty) return 0;
  final List<VideoBookRow> rows = await (db.select(
    db.videoBookEntries,
  )..where((VideoBookEntries t) => t.bookUid.isIn(pending))).get();
  final Map<String, bool> volumeOnline = <String, bool>{};
  // 本机盘在前、网络卷在后：网络卷上的要等播放结束，不能把本机盘上的也挡在后面。
  // 先判卷在线（离线卷整卷跳过，也不去探它是不是网络卷），再分本机 / 网络两组。
  final List<(VideoBookRow, String)> local = <(VideoBookRow, String)>[];
  final List<(VideoBookRow, String)> remote = <(VideoBookRow, String)>[];
  for (final VideoBookRow row in rows) {
    if (!isVideoContentFingerprintCandidate(row)) continue;
    final String path = rootRegistry.localPathOrEmpty(row.videoPath);
    final String? volume = videoStorageVolumeRoot(path);
    if (volume == null) continue;
    final bool online = volumeOnline[volume] ??= await videoStorageVolumeOnline(
      volume,
    );
    if (!online) continue;
    (await isRemoteMediaVolume(path) ? remote : local).add((row, path));
  }
  int written = 0;
  for (final (VideoBookRow row, String path, bool onRemote)
      in <(VideoBookRow, String, bool)>[
        for (final (VideoBookRow row, String path) in local) (row, path, false),
        for (final (VideoBookRow row, String path) in remote) (row, path, true),
      ]) {
    if (isCancelled?.call() ?? false) break;
    final VideoContentFingerprint? full = onRemote
        ? await _fullHashWhenNotPlaying(path, fullHashOf, activity, isCancelled)
        : await fullHashOf(path, null);
    if (full == null || !full.isFullHash) continue;
    if (isCancelled?.call() ?? false) break;
    final VideoContentFingerprintRow before = existing[row.bookUid]!;
    if (await _recordFullHashIfUnchanged(db, row, before, full)) {
      written++;
      if (before.fileSizeBytes != full.sizeBytes ||
          before.fileModifiedAt != full.modifiedAtMs) {
        _reportVideoFilesReplaced(db, <String>{path});
      }
    }
  }
  return written;
}

/// 整文件哈希的计算函数：[cancel] 取消后应尽快停下并抛 [VideoFingerprintCancelledException]
/// （传 null = 不可打断）。
typedef VideoContentFullHashOf =
    Future<VideoContentFingerprint?> Function(
      String path,
      VideoFingerprintCancellation? cancel,
    );

Future<VideoContentFingerprint?> _defaultFullHashOf(
  String path,
  VideoFingerprintCancellation? cancel,
) => computeVideoContentFullHash(path, cancel: cancel);

/// 网络卷上的一个文件：等到没有播放会话再算；算的期间有播放开始就取消，等它结束重来。
///
/// 等待与计算都挂在所在后台工作的关库信号上（[DatabaseWorkToken.abortOnCancel]）：
/// 人看着视频时关库 / 换库不必等播放结束，正在读的整文件哈希也当场停下。
Future<VideoContentFingerprint?> _fullHashWhenNotPlaying(
  String path,
  VideoContentFullHashOf fullHashOf,
  MediaPlaybackActivity playback,
  bool Function()? isCancelled,
) async {
  final Completer<void> closing = Completer<void>();
  final void Function() unlinkClosing = DatabaseWorkToken.abortOnCancel(() {
    if (!closing.isCompleted) closing.complete();
  });
  try {
    while (true) {
      await Future.any(<Future<void>>[playback.whenIdle(), closing.future]);
      if (closing.isCompleted || (isCancelled?.call() ?? false)) return null;
      final VideoFingerprintCancellation cancel =
          VideoFingerprintCancellation();
      final void Function() unregister = playback.onBecameActive(cancel.cancel);
      final void Function() unlinkAbort = DatabaseWorkToken.abortOnCancel(
        cancel.cancel,
      );
      try {
        return await fullHashOf(path, cancel);
      } on VideoFingerprintCancelledException {
        // 播放开始（或库要关）：放下这一个；播放的话回到上面等它结束。
        if (!cancel.isCancelled) rethrow;
      } finally {
        unregister();
        unlinkAbort();
      }
    }
  } finally {
    unlinkClosing();
  }
}

/// 比较后写入：整文件哈希一份可能要算几分钟，这期间来源扫描可能已把 [row] 改指到
/// 别的路径（搬家）或因原地换文件重记了指纹。只有行仍指着算的那个路径、指纹行仍是
/// 开算前读到的 [before] 时才写，否则这份哈希描述的已不是这一行的文件，丢弃（下一轮
/// 按新状态再算）。检查与写入在同一事务里。
Future<bool> _recordFullHashIfUnchanged(
  FushiDatabase db,
  VideoBookRow row,
  VideoContentFingerprintRow before,
  VideoContentFingerprint full,
) => db.transaction<bool>(() async {
  final VideoBookRow? live =
      await (db.select(db.videoBookEntries)
            ..where((VideoBookEntries t) => t.bookUid.equals(row.bookUid)))
          .getSingleOrNull();
  if (live == null || live.videoPath != row.videoPath) return false;
  final VideoContentFingerprintRow? now =
      await (db.select(db.videoContentFingerprints)..where(
            ($VideoContentFingerprintsTable t) => t.bookUid.equals(row.bookUid),
          ))
          .getSingleOrNull();
  if (now == null ||
      now.fingerprint != before.fingerprint ||
      now.fileSizeBytes != before.fileSizeBytes ||
      now.fileModifiedAt != before.fileModifiedAt) {
    return false;
  }
  await recordVideoContentFingerprint(db, row.bookUid, full);
  return true;
});

/// 库内视频 [bookUid]（本机文件 [path]）的整文件 SHA-256：制卡写进出处、回跳时核对的
/// 就是它。库里已有（[VideoContentFullHashUpgrader] 后台算过，或上次制卡记回）且文件没
/// 动过就直接用，否则整份读一遍并记回库里。
///
/// 不经这里、直接问 [VideoSourceFingerprint.instance] 的话只有进程内缓存：每次重开 app
/// 第一张卡都要把整部视频读完（机械盘 / 网络盘上几十秒），库里那份白算。
Future<String> libraryVideoFullHash(
  FushiDatabase db, {
  required String bookUid,
  required String path,
  VideoSourceFingerprint? fingerprints,
}) async {
  final VideoSourceFingerprint source =
      fingerprints ?? VideoSourceFingerprint.instance;
  final VideoContentFingerprintRow? stored = (await db
      .videoContentFingerprintsOf(<String>[bookUid]))[bookUid];
  final String? storedHash = fullVideoContentHashOf(stored?.fingerprint);
  if (stored != null && storedHash != null) {
    await source.adopt(
      path,
      sizeBytes: stored.fileSizeBytes,
      modifiedAtMs: stored.fileModifiedAt,
      digest: storedHash,
    );
  }
  final String digest = await source.fingerprint(path);
  if (stored == null || storedHash != null) return digest;
  // 采样指纹那一行描述的正是这份文件时才升级它；对不上（换过文件）留给复查去改正。
  final FileStat stat = await File(path).stat();
  final VideoBookRow? row = (await db.videoBooksByUids(<String>[
    bookUid,
  ]))[bookUid];
  if (row != null &&
      stat.size == stored.fileSizeBytes &&
      stat.modified.millisecondsSinceEpoch == stored.fileModifiedAt) {
    await _recordFullHashIfUnchanged(
      db,
      row,
      stored,
      VideoContentFingerprint(
        sizeBytes: stored.fileSizeBytes,
        modifiedAtMs: stored.fileModifiedAt,
        value: '$_kFullHashPrefix$digest',
      ),
    );
  }
  return digest;
}

/// 后台把采样指纹升级成整文件哈希的调度（[upgradeVideoContentFingerprintsToFullHash]），
/// 每个库一个（[of]）。
///
/// 代价：每个本地视频整份读一遍，之后只有新入库 / 原地换过的文件才再读。原生 SHA-256
/// 本机实测约 2 GB/s，瓶颈是盘：本地 SSD 上一部 27 GB 的原盘十几秒，机械盘 / 千兆网络盘
/// 约 100 MB/s（1 TB 约 3 小时）。所以不在扫描当场做（扫描只记 128 KiB 的采样指纹），
/// 扫描结束 / 视频书架打开后在后台一个文件一个文件地算，同一时刻只读一个文件。
/// [request] 在跑的期间再来只记一笔，跑完补一轮；出错记日志、不影响调用方。
class VideoContentFullHashUpgrader {
  VideoContentFullHashUpgrader(
    this._db, {
    VideoContentFullHashOf fullHashOf = _defaultFullHashOf,
    MediaPlaybackActivity? playback,
  }) : _fullHashOf = fullHashOf,
       _playback = playback;

  static final Expando<VideoContentFullHashUpgrader> _byDb =
      Expando<VideoContentFullHashUpgrader>('VideoContentFullHashUpgrader');

  /// [db] 的那一个调度器（进程内每个库一个，扫描与书架共用）。
  static VideoContentFullHashUpgrader of(FushiDatabase db) =>
      _byDb[db] ??= VideoContentFullHashUpgrader(db);

  final FushiDatabase _db;
  final VideoContentFullHashOf _fullHashOf;
  final MediaPlaybackActivity? _playback;

  Future<int>? _running;
  bool _again = false;
  bool _disposed = false;

  /// 当前这一轮（含跑的期间请求补的几轮）；没在跑时为 null。供测试等待。
  Future<int>? get running => _running;

  /// 请求跑一轮。在跑 → 跑完补一轮。
  void request() {
    if (_disposed) return;
    if (_running != null) {
      _again = true;
      return;
    }
    _running = _run();
  }

  Future<int> _run() async {
    int total = 0;
    try {
      // BUG-5387：登记成本库的后台工作。关库 / 换库（备份恢复等）时它被取消：正在算的
      // 那份整文件哈希不再等（[DatabaseWorkToken.guard]），之后的 SQL 一条都发不出去，
      // 关库等它退出后才真关。
      total = await _db.runBackgroundWork<int>('video.contentFullHashUpgrade', (
        DatabaseWorkToken work,
      ) async {
        int sum = 0;
        do {
          _again = false;
          sum += await upgradeVideoContentFingerprintsToFullHash(
            _db,
            fullHashOf: (String path, VideoFingerprintCancellation? cancel) =>
                work.guard(_fullHashOf(path, cancel)),
            isCancelled: () => _disposed || work.isCancelled,
            playback: _playback,
          );
        } while (_again && !_disposed && !work.isCancelled);
        return sum;
      });
    } on DatabaseWorkCancelledException {
      // 库要关了：这轮没做完，下次开库再补（下一轮从没升级的行接着算）。
    } on Object catch (error, stack) {
      engineLog.log('video.contentFullHashUpgrade', error, stack);
    } finally {
      _running = null;
    }
    return total;
  }

  /// 停止：之后不再开新的文件（当前在算的那一个照常在后台 isolate 算完）。
  void dispose() => _disposed = true;
}
