import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi/src/anki/pending_mining/pending_mining_anki_repository.dart'
    show isUndeliveredMineFailure;
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart'
    show mineOutcomeNoticeText;

/// 「看完再制卡」的暂存队列（在线视频，见 `VideoOnlineMiningMode.deferred`）。
///
/// 点制卡时引擎照常把封面与句子音频抽好（在线视频走播放器缓冲副本，本地秒出），但
/// **不写 Anki**：媒体拷进每条一个的暂存目录，行落进 `web_mine_queue`——与网页播放器
/// 的自动制卡队列同一张表、同一套 pending / done / failed 语义（每行冻结点击那一刻的
/// Anki 字段；那边是之后重放补媒体，这边媒体已经备好，之后只差写入）。两边按 `bookUid`
/// 分开（网页流媒体书是 `video/stream/…`），互不相见。
///
/// 表里没有的东西（卡面文本、标签、媒体文件名、统计与制卡历史的归属）放在暂存目录的
/// `meta.json`：它们只跟这一份媒体一起活，媒体没了行也就没法写入了，放一起反而一致。
class VideoMineQueue {
  VideoMineQueue({required this.db, required this.root});

  final FushiDatabase db;

  /// 暂存根目录（`<support>/video_mine_queue`），每行一个 `<id>/` 子目录。
  final Directory root;

  static final String dirName = AppStorageArea.videoMineQueue.relativePath;
  static const String _metaFile = 'meta.json';

  WebMineQueueStore get _store => WebMineQueueStore(db);

  Directory bundleDir(int id) => Directory(p.join(root.path, '$id'));

  /// 把引擎备好的一张卡暂存起来（`ImmersionMiningRequest.stageNote` 里调用）。
  ///
  /// **必须在返回前拷走** [context] 里的媒体：引擎把每张卡的媒体抽在它私有的临时目录里，
  /// 本方法一返回那个目录就整个删掉（video-30）。
  /// 返回新行 id。
  Future<int> stage({
    required String bookUid,
    required String videoKey,
    required Map<String, String> fields,
    required AnkiMiningContext context,
    required VideoMineStagedMeta meta,
  }) async {
    final int id = await _store.enqueue(
      bookUid: bookUid,
      videoKey: videoKey,
      href: '',
      cueStartMs: context.clipStartMs ?? 0,
      cueEndMs: context.clipEndMs ?? 0,
      sentence: context.sentence,
      cueSentence: context.cueSentence,
      // 主 / 副字幕原文进队列行的 v187 列（与网页档入队同一处落点），不再放 meta.json。
      subtitleTracks: context.subtitleTracks,
      speechSubtitle: context.speechSubtitle,
      fields: fields,
    );
    try {
      final Directory dir = bundleDir(id);
      await dir.create(recursive: true);
      final String? cover = await _copyInto(dir, context.coverPath, 'cover');
      // 音画同步片段把同一个文件既当画面又当句子音频（引擎里 `audioPath = coverPath`）。
      // 那就只拷一份，两个名字指向它：写入时 context 的两条路径仍然相同，与即时制卡
      // 交给仓库的形状一致，也不必把几 MB 的片段在盘上放两遍。
      final String? audio =
          cover != null &&
              _samePath(context.coverPath, context.sentenceAudioPath)
          ? cover
          : await _copyInto(dir, context.sentenceAudioPath, 'audio');
      final VideoMineStagedMeta stored = meta.copyWith(
        coverFile: cover,
        audioFile: audio,
        synchronizedVideo: context.synchronizedVideo,
        subtitleTimings: context.subtitleTimings,
      );
      await File(
        p.join(dir.path, _metaFile),
      ).writeAsString(jsonEncode(stored.toJson()));
    } catch (_) {
      // 媒体没落稳就不留一个写不出去的半截行。
      await discard(id);
      rethrow;
    }
    return id;
  }

  /// 某本书（视频）还没写入的暂存卡，按点击顺序。
  Future<List<WebMineQueueRow>> pending(String bookUid) =>
      _store.pending(bookUid);

  /// 还留在列表里的张数（待写入 + 写入失败），角标用。只数不读行。
  Future<int> openCount(String bookUid) => _store.openCount(bookUid);

  /// 写入失败的暂存卡（Anki 没开 / 重复 等），供列表展示与重试。
  Future<List<WebMineQueueRow>> failed(String bookUid) =>
      _store.failed(bookUid);

  /// 单行重试：失败行排回待写入（列表里那一行的「重试」）。见 [WebMineQueueStore.requeueRow]。
  Future<bool> retry(int id) => _store.requeueRow(id);

  /// 删掉一张暂存卡（行 + 媒体）。
  Future<void> discard(int id) async {
    await _store.remove(id);
    await _deleteBundle(id);
  }

  /// 删一张已出表的卡的暂存媒体。删行先落盘：断电后行退回来而媒体没了，已写入的卡会变回
  /// 「暂存媒体丢了」的失败行，还没写入的就再也写不出去。落不了盘 / 删不掉只留孤儿目录。
  Future<void> _deleteBundle(int id) async {
    final Directory dir = bundleDir(id);
    try {
      if (!dir.existsSync()) return;
      await db.flushCommitsToDisk();
      await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// 把 [bookUid] 下的暂存卡写进 Anki，按点击顺序串行。
  ///
  /// 失败分两类：
  /// - **没送到**（后端不可达：Anki 没开、已配对设备都连不上…，判据
  ///   [isUndeliveredMineFailure]）：行仍是待办，只记下原因，**这一轮就此停下**（后面
  ///   每张都会一样连不上，逐张再试只是白等）。下次写入——包括离开播放页时的自动
  ///   写入——照常再试，重发不会造出重复卡；
  /// - **其余**（重复卡、字段映射错、暂存媒体没了、超时这类可能已经建了卡的）：标
  ///   failed 留在列表里，原因写进行里。
  ///
  /// [retryFailed] 决定 failed 行要不要重新排进这一批，**由入口说了算**：
  /// - 用户在待制卡列表里点「全部写入」（或经 `video mine-send`）= 明说要重试，传 `true`；
  /// - 离开播放页时的自动写入传 `false`：failed 行重试只会每次退出都再报一次同样的
  ///   失败（BUG-4813），它们等用户看到原因后自己重试或丢弃。没送到的行本来就是
  ///   待办，不受这个参数影响。
  ///
  /// 每张：用暂存的媒体组 context → [BaseAnkiRepository.mineEntry] → 成功记统计与制卡
  /// 历史、删行与暂存。暂存媒体丢了的行标 failed——没有媒体就不建空壳卡（与引擎
  /// 「无音频中止」同一纪律）。
  ///
  /// 同一 [bookUid] 的写入在进程内**串行**：列表弹窗的「全部写入」与退出页面时的
  /// 后台写入可能同时触发，两边若各自读到同一批 pending 行，就会把同一张卡写两遍，
  /// 或者后跑的一边把先跑那边已成功的行又标成 failed（重复）。第二个调用排在第一个
  /// 之后，等它写完再读 pending 行——那时已写完的行不在 pending 里了。锁是静态的：
  /// 调用方每次都新建 [VideoMineQueue]，锁必须跨实例。
  Future<VideoMineCommitSummary> commitAll({
    required String bookUid,
    required BaseAnkiRepository repo,
    required bool retryFailed,
    void Function(int done, int total)? onProgress,
    DateTime Function() now = DateTime.now,
  }) async {
    final Future<void>? previous = _commitChains[bookUid];
    final Completer<void> done = Completer<void>();
    _commitChains[bookUid] = done.future;
    try {
      if (previous != null) await previous;
      return await _commitAllLocked(
        bookUid: bookUid,
        repo: repo,
        retryFailed: retryFailed,
        onProgress: onProgress,
        now: now,
      );
    } finally {
      done.complete();
      if (identical(_commitChains[bookUid], done.future)) {
        _commitChains.remove(bookUid);
      }
    }
  }

  /// 按 bookUid 串起来的 [commitAll] 链尾（完成 = 该作品当前没有写入在跑）。只会
  /// 正常完成，不带错误：链上某次写入抛错不能把后面排队的写入一起拖垮。
  static final Map<String, Future<void>> _commitChains =
      <String, Future<void>>{};

  Future<VideoMineCommitSummary> _commitAllLocked({
    required String bookUid,
    required BaseAnkiRepository repo,
    required bool retryFailed,
    void Function(int done, int total)? onProgress,
    required DateTime Function() now,
  }) async {
    if (retryFailed) await _store.requeueFailed(bookUid);
    final List<WebMineQueueRow> rows = await _store.pending(bookUid);
    int succeeded = 0;
    int undelivered = 0;
    String? undeliveredError;
    final List<String> failures = <String>[];
    String? notice;
    for (int i = 0; i < rows.length; i++) {
      final WebMineQueueRow row = rows[i];
      final _CommitResult result = await _commitOne(row, repo: repo, now: now);
      switch (result) {
        case _Landed(notice: final String? rowNotice):
          succeeded++;
          notice ??= rowNotice;
        case _Failed(:final String reason):
          failures.add(reason);
        case _Undelivered(:final String reason):
          // 后端不可达：这张和后面的都还是待办，这一轮停下。
          undelivered = rows.length - i;
          undeliveredError = reason;
          onProgress?.call(rows.length, rows.length);
      }
      if (result is _Undelivered) break;
      onProgress?.call(i + 1, rows.length);
    }
    return VideoMineCommitSummary(
      succeeded: succeeded,
      failed: failures.length,
      undelivered: undelivered,
      firstError: failures.isEmpty ? undeliveredError : failures.first,
      notice: notice,
    );
  }

  /// 写入一行（见 [_CommitResult]）：落地 / 失败（行已标 failed）/ 没送到（行仍是
  /// 待办，原因已记下）。落地带回 [mineOutcomeNoticeText]（如「保存到」被主机退回默认）。
  Future<_CommitResult> _commitOne(
    WebMineQueueRow row, {
    required BaseAnkiRepository repo,
    required DateTime Function() now,
  }) async {
    final Directory dir = bundleDir(row.id);
    final VideoMineStagedMeta? meta = await _readMeta(dir);
    if (meta == null) {
      const String reason = 'staged media missing';
      await _store.markFailed(row.id, reason);
      return const _Failed(reason);
    }
    final String? coverPath = meta.coverFile == null
        ? null
        : p.join(dir.path, meta.coverFile);
    final String? audioPath = meta.audioFile == null
        ? null
        : p.join(dir.path, meta.audioFile);
    final AnkiMiningContext context = AnkiMiningContext(
      sentence: row.sentence,
      cueSentence: row.cueSentence,
      subtitleTracks: row.subtitleTracks,
      speechSubtitle: row.speechSubtitle,
      documentTitle: meta.documentTitle,
      coverPath: coverPath,
      sentenceAudioPath: audioPath,
      synchronizedVideo: meta.synchronizedVideo,
      source: AnkiMiningSource.video,
      bookTitleTag: meta.bookTitleTag,
      collectionTag: meta.collectionTag,
      seriesTitle: meta.seriesTitle,
      clipStartMs: row.cueStartMs,
      clipEndMs: row.cueEndMs,
      subtitleTimings: meta.subtitleTimings,
    );
    final Map<String, String> fields = decodeWebMineFields(row.fieldsJson);
    final MineOutcome outcome;
    try {
      // 复习的后台制卡只排在内存里：等它写完再决定删不删这一行暂存（[MineOutcome.settled]）。
      outcome = await (await repo.mineEntry(
        rawPayloadJson: jsonEncode(fields),
        context: context,
      )).settled();
    } catch (e) {
      final String reason = '$e';
      await _store.markFailed(row.id, reason);
      return _Failed(reason);
    }
    // queued（等到底仍是它）：卡已冻结进持久的待发制卡队列（媒体已拷走），交接完成——与成功同样记账、
    // 出本暂存队列；当失败留着会让「重试」把同一张卡再入队一次。
    if (outcome.result != MineResult.success &&
        outcome.result != MineResult.queued) {
      final String reason = outcome.result == MineResult.duplicate
          ? WebMineQueueStore.duplicateError
          : (outcome.errorDetail ?? outcome.result.name);
      if (isUndeliveredMineFailure(outcome)) {
        await _store.markUndelivered(row.id, reason);
        return _Undelivered(reason);
      }
      await _store.markFailed(row.id, reason);
      return _Failed(reason);
    }
    await _recordLanded(meta, fields, row.sentence, outcome.note, now());
    // 写完即出表（行与暂存媒体一起）：完成行没有读取方，见 [WebMineQueueStore.markDone]。
    await _store.markDone(row.id);
    await _deleteBundle(row.id);
    return _Landed(mineOutcomeNoticeText(outcome));
  }

  /// 与视频页即时制卡成功时同两笔账：制卡统计（按书）+ 制卡历史（可回跳）。
  Future<void> _recordLanded(
    VideoMineStagedMeta meta,
    Map<String, String> fields,
    String sentence,
    AnkiNoteHandle? note,
    DateTime at,
  ) async {
    await recordVideoMineStat(
      db,
      bookKey: meta.statBookKey,
      title: meta.statTitle ?? '',
      at: at,
    );
    if (!meta.recordHistory) return;
    await recordVideoMinedSentence(
      db,
      dateKey: meta.historyDateKey,
      expression: fields['expression'] ?? '',
      reading: fields['reading'] ?? '',
      glossary: fields['glossary'] ?? '',
      sentence: sentence,
      documentTitle: meta.historyDocumentTitle,
      bookKey: meta.historyBookKey,
      sectionIndex: meta.historySectionIndex,
      positionMs: meta.historyCueStartMs,
      durationMs: meta.historyCueLengthMs,
      note: note,
    );
  }

  Future<VideoMineStagedMeta?> _readMeta(Directory dir) async {
    final File file = File(p.join(dir.path, _metaFile));
    try {
      if (!file.existsSync()) return null;
      final Object? raw = jsonDecode(await file.readAsString());
      if (raw is! Map<String, Object?>) return null;
      final VideoMineStagedMeta meta = VideoMineStagedMeta.fromJson(raw);
      for (final String? name in <String?>[meta.coverFile, meta.audioFile]) {
        if (name != null && !File(p.join(dir.path, name)).existsSync()) {
          return null;
        }
      }
      return meta;
    } catch (_) {
      return null;
    }
  }

  static bool _samePath(String? a, String? b) =>
      a != null && b != null && p.equals(a, b);

  static Future<String?> _copyInto(
    Directory dir,
    String? source,
    String stem,
  ) async {
    if (source == null) return null;
    final File file = File(source);
    if (!file.existsSync()) return null;
    final String ext = p.extension(source);
    final String name = '$stem$ext';
    // 源是制卡的临时文件，随后会被清掉；队列要跨重启留到交付。
    await copyFileToDisk(file, p.join(dir.path, name));
    return name;
  }
}

/// 视频制卡落进 Anki 之后的统计记账（按来源 + 按书），即时制卡与暂存队列写入共用。
///
/// 只吃 [FushiDatabase]，不经 `ref` / `context`：在线视频的卡可能在播放页销毁之后才在
/// 后台落地。best-effort——卡已经进了 Anki，记账失败不能反过来把制卡报成失败，只留日志。
Future<void> recordVideoMineStat(
  FushiDatabase db, {
  required String? bookKey,
  required String title,
  required DateTime at,
}) async {
  try {
    await db.recordMiningEvent(
      bookKey: bookKey,
      title: title,
      sourceType: kStatSourceVideo,
      at: at,
    );
  } catch (e, st) {
    debugPrint('[fushi-stats] video recordMiningEvent failed: $e\n$st');
  }
}

/// 视频制卡的制卡历史行（收藏页据此回跳到那一句），与 [recordVideoMineStat] 同一纪律：
/// 只吃 [FushiDatabase]、best-effort、失败留日志。
Future<void> recordVideoMinedSentence(
  FushiDatabase db, {
  required String dateKey,
  required String expression,
  required String reading,
  required String glossary,
  required String sentence,
  required String? documentTitle,
  required String? bookKey,
  required int? sectionIndex,
  required int? positionMs,
  required int? durationMs,
  required AnkiNoteHandle? note,
}) async {
  try {
    await db.addMinedSentence(
      source: kStatSourceVideo,
      dateKey: dateKey,
      expression: expression,
      reading: reading,
      glossary: glossary,
      sentence: sentence,
      documentTitle: documentTitle,
      bookKey: bookKey,
      sectionIndex: sectionIndex,
      positionMs: positionMs,
      durationMs: durationMs,
      note: note?.stored,
    );
  } catch (e, st) {
    debugPrint('[fushi-stats] video addMinedSentence failed: $e\n$st');
  }
}

/// 一行暂存卡写入的结局。
sealed class _CommitResult {
  const _CommitResult();
}

/// 进了 Anki（或交给了待发制卡队列）。
final class _Landed extends _CommitResult {
  const _Landed(this.notice);
  final String? notice;
}

/// 写入失败、行已标 failed。
final class _Failed extends _CommitResult {
  const _Failed(this.reason);
  final String reason;
}

/// 确定没送到（后端不可达）、行仍是待办。
final class _Undelivered extends _CommitResult {
  const _Undelivered(this.reason);
  final String reason;
}

/// 一批写入的结局（OSD 用）。
class VideoMineCommitSummary {
  const VideoMineCommitSummary({
    required this.succeeded,
    required this.failed,
    this.undelivered = 0,
    this.firstError,
    this.notice,
  });

  final int succeeded;
  final int failed;

  /// 后端不可达、这一轮没送到而仍留作待办的张数（含因此没轮到的）；下次写入自动再试。
  final int undelivered;

  /// 第一条失败原因；没有失败时是没送到的原因。
  final String? firstError;

  /// 这一轮实际碰过的行数（成功 + 失败 + 没送到）。
  int get attempted => succeeded + failed + undelivered;

  /// 写入的卡随结果带回的第一条提示（[mineOutcomeNoticeText]，如「保存到」被主机退回默认）。
  /// 批量写入没有逐张的结果提示，汇总提示必须带上它（BUG-4287）。
  final String? notice;
}

/// 暂存卡的附带信息（`meta.json`）。
class VideoMineStagedMeta {
  const VideoMineStagedMeta({
    this.documentTitle,
    this.bookTitleTag,
    this.collectionTag,
    this.seriesTitle,
    this.coverFile,
    this.audioFile,
    this.synchronizedVideo = false,
    this.subtitleTimings = '',
    this.statBookKey,
    this.statTitle,
    this.recordHistory = true,
    this.historyDateKey = '',
    this.historyDocumentTitle,
    this.historyBookKey,
    this.historySectionIndex,
    this.historyCueStartMs,
    this.historyCueLengthMs,
  });

  factory VideoMineStagedMeta.fromJson(Map<String, Object?> json) {
    String? str(String key) {
      final Object? v = json[key];
      return v is String ? v : null;
    }

    int? integer(String key) {
      final Object? v = json[key];
      return v is int ? v : null;
    }

    return VideoMineStagedMeta(
      documentTitle: str('documentTitle'),
      bookTitleTag: str('bookTitleTag'),
      collectionTag: str('collectionTag'),
      seriesTitle: str('seriesTitle'),
      coverFile: str('coverFile'),
      audioFile: str('audioFile'),
      synchronizedVideo: json['synchronizedVideo'] == true,
      subtitleTimings: str('subtitleTimings') ?? '',
      statBookKey: str('statBookKey'),
      statTitle: str('statTitle'),
      recordHistory: json['recordHistory'] != false,
      historyDateKey: str('historyDateKey') ?? '',
      historyDocumentTitle: str('historyDocumentTitle'),
      historyBookKey: str('historyBookKey'),
      historySectionIndex: integer('historySectionIndex'),
      historyCueStartMs: integer('historyCueStartMs'),
      historyCueLengthMs: integer('historyCueLengthMs'),
    );
  }

  /// 卡面 `{document-title}`。
  final String? documentTitle;

  /// 「自动添加书名到标签」开时的番名 / 系列名标签（点击时已清洗）。
  final String? bookTitleTag;
  final String? collectionTag;

  /// 出处的上一级（系列原名，[AnkiMiningContext.seriesTitle]）；旧暂存卡没有这个键 = null。
  final String? seriesTitle;

  /// 暂存目录里的媒体文件名（null = 这张卡本来就没有这项媒体）。
  final String? coverFile;
  final String? audioFile;
  final bool synchronizedVideo;

  /// 片段内逐句字幕时间（[AnkiMiningContext.subtitleTimings]）；旧暂存卡没有这个键 = 空串。
  final String subtitleTimings;

  /// 制卡统计的归属（视频页 `lookupBookIdentity`）。
  final String? statBookKey;
  final String? statTitle;

  /// 制卡历史行（收藏页可回跳）。回看已制卡片的会话不写历史，与即时路径一致。
  final bool recordHistory;
  final String historyDateKey;
  final String? historyDocumentTitle;
  final String? historyBookKey;
  final int? historySectionIndex;
  final int? historyCueStartMs;
  final int? historyCueLengthMs;

  VideoMineStagedMeta copyWith({
    String? coverFile,
    String? audioFile,
    bool? synchronizedVideo,
    String? subtitleTimings,
  }) => VideoMineStagedMeta(
    documentTitle: documentTitle,
    bookTitleTag: bookTitleTag,
    collectionTag: collectionTag,
    seriesTitle: seriesTitle,
    coverFile: coverFile ?? this.coverFile,
    audioFile: audioFile ?? this.audioFile,
    synchronizedVideo: synchronizedVideo ?? this.synchronizedVideo,
    subtitleTimings: subtitleTimings ?? this.subtitleTimings,
    statBookKey: statBookKey,
    statTitle: statTitle,
    recordHistory: recordHistory,
    historyDateKey: historyDateKey,
    historyDocumentTitle: historyDocumentTitle,
    historyBookKey: historyBookKey,
    historySectionIndex: historySectionIndex,
    historyCueStartMs: historyCueStartMs,
    historyCueLengthMs: historyCueLengthMs,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'documentTitle': documentTitle,
    'bookTitleTag': bookTitleTag,
    'collectionTag': collectionTag,
    'seriesTitle': seriesTitle,
    'coverFile': coverFile,
    'audioFile': audioFile,
    'synchronizedVideo': synchronizedVideo,
    if (subtitleTimings.isNotEmpty) 'subtitleTimings': subtitleTimings,
    'statBookKey': statBookKey,
    'statTitle': statTitle,
    'recordHistory': recordHistory,
    'historyDateKey': historyDateKey,
    'historyDocumentTitle': historyDocumentTitle,
    'historyBookKey': historyBookKey,
    'historySectionIndex': historySectionIndex,
    'historyCueStartMs': historyCueStartMs,
    'historyCueLengthMs': historyCueLengthMs,
  };
}
