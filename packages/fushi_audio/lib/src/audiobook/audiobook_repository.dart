import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'audiobook_health.dart';
import 'audiobook_identity.dart';
import 'audiobook_model.dart';
import 'audiobook_local_files.dart';
import 'audiobook_playback_files.dart';
import 'audiobook_position_rebase.dart';
import 'audiobook_storage.dart';
import 'srt_book_repository.dart';

class AudiobookRepository {
  const AudiobookRepository(this._db);

  final FushiDatabase _db;

  /// 暴露底层数据库，供同库其它仓库（如 [SrtBookRepository]）在同一 app 流程内
  /// 复用同一连接（TODO-1288：EPUB-backed 有声书导入后补写配对 srt_books 行）。
  FushiDatabase get database => _db;

  // ── audiobook CRUD ──────────────────────────────────────────────

  /// 有声书的唯一读口（v183 I1，设计 §3.7）：按单一身份取正文绑定与它名下的
  /// `audiobooks` / `srt_books` 行。会话来源怎么选、cue 与进度挂在哪个命名空间，一律由
  /// [AudiobookSessionRecord.identity] 的绑定决定，不再按「先查哪张表、查不到再退另一张」
  /// 现场推断。
  Future<AudiobookSessionRecord?> resolveSession(String audiobookId) =>
      resolveAudiobookSession(
        _db,
        audiobookId,
        audiobookFromRow: _rowToAudiobook,
        srtBookFromRow: SrtBookRepository.rowToModel,
      );

  /// 正文书 [bookKey] 现有的有声书登记：`bk:<bookKey>` 身份的
  /// [AudiobookSessionRecord.playbackAudiobook]——有 `audiobooks` 行取它，只剩配对行时按
  /// 配对行登记的音频与字幕。没有时 null。
  ///
  /// 「这本书有没有有声书、现有的音频 / 对齐是什么」一律经它（v183 I1 复审第 4 轮）：v182
  /// 的 `findByBookKey` 只看 `audiobooks` 行，只剩配对行的书在一处算有声书、在下一处算
  /// 没有，同一本书走进两条互相矛盾的分支。`audiobooks` 行本身的行级读写（漫画有声的
  /// 清单登记、同步包整行物化）才直接查 [FushiDatabase.getAudiobookByBookKey]（守卫
  /// `audiobook_identity_single_lookup_guard_test.dart`）。
  ///
  /// 只认正文书绑定：独立字幕书生成的正文 [bookKey] 不是它的身份（它的身份是 `srt:<uid>`），
  /// 返回 null。
  Future<Audiobook?> registrationForBook(String bookKey) async {
    if (bookKey.isEmpty) return null;
    return (await resolveSession(
      audiobookIdForBook(bookKey),
    ))?.playbackAudiobook;
  }

  /// 正文书 [bookKey]（阅读器 / 书架拿到的那个）对应的有声书身份；没有有声书时 null。
  Future<String?> audiobookIdForReaderBook(String bookKey) =>
      audiobookIdForReaderBookKey(_db, bookKey);

  /// 正文书 [bookKey] 的有声书（[audiobookIdForReaderBook] 换算后 [resolveSession]）；没有
  /// 时 null。阅读器、书架、库操作「这本书有没有有声书 / 字幕书、是哪种」一律经它。
  Future<AudiobookSessionRecord?> resolveReaderBook(String bookKey) async {
    final String? id = await audiobookIdForReaderBook(bookKey);
    return id == null ? null : resolveSession(id);
  }

  /// 正文书 [bookKey] 名下的**全部**有声书（EPUB / 漫画有声书在前，其次正文指向它的独立
  /// 字幕书）。删书、清理持久目录、找原件这类「整本书连同挂在它上面的一切」的场景用它。
  Future<List<AudiobookSessionRecord>> recordsForBody(String bookKey) async {
    final List<AudiobookIdentityRows> all =
        await loadAudiobookIdentityRowsForBody(_db, bookKey);
    return <AudiobookSessionRecord>[
      for (final AudiobookIdentityRows rows in all)
        if (rows.audiobook != null || rows.srtBook != null)
          AudiobookSessionRecord(
            identity: rows.identity,
            audiobook: rows.audiobook == null
                ? null
                : _rowToAudiobook(rows.audiobook!),
            srtBook: rows.srtBook == null
                ? null
                : SrtBookRepository.rowToModel(rows.srtBook!),
          ),
    ];
  }

  /// 字幕书卡 / 导出拿到的 `srt_books.uid` 所属的有声书；查无时 null。
  Future<AudiobookSessionRecord?> resolveSrtBook(String uid) async {
    final AudiobookIdentityRows? rows = await loadAudiobookIdentityRowsBySrtUid(
      _db,
      uid,
    );
    return rows == null ? null : resolveSession(rows.identity.audiobookId);
  }

  /// 互联 / 云同步 wire 身份（[AudiobookIdentity.progressKey]）所属的有声书；查无时 null。
  Future<AudiobookSessionRecord?> resolveWireIdentity(String identity) async {
    final AudiobookIdentityRows? rows =
        await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
    return rows == null ? null : resolveSession(rows.identity.audiobookId);
  }

  /// [record] 当前可播放的 cue（命名空间 [AudiobookSessionRecord.stateKey]）与音频文件；
  /// 任一为空时 null。收藏夹 / 合集的句子回放、批量制卡与会话启动器同一条口径：独立字幕书
  /// 取它扁平章节下的 cue，正文书绑定取正文 bookKey 下的全部 cue。
  Future<AudiobookPlaybackMaterial?> playbackMaterial(
    AudiobookSessionRecord record,
  ) async {
    final Audiobook? playback = record.playbackAudiobook;
    if (playback == null) return null;
    final List<AudioCue> cues = switch (record.identity.binding) {
      StandaloneSrtTextBinding() => await SrtBookRepository(
        _db,
      ).cuesFor(record.stateKey),
      BookTextBinding() => await cuesForBook(record.stateKey),
    };
    if (cues.isEmpty) return null;
    final List<File> files = await resolveAudiobookPlaybackFiles(
      audioPaths: playback.audioPaths,
      audioRoot: playback.audioRoot,
    );
    if (files.isEmpty) return null;
    return AudiobookPlaybackMaterial(cues: cues, audioFiles: files);
  }

  Future<Map<String, Audiobook>> buildBookKeyMap() async {
    final rows = await _db.getAllAudiobooks();
    return {for (final row in rows) row.bookKey: _rowToAudiobook(row)};
  }

  Future<List<AudioCue>> cuesForChapter({
    required String bookKey,
    required String chapterHref,
  }) async {
    final rows = await _db.getCuesForChapter(bookKey, chapterHref);
    return rows.map(AudioCue.fromRow).toList();
  }

  Future<List<AudioCue>> cuesForBook(String bookKey) async {
    final rows = await _db.getCuesForBook(bookKey);
    return rows.map(AudioCue.fromRow).toList();
  }

  Future<AudioCue?> findCue({
    required String bookKey,
    required String chapterHref,
    required int sentenceIndex,
  }) async {
    final row = await _db.findCue(bookKey, chapterHref, sentenceIndex);
    if (row == null) return null;
    return AudioCue.fromRow(row);
  }

  /// 整组替换 [bookKey] 的 cue。播放进度按**真实时间位置**跟着换编码
  /// （BUG-3197，见 [rebaseStoredPositionForCueChange]）：全书毫秒是按 cue 推出的
  /// 文件时长编码的，换字幕不换算就等于把听书断点挪到别处。
  ///
  /// 换 cue 与换算进度在**同一个事务**里（BUG-3251）：正在播这本书的会话监听
  /// cue 表的提交通知、随即改用新 cue 编码周期写入；通知若早于换算，换算就会把
  /// 会话已按新编码写下的位置当旧编码再换一遍。
  Future<void> saveCues({
    required String bookKey,
    required List<AudioCue> cues,
  }) => _db.transaction(() async {
    final List<AudioCueRow> before = await _db.getCuesForBook(bookKey);
    await _db.replaceCuesForBook(
      bookKey,
      cues.map(AudioCue.toCompanion).toList(),
    );
    await rebaseStoredPositionForCueChange(
      positionKey: bookKey,
      oldDurationsMs: audiobookFileDurationsFromCues(
        before.map(AudioCue.fromRow),
      ),
      newDurationsMs: audiobookFileDurationsFromCues(cues),
    );
  });

  // ── 窄写入：一次只改一件事 ───────────────────────────────────────
  //
  // BUG-1678：这里**故意没有**「写一整行 Audiobook」的入口。`upsertAudiobook`
  // 是整行覆盖（companion 每列都是 `Value(...)`，没有 absent），凭空造一个模型
  // 再写就会把本次没碰的列静默清空——「只换字幕」因此清掉了 audioPaths/audioRoot，
  // 用户的音频消失。修法不是「记得先克隆一份基线」（那只是把地雷挪个位置），
  // 而是**不给整行入口**：调用方只能说「换音频」「换字幕」「回写 health」，
  // 每个动作只写自己那几列，想清空别的列都无从下手。

  /// 保证 [bookKey] 有一行；已存在则原样不动。附加音频/字幕前先调它。
  Future<void> ensureAudiobook(String bookKey) async {
    await _db.ensureAudiobookRow(bookKey);
    // 删除传播：重新导入同 bookKey 的有声书 → 清其 sync 删除墓碑，防「删了又加、
    // 墓碑还在」误判（范式仿书/视频的插入清墓碑）。
    await _db.clearSyncDeletionTombstone(
      SyncTombstoneKind.audiobook.dbValue,
      bookKey,
    );
    // 书从对端下载、落地键不同时删除墓碑写的是对端键（见 [deleteAudiobookIdentity]），
    // 同一条也要撤销，否则重新配上有声书后那条旧墓碑仍会推给 host。
    final String peerKey = await _db.syncDeletionBookKeyOf(bookKey);
    if (peerKey != bookKey) {
      await _db.clearSyncDeletionTombstone(
        SyncTombstoneKind.audiobook.dbValue,
        peerKey,
      );
    }
  }

  /// 换音频（唯一写音频两列的入口）。[audioPaths] 为落地后的绝对路径列表，
  /// 顺序即 `AudioCue.audioFileIndex` 的含义。写入后 `audioRoot` 恒为 null：
  /// 新音频一律文件列表模式，legacy 目录模式不得残留（否则读取端在 audioPaths
  /// 断链时会回退去扫早已作废的旧目录）。
  ///
  /// BUG-1679：音频集合真的变了就把播放进度归零。`audiobook_pos_<bookKey>` 记的
  /// 是**毫秒偏移**，只在它绑定的那一套音频上有意义；换一套后同一个数字指向的是
  /// 另一段声音：
  ///   * 超出新音频总时长 → [AudiobookPlayerController.load] 的恢复 seek 把播放器
  ///     钉在 EOF，按播放立刻结束 —— 用户看到的是「音频不响」；
  ///   * 落在时长内 → 起播点随机，followAudio 立刻把阅读器拽到那条 cue 所在的页
  ///     —— 用户看到的是「乱跳页」。
  /// 判据是数据本身：重复导入同一组音频不会误伤「听到哪儿了」；集合变了但断点所在
  /// 文件及其之前的文件都没变（追加章节、断点之后增删分段）也不归零——同一个毫秒数
  /// 仍指向同一段声音（[audiobookPositionSurvivesAudioChange]）。
  /// 原先没有任何音频登记时也归零：bookKey 是 sanitize 后的书名，删书重导会拿到同一个
  /// key，而 preferences 不随书删除，上一世的进度会原样复活。
  ///
  /// 「原先的音频」是这本书现有的登记，不是「有没有 `audiobooks` 行」：只剩配对行的书
  /// 由 [ensureAudiobook] 建行时接过配对行登记的音频（[FushiDatabase.ensureAudiobookRow]），
  /// 所以下面读到的 [before] 就是它的原登记，进度按同一判据保留或归零。
  Future<void> replaceAudio({
    required String bookKey,
    required List<String> audioPaths,
  }) async {
    await ensureAudiobook(bookKey);
    final AudiobookRow before = (await _db.getAudiobookByBookKey(bookKey))!;
    final List<String> oldPaths = _audioPathsOf(before);
    final bool audioChanged =
        before.audioRoot != null ||
        !AudiobookStorage.sameAudioPathList(oldPaths, audioPaths);
    // 只有断点所在文件及其之前的文件变了才归零（追加章节 / 断点之后的分段增删不丢
    // 进度，判据见 [audiobookPositionSurvivesAudioChange]）。原先没有音频 / 目录模式
    // 照旧归零：前者是上一世的残留进度，后者的文件列表没法逐个比。
    final bool resetPosition =
        audioChanged &&
        (oldPaths.isEmpty ||
            before.audioRoot != null ||
            !audiobookPositionSurvivesAudioChange(
              globalMs: await readPositionMs(bookKey),
              durationsMs: audiobookFileDurationsFromCues(
                await cuesForBook(bookKey),
              ),
              oldPaths: oldPaths,
              newPaths: audioPaths,
            ));

    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        audioPathsJson: Value(jsonEncode(audioPaths)),
        audioRoot: const Value<String?>(null),
      ),
    );
    // 同一身份的配对行登记的是同一批音频（互联导出两行都读）：一起换成这一组，与
    // [SrtBookRepository] 在配对行上写音频时同步本行是同一条规则。
    await (_db.update(
      _db.srtBooks,
    )..where((t) => t.audiobookId.equals(audiobookIdForBook(bookKey)))).write(
      SrtBooksCompanion(
        audioPathsJson: Value<String?>(jsonEncode(audioPaths)),
        audioRoot: const Value<String?>(null),
      ),
    );
    if (resetPosition) {
      await updatePositionMs(bookKey: bookKey, positionMs: 0);
    }
    fushiDebugPrint(
      '[fushi-audiobook] replaceAudio bookKey=$bookKey '
      'files=${audioPaths.length} audioChanged=$audioChanged '
      'resetPosition=$resetPosition',
    );
  }

  /// 文件结构不变、按下标换掉其中几个文件（漫画有声换某几句的音频 / 撤销放回）：
  /// [cues] 是换完后的整组 cue（条数与文件下标不变），[paths] 是下标 → 新文件的绝对
  /// 路径。cue、音频列表与断点在一个事务里一起改；断点按
  /// [audiobookPositionAfterFilesSwapped] 换算——仍在同一句，落在被换的那句里就从它的
  /// 开头接着听。不走 [replaceAudio] 的「断点之前有文件变了就归零」（那针对换了一套
  /// 音频；这里每个下标还是同一句）。与换算一样不盖位置时间戳（用户听到哪一句没变）。
  /// 这本书不是文件列表模式、或下标越界时抛 [ArgumentError]（调用方先确认库与清单
  /// 对得上）。
  Future<void> swapAudioFiles({
    required String bookKey,
    required List<AudioCue> cues,
    required Map<int, String> paths,
  }) => _db.transaction(() async {
    final AudiobookRow? row = await _db.getAudiobookByBookKey(bookKey);
    if (row == null || row.audioRoot != null) {
      throw ArgumentError.value(bookKey, 'bookKey', 'not a file-list book');
    }
    final List<String> next = List<String>.of(_audioPathsOf(row));
    for (final MapEntry<int, String> e in paths.entries) {
      if (e.key < 0 || e.key >= next.length) {
        throw RangeError.index(e.key, next, 'paths');
      }
      next[e.key] = e.value;
    }
    final List<int> oldDurations = audiobookFileDurationsFromCues(
      await cuesForBook(bookKey),
    );
    await _db.replaceCuesForBook(
      bookKey,
      cues.map(AudioCue.toCompanion).toList(),
    );
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(audioPathsJson: Value(jsonEncode(next))),
    );
    final String posKey = '$_kPositionMsKeyPrefix$bookKey';
    final int current = await _db.getPrefTyped<int>(posKey, 0);
    final int moved = audiobookPositionAfterFilesSwapped(
      current,
      oldDurations,
      audiobookFileDurationsFromCues(cues),
      paths.keys.toSet(),
    );
    if (moved != current) await _db.setPrefTyped(posKey, moved);
  });

  /// 换对齐字幕（唯一写 alignment 两列的入口）。
  Future<void> replaceAlignment({
    required String bookKey,
    required String format,
    required String path,
  }) async {
    await ensureAudiobook(bookKey);
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        alignmentFormat: Value(format),
        alignmentPath: Value(path),
      ),
    );
  }

  /// 回写 health 四列（唯一写 health 列的入口）。与 [updateHealthOverlay]
  /// 的 pref overlay 是两回事：这里落的是 audiobooks 行上的持久值。
  Future<void> writeHealth({
    required String bookKey,
    required AudiobookHealth health,
  }) async {
    await ensureAudiobook(bookKey);
    final Audiobook carrier = Audiobook()..bookKey = bookKey;
    health.packInto(carrier);
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        healthKindRaw: Value(carrier.healthKindRaw),
        matchRatePct: Value(carrier.matchRatePct),
        healthMeasuredAt: Value(carrier.healthMeasuredAt),
        healthReason: Value(carrier.healthReason),
      ),
    );
  }

  static List<String> _audioPathsOf(AudiobookRow row) {
    final String? raw = row.audioPathsJson;
    if (raw == null) return const <String>[];
    return (jsonDecode(raw) as List<dynamic>).cast<String>();
  }

  /// 删一本有声书（v183 I1，设计 §3.7：删除路径先换算成 `audiobook_id`）。app 的删除弹窗、
  /// 消费远端 `audiobook` 墓碑、互联 host 的 DELETE 端点都调这一个实现，同一条墓碑在
  /// app 与 host 上落成同一个终态。调用方手里是正文 bookKey 的先经
  /// [audiobookIdForReaderBook]，是 wire 身份的先经 `loadAudiobookIdentityRowsByWireIdentity`。
  ///
  /// 删的是身份名下的**全部**行：正文书绑定删 `audiobooks` 行、名下全部 `srt_books` 行
  /// （配对行，含旧版误落的多条）与命名空间 `progress_key`（= 正文 bookKey）下的 cue；
  /// 独立字幕书删它那一行（级联 uid 命名空间的 cue）。最后一行删掉时身份行由触发器删。
  /// 身份不存在时什么都不做（幂等）。
  ///
  /// [propagateDeletion]（默认 false）：true 时按绑定写一条 sync 删除墓碑——正文书绑定写
  /// `audiobook` 种类，键取 [FushiDatabase.syncDeletionBookKeyOf]（从对端下载、落地键不同
  /// 的书写对端键，BUG-3443 同类）；配对行的跨设备身份也是它，不另写 `srtbook` 墓碑，否则
  /// 对端弹两条重复确认。独立字幕书只对 [ownsSrtbookTombstone] 的行写 `srtbook`（带生成
  /// 正文的随正文书的 `book` 墓碑走）。false（含消费远端删除标记的路径）只删本机，绝不
  /// 回写墓碑造成循环。
  ///
  /// [deleteLocalFiles]（默认 false）：true 时连各行显式登记的原始音频一起删
  /// （[deleteAudiobookLocalFiles]，对应删除弹窗「同时删除本地文件」）。原件位置在行上，
  /// 删行**前**快照。返回逐条删除结果，调用方负责记日志并告诉用户「N 个没删掉」。
  ///
  /// 磁盘操作**全部**排在墓碑之后：DB 行是唯一真相源，删完行这本书对用户就已经消失；
  /// 持久目录（正文 bookKey 与每个 srt uid 的哈希目录，加上各行 `audio_root` 落在持久根
  /// 里的明文目录——同步导入落的是明文目录，BUG-1893）与原件删除都是删完再打扫的尾活，
  /// Windows 上会因句柄占用抛 errno 32/145。把墓碑排在尾活后面，一次尾活失败就静默吞掉
  /// 用户「从所有设备删除」的意图。
  Future<LocalFileDeleteReport> deleteAudiobookIdentity(
    String audiobookId, {
    bool propagateDeletion = false,
    bool deleteLocalFiles = false,
  }) async {
    final AudiobookIdentityRow? identityRow = await (_db.select(
      _db.audiobookIdentities,
    )..where((t) => t.audiobookId.equals(audiobookId))).getSingleOrNull();
    if (identityRow == null) return const LocalFileDeleteReport();
    final AudiobookIdentity identity = AudiobookIdentity.fromRow(identityRow);
    final String? bookKey = identity.bookKey;
    final AudiobookRow? audiobookRow = bookKey == null
        ? null
        : await (_db.select(
            _db.audiobooks,
          )..where((t) => t.audiobookId.equals(audiobookId))).getSingleOrNull();
    final List<SrtBookRow> srtRows = await (_db.select(
      _db.srtBooks,
    )..where((t) => t.audiobookId.equals(audiobookId))).get();
    final (SyncTombstoneKind, String)? tombstone = !propagateDeletion
        ? null
        : switch (identity.binding) {
            BookTextBinding(:final String bookKey) => (
              SyncTombstoneKind.audiobook,
              await _db.syncDeletionBookKeyOf(bookKey),
            ),
            StandaloneSrtTextBinding(:final String srtUid) =>
              srtRows.any(ownsSrtbookTombstone)
                  ? (SyncTombstoneKind.srtbook, srtUid)
                  : null,
          };

    final int deleted = await _db.transaction(() async {
      int rows = 0;
      for (final SrtBookRow srt in srtRows) {
        rows += await _db.deleteSrtBookByUid(srt.uid);
      }
      // 正文书绑定：cue 在正文 bookKey 命名空间（没有 audiobooks 行、只剩配对行时也在
      // 那里），一并删；它也清 bookKey 的书架登记。
      if (bookKey != null) rows += await _db.deleteAudiobookByBookKey(bookKey);
      return rows;
    });
    if (deleted > 0 && tombstone != null) {
      try {
        await _db.writeSyncDeletionTombstone(
          tombstone.$1.dbValue,
          tombstone.$2,
          DateTime.now().millisecondsSinceEpoch,
        );
      } on Exception {
        // best-effort：记账失败不影响有声书已删。
      }
    }

    for (final String key in <String>{
      ?bookKey,
      for (final SrtBookRow srt in srtRows) srt.uid,
    }) {
      await AudiobookStorage.deletePersistDir(key);
    }
    final String persistRoot = p.canonicalize(
      await AudiobookStorage.audiobooksRootDir(),
    );
    for (final String? audioRoot in <String?>[
      audiobookRow?.audioRoot,
      for (final SrtBookRow srt in srtRows) srt.audioRoot,
    ]) {
      // 只删持久根**里面**的目录：用户「引用导入」的外部目录绝不递归删（TODO-935 ①A），
      // 持久根本身也不删。
      if (audioRoot == null ||
          audioRoot.isEmpty ||
          !p.isWithin(persistRoot, p.canonicalize(audioRoot))) {
        continue;
      }
      final Directory dir = Directory(audioRoot);
      if (await dir.exists()) await dir.delete(recursive: true);
    }

    if (!deleteLocalFiles) return const LocalFileDeleteReport();
    LocalFileDeleteReport report = const LocalFileDeleteReport();
    for (final String? audioPathsJson in <String?>[
      audiobookRow?.audioPathsJson,
      for (final SrtBookRow srt in srtRows) srt.audioPathsJson,
    ]) {
      report = report.merge(
        await deleteAudiobookLocalFiles(_registeredAudioPaths(audioPathsJson)),
      );
    }
    return report;
  }

  /// 删原件用的登记清单；坏 JSON 当作**没登记**（与 [SrtBookRepository.delete] 同一纪律：
  /// 一次解码失败绝不能把删除范围升级成别的什么，见 `audiobook_local_files.dart`）。
  static List<String>? _registeredAudioPaths(String? raw) {
    if (raw == null) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      return decoded is List ? decoded.whereType<String>().toList() : null;
    } on FormatException {
      return null;
    }
  }

  // ── playback position (preferences) ────────────────────────────

  static const String _kPositionMsKeyPrefix = 'audiobook_pos_';

  /// 位置最后写入时刻（epoch 毫秒）pref 前缀。与 `audiobook_pos_<bookKey>` 配套，
  /// 供互联（LAN）live 进度同步做「取较新时间戳」LWW（BUG-471）。云后端 SyncManager
  /// 路径不读此键（其时间戳借用阅读进度 `lastBookmarkModified`），互不影响。
  static const String _kPositionAtMsKeyPrefix = 'audiobook_pos_at_';

  Future<int> readPositionMs(String bookKey) async {
    return _db.getPrefTyped('$_kPositionMsKeyPrefix$bookKey', 0);
  }

  /// 读位置最后写入时刻（epoch 毫秒）；无记录（旧数据未写过时间戳）返回 0，让任何
  /// 带时间戳的对端进度在 LWW 中胜出（向后兼容降级，BUG-471）。
  Future<int> readPositionUpdatedAtMs(String bookKey) async {
    return _db.getPrefTyped('$_kPositionAtMsKeyPrefix$bookKey', 0);
  }

  /// 写位置（毫秒）并同时写入当前时刻为更新时间戳（BUG-471）。位置与时间戳是同一
  /// 进度的两个 pref，必须一起写，否则 LWW 无依据。
  ///
  /// 位置**没变就什么都不写**（BUG-2328）：时间戳的语义是「位置最后一次变动的时刻」，
  /// 不是「最后一次有人调本方法的时刻」。控制器在暂停 / 退后台 / 关书 / stop 都会强制
  /// flush 一次（durability 契约，见 [AudiobookPlayerController.flushPosition]），而 reader
  /// 关书时先落阅读位置再 flush 音频——若每次 flush 都重盖时间戳，音频进度就永远比
  /// 阅读进度「更新」，开书 LWW 仲裁会被写入顺序而不是用户行为决定（暂停在第 3 章、
  /// 静读到第 10 章关书，重开跳回第 3 章）。
  ///
  /// 「比位置 → 写位置 → 写时间戳」在**同一个事务**里（BUG-4825）：同步侧的「比较后
  /// 写入」（`FushiDatabase.runIfIntPrefUnchanged`）把这两个键当一对读写，这里若是
  /// 两次独立提交，对端断点就能插进两次写之间——落下「对端的位置 + 本机的时间戳」，
  /// 进程在两次写之间被杀则是「新位置 + 旧时间戳」，LWW 拿一个不属于这个位置的时刻
  /// 去比。播放中每个整秒走一次这里，合成一次提交也少一次 fsync 与一次偏好版本号
  /// 自增。与调轴 [updateDelayMs] 共用同一原语
  /// [FushiDatabase.writeLocalStampedIntPref]（BUG-5610）。
  Future<void> updatePositionMs({
    required String bookKey,
    required int positionMs,
  }) => _db.writeLocalStampedIntPref(
    valueKey: '$_kPositionMsKeyPrefix$bookKey',
    stampKey: '$_kPositionAtMsKeyPrefix$bookKey',
    value: positionMs,
  );

  /// BUG-3197：cue 整组换过之后，把 `audiobook_pos_<positionKey>` 存着的全书毫秒
  /// 从 [oldDurationsMs] 编码换算到 [newDurationsMs] 编码（真实时间位置不变，见
  /// [rebaseAudiobookGlobalPositionMs]）。
  ///
  /// **不盖时间戳**：`audiobook_pos_at_` 的语义是「位置最后一次变动的时刻」
  /// （BUG-2328），这里用户听到的地方一毫秒没动，只是同一个位置换了个写法；
  /// 盖了新戳，开书 LWW 会让音频进度无故压过阅读进度。
  Future<void> rebaseStoredPositionForCueChange({
    required String positionKey,
    required List<int> oldDurationsMs,
    required List<int> newDurationsMs,
  }) async {
    final String posKey = '$_kPositionMsKeyPrefix$positionKey';
    final int current = await _db.getPrefTyped<int>(posKey, 0);
    if (current <= 0) return;
    final int rebased = rebaseAudiobookGlobalPositionMs(
      current,
      oldDurationsMs,
      newDurationsMs,
    );
    if (rebased == current) return;
    await _db.setPrefTyped(posKey, rebased);
    fushiDebugPrint(
      '[fushi-audiobook] rebase position key=$positionKey '
      '$current -> $rebased (cue durations changed)',
    );
  }

  // ── follow audio (preferences) ─────────────────────────────────

  static const String _kFollowAudioKeyPrefix = 'audiobook_follow_';
  static const String _kDelayMsKeyPrefix = 'audiobook_delay_';

  /// 调轴最后写入时刻（epoch 毫秒）pref 前缀。与 `audiobook_delay_<bookKey>` 配套，
  /// 供互联（LAN）调轴同步做「严格较新时间戳者胜」LWW（互联完整支持批次；与
  /// [_kPositionAtMsKeyPrefix] 同范式，键公式与 sync 侧 audiobookDelayAtPrefKey
  /// 逐字节一致）。无戳（旧数据）在 LWW 中输给任何带戳对端值。
  static const String _kDelayAtMsKeyPrefix = 'audiobook_delay_at_';
  static const String _kSpeedKeyPrefix = 'audiobook_speed_';
  static const String _kVolumeKeyPrefix = 'audiobook_volume_';
  static const String _kImagePauseSecKeyPrefix = 'audiobook_image_pause_';
  static const String _kHealthOverlayKeyPrefix = 'audiobook_health_overlay_';

  Future<bool> readFollowAudio(String bookKey) async {
    return _db.getPrefTyped('$_kFollowAudioKeyPrefix$bookKey', true);
  }

  Future<void> updateFollowAudio({
    required String bookKey,
    required bool value,
  }) => _db.setPrefTyped('$_kFollowAudioKeyPrefix$bookKey', value);

  Future<int> readDelayMs(String bookKey) async {
    return _db.getPrefTyped('$_kDelayMsKeyPrefix$bookKey', 0);
  }

  /// 写调轴（毫秒）并同时盖更新时间戳（互联 LWW 用，与 [updatePositionMs] 同
  /// 纪律：值与时间戳是同一调轴的两个 pref，必须一起写，否则 LWW 无依据——本机
  /// 调整无戳恒 0，会永远输给对端旧戳、再也传不出去）。
  ///
  /// BUG-5610：值与戳**一次提交**（旧实现是两次独立 `setPrefTyped`，同步落地能插进
  /// 中间、进程死在中间留下「新值 + 旧戳」）；值没变不重盖戳（否则会无故压过对端
  /// 真实的更新调轴）；戳严格晚于已存戳（见 [FushiDatabase.writeLocalStampedIntPref]）。
  Future<void> updateDelayMs({required String bookKey, required int ms}) =>
      _db.writeLocalStampedIntPref(
        valueKey: '$_kDelayMsKeyPrefix$bookKey',
        stampKey: '$_kDelayAtMsKeyPrefix$bookKey',
        value: ms,
      );

  /// 读调轴最后写入时刻（epoch 毫秒）；无记录返回 0。
  Future<int> readDelayUpdatedAtMs(String bookKey) async {
    return _db.getPrefTyped('$_kDelayAtMsKeyPrefix$bookKey', 0);
  }

  Future<double> readSpeed(String bookKey) async {
    final raw = await _db.getPref('$_kSpeedKeyPrefix$bookKey');
    if (raw == null) return 1.0;
    return double.tryParse(raw) ?? 1.0;
  }

  Future<void> updateSpeed({required String bookKey, required double speed}) =>
      _db.setPref('$_kSpeedKeyPrefix$bookKey', speed.toString());

  Future<double> readVolume(String bookKey) async {
    final raw = await _db.getPref('$_kVolumeKeyPrefix$bookKey');
    if (raw == null) return 1.0;
    return double.tryParse(raw) ?? 1.0;
  }

  Future<void> updateVolume({
    required String bookKey,
    required double volume,
  }) => _db.setPref('$_kVolumeKeyPrefix$bookKey', volume.toString());

  // ── image pause ─────────────────────────────────────────────────

  /// 插图停留秒数的默认值：0 = 关（所有者 2026-10-31 拍板「默认关」，撤回同日的
  /// 2 秒默认）。打开时从几秒起见 `AudiobookPlayerController.imagePauseOnSec`。
  ///
  /// 只作用于**从未设置过**的书：偏好表里没有这本书的行时才回落到它（唯一写入方
  /// 是设置项经 `AudiobookPlayerController.setImagePauseSec` →
  /// [updateImagePauseSec]，载入不回写）。
  static const int defaultImagePauseSec = 0;

  Future<int> readImagePauseSec(String bookKey) async {
    return _db.getPrefTyped(
      '$_kImagePauseSecKeyPrefix$bookKey',
      defaultImagePauseSec,
    );
  }

  Future<void> updateImagePauseSec({
    required String bookKey,
    required int sec,
  }) => _db.setPrefTyped('$_kImagePauseSecKeyPrefix$bookKey', sec);

  // ── health overlay ──────────────────────────────────────────────

  Future<AudiobookHealth?> readHealthOverlay(String bookKey) async {
    final raw = await _db.getPref('$_kHealthOverlayKeyPrefix$bookKey');
    return _parseHealthOverlay(raw);
  }

  /// 全部健康度覆盖一次取完（bookKey → 覆盖）。书架列表页为每本有声书各查一次
  /// [readHealthOverlay] 是 N+1（每次都是一条真 SELECT），这里一条前缀查询取完。
  Future<Map<String, AudiobookHealth>> readAllHealthOverlays() async {
    final Map<String, String> raw = await _db.getPrefsByPrefix(
      _kHealthOverlayKeyPrefix,
    );
    final Map<String, AudiobookHealth> result = <String, AudiobookHealth>{};
    for (final MapEntry<String, String> e in raw.entries) {
      final AudiobookHealth? health = _parseHealthOverlay(e.value);
      if (health == null) continue;
      result[e.key.substring(_kHealthOverlayKeyPrefix.length)] = health;
    }
    return result;
  }

  static AudiobookHealth? _parseHealthOverlay(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final kindRaw = (m['kind'] as String?) ?? 'unrun';
      final kind = HealthKind.values.firstWhere(
        (k) => k.name == kindRaw,
        orElse: () => HealthKind.unrun,
      );
      final pct = (m['pct'] as num?)?.toInt();
      final pctSafe = (pct == null || pct < 0 || pct > 100) ? null : pct;
      final atMs = (m['at'] as num?)?.toInt();
      return AudiobookHealth(
        kind: kind,
        ratePct: pctSafe,
        reason: m['reason'] as String?,
        measuredAt: atMs != null
            ? DateTime.fromMillisecondsSinceEpoch(atMs)
            : DateTime.now(),
      );
    } catch (e, stack) {
      fushiDebugPrint('AudiobookRepository.healthOverlay: $e\n$stack');
      fushiDebugPrint('[fushi-audiobook] readHealthOverlay parse failed: $e');
      return null;
    }
  }

  Future<void> updateHealthOverlay({
    required String bookKey,
    required AudiobookHealth health,
  }) async {
    final m = <String, dynamic>{
      'kind': health.kind.name,
      'pct': health.ratePct,
      'reason': health.reason,
      'at': health.measuredAt.millisecondsSinceEpoch,
    };
    await _db.setPref('$_kHealthOverlayKeyPrefix$bookKey', jsonEncode(m));
  }

  Future<AudiobookHealth> resolveHealth(Audiobook ab) async {
    final overlay = await readHealthOverlay(ab.bookKey);
    if (overlay != null) return overlay;
    return AudiobookHealth.fromAudiobook(ab);
  }

  /// [resolveHealth] 的批量口径（书架一次算完全部有声书）：覆盖一次前缀查询取完，
  /// 判据与单本版逐字一致——有覆盖用覆盖，否则按行自身推导。
  Future<Map<String, AudiobookHealth>> resolveAllHealth(
    Map<String, Audiobook> byBookKey,
  ) async {
    final Map<String, AudiobookHealth> overlays = await readAllHealthOverlays();
    return <String, AudiobookHealth>{
      for (final MapEntry<String, Audiobook> e in byBookKey.entries)
        e.key: overlays[e.key] ?? AudiobookHealth.fromAudiobook(e.value),
    };
  }

  // ── conversions ─────────────────────────────────────────────────

  static Audiobook _rowToAudiobook(AudiobookRow r) {
    final ab = Audiobook();
    ab.id = r.id;
    ab.bookKey = r.bookKey;
    ab.audioRoot = r.audioRoot;
    ab.audioPaths = r.audioPathsJson != null
        ? (jsonDecode(r.audioPathsJson!) as List).cast<String>()
        : null;
    ab.alignmentFormat = r.alignmentFormat;
    ab.alignmentPath = r.alignmentPath;
    ab.healthKindRaw = r.healthKindRaw;
    ab.matchRatePct = r.matchRatePct;
    ab.healthMeasuredAt = r.healthMeasuredAt;
    ab.healthReason = r.healthReason;
    ab.followAudio = r.followAudio;
    return ab;
  }

  // 这里曾有一个 `_audiobookToCompanion(Audiobook)`：把整个模型摊成每列都是
  // `Value(...)` 的 companion 去做整行覆盖。它随 `saveAudiobook` 一起删除——
  // 只要这个函数还在，就总有人凭空造模型再写全行，把没碰的列清空（BUG-1678）。
}
