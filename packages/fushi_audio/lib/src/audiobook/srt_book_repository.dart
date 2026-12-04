import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'audiobook_model.dart';
import 'audiobook_path_relocator.dart';
import 'audiobook_position_rebase.dart';
import 'audiobook_repository.dart';
import 'audiobook_local_files.dart';
import 'srt_book_model.dart';
import 'audiobook_storage.dart';
import 'audiobook_storage_reclaim.dart';
import 'remote_audio_binding.dart';
import '../parsers/srt_parser.dart';

/// [SrtBookRepository.delete] 的结果：删掉几行 + 用户原件的逐条删除结果。
///
/// 行数与原件结果分开：前者是「这条记录还在不在」（BUG-439 的计数判据），后者是
/// 「磁盘上少了什么、哪些没删掉」。把后者揉进 int 就等于把删除失败丢掉。
class SrtBookDeleteResult {
  const SrtBookDeleteResult({
    required this.deleted,
    this.localFiles = const LocalFileDeleteReport(),
  });

  /// 真的从 `srt_books` 删掉的行数（0 = uid 没匹配到）。
  final int deleted;

  /// 「同时删除本地文件」的逐条结果；没勾选时恒为空。
  final LocalFileDeleteReport localFiles;
}

/// [SrtBookRepository.relocateAudioPaths] 的结果。
sealed class SrtBookRelocateResult {
  const SrtBookRelocateResult();
}

/// 已改写（配对的 `audiobooks` 行一并改写）。
final class SrtBookRelocated extends SrtBookRelocateResult {
  const SrtBookRelocated();
}

/// 新文件数与原登记不等（或一个都没选），一行未写。[expected] 是拒绝所依据的
/// 原登记文件数——提示文案只用它，不在 UI 侧另取某一行的数。
final class SrtBookRelocateCountMismatch extends SrtBookRelocateResult {
  const SrtBookRelocateCountMismatch({required this.expected});

  final int expected;
}

/// 配对的两行原登记文件数本身就不一致（脏数据）：选多少个都满足不了「两行都相等」，
/// 一行未写。提示用户重新导入，而不是报一个永远选不对的数。
final class SrtBookRelocateRecordsConflict extends SrtBookRelocateResult {
  const SrtBookRelocateRecordsConflict({
    required this.srtBookCount,
    required this.audiobookCount,
  });

  final int srtBookCount;
  final int audiobookCount;
}

/// 独立字幕书（没有配对的有声书行）这次选的文件数与原登记不等，且调用方没有声明
/// 「数量变化是有意的」（`allowCountChange`），一行未写。独立字幕书的字幕时间轴按
/// 文件依次接排：合并 / 拆分后总时长不变才对得上，所以不拒绝，而是交给用户确认后
/// 带 `allowCountChange: true` 重来。[expected] 是原登记文件数。
final class SrtBookRelocateCountChanged extends SrtBookRelocateResult {
  const SrtBookRelocateCountChanged({required this.expected});

  final int expected;
}

/// uid 不存在。
final class SrtBookRelocateNotFound extends SrtBookRelocateResult {
  const SrtBookRelocateNotFound();
}

class SrtBookRepository {
  const SrtBookRepository(this._db);

  final FushiDatabase _db;

  /// 书架 / 媒体源列出用的全量读取：只读库，不碰文件系统。
  ///
  /// 断链自愈与「音频文件丢失」判定是 [healPaths]，由书架在后台跑（审计
  /// srt-listall-sync-stat-every-path：以前每次列书都先在调用方 isolate 上对两张表
  /// 每个路径同步 stat，书单越大、盘越慢，列书越卡）。
  Future<List<SrtBook>> listAll() async {
    final rows = await _db.getAllSrtBooks();
    return rows.map(_rowToModel).toList();
  }

  /// BUG-1575 第二步：自愈已经落在用户库里的坏路径，并给出书架要的断链结论。
  ///
  /// 合并导入曾把 `srt_books` 四列**逐列原样**插进本机库而不做路径 rebase，于是
  /// 跨包名迁移（hibiki -> fushi）后行里指着**旧**数据根。修好导入代码救不了已经
  /// 坏掉的库，只能在读取侧自愈。
  ///
  /// 为什么随书架读取跑，而不是「迁移导入完成后跑一次」或「启动时一次性修复」：
  /// 前者追不上已经迁移完（中转文件已删、完成标志已写）的设备；后者要多扛一个
  /// 「跑过了没」的 pref 状态，而且那个标志一旦为真，未来任何一次数据根变动都
  /// 不再自愈。随书架跑零额外状态、天然幂等，且用户看见症状的那一屏正好就是修复
  /// 发生的那一屏。
  ///
  /// **一次探盘、两处复用、不在调用方 isolate 上**：两张表的全部路径交给后台 isolate
  /// （[Isolate.run]）去重后各探一次，同一份结论既决定要不要修，也直接给出书架卡
  /// 「音频文件丢失」的 uid 集合（[AudiobookPathHealth.missingAudioUids]）——以前书架
  /// 为后者对同一批路径再探一遍。健康库**不构造 relocator、不扫目录、不解析数据根**；
  /// 有断链才解析数据根，再到后台 isolate 里跑 [AudiobookPathRelocator]。
  ///
  /// **两张表一起修**（反馈 XDtB1kYT0C）：EPUB 有声书的音频路径同时落在
  /// `audiobooks` 行与它配对的 `srtbook_epub_<bookKey>` 行里（同一批文件）。以前
  /// 只修后者，于是 Windows 备份合并到 Android、两行都指着带 `\` 的坏路径时，
  /// 配对 srt 行被这里修好、`audiobooks` 行仍坏——会话启动器
  /// （`AudiobookSessionLauncher._pickSource`）看 `audiobooks` 行解析不到音频，
  /// 退到配对 srt 行按 uid 身份起播：能出声，但 cue / 进度都挂在 bookKey 上，
  /// 于是字幕不跟、进度归零。同一份路径必须同一处、同一个 relocator 一起修，
  /// 两行才不会分叉。
  ///
  /// [audiobooksRoot] 默认惰性取 [AudiobookStorage.audiobooksRootDir]（只在真有
  /// 断链行时才解析）；解析失败（纯 Dart 单测、无 path_provider）降级为不修、仍给出
  /// 断链结论，**绝不让书架失败**。[exists] / [listEntries] 只给测试替身用，会被拷进
  /// 后台 isolate（不能捕获不可发送的对象）。
  Future<AudiobookPathHealth> healPaths({
    String? audiobooksRoot,
    bool Function(String path)? exists,
    List<String> Function(String root)? listEntries,
  }) async {
    final List<SrtBookRow> rows = await _db.getAllSrtBooks();
    final List<AudiobookRow> audiobookRows = await _db.getAllAudiobooks();
    final List<_PathRecord> records = <_PathRecord>[
      for (final SrtBookRow r in rows)
        _PathRecord(
          isSrtBook: true,
          key: r.uid,
          audioRoot: r.audioRoot,
          primaryPath: r.srtPath,
          coverPath: r.coverPath,
          audioPathsJson: r.audioPathsJson,
        ),
      for (final AudiobookRow r in audiobookRows)
        _PathRecord(
          isSrtBook: false,
          key: r.bookKey,
          audioRoot: r.audioRoot,
          primaryPath: r.alignmentPath,
          coverPath: null,
          audioPathsJson: r.audioPathsJson,
        ),
    ];
    if (records.isEmpty) return const AudiobookPathHealth.healthy();

    final Set<String> missing = await Isolate.run(
      () => _probeMissing(
        records,
        exists ?? AudiobookPathRelocator.defaultExists,
      ),
      debugName: 'audiobook-path-probe',
    );
    if (missing.isEmpty) return const AudiobookPathHealth.healthy();

    final List<_PathRecord> broken = <_PathRecord>[
      for (final _PathRecord r in records)
        if (r.allPaths().any(missing.contains)) r,
    ];
    List<_PathRepair> repairs = const <_PathRepair>[];
    String? root = audiobooksRoot;
    if (root == null) {
      try {
        root = await AudiobookStorage.audiobooksRootDir();
      } catch (e) {
        fushiDebugPrint(
          '[fushi-audio] srt path repair skipped (no documents root): $e',
        );
      }
    }
    if (root != null) {
      final String audiobooksRootPath = root;
      final ({List<_PathRepair> repairs, String stats}) planned =
          await Isolate.run(
            () => _planRepairs(
              broken,
              audiobooksRoot: audiobooksRootPath,
              exists: exists,
              listEntries: listEntries,
            ),
            debugName: 'audiobook-path-repair',
          );
      repairs = planned.repairs;
      if (planned.stats.isNotEmpty) {
        fushiDebugPrint(
          '[fushi-audio] srt path repair: rows=${repairs.length} '
          '${planned.stats} root=$root',
        );
      }
    }

    final Map<String, _PathRepair> repairedSrt = <String, _PathRepair>{};
    for (final _PathRepair fix in repairs) {
      final _PathRecord r = fix.record;
      if (r.isSrtBook) {
        repairedSrt[r.key] = fix;
        await _db.updateSrtBookPaths(
          r.key,
          audioRoot: fix.audioRoot,
          audioPathsJson: fix.audioPathsJson,
          srtPath: fix.primaryPath,
          coverPath: fix.coverPath,
        );
      } else {
        await _db.updateAudiobookPaths(
          r.key,
          audioRoot: fix.audioRoot,
          audioPathsJson: fix.audioPathsJson,
          alignmentPath: fix.primaryPath,
        );
      }
    }

    // 书架「音频文件丢失」：只看 files 模式（`audioPaths`），修完仍断的才算。修好的路径
    // 是 relocator 确认过存在的候选，所以按修后的列表查断链集合即可，不再探盘。
    final Set<String> missingAudioUids = <String>{
      for (final _PathRecord r in broken)
        if (r.isSrtBook &&
            r.audioPathsAfter(repairedSrt[r.key]).any(missing.contains))
          r.key,
    };
    return AudiobookPathHealth(
      rowsChanged: repairs.length,
      missingAudioUids: missingAudioUids,
    );
  }

  Future<SrtBook?> findByUid(String uid) async {
    final row = await _db.getSrtBookByUid(uid);
    if (row == null) return null;
    return _rowToModel(row);
  }

  /// [srtBookIsEpubPairedHalf] 的取库版本：查同 bookKey 的 `audiobooks` 行是否拥有
  /// 这条 srt 行（[AudiobookRowPairing.ownsPairedSrtBooks]）。单条判定（菜单、对话框、
  /// 重建正文闸门）走这里；批量判定的调用方自己一次取齐 `audiobooks` 行再调纯函数。
  Future<bool> isEpubPairedHalf({
    required String uid,
    required String bookKey,
  }) async {
    if (bookKey.isEmpty) return false;
    final AudiobookRow? owner = await _db.getAudiobookByBookKey(bookKey);
    return srtBookIsEpubPairedHalf(
      uid: uid,
      bookKey: bookKey,
      ownedByAudiobookRow: owner?.ownsPairedSrtBooks ?? false,
    );
  }

  /// [bookKey] 这本书现有的有声书半边（配对 srt 行）的 uid；没有时返回 null。
  ///
  /// 写配对行 / 换配对行音频的调用方按 bookKey 找它，**不**按
  /// [epubBackedSrtBookUid] 现算：互联下载的配对行沿用对端 uid（BUG-5830），现算的
  /// uid 查不到它，写入会另落第二行、换音频会漏掉它。先取出身在配对行一族里的行；
  /// 没有时，同 bookKey 被 `audiobooks` 行拥有的行也是它的半边（互联收包按 bookKey
  /// 找到本机既有行时沿用那行的 uid）。同类多行（历史撞号）取最早的一行，与互联
  /// 收包 `_existingSrtBookFor` 同口径。
  Future<String?> pairedHalfUidFor(String bookKey) async {
    if (bookKey.isEmpty) return null;
    final AudiobookRow? owner = await _db.getAudiobookByBookKey(bookKey);
    final bool owned = owner?.ownsPairedSrtBooks ?? false;
    final List<SrtBookRow> rows = await _db.getSrtBooksByBookKey(bookKey);
    for (final SrtBookRow row in rows) {
      if (srtBookIsEpubPairedHalf(
        uid: row.uid,
        bookKey: row.bookKey,
        ownedByAudiobookRow: false,
      )) {
        return row.uid;
      }
    }
    for (final SrtBookRow row in rows) {
      if (srtBookIsEpubPairedHalf(
        uid: row.uid,
        bookKey: row.bookKey,
        ownedByAudiobookRow: owned,
      )) {
        return row.uid;
      }
    }
    return null;
  }

  Future<SrtBook?> findByBookKey(String bookKey) async {
    final row = await _db.getSrtBookByBookKey(bookKey);
    if (row == null) return null;
    return _rowToModel(row);
  }

  /// TODO-1032：把一组用户选定的音频文件**复制导入**到 [uid] 的持久目录，并改写
  /// 该 SRT 书的 [SrtBook.audioPaths]（清空 [SrtBook.audioRoot]），三入口（书架
  /// 重新定位/书架导入音频/阅读器内导入）归一到此唯一写入路径，避免把 SRT 书的
  /// 音频误写进 Audiobooks 表（导致导入对话框查不到、显示空表单）。
  ///
  /// 行为与阅读器内 `_openSrtBookAudioPicker` 逐字节等价：
  /// - persist 目录 key 统一为 [uid]（`AudiobookStorage.ensurePersistDir(uid)`）；
  /// - 走 `AudiobookStorage.syncAudioFiles` 把持久目录同步成恰好这一组（整组替换
  ///   语义；已在目录里的源文件零拷贝保留，不会被自己的清理删掉，BUG-1678）；
  /// - 落库时 `audioPaths = 落地后的路径`、`audioRoot = null`。
  ///
  /// [uid] 必须命中既有 SRT 书，否则抛 [StateError]（调用方应已加载过该书）。
  /// [pickedPaths] 为空时直接返回（无副作用），调用方负责空选过滤/提示。
  /// [onProgress] 透传给 `persistFileWithProgress`，可用于进度 UI。
  /// 返回复制后落库的音频路径列表（顺序与 [pickedPaths] 一致）。
  ///
  /// [copy] 为 false 时是引用导入（`syncAudioFiles` 的 `copy: false`）：音频留在原处、
  /// 库里记原始绝对路径——服务端有声书库根重扫补音频用它。
  Future<List<String>> replaceAudio({
    required String uid,
    required List<String> pickedPaths,
    bool copy = true,
    void Function(int copied, int total)? onProgress,
  }) async {
    if (pickedPaths.isEmpty) return const <String>[];

    final SrtBook? book = await findByUid(uid);
    if (book == null) {
      throw StateError('replaceAudio: no SRT book for uid=$uid');
    }

    final Directory persistDir = await AudiobookStorage.ensurePersistDir(uid);
    final List<String> previousAudio = List<String>.from(
      book.audioPaths ?? const <String>[],
    );
    final String? previousRoot = book.audioRoot;
    // 持久目录音频的唯一写入原语（同步成恰好这一组，幂等、不会先删掉自己的源）。
    // 写库是它的 commit：新文件落位之后、旧文件删除之前跑，抛错则磁盘原样撤回
    // （BUG-4810）。行与播放进度同一个事务，不会落下「新音频 + 旧时间轴的进度」。
    final List<String> persisted = await AudiobookStorage.syncAudioFiles(
      persistDir,
      pickedPaths,
      copy: copy,
      onProgress: onProgress,
      commit: (List<String> landed) => _db.transaction(
        () => _commitReplacedAudio(
          book: book,
          previousAudio: previousAudio,
          previousRoot: previousRoot,
          persisted: landed,
        ),
      ),
    );

    // TODO-1032 PR2：愈合旧数据。PR1 把 SRT 书音频归一到 SrtBooks.audioPaths，但
    // 旧版书架「导入音频」曾对同一本 EPUB 配对 SRT 书落过一条 **Audiobooks** 脏行
    // （audioOnly 导入，无对齐字幕）。读取端 AudiobookSessionLauncher.resolve 先查
    // Audiobooks 再回退 SrtBooks，那条脏行存在时永远优先返回旧/错音频 → 用户在
    // SrtBooks 重新定位的正确音频被无视（「重新导入后音频不对」根因）。
    // 写入非空音频后删除这条脏行，让 resolve 落到 SrtBook 正确音频。排在换音频的
    // 事务之外：它要删脏行的持久目录，磁盘操作回滚不了。
    await _healDirtyAudiobookRow(bookKey: book.bookKey, keptAudio: persisted);

    return persisted;
  }

  /// [replaceAudio] 的写库段：行上的音频两列 + 作废与旧时间轴绑定的播放进度。
  Future<void> _commitReplacedAudio({
    required SrtBook book,
    required List<String> previousAudio,
    required String? previousRoot,
    required List<String> persisted,
  }) async {
    final String uid = book.uid;
    book.audioPaths = List<String>.from(persisted);
    book.audioRoot = null;
    await save(book);

    // BUG-1679：换了音频就作废与旧时间轴绑定的播放进度。SRT 书的进度 pref key 是
    // `audiobook_pos_<uid>`（与 AudiobookSessionLauncher._readPrefs 的 SRT 分支
    // 同源）。不归零则恢复 seek 落在新音频的随机处甚至 EOF——「音频不响」/
    // 「乱跳页」。音频集合没变（重复导入同一组）时不动进度；变了但断点所在文件及其
    // 之前的文件都没变（追加章节等）也不动（[audiobookPositionSurvivesAudioChange]，
    // 编码时长与控制器 / [saveCues] 同一条 [audiobookPositionDurationsMs]）。
    final bool audioChanged =
        previousRoot != null ||
        !AudiobookStorage.sameAudioPathList(previousAudio, persisted);
    if (audioChanged &&
        (previousRoot != null ||
            !await _positionSurvivesAudioChange(
              uid: uid,
              oldPaths: previousAudio,
              newPaths: persisted,
            ))) {
      await AudiobookRepository(
        _db,
      ).updatePositionMs(bookKey: uid, positionMs: 0);
    }
  }

  Future<bool> _positionSurvivesAudioChange({
    required String uid,
    required List<String> oldPaths,
    required List<String> newPaths,
  }) async {
    final RemoteAudioBinding? binding = await RemoteAudioBindingRepository(
      _db,
    ).get(uid);
    return audiobookPositionSurvivesAudioChange(
      globalMs: await AudiobookRepository(_db).readPositionMs(uid),
      durationsMs: audiobookPositionDurationsMs(
        await cuesFor(uid),
        remoteTrackDurationsMs: <int>[
          for (final RemoteAudioTrack t
              in binding?.tracks ?? const <RemoteAudioTrack>[])
            t.durationMs,
        ],
      ),
      oldPaths: oldPaths,
      newPaths: newPaths,
    );
  }

  /// TODO-1032 PR2：删除「旧版书架 audioOnly 导入误落的 Audiobook 脏行」，使读取端
  /// resolve 落到本次写入的 SrtBook 正确音频。
  ///
  /// 两个写入口都在写库提交后调：[replaceAudio]（换音频）与 [relocateAudioPaths]
  /// （书架「重新定位文件」）。[keptAudio] 是字幕书此刻登记的音频。
  ///
  /// 严守的隔离判据（绝不误删真 EPUB 有声书）：
  /// 1. 仅当字幕书真带音频（[keptAudio] 非空）才触发——否则会删出「两边都没音频」。
  /// 2. 仅对 **EPUB 配对 SRT 书**愈合：[bookKey] 非空（standalone 字幕书
  ///    bookKey 为空，从不落 Audiobook 行，天然豁免）。
  /// 3. **核心**：只删 **没有对齐字幕** 的 Audiobook 行（`alignmentPath` 空 **且**
  ///    `alignmentFormat` 空）。Audiobooks.alignmentPath / alignmentFormat 都是
  ///    NOT NULL 列：**真 EPUB 有声书**导入恒带对齐字幕（alignmentPath 指向真实
  ///    .srt/.smil 文件、alignmentFormat 为 'srt'/'lrc'/... 非空，见
  ///    AudiobookImportDialog `_doImport` 与 audiobook_alignment_service），v29
  ///    backfill 也只为这种带对齐的 audiobook 造同 bookKey 的 SrtBook 配对行；而
  ///    SRT 字幕书误落的脏行**没有对齐字幕**（对齐 cue 由 SrtBook 自身在 uid
  ///    命名空间持有，脏 Audiobook 行只带裸音频、对齐字段为空）。两者都可能共享
  ///    同一 bookKey 且都有「带音频的 SrtBook 配对行」，唯一可靠区分点就是
  ///    Audiobook 行**自身是否带对齐字幕**——带对齐 → 真有声书会话来源，绝不删。
  ///
  /// cue 隔离：[FushiDatabase.deleteAudiobookRowOnly] 删 audio_cues 按 **bookKey**
  /// （裸 EPUB key）；SrtBook 自己的 cue key 是 **uid**（`srtbook_epub_<bookKey>`，
  /// 见 [cuesFor] 用 `t.bookKey.equals(uid)`）——不同命名空间，删脏行 cue 天然不碰
  /// SrtBook cue。进度隔离：SrtBook 进度 pref key 为 `audiobook_pos_<uid>`，脏行
  /// 进度为 `audiobook_pos_<bookKey>`，这里只删表行+cue+persistDir，
  /// 不删 pref，且 key 本就不同——删脏行不连带丢 SrtBook 进度。
  ///
  /// 目录隔离：脏行的持久目录（按 bookKey 派生）平时随行一起删；但 [keptAudio] 里
  /// 只要有一个文件落在那个目录里（重新定位 / 引用导入时用户选的正是脏行目录里的
  /// 文件），整目录删除就会删掉字幕书刚登记的音频——这时只删行和脏 cue，目录留着。
  Future<void> _healDirtyAudiobookRow({
    required String bookKey,
    required List<String> keptAudio,
  }) async {
    if (keptAudio.isEmpty) return; // guard 1
    if (bookKey.isEmpty) return; // guard 2: standalone 字幕书无脏行

    final AudiobookRow? abRow = await _db.getAudiobookByBookKey(bookKey);
    if (abRow == null) return; // 无 Audiobook 行 → 无脏行可愈合
    // guard 3: 带对齐字幕 = 真 EPUB 有声书（含 v29 backfill 的配对来源），绝不删。
    // 判据只在 [AudiobookRowPairing.ownsPairedSrtBooks] 一处（删除级联同源）。
    if (abRow.ownsPairedSrtBooks) return;

    // 确证为 audioOnly 脏行：只撤这一行登记（连带 bookKey 命名空间下的脏 cue），
    // srt 行是真书、必须留下——所以这里**不能**走用户删除的
    // [AudiobookRepository.deleteAudiobook]（它连配对 srt 行一起删，BUG-5828）。
    await _db.deleteAudiobookRowOnly(bookKey);
    for (final String path in keptAudio) {
      // 字幕书登记的文件就在脏行目录里：目录不动。
      if (await AudiobookStorage.persistDirContains(bookKey, path)) return;
    }
    await AudiobookStorage.deletePersistDir(bookKey);
  }

  Future<void> save(SrtBook book) async {
    await _db.upsertSrtBook(
      SrtBooksCompanion(
        // Carry the primary key when known so insertOnConflictUpdate (which
        // resolves on the `id` PK, not the `uid` unique index) performs a real
        // in-place update instead of hitting the UNIQUE(uid) constraint. Callers
        // that don't load `id` (fresh inserts) leave it absent — unchanged.
        id: book.id != null ? Value(book.id!) : const Value.absent(),
        uid: Value(book.uid),
        title: Value(book.title),
        author: Value(book.author),
        audioRoot: Value(book.audioRoot),
        audioPathsJson: Value(
          book.audioPaths != null ? jsonEncode(book.audioPaths) : null,
        ),
        srtPath: Value(book.srtPath),
        coverPath: Value(book.coverPath),
        importedAt: Value(book.importedAt),
        bookKey: Value(book.bookKey),
      ),
    );
    // 删除传播：重新导入同 uid 的纯字幕书 → 清其 sync 删除墓碑，防「删了又加、墓碑
    // 还在」误判（范式仿 [AudiobookRepository.saveAudiobook] / 书 / 视频的插入清墓碑）。
    await _db.clearSyncDeletionTombstone(
      SyncTombstoneKind.srtbook.dbValue,
      book.uid,
    );
  }

  /// 局部更新一条 SRT 书：**只写显式传入的字段**，其余列原样不动，行不存在时
  /// 返回 false（调用方据此走整行创建）。
  ///
  /// BUG-1678：[save] 是整行覆盖（companion 除 id 外每列都是 `Value(...)`）。
  /// 「只改其中几列」的调用方凭空造一个 [SrtBook] 再 save，本次没设的列会被静默
  /// 清空。手抄一遍「把旧值搬过来」只是纪律——新增列照样漏抄；这里让「没传 =
  /// 不改」由类型表达，漏抄这件事从结构上不成立。
  ///
  /// 参数一律「null = 不改」。真要把某列清空是另一种意图，需要专门的入口，
  /// 不能与「没提供」混成一个值。
  Future<bool> patchByUid(
    String uid, {
    String? title,
    String? srtPath,
    String? bookKey,
    int? importedAt,
    String? author,
    String? coverPath,
    List<String>? audioPaths,
    String? audioRoot,
  }) async {
    final int affected = await _db.patchSrtBook(
      uid,
      SrtBooksCompanion(
        title: title == null ? const Value.absent() : Value(title),
        srtPath: srtPath == null ? const Value.absent() : Value(srtPath),
        bookKey: bookKey == null ? const Value.absent() : Value(bookKey),
        importedAt: importedAt == null
            ? const Value.absent()
            : Value(importedAt),
        author: author == null ? const Value.absent() : Value(author),
        coverPath: coverPath == null ? const Value.absent() : Value(coverPath),
        audioPathsJson: audioPaths == null
            ? const Value.absent()
            : Value(jsonEncode(audioPaths)),
        // 换新音频一律文件列表模式：legacy 目录模式的 audioRoot 必须同时清掉，
        // 否则读取端在 audioPaths 断链时会回退去扫早已作废的旧目录。
        audioRoot: audioPaths != null
            ? const Value<String?>(null)
            : (audioRoot == null
                  ? const Value.absent()
                  : Value<String?>(audioRoot)),
      ),
    );
    if (affected == 0) return false;
    await _db.clearSyncDeletionTombstone(
      SyncTombstoneKind.srtbook.dbValue,
      uid,
    );
    return true;
  }

  /// 把一条字幕书的文件列表模式音频清空（`audio_paths_json` 置 NULL），其余列不动。
  ///
  /// 这是 [patchByUid] 文档里说的「真要把某列清空」的专门入口：音频断链的书转成纯
  /// 字幕书（反馈 IHgBrvHizT）。目录模式的 `audio_root` 不在这里碰——断链判定只看
  /// 文件列表。行不存在返回 false。
  Future<bool> clearAudioPaths(String uid) async {
    final int affected = await _db.patchSrtBook(
      uid,
      const SrtBooksCompanion(audioPathsJson: Value<String?>(null)),
    );
    return affected > 0;
  }

  /// 书架「重新定位文件」的唯一写入口：把一条字幕书登记的音频文件**原样换到新位置**
  /// （同一批文件被用户挪走 / 换了盘符），不是换音频。
  ///
  /// 与 [replaceAudio] 的区别：重新定位不复制、不动播放进度（文件还是那几个，进度
  /// 指向的仍是同一段声音），所以不能套 [replaceAudio]——它会按「音频变了」判进度
  /// 去留，并把引用路径复制进持久目录。
  ///
  /// EPUB 有声书的配对行（`bookKey` 非空）的同一批路径还登记在 `audiobooks` 行上，
  /// 会话启动器（`AudiobookSessionLauncher._pickSource`）优先读那一行：只改 srt 行时，
  /// 旧路径全断 → 退到 srt 行按 uid 身份起播，cue / 进度都挂在 bookKey 上，于是字幕
  /// 不跟、进度归零；部分还在 → 按那一行的残缺列表起播，文件缺项、cue 错位。所以两行
  /// 在**同一个事务**里一起改。只改带对齐字幕的 `audiobooks` 行：没有对齐的是旧版
  /// 书架 audioOnly 误落的脏行，不该被救活——它还会挡住启动器读 srt 行，所以事务
  /// 提交后经 [_healDirtyAudiobookRow] 删掉（新文件在脏行目录里时保留目录）。
  ///
  /// 配对行要求新文件数与两行原登记的文件数都相等，否则拒绝
  /// （[SrtBookRelocateCountMismatch]，一行不写；两行原登记数互相就不等时是
  /// [SrtBookRelocateRecordsConflict]）：cue 的文件下标与断点的
  /// 毫秒数都按原来那几个文件排，数量变了就不是「同一批文件挪了位置」。独立字幕书
  /// 没有第二份登记，数量变化可能是用户有意合并 / 拆分：数量不等且没带
  /// [allowCountChange] 时返回 [SrtBookRelocateCountChanged] 让 UI 先确认，确认后带
  /// `allowCountChange: true` 再写（选几个写几个）。原来一个都没登记的不问。
  Future<SrtBookRelocateResult> relocateAudioPaths(
    String uid,
    List<String> newPaths, {
    bool allowCountChange = false,
  }) async {
    String bookKey = '';
    final SrtBookRelocateResult result = await _db.transaction(() async {
      final SrtBookRow? row = await _db.getSrtBookByUid(uid);
      if (row == null) return const SrtBookRelocateNotFound();
      bookKey = row.bookKey;
      final List<String> srtOld = _decodePaths(row.audioPathsJson);
      if (newPaths.isEmpty) {
        return SrtBookRelocateCountMismatch(expected: srtOld.length);
      }
      AudiobookRow? abRow;
      if (row.bookKey.isNotEmpty) {
        final AudiobookRow? candidate = await _db.getAudiobookByBookKey(
          row.bookKey,
        );
        if (candidate != null &&
            (candidate.alignmentPath.isNotEmpty ||
                candidate.alignmentFormat.isNotEmpty)) {
          abRow = candidate;
        }
        final List<String> abOld = abRow == null
            ? const <String>[]
            : _decodePaths(abRow.audioPathsJson);
        if (srtOld.isNotEmpty &&
            abOld.isNotEmpty &&
            srtOld.length != abOld.length) {
          return SrtBookRelocateRecordsConflict(
            srtBookCount: srtOld.length,
            audiobookCount: abOld.length,
          );
        }
        final List<String> registered = abOld.isNotEmpty ? abOld : srtOld;
        if (registered.isNotEmpty && registered.length != newPaths.length) {
          return SrtBookRelocateCountMismatch(expected: registered.length);
        }
      } else if (!allowCountChange &&
          srtOld.isNotEmpty &&
          srtOld.length != newPaths.length) {
        return SrtBookRelocateCountChanged(expected: srtOld.length);
      }
      final String json = jsonEncode(newPaths);
      await _db.patchSrtBook(
        uid,
        SrtBooksCompanion(
          audioPathsJson: Value(json),
          audioRoot: const Value<String?>(null),
        ),
      );
      if (abRow != null) {
        await _db.patchAudiobook(
          abRow.bookKey,
          AudiobooksCompanion(
            audioPathsJson: Value(json),
            audioRoot: const Value<String?>(null),
          ),
        );
      }
      return const SrtBookRelocated();
    });
    // 排在事务之外：要删脏行的持久目录，磁盘操作回滚不了（与 [replaceAudio] 同理）。
    if (result is SrtBookRelocated) {
      await _healDirtyAudiobookRow(bookKey: bookKey, keptAudio: newPaths);
    }
    return result;
  }

  static List<String> _decodePaths(String? json) {
    if (json == null || json.isEmpty) return const <String>[];
    try {
      final dynamic decoded = jsonDecode(json);
      if (decoded is! List) return const <String>[];
      return decoded.whereType<String>().toList();
    } on FormatException {
      return const <String>[];
    }
  }

  /// 收掉「删有声书时被漏下」的 EPUB 配对行（BUG-5828 的存量修复），返回删掉的行数。
  ///
  /// 修复前 `deleteAudiobook` 只删 `audiobooks` 半边，配对行留下来继续顶替书架上的
  /// 原书卡，音频指着已被删掉的持久目录。现在删除级联会连它一起删，这里只清存量。
  /// 幂等：清完之后再跑一遍什么都不删；不改 schema、不进书架读路径（app 启动后台跑）。
  /// 跑得比书架首次出图晚也不用另外通知：删行走 `deleteSrtBookByUid`，书架书单订阅的
  /// `watchSrtBookUids()` uid 集合随之变化、自动重读（BUG-793 的那条响应式来源）；
  /// 什么都没删就不写表，书架不重读。
  ///
  /// 一行要**同时**满足才算孤儿：
  /// 1. 没有同 bookKey 的 `audiobooks` 行；
  /// 2. 是配对行（[srtBookIsEpubPairedHalf]，此时只剩出身一条：uid 在配对行一族里，
  ///    含沿用对端 uid 的下载配对行）——独立字幕书永不命中；
  /// 3. 登记过音频，且每一条（`audioPaths` 与 `audioRoot`）都在
  ///    `persistDir(bookKey)` 里、都已不存在——那个目录只有删有声书会整个删掉。
  ///
  /// 判据刻意窄：「配对行自己持有音频、没有 `audiobooks` 行」是合法状态（脏行愈合
  /// [_healDirtyAudiobookRow] 的结果，会话启动器回退到它起播），它的音频要么在别处、
  /// 要么就在保留下来的同一目录里且存在。引用模式导入的有声书被删后，配对行指着用户
  /// 自己的文件（仍在），与愈合状态无法区分，不在这里收。
  Future<int> removeOrphanedPairedRows() async {
    final Set<String> audiobookKeys = <String>{
      for (final AudiobookRow r in await _db.getAllAudiobooks()) r.bookKey,
    };
    int removed = 0;
    for (final SrtBookRow row in await _db.getAllSrtBooks()) {
      if (audiobookKeys.contains(row.bookKey)) continue;
      if (!srtBookIsEpubPairedHalf(
        uid: row.uid,
        bookKey: row.bookKey,
        ownedByAudiobookRow: false,
      )) {
        continue;
      }
      if (!await _audioOnlyInDeletedPersistDir(row)) continue;
      // 探盘在事务外；删之前在事务里重读一次：期间若导入了这本书的有声书（建了
      // audiobooks 行 / 改了配对行的音频），这行就不再是孤儿。
      final int deleted = await _db.transaction(() async {
        if (await _db.getAudiobookByBookKey(row.bookKey) != null) return 0;
        final SrtBookRow? current = await _db.getSrtBookByUid(row.uid);
        if (current == null ||
            current.audioPathsJson != row.audioPathsJson ||
            current.audioRoot != row.audioRoot) {
          return 0;
        }
        return _db.deleteSrtBookByUid(row.uid);
      });
      if (deleted == 0) continue;
      removed += deleted;
      await AudiobookStorage.deletePersistDir(row.uid);
    }
    return removed;
  }

  /// [removeOrphanedPairedRows] 的判据 3：登记过音频，且全部在 `persistDir(bookKey)`
  /// 里、全部不存在。坏 JSON 当作没登记（不删）。
  static Future<bool> _audioOnlyInDeletedPersistDir(SrtBookRow row) async {
    final List<String> paths =
        _decodeAudioPaths(row.audioPathsJson) ?? const <String>[];
    final String? root = row.audioRoot;
    final bool hasRoot = root != null && root.isNotEmpty;
    if (paths.isEmpty && !hasRoot) return false;
    for (final String path in paths) {
      if (!await AudiobookStorage.persistDirContains(row.bookKey, path)) {
        return false;
      }
      if (await File(path).exists()) return false;
    }
    if (hasRoot) {
      if (!await AudiobookStorage.persistDirContains(row.bookKey, root)) {
        return false;
      }
      if (await Directory(root).exists()) return false;
    }
    return true;
  }

  /// Deletes the SRT book + its on-disk persist dir. [SrtBookDeleteResult
  /// .deleted] is the number of srt_books rows actually removed (0 when [uid]
  /// matched nothing) so callers can count only real deletions (BUG-439).
  ///
  /// [propagateDeletion]（默认 false）：true 时记一条 `srtbook` sync 删除墓碑，供同步
  /// 发布到远端标记、其他设备逐条确认后也删（对应删除弹窗「从所有设备删除」）。false
  /// （含消费远端删除标记的路径）只删本机，绝不回写墓碑造成传播循环。app 层按
  /// `DeleteScope` 传入——用 bool 而非 DeleteScope 是为了不让本包反向依赖 app 层，
  /// 与同包 [AudiobookRepository.deleteAudiobook] 同一范式。
  ///
  /// 墓碑**只对 standalone 行写**（该行 `bookKey` 为空）：这类纯字幕书无 EpubBooks 行，
  /// 跨设备身份就是 uid。srt-backed 行（`bookKey` 非空）的身份是 bookKey，它的墓碑由
  /// `ReaderFushiSource.deleteBook` 写成 `book` 种类——两者互斥，同一资产绝不会产生
  /// 两条墓碑、也就不会在对端弹出两条重复的删除确认。
  /// [deleteLocalFiles]（默认 false）：true 时连显式登记的原始音频文件一起删
  /// （[deleteAudiobookLocalFiles]，对应删除弹窗「同时删除本地文件」）。删除结果在
  /// [SrtBookDeleteResult.localFiles] 里逐条回传，调用方负责记日志并告诉用户。
  Future<SrtBookDeleteResult> delete(
    String uid, {
    bool propagateDeletion = false,
    bool deleteLocalFiles = false,
  }) async {
    // 身份判据与原件位置都要在删行前读（删完就查不到了）。
    final SrtBookRow? before = await _db.getSrtBookByUid(uid);
    final bool standalone =
        propagateDeletion && (before?.bookKey.isEmpty ?? false);
    final int deleted = await _db.deleteSrtBookByUid(uid);
    // 墓碑写在**任何**磁盘操作之前：DB 行是唯一真相源，此刻这本书对用户已经消失；
    // 持久化目录删除与原件删除都是删完再打扫的尾活，Windows 上可能因句柄占用抛
    // errno 32/145，且原件删除的解析阶段本身也会抛（权限拒绝 / 网络盘掉线）。若把
    // 墓碑排在它们后面，一次尾活失败就会静默吞掉用户「从所有设备删除」的意图
    // （同 TODO-1359 那类「尾活失败翻转结果」的坑）。
    if (deleted > 0 && standalone) {
      try {
        await _db.writeSyncDeletionTombstone(
          SyncTombstoneKind.srtbook.dbValue,
          uid,
          DateTime.now().millisecondsSinceEpoch,
        );
      } catch (_) {
        // best-effort：记账失败不影响字幕书已删。
      }
    }
    // 回收存储：哈希持久目录与这行登记的 app 内目录（互联下载的独立字幕书落在明文
    // 目录 `<root>/<uid 安全名>`，BUG-5831）。与删有声书同一步。
    await reclaimDeletedAudiobookStorage(
      _db,
      persistKeys: <String>[uid],
      recordedPaths: before == null
          ? const <String>[]
          : srtBookRowStoragePaths(before),
    );
    if (!deleteLocalFiles || before == null) {
      return SrtBookDeleteResult(deleted: deleted);
    }
    return SrtBookDeleteResult(
      deleted: deleted,
      localFiles: await deleteAudiobookLocalFiles(
        _decodeAudioPaths(before.audioPathsJson),
      ),
    );
  }

  /// 删行前快照原件列表用；坏 JSON 当作**没登记**。
  ///
  /// 这个返回值绝不能触发任何「换个办法猜文件在哪」的回落：一次 JSON 解码失败若
  /// 能把删除范围从「这几个登记过的文件」升级成别的什么，爆炸半径就由一个解析
  /// 意外决定。没登记 = 没有可删清单，见 `audiobook_local_files.dart`。
  static List<String>? _decodeAudioPaths(String? raw) {
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as List<dynamic>).cast<String>();
    } catch (_) {
      return null;
    }
  }

  Future<List<AudioCue>> cuesFor(String uid) async {
    final rows =
        await ((_db.select(_db.audioCues))
              ..where(
                (t) =>
                    t.bookKey.equals(uid) &
                    t.chapterHref.equals(SrtParser.defaultChapter),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.sentenceIndex)]))
            .get();
    return rows.map(AudioCue.fromRow).toList();
  }

  /// 整组替换字幕书 [uid] 的 cue；进度键 `audiobook_pos_<uid>` 按真实时间位置
  /// 换编码（BUG-3197，同 [AudiobookRepository.saveCues]；同一事务，BUG-3251）。
  Future<void> saveCues({required String uid, required List<AudioCue> cues}) =>
      _db.transaction(() async {
        final List<AudioCue> before = await cuesFor(uid);
        await _db.replaceCuesForBook(
          uid,
          cues.map(AudioCue.toCompanion).toList(),
        );
        // 流式书没挂字幕时，控制器按服务器音轨时长编码进度（同一条规则
        // [audiobookPositionDurationsMs]）；这里不按同一条换算，补字幕那一下就挪位。
        final RemoteAudioBinding? binding = await RemoteAudioBindingRepository(
          _db,
        ).get(uid);
        final List<int> remoteDurations = <int>[
          for (final RemoteAudioTrack t
              in binding?.tracks ?? const <RemoteAudioTrack>[])
            t.durationMs,
        ];
        await AudiobookRepository(_db).rebaseStoredPositionForCueChange(
          positionKey: uid,
          oldDurationsMs: audiobookPositionDurationsMs(
            before,
            remoteTrackDurationsMs: remoteDurations,
          ),
          newDurationsMs: audiobookPositionDurationsMs(
            cues,
            remoteTrackDurationsMs: remoteDurations,
          ),
        );
      });

  static SrtBook _rowToModel(SrtBookRow r) {
    final book = SrtBook();
    book.id = r.id;
    book.uid = r.uid;
    book.title = r.title;
    book.author = r.author;
    book.audioRoot = r.audioRoot;
    book.audioPaths = r.audioPathsJson != null
        ? parseUntrusted(
            'audio paths',
            jsonDecode(r.audioPathsJson!),
            (Object? j) => <String>[
              for (final Object? p in j! as List) p! as String,
            ],
          )
        : null;
    book.srtPath = r.srtPath;
    book.coverPath = r.coverPath;
    book.importedAt = r.importedAt;
    book.bookKey = r.bookKey;
    book.language = r.language;
    return book;
  }
}

/// [SrtBookRepository.healPaths] 的结论。
class AudiobookPathHealth {
  const AudiobookPathHealth({
    required this.rowsChanged,
    required this.missingAudioUids,
  });

  const AudiobookPathHealth.healthy()
    : rowsChanged = 0,
      missingAudioUids = const <String>{};

  /// 真改写了的行数（`srt_books` 与 `audiobooks` 合计）。
  final int rowsChanged;

  /// 自愈之后 files 模式音频（`audioPaths`）仍有断链的字幕书 uid——书架卡的
  /// 「音频文件丢失」错误态读它，build 里不探盘。
  final Set<String> missingAudioUids;
}

/// 一行（`srt_books` 或 `audiobooks`）里登记的路径，纯数据：要拷进后台 isolate。
final class _PathRecord {
  const _PathRecord({
    required this.isSrtBook,
    required this.key,
    required this.audioRoot,
    required this.primaryPath,
    required this.coverPath,
    required this.audioPathsJson,
  });

  /// true = `srt_books` 行（[key] 是 uid），false = `audiobooks` 行（[key] 是 bookKey）。
  final bool isSrtBook;
  final String key;
  final String? audioRoot;

  /// `srt_books.srt_path` / `audiobooks.alignment_path`。
  final String? primaryPath;

  /// 只有 `srt_books` 有封面列。
  final String? coverPath;
  final String? audioPathsJson;

  /// `audio_paths_json` 解出的文件列表；空值 / 坏值为空表（坏值不中断整批）。
  List<String> audioPaths() => SrtBookRepository._decodePaths(audioPathsJson);

  /// [repair] 落库之后这一行的文件列表（没改写音频列时就是原列表）。
  List<String> audioPathsAfter(_PathRepair? repair) {
    final String? fixed = repair?.audioPathsJson;
    return fixed == null ? audioPaths() : SrtBookRepository._decodePaths(fixed);
  }

  /// 这一行要探的全部非空路径。
  Iterable<String> allPaths() sync* {
    for (final String? path in <String?>[audioRoot, primaryPath, coverPath]) {
      if (path != null && path.isNotEmpty) yield path;
    }
    for (final String path in audioPaths()) {
      if (path.isNotEmpty) yield path;
    }
  }
}

/// 一行的改写：字段为 null = 保持原值。
final class _PathRepair {
  const _PathRepair(
    this.record, {
    required this.audioRoot,
    required this.primaryPath,
    required this.coverPath,
    required this.audioPathsJson,
  });

  final _PathRecord record;
  final String? audioRoot;
  final String? primaryPath;
  final String? coverPath;
  final String? audioPathsJson;
}

/// 后台 isolate：两张表的路径去重后各探一次，返回不存在的那些。
Set<String> _probeMissing(
  List<_PathRecord> records,
  bool Function(String path) exists,
) {
  final Set<String> seen = <String>{};
  final Set<String> missing = <String>{};
  for (final _PathRecord r in records) {
    for (final String path in r.allPaths()) {
      if (seen.add(path) && !exists(path)) missing.add(path);
    }
  }
  return missing;
}

/// 后台 isolate：对有断链的行跑 [AudiobookPathRelocator]，返回要改写的行与统计。
({List<_PathRepair> repairs, String stats}) _planRepairs(
  List<_PathRecord> broken, {
  required String audiobooksRoot,
  required bool Function(String path)? exists,
  required List<String> Function(String root)? listEntries,
}) {
  final AudiobookPathRelocator relocator = AudiobookPathRelocator(
    audiobooksRoot: audiobooksRoot,
    exists: exists,
    listEntries: listEntries,
  );
  String? relocate(String? path) =>
      path == null ? null : relocator.relocate(path);
  final List<_PathRepair> repairs = <_PathRepair>[];
  for (final _PathRecord r in broken) {
    final String? audioRoot = relocate(r.audioRoot);
    final String? primary = relocate(r.primaryPath);
    final String? cover = relocate(r.coverPath);
    String? audioPathsJson;
    final List<String> paths = r.audioPaths();
    if (paths.isNotEmpty) {
      bool changed = false;
      final List<String> out = <String>[
        for (final String path in paths) relocator.relocate(path) ?? path,
      ];
      for (int i = 0; i < out.length; i++) {
        if (out[i] != paths[i]) changed = true;
      }
      if (changed) audioPathsJson = jsonEncode(out);
    }
    if (audioRoot == null &&
        primary == null &&
        cover == null &&
        audioPathsJson == null) {
      continue;
    }
    repairs.add(
      _PathRepair(
        r,
        audioRoot: audioRoot,
        primaryPath: primary,
        coverPath: cover,
        audioPathsJson: audioPathsJson,
      ),
    );
  }
  return (
    repairs: repairs,
    stats: relocator.stats.isEmpty ? '' : '${relocator.stats}',
  );
}
