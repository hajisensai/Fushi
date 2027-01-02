import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_series.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/epub/epub_toc_json.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart'
    show TextChapterRule;
import 'package:fushi_engine/media/audiobook/text_split_anchor_remap.dart';
import 'package:fushi_engine/tts/cast/text_split_cast_remap.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart'
    show recordBookImportSource;
import 'package:meta/meta.dart';

/// [EpubImporter.rebuildExtractedInPlace] 的结果：换上的新解压树对应的行元数据。
/// 目录（[tocJson]）与章节一样指向解压树里的文件，换树时必须一起回写（UXtYShn4Yj）。
typedef RebuiltEpubTree = ({
  int chapterCount,
  String chaptersJson,
  String? coverPath,
  String? tocJson,

  /// 新树自己带的章节写法（[EpubBook.textChapterRule] 的存法）。
  String? textChapterRule,
});

/// 新书的键与导入时刻已经定下、还没写进库时调一次（在落位锁内）；抛错则这次导入整个作废。
/// 要自己记日志以便中断后收拾的调用方，用这两个值认出那一行。
typedef BeforeBookInsert =
    Future<void> Function(String bookKey, int importedAtMs);

/// 批导入的一本已暂存 EPUB（[EpubImporter.stageFromPath] 产出）：
/// 已在锁外完成解压与字数统计并落到独占暂存目录 [tempDir]，尚未落位到书库目录、
/// 也尚未写入数据库。提交由 [EpubImporter.commitStagedBatch] 统一在单事务内完成；
/// 若未提交即放弃，调用 [disposeStaging] 清理暂存目录。
class StagedEpubImport {
  StagedEpubImport._({
    required this.tempDir,
    required this.book,
    required this.characterCounts,
    required this.fileName,
    required this.resolvedTitle,
    required this.sourceFilePath,
    required this.policy,
    this.sourceId,
  });

  final String tempDir;
  final EpubBook book;
  final List<int> characterCounts;
  final String fileName;
  final String resolvedTitle;
  final String sourceFilePath;
  final DuplicatePolicy policy;
  final int? sourceId;

  /// 清理尚未提交的暂存目录（已提交并挪走时为空操作）。
  void disposeStaging() =>
      EpubImporter._tryDeleteResidue(tempDir, WriteResidueKind.staging);
}

/// [EpubImporter.commitStagedBatch] 对单条暂存书的落库结局。
sealed class StagedEpubCommitOutcome {
  const StagedEpubCommitOutcome(this.item);

  final StagedEpubImport item;
}

/// 新导入或就地恢复成功。
class StagedEpubImported extends StagedEpubCommitOutcome {
  const StagedEpubImported({
    required StagedEpubImport item,
    required this.bookKey,
    required this.storedTitle,
    required this.importedAtMs,
    required this.restored,
  }) : super(item);

  final String bookKey;
  final String storedTitle;
  final int importedAtMs;
  final bool restored;
}

/// 按 [DuplicatePolicy.skip] 跳过重复书（暂存目录已清理）。
class StagedEpubSkippedDuplicate extends StagedEpubCommitOutcome {
  const StagedEpubSkippedDuplicate({
    required StagedEpubImport item,
    required this.existingTitle,
  }) : super(item);

  final String existingTitle;
}

class EpubImporter {
  EpubImporter._();

  /// 解包临时目录名（BUG-3337）。只用毫秒戳时，同一毫秒起跑的两次导入（同时
  /// 下载多本对端书、几本几乎同时落地）会解进**同一个** `.tmp-<ms>`，互相覆盖
  /// 解包内容再各自搬走。进程内单调序号保证并发导入各占一个目录。实现在
  /// [EpubStorage.nextStagingDirName]（漫画导入共用同一个序号）。
  @visibleForTesting
  static String nextTempDirName() => EpubStorage.nextStagingDirName();

  /// 建本次导入独占的暂存目录（书库根下的 `.tmp-*`）。先等「上个进程的导入残留」
  /// 清扫跑完（每进程一次，BUG-4841）再建。
  ///
  /// 公开给漫画导入（`MangaImporter` / `MangaArchiveImporter`）共用：所有「往书库根
  /// 落一本书」的入口走同一种暂存 + 同一把落位锁。
  static Future<String> createStagingDir(FushiDatabase db) async {
    await ensureImportResidueSwept(db);
    return EpubStorage.createStagingDirectory();
  }

  /// 本进程（本书库根）的导入残留清扫，活行取自 [db] 的全部 `extract_dir`。每进程
  /// 只真跑一次，之后立即返回；失败只记日志。app 启动开库后调一次（BUG-4841 的启动
  /// 挂点，#3722 c07 遗留），导入入口建暂存目录前也经这里等它跑完。
  static Future<void> ensureImportResidueSwept(FushiDatabase db) =>
      EpubStorage.ensureImportResidueSwept(() => _liveExtractDirs(db));

  /// 当前书库全部活行的书目录。
  static Future<List<String>> _liveExtractDirs(FushiDatabase db) async =>
      <String>[
        for (final EpubBookMeta b in await db.getEpubBookMetas())
          rootRegistry.localPathOrEmpty(b.extractDir),
      ];

  /// Import an EPUB file into the database.
  ///
  /// Extracts the EPUB to disk, parses metadata, and inserts into EpubBooks.
  /// Returns the bookKey (the primary key = sanitized title) on success, or
  /// throws on failure (with cleanup).
  ///
  /// [onPositionsUncertain]：换进原条目的 TXT 书切法变了、又没有旧章字数可换算，已存的
  /// 位置可能指到别处（[TextSplitUnmappable]）。
  static Future<String> import({
    required FushiDatabase db,
    required Uint8List bytes,
    required String fileName,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function()? onPositionsUncertain,
  }) async {
    final String tempDir = await createStagingDir(db);

    // 解析失败（坏包、OPF 解析不出、字数统计抛出）时 [_persistParsed] 根本没被调到，
    // 它的清理也就轮不到：暂存目录必须在这里自己收（BUG-4841）。
    final _ParseResult result;
    try {
      result = await runIsolateWithRoots(
        () => _parseInIsolate(_ParseArgs(bytes: bytes, extractDir: tempDir)),
      );
    } catch (_) {
      _tryDeleteResidue(tempDir, WriteResidueKind.staging);
      rethrow;
    }
    final BookImportLanding landing = await _persistParsed(
      db: db,
      result: result,
      fileName: fileName,
      tempDir: tempDir,
      policy: policy,
      onPositionsUncertain: onPositionsUncertain,
    );
    return landing.bookKey;
  }

  /// Import from a file path on disk.
  ///
  /// Preferred over [import] — the file is read inside the isolate,
  /// avoiding a large byte-array copy across the isolate boundary.
  static Future<String> importFromFile({
    required FushiDatabase db,
    required String filePath,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
  }) async {
    return importFromPath(
      db: db,
      filePath: filePath,
      fileName: p.basename(filePath),
      policy: policy,
    );
  }

  /// Import an EPUB by file path — reads inside the isolate to reduce
  /// peak memory on the main isolate.
  static Future<String> importFromPath({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    int? sourceId,
    BeforeBookInsert? beforeInsert,
  }) async {
    final BookImportLanding landing = await landFromPath(
      db: db,
      filePath: filePath,
      fileName: fileName,
      policy: policy,
      sourceId: sourceId,
      beforeInsert: beforeInsert,
    );
    return landing.bookKey;
  }

  /// [importFromPath]，并说明落到的是新建的行还是就地恢复的原有行。导入之后还有会失败的
  /// 步骤、失败要撤掉这次导入的调用方用它，经 [BookImportLanding.rollBack] 撤。
  static Future<BookImportLanding> landFromPath({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    int? sourceId,
    BeforeBookInsert? beforeInsert,
  }) async {
    final String tempDir = await createStagingDir(db);

    // 同 [import]：解析失败时暂存目录在这里收（BUG-4841）。
    final _ParseResult result;
    try {
      result = await runIsolateWithRoots(
        () => _parseFromPathInIsolate(
          _ParseArgsFromPath(filePath: filePath, extractDir: tempDir),
        ),
      );
    } catch (_) {
      _tryDeleteResidue(tempDir, WriteResidueKind.staging);
      rethrow;
    }
    final BookImportLanding landing = await _persistParsed(
      db: db,
      result: result,
      fileName: fileName,
      tempDir: tempDir,
      policy: policy,
      sourceId: sourceId,
      beforeInsert: beforeInsert,
    );
    await recordBookImportSource(db, path: filePath, bookKey: landing.bookKey);
    return landing;
  }

  /// 仅在锁外完成 EPUB 解压与字数统计到独占暂存目录，不写库、不落位最终书目录。
  ///
  /// 供来源库首扫分批写库（[commitStagedBatch]）调用：解析失败时当场清理暂存目录
  /// 并重抛，零残留。
  static Future<StagedEpubImport> stageFromPath({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    String? sourceFilePath,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    int? sourceId,
  }) async {
    final String tempDir = await createStagingDir(db);
    final _ParseResult result;
    try {
      result = await runIsolateWithRoots(
        () => _parseFromPathInIsolate(
          _ParseArgsFromPath(filePath: filePath, extractDir: tempDir),
        ),
      );
    } catch (_) {
      _tryDeleteResidue(tempDir, WriteResidueKind.staging);
      rethrow;
    }
    final String resolvedTitle =
        result.book.title == p.basenameWithoutExtension(tempDir)
        ? p.basenameWithoutExtension(fileName)
        : result.book.title;
    return StagedEpubImport._(
      tempDir: tempDir,
      book: result.book,
      characterCounts: result.characterCounts,
      fileName: fileName,
      resolvedTitle: resolvedTitle,
      sourceFilePath: sourceFilePath ?? filePath,
      policy: policy,
      sourceId: sourceId,
    );
  }

  /// 把一批已暂存的 EPUB（[stageFromPath]）在一次落位锁 + **单个数据库事务**内原子落位
  /// 并写库（`epub_books` + `activity_events` + `recordBookImportSource` + 调用方的
  /// [onBeforeTransactionCommit]）。
  ///
  /// - 同批内出现重名书时按 [StagedEpubImport.policy] 实时判重（skip / suffix），
  ///   结果与逐本导入等价；
  /// - 任一步失败时 SQLite 事务回滚，本批所有已落位但未提交的书目录与剩余暂存目录
  ///   一并清理，不留半截数据。
  static Future<List<StagedEpubCommitOutcome>> commitStagedBatch({
    required FushiDatabase db,
    required List<StagedEpubImport> batch,
    Future<void> Function(List<StagedEpubCommitOutcome> outcomes)?
    onBeforeTransactionCommit,
  }) async {
    if (batch.isEmpty) return const <StagedEpubCommitOutcome>[];
    return EpubStorage.withBookPlacementLock(() async {
      final List<String> placedDirs = <String>[];
      final Set<String> unplacedTemps = <String>{
        for (final StagedEpubImport item in batch) item.tempDir,
      };
      final List<({String bookDir, String tempDir, CastSplitRemap? casts})>
      restoredRollbacks =
          <({String bookDir, String tempDir, CastSplitRemap? casts})>[];
      try {
        final List<StagedEpubCommitOutcome> outcomes =
            <StagedEpubCommitOutcome>[];
        await db.transaction(() async {
          List<String>? cachedLiveDirs;
          Future<List<String>> liveExtractDirs() async =>
              cachedLiveDirs ??= List<String>.of(await _liveExtractDirs(db));

          final Map<String, String> batchTakenTitles = <String, String>{};
          for (final StagedEpubImport staged in batch) {
            final EpubBookRow? restorable = staged.policy.restoreMissing
                ? await findRestorableDuplicate(
                    db: db,
                    proposedTitle: staged.resolvedTitle,
                    format: BookFormat.epub.dbValue,
                  )
                : null;
            if (restorable != null &&
                !batchTakenTitles.containsKey(restorable.bookKey)) {
              final String bookDir = rootRegistry.localPathOrEmpty(
                restorable.extractDir,
              );
              final TextSplitPlan split = switch (staged.book.textChapterRule) {
                final TextChapterRule rule => await planTextSplit(
                  existing: restorable,
                  newTree: staged.tempDir,
                  rule: rule,
                  characterCounts: staged.characterCounts,
                ),
                null => const TextSplitUnchanged(),
              };
              await deleteEpubImageIndexCache(bookDir);
              await writeRestoredBookMetadata(
                db: db,
                existing: restorable,
                chapterCount: staged.book.chapters.length,
                chaptersJson: buildChaptersJson(
                  staged.book,
                  staged.characterCounts,
                ),
                coverPath: staged.book.coverHref,
                tocJson: Value(encodeEpubTocJson(staged.book.toc)),
                textChapterRule: Value(staged.book.textChapterRule?.encode()),
                newTree: staged.tempDir,
              );
              if (split case TextSplitMoved(
                :final TextSplitRemapper remapper,
              )) {
                await applyTextSplit(
                  db: db,
                  existing: restorable,
                  remapper: remapper,
                );
              }
              await EpubStorage.moveDirIntoPlace(
                srcDir: Directory(staged.tempDir),
                targetDir: bookDir,
                liveExtractDirs: const <String>[],
              );
              unplacedTemps.remove(staged.tempDir);
              CastSplitRemap? casts;
              if (split case TextSplitMoved(
                :final TextSplitRemapper remapper,
              )) {
                casts = await remapCastsAfterTextSplit(
                  root: await enginePaths.areaDirectory(
                    EngineStorageArea.ttsCast,
                  ),
                  bookKey: restorable.bookKey,
                  remapper: remapper,
                );
              }
              restoredRollbacks.add((
                bookDir: bookDir,
                tempDir: staged.tempDir,
                casts: casts,
              ));
              batchTakenTitles[restorable.bookKey] = restorable.title;
              await recordBookImportSource(
                db,
                path: staged.sourceFilePath,
                bookKey: restorable.bookKey,
              );
              outcomes.add(
                StagedEpubImported(
                  item: staged,
                  bookKey: restorable.bookKey,
                  storedTitle: restorable.title,
                  importedAtMs: restorable.importedAt,
                  restored: true,
                ),
              );
              continue;
            }

            final List<EpubBookMeta> existingBooks = await db.getEpubBookMetas(
              sharingTitle: staged.resolvedTitle,
            );
            final List<String> existingTitles = <String>[
              for (final EpubBookMeta b in existingBooks) b.title,
              ...batchTakenTitles.values,
            ];
            final String storedTitle;
            try {
              storedTitle = await resolveDuplicateTitle(
                existingTitles: existingTitles,
                proposedTitle: staged.resolvedTitle,
                policy: staged.policy,
              );
            } on DuplicateImportCancelledException catch (e) {
              unplacedTemps.remove(staged.tempDir);
              _tryDeleteResidue(staged.tempDir, WriteResidueKind.staging);
              outcomes.add(
                StagedEpubSkippedDuplicate(
                  item: staged,
                  existingTitle: e.title,
                ),
              );
              continue;
            }

            final String bookKey = sanitizeTtuFilename(storedTitle);
            final String realDir = await EpubStorage.bookPath(bookKey);
            final Directory srcDir = Directory(staged.tempDir);
            String extractDir = staged.tempDir;
            if (realDir != staged.tempDir && srcDir.existsSync()) {
              extractDir = await EpubStorage.placeBookDir(
                srcDir: srcDir,
                targetDir: realDir,
                liveExtractDirs: liveExtractDirs,
              );
            } else {
              extractDir = realDir;
            }
            unplacedTemps.remove(staged.tempDir);
            placedDirs.add(extractDir);
            cachedLiveDirs?.add(extractDir);

            final int importedAtMs = DateTime.now().millisecondsSinceEpoch;
            await db.insertEpubBook(
              bookRowFor(
                book: staged.book,
                characterCounts: staged.characterCounts,
                bookKey: bookKey,
                title: storedTitle,
                epubPath: staged.fileName,
                extractDir: extractDir,
                importedAt: importedAtMs,
                sourceId: staged.sourceId,
              ),
            );
            try {
              await db.addActivityEvent(
                eventType: kActivityAdded,
                mediaType: kActivityMediaBook,
                title: storedTitle,
                mediaKey: bookKey,
                timestampMs: importedAtMs,
              );
            } catch (e) {
              engineLog.log(
                'EpubImporter.addActivityEvent',
                e,
                StackTrace.current,
              );
            }
            await recordBookImportSource(
              db,
              path: staged.sourceFilePath,
              bookKey: bookKey,
            );
            batchTakenTitles[bookKey] = storedTitle;
            outcomes.add(
              StagedEpubImported(
                item: staged,
                bookKey: bookKey,
                storedTitle: storedTitle,
                importedAtMs: importedAtMs,
                restored: false,
              ),
            );
          }

          await onBeforeTransactionCommit?.call(outcomes);
        });
        return outcomes;
      } catch (_) {
        for (final ({String bookDir, String tempDir, CastSplitRemap? casts}) rb
            in restoredRollbacks.reversed) {
          try {
            await EpubStorage.moveDirIntoPlace(
              srcDir: Directory(rb.bookDir),
              targetDir: rb.tempDir,
              liveExtractDirs: const <String>[],
            );
            _tryDeleteResidue(rb.tempDir, WriteResidueKind.staging);
          } catch (_) {}
          try {
            await rb.casts?.undo();
          } catch (_) {}
        }
        for (final String dir in placedDirs) {
          _tryDeleteResidue(dir, WriteResidueKind.uncommitted);
        }
        for (final String dir in unplacedTemps) {
          _tryDeleteResidue(dir, WriteResidueKind.staging);
        }
        rethrow;
      }
    });
  }

  /// Shared post-parse persistence: resolve the title conflict, derive the
  /// bookKey (= sanitized stored title), move the freshly-extracted [tempDir]
  /// to the key-named directory, and insert the EpubBooks row. Returns the
  /// bookKey. On any failure cleans up the row + extracted directories.
  ///
  /// The temp directory is extracted under a `.tmp-<ts>` name BEFORE the title
  /// is known (parsing needs the on-disk extraction); once the unique stored
  /// title is resolved we move it to `bookDirectory(bookKey)` so the on-disk
  /// folder name matches the primary key for freshly-imported books.
  static Future<BookImportLanding> _persistParsed({
    required FushiDatabase db,
    required _ParseResult result,
    required String fileName,
    required String tempDir,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    int? sourceId,
    BeforeBookInsert? beforeInsert,
    void Function()? onPositionsUncertain,
  }) async {
    String? insertedKey;
    String extractDir = tempDir;
    try {
      final EpubBook book = result.book;
      final List<int> characterCounts = result.characterCounts;

      final String resolvedTitle =
          book.title == p.basenameWithoutExtension(tempDir)
          ? p.basenameWithoutExtension(fileName)
          : book.title;

      // 书名定夺 + 落位 + 插行走 [placeUnderResolvedTitle]：同名询问在锁外，
      // 「重取快照 → 挪目录 → 插行」在落位锁内一次做完（BUG-4837）。
      final ({
        String storedTitle,
        String bookKey,
        int importedAtMs,
        bool restored,
      })
      placed = await placeUnderResolvedTitle(
        db: db,
        proposedTitle: resolvedTitle,
        policy: policy,
        format: BookFormat.epub.dbValue,
        // 同名书受管内容已丢（UXtYShn4Yj）：新解出的树原子换进它的书目录，回写原行
        // 的章节元数据。暂存目录被搬走，回滚时删暂存目录是空操作；
        // 原书目录不记进 [extractDir]，后续失败也不会删到它。
        restore: (EpubBookRow existing) async {
          final String bookDir = rootRegistry.localPathOrEmpty(
            existing.extractDir,
          );
          final TextSplitPlan split = switch (book.textChapterRule) {
            final TextChapterRule rule => await planTextSplit(
              existing: existing,
              newTree: tempDir,
              rule: rule,
              characterCounts: characterCounts,
            ),
            null => const TextSplitUnchanged(),
          };
          // 插图索引缓存按解压目录路径记，跟着旧树一起作废（恢复后路径不变）。
          await deleteEpubImageIndexCache(bookDir);
          // 章节元数据、各张位置表、cue 与书目录同进同退：旧章边界只在原行里有一份，
          // 元数据先落了库、位置却没迁完，就再也算不回来。
          bool placed = false;
          CastSplitRemap? casts;
          try {
            await db.transaction(() async {
              await writeRestoredBookMetadata(
                db: db,
                existing: existing,
                chapterCount: book.chapters.length,
                chaptersJson: buildChaptersJson(book, characterCounts),
                coverPath: book.coverHref,
                tocJson: Value(encodeEpubTocJson(book.toc)),
                textChapterRule: Value(book.textChapterRule?.encode()),
                newTree: tempDir,
              );
              if (split case TextSplitMoved(
                :final TextSplitRemapper remapper,
              )) {
                await applyTextSplit(
                  db: db,
                  existing: existing,
                  remapper: remapper,
                );
              }
              await EpubStorage.moveDirIntoPlace(
                srcDir: Directory(tempDir),
                targetDir: bookDir,
                liveExtractDirs: const <String>[],
              );
              placed = true;
              // 选角表是文件，不随事务回滚：放在最后写，之后只剩提交。
              if (split case TextSplitMoved(
                :final TextSplitRemapper remapper,
              )) {
                casts = await remapCastsAfterTextSplit(
                  root: await enginePaths.areaDirectory(
                    EngineStorageArea.ttsCast,
                  ),
                  bookKey: existing.bookKey,
                  remapper: remapper,
                );
              }
            });
          } catch (_) {
            // 目录已经换上、提交却失败：搬回暂存，书回到「正文丢了、可恢复」。
            if (placed) {
              await EpubStorage.moveDirIntoPlace(
                srcDir: Directory(bookDir),
                targetDir: tempDir,
                liveExtractDirs: const <String>[],
              );
            }
            await casts?.undo();
            rethrow;
          }
          if (split is TextSplitUnmappable) onPositionsUncertain?.call();
          return (
            storedTitle: existing.title,
            bookKey: existing.bookKey,
            importedAtMs: existing.importedAt,
            restored: true,
          );
        },
        place:
            (
              String storedTitle,
              String bookKey,
              LiveExtractDirs liveExtractDirs,
            ) async {
              // Move the freshly-extracted temp dir to the key-named
              // directory.
              //
              // BUG-564: the target dir may already exist on disk even
              // though no live row owns the key: a crashed import or a
              // failed post-delete disk cleanup leaves an orphan dir, and
              // Linux rename(2) onto a non-empty target throws ENOTEMPTY
              // (errno 39) -- e.g. re-downloading a remote book whose
              // previous copy left a stale folder. Resolved by
              // [EpubStorage.moveDirIntoPlace] (atomic replace with .bak
              // rollback; directories owned by a live row are never
              // touched).
              final String realDir = await EpubStorage.bookPath(bookKey);
              final Directory srcDir = Directory(tempDir);
              if (realDir == tempDir) {
                // Already in place (the key equals the staging name).
              } else if (srcDir.existsSync()) {
                try {
                  extractDir = await EpubStorage.placeBookDir(
                    srcDir: srcDir,
                    targetDir: realDir,
                    liveExtractDirs: liveExtractDirs,
                  );
                } catch (e) {
                  engineLog.log('EpubImporter.rename', e, StackTrace.current);
                  rethrow;
                }
              } else {
                extractDir = realDir;
              }

              final int importedAtMs = DateTime.now().millisecondsSinceEpoch;
              await beforeInsert?.call(bookKey, importedAtMs);
              insertedKey = await db.insertEpubBook(
                bookRowFor(
                  book: book,
                  characterCounts: characterCounts,
                  bookKey: bookKey,
                  title: storedTitle,
                  epubPath: fileName,
                  extractDir: extractDir,
                  importedAt: importedAtMs,
                  sourceId: sourceId,
                ),
              );
              return (
                storedTitle: storedTitle,
                bookKey: bookKey,
                importedAtMs: importedAtMs,
                restored: false,
              );
            },
      );
      final String storedTitle = placed.storedTitle;
      final String bookKey = placed.bookKey;
      final int importedAtMs = placed.importedAtMs;
      // 就地恢复不是新导入：不写「added」活动事件。
      final BookImportLanding landing = BookImportLanding(
        bookKey: bookKey,
        restored: placed.restored,
      );
      if (landing.restored) return landing;

      // v49：导入一本书写一条「added」活动事件，喂首页 Activity 时间轴。放用户导入
      // 管线（本方法），云同步/备份 MERGE 直接插行不经此路 → 不刷屏。best-effort，
      // 记账失败不影响书已导入。
      try {
        await db.addActivityEvent(
          eventType: kActivityAdded,
          mediaType: kActivityMediaBook,
          title: storedTitle,
          mediaKey: bookKey,
          timestampMs: importedAtMs,
        );
      } catch (e) {
        engineLog.log('EpubImporter.addActivityEvent', e, StackTrace.current);
      }

      return landing;
    } catch (e) {
      final String? inserted = insertedKey;
      if (inserted != null) {
        try {
          await db.deleteEpubBook(inserted);
        } catch (e, stack) {
          engineLog.log('EpubImporter.rollbackDelete', e, stack);
        }
      }
      if (inserted == null) {
        // 还没写进库：落位的目录是本次自己的未提交写入，当场删。
        _tryDeleteResidue(extractDir, WriteResidueKind.uncommitted);
      }
      // 已经写进库的：上面删掉那一行，账本把它的解压目录交给回收器——受管区域只有回收器
      // 删（BUG-5825），这里不再删第二遍；暂存目录正好就是它（已在原位）时也不能删。
      if (inserted == null || tempDir != extractDir) {
        _tryDeleteResidue(tempDir, WriteResidueKind.staging);
      }
      rethrow;
    }
  }

  /// 「定书名 → 落位 → 插行」的**唯一**编排，EPUB 与漫画导入共用（BUG-4837 /
  /// BUG-4840）。
  ///
  /// 1. 锁外：取同名的书，按 [policy] 解决同名（[DuplicatePolicy.ask] 会停在用户
  ///    对话框上，所以这一步绝不能持锁）；随后跑一次 [stage]（调用方把内容备进自己
  ///    的暂存目录，要求幂等——极少数情况下会被再调一次）。
  /// 2. 持 [EpubStorage.withBookPlacementLock]：**重查**书名键；定下的那个若在这
  ///    期间被别的导入占了，放锁回到第 1 步按同一 [policy] 重新定夺（跳过 / 再问 /
  ///    再加后缀）；没被占就调 [place]，由它「挪目录 → 插行」。目录归属
  ///    只能按 [place] 拿到的 `liveExtractDirs` 判（锁内现读，见
  ///    [EpubStorage.placeBookDir]：目标目录真的已存在时才读）。
  ///
  /// 判「被占」与 [resolveDuplicateTitle] 用同一口径（净化后的标题），所以回到第 1 步
  /// 必然得到一个不同的结论，不会原地打转。
  ///
  /// **就地恢复**（UXtYShn4Yj）：[policy] 允许（`restoreMissing`，默认允许）且撞名的
  /// 行格式同为 [format]、受管内容已丢、书目录在书库根下（[findRestorableDuplicate]）
  /// 时不按 [policy] 处置——那本书本来就打不开，
  /// 再导入一次原件就是用户唯一的修法。先 [stage]，再持落位锁**重新确认**它仍可恢复，
  /// 调 [restore]：由它把暂存内容换进 `existing.extractDir`（不得再取落位锁）并回写
  /// 原行（[writeRestoredBookMetadata]）；不插行、不改 bookKey。锁内发现已被别人
  /// 修好 / 删掉就回到第 1 步按正常判重走。
  static Future<T> placeUnderResolvedTitle<T>({
    required FushiDatabase db,
    required String proposedTitle,
    required DuplicatePolicy policy,
    required String format,
    required Future<T> Function(
      String storedTitle,
      String bookKey,
      LiveExtractDirs liveExtractDirs,
    )
    place,
    required Future<T> Function(EpubBookRow existing) restore,
    Future<void> Function()? stage,
  }) async {
    while (true) {
      final EpubBookRow? restorable = policy.restoreMissing
          ? await findRestorableDuplicate(
              db: db,
              proposedTitle: proposedTitle,
              format: format,
            )
          : null;
      if (restorable != null) {
        await stage?.call();
        final ({T value})? restored = await EpubStorage.withBookPlacementLock(
          () async {
            final EpubBookRow? live = await db.getEpubBook(restorable.bookKey);
            if (live == null || !await isRestorableBookRow(live, format)) {
              return null;
            }
            return (value: await restore(live));
          },
        );
        if (restored != null) return restored.value;
        continue;
      }
      // 只取同名与占着后缀名的那几行：判重不枚举书库。
      final List<EpubBookMeta> existingBooks = await db.getEpubBookMetas(
        sharingTitle: proposedTitle,
      );
      final String storedTitle = await resolveDuplicateTitle(
        existingTitles: existingBooks.map((EpubBookMeta b) => b.title).toList(),
        proposedTitle: proposedTitle,
        policy: policy,
      );
      // bookKey is the EpubBooks primary key (= sanitized stored title). It is
      // unique by construction (resolveDuplicateTitle guarantees no two local
      // books share a sanitized key).
      final String bookKey = sanitizeTtuFilename(storedTitle);
      await stage?.call();
      final ({T value})? placed = await EpubStorage.withBookPlacementLock(
        () async {
          if (await findBookByTitleIdentity(db, storedTitle) != null) {
            return null;
          }
          return (
            value: await place(
              storedTitle,
              bookKey,
              () => _liveExtractDirs(db),
            ),
          );
        },
      );
      if (placed != null) return placed.value;
    }
  }

  /// 已解析的 [book] → `EpubBooks` 行：用户导入（[_persistParsed]）与「孤儿书目录
  /// 重新登记」（[registerExtractedBook]，BUG-4701）共用的**唯一**行构造口径，
  /// 两条路径落下的列逐字段同构。
  static EpubBooksCompanion bookRowFor({
    required EpubBook book,
    required List<int> characterCounts,
    required String bookKey,
    required String title,
    required String epubPath,
    required String extractDir,
    required int importedAt,
    int? sourceId,
  }) {
    return EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: title,
      author: book.author != null ? Value(book.author) : const Value.absent(),
      coverPath: book.coverHref != null
          ? Value(book.coverHref)
          : const Value.absent(),
      epubPath: epubPath,
      extractDir: rootRegistry.toStored(extractDir),
      chapterCount: book.chapters.length,
      chaptersJson: buildChaptersJson(book, characterCounts),
      tocJson: switch (encodeEpubTocJson(book.toc)) {
        final String toc => Value(toc),
        null => const Value.absent(),
      },
      textChapterRule: switch (book.textChapterRule) {
        final TextChapterRule rule => Value(rule.encode()),
        null => const Value.absent(),
      },
      importedAt: importedAt,
      // TODO-817 M1b：扫描器入库时回填来源库 id；手动导入 sourceId==null
      // → Value.absent() 落 NULL（向后兼容）。
      sourceId: sourceId != null ? Value(sourceId) : const Value.absent(),
      // v87：OPF 的 dc:language 回填。`EpubParser` 一直解析着这个字段，但在此
      // 之前全仓没有任何消费方——正文字体因此只能落到 CSS 的裸 `serif`，在
      // Windows 上就是宋体（中文字形），日文书也一样。落库后由
      // `content_font_chain` 选链。包没声明 → NULL → 不猜，保持浏览器默认，
      // 用户可在书籍设置里手动指定。`und`（生成的书语言未知时写的就是它）同样是
      // 「没声明」，不落库：落进去会当成本书的显式语言，挡住全局默认内容语言。
      language: switch (htmlLanguageTag(book.language)) {
        final String tag => Value(tag),
        null => const Value.absent(),
      },
      // v115：OPF dc:identifier 里校验通过的 ISBN（已规范成 ISBN-13），排行榜
      // 作品匹配的强 ID。没有合法 ISBN → NULL。
      isbn: book.isbn != null ? Value(book.isbn) : const Value.absent(),
      // n4KC1azJvw：OPF 声明的系列（没有也写类型标记，存量回填据此跳过）。
      // 书架系列归组优先认它，标题启发式只兜底。
      sourceMetadata: Value(encodeEpubSeriesMetadata(book.series)),
    );
  }

  /// 把盘上**已解压**、但没有书库行的 EPUB 目录 [extractDir] 重新登记成书
  /// （BUG-4701：覆盖导入换掉书库后，书文件成了孤儿目录）。
  ///
  /// [bookKey] 由调用方给定（= 目录名），**不**按标题重新派生、不做重名后缀——
  /// 卡片背面的来源链接按 uid → bookKey 回退找书，键不变才能重新连上。解析与字数
  /// 统计复用导入的 isolate 内核，不另写一套。不写「added」活动事件（不是新导入）。
  /// 返回插入的 bookKey；同键已有行时由 `insertEpubBook` 的主键约束失败抛出。
  static Future<String> registerExtractedBook({
    required FushiDatabase db,
    required String bookKey,
    required String title,
    required String extractDir,
  }) async {
    final _ParseResult result = await _reparseExtracted(extractDir);
    // 插行持落位锁：导入在锁内按快照判「这个目录有没有活行」，登记若在它的快照与
    // 挪目录之间插进来，导入会把刚登记的书目录当无主的换掉（BUG-4837）。
    return EpubStorage.withBookPlacementLock(
      () => db.insertEpubBook(
        bookRowFor(
          book: result.book,
          characterCounts: result.characterCounts,
          bookKey: bookKey,
          title: title,
          // 原导入文件名已不可知；这一列对 EPUB 只作展示 / 导出文件名用。
          epubPath: '${p.basename(extractDir)}.epub',
          extractDir: extractDir,
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }

  /// 在 isolate 里重新解析已解压的书目录。单独成一个只收 [extractDir] 的函数，是
  /// 为了让送进 isolate 的闭包只捕获这一个字符串：调用方函数里只要还有别的闭包捕获
  /// 了库句柄（[registerExtractedBook] 持锁插行的那个），同一函数里的 `runIsolateWithRoots`
  /// 闭包就会连带把它带进消息，直接报 unsendable。
  static Future<_ParseResult> _reparseExtracted(String extractDir) =>
      runIsolateWithRoots(() => _reparseExtractedInIsolate(extractDir));

  /// 只读解析已解压 EPUB 目录的标题（OPF `dc:title`），在 isolate 里跑。孤儿目录
  /// 扫描用它判断「纯数字 / `~n` 后缀」这类可疑目录名是不是真的 bookKey。
  static Future<String> readExtractedTitle(String extractDir) =>
      runIsolateWithRoots(
        () => EpubParser.parseFromExtracted(extractDir).title,
      );

  /// `EpubBooks.chaptersJson` 的**唯一**序列化口径：每章 `id`/`href`/`mediaType`/
  /// `characters` + 计数口径版本 [kChapterCharCountCaliber]。
  ///
  /// 公开是给「漫画 → 书」转化用的（`book_format_rebuild.dart`）：转成漫画时这一列
  /// 被写成 `'[]'`，转回来只能由重新解析解压树重建。两处各写一份 JSON 结构，字段名
  /// 或 charCaliber 漂一个字，书架字数与 TODO-1192 的口径重算就同时坏掉。
  static String buildChaptersJson(EpubBook book, List<int> characterCounts) {
    return jsonEncode(
      book.chapters
          .asMap()
          .entries
          .map(
            (entry) => <String, Object>{
              'id': entry.value.id,
              'href': entry.value.href,
              'mediaType': entry.value.mediaType,
              'characters': characterCounts[entry.key],
              // TODO-1192: 标记该 characters 计数的口径版本，供开书判定是否需
              // 要按新口径（`countStudyChars`）后台重算并回写（见
              // [kChapterCharCountCaliber] / storedChapterCharCounts）。
              'charCaliber': kChapterCharCountCaliber,
            },
          )
          .toList(),
    );
  }

  /// 用 [epubFilePath] 这份新生成的 EPUB **就地重建**一本已入库书的解压树，返回
  /// `(chapterCount, chaptersJson, coverPath)` 三件套供调用方回写 EpubBooks 行。
  ///
  /// 与 [importFromPath] 的区别：不插新行、不派生新 bookKey、不动 `extract_dir`
  /// 列——书的身份（bookKey / extractDir / 合集 / 标签 / 进度）完整保留，只有正文
  /// 内容被换掉。字幕书换字幕（[SrtBooks.srtPath] 换文件 → cue 全变 → 由 cue 生成
  /// 的正文必须跟着重建）是唯一调用方：正文与 cue 靠**文本相等**配对
  /// （`_findCueForSentence`），只换 cue 不换正文会让整本书的高亮同步全断。
  ///
  /// 写盘用与导入同一套原子替换（[moveExtractedDirIntoPlace]）：新树先解到临时
  /// 目录，成功后旧树改名成 `.bak-<ts>` 让位、新树就位、再删 bak；中途失败把 bak
  /// 改回来。绝不先删后建——中间崩一次两份都没了。
  static Future<RebuiltEpubTree> rebuildExtractedInPlace({
    required String epubFilePath,
    required String extractDir,
  }) async {
    // 这里没有库句柄，不触发残留清扫；本进程建的暂存目录清扫认得出、不会碰。
    final String tempDir = await EpubStorage.createStagingDirectory();
    try {
      final _ParseResult result = await runIsolateWithRoots(
        () => _parseFromPathInIsolate(
          _ParseArgsFromPath(filePath: epubFilePath, extractDir: tempDir),
        ),
      );
      // chaptersJson / coverHref 都是**相对**解压根的路径，先算再搬位置等价。
      final String chaptersJson = buildChaptersJson(
        result.book,
        result.characterCounts,
      );
      // liveExtractDirs 传空 = 允许覆盖目标目录：这里的目标正是本书自己的解压树，
      // 覆盖它就是本方法的全部意图（导入路径传 live 列表是为了不撞**别的**书）。
      // 持落位锁：与并发导入的「判归属 → 挪目录」串行。
      await EpubStorage.withBookPlacementLock(() async {
        await EpubStorage.moveDirIntoPlace(
          srcDir: Directory(tempDir),
          targetDir: extractDir,
          liveExtractDirs: const <String>[],
        );
      });
      return (
        chapterCount: result.book.chapters.length,
        chaptersJson: chaptersJson,
        coverPath: result.book.coverHref,
        tocJson: encodeEpubTocJson(result.book.toc),
        textChapterRule: result.book.textChapterRule?.encode(),
      );
    } catch (e, stack) {
      engineLog.log('EpubImporter.rebuildInPlace', e, stack);
      _tryDeleteResidue(tempDir, WriteResidueKind.staging);
      rethrow;
    }
  }

  /// 重新解析**已解压**的书目录 [extractDir]，返回 `(chapterCount, chaptersJson,
  /// coverPath)` 三件套。
  ///
  /// 用于「漫画 → 书」转回：本仓的 EPUB 在盘上只有解压树、没有独立 `.epub`
  /// （BUG-088），所以「撤销」不存在——只能拿解压树重新算一遍。DOM 解析与字数统计
  /// 放 isolate（与导入同款 [compute]），不卡 UI。
  static Future<RebuiltEpubTree> reparseExtractedBook(String extractDir) async {
    final _ParseResult result = await _reparseExtracted(extractDir);
    return (
      chapterCount: result.book.chapters.length,
      chaptersJson: buildChaptersJson(result.book, result.characterCounts),
      coverPath: result.book.coverHref,
      tocJson: encodeEpubTocJson(result.book.toc),
      textChapterRule: result.book.textChapterRule?.encode(),
    );
  }

  /// 解压树里只改了少数章（[changedHrefs]，相对解压根，`/` 分隔）、或在 spine
  /// 末尾加了章之后，刷新 `(chapterCount, chaptersJson, coverPath)` 三件套：**只**
  /// 重读 OPF，[changedHrefs] 里的章、以及 [previousChaptersJson] 里没有（按 href）
  /// 或口径版本不是 [kChapterCharCountCaliber] 的章才读正文数字数，其余章沿用
  /// [previousChaptersJson] 里的字数。
  ///
  /// 给按需追章（网页小说书阅读器会话内续章，HBK-AUDIT-040）用：[reparseExtractedBook]
  /// 每次都逐章读全部正文、重扫字数，连续追 N 章累计读 O(N²) 章。章节文件与 id
  /// 仍以本次 OPF 为准（spine 变了照样跟上），只有字数是复用的。
  static Future<RebuiltEpubTree> reindexExtractedBook({
    required String extractDir,
    required String previousChaptersJson,
    required Set<String> changedHrefs,
  }) async {
    final _ReindexArgs args = _ReindexArgs(
      extractDir: extractDir,
      previousChaptersJson: previousChaptersJson,
      changedHrefs: <String>{
        for (final String href in changedHrefs)
          normalizeHref(href.replaceAll('\\', '/')),
      },
    );
    final _ParseResult result = await runIsolateWithRoots(
      () => _reindexExtractedInIsolate(args),
    );
    return (
      chapterCount: result.book.chapters.length,
      chaptersJson: buildChaptersJson(result.book, result.characterCounts),
      coverPath: result.book.coverHref,
      tocJson: encodeEpubTocJson(result.book.toc),
      textChapterRule: result.book.textChapterRule?.encode(),
    );
  }

  /// 书目录落位。实现已提到 [EpubStorage.moveDirIntoPlace]（漫画导入共用同一个
  /// 落位原语，BUG-4840），语义见那里；这里保留原名给既有调用方与测试。
  @visibleForTesting
  static Future<String> moveExtractedDirIntoPlace({
    required Directory srcDir,
    required String targetDir,
    required Iterable<String> liveExtractDirs,
    bool forceCopyFallback = false,
  }) => EpubStorage.moveDirIntoPlace(
    srcDir: srcDir,
    targetDir: targetDir,
    liveExtractDirs: liveExtractDirs,
    forceCopyFallback: forceCopyFallback,
  );

  /// 删本次导入自己的残留 [path]（[deleteWriteResidueSync]）；删不掉只记日志，不掩盖原始
  /// 异常。
  static void _tryDeleteResidue(String path, WriteResidueKind kind) {
    try {
      deleteWriteResidueSync(Directory(path), kind);
    } catch (e, stack) {
      engineLog.log('EpubImporter.cleanupDir', e, stack);
    }
  }
}

class _ParseArgs {
  const _ParseArgs({required this.bytes, required this.extractDir});
  final Uint8List bytes;
  final String extractDir;
}

class _ParseArgsFromPath {
  const _ParseArgsFromPath({required this.filePath, required this.extractDir});
  final String filePath;
  final String extractDir;
}

/// HBK-AUDIT-035: result carried back from the parse isolate — the parsed
/// [book] plus per-chapter plain-text character counts computed in-isolate.
class _ParseResult {
  const _ParseResult({required this.book, required this.characterCounts});
  final EpubBook book;
  final List<int> characterCounts;
}

/// Compute the per-chapter character counts inside the isolate so the
/// expensive html_parser DOM build never runs on the main/UI isolate.
///
/// TODO-1192: 口径改为 [EpubBook.chapterCharacterCount]（只数假名/汉字/字母数字，
/// 剔标点/括号/空白），与 hoshi 对齐；落库时同时打 [kChapterCharCountCaliber]。
List<int> _computeCharacterCounts(EpubBook book) {
  return List<int>.generate(
    book.chapters.length,
    (int index) => _countChapterThenRelease(book, index),
    growable: false,
  );
}

/// 数一章的字数，数完就放掉它的正文：不放的话数过的章文本都留在内存里、随返回的
/// [EpubBook] 一直带到入库结束，而入库只要章名与字数。
int _countChapterThenRelease(EpubBook book, int index) {
  final int count = book.chapterCharacterCount(index);
  book.chapters[index].discardCachedHtml();
  return count;
}

/// 解析一个**已经解压好**的书目录（不解压、不写盘），供「漫画 → 书」转回重算
/// 章节与字数。
_ParseResult _reparseExtractedInIsolate(String extractDir) {
  final EpubBook book = EpubParser.parseFromExtracted(extractDir);
  return _ParseResult(
    book: book,
    characterCounts: _computeCharacterCounts(book),
  );
}

class _ReindexArgs {
  const _ReindexArgs({
    required this.extractDir,
    required this.previousChaptersJson,
    required this.changedHrefs,
  });

  final String extractDir;
  final String previousChaptersJson;
  final Set<String> changedHrefs;
}

/// [EpubImporter.reindexExtractedBook] 的 isolate 体：OPF 照常解析（章节正文是懒读的，
/// 见 `EpubChapter.lazy`），字数只对改过的 / 旧表里没有可信值的章重算。
_ParseResult _reindexExtractedInIsolate(_ReindexArgs args) {
  final EpubBook book = EpubParser.parseFromExtracted(args.extractDir);
  final Map<String, int> reusable = _reusableCharacterCounts(
    args.previousChaptersJson,
  );
  return _ParseResult(
    book: book,
    characterCounts: List<int>.generate(book.chapters.length, (int index) {
      final String href = book.chapters[index].href;
      final int? previous = args.changedHrefs.contains(href)
          ? null
          : reusable[href];
      return previous ?? _countChapterThenRelease(book, index);
    }, growable: false),
  );
}

/// 旧 `chaptersJson` 里按 href 可沿用的字数：只收当前口径（[kChapterCharCountCaliber]）
/// 的非负整数；整体形状不对返回空表（等于全部重算）。
Map<String, int> _reusableCharacterCounts(String chaptersJson) {
  final Object? decoded;
  try {
    decoded = jsonDecode(chaptersJson);
  } on FormatException {
    return const <String, int>{};
  }
  if (decoded is! List<Object?>) return const <String, int>{};
  final Map<String, int> counts = <String, int>{};
  for (final Object? entry in decoded) {
    if (entry is! Map<String, Object?>) continue;
    final Object? href = entry['href'];
    final Object? characters = entry['characters'];
    if (href is! String ||
        characters is! int ||
        characters < 0 ||
        entry['charCaliber'] != kChapterCharCountCaliber) {
      continue;
    }
    counts.putIfAbsent(normalizeHref(href), () => characters);
  }
  return counts;
}

_ParseResult _parseInIsolate(_ParseArgs args) {
  final EpubBook book = EpubParser.parseSync(args.bytes, args.extractDir);
  return _ParseResult(
    book: book,
    characterCounts: _computeCharacterCounts(book),
  );
}

_ParseResult _parseFromPathInIsolate(_ParseArgsFromPath args) {
  final EpubBook book = EpubParser.parseSyncFromPath(
    args.filePath,
    args.extractDir,
  );
  return _ParseResult(
    book: book,
    characterCounts: _computeCharacterCounts(book),
  );
}
