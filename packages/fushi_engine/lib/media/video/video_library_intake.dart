/// 视频入库单一入口（架构重构 E4，审计 library-model「video-intake-single-entry」）。
///
/// 「一个视频进库」此前没有唯一原语：来源扫描、服务端扫描、导入对话框、外部打开、
/// 下载管线、原盘、媒体服务器、IPTV、在线源、网页视频、互联登记各自拼 uid、各自查重、
/// 各自调 `saveVideoBook`，搬家识别（BUG-2979 / BUG-4820 / BUG-5530）只修在 app 扫描器
/// 一个入口上，别的入口照样带着旧的身份缺陷。
///
/// 现在 `video_books` 的新建 / 覆盖只经这里（fushi_lints 规则
/// `fushi_video_rows_via_intake` 守着：`upsertVideoBook` 只许本文件调，对视频条目表的
/// drift 新建 / 整行覆盖——`into(videoBooks)`、Batch / `TableStatements` 的 `insert*` /
/// `replace*`——只许 fushi_core 的那一个写入原语用）。按身份类别分三个准入，共用一套身份解析与
/// 同一个事务落库实现：
///
/// - [VideoLibraryIntake.admitLocalFiles]：本机文件。身份是归一后的路径，认搬家
///   （正证据，见 `intake/video_move_identity.dart`），新行记内容指纹；用户手动选的单个
///   文件（[VideoContentIdentity]）路径认不出时再按内容认已在库的同一份视频；选择器交来
///   的临时副本（[TransientVideoCopy]）只在要落库时才收进持久目录；
/// - [VideoLibraryIntake.admitDiscTitles]：原盘标题（蓝光 `.mpls` / DVD title 虚拟路径）。
///   身份是成员路径，没有文件内容可比，不认搬家、不记指纹；
/// - [VideoLibraryIntake.admitRemoteReferences]：没有本地文件的引用（流 URL、媒体服务器、
///   在线源、IPTV、来源库网络条目、互联流媒体书）。只做 uid / 路径去重。
///
/// 多集清单（m3u8 拆集、下载、原盘合集）由 [VideoLibraryIntake.admitSplitPlaylist] /
/// [VideoLibraryIntake.reconcileSplitPlaylist] 按条目路径分到上面三类，成员表与条目在
/// 同一个事务里落库。
///
/// 身份规则只在这里改。调用方只提供「这一行长什么样」（[VideoRowDraft]，可以依赖解析
/// 出的 uid：封面文件名、cue 归属都按 uid 起名）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' show min;

import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdate, Value;
import 'package:fushi_audio/fushi_audio_core.dart' show AudioCue;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart' show engineLog;
import 'package:fushi_engine/media/source_library/source_entry_store.dart'
    show SourceEntryStore;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/intake/video_move_identity.dart';
import 'package:fushi_engine/media/video/intake/video_storage_presence.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart'
    show VideoLibraryProjection;
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show PlaylistEntry;
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkOnlyVideoPath;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_library_import.dart'
    show singleVideoBookUid;
import 'package:fushi_engine/media/video/video_path_migration.dart'
    show MovedMediaFiles;
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:path/path.dart' as p;

/// [VideoLibraryIntake.admitSplitPlaylist] 的落库结果。
///
/// * [collectionId] —— playlist 合集 id；`createMediaCollection` 按自然键
///   `(name, collectionType)` 查重复用，所以它**可能是既有合集**。
/// * [episodeUids] —— 各集 uid，有序，长度恒 = 入参 `entries`；复用到的既有 uid 和
///   本次新建的 uid 混在一起，**无法**从这个列表判断新旧。
/// * [createdEpisodeUids] —— **本次调用真新建**的那几集（[episodeUids] 的有序子集）。
///
/// [createdEpisodeUids] 是 `reuseExistingPaths` 复用判据的**唯一真相源**：
/// `admitSplitPlaylist` 在事务内按 [normalizeVideoPath] 归一路径判「已在库」，只有
/// 它知道哪几集是这一次插进去的。调用方**不得**在方法外拿路径自己重扫一遍去猜——
/// 那份判据必须与事务内的规则逐字节一致，一旦漂移就会把崩溃重放误判成新增
/// （BUG-1417：番剧下载重放重复记 `added` 活动事件的形状）。
/// `reuseExistingPaths == false` 时每集都是新建，[createdEpisodeUids] 恒等于
/// [episodeUids]。
typedef SplitPlaylistImportResult = ({
  int collectionId,
  List<String> episodeUids,
  List<String> createdEpisodeUids,
});

/// 一条入库请求的身份：已在库的行按什么认，新行的 `book_uid` 怎么来。
sealed class VideoIdentity {
  const VideoIdentity();
}

/// 身份是归一后的路径（[normalizeVideoPath]）：同路径已在库就复用那一行；新行的 uid 由
/// [uidBase]（缺省按文件名派生 [singleVideoBookUid]）撞了加 ` (n)` 后缀。本地文件还认
/// 搬家：同文件名族的旧行文件已不在、且有正证据是同一个文件时改指旧行。
final class VideoPathIdentity extends VideoIdentity {
  const VideoPathIdentity({this.uidBase});

  final String? uidBase;
}

/// 身份就是外部给定的 [uid]（互联 host 的视频 id、媒体服务器条目、在线源集、IPTV 频道、
/// 网页视频集、导入对话框 / `url.import` 的流 URL）。远端引用：已有同 uid 的行原样复用；本地文件 / 原盘标题：已有同 uid 的行
/// 是这个外部身份在本机的落点，按本次内容覆盖（下载完成把在线行换成本地文件）。
final class VideoUidIdentity extends VideoIdentity {
  const VideoUidIdentity(this.uid);

  final String uid;
}

/// 身份是文件内容：用户手动选的单个本机文件（导入对话框）。先与 [VideoPathIdentity] 一样
/// 按路径认（含搬家）；路径认不出时，在已记内容指纹（`video_content_fingerprints`）的行里
/// 找**同一份内容**——整文件 SHA-256 相同才算（与搬家同一道门槛，采样指纹相同不算），
/// 找到就复用那一行（那一行的文件已不在原处、盘还在线时改指到这次的文件）；都没有才按
/// [uidBase]（缺省按文件名派生）新建。
///
/// 为什么不止认路径：iOS 导入模式与安卓降级时选择器交来的是每次路径都不同的临时副本，
/// 「又选了同一个文件」按路径永远认不出，每选一次就多一行。只服务本机文件
/// （[LocalVideoFileAdmission]）；来源扫描仍按路径认——同一源里刻意放的两份相同文件
/// 各是一行。
final class VideoContentIdentity extends VideoIdentity {
  const VideoContentIdentity({this.uidBase});

  final String? uidBase;
}

/// 每次都是新身份：非复用的清单导入（导入对话框选 m3u8 播放列表，每次是一份新合集），
/// 不与已在库的行合并；uid 由 [uidBase]（缺省按文件名派生）撞了加后缀。对话框的单文件
/// 按内容认（[VideoContentIdentity]），URL 按流身份认（[VideoUidIdentity]），再导入都复用已有行。
final class FreshVideoIdentity extends VideoIdentity {
  const FreshVideoIdentity({this.uidBase});

  final String? uidBase;
}

/// 新建 / 覆盖一行要写的内容。身份列（`book_uid` / `video_path` / `source_id`）由入口
/// 决定，[fields] 里不许带；[title] 单独给，`importedAt` 不给时新行记当前时刻。
final class VideoRowDraft {
  const VideoRowDraft({
    required this.title,
    this.fields = const VideoBooksCompanion(),
    this.cues = const <AudioCue>[],
  });

  final String title;

  /// 其余列（封面、字幕、流规格、播放进度种子、时间戳……）。
  final VideoBooksCompanion fields;

  /// 解析出的字幕 cue，与行同一事务落库（空 = 不写）。
  final List<AudioCue> cues;
}

/// 拿到解析出的 uid（以及要被覆盖的旧行）后产出这一行的内容。只对要新建 / 覆盖的行
/// 调，在事务外跑（抽封面、解析字幕这类慢活放这里）。
typedef VideoRowPreparer =
    Future<VideoRowDraft> Function(String bookUid, VideoBookRow? existing);

/// 内容与 uid 无关时的 [VideoRowPreparer]。
VideoRowPreparer videoRowDraft(VideoRowDraft draft) =>
    (String bookUid, VideoBookRow? existing) async => draft;

/// 一条入库请求。按身份类别分三种，由对应的准入方法收。
sealed class VideoAdmission {
  const VideoAdmission({
    required this.path,
    required this.prepare,
    this.identity = const VideoPathIdentity(),
  });

  /// 请求入库的路径（本机文件路径 / 原盘成员路径 / 引用地址）。
  final String path;
  final VideoIdentity identity;
  final VideoRowPreparer prepare;
}

/// 新位置上的 sidecar 字幕（没有为 null）。惰性：只在认出搬家、旧字幕已失效时才问——
/// 来源扫描挑字幕可能要读候选正文判繁简（`pickSidecarWithScriptSniff`），已在库的复用行
/// 不该为它读盘。
typedef VideoSidecarSubtitleResolver = Future<String?> Function();

/// 本机文件。[movedSubtitle] 给出新位置上的 sidecar 字幕：认出搬家、旧字幕已失效时跟着换。
/// [transientCopy] 非空 = [path] 是会被系统清掉的临时副本，见 [TransientVideoCopy]。
final class LocalVideoFileAdmission extends VideoAdmission {
  const LocalVideoFileAdmission({
    required super.path,
    required super.prepare,
    super.identity,
    this.movedSubtitle,
    this.transientCopy,
  });

  final VideoSidecarSubtitleResolver? movedSubtitle;
  final TransientVideoCopy? transientCopy;
}

/// 请求路径是选择器交来的临时副本（iOS 导入模式 / 安卓没有全文件访问时的 cache 副本，
/// 反馈 HfXM-ECaE8）：不能原样落库（过一阵会被系统清掉）。
///
/// 行要指向这个文件时（新建、外部身份落点覆盖、认出搬家 / 同一份内容的旧行改指），入库
/// 先经 [adopt] 按最终 uid 把它挪进持久目录，行上存的是 [adopt] 返回的路径；按内容认回
/// 已在库、文件还在别处的行时这份副本多余，落库成功后删掉（[VideoAdmitted.videoPath]
/// 给出行上的路径）。
///
/// 临时副本的路径不是身份：iOS 导入模式把副本固定放在 `tmp/<文件名>`，同名文件每次都落到
/// 同一个路径（先删旧的再挪新的）。按路径对上的旧行（2026-11-09 前从 iOS 导入、存的就是
/// 这个易失路径）借这次重选改指到持久副本；内容与旧行记的指纹对不上时不认。
final class TransientVideoCopy {
  const TransientVideoCopy({required this.adopt});

  /// 把副本挪进 [bookUid] 的持久位置，返回新路径（挪走后原路径不再有文件）。
  final Future<String> Function(String bookUid) adopt;
}

/// 原盘标题（蓝光 `.mpls` / DVD title）。
final class DiscTitleAdmission extends VideoAdmission {
  const DiscTitleAdmission({
    required super.path,
    required super.prepare,
    super.identity,
  });
}

/// 没有本地文件的引用（[isNetworkOnlyVideoPath] 一类）。
final class RemoteVideoReferenceAdmission extends VideoAdmission {
  const RemoteVideoReferenceAdmission({
    required super.path,
    required super.prepare,
    super.identity,
  });
}

/// 按路径把清单条目分到身份类别（[VideoLibraryIntake.admitSplitPlaylist] 用）。
VideoAdmission videoAdmissionForPath(
  String path, {
  required VideoIdentity identity,
  required VideoRowPreparer prepare,
}) {
  if (isDiscMemberPath(path)) {
    return DiscTitleAdmission(path: path, identity: identity, prepare: prepare);
  }
  if (isNetworkOnlyVideoPath(path) || path.contains('://')) {
    return RemoteVideoReferenceAdmission(
      path: path,
      identity: identity,
      prepare: prepare,
    );
  }
  return LocalVideoFileAdmission(
    path: path,
    identity: identity,
    prepare: prepare,
  );
}

/// 一条请求的结果种类。
enum VideoAdmissionKind {
  /// 新建了一行。
  created,

  /// 已在库（同路径 / 同 uid / 同一批里前面刚建的），复用，内容不动。
  reused,

  /// 认出是搬了家的旧行：旧行改指新路径，进度 / cue / 标签 / 合集全保住。
  moved,

  /// 外部身份在本机的落点换了内容（[VideoUidIdentity] 的本地文件 / 原盘标题）。
  replaced,
}

/// 一条请求的结果。
sealed class VideoAdmissionOutcome {
  const VideoAdmissionOutcome(this.requestedPath);

  /// 请求里的路径。
  final String requestedPath;

  /// 落成的行；失败时抛出当时的错误（原样的栈）。
  VideoAdmitted get admittedOrThrow => switch (this) {
    final VideoAdmitted ok => ok,
    VideoAdmissionFailed(:final Object error, :final StackTrace stackTrace) =>
      Error.throwWithStackTrace(error, stackTrace),
  };
}

final class VideoAdmitted extends VideoAdmissionOutcome {
  const VideoAdmitted({
    required String requestedPath,
    required this.bookUid,
    required this.kind,
    required this.videoPath,
  }) : super(requestedPath);

  final String bookUid;
  final VideoAdmissionKind kind;

  /// 落成的行上存的路径。一般等于 [requestedPath]；临时副本（[TransientVideoCopy]）是
  /// 收进持久目录后的路径，按内容认回别处的行时是那一行的路径（这次交来的副本已被删掉）。
  /// 调用方之后要再碰这份文件（失败重试、挂字幕）一律用它，不要再用请求路径。
  final String videoPath;

  bool get isNew => kind == VideoAdmissionKind.created;
}

/// 这一条没落成（只在 [VideoAdmissionAtomicity.perItem] 下出现）。
final class VideoAdmissionFailed extends VideoAdmissionOutcome {
  const VideoAdmissionFailed({
    required String requestedPath,
    required this.error,
    required this.stackTrace,
  }) : super(requestedPath);

  final Object error;
  final StackTrace stackTrace;
}

/// 一批请求怎么落库。
enum VideoAdmissionAtomicity {
  /// 每条一个事务，一条失败只作废这一条（BUG-2570：扫描里一个坏字幕不掀掉整批）。
  perItem,

  /// 整批（连同调用方的成员表写入）一个事务，任何一条失败整批回滚并抛出。
  allOrNothing,
}

/// 复用到的已在库行的来源归属怎么处理（新行一律记本次的 sourceId）。
enum VideoSourceClaim {
  /// 没有归属的行认领到本次来源（下载、原盘、清单入库）。
  unownedRows,

  /// 没有归属的行保持无归属（来源扫描的散装文件：手动导入的行不被来源认领，移除来源
  /// 时不连带删掉）。
  newRowsOnly,
}

/// 视频入库单一入口，见库注释。
class VideoLibraryIntake {
  VideoLibraryIntake(this._db, {VideoContentProbe? contentProbe})
    : _repo = VideoBookRepository(_db),
      contentProbe = contentProbe ?? VideoContentProbe();

  final FushiDatabase _db;
  final VideoBookRepository _repo;

  /// 本机文件内容指纹（搬家判据与入库记账共用一次计算；扫描结束后的补算复用它）。
  final VideoContentProbe contentProbe;

  /// 本机文件入库。
  Future<List<VideoAdmissionOutcome>> admitLocalFiles(
    List<LocalVideoFileAdmission> items, {
    int? sourceId,
    VideoSourceClaim claim = VideoSourceClaim.unownedRows,
    VideoAdmissionAtomicity atomicity = VideoAdmissionAtomicity.perItem,
    void Function(String path)? onItem,
    Future<void> Function(List<VideoAdmissionOutcome> outcomes)? alongside,
  }) => _admit(
    items,
    sourceId: sourceId,
    claim: claim,
    atomicity: atomicity,
    onItem: onItem,
    alongside: alongside,
  );

  /// 原盘标题入库。
  Future<List<VideoAdmissionOutcome>> admitDiscTitles(
    List<DiscTitleAdmission> items, {
    int? sourceId,
    VideoSourceClaim claim = VideoSourceClaim.unownedRows,
    VideoAdmissionAtomicity atomicity = VideoAdmissionAtomicity.allOrNothing,
    Future<void> Function(List<VideoAdmissionOutcome> outcomes)? alongside,
  }) => _admit(
    items,
    sourceId: sourceId,
    claim: claim,
    atomicity: atomicity,
    alongside: alongside,
  );

  /// 远端引用入库。
  Future<List<VideoAdmissionOutcome>> admitRemoteReferences(
    List<RemoteVideoReferenceAdmission> items, {
    int? sourceId,
    VideoSourceClaim claim = VideoSourceClaim.unownedRows,
    VideoAdmissionAtomicity atomicity = VideoAdmissionAtomicity.perItem,
    void Function(String path)? onItem,
    Future<void> Function(List<VideoAdmissionOutcome> outcomes)? alongside,
  }) => _admit(
    items,
    sourceId: sourceId,
    claim: claim,
    atomicity: atomicity,
    onItem: onItem,
    alongside: alongside,
  );

  /// 统一合集：把一个多集清单拆成 N 条独立视频行 + 一个 playlist 合集（成员按序），
  /// 整批一个事务。是「导入时拆集」的单一真相源，落库形状沿用已删除的 v38 拆集迁移
  /// （uid 由文件名派生、撞了加后缀；currentEpisode 恒 0；不带进度——进度只在
  /// `video_progress`，由 `VideoProgressStore` 写）。条目按路径分进三类准入
  /// （[videoAdmissionForPath]）。
  ///
  /// [reuseExistingPaths]：true 时同路径已在库的集复用（[VideoPathIdentity]，本地文件
  /// 还认搬家），无归属的认领到 [sourceId]；false 时每集都新建（[FreshVideoIdentity]）。
  ///
  /// 封面不在此处理：调用方拿到 [SplitPlaylistImportResult.episodeUids] 后自行抽封面并
  /// 更新首集。[origin] / [organizeKey]：新建合集带的整理身份。
  ///
  /// [SplitPlaylistImportResult.createdEpisodeUids] 是「本次真新建」的唯一判据
  /// （BUG-1417：调用方不得拿路径自己重扫去猜）。
  Future<SplitPlaylistImportResult> admitSplitPlaylist({
    required String collectionName,
    required List<PlaylistEntry> entries,
    int? sourceId,
    bool reuseExistingPaths = false,
    CollectionOrigin origin = CollectionOrigin.user,
    String? organizeKey,
  }) async {
    final List<String> episodeUids = <String>[];
    final List<String> createdUids = <String>[];
    int collectionId = 0;
    await _admit(
      <VideoAdmission>[
        for (final PlaylistEntry e in entries) _entry(e, reuseExistingPaths),
      ],
      sourceId: sourceId,
      claim: VideoSourceClaim.unownedRows,
      atomicity: VideoAdmissionAtomicity.allOrNothing,
      alongside: (List<VideoAdmissionOutcome> outcomes) async {
        for (final VideoAdmissionOutcome outcome in outcomes) {
          final VideoAdmitted ok = outcome.admittedOrThrow;
          episodeUids.add(ok.bookUid);
          if (ok.isNew) createdUids.add(ok.bookUid);
        }
        collectionId = await _db.createMediaCollection(
          collectionName,
          collectionType: 'playlist',
          origin: origin,
          organizeKey: organizeKey,
        );
        for (final String uid in episodeUids) {
          await _db.addToCollection(
            collectionId,
            MediaKind.video,
            uid,
            userIntent: false,
          );
        }
      },
    );
    return (
      collectionId: collectionId,
      episodeUids: episodeUids,
      createdEpisodeUids: createdUids,
    );
  }

  /// 统一合集：把**已存在**的 playlist 合集 [collectionId] 的成员对齐到当前清单
  /// [entries]（BUG-830：磁盘上编辑 m3u8 增删某集后，合集成员永不更新）。
  ///
  /// 同名集可以来自不同目录，首导时有各自的 uid。先按归一路径一对一保留原成员，
  /// 剩余路径交给首导的准入器识别，最终按真实 uid 对账。先加后删，只解绑，不删视频。
  Future<({int added, int removed})> reconcileSplitPlaylist({
    required int collectionId,
    required List<PlaylistEntry> entries,
    int? sourceId,
  }) async {
    final List<MediaCollectionItemRow> items = await _db.getCollectionItems(
      collectionId,
    );
    final Map<String, PlaylistEntry> pending = <String, PlaylistEntry>{};
    for (final PlaylistEntry entry in entries) {
      pending.putIfAbsent(normalizeVideoPath(entry.path), () => entry);
    }
    final Map<String, VideoBookRow> members = <String, VideoBookRow>{};
    final Set<String> retained = <String>{};
    final Map<String, List<VideoBookRow>> unmatched =
        <String, List<VideoBookRow>>{};
    final Map<String, VideoBookRow> memberRows = await _db
        .videoBooksByUids(<String>[
          for (final MediaCollectionItemRow item in items)
            if (item.mediaType == MediaKind.video.dbValue) item.entryKey,
        ]);
    for (final MediaCollectionItemRow item in items) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      final VideoBookRow? row = memberRows[item.entryKey];
      if (row == null) continue;
      members[row.bookUid] = row;
      final String path = rootRegistry.localPathOrEmpty(row.videoPath);
      if (pending.remove(normalizeVideoPath(path)) != null) {
        retained.add(row.bookUid);
      } else {
        (unmatched[coreSingleVideoBookUid(path)] ??= <VideoBookRow>[]).add(row);
      }
    }

    // 搬家判据也要能找到带后缀的成员。只有剩余新旧各一集时才有唯一候选，
    // 且仍须通过准入器的搬家证据；不能把刚按路径留下的另一季当成候选。
    final Map<String, int> pendingCounts = <String, int>{};
    for (final PlaylistEntry entry in pending.values) {
      final String base = coreSingleVideoBookUid(entry.path);
      pendingCounts[base] = (pendingCounts[base] ?? 0) + 1;
    }
    final Map<String, String> moveCandidates = <String, String>{};
    final List<VideoAdmission> missing = <VideoAdmission>[];
    final _AdmissionBatch lookup = _AdmissionBatch(_db, sourceId: sourceId);
    for (final PlaylistEntry entry in pending.values) {
      final VideoAdmission request = _entry(entry, true);
      final String base = coreSingleVideoBookUid(entry.path);
      final List<VideoBookRow>? old = unmatched[base];
      if (request is LocalVideoFileAdmission &&
          pendingCounts[base] == 1 &&
          old != null &&
          old.length == 1 &&
          await lookup.uidAtPath(entry.path) == null) {
        final VideoBookRow previous = old.single;
        final String before = rootRegistry.localPathOrEmpty(previous.videoPath);
        // BUG-830：只有清单、两边文件都不在本机时，改写相对目录不生成副本，
        // 也不在没有文件证据时改指旧行。网络引用始终按实际地址对账。
        if (before.isNotEmpty &&
            !before.contains('://') &&
            p.basename(before) == p.basename(entry.path) &&
            !await File(entry.path).exists() &&
            !await File(before).exists()) {
          retained.add(previous.bookUid);
          continue;
        }
        moveCandidates[singleVideoBookUid(entry.path)] = previous.bookUid;
      }
      missing.add(request);
    }
    int added = 0;
    int removed = 0;
    await _admit(
      missing,
      sourceId: sourceId,
      claim: VideoSourceClaim.unownedRows,
      atomicity: VideoAdmissionAtomicity.allOrNothing,
      playlistMoveCandidates: moveCandidates,
      alongside: (List<VideoAdmissionOutcome> outcomes) async {
        if (sourceId != null) {
          for (final String uid in retained) {
            if (members[uid]!.sourceId == null) {
              await _repo.assignSourceIfNull(uid, sourceId);
            }
          }
        }
        for (final VideoAdmissionOutcome outcome in outcomes) {
          final String uid = outcome.admittedOrThrow.bookUid;
          if (!retained.add(uid) || members.containsKey(uid)) continue;
          await _db.addToCollection(
            collectionId,
            MediaKind.video,
            uid,
            userIntent: false,
          );
          added++;
        }
        for (final String uid in members.keys) {
          if (retained.contains(uid)) continue;
          await _db.removeFromCollection(
            collectionId,
            MediaKind.video,
            uid,
            userIntent: false,
          );
          removed++;
        }
      },
    );
    return (added: added, removed: removed);
  }

  /// 清单条目 → 入库请求：标题空取文件名，默认内嵌轨 0。
  static VideoAdmission _entry(PlaylistEntry e, bool reuseExistingPaths) {
    final String base = coreSingleVideoBookUid(e.path);
    return videoAdmissionForPath(
      e.path,
      identity: reuseExistingPaths
          ? VideoPathIdentity(uidBase: base)
          : FreshVideoIdentity(uidBase: base),
      prepare: videoRowDraft(
        VideoRowDraft(
          title: e.title.isNotEmpty
              ? e.title
              : p.basenameWithoutExtension(e.path),
          fields: const VideoBooksCompanion(
            embeddedSubtitleTrack: Value<int?>(0),
          ),
        ),
      ),
    );
  }

  // ── 身份解析 + 落库 ──────────────────────────────────────────────────

  Future<List<VideoAdmissionOutcome>> _admit(
    List<VideoAdmission> items, {
    Map<String, String>? playlistMoveCandidates,
    required int? sourceId,
    required VideoSourceClaim claim,
    required VideoAdmissionAtomicity atomicity,
    void Function(String path)? onItem,
    Future<void> Function(List<VideoAdmissionOutcome> outcomes)? alongside,
  }) async {
    if (items.isEmpty && alongside == null) {
      return const <VideoAdmissionOutcome>[];
    }
    final _AdmissionBatch batch = _AdmissionBatch(
      _db,
      sourceId: sourceId,
      playlistMoveCandidates: playlistMoveCandidates,
    );
    final StreamSubscription<Set<TableUpdate>> writes = batch.watchWrites();
    final List<VideoAdmissionOutcome> outcomes;
    try {
      outcomes = atomicity == VideoAdmissionAtomicity.allOrNothing
          ? await _admitAllOrNothing(
              items,
              batch,
              sourceId,
              claim,
              onItem: onItem,
              alongside: alongside,
            )
          : await _admitEach(items, batch, sourceId, claim, onItem: onItem);
    } finally {
      // 退订当场生效，不等它的 future：那个 future 由建流的 zone 完成，假时钟里等不到。
      unawaited(writes.cancel());
      batch.dropPrefetched();
    }
    if (atomicity == VideoAdmissionAtomicity.perItem) {
      await _applyMovesAndOwnership(batch, sourceId);
      if (alongside != null) await alongside(outcomes);
    }
    return outcomes;
  }

  /// 整批两段：解析（含调用方 prepare 与文件 IO）全在事务外，落库一个事务。
  Future<List<VideoAdmissionOutcome>> _admitAllOrNothing(
    List<VideoAdmission> items,
    _AdmissionBatch batch,
    int? sourceId,
    VideoSourceClaim claim, {
    void Function(String path)? onItem,
    Future<void> Function(List<VideoAdmissionOutcome> outcomes)? alongside,
  }) async {
    final List<_Plan> plans = <_Plan>[];
    for (int i = 0; i < items.length; i++) {
      await batch.prefetchBlockAt(items, i);
      onItem?.call(items[i].path);
      plans.add(await _resolve(items[i], batch, sourceId, claim));
    }
    final List<VideoAdmissionOutcome> outcomes = await _db.transaction(
      () async {
        final List<VideoAdmissionOutcome> outcomes = <VideoAdmissionOutcome>[
          for (final _Plan plan in plans) await _commit(plan, sourceId, batch),
        ];
        await _applyMovesAndOwnership(batch, sourceId);
        if (alongside != null) await alongside(outcomes);
        return outcomes;
      },
    );
    for (final _Plan plan in plans) {
      await _discardRedundantCopy(plan);
    }
    return outcomes;
  }

  /// 逐条交替：一条解析完立刻在它自己的事务里落库（与旧扫描器「解析一条落一行」同），
  /// 书架逐条出现，峰值内存不随批大小涨，中途崩溃 / 取消时已落成的行留着；失败只作废
  /// 那一条。跨条的决定（占用的 uid / 认领的路径 / moves / merges）记在共用的
  /// [_AdmissionBatch] 里，搬家与归属在循环后一次结算。
  Future<List<VideoAdmissionOutcome>> _admitEach(
    List<VideoAdmission> items,
    _AdmissionBatch batch,
    int? sourceId,
    VideoSourceClaim claim, {
    void Function(String path)? onItem,
  }) async {
    final List<VideoAdmissionOutcome> outcomes = <VideoAdmissionOutcome>[];
    for (int i = 0; i < items.length; i++) {
      final VideoAdmission item = items[i];
      await batch.prefetchBlockAt(items, i);
      onItem?.call(item.path);
      try {
        final _Plan plan = await _resolve(item, batch, sourceId, claim);
        if (plan.kind == VideoAdmissionKind.reused) {
          // 认回的行只可能要撤「已归档」，那一步自己开事务；没归档就零写入、不开事务。
          outcomes.add(await _commit(plan, sourceId, batch));
        } else {
          outcomes.add(
            await _db.transaction(() => _commit(plan, sourceId, batch)),
          );
          // 在外层事务里跑时，表更新通知要等外层提交才发：自己写过的不靠通知认。
          batch.dropPrefetched();
        }
        await _discardRedundantCopy(plan);
      } on DatabaseWorkCancelledException {
        rethrow;
      } catch (error, stack) {
        outcomes.add(
          VideoAdmissionFailed(
            requestedPath: item.path,
            error: error,
            stackTrace: stack,
          ),
        );
      }
    }
    return outcomes;
  }

  /// 一条请求的解析（不写库）：身份 + 本机文件要记的内容指纹。指纹在这里（事务外）算好，
  /// [_commit] 只写库——库根在网络盘上时（BUG-3756）读文件首尾不占写锁。
  Future<_Plan> _resolve(
    VideoAdmission item,
    _AdmissionBatch s,
    int? sourceId,
    VideoSourceClaim claim,
  ) async {
    final _Plan plan = await _resolveIdentity(item, s, sourceId, claim);
    if (item is! LocalVideoFileAdmission) return plan;
    return switch (plan.kind) {
      // 指纹跟着行走：同一份内容，修改时刻按新位置刷新；认定时算过整文件哈希就记
      // 整文件哈希，不降回采样指纹。
      VideoAdmissionKind.moved => plan.withFingerprint(
        await contentProbe.bestKnown(plan.storedPath),
      ),
      // 文件还在原处时就记下指纹：以后搬了家才认得出是同一个文件。
      VideoAdmissionKind.created || VideoAdmissionKind.replaced =>
        plan.withFingerprint(await contentProbe.sampled(plan.storedPath)),
      VideoAdmissionKind.reused => plan,
    };
  }

  /// 一条请求的身份解析（按需读库 + 文件判据 + 调用方的 prepare，不写库）。
  Future<_Plan> _resolveIdentity(
    VideoAdmission item,
    _AdmissionBatch s,
    int? sourceId,
    VideoSourceClaim claim,
  ) async {
    final String path = item.path;
    final bool physical =
        item is LocalVideoFileAdmission || item is DiscTitleAdmission;
    switch (item.identity) {
      case VideoUidIdentity(:final String uid):
        final VideoBookRow? existing = await s.existingRow(uid);
        if (existing != null && !physical) {
          return _Plan.reuse(
            item,
            uid,
            rootRegistry.localPathOrEmpty(existing.videoPath),
          );
        }
        final String stored = await _settledPath(item, uid);
        final VideoRowDraft draft = await item.prepare(uid, existing);
        s.claimPath(normalizeVideoPath(stored), uid);
        return _Plan.write(
          item,
          uid,
          stored,
          draft,
          existing == null
              ? VideoAdmissionKind.created
              : VideoAdmissionKind.replaced,
        );
      case FreshVideoIdentity(:final String? uidBase):
        return _create(item, s, uidBase);
      case VideoPathIdentity(:final String? uidBase):
        return await _resolveByPath(item, s, sourceId, claim) ??
            await _create(item, s, uidBase);
      case VideoContentIdentity(:final String? uidBase):
        if (item is! LocalVideoFileAdmission) {
          throw ContractError.value(
            path,
            'item',
            'VideoContentIdentity only identifies local video files',
          );
        }
        return await _resolveByPath(item, s, sourceId, claim) ??
            await _resolveByContent(item, s, sourceId, claim) ??
            await _create(item, s, uidBase);
    }
  }

  /// 按归一路径认（[VideoPathIdentity]，也是 [VideoContentIdentity] 的第一步）：本机文件
  /// 先认搬家，再认同路径已在库的行；都不是为 null。
  Future<_Plan?> _resolveByPath(
    VideoAdmission item,
    _AdmissionBatch s,
    int? sourceId,
    VideoSourceClaim claim,
  ) async {
    final bool physical =
        item is LocalVideoFileAdmission || item is DiscTitleAdmission;
    final String? liveUid = await s.uidAtPath(item.path);
    if (item is LocalVideoFileAdmission) {
      final _Plan? moved = await _resolveMove(item, s, liveUid: liveUid);
      if (moved != null) return moved;
    }
    if (liveUid == null) return null;
    final VideoBookRow? row = await s.existingRow(liveUid);
    if (item is LocalVideoFileAdmission &&
        item.transientCopy != null &&
        row != null) {
      return _resolveVolatileRow(item, s, row);
    }
    if (physical) await s.considerReown(liveUid, item.path, sourceId);
    if (sourceId != null && claim == VideoSourceClaim.unownedRows) {
      await s.claimIfUnowned(liveUid);
    }
    return _Plan.reuse(
      item,
      liveUid,
      row == null ? item.path : rootRegistry.localPathOrEmpty(row.videoPath),
    );
  }

  /// 临时副本（[TransientVideoCopy]）的路径对上了已在库的行 [row]：这一行存的就是易失的
  /// 选择器路径（iOS 导入模式的 `tmp/<文件名>`，同名文件每次落到同一个路径），这份文件
  /// 就是行上那份。原样复用会让行继续指着会被系统清掉的副本，所以借这次重选改指到收进
  /// 持久目录的副本（进度 / cue / 标签 / 合集都在原 uid 上）。旧行记过指纹而内容对不上
  /// （同名的另一个文件覆盖了这个路径）时不认，交给按内容认身份 / 新建，为 null。
  Future<_Plan?> _resolveVolatileRow(
    LocalVideoFileAdmission item,
    _AdmissionBatch s,
    VideoBookRow row,
  ) async {
    final VideoContentFingerprintRow? known = (await s.fingerprints(
      _db,
    ))[row.bookUid];
    if (known != null &&
        await matchVideoContent(
              known,
              item.path,
              sampledOf: contentProbe.sampled,
              fullHashOf: contentProbe.full,
            ) ==
            VideoContentMatch.different) {
      return null;
    }
    return _planMove(item, s, row);
  }

  /// [VideoContentIdentity] 的第二步：已记内容指纹的行里有没有与 [item] 同一份内容的
  /// （[_sameContent]）。有且文件还在 → 复用（这次交来的临时副本多余，落库后删掉）；
  /// 文件已不在、存储在线 → 改指到这次的文件（进度 / cue / 标签 / 合集全在原 uid 上）；
  /// 文件所在的存储不在线 → 不认（盘回来时旧行仍指着它，与搬家判据共用
  /// [videoRowFilePresence]）。都没有为 null。
  Future<_Plan?> _resolveByContent(
    LocalVideoFileAdmission item,
    _AdmissionBatch s,
    int? sourceId,
    VideoSourceClaim claim,
  ) async {
    final int? size = await _localFileSize(item.path);
    if (size == null) return null;
    for (final VideoContentFingerprintRow known in (await s.fingerprints(
      _db,
    )).values) {
      if (known.fileSizeBytes != size) continue;
      final VideoBookRow? row = await s.existingRow(known.bookUid);
      if (row == null || !isVideoContentFingerprintCandidate(row)) continue;
      if (!await _sameContent(known, row, item.path)) continue;
      final String rowPath = rootRegistry.localPathOrEmpty(row.videoPath);
      final VideoRowFilePresence presence = await videoRowFilePresence(rowPath);
      // 存储不在线：不认这一行，看下一行。
      if (presence == VideoRowFilePresence.storageOffline) continue;
      if (presence == VideoRowFilePresence.missing) {
        return _planMove(item, s, row);
      }
      if (sourceId != null && claim == VideoSourceClaim.unownedRows) {
        await s.claimIfUnowned(row.bookUid);
      }
      // 不变量：按内容认回的行，路径一定不是这次交来的文件。路径对得上的行在
      // [_resolveByPath] 已交给 [_resolveVolatileRow]，那边只在内容 different 时放手，
      // 而内容 different 的行 [_sameContent] 不会认回来。下面仍按它守住删除：万一不变量
      // 被改坏，副本就是行上的文件，删了就丢数据。
      final bool copyIsRowFile =
          normalizeVideoPath(rowPath) == normalizeVideoPath(item.path);
      assert(!copyIsRowFile, 'content match on the admitted file own row path');
      return _Plan.reuse(
        item,
        row.bookUid,
        rowPath,
        // 行上那份文件在别处还在：这次交来的临时副本多余，落库后删掉。
        discardsTransientCopy: item.transientCopy != null && !copyIsRowFile,
      );
    }
    return null;
  }

  /// 库里记着指纹 [known] 的行 [row] 与 [path] 上的文件是不是同一份内容。只认整文件
  /// SHA-256 相同：[known] 是整文件哈希直接比（[matchVideoContent]）；[known] 只是采样
  /// 指纹（后台还没升级到）且采样相同时，[row] 的文件还在就两边各整份算一次再比，
  /// 不在就不认。
  Future<bool> _sameContent(
    VideoContentFingerprintRow known,
    VideoBookRow row,
    String path,
  ) async {
    switch (await matchVideoContent(
      known,
      path,
      sampledOf: contentProbe.sampled,
      fullHashOf: contentProbe.full,
    )) {
      case VideoContentMatch.same:
        return true;
      case VideoContentMatch.different:
      case VideoContentMatch.unknown:
        return false;
      case VideoContentMatch.unconfirmed:
        final VideoContentFingerprint? mine = await contentProbe.full(path);
        if (mine == null || !mine.isFullHash) return false;
        final VideoContentFingerprint? theirs = await contentProbe.full(
          rootRegistry.localPathOrEmpty(row.videoPath),
        );
        return theirs != null &&
            theirs.isFullHash &&
            theirs.sizeBytes == mine.sizeBytes &&
            theirs.value == mine.value;
    }
  }

  /// 行要指向 [item] 的文件时实际存的路径：临时副本（[TransientVideoCopy]）先按 [uid]
  /// 收进持久目录，算过的指纹跟着转过去；其余就是请求路径。
  Future<String> _settledPath(VideoAdmission item, String uid) async {
    final TransientVideoCopy? copy = item is LocalVideoFileAdmission
        ? item.transientCopy
        : null;
    if (copy == null) return item.path;
    final String stored = await copy.adopt(uid);
    if (stored != item.path) await contentProbe.relocated(item.path, stored);
    return stored;
  }

  /// 按内容认回别处已在库、文件还在的行后，这次交来的临时副本（[TransientVideoCopy]）
  /// 多余：删掉，不在选择器缓存里留一份整片视频。只认解析时定下的
  /// [_Plan.discardsTransientCopy]，不凭「复用」二字删——按路径认回的行存的可能就是这个
  /// 副本。删不掉只记日志：行已落成，副本由系统清缓存时带走。
  Future<void> _discardRedundantCopy(_Plan plan) async {
    if (!plan.discardsTransientCopy) return;
    try {
      final File copy = File(plan.item.path);
      if (await copy.exists()) await copy.delete();
    } on FileSystemException catch (error, stack) {
      engineLog.log('VideoLibraryIntake.discardRedundantCopy', error, stack);
    }
  }

  Future<_Plan> _create(
    VideoAdmission item,
    _AdmissionBatch s,
    String? uidBase,
  ) async {
    final String uid = await s.takeUid(
      uidBase ?? singleVideoBookUid(item.path),
    );
    final String stored = await _settledPath(item, uid);
    final VideoRowDraft draft = await item.prepare(uid, null);
    s.claimPath(normalizeVideoPath(stored), uid);
    return _Plan.write(item, uid, stored, draft, VideoAdmissionKind.created);
  }

  /// BUG-2979 / BUG-4820 / BUG-5530：同文件名族的旧行文件已经不在原处，**而且有正证据**
  /// 说明这就是搬走的那个文件（[videoRowMoveEvidence]）时，改指旧行（新路径还没有行）或
  /// 把旧行并进新路径上已建出的 `X (2)`（返回 null，交给路径复用）。光凭「旧文件没了」
  /// 不算：扫描不回收已删文件的行，删掉 A 剧再放进 B 剧的 `01.mkv` 时旧文件同样不在。
  Future<_Plan?> _resolveMove(
    LocalVideoFileAdmission item,
    _AdmissionBatch s, {
    required String? liveUid,
  }) async {
    final VideoBookRow? candidate = await s.moveCandidate(
      singleVideoBookUid(item.path),
    );
    if (candidate == null || candidate.bookUid == liveUid) return null;
    final VideoMoveEvidence evidence = await videoRowMoveEvidence(
      candidate,
      item.path,
      knownSizeOf: (String oldPath) async => (await _db.videoFileSpec(
        rootRegistry.toStored(oldPath),
      ))?.fileSizeBytes,
      knownContent: (await s.fingerprints(_db))[candidate.bookUid],
      contentOf: contentProbe.sampled,
      fullContentOf: contentProbe.full,
    );
    if (evidence == VideoMoveEvidence.none) return null;
    s.spendMoveCandidate(singleVideoBookUid(item.path));
    if (liveUid != null) {
      // 修复前已经建出了 `X (2)`：把旧行并进在世的那一行再删旧行。
      s.merges.add((stale: candidate, liveUid: liveUid));
      return null;
    }
    return _planMove(item, s, candidate);
  }

  /// 原行 [candidate] 改指 [item] 的文件（搬家 / 同一份内容的旧行）：进度 / 字幕 cue /
  /// 标签 / 合集归属 / 统计全在原 bookUid 上，原样保住。字幕 sidecar 只在旧字幕已失效、
  /// 新位置有字幕时才跟着换。临时副本先收进 [candidate] 的持久目录再改指。
  Future<_Plan> _planMove(
    LocalVideoFileAdmission item,
    _AdmissionBatch s,
    VideoBookRow candidate,
  ) async {
    s.spendMoveCandidate(candidate.bookUid);
    final String stored = await _settledPath(item, candidate.bookUid);
    final String oldVideoPath = rootRegistry.localPathOrEmpty(
      candidate.videoPath,
    );
    s.moves[oldVideoPath] = stored;
    final VideoSidecarSubtitleResolver? movedSubtitle = item.movedSubtitle;
    // 本机解析不了的字幕文件不是本机能判死活的文件，不跟着换。
    if (movedSubtitle != null) {
      if (candidate.subtitleSource case StoredSubtitleFile(
        :final StoredPath path,
      )) {
        final String? oldSubtitle = rootRegistry.tryResolve(path);
        if (await isDeadLocalVideoCompanion(oldSubtitle)) {
          if (await movedSubtitle() case final String newSubtitle) {
            s.moves[oldSubtitle!] = newSubtitle;
          }
        }
      }
    }
    s.moves.addAll(
      await movedVideoCompanionFiles(
        oldVideoPath: oldVideoPath,
        newVideoPath: stored,
        candidates: <String?>[
          rootRegistry.tryResolveNullable(candidate.coverPath),
          // 副字幕源在逐条播放设置里（v183 F5b）。
          switch ((await VideoPlaybackSettingsStore(
            _db,
          ).row(candidate.bookUid))?.secondarySubtitle) {
            StoredSubtitleFile(:final StoredPath path) =>
              rootRegistry.tryResolve(path),
            _ => null,
          },
          ...await s.sidecarArtifactPaths(_db),
        ],
      ),
    );
    s.movedUids.add(candidate.bookUid);
    s.claimPath(normalizeVideoPath(stored), candidate.bookUid);
    return _Plan.moved(item, candidate.bookUid, stored);
  }

  /// 一条请求落库（调用方已开好事务；[VideoAdmissionKind.reused] 不写行，可以不开）。
  Future<VideoAdmissionOutcome> _commit(
    _Plan plan,
    int? sourceId,
    _AdmissionBatch batch,
  ) async {
    final VideoAdmission item = plan.item;
    final String uid = plan.bookUid;
    // 本机原件 / 原盘标题此刻就在盘上（入库只收找得到的文件）：认到的行若是「已归档」
    // （用户删了原件、留了记录），文件回来了就取消归档——重扫认回、重新导入、下载重登记
    // 都走这里，不各写一份（用户 2026-12-17）。预取时就知道没归档的行不必再问。
    if ((item is LocalVideoFileAdmission || item is DiscTitleAdmission) &&
        !batch.knownUnarchived(uid)) {
      await _db.clearVideoBooksArchived(<String>[uid]);
    }
    switch (plan.kind) {
      case VideoAdmissionKind.reused:
        return VideoAdmitted(
          requestedPath: item.path,
          bookUid: uid,
          kind: VideoAdmissionKind.reused,
          videoPath: plan.storedPath,
        );
      case VideoAdmissionKind.moved:
        await _recordFingerprint(uid, plan.fingerprint);
        return VideoAdmitted(
          requestedPath: item.path,
          bookUid: uid,
          kind: VideoAdmissionKind.moved,
          videoPath: plan.storedPath,
        );
      case VideoAdmissionKind.created:
        final VideoBookRow? raced = await _db.getVideoBookByBookUid(uid);
        if (raced != null) {
          switch (item) {
            // 外部身份的引用：解析之后别的写手先建了同一个身份，就是它。
            case RemoteVideoReferenceAdmission()
                when item.identity is VideoUidIdentity:
              return VideoAdmitted(
                requestedPath: item.path,
                bookUid: uid,
                kind: VideoAdmissionKind.reused,
                videoPath: rootRegistry.localPathOrEmpty(raced.videoPath),
              );
            // 本机落点：外部身份的内容以本次为准（与 [VideoAdmissionKind.replaced] 同）。
            case LocalVideoFileAdmission() || DiscTitleAdmission()
                when item.identity is VideoUidIdentity:
              break;
            // 解析之后别的写手占了这个派生 uid：不覆盖别人的行。
            default:
              throw StateError('video book_uid taken concurrently: $uid');
          }
        }
      case VideoAdmissionKind.replaced:
        break;
    }
    final VideoRowDraft draft = plan.draft!;
    assert(
      !draft.fields.bookUid.present &&
          !draft.fields.videoPath.present &&
          !draft.fields.sourceId.present &&
          !draft.fields.title.present,
      'identity columns belong to VideoLibraryIntake',
    );
    final String storedPath = plan.storedPath;
    final bool created = plan.kind == VideoAdmissionKind.created;
    await _db.upsertVideoBook(
      draft.fields.copyWith(
        bookUid: Value<String>(uid),
        title: Value<String>(draft.title),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(storedPath)),
        sourceId: created && sourceId != null
            ? Value<int?>(sourceId)
            : const Value<int?>.absent(),
        importedAt: draft.fields.importedAt.present || !created
            ? draft.fields.importedAt
            : Value<int?>(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    if (draft.cues.isNotEmpty) {
      await _repo.saveCues(bookUid: uid, cues: draft.cues);
    }
    await _recordFingerprint(uid, plan.fingerprint);
    return VideoAdmitted(
      requestedPath: item.path,
      bookUid: uid,
      kind: plan.kind,
      videoPath: storedPath,
    );
  }

  /// 一批里认出的搬家一次迁全部按路径关联的列，再把改指 / 归属错位的行归到本源；
  /// 无归属的复用行按 [VideoSourceClaim] 认领；并掉修复前建出的重复行。
  Future<void> _applyMovesAndOwnership(_AdmissionBatch s, int? sourceId) async {
    await s.settleReowns(_db);
    if (s.movedUids.isNotEmpty) {
      await _repo.applyMediaFileMoves(moved: MovedMediaFiles(s.moves));
    }
    if (sourceId != null) {
      for (final String uid in <String>{...s.movedUids, ...s.reownUids}) {
        await _repo.assignSource(uid, sourceId);
      }
      for (final String uid in s.unownedClaims) {
        await _repo.assignSourceIfNull(uid, sourceId);
      }
    }
    for (final ({VideoBookRow stale, String liveUid}) merge in s.merges) {
      await _mergeMovedDuplicate(stale: merge.stale, liveUid: merge.liveUid);
    }
  }

  /// BUG-2979：把「文件搬走后旧行没认出、又以 `X (2)` 建出的新行」归并成一行：在世的
  /// [liveUid] 留下，[stale] 上的用户状态搬过去后删掉 [stale]——观看进度按进度表自己的
  /// LWW 并过去（[VideoProgressStore.mergeFrom] / [VideoProgressStore.mergeCompleted]）、
  /// 标签与合集归属并入。学习统计按 bookUid 记账，留在旧键上不迁。
  Future<void> _mergeMovedDuplicate({
    required VideoBookRow stale,
    required String liveUid,
  }) async {
    final VideoBookRow? live = await _db.getVideoBookByBookUid(liveUid);
    if (live == null) return;
    // 断点：较新的戳胜，连同它的播放时刻；看完标记：较新的标记戳胜。
    final VideoProgressStore progress = VideoProgressStore.of(_db);
    final VideoProgress staleProgress = await progress.read(
      VideoProgressKey(stale.bookUid),
    );
    await progress.mergeFrom(VideoProgressKey(live.bookUid), staleProgress);
    if (live.completedAt == null && staleProgress.completedAt != null) {
      await progress.mergeCompleted(
        live.bookUid,
        completedAt: staleProgress.completedAt,
        stampAt: staleProgress.completedStampAt,
      );
    }
    for (final BookTagRow tag in await _db.getTagsForVideoBook(stale.bookUid)) {
      await _db.addTagToVideoBook(live.bookUid, tag.id);
    }
    final String video = MediaKind.video.dbValue;
    final List<MediaCollectionItemRow> collectionItems = await _db
        .getAllCollectionItems();
    final Set<int> liveCollections = <int>{
      for (final MediaCollectionItemRow item in collectionItems)
        if (item.mediaType == video && item.entryKey == live.bookUid)
          item.collectionId,
    };
    for (final MediaCollectionItemRow item in collectionItems) {
      if (item.mediaType != video || item.entryKey != stale.bookUid) continue;
      if (liveCollections.add(item.collectionId)) {
        await _db.addToCollection(
          item.collectionId,
          MediaKind.video,
          live.bookUid,
          userIntent: false,
        );
      }
    }
    await _repo.deleteVideoBooks(<String>[stale.bookUid]);
  }

  Future<void> _recordFingerprint(
    String bookUid,
    VideoContentFingerprint? fingerprint,
  ) async {
    if (fingerprint == null) return;
    await recordVideoContentFingerprint(_db, bookUid, fingerprint);
  }
}

/// [path] 的字节数；不是普通文件 / 读不到为 null。
Future<int?> _localFileSize(String path) async {
  try {
    final FileStat stat = await File(path).stat();
    return stat.type == FileSystemEntityType.file ? stat.size : null;
  } on FileSystemException {
    return null;
  }
}

/// 本机文件内容指纹的一次性计算缓存：搬家判据、入库记账、扫描后的补算共用。
class VideoContentProbe {
  VideoContentProbe({
    Future<VideoContentFingerprint?> Function(String path) sampledOf =
        computeVideoContentFingerprint,
    Future<VideoContentFingerprint?> Function(String path) fullOf =
        computeVideoContentFullHash,
  }) : _sampledOf = sampledOf,
       _fullOf = fullOf;

  final Future<VideoContentFingerprint?> Function(String path) _sampledOf;
  final Future<VideoContentFingerprint?> Function(String path) _fullOf;
  final Map<String, VideoContentFingerprint?> _sampled =
      <String, VideoContentFingerprint?>{};
  final Map<String, VideoContentFingerprint?> _full =
      <String, VideoContentFingerprint?>{};

  /// 采样指纹（首尾各 64 KiB）。
  Future<VideoContentFingerprint?> sampled(String path) async =>
      _sampled.containsKey(path)
      ? _sampled[path]
      : _sampled[path] = await _sampledOf(path);

  /// 整文件哈希：只有搬家候选（旧行有整文件哈希、新文件同大小）才整份读。
  Future<VideoContentFingerprint?> full(String path) async =>
      _full.containsKey(path) ? _full[path] : _full[path] = await _fullOf(path);

  /// 算过整文件哈希就用它，否则采样指纹（拍板台 hbk-audit-004-video-move-full-hash）。
  Future<VideoContentFingerprint?> bestKnown(String path) async =>
      _full[path] ?? await sampled(path);

  /// [from] 上的文件原样挪到了 [to]（选择器临时副本收进持久目录）：内容没变，算过的
  /// 指纹按新位置的修改时刻转过去，不重读。新位置字节数对不上（挪的途中出了岔子）就
  /// 不转，到时按新位置重算。
  Future<void> relocated(String from, String to) async {
    final FileStat stat;
    try {
      stat = await File(to).stat();
    } on FileSystemException {
      return;
    }
    VideoContentFingerprint? moved(VideoContentFingerprint? f) =>
        f == null || f.sizeBytes != stat.size
        ? null
        : VideoContentFingerprint(
            sizeBytes: stat.size,
            modifiedAtMs: stat.modified.millisecondsSinceEpoch,
            value: f.value,
          );
    final VideoContentFingerprint? sampledThere = moved(_sampled[from]);
    if (sampledThere != null) _sampled[to] = sampledThere;
    final VideoContentFingerprint? fullThere = moved(_full[from]);
    if (fullThere != null) _full[to] = fullThere;
  }
}

/// 一条请求的解析结果。
final class _Plan {
  /// 认回已在库的行 [bookUid]，行上存的路径是 [rowPath]（复用不改路径）。
  _Plan.reuse(
    this.item,
    this.bookUid,
    String rowPath, {
    this.discardsTransientCopy = false,
  }) : kind = VideoAdmissionKind.reused,
       storedPath = rowPath,
       draft = null,
       fingerprint = null;
  _Plan.moved(this.item, this.bookUid, this.storedPath)
    : kind = VideoAdmissionKind.moved,
      draft = null,
      fingerprint = null,
      discardsTransientCopy = false;
  _Plan.write(
    this.item,
    this.bookUid,
    this.storedPath,
    VideoRowDraft this.draft,
    this.kind,
  ) : fingerprint = null,
      discardsTransientCopy = false;
  _Plan._withFingerprint(_Plan plan, this.fingerprint)
    : item = plan.item,
      bookUid = plan.bookUid,
      kind = plan.kind,
      storedPath = plan.storedPath,
      draft = plan.draft,
      discardsTransientCopy = plan.discardsTransientCopy;

  final VideoAdmission item;
  final String bookUid;
  final VideoAdmissionKind kind;

  /// 行上存的路径：新建 / 改指时一般就是请求路径，临时副本（[TransientVideoCopy]）是收进
  /// 持久目录后的路径；复用时是被复用那一行原有的路径。
  final String storedPath;

  /// 落库后要删掉这次交来的临时副本：只在按内容认回**别处**还在的行时为 true（副本不是
  /// 行的文件）。按路径认回的行存的可能就是这个副本，删了行就打不开。
  final bool discardsTransientCopy;
  final VideoRowDraft? draft;

  /// 本机文件落库时要记的内容指纹（事务外算好，见 [VideoLibraryIntake._resolve]）。
  final VideoContentFingerprint? fingerprint;

  _Plan withFingerprint(VideoContentFingerprint? fingerprint) =>
      _Plan._withFingerprint(this, fingerprint);
}

/// [_AdmissionBatch.prefetchBlockAt] 取齐的库事实；键在表里 = 查过（值空 = 库里没有）。
typedef _PrefetchedLookups = ({
  Map<String, VideoBookRow?> rows,
  Map<String, String?> memberUidByRel,
  Map<String, List<VideoBookRow>> rowsAtStored,
  Set<String> archived,
});

/// 一批请求共用的判定状态：库里已有的行**按需查**（BUG-5785，拍板台
/// `design-b3-e3-video-listall` 方案 a），本批自己做下的决定记在这里、跨条可见（同一批里
/// 同一路径第二次出现复用第一次）。
///
/// 不整表读 `video_books`：按 uid 是主键查，防撞名是同名族的主键范围查
/// （[FushiDatabase.videoBookUidsInFamily]）。按路径先查本来源的成员表
/// （`source_entries` 主键 `(source_id, rel)` → `media_uid` = `book_uid`，再按 uid 主键取行
/// 核对路径）——重扫时本来源已入库的文件都在这一步命中；成员表没命中的（新文件、跨来源 /
/// 无来源的旧行、合集里的一集）走库内形态等值查（[FushiDatabase.videoBooksAtStoredPaths]，
/// `video_books(video_path)` 索引）。库内形态只有一种写法：来源根 / 受管根下的路径是规范的
/// `fushi-src://` / `fushi-root://`，根外路径是规范形的 `fushi-ext:`（v187，BUG-5878），所以
/// 请求路径经 `rootRegistry.toStored` 换算一次就是要查的那个值，首次扫描大来源也不扫表。
///
/// 按 [prefetchSize] 一块先把这些查询合成几条 `IN`（[prefetchBlockAt]），重扫一个没变
/// 过的来源不再逐文件往返。预取的是同一份库事实的快照，不改判定：`video_books` /
/// `source_entries` 一有写入（[watchWrites]，含别的写手）就整份作废，本批剩下的回到逐条
/// 现查。
final class _AdmissionBatch {
  _AdmissionBatch(
    this._db, {
    required int? sourceId,
    this.playlistMoveCandidates,
  }) : _sourceId = sourceId;

  /// 清单对账时只尝试未匹配且一一对应的旧成员。其它准入使用默认的基身份。
  final Map<String, String>? playlistMoveCandidates;

  final FushiDatabase _db;

  /// 本批入库所属的来源；null（手动导入等）时没有成员表可查。
  final int? _sourceId;

  /// 本批新建占用的 uid。判「库里已有的行」时不算它们（它们是这一批的决定，与按批开始时
  /// 的库认身份同一口径），防撞名时算。
  final Set<String> _createdUids = <String>{};

  /// 本批认领的归一路径 → uid（新建 / 改指 / 显式身份写入），先于库里的行。
  final Map<String, String> _claimedPaths = <String, String>{};

  /// 本批已认领过的搬家候选（一行只搬一次）。
  final Set<String> _spentMoveCandidates = <String>{};

  /// 一次预取的请求数。
  static const int prefetchSize = 200;

  _PrefetchedLookups? _prefetched;
  int _writes = 0;

  /// 订阅会改变判定的两张表；写入一到就丢掉预取的快照（原始表级信号，不等书库读缓存重读，
  /// 见 [VideoLibraryProjection.rowsTouched]）。调用方负责取消。
  StreamSubscription<Set<TableUpdate>> watchWrites() =>
      VideoLibraryProjection.rowsTouched(
        _db,
        alsoTables: <ResultSetImplementation<dynamic, dynamic>>[
          _db.sourceEntries,
        ],
      ).listen((Set<TableUpdate> _) => dropPrefetched());

  void dropPrefetched() {
    _writes++;
    _prefetched = null;
  }

  /// 解析 [items] 的第 [index] 条之前调用：到了一块的开头就预取这一块。
  Future<void> prefetchBlockAt(List<VideoAdmission> items, int index) async {
    if (index % prefetchSize != 0) return;
    await _prefetch(
      items.sublist(index, min(index + prefetchSize, items.length)),
    );
  }

  /// 把 [items] 逐条解析要问库的几件事一次取齐。
  Future<void> _prefetch(List<VideoAdmission> items) async {
    _prefetched = null;
    final int writes = _writes;
    final Map<String, StoredPath> storedByPath = <String, StoredPath>{};
    final Set<String> uids = <String>{};
    for (final VideoAdmission item in items) {
      switch (item.identity) {
        case VideoUidIdentity(:final String uid):
          uids.add(uid);
          continue;
        case FreshVideoIdentity():
          continue;
        case VideoPathIdentity() || VideoContentIdentity():
          break;
      }
      final StoredPath stored;
      try {
        stored = rootRegistry.toStored(item.path);
      } catch (_) {
        // 换算不了的路径只作废它自己那一条：留给逐条解析时原样抛出、记成失败。
        continue;
      }
      storedByPath[item.path] = stored;
      if (item is LocalVideoFileAdmission) {
        final String family = singleVideoBookUid(item.path);
        final String? candidate = playlistMoveCandidates == null
            ? family
            : playlistMoveCandidates![family];
        if (candidate != null) uids.add(candidate);
      }
    }
    final Map<String, String?> memberUidByRel = <String, String?>{};
    if (_sourceId case final int sourceId) {
      for (final StoredPath stored in storedByPath.values) {
        final String? rel = sourceEntryRelOfSourceUri(
          stored.encode(),
          sourceId,
        );
        if (rel != null) memberUidByRel[rel] = null;
      }
      if (memberUidByRel.isNotEmpty) {
        for (final SourceEntryRow entry in await SourceEntryStore(
          _db,
        ).entriesAt(sourceId, memberUidByRel.keys)) {
          memberUidByRel[entry.relPath] = entry.mediaUid;
        }
        uids.addAll(memberUidByRel.values.nonNulls);
      }
    }
    final Map<String, VideoBookRow> rows = await _db.videoBooksByUids(uids);
    // 成员表没给出这个路径的行才按路径查（新文件、跨来源 / 无来源的旧行）。
    final Set<String> known = <String>{
      for (final String uid in memberUidByRel.values.nonNulls)
        if (rows[uid] case final VideoBookRow row)
          normalizeVideoPath(rootRegistry.localPathOrEmpty(row.videoPath)),
    };
    final Map<String, List<VideoBookRow>> rowsAtStored =
        <String, List<VideoBookRow>>{};
    final Set<StoredPath> unknown = <StoredPath>{
      for (final MapEntry<String, StoredPath> e in storedByPath.entries)
        if (!known.contains(normalizeVideoPath(e.key))) e.value,
    };
    for (final StoredPath stored in unknown) {
      rowsAtStored[stored.encode()] = <VideoBookRow>[];
    }
    for (final VideoBookRow row in await _db.videoBooksAtStoredPaths(unknown)) {
      if (row.videoPath case final StoredPath stored) {
        rowsAtStored[stored.encode()]?.add(row);
      }
    }
    final Set<String> archived = (await _db.videoBooksArchivedAt(<String>{
      ...rows.keys,
      for (final List<VideoBookRow> at in rowsAtStored.values)
        for (final VideoBookRow row in at) row.bookUid,
    })).keys.toSet();
    // 取的途中有写入：各条查询可能看的不是同一刻，不用。
    if (writes != _writes) return;
    _prefetched = (
      rows: <String, VideoBookRow?>{
        for (final String uid in uids) uid: null,
        ...rows,
        for (final List<VideoBookRow> at in rowsAtStored.values)
          for (final VideoBookRow row in at) row.bookUid: row,
      },
      memberUidByRel: memberUidByRel,
      rowsAtStored: rowsAtStored,
      archived: archived,
    );
  }

  /// 库里的行 [uid] 确知没归档（预取过、且之后没有写入）；不知道时 false。
  bool knownUnarchived(String uid) {
    final _PrefetchedLookups? p = _prefetched;
    return p != null && p.rows[uid] != null && !p.archived.contains(uid);
  }

  /// 库里已有的行 [uid]（本批新建的不算）；没有时 null。
  Future<VideoBookRow?> existingRow(String uid) async {
    if (_createdUids.contains(uid)) return null;
    final _PrefetchedLookups? p = _prefetched;
    if (p != null && p.rows.containsKey(uid)) return p.rows[uid];
    return _db.getVideoBookByBookUid(uid);
  }

  Future<List<VideoBookRow>> _rowsAtStoredPath(StoredPath stored) async =>
      _prefetched?.rowsAtStored[stored.encode()] ??
      await _db.videoBooksAtStoredPaths(<StoredPath>{stored});

  Future<String?> _memberUidOf(int sourceId, String rel) async {
    final _PrefetchedLookups? p = _prefetched;
    if (p != null && p.memberUidByRel.containsKey(rel)) {
      return p.memberUidByRel[rel];
    }
    return (await SourceEntryStore(_db).entryAt(sourceId, rel))?.mediaUid;
  }

  /// 归一路径与 [path] 相同的行的 uid：本批认领的优先，其次本来源成员表登记的行，再次库里
  /// 按路径等值查到的行（同一路径多行时取表序第一条）；都没有时 null。
  Future<String?> uidAtPath(String path) async {
    final String key = normalizeVideoPath(path);
    final String? claimed = _claimedPaths[key];
    if (claimed != null) return claimed;
    final String? member = await _memberUidAtPath(path, key);
    if (member != null) return member;
    for (final VideoBookRow row in await _rowsAtStoredPath(
      rootRegistry.toStored(path),
    )) {
      if (_matches(row, key)) return row.bookUid;
    }
    return null;
  }

  /// 本来源成员表里 [path] 那一行认领的条目，且该条目的主文件归一后就是 [key]；否则 null。
  ///
  /// 成员 rel 与扫描收尾写成员表（`videoSourceMembers`）同一口径：路径规范成本来源的
  /// `fushi-src://<id>/<rel>` 后取 rel（嵌套的内层来源 / 根外路径不归本来源，直接不查）。
  /// 合集的一集也登记成员（`media_uid` 是合集行），主文件对不上就交给等值查。
  Future<String?> _memberUidAtPath(String path, String key) async {
    final int? sourceId = _sourceId;
    if (sourceId == null) return null;
    final String? rel = sourceEntryRelOfSourceUri(
      rootRegistry.toStored(path).encode(),
      sourceId,
    );
    if (rel == null) return null;
    final String? uid = await _memberUidOf(sourceId, rel);
    if (uid == null) return null;
    final VideoBookRow? row = await existingRow(uid);
    return row != null && _matches(row, key) ? uid : null;
  }

  bool _matches(VideoBookRow row, String key) =>
      !_createdUids.contains(row.bookUid) &&
      normalizeVideoPath(rootRegistry.localPathOrEmpty(row.videoPath)) == key;

  /// [base] 族里本批与库里都没占用的 uid，并记为本批占用。
  Future<String> takeUid(String base) async {
    final String uid = coreUniqueVideoBookUid(base, <String>{
      ...await _db.videoBookUidsInFamily(base),
      ..._createdUids,
    });
    _createdUids.add(uid);
    return uid;
  }

  /// 文件名族 uid [uid] 的搬家候选（库里已有、本批还没认领过）。
  Future<VideoBookRow?> moveCandidate(String uid) async {
    if (_spentMoveCandidates.contains(uid)) return null;
    final String? candidate = playlistMoveCandidates == null
        ? uid
        : playlistMoveCandidates![uid];
    return candidate == null ? null : await existingRow(candidate);
  }

  /// [uid] 已被认领为搬家的旧行，本批不再当候选。
  void spendMoveCandidate(String uid) => _spentMoveCandidates.add(uid);

  final Map<String, String> moves = <String, String>{};
  final List<String> movedUids = <String>[];
  final Set<String> reownUids = <String>{};
  final Set<String> unownedClaims = <String>{};
  final List<({VideoBookRow stale, String liveUid})> merges =
      <({VideoBookRow stale, String liveUid})>[];

  Map<String, VideoContentFingerprintRow>? _fingerprints;
  List<String>? _sidecarArtifacts;
  Map<int, String>? _sourceRoots;
  final List<({String uid, String path, int sourceId})> _reownChecks =
      <({String uid, String path, int sourceId})>[];

  void claimPath(String key, String uid) => _claimedPaths[key] = uid;

  Future<void> claimIfUnowned(String uid) async {
    final VideoBookRow? row = await existingRow(uid);
    if (row != null && row.sourceId == null) unownedClaims.add(uid);
  }

  /// BUG-5530：路径已在本源根下、归属源的根却不含它的行，归属改到本源；重叠来源（归属
  /// 源的根也含这个路径）不动。
  Future<void> considerReown(String uid, String path, int? sourceId) async {
    final int? owner = (await existingRow(uid))?.sourceId;
    if (sourceId == null || owner == null || owner == sourceId) return;
    _reownChecks.add((uid: uid, path: path, sourceId: owner));
  }

  Future<Map<String, VideoContentFingerprintRow>> fingerprints(
    FushiDatabase db,
  ) async => _fingerprints ??= await db.allVideoContentFingerprints();

  Future<List<String>> sidecarArtifactPaths(FushiDatabase db) async =>
      _sidecarArtifacts ??= <String>[
        for (final VideoSidecarArtifactRow a
            in await db.select(db.videoSidecarArtifacts).get())
          rootRegistry.localPathOrEmpty(a.path),
      ];

  /// 把 [considerReown] 记下的候选按来源根判定成 [reownUids]。
  Future<void> settleReowns(FushiDatabase db) async {
    if (_reownChecks.isEmpty) return;
    _sourceRoots ??= <int, String>{
      for (final MediaSourceRow src in await db.getAllMediaSources())
        src.id: src.rootPath,
    };
    for (final ({String uid, String path, int sourceId}) c in _reownChecks) {
      final String? ownerRoot = _sourceRoots![c.sourceId];
      if (ownerRoot != null && !videoPathWithinRoot(c.path, ownerRoot)) {
        reownUids.add(c.uid);
      }
    }
    _reownChecks.clear();
  }
}
