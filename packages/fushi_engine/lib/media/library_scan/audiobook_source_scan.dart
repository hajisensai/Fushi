/// 有声书来源（种类登记 `SourceLibraryKind.audiobook`）的入库与对账：扫描引擎
/// `source_library_scanner.dart` 的有声书分支（架构重构 E1：以前只在无头服务端
/// `LibraryScanner` 里有一份，搬进引擎后两个宿主共用）。
///
/// 每个「含音频的目录」（`CD1` / `Disc 2` 这类分碟子目录并进上一层）或来源根下散放的
/// 单个音频文件算一本，目录里可选的 EPUB / 字幕一起交给引擎同一套判据
/// （`classifyDiscoveryDirectory`，与代下载入库同源）：EPUB + 字幕 + 音频走对齐落库
/// （`alignAndPersistAudiobook`），字幕 + 音频成独立字幕书（`importStandaloneSubtitleBook`），
/// 只有音频的记进 [AudiobookSourceTally.needSubtitle]——扫描不自动转录。音频是**引用导入**
/// （留在来源根、库里记原路径）。正文行带 `sourceId`、记进来源扫描索引（引擎
/// [SourceEntryIndex]，`media_uid` = 正文书 `epub_books.uid`），对账与书来源同一套（[pruneAudiobookSourceRows]）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart';
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart'
    show CueFileSplitFailed;
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show
        BookAudiobookPairing,
        BookAudiobookPairingPlan,
        isAudiobookDiscFolderName,
        pairBooksWithAudiobooks;
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart'
    show audiobookTitleForAudioPaths;
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/media/source_library/book_library_prune.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/sync/ttu_filename.dart' show sanitizeTtuFilename;

/// 一个书 / 漫画 / 有声书来源本轮扫描的「认领」：来源成员工作集、本轮扫描计划见到的源
/// （rel 形态，收尾时 [SourceEntryIndex.save] 据此标出缺失）与导入前已被认领的书 uid
/// （对账基线，本轮新导入的书不进分母）。
typedef SourceClaims = ({
  SourceEntryIndex index,
  Set<String> found,
  Set<String> baseline,
});

/// 有声书来源一次扫描的结局。
class AudiobookSourceTally {
  AudiobookSourceTally(this.claims);

  final SourceClaims claims;
  int added = 0;
  int updated = 0;
  int skipped = 0;

  /// 只有音频、没有字幕的书数（没导入：扫描不自动转录）。
  int needSubtitle = 0;

  /// 本轮划出来的书（目录 / 散放音频文件）。
  final List<String> discovered = <String>[];
  final List<String> failedPaths = <String>[];
  Object? firstError;

  /// 导入 / 更新成功了、但单时间轴字幕的 cue 没能分到各音频文件（有文件探不出时长，
  /// cue 留在第 0 个文件，BUG-5957）的书（目录 / 散放音频文件路径）。扫描结果按
  /// 部分失败报出来：书能打开，但第 2 个文件起的句子对不上。
  final List<String> cuesNotSplitPaths = <String>[];

  /// 第一本 cue 没分成的书的原因（[CueFileSplitFailed.reason]）。
  String? firstCuesNotSplitReason;

  void _noteCuesNotSplit(String path, CueFileSplitFailed? failure) {
    if (failure == null) return;
    cuesNotSplitPaths.add(path);
    firstCuesNotSplitReason ??= failure.reason;
  }

  void _fail(String path, Object error, StackTrace stack) {
    failedPaths.add(path);
    firstError ??= error;
    engineLog.log('SourceLibraryScanner.audiobook', error, stack);
  }
}

/// 扫描一个有声书来源：按 [planAudiobookFolders] 逐本导入并记进来源成员表（rel = 书目录 /
/// 散放音频文件的相对路径）。索引里已有、书还在库的不再导入，而是按目录签名
/// （[_AudiobookFolderState]）判断音频 / 字幕变没变，变了就地更新
/// （[_refreshAudiobookFolder]）；同名书已在库（别的来源 / 手动导入 / 代下载）一律
/// 跳过、不认领——那本书不是这个来源导入的，来源不替用户改它——只记下这个目录就是那一本
/// （[SourceEntryIndex.link]）。单本失败只记进
/// [AudiobookSourceTally.failedPaths]，不中断整批。
///
/// [files] 是本轮列目录（已滤掉系统 / 垃圾条目）得到的文件路径；[onBegin] 在划完书、
/// 导入开始前调一次（总数 = 划出的书数），[onItem] 在每本开始前调。
Future<AudiobookSourceTally> importAudiobookSource({
  required FushiDatabase db,
  required SourceLibraryRow source,
  required List<String> files,
  required String subtitleLanguage,
  void Function(int total)? onBegin,
  void Function(String path)? onItem,
}) async {
  final String rootPath = source.rootPath;
  final List<AudiobookFolder> planned = planAudiobookFolders(
    rootPath: rootPath,
    files: files,
  );
  final Map<String, String> unitByMember = <String, String>{
    for (final AudiobookFolder folder in planned)
      for (final String file in folder.files)
        bookSourceRelPath(rootPath, file): bookSourceRelPath(
          rootPath,
          folder.path,
        ),
  };
  // 用户从书架移除过的书目录：不再自动加回来。
  final Set<String> dismissed = await settleSourceDismissals(
    db,
    sourceId: source.id,
    units: <String, String>{
      for (final AudiobookFolder folder in planned)
        bookSourceRelPath(rootPath, folder.path): folder.path,
    },
    isLocal: true,
    unitOfMember: (String rel) => unitByMember[rel],
  );
  final List<AudiobookFolder> folders = <AudiobookFolder>[
    for (final AudiobookFolder folder in planned)
      if (!dismissed.contains(bookSourceRelPath(rootPath, folder.path))) folder,
  ];
  final SourceEntryIndex index = await SourceEntryIndex.load(
    db,
    source.id,
    SourceLibraryKind.audiobook,
  );
  index.retainUids(<String>{
    for (final BookSourceRow r in await loadBookSourceRows(db))
      if (r.uid.isNotEmpty) r.uid,
  });
  final AudiobookSourceTally tally = AudiobookSourceTally((
    index: index,
    found: <String>{},
    baseline: index.uids,
  ));
  int untracked = 0;
  // 本轮见到的源一开始就全部记下：中途失败 / 被取消时收尾标缺失也只按计划算，不会把
  // 还没轮到的书目录当成消失。
  tally.claims.found.addAll(<String>[
    for (final AudiobookFolder folder in folders)
      bookSourceRelPath(rootPath, folder.path),
  ]);
  onBegin?.call(folders.length);
  try {
    for (final AudiobookFolder folder in folders) {
      onItem?.call(folder.path);
      final String rel = bookSourceRelPath(rootPath, folder.path);
      tally.discovered.add(folder.path);
      final String? trackedUid = index.uidOf(rel);
      if (trackedUid != null) {
        try {
          final bool updated = await _refreshAudiobookFolder(
            db,
            rootPath,
            folder,
            rel,
            trackedUid,
            index,
            subtitleLanguage,
            tally,
          );
          if (updated) {
            tally.updated++;
          } else {
            tally.skipped++;
          }
        } on DatabaseWorkCancelledException {
          rethrow;
        } on NativeLibraryUnavailableError {
          rethrow;
        } catch (err, stack) {
          tally._fail(folder.path, err, stack);
        }
        continue;
      }
      try {
        final String? bookKey = await _importAudiobookFolder(
          db,
          folder,
          source.id,
          subtitleLanguage,
          tally,
          onDuplicate: (String title) async {
            final String? uid = await bookUidForKey(
              db,
              sanitizeTtuFilename(title),
            );
            if (uid == null) return;
            index.link(rel, uid);
            await index.persist(db, <String>[rel]);
          },
        );
        if (bookKey == null) continue;
        final String? uid = await bookUidForKey(db, bookKey);
        if (uid == null) {
          // 认领不上（没有正文行）：不记索引，也就永远不会被对账删。
          untracked++;
        } else {
          index
            ..put(rel, uid)
            ..putSignature(
              rel,
              _AudiobookFolderState.of(
                rootPath,
                folder,
                subtitleLanguage,
              ).signature,
            );
          // 认领当场落库：扫描途中用户把这本删了，删除事务才认得出它来自哪个目录。
          await index.persist(db, <String>[rel]);
        }
        tally.added++;
      } on DatabaseWorkCancelledException {
        rethrow;
      } on Exception catch (err, stack) {
        tally._fail(folder.path, err, stack);
      }
    }
  } finally {
    await index.save(db, seen: tally.claims.found);
  }
  if (untracked > 0) {
    engineLog.logDiagnostic(
      'SourceLibraryScanner.audiobook',
      'source ${source.id}: $untracked audiobook(s) have no body row; they are '
          'not tracked and never pruned',
    );
  }
  return tally;
}

/// 导入一本有声书，返回正文 bookKey；没导入（只有音频 / 同名书已在库）返回 null 并记数，同名书
/// 已在库时先把撞上的书名交给 [onDuplicate]。
Future<String?> _importAudiobookFolder(
  FushiDatabase db,
  AudiobookFolder folder,
  int sourceId,
  String subtitleLanguage,
  AudiobookSourceTally tally, {
  required Future<void> Function(String title) onDuplicate,
}) async {
  final DiscoveryImportPlan plan = classifyDiscoveryDirectory(
    DiscoveryMediaKind.audiobook,
    folder.files,
    subtitleLangCode: subtitleLanguage,
  );
  switch (plan) {
    case AlignAudiobookPlan():
      final BookImportLanding landing;
      try {
        landing = await EpubImporter.landFromPath(
          db: db,
          filePath: plan.contentPath,
          fileName: p.basename(plan.contentPath),
          policy: const DuplicatePolicy.skip(),
          sourceId: sourceId,
        );
      } on DuplicateImportCancelledException catch (e) {
        tally.skipped++;
        await onDuplicate(e.title);
        return null;
      }
      final String bookKey = landing.bookKey;
      try {
        final EpubBookRow? row = await db.getEpubBook(bookKey);
        final AudiobookAlignmentResult aligned = await alignAndPersistAudiobook(
          db: db,
          audiobookRepo: AudiobookRepository(db),
          bookKey: bookKey,
          title: row?.title ?? folder.title,
          author: row?.author,
          subtitlePath: plan.subtitlePath,
          audioPaths: plan.audioPaths,
          copyAudio: false,
        );
        tally._noteCuesNotSplit(folder.path, aligned.cuesNotSplit);
      } catch (_) {
        // 对齐没落成：撤掉刚导入的正文，别留一本没有音频的「有声书」，下轮扫描再试。
        await _rollBackBook(db, landing);
        rethrow;
      }
      return bookKey;
    case SubtitleAudiobookPlan():
      final SrtBook book;
      try {
        final StandaloneSubtitleBookImport imported =
            await importStandaloneSubtitleBook(
              db: db,
              repo: SrtBookRepository(db),
              title: folder.title,
              language: BookLanguageEvidence.none,
              subtitlePath: plan.subtitlePath,
              audioPaths: plan.audioPaths,
              copyAudio: false,
              policy: const DuplicatePolicy.skip(),
              scannedBySource: sourceId,
            );
        book = imported.book;
        tally._noteCuesNotSplit(folder.path, imported.cuesNotSplit);
      } on DuplicateImportCancelledException catch (e) {
        tally.skipped++;
        await onDuplicate(e.title);
        return null;
      }
      if (book.bookKey.isEmpty) {
        // 字幕解析不出 cue：引擎照对话框的老规矩落一条没有正文的字幕书，但它没有
        // 正文行、进不了来源索引，来源每扫一次就会再落一条。撤掉、记成错误，字幕
        // 修好后下轮扫描照常导入。
        await rollbackStandaloneSubtitleBook(
          db: db,
          repo: SrtBookRepository(db),
          uid: book.uid,
          body: null,
          savedBook: true,
          persistDir: await AudiobookStorage.persistDirOf(book.uid),
        );
        throw FormatException(
          'subtitle has no cues, not imported: ${plan.subtitlePath}',
        );
      }
      await (db.update(db.epubBooks)
            ..where(($EpubBooksTable t) => t.bookKey.equals(book.bookKey)))
          .write(EpubBooksCompanion(sourceId: Value<int?>(sourceId)));
      return book.bookKey;
    case TranscribeAudiobookPlan():
      tally.needSubtitle++;
      engineLog.logDiagnostic(
        'SourceLibraryScanner.audiobook',
        '${folder.path}: audio only, no subtitle; not imported',
      );
      return null;
    default:
      return null;
  }
}

/// 已导入的有声书目录重扫：签名（[_AudiobookFolderState.signature]）没变就什么都
/// 不做（只花目录枚举与字幕的一次 stat）；变了才去比库里的行、就地更新，返回是否
/// 真的改了库。写入一律走 app 同一组引擎入口：
///
/// - 正文书的配音（身份绑定 [BookTextBinding]，含只剩配对行、没有 `audiobooks` 行的，
///   写入时补回那一行）：换字幕 = [alignAndPersistAudiobook]（app「换字幕」同一函数，
///   连同当前音频清单重新对齐）；只换音频 = [replaceAudiobookAudio]（单时间轴字幕 +
///   多个文件时它按新音频重新对齐、把 cue 按各文件实测时长重新分配，BUG-4279；其余
///   情况 cue 不动）。
/// - 独立字幕书（[StandaloneSrtTextBinding]）：[reimportSrtBook]（字幕书「重新导入」
///   同一函数，换字幕连带按新 cue 重建正文）。
///
/// 音频一律引用导入（`copyAudio: false`）。删掉的分段随新清单一起消失（整本的音频
/// 都没了 = 目录不再算书，归对账回收）；进度键（bookKey / 字幕书 uid）不变，播放
/// 进度按 `replaceAudio` 的判据保留或归零（断点所在文件及其之前的没变就保留）。
/// 目录里的字幕被删掉时保留库里那份已导入的副本、只跟音频——删字幕不该把一本能读
/// 的书变哑。目录换了形态（独立字幕书的目录里新放了 EPUB）不转换：只按新清单更新
/// 音频 / 字幕，EPUB 忽略。
Future<bool> _refreshAudiobookFolder(
  FushiDatabase db,
  String rootPath,
  AudiobookFolder folder,
  String rel,
  String uid,
  SourceEntryIndex index,
  String subtitleLanguage,
  AudiobookSourceTally tally,
) async {
  final _AudiobookFolderState state = _AudiobookFolderState.of(
    rootPath,
    folder,
    subtitleLanguage,
  );
  final String? recorded = index.signatureOf(rel);
  if (recorded == state.signature) return false;

  final EpubBookRow? body = await db.getEpubBookByUid(uid);
  if (body == null) return false;
  final String bookKey = body.bookKey;
  final AudiobookRepository audiobookRepo = AudiobookRepository(db);
  final SrtBookRepository srtRepo = SrtBookRepository(db);
  // 正文书名下的有声书按单一身份取（v183 I1）。「是哪一种」只看身份绑定，不看
  // 「有没有 audiobooks 行」：只剩配对行的 EPUB 有声书没有那一行，照样是正文书的
  // 配音——按行分派会把它当独立字幕书，`reimportSrtBook` 把扁平 cue 写进正文命名空间、
  // 副本落进配对 uid 的持久目录（与 `registrationForBook` 判出的种类相反）。
  final AudiobookSessionRecord? record = await audiobookRepo.resolveReaderBook(
    bookKey,
  );
  if (record == null) {
    // 正文还在、有声书部分已被用户拆掉：不替用户再挂回去。
    index.putSignature(rel, state.signature);
    return false;
  }
  // 现有登记（音频清单 + 库里那份字幕副本）：正文书绑定取 `playbackAudiobook`（与
  // `registrationForBook` 同源，只剩配对行时按配对行登记），独立字幕书取它的 srt 行。
  final ({List<String> audioPaths, String subtitlePath}) stored =
      switch (record.identity.binding) {
        BookTextBinding() => (
          audioPaths: record.playbackAudiobook?.audioPaths ?? const <String>[],
          subtitlePath: record.playbackAudiobook?.alignmentPath ?? '',
        ),
        StandaloneSrtTextBinding() => (
          audioPaths: record.srtBook?.audioPaths ?? const <String>[],
          subtitlePath: record.srtBook?.srtPath ?? '',
        ),
      };
  final List<String> storedAudio = stored.audioPaths;
  bool audioChanged = storedAudio.length != state.audioPaths.length;
  for (int i = 0; !audioChanged && i < storedAudio.length; i++) {
    audioChanged = !p.equals(storedAudio[i], state.audioPaths[i]);
  }
  final String? subtitle = state.subtitlePath;
  final bool subtitleChanged =
      subtitle != null &&
      (recorded != null
          ? !_AudiobookFolderState.sameSubtitle(recorded, state.signature)
          : !await _sameFileBytes(subtitle, stored.subtitlePath));
  if (subtitle == null) {
    engineLog.logDiagnostic(
      'SourceLibraryScanner.audiobook',
      '${folder.path}: no usable subtitle in the folder; '
          'keeping the imported copy',
    );
  }

  switch (record.identity.binding) {
    case BookTextBinding(bookKey: final String textBookKey):
      // 写入口按正文 bookKey：只剩配对行时由 `ensureAudiobook` 接过配对行登记补回
      // audiobooks 行，cue 走 EPUB 对齐，持久目录按 bookKey。
      if (subtitleChanged) {
        final AudiobookAlignmentResult aligned = await alignAndPersistAudiobook(
          db: db,
          audiobookRepo: audiobookRepo,
          bookKey: textBookKey,
          title: body.title,
          author: body.author,
          subtitlePath: subtitle,
          audioPaths: state.audioPaths,
          copyAudio: false,
        );
        tally._noteCuesNotSplit(folder.path, aligned.cuesNotSplit);
      } else if (audioChanged) {
        final AudiobookAudioReplacement replaced = await replaceAudiobookAudio(
          db: db,
          bookKey: textBookKey,
          audioPaths: state.audioPaths,
          copyAudio: false,
        );
        tally._noteCuesNotSplit(folder.path, replaced.cuesNotSplit);
      }
    case StandaloneSrtTextBinding(:final String srtUid):
      if (audioChanged || subtitleChanged) {
        final SrtBookReimportOutcome reimported = await reimportSrtBook(
          db: db,
          repo: srtRepo,
          uid: srtUid,
          audioPaths: audioChanged ? state.audioPaths : null,
          subtitlePath: subtitleChanged ? subtitle : null,
          copyAudio: false,
        );
        tally._noteCuesNotSplit(folder.path, reimported.cuesNotSplit);
      }
  }
  index.putSignature(rel, state.signature);
  if (!audioChanged && !subtitleChanged) return false;
  engineLog.logDiagnostic(
    'SourceLibraryScanner.audiobook',
    '${folder.path}: updated in place (audio '
        '${audioChanged ? '${storedAudio.length} -> ${state.audioPaths.length} file(s)' : 'unchanged'}'
        ', subtitle ${subtitleChanged ? 'replaced' : 'unchanged'})',
  );
  return true;
}

/// 旧版索引（还没有签名）第一次重扫时判字幕变没变：源字幕与库里那份持久副本逐字节
/// 比。字幕是 KB～MB 级文本，且只在没有签名的那一次比，之后走签名。副本不在算变了。
Future<bool> _sameFileBytes(String source, String copy) async {
  if (copy.isEmpty) return false;
  final File a = File(source);
  final File b = File(copy);
  if (!await a.exists() || !await b.exists()) return false;
  return filesHaveSameContent(a, b);
}

Future<void> _rollBackBook(FushiDatabase db, BookImportLanding landing) async {
  final EpubBookRow? row = await db.getEpubBook(landing.bookKey);
  if (!await landing.rollBack(db)) return;
  // 解压目录、有声书持久目录都由受管文件账本回收（删行触发器释放引用，回收器删；持久目录
  // 按书键派生登记，BUG-5825）；这里只删派生缓存。
  final String extractDir = rootRegistry.localPathOrEmpty(row?.extractDir);
  if (extractDir.isNotEmpty) await deleteEpubImageIndexCache(extractDir);
}

/// 有声书来源的对账：书来源同一套 [pruneMissingBookRows]（源 = 书目录 / 散放音频文件）。
/// 被删书在 `<documents>/audiobooks/` 下的持久目录（只放字幕副本；音频是引用导入，留在
/// 来源根原处，不碰）是这些行的受管文件，删行后由回收器删（BUG-5825）。扫描对账与
/// 「移除并清理」共用。
///
/// [index] 必须已由本轮扫描收尾（按与扫描同一份列目录 + [planAudiobookFolders] 给出的
/// 现存源，[SourceEntryIndex.save] 带 `seen`）。
Future<LibraryPruneReport> pruneAudiobookSourceRows({
  required FushiDatabase db,
  required int sourceId,
  required Directory root,
  required SourceEntryIndex index,
  Set<String>? baselineBookUids,
  LibraryPruneThreshold threshold = const LibraryPruneThreshold(),
  bool force = false,
}) => pruneMissingBookRows(
  db: db,
  sourceId: sourceId,
  root: root,
  kind: SourceLibraryKind.audiobook,
  index: index,
  baselineBookUids: baselineBookUids,
  threshold: threshold,
  force: force,
);

/// 一个有声书目录此刻的「入库形态」：引擎判据（`classifyDiscoveryDirectory`，与首次
/// 导入同一套）挑出的音频清单（自然序）与字幕，外加廉价的目录签名。
///
/// 签名 = 音频相对路径清单 + 字幕相对路径 + 字幕的「字节数 + 修改时刻」。音频只比
/// 路径、不比内容：音频是引用导入，同名文件被换掉库里本来就指着新文件，不需要动库，
/// 也就不必为几百 MB 的音频算哈希。字幕是导入时拷进持久目录的副本，换了内容必须重新
/// 解析，所以带上它的 stat（不读内容）。EPUB 不进签名：EPUB 有声书换正文是另一回事
/// （重新导入书），重扫不碰。
class _AudiobookFolderState {
  const _AudiobookFolderState({
    required this.audioPaths,
    required this.subtitlePath,
    required this.signature,
  });

  factory _AudiobookFolderState.of(
    String rootPath,
    AudiobookFolder folder,
    String subtitleLanguage,
  ) {
    final DiscoveryImportPlan plan = classifyDiscoveryDirectory(
      DiscoveryMediaKind.audiobook,
      folder.files,
      subtitleLangCode: subtitleLanguage,
    );
    final (List<String> audio, String? subtitle) = switch (plan) {
      AlignAudiobookPlan() => (plan.audioPaths, plan.subtitlePath),
      SubtitleAudiobookPlan() => (plan.audioPaths, plan.subtitlePath),
      TranscribeAudiobookPlan() => (plan.audioPaths, null),
      _ => (const <String>[], null),
    };
    return _AudiobookFolderState(
      audioPaths: audio,
      subtitlePath: subtitle,
      signature: jsonEncode(<String, Object?>{
        'audio': <String>[
          for (final String a in audio) bookSourceRelPath(rootPath, a),
        ],
        if (subtitle != null) 'sub': bookSourceRelPath(rootPath, subtitle),
        if (subtitle != null)
          'subFp': localSourceContentFingerprint(subtitle) ?? '',
      }),
    );
  }

  /// 引擎挑出的音频（绝对路径，播放顺序）。
  final List<String> audioPaths;

  /// 引擎挑出的字幕；目录里没有可用字幕时为 null。
  final String? subtitlePath;

  /// 存进来源成员表的单元签名（[SourceEntryIndex.putSignature]）。
  final String signature;

  /// 两份签名里的字幕（路径 + stat）是否相同；读不懂的签名按「变了」处理。
  static bool sameSubtitle(String a, String b) {
    try {
      final Object? ja = jsonDecode(a);
      final Object? jb = jsonDecode(b);
      if (ja is! Map<String, dynamic> || jb is! Map<String, dynamic>) {
        return false;
      }
      return ja['sub'] == jb['sub'] && ja['subFp'] == jb['subFp'];
    } on FormatException {
      return false;
    }
  }
}

/// 有声书来源里的一本：[path] 是书目录（或来源根下散放的单个音频文件），[files] 是交给
/// `classifyDiscoveryDirectory` 的音频 + 可选 EPUB / 字幕（绝对路径）。
class AudiobookFolder {
  const AudiobookFolder({
    required this.path,
    required this.title,
    required this.files,
  });

  final String path;
  final String title;
  final List<String> files;
}

/// 有声书文件名 / 目录名末尾的 `[ASIN]` 不是书名（与引擎 `audiobookTitleForAudioPaths` 同口径）。
String _stripAsin(String raw) {
  final String title = raw
      .replaceFirst(RegExp(r'\s*\[[A-Z0-9]{10}\]$'), '')
      .trim();
  return title.isEmpty ? raw : title;
}

/// 把有声书来源根 [rootPath] 下列出的 [files] 划成一本本书（纯函数，按路径排序）：
/// - 直接含音频文件的目录算一本；目录名形如分碟（引擎 [isAudiobookDiscFolderName]，书架
///   文件夹导入的有声书配对同一条判据）且不在来源根正下方时并进上一层
///   （`书名/CD1/01.mp3` + `书名/CD2/…` 是一本「书名」）；
/// - 来源根正下方散放的音频文件各算一本，同主名的 EPUB / 字幕跟它走；
/// - 只收音频、EPUB 与字幕（[kDiscoverySubtitleExtensions]）——`.txt` 说明文件不能被
///   当成正文。没有音频的目录不算书；
/// - 不在任何一本书目录里的 EPUB（书 `D/X.epub` 旁边是音频子目录 `D/X/`、`D/Vol.1/` 这类）
///   按书架文件夹导入**同一套**配对规则（引擎 `pairBooksWithAudiobooks` 的 R2 同名子目录 /
///   R3 卷号 / R4 独卷目录，拍板 design-arch-audiobook-kind）认领一本还没有 EPUB 的书目录，
///   并进那本的文件清单，交给 `classifyDiscoveryDirectory` 走对齐落库。书的身份（[path]）
///   仍是音频所在的书目录，配上 EPUB 不改身份。配对要横跨多本书目录（R4 认领根下好几个
///   散放音频）或冲突时不配（宁可漏配，与书架同一口径）；R5（按 EPUB `dc:title`）要先导入
///   才知道标题，有声书来源不导入没配上的 EPUB，所以不跑 R5。
List<AudiobookFolder> planAudiobookFolders({
  required String rootPath,
  required List<String> files,
}) {
  final String root = p.normalize(p.absolute(rootPath));
  final List<AudiobookFolder> folders = _planAudioFolders(
    root: root,
    files: files,
  );
  return _pairLooseBooks(root: root, files: files, folders: folders);
}

/// 有声书来源里的有声书字幕 / EPUB / 音频判据（[planAudiobookFolders] 的两步共用）。
bool _isAudiobookAudio(String path) =>
    AudiobookStorage.audioExtensions.contains(p.extension(path).toLowerCase());

bool _isAudiobookEpub(String path) => isEpubContainerPath(path);

bool _isAudiobookSubtitle(String path) =>
    kDiscoverySubtitleExtensions.contains(p.extension(path).toLowerCase());

/// 把不在任何书目录里的 EPUB 按书架配对规则（R2–R4）并进还没有 EPUB 的书目录。
List<AudiobookFolder> _pairLooseBooks({
  required String root,
  required List<String> files,
  required List<AudiobookFolder> folders,
}) {
  final Set<String> inFolders = <String>{
    for (final AudiobookFolder folder in folders) ...folder.files,
  };
  final List<String> epubs = <String>[
    for (final String f in files)
      if (_isAudiobookEpub(f)) p.normalize(p.absolute(f)),
  ];
  final List<String> looseBooks = <String>[
    for (final String epub in epubs)
      if (!inFolders.contains(epub)) epub,
  ];
  if (looseBooks.isEmpty) return folders;
  // 只有还没有 EPUB 的书目录可被认领；已有 EPUB 的书目录里的书只参与 R4 的「这层恰好
  // 一本书」计数（与书架 R1 已配上的书同一角色）。
  final List<AudiobookFolder> claimable = <AudiobookFolder>[
    for (final AudiobookFolder folder in folders)
      if (!folder.files.any(_isAudiobookEpub)) folder,
  ];
  final BookAudiobookPairingPlan plan = pairBooksWithAudiobooks(
    unpairedBookPaths: looseBooks,
    pairedBookPaths: <String>[
      for (final String epub in epubs)
        if (inFolders.contains(epub)) epub,
    ],
    unclaimedAudioPaths: <String>[
      for (final AudiobookFolder folder in claimable)
        ...folder.files.where(_isAudiobookAudio),
    ],
    subtitlePaths: <String>[
      for (final String f in files)
        if (_isAudiobookSubtitle(f)) p.normalize(p.absolute(f)),
    ],
    // 只用配对结果里的「哪本书配哪些音频」；字幕由 `classifyDiscoveryDirectory` 按导入时
    // 的字幕语言在书目录的清单里挑，这里不定语言。
    subtitleLangCode: '',
  );
  final Map<String, AudiobookFolder> byPath = <String, AudiobookFolder>{
    for (final AudiobookFolder folder in folders) folder.path: folder,
  };
  for (final BookAudiobookPairing pairing in plan.byBook.values) {
    final Set<String> audio = pairing.audioPaths.toSet();
    final List<AudiobookFolder> covering = <AudiobookFolder>[
      for (final AudiobookFolder folder in claimable)
        if (folder.files.any(audio.contains)) folder,
    ];
    // 恰好认领一本书目录的全部音频才并：横跨多本（身份会变）或只拿走一部分都不配。
    if (covering.length != 1) continue;
    final AudiobookFolder target = covering.single;
    final Set<String> targetAudio = target.files
        .where(_isAudiobookAudio)
        .toSet();
    if (targetAudio.length != audio.length || !targetAudio.containsAll(audio)) {
      continue;
    }
    byPath[target.path] = AudiobookFolder(
      path: target.path,
      title: target.title,
      files: <String>[
        ...target.files,
        pairing.bookPath,
        // 书旁与书同主名的字幕（配对挑中的、且不在书目录里）跟书走。
        if (pairing.subtitlePath case final String sub
            when !target.files.contains(sub))
          sub,
      ],
    );
  }
  return <AudiobookFolder>[
    for (final AudiobookFolder folder in folders) byPath[folder.path]!,
  ];
}

/// [planAudiobookFolders] 第一步：按音频所在目录划书（分碟并进上一层、根下散放音频各一本）。
List<AudiobookFolder> _planAudioFolders({
  required String root,
  required List<String> files,
}) {
  bool isAudio(String path) => _isAudiobookAudio(path);
  bool isSide(String path) =>
      _isAudiobookEpub(path) || _isAudiobookSubtitle(path);

  final List<String> kept = <String>[
    for (final String f in files)
      if (isAudio(f) || isSide(f)) p.normalize(p.absolute(f)),
  ]..sort();
  final Set<String> audioDirs = <String>{
    for (final String f in kept)
      if (isAudio(f) && !p.equals(p.dirname(f), root)) p.dirname(f),
  };
  // 分碟目录的上一层（不是分碟目录 / 就在来源根正下方时为 null）。
  String? discParentOf(String dir) {
    final String parent = p.dirname(dir);
    if (p.equals(parent, root) || !isAudiobookDiscFolderName(p.basename(dir))) {
      return null;
    }
    return parent;
  }

  final Set<String> unitDirs = <String>{
    for (final String d in audioDirs) discParentOf(d) ?? d,
  };
  // 目录 → 它所属的书目录（null = 不属于任何一本）：书目录自己，或书目录下的分碟目录。
  String? unitOf(String dir) {
    if (unitDirs.contains(dir)) return dir;
    final String? parent = discParentOf(dir);
    return parent != null && unitDirs.contains(parent) ? parent : null;
  }

  final Map<String, List<String>> byUnit = <String, List<String>>{};
  final List<String> looseAudio = <String>[];
  for (final String f in kept) {
    final String dir = p.dirname(f);
    if (p.equals(dir, root)) {
      if (isAudio(f)) looseAudio.add(f);
      continue;
    }
    final String? unit = unitOf(dir);
    if (unit != null) (byUnit[unit] ??= <String>[]).add(f);
  }
  final List<AudiobookFolder> out = <AudiobookFolder>[
    for (final MapEntry<String, List<String>> e in byUnit.entries)
      if (e.value.any(isAudio))
        AudiobookFolder(
          path: e.key,
          title: _stripAsin(p.basename(e.key)),
          files: e.value,
        ),
  ];
  for (final String audio in looseAudio) {
    final String stem = p.basenameWithoutExtension(audio);
    out.add(
      AudiobookFolder(
        path: audio,
        title: audiobookTitleForAudioPaths(<String>[audio]),
        files: <String>[
          audio,
          for (final String f in kept)
            if (isSide(f) &&
                p.equals(p.dirname(f), root) &&
                p.basenameWithoutExtension(f) == stem)
              f,
        ],
      ),
    );
  }
  out.sort((AudiobookFolder a, AudiobookFolder b) => a.path.compareTo(b.path));
  return out;
}
