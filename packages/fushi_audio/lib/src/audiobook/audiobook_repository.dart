import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'audiobook_health.dart';
import 'audiobook_identity.dart';
import 'audiobook_model.dart';
import 'audiobook_local_files.dart';
import 'audiobook_playback_files.dart';
import 'audiobook_position_rebase.dart';
import 'audiobook_storage.dart';
import '../parsers/srt_parser.dart';
import 'srt_book_model.dart';
import 'srt_book_repository.dart';

/// 往独立字幕书由 cue 生成的正文（BUG-4197）上挂有声书：那本正文是字幕书本身，不是能另配
/// 有声书的正文书，挂上去会给同一个书架条目再造一个 `bk:` 身份，之后
/// [AudiobookRepository.resolveReaderBook] 先返回 `bk:`、字幕书在阅读器里被遮住。
/// [AudiobookRepository.requireBodyBook] 抛出，各入口按自己的面换算回 [srtBook] 或拒绝。
final class AudiobookOnGeneratedBodyException implements Exception {
  /// 见字段。
  const AudiobookOnGeneratedBodyException(this.bookKey, this.srtBook);

  /// 被当成正文书的生成正文。
  final String bookKey;

  /// 它所属的独立字幕书。
  final SrtBook srtBook;

  @override
  String toString() =>
      'AudiobookOnGeneratedBodyException: $bookKey is the text generated from '
      'the subtitle-only book ${srtBook.uid}; it cannot get its own audiobook. '
      'Replace the subtitle or audio on that subtitle book instead.';
}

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

  /// 正文书 [bookKey] 的有声书；没有时 null。同一正文名下有多份时取
  /// [loadAudiobookIdentityRowsForBody] 的第一份（EPUB / 漫画有声书优先，否则指向它的独立
  /// 字幕书）。阅读器、书架、库操作「这本书有没有有声书 / 字幕书、是哪种」一律经它。
  Future<AudiobookSessionRecord?> resolveReaderBook(String bookKey) async =>
      (await resolveReaderBooks(<String>[bookKey]))[bookKey];

  /// [resolveReaderBook] 的批量版：语句数与 [bookKeys] 多少无关。没有有声书的 bookKey 不
  /// 出现在结果里。
  Future<Map<String, AudiobookSessionRecord>> resolveReaderBooks(
    Iterable<String> bookKeys,
  ) async {
    final Map<String, List<AudiobookIdentityRows>> rows =
        await loadAudiobookIdentityRowsForBodies(_db, bookKeys);
    return <String, AudiobookSessionRecord>{
      for (final MapEntry<String, List<AudiobookIdentityRows>> e
          in rows.entries)
        if (_recordOf(e.value.first) case final AudiobookSessionRecord record)
          e.key: record,
    };
  }

  /// [bookKeys] 里本机此刻播得出句子的那些：判据与 [playbackMaterial] 非 null 完全相同
  /// （有播放登记、有 cue、至少一个登记文件在盘上），但不读 cue 内容。列表只要「出不出
  /// 播放按钮」时用它；真要播的那一刻再取 [playbackMaterial]。
  Future<Set<String>> locallyPlayableReaderBooks(
    Iterable<String> bookKeys,
  ) async {
    final Map<String, AudiobookSessionRecord> bookBound =
        <String, AudiobookSessionRecord>{};
    final Map<String, AudiobookSessionRecord> standalone =
        <String, AudiobookSessionRecord>{};
    for (final MapEntry<String, AudiobookSessionRecord> e
        in (await resolveReaderBooks(bookKeys)).entries) {
      switch (e.value.identity.binding) {
        case BookTextBinding():
          bookBound[e.key] = e.value;
        case StandaloneSrtTextBinding():
          standalone[e.key] = e.value;
      }
    }
    final Set<String> out = <String>{};
    Future<void> keepPlayable(
      Map<String, AudiobookSessionRecord> records, {
      String? chapterHref,
    }) async {
      final Set<String> withCues = await _db.bookKeysWithCues(<String>[
        for (final AudiobookSessionRecord r in records.values) r.stateKey,
      ], chapterHref: chapterHref);
      for (final MapEntry<String, AudiobookSessionRecord> e
          in records.entries) {
        if (withCues.contains(e.value.stateKey) &&
            await hasLocalPlaybackAudio(
              e.value.playbackAudiobook?.audioPaths,
            )) {
          out.add(e.key);
        }
      }
    }

    await keepPlayable(bookBound);
    await keepPlayable(standalone, chapterHref: SrtParser.defaultChapter);
    return out;
  }

  /// 正文书 [bookKey] 若是独立字幕书由 cue 生成的正文（BUG-4197），返回那本字幕书；否则
  /// null。按 [resolveReaderBook] 的身份绑定判：正文名下有 `bk:` 身份（排在前）时它是
  /// 正文书，只有正文指向它的 `srt:` 身份时它是生成正文。往生成正文上挂音频 / 转录会给
  /// 同一个书架条目再造一个 `bk:` 身份，库操作的 `book:<bookKey>` 入口据此换算回字幕书
  /// 或拒绝（与 `srt:<uid>` 入口按 [SrtBook.textBookKey] 判的是同一件事）。
  Future<SrtBook?> standaloneSrtForGeneratedBody(String bookKey) async {
    final AudiobookSessionRecord? record = await resolveReaderBook(bookKey);
    return switch (record?.identity.binding) {
      StandaloneSrtTextBinding() => record!.srtBook,
      BookTextBinding() || null => null,
    };
  }

  /// 往 [bookKey] 上挂音频 / 对齐 / 渲染之前的判据：它是独立字幕书的生成正文
  /// （[standaloneSrtForGeneratedBody] 非 null）时抛 [AudiobookOnGeneratedBodyException]。
  ///
  /// 建 `audiobooks` 行的仓库入口 [ensureAudiobook]（换音频 / 换字幕 / 回写健康度都先经它）
  /// 第一步就调它，上层入口绕不开；耗时的入口（对齐、换音频的复制、TTS 渲染）另在动手前
  /// 先调一次，不白跑一遍再在落库时被拒。
  Future<void> requireBodyBook(String bookKey) async {
    final SrtBook? srt = await standaloneSrtForGeneratedBody(bookKey);
    if (srt != null) throw AudiobookOnGeneratedBodyException(bookKey, srt);
  }

  /// 正文书 [bookKey] 名下的**全部**有声书（EPUB / 漫画有声书在前，其次正文指向它的独立
  /// 字幕书）。删书、清理持久目录、找原件这类「整本书连同挂在它上面的一切」的场景用它。
  Future<List<AudiobookSessionRecord>> recordsForBody(String bookKey) async {
    final List<AudiobookIdentityRows> all =
        await loadAudiobookIdentityRowsForBody(_db, bookKey);
    return <AudiobookSessionRecord>[
      for (final AudiobookIdentityRows rows in all) ?_recordOf(rows),
    ];
  }

  AudiobookSessionRecord? _recordOf(AudiobookIdentityRows rows) =>
      audiobookSessionRecordOf(
        rows,
        audiobookFromRow: _rowToAudiobook,
        srtBookFromRow: SrtBookRepository.rowToModel,
      );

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

  /// [record] 的全部 cue：独立字幕书取它扁平章节下的，正文书绑定取正文 bookKey 下的。
  Future<List<AudioCue>> cuesOf(AudiobookSessionRecord record) =>
      switch (record.identity.binding) {
        StandaloneSrtTextBinding() => SrtBookRepository(
          _db,
        ).cuesFor(record.stateKey),
        BookTextBinding() => cuesForBook(record.stateKey),
      };

  /// [record] 当前可播放的 cue（命名空间 [AudiobookSessionRecord.stateKey]）与音频槽位；
  /// 没有 cue、或本机一个登记文件都没有时 null。部分文件缺失时照常给出：缺的那几格
  /// [AudiobookPlaybackFiles.fileAt] 是 null，其余句子的下标不挪（BUG-6019）。收藏夹 / 合集的句子回放、批量制卡与会话启动器同一条口径：独立字幕书
  /// 取它扁平章节下的 cue，正文书绑定取正文 bookKey 下的全部 cue。
  Future<AudiobookPlaybackMaterial?> playbackMaterial(
    AudiobookSessionRecord record,
  ) async {
    final Audiobook? playback = record.playbackAudiobook;
    if (playback == null) return null;
    final List<AudioCue> cues = await cuesOf(record);
    if (cues.isEmpty) return null;
    final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
      audioPaths: playback.audioPaths,
    );
    if (!files.hasLocalAudio) return null;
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

  /// [bookKey] 名下 cue 推出的各文件时长（[audiobookFileDurationsFromCues] 的口径），在
  /// 库里聚合：换字幕 / 换音频时换算断点只要这几个数，不读回整本 cue。
  Future<List<int>> fileDurationsOf(String bookKey) async =>
      audiobookFileDurationsFromMaxEnds(
        await _db.audioCueMaxEndByFile(bookKey),
      );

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
    final List<int> before = await fileDurationsOf(bookKey);
    await _db.replaceCuesForBook(
      bookKey,
      cues.map(AudioCue.toCompanion).toList(),
    );
    await rebaseStoredPositionForCueChange(
      positionKey: bookKey,
      oldDurationsMs: before,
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

  /// 保证 [bookKey] 有一行；已存在则原样不动。附加音频/字幕前先调它。[bookKey] 是独立
  /// 字幕书的生成正文时抛 [AudiobookOnGeneratedBodyException]（[requireBodyBook]）：这是
  /// app 侧建 `audiobooks` 行的唯一入口（守卫 `audiobook_identity_single_lookup_guard_test`）。
  Future<void> ensureAudiobook(String bookKey) async {
    await requireBodyBook(bookKey);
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
  /// BUG-1679：音频集合真的变了就把播放进度归零。`audiobook_progress` 的位置记的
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
              durationsMs: await fileDurationsOf(bookKey),
              oldPaths: oldPaths,
              newPaths: audioPaths,
            ));

    final List<StoredPath> stored = <StoredPath>[
      for (final String path in audioPaths) rootRegistry.toStored(path),
    ];
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        audioPathsJson: Value<List<StoredPathElement>?>(stored),
        audioRoot: const Value<StoredPath?>(null),
      ),
    );
    // 同一身份的配对行登记的是同一批音频（互联导出两行都读）：一起换成这一组，与
    // [SrtBookRepository] 在配对行上写音频时同步本行是同一条规则。
    await (_db.update(
      _db.srtBooks,
    )..where((t) => t.audiobookId.equals(audiobookIdForBook(bookKey)))).write(
      SrtBooksCompanion(
        audioPathsJson: Value<List<StoredPathElement>?>(stored),
        audioRoot: const Value<StoredPath?>(null),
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

  /// 同一组录音换了存放位置（来源「引用原地」模式把持久目录里的副本换成来源原件，
  /// 拍板台 1DaVBFXQEIa）：只改两行（`audiobooks` 与同一身份的配对 `srt_books`）登记的
  /// 路径，文件个数与顺序必须不变。cue 按文件下标归文件、断点是全书毫秒，录音没变它们就
  /// 都还成立，所以**不**走 [replaceAudio] 的「路径变了就归零」。调用方保证每个下标上
  /// 还是同一份录音；个数对不上 / 这本书不是文件列表模式时抛 [ArgumentError]。
  Future<void> relocateAudio({
    required String bookKey,
    required List<String> audioPaths,
  }) => _db.transaction(() async {
    // 只剩配对行的书先接过配对行的登记（与 [replaceAudio] 同一步）。
    await ensureAudiobook(bookKey);
    final AudiobookRow before = (await _db.getAudiobookByBookKey(bookKey))!;
    final List<String> oldPaths = _audioPathsOf(before);
    if (before.audioRoot != null ||
        oldPaths.isEmpty ||
        oldPaths.length != audioPaths.length) {
      throw ArgumentError.value(
        audioPaths.length,
        'audioPaths',
        'relocateAudio needs the same file-list audiobook '
            '(registered ${oldPaths.length} file(s))',
      );
    }
    final List<StoredPath> stored = <StoredPath>[
      for (final String path in audioPaths) rootRegistry.toStored(path),
    ];
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        audioPathsJson: Value<List<StoredPathElement>?>(stored),
      ),
    );
    await (_db.update(
      _db.srtBooks,
    )..where((t) => t.audiobookId.equals(audiobookIdForBook(bookKey)))).write(
      SrtBooksCompanion(
        audioPathsJson: Value<List<StoredPathElement>?>(stored),
      ),
    );
  });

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
    // 没换的下标保留库里原来的 [StoredPath]（本机解析不了的照样保留），只把换上的新文件
    // 经写入边界判根。
    final List<StoredPathElement> next = List<StoredPathElement>.of(
      row.audioPathsJson ?? const <StoredPathElement>[],
    );
    for (final MapEntry<int, String> e in paths.entries) {
      if (e.key < 0 || e.key >= next.length) {
        throw RangeError.index(e.key, next, 'paths');
      }
      next[e.key] = rootRegistry.toStored(e.value);
    }
    final List<int> oldDurations = await fileDurationsOf(bookKey);
    await _db.replaceCuesForBook(
      bookKey,
      cues.map(AudioCue.toCompanion).toList(),
    );
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        audioPathsJson: Value<List<StoredPathElement>?>(next),
      ),
    );
    final List<int> newDurations = audiobookFileDurationsFromCues(cues);
    // 与 [rebaseStoredPositionForCueChange] 同一入口：只换编码、不盖戳。
    await _state.rebasePosition(
      bookKey,
      (int current) => audiobookPositionAfterFilesSwapped(
        current,
        oldDurations,
        newDurations,
        paths.keys.toSet(),
      ),
    );
  });

  /// 同一份逐句成品换了句子的排布（漫画卷就地更新：页号变了、有的句子退下来了）：整组
  /// cue、音频列表与断点在一个事务里一起换。断点由调用方按「还是哪一句、句内哪里」算好
  /// 给出——句子的下标变了，这里从新旧时长推不出来。与别的换算一样不盖位置时间戳。
  /// 幂等：同一组参数重放得到同样的行。
  Future<void> relocateCues({
    required String bookKey,
    required List<AudioCue> cues,
    required List<String> audioPaths,
    required int positionMs,
  }) => _db.transaction(() async {
    await _db.replaceCuesForBook(
      bookKey,
      cues.map(AudioCue.toCompanion).toList(),
    );
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        audioPathsJson: Value<List<StoredPathElement>?>(<StoredPathElement>[
          for (final String path in audioPaths) rootRegistry.toStored(path),
        ]),
        audioRoot: const Value<StoredPath?>(null),
      ),
    );
    await _state.rebasePosition(bookKey, (int _) => positionMs);
  });

  /// 换对齐字幕（唯一写 alignment 两列的入口）。[path] 是逻辑路径：调用方在自己的边界
  /// 把本机路径换成 [StoredPath]（`rootRegistry.toStored`），仓库不收字符串路径。
  Future<void> replaceAlignment({
    required String bookKey,
    required String format,
    required StoredPath path,
  }) async {
    await ensureAudiobook(bookKey);
    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        alignmentFormat: Value(format),
        alignmentPath: Value<StoredPath?>(path),
      ),
    );
  }

  /// 回写 health 四列（唯一写 health 列的入口，也是健康度的唯一真相：v182 另有一份
  /// `audiobook_health_overlay_` 偏好覆盖，v183 `i2/state` 已把它并回这四列）。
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

  /// 行上登记的音频在本机的路径（下标不变，本机解析不了的是空串；只用来比较 / 判进度）。
  static List<String> _audioPathsOf(AudiobookRow row) => rootRegistry
      .localPathsOrEmpty(row.audioPathsJson ?? const <StoredPathElement>[]);

  /// 删一本有声书（v183 I1，设计 §3.7：删除路径先换算成 `audiobook_id`）。app 的删除弹窗、
  /// 消费远端 `audiobook` 墓碑、互联 host 的 DELETE 端点都调这一个实现，同一条墓碑在
  /// app 与 host 上落成同一个终态。调用方手里是正文 bookKey 的先经
  /// [resolveReaderBook]，是 wire 身份的先经 `loadAudiobookIdentityRowsByWireIdentity`。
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
  /// 原件删除是删完再打扫的尾活，Windows 上会因句柄占用抛 errno 32/145。把墓碑排在尾活
  /// 后面，一次尾活失败就静默吞掉用户「从所有设备删除」的意图。持久目录（正文 bookKey 与
  /// 每个 srt uid 的哈希目录）与各行 `audio_root` 落在持久根里的明文目录都不在这里删：
  /// 它们是这些行的受管文件（第 3 批 D3 / BUG-5825），删行的触发器已释放引用，由唯一回收器
  /// `ManagedFileKeeper` 删。
  Future<LocalFileDeleteReport> deleteAudiobookIdentity(
    String audiobookId, {
    bool propagateDeletion = false,
    bool deleteLocalFiles = false,
  }) async {
    final _IdentityDeletionRows? rows = await _identityDeletionRows(
      audiobookId,
    );
    if (rows == null) return const LocalFileDeleteReport();
    final AudiobookIdentity identity = rows.identity;
    final List<SrtBookRow> srtRows = rows.srtRows;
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

    // 行的删除只有 fushi_core 一份（[FushiDatabase.deleteAudiobookIdentityRows]）：备份
    // 筛选与 v187 存量修复在裸库上走同一个；这里只多墓碑与本地文件两件 app 侧的事。
    final int deleted = await _db.deleteAudiobookIdentityRows(audiobookId);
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
    // 持久目录与各行 `audio_root` 落在持久根里的明文目录（同步导入，BUG-1893）不在这里
    // 删：它们是这些行的受管文件（持久目录按键派生登记，BUG-5825；`audio_root` 带账本
    // 声明），删行触发器已释放引用，由唯一回收器 `ManagedFileKeeper` 删；引用导入的外部
    // 目录不在任何受管区之内，账本从不登记，绝不会被递归删（TODO-935 ①A）。

    if (!deleteLocalFiles) return const LocalFileDeleteReport();
    await _db.flushCommitsToDisk();
    LocalFileDeleteReport report = const LocalFileDeleteReport();
    for (final _RegisteredAudio row in rows.registeredAudioPaths) {
      report = report.merge(
        await deleteAudiobookLocalFiles(
          row.paths,
          fromFolderScan: row.fromFolderScan,
        ),
      );
    }
    return report;
  }

  /// [audiobookId] 名下有没有可删的用户原件——删除确认框据此决定摆不摆「同时删除本地
  /// 文件」勾选框。看的就是 [deleteAudiobookIdentity] 带 `deleteLocalFiles: true` 时会删的
  /// 那几份登记清单（`audiobooks` 行与名下**每一条** `srt_books` 行，同一个快照
  /// [_identityDeletionRows]）：勾选框与真实删除范围只有一个来源，不会出现「有原件可删却
  /// 不给勾」或反过来（两行登记可能分叉，见 `SrtBookRepository.relocateAudioPaths`）。
  Future<bool> identityHasLocalFiles(String audiobookId) async {
    final _IdentityDeletionRows? rows = await _identityDeletionRows(
      audiobookId,
    );
    if (rows == null) return false;
    for (final _RegisteredAudio row in rows.registeredAudioPaths) {
      if (await resolveAudiobookHasLocalFiles(
        row.paths,
        fromFolderScan: row.fromFolderScan,
      )) {
        return true;
      }
    }
    return false;
  }

  /// [deleteAudiobookIdentity] 与 [identityHasLocalFiles] 共用的删前快照；身份不存在时 null。
  Future<_IdentityDeletionRows?> _identityDeletionRows(
    String audiobookId,
  ) async {
    final AudiobookIdentityRow? identityRow = await (_db.select(
      _db.audiobookIdentities,
    )..where((t) => t.audiobookId.equals(audiobookId))).getSingleOrNull();
    if (identityRow == null) return null;
    final AudiobookIdentity identity = AudiobookIdentity.fromRow(identityRow);
    final AudiobookRow? audiobookRow = identity.bookKey == null
        ? null
        : await (_db.select(_db.audiobooks)
                ..where((t) => t.audiobookId.equalsIndexedKey(audiobookId)))
              .getSingleOrNull();
    final List<SrtBookRow> srtRows = await (_db.select(
      _db.srtBooks,
    )..where((t) => t.audiobookId.equals(audiobookId))).get();
    return _IdentityDeletionRows(
      identity: identity,
      srtRows: srtRows,
      registeredAudioPaths: <_RegisteredAudio>[
        // 坏掉的登记清单读出即 null（[StoredPathListConverter]）= **没登记**：一次解码
        // 失败绝不能把删除范围升级成别的什么（见 `audiobook_local_files.dart`）。本机
        // 解析不了的登记路径是空串，删除清单直接跳过。带 `audio_root` 的行（清单来自
        // 目录扫描）一个不删（fromFolderScan）。
        for (final ({List<StoredPathElement>? registered, StoredPath? root}) row
            in <({List<StoredPathElement>? registered, StoredPath? root})>[
              if (audiobookRow != null)
                (
                  registered: audiobookRow.audioPathsJson,
                  root: audiobookRow.audioRoot,
                ),
              for (final SrtBookRow srt in srtRows)
                (registered: srt.audioPathsJson, root: srt.audioRoot),
            ])
          (
            paths: row.registered == null
                ? null
                : rootRegistry.localPathsOrEmpty(row.registered!),
            fromFolderScan: row.root != null,
          ),
      ],
    );
  }

  // ── playback state (audiobook_progress / audiobook_playback_settings) ──
  //
  // 逐本播放状态的唯一真相在 fushi_core [AudiobookStateStore]（设计 §3.8 I2）：位置与它的
  // LWW 戳、调轴与它的戳各是同一行的两列，一条语句写下。键 = progress key（有正文书取
  // bookKey，纯字幕书取 `srt_books.uid`），与互联 / 云同步的有声书身份同口径。

  AudiobookStateStore get _state => AudiobookStateStore(_db);

  Future<int> readPositionMs(String bookKey) async =>
      (await _state.position(bookKey)).positionMs;

  /// 读位置最后变动时刻（epoch 毫秒）；无记录返回 0，让任何带时间戳的对端进度在 LWW
  /// 中胜出（BUG-471）。
  Future<int> readPositionUpdatedAtMs(String bookKey) async =>
      (await _state.position(bookKey)).updatedAtMs;

  /// 写位置（毫秒）并盖戳（BUG-471）。位置**没变就什么都不写**（BUG-2328）：戳的语义是
  /// 「位置最后一次变动的时刻」，控制器在暂停 / 退后台 / 关书 / stop 都会强制 flush 一次
  /// （durability 契约，见 `AudiobookPlayerController.flushPosition`），每次 flush 都重盖
  /// 戳的话开书 LWW 会被写入顺序而不是用户行为决定。纪律见
  /// [AudiobookStateStore.recordLocalPosition]。
  Future<void> updatePositionMs({
    required String bookKey,
    required int positionMs,
  }) => _state.recordLocalPosition(bookKey, positionMs);

  /// BUG-3197：cue 整组换过之后，把 [positionKey] 存着的全书毫秒从 [oldDurationsMs] 编码
  /// 换算到 [newDurationsMs] 编码（真实时间位置不变，见 [rebaseAudiobookGlobalPositionMs]）。
  /// **不盖戳**（见 [AudiobookStateStore.rebasePosition]）。
  Future<void> rebaseStoredPositionForCueChange({
    required String positionKey,
    required List<int> oldDurationsMs,
    required List<int> newDurationsMs,
  }) async {
    final ({int before, int after})? changed = await _state.rebasePosition(
      positionKey,
      (int current) => rebaseAudiobookGlobalPositionMs(
        current,
        oldDurationsMs,
        newDurationsMs,
      ),
    );
    if (changed == null) return;
    fushiDebugPrint(
      '[fushi-audiobook] rebase position key=$positionKey '
      '${changed.before} -> ${changed.after} (cue durations changed)',
    );
  }

  Future<bool> readFollowAudio(String bookKey) async =>
      (await _state.playbackPrefs(bookKey)).followAudio;

  Future<void> updateFollowAudio({
    required String bookKey,
    required bool value,
  }) => _state.setFollowAudio(bookKey, value);

  Future<int> readDelayMs(String bookKey) async =>
      (await _state.delay(bookKey)).delayMs;

  /// 写调轴（毫秒）并盖戳（互联 LWW 用，与 [updatePositionMs] 同纪律）：值没变不重盖戳；
  /// 戳严格晚于已存戳（BUG-5610，见 [AudiobookStateStore.recordLocalDelay]）。
  Future<void> updateDelayMs({required String bookKey, required int ms}) =>
      _state.recordLocalDelay(bookKey, ms);

  /// 读调轴最后写入时刻（epoch 毫秒）；无记录返回 0。
  Future<int> readDelayUpdatedAtMs(String bookKey) async =>
      (await _state.delay(bookKey)).updatedAtMs;

  Future<double> readSpeed(String bookKey) async =>
      (await _state.playbackPrefs(bookKey)).speed;

  Future<void> updateSpeed({required String bookKey, required double speed}) =>
      _state.setSpeed(bookKey, speed);

  Future<double> readVolume(String bookKey) async =>
      (await _state.playbackPrefs(bookKey)).volume;

  Future<void> updateVolume({
    required String bookKey,
    required double volume,
  }) => _state.setVolume(bookKey, volume);

  // ── conversions ─────────────────────────────────────────────────

  static Audiobook _rowToAudiobook(AudiobookRow r) {
    final ab = Audiobook();
    ab.id = r.id;
    ab.bookKey = r.bookKey;
    ab.audioRoot = rootRegistry.tryResolveNullable(r.audioRoot);
    ab.storedAudioPaths = r.audioPathsJson;
    ab.storedAudioRoot = r.audioRoot;
    ab.audioPaths = switch (r.audioPathsJson) {
      final List<StoredPathElement> paths => rootRegistry.localPathsOrEmpty(
        paths,
      ),
      null => null,
    };
    ab.alignmentFormat = r.alignmentFormat;
    ab.alignmentPath = rootRegistry.tryResolveNullable(r.alignmentPath) ?? '';
    ab.healthKindRaw = r.healthKindRaw;
    ab.matchRatePct = r.matchRatePct;
    ab.healthMeasuredAt = r.healthMeasuredAt;
    ab.healthReason = r.healthReason;
    return ab;
  }

  // 这里曾有一个 `_audiobookToCompanion(Audiobook)`：把整个模型摊成每列都是
  // `Value(...)` 的 companion 去做整行覆盖。它随 `saveAudiobook` 一起删除——
  // 只要这个函数还在，就总有人凭空造模型再写全行，把没碰的列清空（BUG-1678）。
}

/// [AudiobookRepository._identityDeletionRows] 的删前快照。
final class _IdentityDeletionRows {
  const _IdentityDeletionRows({
    required this.identity,
    required this.srtRows,
    required this.registeredAudioPaths,
  });

  final AudiobookIdentity identity;

  /// 身份名下全部 `srt_books` 行（墓碑判据用）。
  final List<SrtBookRow> srtRows;

  /// 「同时删除本地文件」会删的各份登记清单（本机路径；null = 没登记）与该行是否带
  /// `audio_root`（清单来自目录扫描，一个不删）。
  final List<_RegisteredAudio> registeredAudioPaths;
}

/// 一行的登记清单：[paths] 本机路径（null = 没登记），[fromFolderScan] 行上带 `audio_root`。
typedef _RegisteredAudio = ({List<String>? paths, bool fromFolderScan});
