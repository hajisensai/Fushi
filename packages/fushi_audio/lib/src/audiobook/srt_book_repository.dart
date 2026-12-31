import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'audio_file_sort.dart';
import 'audiobook_model.dart';
import 'audiobook_position_rebase.dart';
import 'audiobook_repository.dart';
import 'audiobook_local_files.dart';
import 'legacy_audio_root_repair.dart' show materializeLegacyAudioRoots;
import 'srt_book_model.dart';
import 'audiobook_storage.dart';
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

/// 已改写（配对的 `audiobooks` 行一并改写）。[audioPaths] 是实际写下的顺序
/// （[alignRelocatedAudioPaths]：按文件名留在原来的位置上）。
final class SrtBookRelocated extends SrtBookRelocateResult {
  const SrtBookRelocated({required this.audioPaths});

  final List<String> audioPaths;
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

/// 删除这条 `srt_books` 行时该不该写 `srtbook` 种类的同步删除墓碑：身份是独立字幕书、
/// 且没有正文书。有正文书的行（EPUB / 漫画有声书的配对行，BUG-4197 带生成正文的独立
/// 字幕书）随正文书的 `book` 墓碑走——写墓碑（[SrtBookRepository.delete]）与收集在库条目
/// （同步编排器的删除候选）同一条判据，同一资产不会在对端弹两条确认。
bool ownsSrtbookTombstone(SrtBookRow row) =>
    row.bookKey.isEmpty &&
    row.audiobookId == audiobookIdForStandaloneSrt(row.uid);

class SrtBookRepository {
  const SrtBookRepository(this._db);

  final FushiDatabase _db;

  /// 书架 / 媒体源列出用的全量读取：只读库，不碰文件系统。
  ///
  /// 「音频文件丢失」判定是 [probeMissingAudioUids]，由书架在后台跑（审计
  /// srt-listall-sync-stat-every-path：列书不得在调用方 isolate 上对每个路径同步 stat）。
  Future<List<SrtBook>> listAll() async {
    final rows = await _db.getAllSrtBooks();
    return rows.map(rowToModel).toList();
  }

  /// 书架字幕书卡「音频文件丢失」的断链 uid 集合（gap-novelmisc-2）。
  ///
  /// 只看 files 模式（`audio_paths_json`），与 [SrtBook.audioPaths] /
  /// `SrtBookMissingAudio.hasMissingAudio` 同一口径：库里的路径元素先在本 isolate 按根
  /// 解析成本机路径（读不出 / 本机解析不了的元素是空串，按断链算），探盘整批交给后台
  /// isolate，每本书遇到第一个断链文件就停——书架 build 只查这份集合，不逐卡同步探盘。
  ///
  /// 路径是「根 + 相对路径」（v183），换数据根不再遗弃库里的路径，所以这里不改写
  /// 已登记的路径；以前读时倒推旧数据根的自愈（relocator）已随逻辑路径删除。
  ///
  /// 唯一的写是开头的旧目录模式落表（[materializeLegacyAudioRoots]，幂等、条件写）：
  /// 启动时也跑一次，这里兜住启动时目录还不在（外接盘后插上）的行——落成表的行与其它
  /// 行一样参加断链判定，书架才看得到「这一格的文件丢了」。
  /// [exists] 只给测试替身用，会被拷进后台 isolate（不能捕获不可发送的对象）。
  Future<Set<String>> probeMissingAudioUids({
    bool Function(String path)? exists,
  }) async {
    await materializeLegacyAudioRoots(_db);
    final List<SrtBookRow> rows = await _db.getAllSrtBooks();
    final List<({String uid, List<String> paths})> books =
        <({String uid, List<String> paths})>[
          for (final SrtBookRow r in rows)
            if (r.audioPathsJson case final List<StoredPathElement> paths
                when paths.isNotEmpty)
              (uid: r.uid, paths: rootRegistry.localPathsOrEmpty(paths)),
        ];
    if (books.isEmpty) return const <String>{};
    final bool Function(String path) probe = exists ?? _fileExists;
    return runIsolateWithRoots(
      () => _probeMissingAudio(books, probe),
      debugName: 'audiobook-path-probe',
    );
  }

  Future<SrtBook?> findByUid(String uid) async {
    final row = await _db.getSrtBookByUid(uid);
    if (row == null) return null;
    return rowToModel(row);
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
  ///
  /// [keepInPlace] 里的源文件无论 [copy] 与否都留在原处（追加音频时原来的那几个）。
  Future<List<String>> replaceAudio({
    required String uid,
    required List<String> pickedPaths,
    bool copy = true,
    Set<String> keepInPlace = const <String>{},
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
      contentSink: ManagedLedgerContentSink(_db),
      persistDir,
      pickedPaths,
      copy: copy,
      keepInPlace: keepInPlace,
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
    // 只写音频两列（[patchByUid] 换音频时连带清 `audio_root`）：整行 [save] 会让字幕 /
    // 封面路径经本机路径绕一圈，本机解析不了的被抹掉（BUG-5812）。
    final List<StoredPath> stored = <StoredPath>[
      for (final String path in persisted) rootRegistry.toStored(path),
    ];
    if (!await patchByUid(uid, audioPaths: stored)) {
      throw StateError('replaceAudio: SRT book uid=$uid vanished mid-import');
    }
    final SrtBookRow? row = await _db.getSrtBookByUid(uid);
    if (row != null) {
      await _mirrorAudioToAudiobook(
        row,
        audioPathsJson: Value<List<StoredPathElement>?>(stored),
        audioRoot: const Value<StoredPath?>(null),
      );
    }

    // BUG-1679：换了音频就作废与旧时间轴绑定的播放进度。进度是 `audiobook_progress` 里
    // 这本书命名空间 [stateKeyOf] 那一行（与会话启动器同源）。不归零则恢复 seek 落在新
    // 音频的随机处甚至 EOF——「音频不响」/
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
      ).updatePositionMs(bookKey: await stateKeyOf(uid), positionMs: 0);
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
      globalMs: await AudiobookRepository(
        _db,
      ).readPositionMs(await stateKeyOf(uid)),
      durationsMs: audiobookPositionDurationsOf(
        await _fileDurationsOf(uid),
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

  /// [uid] 这本书 cue 与播放状态的命名空间（身份的 `progress_key`，见
  /// [AudiobookSessionRecord.stateKey]）：独立字幕书是 uid，EPUB / 漫画有声书的配对行是
  /// 正文 bookKey。行不存在或还没绑定身份时按 uid。
  Future<String> stateKeyOf(String uid) async {
    final SrtBookRow? row = await _db.getSrtBookByUid(uid);
    if (row == null || row.audiobookId.isEmpty) return uid;
    final AudiobookIdentityRow? identity = await (_db.select(
      _db.audiobookIdentities,
    )..where((t) => t.audiobookId.equals(row.audiobookId))).getSingleOrNull();
    return identity?.progressKey ?? uid;
  }

  /// [row] 是不是 EPUB / 漫画有声书的配对行（身份绑定在正文书上）。
  static bool _isBookBound(SrtBookRow row) =>
      bookKeyOfAudiobookId(row.audiobookId) != null;

  /// 配对行登记的音频是同一本有声书的第二份登记：改了它，同一身份的 `audiobooks` 行
  /// 一起改成同一组（同一事务里调）。会话按身份取 `audiobooks` 行的音频，只改配对行
  /// 等于没改——v182 用「写完删掉不带对齐的 audioOnly 脏行」绕过这一点，删行会连带删掉
  /// 正文 bookKey 命名空间里的 cue，v183 两份登记一起写，不删任何行。
  Future<void> _mirrorAudioToAudiobook(
    SrtBookRow row, {
    required Value<List<StoredPathElement>?> audioPathsJson,
    required Value<StoredPath?> audioRoot,
  }) async {
    if (!_isBookBound(row)) return;
    await (_db.update(
      _db.audiobooks,
    )..where((t) => t.audiobookId.equalsIndexedKey(row.audiobookId))).write(
      AudiobooksCompanion(audioPathsJson: audioPathsJson, audioRoot: audioRoot),
    );
  }

  /// 建一条字幕书（或按 uid 整行覆盖）：只给**新建**的书用——模型里的路径是调用方刚落盘
  /// 的本机路径。已有的书改几列走 [patchByUid] / [setAuthor]：读出的模型里，本机解析
  /// 不了的路径是空串（`localPathOrEmpty` 口径），整行写回会把它们抹掉。
  Future<void> save(SrtBook book) async {
    final List<StoredPathElement>? storedAudio = book.audioPaths == null
        ? null
        : rootRegistry.toStoredAll(book.audioPaths!);
    final StoredPath? storedRoot = rootRegistry.toStoredNullable(
      book.audioRoot,
    );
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
        audioRoot: Value<StoredPath?>(storedRoot),
        audioPathsJson: Value<List<StoredPathElement>?>(storedAudio),
        srtPath: Value(rootRegistry.toStoredNullable(book.srtPath)),
        coverPath: Value(rootRegistry.toStoredNullable(book.coverPath)),
        importedAt: Value(book.importedAt),
        bookKey: Value(book.bookKey),
        // 导入时定的正文语言（BUG-6354）；以前这一列只有卡菜单手动写，建书时整行写入
        // 把它漏了。
        language: Value(book.language),
      ),
    );
    // 内存模型跟着库：之后按「同一组音频」比对（关提示、暂存）看的是库内形态。
    book
      ..storedAudioPaths = storedAudio
      ..storedAudioRoot = storedRoot;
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
    StoredPath? srtPath,
    String? bookKey,
    int? importedAt,
    String? author,
    StoredPath? coverPath,
    List<StoredPathElement>? audioPaths,
    StoredPath? audioRoot,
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
        coverPath: coverPath == null
            ? const Value.absent()
            : Value<StoredPath?>(coverPath),
        audioPathsJson: audioPaths == null
            ? const Value.absent()
            : Value<List<StoredPathElement>?>(audioPaths),
        // 换新音频一律文件列表模式：legacy 目录模式的 audioRoot 必须同时清掉，
        // 否则读取端在 audioPaths 断链时会回退去扫早已作废的旧目录。
        audioRoot: audioPaths != null
            ? const Value<StoredPath?>(null)
            : (audioRoot == null
                  ? const Value.absent()
                  : Value<StoredPath?>(audioRoot)),
      ),
    );
    if (affected == 0) return false;
    await _db.clearSyncDeletionTombstone(
      SyncTombstoneKind.srtbook.dbValue,
      uid,
    );
    return true;
  }

  /// 只改作者（null = 清空），其余列不动。行不存在返回 false。
  Future<bool> setAuthor(String uid, String? author) async {
    final int affected = await _db.patchSrtBook(
      uid,
      SrtBooksCompanion(author: Value<String?>(author)),
    );
    return affected > 0;
  }

  /// [dismissed] 为 true：记下「对行上**当前这组**音频路径不再提示缺失」（存库里原来的
  /// [StoredPath]，不经本机路径绕一圈——本机解析不了的路径照样记得住）；false 是撤销（恢复
  /// 提示）。返回记下的那组路径（撤销时空列表）；行不存在、或要关提示但行上没有文件列表
  /// 音频时返回 null，一行不写。
  Future<List<StoredPathElement>?> setAudioMissingDismissed(
    String uid, {
    required bool dismissed,
  }) => _db.transaction(() async {
    final SrtBookRow? row = await _db.getSrtBookByUid(uid);
    if (row == null) return null;
    final List<StoredPathElement>? paths = dismissed
        ? row.audioPathsJson
        : null;
    if (dismissed && (paths == null || paths.isEmpty)) return null;
    await _db.patchSrtBook(
      uid,
      SrtBooksCompanion(
        audioMissingDismissedPathsJson: Value<List<StoredPathElement>?>(paths),
      ),
    );
    return paths ?? const <StoredPathElement>[];
  });

  /// 转成纯字幕书：把行上的文件列表音频挪进 `detached_audio_paths_json` 暂存并清空
  /// `audio_paths_json`，同一条 UPDATE 完成（不会出现「清了音频、暂存没写上」的半截）。
  /// 返回暂存下来的路径（库里原来的 [StoredPath]）；行不存在或没有文件列表音频时返回
  /// null，一行不写。
  ///
  /// `audio_root` 不动：旧目录模式行落表后它是「清单来自目录扫描」的标记（删除本地文件
  /// 据此一个不删），恢复后必须还在。落表（[materializeLegacyAudioRoots]）认得有暂存的
  /// 行，不会按目录把音频填回来——「转成纯字幕书」不会在下次启动被悄悄撤销。
  Future<List<StoredPathElement>?> detachAudio(String uid) =>
      _db.transaction(() async {
        final SrtBookRow? row = await _db.getSrtBookByUid(uid);
        if (row == null) return null;
        final List<StoredPathElement> paths =
            row.audioPathsJson ?? const <StoredPathElement>[];
        if (paths.isEmpty) return null;
        await _db.patchSrtBook(
          uid,
          SrtBooksCompanion(
            audioPathsJson: const Value<List<StoredPathElement>?>(null),
            detachedAudioPathsJson: Value<List<StoredPathElement>?>(paths),
          ),
        );
        await _mirrorAudioToAudiobook(
          row,
          audioPathsJson: const Value<List<StoredPathElement>?>(null),
          audioRoot: const Value<StoredPath?>.absent(),
        );
        return paths;
      });

  /// 撤销 [detachAudio]：暂存的路径写回文件列表音频，清暂存。行不存在、没有暂存、或行上
  /// 已经又有了音频（重新导入 / 重新定位）时返回 null，一行不写。`audio_root` 原样留着
  /// （[detachAudio] 没动它）：旧目录模式行的「清单来自目录扫描」标记跟着回来。
  Future<List<StoredPathElement>?> restoreDetachedAudio(String uid) =>
      _db.transaction(() async {
        final SrtBookRow? row = await _db.getSrtBookByUid(uid);
        if (row == null) return null;
        if ((row.audioPathsJson ?? const <StoredPathElement>[]).isNotEmpty) {
          return null;
        }
        final List<StoredPathElement> paths =
            row.detachedAudioPathsJson ?? const <StoredPathElement>[];
        if (paths.isEmpty) return null;
        await _db.patchSrtBook(
          uid,
          SrtBooksCompanion(
            audioPathsJson: Value<List<StoredPathElement>?>(paths),
            detachedAudioPathsJson: const Value<List<StoredPathElement>?>(null),
          ),
        );
        await _mirrorAudioToAudiobook(
          row,
          audioPathsJson: Value<List<StoredPathElement>?>(paths),
          audioRoot: const Value<StoredPath?>.absent(),
        );
        return paths;
      });

  /// 书架「重新定位文件」的唯一写入口：把一条字幕书登记的音频文件**原样换到新位置**
  /// （同一批文件被用户挪走 / 换了盘符），不是换音频。
  ///
  /// 与 [replaceAudio] 的区别：重新定位不复制、不动播放进度（文件还是那几个，进度
  /// 指向的仍是同一段声音），所以不能套 [replaceAudio]——它会按「音频变了」判进度
  /// 去留，并把引用路径复制进持久目录。
  ///
  /// EPUB / 漫画有声书的配对行（身份绑定在正文书上）的同一批路径还登记在同一身份的
  /// `audiobooks` 行上，会话按身份读那一行：只改 srt 行等于没改。所以两行在**同一个
  /// 事务**里一起改（[_mirrorAudioToAudiobook]）。
  ///
  /// 配对行要求新文件数与两行原登记的文件数都相等，否则拒绝
  /// （[SrtBookRelocateCountMismatch]，一行不写；两行原登记数互相就不等时是
  /// [SrtBookRelocateRecordsConflict]）：cue 的文件下标与断点的
  /// 毫秒数都按原来那几个文件排，数量变了就不是「同一批文件挪了位置」。独立字幕书
  /// 没有第二份登记，数量变化可能是用户有意合并 / 拆分：数量不等且没带
  /// [allowCountChange] 时返回 [SrtBookRelocateCountChanged] 让 UI 先确认，确认后带
  /// `allowCountChange: true` 再写（选几个写几个）。原来一个都没登记的不问。
  ///
  /// 写下的顺序是 [alignRelocatedAudioPaths]（BUG-6020）：同名文件回到它原来的下标上，
  /// 对不上名字的槽位才按名字顺序补——cue 的 `audioFileIndex` 与断点都按原来的位置算，
  /// 重选时按名字重排会把自定义顺序的书整本打乱。原登记按库里的 [StoredPath] 取名
  /// （[storedPathNamingText]），本机解析不了（文件挪走 / 来源根没了，正是要重新定位的
  /// 时候）也认得出名字。界面先用 [relocationOrder] 拿同一个顺序给用户看。
  Future<SrtBookRelocateResult> relocateAudioPaths(
    String uid,
    List<String> newPaths, {
    bool allowCountChange = false,
  }) async {
    return _db.transaction(() async {
      final SrtBookRow? row = await _db.getSrtBookByUid(uid);
      if (row == null) return const SrtBookRelocateNotFound();
      final List<StoredPathElement> srtOld =
          row.audioPathsJson ?? const <StoredPathElement>[];
      if (newPaths.isEmpty) {
        return SrtBookRelocateCountMismatch(expected: srtOld.length);
      }
      if (_isBookBound(row)) {
        final List<StoredPathElement> abOld = await _pairedAudiobookPaths(row);
        if (srtOld.isNotEmpty &&
            abOld.isNotEmpty &&
            srtOld.length != abOld.length) {
          return SrtBookRelocateRecordsConflict(
            srtBookCount: srtOld.length,
            audiobookCount: abOld.length,
          );
        }
        final List<StoredPathElement> registered = abOld.isNotEmpty
            ? abOld
            : srtOld;
        if (registered.isNotEmpty && registered.length != newPaths.length) {
          return SrtBookRelocateCountMismatch(expected: registered.length);
        }
      } else if (!allowCountChange &&
          srtOld.isNotEmpty &&
          srtOld.length != newPaths.length) {
        return SrtBookRelocateCountChanged(expected: srtOld.length);
      }
      final List<String> ordered = await _relocationOrderFor(row, newPaths);
      final List<StoredPath> stored = <StoredPath>[
        for (final String path in ordered) rootRegistry.toStored(path),
      ];
      await _db.patchSrtBook(
        uid,
        SrtBooksCompanion(
          audioPathsJson: Value<List<StoredPathElement>?>(stored),
          audioRoot: const Value<StoredPath?>(null),
        ),
      );
      await _mirrorAudioToAudiobook(
        row,
        audioPathsJson: Value<List<StoredPathElement>?>(stored),
        audioRoot: const Value<StoredPath?>(null),
      );
      return SrtBookRelocated(audioPaths: ordered);
    });
  }

  /// [relocateAudioPaths] 会按什么顺序写下 [picked]：同一份原登记、同一个
  /// [alignRelocatedAudioPaths]，供界面在写库前把顺序给用户看。uid 不存在时按名字顺序
  /// （[orderAudiobookFiles]）。
  Future<List<String>> relocationOrder(String uid, List<String> picked) async {
    final SrtBookRow? row = await _db.getSrtBookByUid(uid);
    if (row == null) return orderAudiobookFiles(picked);
    return _relocationOrderFor(row, picked);
  }

  /// 重新定位保位置所依据的原登记：配对行（会话按身份读它）优先，否则字幕书行。
  Future<List<String>> _relocationOrderFor(
    SrtBookRow row,
    List<String> picked,
  ) async {
    final List<StoredPathElement> abOld = _isBookBound(row)
        ? await _pairedAudiobookPaths(row)
        : const <StoredPathElement>[];
    final List<StoredPathElement> registered = abOld.isNotEmpty
        ? abOld
        : (row.audioPathsJson ?? const <StoredPathElement>[]);
    return alignRelocatedAudioPaths(
      registered: <String>[
        for (final StoredPathElement e in registered) storedPathNamingText(e),
      ],
      picked: picked,
    );
  }

  /// 同一身份的 `audiobooks` 行登记的音频（没有该行 / 没登记时空表）。
  Future<List<StoredPathElement>> _pairedAudiobookPaths(SrtBookRow row) async {
    final AudiobookRow? abRow =
        await (_db.select(_db.audiobooks)
              ..where((t) => t.audiobookId.equalsIndexedKey(row.audiobookId)))
            .getSingleOrNull();
    return abRow?.audioPathsJson ?? const <StoredPathElement>[];
  }

  /// Deletes the SRT book + its on-disk persist dir. [SrtBookDeleteResult
  /// .deleted] is the number of srt_books rows actually removed (0 when [uid]
  /// matched nothing) so callers can count only real deletions (BUG-439).
  ///
  /// [propagateDeletion]（默认 false）：true 时记一条 `srtbook` sync 删除墓碑，供同步
  /// 发布到远端标记、其他设备逐条确认后也删（对应删除弹窗「从所有设备删除」）。false
  /// （含消费远端删除标记的路径）只删本机，绝不回写墓碑造成传播循环。app 层按
  /// `DeleteScope` 传入——用 bool 而非 DeleteScope 是为了不让本包反向依赖 app 层，
  /// 与同包 [AudiobookRepository.deleteAudiobookIdentity] 同一范式。
  ///
  /// 墓碑只对 [ownsSrtbookTombstone] 的行写（独立字幕书、且没有正文书）：这类纯字幕书
  /// 无 EpubBooks 行，跨设备身份就是 uid。有正文书的（配对行、BUG-4197 带生成正文的独立
  /// 字幕书）随正文书走，墓碑由 `ReaderFushiSource.deleteBook` 写成 `book` 种类——两者
  /// 互斥，同一资产绝不会产生两条墓碑、也就不会在对端弹出两条重复的删除确认。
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
        propagateDeletion && before != null && ownsSrtbookTombstone(before);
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
    // 持久目录是这一行的受管文件（按 uid 派生登记，BUG-5825）：删行触发器已释放引用，
    // 由唯一回收器 `ManagedFileKeeper` 删，这里不碰。
    if (!deleteLocalFiles || before == null) {
      return SrtBookDeleteResult(deleted: deleted);
    }
    await _db.flushCommitsToDisk();
    return SrtBookDeleteResult(
      deleted: deleted,
      localFiles: await deleteAudiobookLocalFiles(
        // 本机解析不了的登记路径是空串，删除清单直接跳过（删不了不在本机的文件）。
        switch (before.audioPathsJson) {
          final List<StoredPathElement> paths => rootRegistry.localPathsOrEmpty(
            paths,
          ),
          null => null,
        },
        fromFolderScan: before.audioRoot != null,
      ),
    );
  }

  /// [uid] 这本书的 cue（命名空间 [stateKeyOf]）。独立字幕书的 cue 全挂在
  /// [SrtParser.defaultChapter] 下（扁平）；EPUB / 漫画有声书的配对行取正文 bookKey 下的
  /// 全部 cue（与会话启动器同一份）。
  Future<List<AudioCue>> cuesFor(String uid) async {
    final String key = await stateKeyOf(uid);
    if (key != uid) return AudiobookRepository(_db).cuesForBook(key);
    return AudiobookRepository(
      _db,
    ).cuesForChapter(bookKey: uid, chapterHref: SrtParser.defaultChapter);
  }

  /// [cuesFor] 那组 cue 推出的各文件时长（在库里聚合，不读回 cue）。
  Future<List<int>> _fileDurationsOf(String uid) async {
    final String key = await stateKeyOf(uid);
    if (key != uid) return AudiobookRepository(_db).fileDurationsOf(key);
    return audiobookFileDurationsFromMaxEnds(
      await _db.audioCueMaxEndByFile(
        uid,
        chapterHref: SrtParser.defaultChapter,
      ),
    );
  }

  /// 整组替换字幕书 [uid] 的 cue（命名空间 [stateKeyOf]）；`audiobook_progress` 里那一行
  /// 的位置按真实时间位置换编码（BUG-3197，同 [AudiobookRepository.saveCues]；同一事务，
  /// BUG-3251）。配对行的 cue 就是它那本 EPUB / 漫画有声书的 cue，交给
  /// [AudiobookRepository.saveCues]。
  ///
  /// [cuesNotSplitFiles]：这组 cue 需要分到各音频文件却分不了时，探不出时长的文件名
  /// （`CueFileSplitFailed.unprobedFileNames`）；null = 已分好或不需要分。它是这组 cue 的
  /// 属性，与 cue 同一事务写进 `srt_books.cues_not_split_files_json`（拍板台 pr4882b）：
  /// 换了 cue 就一并重写，不会留下上一组 cue 的结论。配对行的健康度在 `audiobooks`
  /// （调用方按 `healthWithCueFileSplit` 写），这一列恒写 NULL。
  Future<void> saveCues({
    required String uid,
    required List<AudioCue> cues,
    List<String>? cuesNotSplitFiles,
  }) => _db.transaction(() async {
    final String key = await stateKeyOf(uid);
    await _db.patchSrtBook(
      uid,
      SrtBooksCompanion(
        cuesNotSplitFilesJson: Value<String?>(
          key == uid ? encodeCuesNotSplitFiles(cuesNotSplitFiles) : null,
        ),
      ),
    );
    if (key != uid) {
      await AudiobookRepository(_db).saveCues(bookKey: key, cues: cues);
      return;
    }
    final List<int> before = await _fileDurationsOf(uid);
    await _db.replaceCuesForBook(uid, cues.map(AudioCue.toCompanion).toList());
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
      oldDurationsMs: audiobookPositionDurationsOf(
        before,
        remoteTrackDurationsMs: remoteDurations,
      ),
      newDurationsMs: audiobookPositionDurationsMs(
        cues,
        remoteTrackDurationsMs: remoteDurations,
      ),
    );
  });

  /// 行 → 模型的唯一映射（[AudiobookRepository.resolveSession] 也用它）。
  static SrtBook rowToModel(SrtBookRow r) {
    final book = SrtBook();
    book.id = r.id;
    book.uid = r.uid;
    book.title = r.title;
    book.author = r.author;
    book.audioRoot = rootRegistry.tryResolveNullable(r.audioRoot);
    // 「清单来自目录扫描」的标记看库里原值：本机解析不了根时 [audioRoot] 是 null，
    // 标记照样在（删除本地文件据此一个不删）。
    book.storedAudioRoot = r.audioRoot;
    book.storedAudioPaths = r.audioPathsJson;
    book.audioPaths = switch (r.audioPathsJson) {
      final List<StoredPathElement> paths => rootRegistry.localPathsOrEmpty(
        paths,
      ),
      null => null,
    };
    book.srtPath = rootRegistry.tryResolveNullable(r.srtPath) ?? '';
    book.coverPath = rootRegistry.tryResolveNullable(r.coverPath);
    book.importedAt = r.importedAt;
    book.bookKey = r.bookKey;
    book.language = r.language;
    book.audiobookId = r.audiobookId;
    book.audioMissingDismissedPaths = r.audioMissingDismissedPathsJson;
    book.detachedAudioPaths = r.detachedAudioPathsJson;
    book.cuesNotSplitFiles = decodeCuesNotSplitFiles(r.cuesNotSplitFilesJson);
    return book;
  }
}

bool _fileExists(String path) => File(path).existsSync();

/// 后台 isolate：每本书按序探文件，遇到第一个断链就记下 uid、不再探这本的其余文件；
/// 同一路径在多本书里只探一次。空串（本机解析不了的路径元素）直接算断链。
Set<String> _probeMissingAudio(
  List<({String uid, List<String> paths})> books,
  bool Function(String path) exists,
) {
  final Map<String, bool> seen = <String, bool>{};
  final Set<String> missing = <String>{};
  for (final ({String uid, List<String> paths}) book in books) {
    for (final String path in book.paths) {
      if (!(seen[path] ??= path.isNotEmpty && exists(path))) {
        missing.add(book.uid);
        break;
      }
    }
  }
  return missing;
}
