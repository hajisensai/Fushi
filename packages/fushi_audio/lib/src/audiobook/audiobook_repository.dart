import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'audiobook_health.dart';
import 'audiobook_model.dart';
import 'audiobook_local_files.dart';
import 'audiobook_position_rebase.dart';
import 'audiobook_storage.dart';

class AudiobookRepository {
  const AudiobookRepository(this._db);

  final FushiDatabase _db;

  /// 暴露底层数据库，供同库其它仓库（如 [SrtBookRepository]）在同一 app 流程内
  /// 复用同一连接（TODO-1288：EPUB-backed 有声书导入后补写配对 srt_books 行）。
  FushiDatabase get database => _db;

  // ── audiobook CRUD ──────────────────────────────────────────────

  Future<Audiobook?> findByBookKey(String bookKey) async {
    final row = await _db.getAudiobookByBookKey(bookKey);
    if (row == null) return null;
    return _rowToAudiobook(row);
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
    // 书从对端下载、落地键不同时删除墓碑写的是对端键（见 [deleteAudiobook]），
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
  /// 旧行不存在时也归零：bookKey 是 sanitize 后的书名，删书重导会拿到同一个 key，
  /// 而 preferences 不随书删除，上一世的进度会原样复活。
  Future<void> replaceAudio({
    required String bookKey,
    required List<String> audioPaths,
  }) async {
    await ensureAudiobook(bookKey);
    final AudiobookRow? before = await _db.getAudiobookByBookKey(bookKey);
    final bool audioChanged =
        before == null ||
        before.audioRoot != null ||
        !AudiobookStorage.sameAudioPathList(_audioPathsOf(before), audioPaths);
    // 只有断点所在文件及其之前的文件变了才归零（追加章节 / 断点之后的分段增删不丢
    // 进度，判据见 [audiobookPositionSurvivesAudioChange]）。旧行不存在 / 目录模式
    // 照旧归零：前者是上一世的残留进度，后者的文件列表没法逐个比。
    final bool resetPosition =
        audioChanged &&
        (before == null ||
            before.audioRoot != null ||
            !audiobookPositionSurvivesAudioChange(
              globalMs: await readPositionMs(bookKey),
              durationsMs: audiobookFileDurationsFromCues(
                await cuesForBook(bookKey),
              ),
              oldPaths: _audioPathsOf(before),
              newPaths: audioPaths,
            ));

    await _db.patchAudiobook(
      bookKey,
      AudiobooksCompanion(
        audioPathsJson: Value(jsonEncode(audioPaths)),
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

  static List<String> _audioPathsOf(AudiobookRow row) {
    final String? raw = row.audioPathsJson;
    if (raw == null) return const <String>[];
    return (jsonDecode(raw) as List<dynamic>).cast<String>();
  }

  /// [propagateDeletion]（默认 false）：true 时记一条 `audiobook` sync 删除墓碑，供同步
  /// 发布到远端标记、其他设备逐条确认后也删（对应删除弹窗「同步删除」）。false（含消费
  /// 远端删除标记路径）只删本机，绝不回写墓碑造成循环。app 层按 DeleteScope 传入。
  ///
  /// [deleteLocalFiles]（默认 false）：true 时连用户自己登记的原始音频文件一起删
  /// （[deleteAudiobookLocalFiles]，对应删除弹窗「同时删除本地文件」）。原件位置
  /// 在行上，必须删行**前**快照。返回逐条删除结果，调用方负责记日志并告诉用户
  /// 「N 个没删掉」——最常见的失败是这本正在播放、文件句柄被占用。
  ///
  /// 磁盘操作**全部**排在墓碑之后：DB 行是唯一真相源，删完行这本书对用户就已经
  /// 消失了；持久目录回收与原件删除都是删完再打扫的尾活，Windows 上会因句柄占用
  /// 抛 errno 32/145。把墓碑排在尾活后面，一次尾活失败就静默吞掉用户「从所有设备
  /// 删除」的意图（与 [SrtBookRepository.delete] 同一纪律）。
  Future<LocalFileDeleteReport> deleteAudiobook(
    String bookKey, {
    bool propagateDeletion = false,
    bool deleteLocalFiles = false,
  }) async {
    final Audiobook? before = deleteLocalFiles
        ? await findByBookKey(bookKey)
        : null;
    // 有声书与书共享 bookKey：书从对端下载、落地键不同时墓碑写对端键（别名表），
    // 否则推给 host（只按 bookKey 精确匹配）与对端消费都对不上（BUG-3443 同类）。
    final String syncTombstoneKey = propagateDeletion
        ? await _db.syncDeletionBookKeyOf(bookKey)
        : bookKey;
    // deleteAudiobookByBookKey 内部已先删 audioCues 再删 audiobooks。
    await _db.deleteAudiobookByBookKey(bookKey);
    if (propagateDeletion) {
      try {
        await _db.writeSyncDeletionTombstone(
          SyncTombstoneKind.audiobook.dbValue,
          syncTombstoneKey,
          DateTime.now().millisecondsSinceEpoch,
        );
      } catch (_) {
        // best-effort：记账失败不影响有声书已删。
      }
    }
    await AudiobookStorage.deletePersistDir(bookKey);
    if (before == null) return const LocalFileDeleteReport();
    return deleteAudiobookLocalFiles(before.audioPaths);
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

  // ── image pause ─────────────────────────────────────────────────

  /// 插图停留秒数的默认值（见 [AudiobookStateStore.defaultImagePauseSec]）。打开时从几秒
  /// 起见 `AudiobookPlayerController.imagePauseOnSec`。
  static const int defaultImagePauseSec =
      AudiobookStateStore.defaultImagePauseSec;

  Future<int> readImagePauseSec(String bookKey) async =>
      (await _state.playbackPrefs(bookKey)).imagePauseSec;

  Future<void> updateImagePauseSec({
    required String bookKey,
    required int sec,
  }) => _state.setImagePauseSec(bookKey, sec);

  // ── conversions ─────────────────────────────────────────────────

  static Audiobook _rowToAudiobook(AudiobookRow r) {
    final ab = Audiobook();
    ab.id = r.id;
    ab.bookKey = r.bookKey;
    ab.audioRoot = rootRegistry.tryResolveNullable(r.audioRoot);
    ab.audioPaths = r.audioPathsJson != null
        ? (jsonDecode(r.audioPathsJson!) as List).cast<String>()
        : null;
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
