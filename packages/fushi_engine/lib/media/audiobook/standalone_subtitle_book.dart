/// 独立字幕书：只有字幕（+ 可选音频）、没有正文时，用字幕行生成 EPUB 当正文，
/// 落一条带音频的 `SrtBook`。
///
/// 原先是 `BookImportDialog._importSubtitleBook` 的私有实现；发现页自动入库
/// （字幕 + 音频的包、设备端转录的产物）要同一条路，抽到这里成为唯一真相，
/// 对话框改调本函数。UI 相关的东西（文案、同名书弹窗、封面抽取）经参数注入。
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/keyed_serial.dart';
import 'package:fushi_engine/media/audiobook/audiobook_chapter_probe.dart';
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart'
    show discardIntoManagedReclaim;
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart';
import 'package:fushi_engine/media/audiobook/subtitle_body_anchor_remap.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
import 'package:fushi_engine/media/source_library/book_library_prune.dart'
    show bookUidForKey;
import 'package:fushi_engine/models/content_language.dart'
    show resolveContentLanguage;
// 调用方都要组语言证据，跟着本库一起出去。
export 'package:fushi_engine/media/import/generated_book_language.dart'
    show BookLanguageEvidence;
import 'package:path/path.dart' as p;

/// 导入进行到哪一步（调用方翻译成文案）。
enum StandaloneSubtitleBookStep {
  parsing,
  buildingEpub,
  importingEpub,
  persisting,
  copyingFile,
  saving,
  done,
}

/// 进度回调：[fileName] 只在 [StandaloneSubtitleBookStep.copyingFile] 时给。
typedef StandaloneSubtitleBookProgress =
    void Function(
      double fraction,
      StandaloneSubtitleBookStep step,
      String? fileName,
    );

/// [importStandaloneSubtitleBook] 的结果。
class StandaloneSubtitleBookImport {
  const StandaloneSubtitleBookImport({
    required this.book,
    required this.cuesNotSplit,
    required this.body,
  });

  /// 落库的字幕书。
  final SrtBook book;

  /// 单时间轴字幕 + 多个音频文件、却有文件探不出时长：落库的 cue 留在第 0 个文件、
  /// 全书时间（BUG-5957）。null = cue 已正确归文件或不需要归。字幕书没有健康度列，
  /// 调用方必须把它报给用户 / 写进任务结果。
  final CueFileSplitFailed? cuesNotSplit;

  /// 正文 EPUB 落到了哪一行；null = 没有正文。之后还要失败回滚的调用方把它交给
  /// [rollbackStandaloneSubtitleBook]。
  final BookImportLanding? body;
}

/// 导入一本独立字幕书，返回落库的 [SrtBook] 与 cue 归文件的结果
/// （[StandaloneSubtitleBookImport]）。
///
/// - [policy]：正文 EPUB 同名时的处置。取消/跳过以
///   `DuplicateImportCancelledException` 冒泡，**不会**落任何行。
/// - [copyAudio]：false = 引用原始路径（桌面「不复制」模式）。
/// - [persistCover]：拿到持久目录后写封面，返回封面路径（写不了返回 null）。
/// - [tempDir]：生成 EPUB 的临时目录；缺省取 `enginePaths` 的临时根。
/// - [cueTransform]：解析出 cue 之后、生成正文与落库之前对 cue 做一次改写。远端
///   （流式）音频用它把整本书时间轴上的字幕按音轨切成各文件内的本地时间；缺省不改。
///
/// [adoptSubtitleFile]：[subtitlePath] 是调用方放在 [AudiobookStorage.stagingDir]
/// 里的暂存文件（如从服务器下载的字幕），持久化时 rename 进持久目录
/// （[AudiobookStorage.adoptFile]）而不是复制，导入成功后它就不在原处了，调用方
/// 不用再清理；导入失败时它可能还在暂存目录（未被接管）或已随回滚删掉，调用方在
/// 失败路径上删掉仍在的那份。
///
/// 正文 EPUB 落库之后任何一步失败，都由 [rollbackStandaloneSubtitleBook] 撤掉
/// 已落的 SrtBook、正文 EPUB 与持久目录再抛，不留孤儿行。
///
/// [subtitlePath] 为 null = 没有字幕（纯听书）：不解析、不落字幕文件，但仍生成一份
/// 只有标题的正文 EPUB，阅读器才打得开；之后补字幕走 `reimportSrtBook`，它会重建正文。
///
/// [language]：调用方手上的语言证据（用户选的 / 来源元数据）。正文的语言由
/// [resolveGeneratedBookLanguage] 在它之上再看字幕文件名标记与 cue 文字定，写进正文
/// EPUB 的 `dc:language`（= 本书的语言列）；判不出就标未知，不默认日语（BUG-6354）。
///
/// [scannedBySource]：由有声书来源扫描导入时是那个来源（认领由扫描自己记）；其余导入留空，
/// 音频落在来源文件夹里的在这里记下它对应哪一条。
///
/// 字幕解析出 0 条 cue 时与对话框历史行为一致：不生成正文，仍落一条只有字幕
/// 与音频的书（`bookKey` 为空串）。需要「0 条即失败」语义的调用方（转录产物）
/// 自己在调用前判。
Future<StandaloneSubtitleBookImport> importStandaloneSubtitleBook({
  required FushiDatabase db,
  required SrtBookRepository repo,
  required String title,
  String? author,
  required BookLanguageEvidence language,
  String? subtitlePath,
  bool adoptSubtitleFile = false,
  List<String> audioPaths = const <String>[],
  bool copyAudio = true,
  required DuplicatePolicy policy,
  Directory? tempDir,
  Future<String?> Function(Directory persistDir)? persistCover,
  List<AudioCue> Function(List<AudioCue> cues)? cueTransform,
  StandaloneSubtitleBookProgress? onProgress,
  int? scannedBySource,
}) async {
  void report(double f, StandaloneSubtitleBookStep step, [String? name]) =>
      onProgress?.call(f, step, name);

  final String uid = 'srtbook_${DateTime.now().millisecondsSinceEpoch}';
  report(0.1, StandaloneSubtitleBookStep.parsing);

  final List<AudioCue> parsed = subtitlePath == null
      ? const <AudioCue>[]
      : await parseCuesForFormat(File(subtitlePath), uid, 0);
  // 有 cueTransform 的调用方（Audiobookshelf：按服务器音轨偏移切）自己管 cue 归哪
  // 条轨；其余按本机音频的实测时长切（BUG-4279，单时间轴字幕 + 多个音频文件）。
  final List<AudioCue> cues;
  CueFileSplitFailed? cuesNotSplit;
  if (cueTransform != null) {
    cues = cueTransform(parsed);
  } else if (subtitlePath == null) {
    cues = parsed;
  } else {
    final CueFileSplitOutcome split =
        await splitSingleTimelineCuesAcrossAudioFiles(
          cues: parsed,
          subtitlePath: subtitlePath,
          audioPaths: audioPaths,
        );
    switch (split) {
      case CueFileSplitNotNeeded(cues: final List<AudioCue> kept):
        cues = kept;
      case CueFileSplitDone(cues: final List<AudioCue> placed):
        cues = placed;
      case CueFileSplitFailed(cues: final List<AudioCue> kept):
        cues = kept;
        cuesNotSplit = split;
        engineLog.logDiagnostic(
          'importStandaloneSubtitleBook',
          '$uid: ${split.reason}',
        );
    }
  }
  fushiDebugPrint('[fushi-import] subtitleBook: parsed ${cues.length} cues');
  // 正文 EPUB 的 dc:language 与 SrtBooks.language 同一个值：字幕书开着音频读时
  // 阅读器读后者（`_applySrtBookLanguage`），卡菜单改的也是后者。
  final String? bodyLanguage = resolveGeneratedBookLanguage(
    language.withSourceFileName(subtitlePath),
    sampleText: <String>[for (final AudioCue cue in cues) cue.text],
  );

  BookImportLanding? body;
  if (cues.isNotEmpty || subtitlePath == null) {
    try {
      report(0.3, StandaloneSubtitleBookStep.buildingEpub);
      body = await importGeneratedSubtitleBody(
        db: db,
        uid: uid,
        title: title,
        author: author,
        language: bodyLanguage,
        cues: cues,
        audioPaths: audioPaths,
        policy: policy,
        tempDir: tempDir,
        onConverted: () =>
            report(0.5, StandaloneSubtitleBookStep.importingEpub),
      );
      fushiDebugPrint(
        '[fushi-import] subtitleBook: EPUB import done, key=${body.bookKey}',
      );
    } on DuplicateImportCancelledException {
      // 取消/跳过必须冒泡到顶层中止整次导入，不能被吞成 bookKey='' 继续。
      rethrow;
    } catch (e, stack) {
      // BUG-439：坏 EPUB（FormatException 等）以前在这里被吞掉、bookKey 留空串，
      // 下面仍无条件 save 出一条没有 EpubBooks 行的孤儿 SrtBook 壳行——书架有卡
      // 却打不开（reader 定位磁盘返回 exists:false → book_file_not_found）。
      // EPUB 是字幕书的正文载体，载体生成/导入失败这本书就不可读，必须让整次
      // 导入失败而不是落孤儿壳行。与上面的取消同理冒泡到顶层报错。
      engineLog.log('importStandaloneSubtitleBook.epubImport', e, stack);
      rethrow;
    }
  }

  final String bookKey = body?.bookKey ?? '';

  // 正文 EPUB 此时已经落库。之后任何一步（持久化字幕 / 音频、封面、落 SrtBook 与
  // cue）失败都要撤掉已落的东西再抛：否则库里留一条没有 SrtBook 的正文孤儿行，
  // 持久目录里留着已复制 / 已接管的文件，用户却只看到「导入失败」。
  Directory? persistDir;
  bool savedBook = false;
  try {
    report(0.7, StandaloneSubtitleBookStep.persisting);
    persistDir = await AudiobookStorage.ensurePersistDir(uid);
    final String persistedSrt = subtitlePath == null
        ? ''
        : adoptSubtitleFile
        ? await AudiobookStorage.adoptFile(
            contentSink: ManagedLedgerContentSink(db),
            File(subtitlePath),
            persistDir,
          )
        : await AudiobookStorage.persistFileWithProgress(
            contentSink: ManagedLedgerContentSink(db),
            File(subtitlePath),
            persistDir,
            onProgress: (int copied, int total) => report(
              0.7,
              StandaloneSubtitleBookStep.copyingFile,
              p.basename(subtitlePath),
            ),
          );

    // 持久目录音频的唯一写入原语（同步成恰好这一组，幂等、不会先删掉自己的源）。
    final List<String> persistedAudioPaths =
        await AudiobookStorage.syncAudioFiles(
          contentSink: ManagedLedgerContentSink(db),
          persistDir,
          audioPaths,
          copy: copyAudio,
          onFile: (String name) =>
              report(0.8, StandaloneSubtitleBookStep.copyingFile, name),
        );

    report(0.9, StandaloneSubtitleBookStep.saving);
    final SrtBook book = SrtBook()
      ..uid = uid
      ..title = title
      ..srtPath = persistedSrt
      ..importedAt = DateTime.now().millisecondsSinceEpoch
      ..bookKey = bookKey
      ..language = bodyLanguage;
    if (persistedAudioPaths.isNotEmpty) {
      book.audioPaths = persistedAudioPaths;
    }
    if (author != null) {
      book.author = author;
    }
    final String? coverPath = await persistCover?.call(persistDir);
    if (coverPath != null) {
      book.coverPath = coverPath;
    }

    fushiDebugPrint(
      '[fushi-import] SrtBook save: uid=$uid title="$title" '
      'bookKey=$bookKey cues=${cues.length}',
    );

    await repo.save(book);
    savedBook = true;
    // cue 没能分到各音频文件的结论随 cue 落在行上（拍板台 pr4882b），书架角标一直看得到。
    await repo.saveCues(
      uid: uid,
      cues: cues,
      cuesNotSplitFiles: cuesNotSplit?.unprobedFileNames,
    );
    if (audioPaths.isNotEmpty) {
      await db.recordImportedSourceFile(
        mediaType: SourceLibraryKind.audiobook.dbValue,
        path: audioPaths.first,
        uid: await bookUidForKey(db, bookKey) ?? '',
        importedBy: scannedBySource,
      );
    }
    report(1, StandaloneSubtitleBookStep.done);
    return StandaloneSubtitleBookImport(
      book: book,
      cuesNotSplit: cuesNotSplit,
      body: body,
    );
  } catch (e, stack) {
    engineLog.log('importStandaloneSubtitleBook.persist', e, stack);
    await rollbackStandaloneSubtitleBook(
      db: db,
      repo: repo,
      uid: uid,
      body: body,
      savedBook: savedBook,
      persistDir: persistDir,
    );
    rethrow;
  }
}

/// [importStandaloneSubtitleBook] 正文落库之后失败时的回滚：删已落的 `SrtBook`
/// （[savedBook]）与本次新建的正文 EPUB 行（[body]；就地恢复的原有行留着），把这本书的持久目录 [persistDir] 交给回收器。每步各自
/// 记日志、不打断后续步骤，原始错误由调用方照常抛出（回滚失败不能盖掉导入失败的真实
/// 原因）。建书成功后外层再失败（如远端绑定写不进去）也走这里，保证同一种回滚只有一份
/// 实现。返回每一步是否都做成了。
///
/// 磁盘上不直接删任何东西（受管区域只有回收器一家删，BUG-5825）：删掉的行的解包目录与
/// 持久目录由删行触发器释放、回收器删；行还没落就失败时持久目录没人登记，经
/// [discardIntoManagedReclaim] 以待删交给回收器。
Future<bool> rollbackStandaloneSubtitleBook({
  required FushiDatabase db,
  required SrtBookRepository repo,
  required String uid,
  required BookImportLanding? body,
  required bool savedBook,
  required Directory? persistDir,
}) async {
  bool complete = true;
  if (savedBook) {
    try {
      await repo.delete(uid);
    } catch (e, stack) {
      complete = false;
      engineLog.log('importStandaloneSubtitleBook.rollbackSrtBook', e, stack);
    }
  }
  if (body != null) {
    try {
      await body.rollBack(db);
    } catch (e, stack) {
      complete = false;
      engineLog.log('importStandaloneSubtitleBook.rollbackEpub', e, stack);
    }
  }
  if (persistDir != null) {
    try {
      await discardIntoManagedReclaim(db, persistDir.path, isDir: true);
    } catch (e, stack) {
      complete = false;
      engineLog.log(
        'importStandaloneSubtitleBook.rollbackPersistDir',
        e,
        stack,
      );
    }
  }
  return complete;
}

/// 字幕书的正文 EPUB 是否由 cue 生成（独立字幕书的正文）。
///
/// EPUB 有声书的配对行也有 bookKey，但那本书的正文是用户自己的 EPUB：用 cue 重新生成
/// 会直接毁掉用户的书。配对行的判据与有声书身份派生同一条（[isPairedSrtBookRow]：uid 带
/// `srtbook_epub_` 前缀即是，含 v182 `bookKeyOverride` 下载沿用对端 uid 的那种），所以
/// 「能不能按 cue 重建 / 在另一台设备上按 cue 再生成正文」只认这里。
bool srtBookHasGeneratedBody({required String uid, required String bookKey}) =>
    bookKey.isNotEmpty && !isPairedSrtBookRow(uid: uid, bookKey: bookKey);

/// 用 [cues] 生成独立字幕书的正文 EPUB 并入库，返回正文落到的行。
///
/// 本机导入（[importStandaloneSubtitleBook]）与互联收包（对端发来的独立字幕书包
/// 不带正文，收端按同一份 cue 再生成）共用这一份。阅读器按**文本相等**把 cue 配回
/// 正文，所以正文只能由与库里 cue 相同的那组 cue 生成。[onConverted] 在 EPUB 文件
/// 写好、开始入库前回调一次（进度用）。
///
/// [audioPaths]：这本书的音频文件（下标 = `AudioCue.audioFileIndex`），章节边界
/// 由它们的内嵌章节标记 / 文件边界决定（[writeGeneratedSubtitleBodyEpub]）；没有
/// 音频（流式书）传空。
///
/// [language]：正文的内容语言（[resolveGeneratedBookLanguage] 的结果，null = 未知）。
Future<BookImportLanding> importGeneratedSubtitleBody({
  required FushiDatabase db,
  required String uid,
  required String title,
  String? author,
  required String? language,
  required List<AudioCue> cues,
  required List<String> audioPaths,
  required DuplicatePolicy policy,
  Directory? tempDir,
  void Function()? onConverted,
}) async {
  final Directory tmp = tempDir ?? scratchSessionDirectory();
  final File epub = File(p.join(tmp.path, 'cues_to_epub_$uid.epub'));
  try {
    await writeGeneratedSubtitleBodyEpub(
      title: title,
      author: author,
      language: language,
      cues: cues,
      audioPaths: audioPaths,
      outputPath: epub.path,
    );
    onConverted?.call();
    return await EpubImporter.landFromPath(
      db: db,
      filePath: epub.path,
      fileName: '${title.replaceAll(RegExp(r'[^\w\s\-]'), '')}.epub',
      policy: policy,
    );
  } finally {
    // 入库时已解包进书目录，库里记的是 fileName，不引用这份临时文件。
    try {
      if (await epub.exists()) await epub.delete();
    } on FileSystemException catch (e, stack) {
      engineLog.log('importGeneratedSubtitleBody.cleanup', e, stack);
    }
  }
}

/// 字幕书可按 cue 重建的正文行；不该重建时返回 null。
///
/// 三道闸门：bookKey 为空（没有正文）、EPUB 有声书的配对行（正文是用户的书，见
/// [srtBookHasGeneratedBody]）、EpubBooks 行不存在（孤儿字幕书，无处可写）。
Future<EpubBookRow?> generatedSubtitleBodyRow(
  FushiDatabase db, {
  required String uid,
  required String bookKey,
}) async {
  if (!srtBookHasGeneratedBody(uid: uid, bookKey: bookKey)) return null;
  return db.getEpubBook(bookKey);
}

/// 用 [cues] 重新生成正文并就地替换 [row] 的解压树与章节元数据。返回是否替换成功；
/// 失败只记日志并返回 false（旧正文已由原子替换回滚复位：cue 与正文暂时对不上，
/// 但书仍可读，比让整次导入失败好）。
///
/// [audioPaths] 同 [importGeneratedSubtitleBody]：首次导入与重建走同一个
/// [writeGeneratedSubtitleBodyEpub]，同样的 cue + 音频得到同样的章节。
///
/// 重建会换掉章节划分（换字幕、分章规则变化），按「章 + 章内偏移」记的书内锚点（阅读位置、
/// 书签、收藏句 / 高亮、收藏词原句、制卡历史）在这里按句子身份迁到新正文
/// （[remapBookBodyAnchors]，拍板台 design-srtbook-body-rebuild-anchor-remap）：本机换
/// 字幕、重新下载、互联收包重建都经本函数，迁移只有这一个入口。迁移失败只记日志，正文
/// 照常算重建成功（锚点留在旧坐标，与没有迁移时一样）。
///
/// 同一本书的重建逐趟排队（[_bodyRebuilds]），后到的一趟看到的旧正文是前一趟写好的那份。
///
/// 正文语言沿用这本字幕书已定的语言（`SrtBooks.language`：导入时定的或用户在卡菜单里
/// 改过的；没有时退 [row] 的语言列），新正文的 `dc:language` / `lang` 与它一致；重建不改
/// 语言列。
Future<bool> rebuildGeneratedSubtitleBody({
  required FushiDatabase db,
  required EpubBookRow row,
  required String uid,
  required String title,
  String? author,
  required List<AudioCue> cues,
  required List<String> audioPaths,
}) => _bodyRebuilds.run(
  row.uid.isEmpty ? row.bookKey : row.uid,
  () => _rebuildGeneratedSubtitleBody(
    db: db,
    row: row,
    uid: uid,
    title: title,
    author: author,
    cues: cues,
    audioPaths: audioPaths,
  ),
);

/// 「读旧正文 → 原子替换 → 按旧正文迁锚点」中间不能插进同一本书的另一趟：两趟都拿同一份
/// 旧正文迁，锚点会被搬两次，落到别的句子上（BUG-7063）。
final KeyedSerial<String> _bodyRebuilds = KeyedSerial<String>();

Future<bool> _rebuildGeneratedSubtitleBody({
  required FushiDatabase db,
  required EpubBookRow row,
  required String uid,
  required String title,
  required String? author,
  required List<AudioCue> cues,
  required List<String> audioPaths,
}) async {
  File? epub;
  try {
    final Directory tmp = scratchSessionDirectory();
    epub = File(p.join(tmp.path, 'cues_to_epub_${uid}_rebuild.epub'));
    final String extractDir = rootRegistry.localPathOrEmpty(row.extractDir);
    // 旧正文要在原子替换之前读：替换之后磁盘上只剩新正文。
    final GeneratedBodyLayout? before = await _readBodyLayout(extractDir);
    final SrtBookRow? srt = await db.getSrtBookByUid(uid);
    await writeGeneratedSubtitleBodyEpub(
      title: title,
      author: author,
      language: resolveContentLanguage(
        explicit: srt?.language,
        metadata: row.language,
      ),
      cues: cues,
      audioPaths: audioPaths,
      outputPath: epub.path,
    );
    final RebuiltEpubTree parsed = await EpubImporter.rebuildExtractedInPlace(
      epubFilePath: epub.path,
      extractDir: extractDir,
    );
    // 目录随正文一起重新生成：换了树不写目录，目录 href 就指着旧章节文件。
    await db.updateEpubBookChapters(
      row.bookKey,
      chapterCount: parsed.chapterCount,
      chaptersJson: parsed.chaptersJson,
      tocJson: Value(parsed.tocJson),
      textChapterRule: Value(parsed.textChapterRule),
    );
    fushiDebugPrint(
      '[fushi-import] subtitle book body rebuilt key=${row.bookKey} '
      'chapters=${parsed.chapterCount} cues=${cues.length}',
    );
    if (before != null && before.hasCues) {
      final GeneratedBodyLayout? after = await _readBodyLayout(extractDir);
      if (after != null) {
        final SubtitleBodyAnchorRemapReport report = await remapBookBodyAnchors(
          db: db,
          bookUid: row.uid,
          bookKey: row.bookKey,
          remapper: SubtitleBodyAnchorRemapper(before, after),
        );
        fushiDebugPrint(
          '[fushi-import] subtitle book anchors remapped key=${row.bookKey} '
          '$report',
        );
      }
    }
    return true;
  } on Exception catch (e, stack) {
    engineLog.log('rebuildGeneratedSubtitleBody', e, stack);
    return false;
  } finally {
    try {
      final File? tmp = epub;
      if (tmp != null && await tmp.exists()) await tmp.delete();
    } on FileSystemException catch (e, stack) {
      engineLog.log('rebuildGeneratedSubtitleBody.cleanup', e, stack);
    }
  }
}

/// 正文布局（[readGeneratedBodyLayout]）；读不了只记日志返回 null（不挡重建）。
Future<GeneratedBodyLayout?> _readBodyLayout(String extractDir) async {
  if (extractDir.isEmpty) return null;
  try {
    return await readGeneratedBodyLayout(extractDir);
  } on Exception catch (e, stack) {
    engineLog.log('rebuildGeneratedSubtitleBody.layout', e, stack);
    return null;
  }
}

/// 字幕书正文 EPUB 的**唯一**生成入口（首次导入、互联收包、重新导入 / 重新下载
/// 时的重建都经这里）：探测 [audioPaths] 的章节结构（[probeAudioFileChapterSources]，
/// 只在有 cue、有音频时探）再交给 [CuesToEpub.convert]，章节边界的优先级见
/// [planCueChapters]。没有 ffprobe 的宿主照样能生成，只是没有内嵌章节标记可用。
Future<void> writeGeneratedSubtitleBodyEpub({
  required String title,
  String? author,
  required String? language,
  required List<AudioCue> cues,
  required List<String> audioPaths,
  required String outputPath,
}) async {
  final List<AudioFileChapterSource> audioFiles =
      cues.isEmpty || audioPaths.isEmpty
      ? const <AudioFileChapterSource>[]
      : await probeAudioFileChapterSources(audioPaths);
  await CuesToEpub.convert(
    title: title,
    cues: cues,
    audioFiles: audioFiles,
    outputPath: outputPath,
    language: language,
    author: author,
  );
}
