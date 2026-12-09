import 'dart:io';

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show
        discardPersistedSubtitleCopy,
        parseCuesForFormat,
        throwIfAlignmentCancelled;
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart';
import 'package:fushi_engine/foundation/engine_log.dart';

/// 字幕书重新导入的进度回调（与 [AudiobookAlignmentProgress] 同形）。
typedef SrtBookReimportProgress =
    void Function(double fraction, String message);

/// 步骤文案注入（非 UI 层不碰 i18n，范式仿 `AudiobookAlignmentMessages`）。
class SrtBookReimportMessages {
  const SrtBookReimportMessages({
    this.parsing = '',
    this.buildingEpub = '',
    this.persisting = '',
    this.saving = '',
    this.done = '',
    this.copyingFile,
  });

  final String parsing;
  final String buildingEpub;
  final String persisting;
  final String saving;
  final String done;

  /// 复制某文件时的文案构造器（参数为 basename）；null 时复用 [persisting]。
  final String Function(String name)? copyingFile;

  String copying(String name) => copyingFile?.call(name) ?? persisting;
}

/// 正文重建的注入点（测试接缝）。生产恒为 null，走 [_rebuildGeneratedBody]。
typedef SrtBookBodyRebuilder =
    Future<bool> Function({
      required FushiDatabase db,
      required EpubBookRow row,
      required SrtBook book,
      required List<AudioCue> cues,
      required List<String> audioPaths,
    });

/// 覆写正文重建实现。真实实现要跑 isolate 解压 + path_provider 临时目录，单测里
/// 跑不动；接缝让「什么时候**该**重建、什么时候**绝不**重建」这条判据可以被正反
/// 两个方向的测试钉住（负向那条是全文件最关键的一条：EPUB 有声书的配对行重建
/// 正文 = 毁用户的书）。
@visibleForTesting
SrtBookBodyRebuilder? debugBodyRebuilder;

/// 新字幕解析不出任何 cue —— 这本书换上去就是一本没有时间轴的哑书，必须中止
/// 而不是落一份空 cue 把原来能用的对齐冲掉。
class SrtBookReimportEmptyCuesException implements Exception {
  const SrtBookReimportEmptyCuesException(this.subtitlePath);

  final String subtitlePath;

  @override
  String toString() =>
      'SrtBookReimportEmptyCuesException: no cues parsed from $subtitlePath';
}

/// 一次重新导入实际改了什么，供调用方决定后续动作（换了正文就得让阅读器重开）。
class SrtBookReimportOutcome {
  const SrtBookReimportOutcome({
    required this.audioReplaced,
    required this.subtitleReplaced,
    required this.bodyRebuilt,
    required this.cueCount,
    required this.cuesNotSplit,
  });

  final bool audioReplaced;
  final bool subtitleReplaced;

  /// 是否重建了配对 EPUB 的正文解压树（换字幕且该书正文由 cue 生成时才为真）。
  final bool bodyRebuilt;

  /// 换字幕后落库的 cue 条数；没换字幕时为 0。
  final int cueCount;

  /// 单时间轴字幕 + 多个本机音频文件、却有文件探不出时长：落库的 cue 留在第 0 个
  /// 文件、全书时间（BUG-5957）。null = cue 已正确归文件或不需要归。字幕书没有
  /// 健康度列，调用方必须把它报给用户 / 写进任务结果。
  final CueFileSplitFailed? cuesNotSplit;
}

/// 字幕书（`srt_books`）的**重新导入**唯一写入路径：换音频、换字幕，或两者一起换。
///
/// 为什么必须是一个函数而不是两个入口：字幕书的正文不是用户给的文件，而是首次导入
/// 时由 cue 现生成的 EPUB（`BookImportDialog._importSubtitleBook` 的
/// `CuesToEpub.convert` -> `EpubImporter.importFromPath`）。阅读器把 cue 配回正文靠
/// **文本相等**（`_findCueForSentence`：`allCues[i].text.trim() == needle`），所以
/// 「换字幕」= 换 cue + 换正文，两者必须同一次写入对齐；只写 `SrtBooks.srtPath` 和
/// cue 会让整本书的高亮/跟读/制卡句子全部对不上。这也是此前根本没有换字幕入口的
/// 原因——它不是「再加一个 file picker」那么浅。
///
/// [audioPaths] / [subtitlePath] 为 null 表示该项不变。两者皆 null 时直接返回
/// 全 false 的 outcome（无副作用）。
///
/// 顺序刻意为「先解析新字幕 -> 新字幕副本落盘 -> 再重建正文（磁盘，原子替换可
/// 回滚）-> 写库 -> 最后删旧字幕副本」（BUG-4810）：解析失败或 cue 为空时库与
/// 磁盘都还没动；拷字幕失败时正文与库都还没动；正文重建失败时库也还没动，旧树由
/// [EpubImporter.rebuildExtractedInPlace] 的 `.bak` 回滚复位，刚落的新副本收走。
/// 旧副本在写库之后才删——在那之前它是库里唯一指着的那份。
///
/// [uid] 必须命中既有字幕书，否则抛 [StateError]。
///
/// [isCancelled]：在动磁盘之前的检查点（开始、解析完字幕、重建正文前）检查，为真
/// 时抛 `AudiobookAlignmentCancelled`，库与磁盘都还没动；之后是提交阶段不再检查。
///
/// [subtitleOrigin]：换字幕后记到远端绑定上的字幕来源（只对绑在服务器上的书有效）。
/// null = 用户选的本机文件（`local`）；从服务器条目取的传
/// `RemoteAudioBinding.subtitleOriginServer(ino)`。
///
/// [copyAudio]：false = 引用导入（音频留在原处、库里记原始绝对路径），服务端有声书
/// 库根重扫补音频用它；缺省 true（本机导入一律复制进持久目录）。
///
/// 本函数原在 app（`fushi/lib/src/media/import/`），为让无头服务端的库根重扫走同一条
/// 写入路径而搬进引擎；app 的重新导入对话框与 ctl 路由直接调这里。
Future<SrtBookReimportOutcome> reimportSrtBook({
  required FushiDatabase db,
  required SrtBookRepository repo,
  required String uid,
  List<String>? audioPaths,
  String? subtitlePath,
  String? subtitleOrigin,
  bool copyAudio = true,
  SrtBookReimportProgress? onProgress,
  SrtBookReimportMessages messages = const SrtBookReimportMessages(),
  bool Function()? isCancelled,
}) async {
  throwIfAlignmentCancelled(isCancelled);
  final bool wantAudio = audioPaths != null && audioPaths.isNotEmpty;
  final bool wantSubtitle = subtitlePath != null && subtitlePath.isNotEmpty;
  if (!wantAudio && !wantSubtitle) {
    return const SrtBookReimportOutcome(
      audioReplaced: false,
      subtitleReplaced: false,
      bodyRebuilt: false,
      cueCount: 0,
      cuesNotSplit: null,
    );
  }

  final SrtBook? book = await repo.findByUid(uid);
  if (book == null) {
    throw StateError('reimportSrtBook: no SRT book for uid=$uid');
  }

  void report(double f, String m) => onProgress?.call(f, m);

  bool bodyRebuilt = false;
  int cueCount = 0;
  CueFileSplitFailed? cuesNotSplit;

  /// 穷举 cue 归文件的结果：取 cue，切不了的记进 [cuesNotSplit]。
  List<AudioCue> takeSplit(CueFileSplitOutcome split) {
    switch (split) {
      case CueFileSplitNotNeeded(cues: final List<AudioCue> kept):
        return kept;
      case CueFileSplitDone(cues: final List<AudioCue> placed):
        return placed;
      case CueFileSplitFailed(cues: final List<AudioCue> kept):
        cuesNotSplit = split;
        engineLog.logDiagnostic('SrtBookReimport', '$uid: ${split.reason}');
        return kept;
    }
  }

  /// 落这一组 cue，连同它「没能分到各音频文件」的结论（拍板台 pr4882b）：独立字幕书记在
  /// 行上（[SrtBookRepository.saveCues]），配对行降级它那本有声书的健康度（与对齐 /
  /// 重新匹配同一条 [healthWithCueFileSplit]）。在调用方的事务里跑。
  Future<void> persistCues(List<AudioCue> cues) async {
    final CueFileSplitFailed? failure = cuesNotSplit;
    await repo.saveCues(
      uid: uid,
      cues: cues,
      cuesNotSplitFiles: failure?.unprobedFileNames,
    );
    if (failure == null) return;
    final String key = await repo.stateKeyOf(uid);
    if (key == uid) return;
    final AudiobookRepository audiobooks = AudiobookRepository(db);
    final Audiobook? ab = await audiobooks.registrationForBook(key);
    if (ab == null) return;
    await audiobooks.writeHealth(
      bookKey: key,
      health: healthWithCueFileSplit(
        AudiobookHealth.fromAudiobook(ab),
        failure,
      ),
    );
  }

  if (wantSubtitle) {
    report(0.05, messages.parsing);
    // cue 的命名空间是 uid（与 `SrtBookRepository.cuesFor` / 首次导入同源），
    // 不是 bookKey——两者在字幕书上是不同的键，写错整本书查不到 cue。
    List<AudioCue> cues = await parseCuesForFormat(File(subtitlePath), uid, 0);
    if (cues.isEmpty) {
      throw SrtBookReimportEmptyCuesException(subtitlePath);
    }
    // 从服务器流式播放的书：字幕是整本书的时间轴，要按音轨偏移切成各文件内的时间。
    // 判据与 `AudiobookSessionLauncher` 同一条：只有本机没有可播放音频（且这次也没
    // 一并导入本机音频）时才走远端绑定；本机有音频的书播放走本机文件，cue 必须保持
    // 原样，切了就整本错位。
    final RemoteAudioBindingRepository bindings = RemoteAudioBindingRepository(
      db,
    );
    final RemoteAudioBinding? binding = await bindings.get(uid);
    // 这次一并换音频就是新音频，否则是书现有的音频（登记顺序，含缺失槽位，下标与
    // cue 一致）：cue 按它切到各文件，正文的章节边界也按它定（与首次导入同一组输入）。
    final AudiobookPlaybackFiles? existing = wantAudio
        ? null
        : await resolveAudiobookPlaybackFiles(audioPaths: book.audioPaths);
    final List<String> bookAudioPaths =
        existing?.paths ?? audioPaths ?? const <String>[];
    final bool streamsFromServer =
        binding != null && existing != null && !existing.hasLocalAudio;
    if (binding != null && streamsFromServer) {
      cues = splitCuesAcrossTracks(cues, <AudioTrackSpan>[
        for (final RemoteAudioTrack t in binding.tracks) t.span,
      ]);
    } else {
      // 本机音频：单时间轴字幕按各文件实测时长切（BUG-4279）。
      cues = takeSplit(
        await splitSingleTimelineCuesAcrossAudioFiles(
          cues: cues,
          subtitlePath: subtitlePath,
          audioPaths: bookAudioPaths,
        ),
      );
    }
    cueCount = cues.length;
    throwIfAlignmentCancelled(isCancelled);

    // ① 新字幕副本先落盘。旧副本此时不动：拷贝失败（磁盘满 / 源读不到）时库里
    // 指着的那份必须还在。撞同名时新副本退让成 `<stem> _1.<ext>`，旧的在 ④ 删掉，
    // 持久目录里始终只留一份。
    report(0.2, messages.persisting);
    final Directory persistDir = await AudiobookStorage.ensurePersistDir(uid);
    final String previousSrt = book.srtPath;
    final String persistedSrt = await AudiobookStorage.persistFileWithProgress(
      contentSink: ManagedLedgerContentSink(db),
      File(subtitlePath),
      persistDir,
      onProgress: (int copied, int total) =>
          report(0.2, messages.copying(p.basename(subtitlePath))),
    );

    try {
      // ② 正文重建（只动磁盘，可回滚）。
      final EpubBookRow? bodyRow = await _rebuildableBodyRow(db, book);
      if (bodyRow != null) {
        report(0.3, messages.buildingEpub);
        bodyRebuilt = await (debugBodyRebuilder ?? _rebuildGeneratedBody)(
          db: db,
          row: bodyRow,
          book: book,
          cues: cues,
          audioPaths: bookAudioPaths,
        );
      }

      // ③ 落库：cue 整组替换 + 新 srtPath + 远端绑定上的字幕来源，一次提交。
      report(0.8, messages.saving);
      await db.transaction(() async {
        await persistCues(cues);
        // 只改字幕路径列（[SrtBookRepository.patchByUid]）：整行覆盖会把读出的本机路径
        // 再写回其余路径列，本机解析不了的值（空串）就被抹掉。
        await repo.patchByUid(
          uid,
          srtPath: rootRegistry.toStored(persistedSrt),
        );
        book.srtPath = persistedSrt;
        if (binding != null) {
          await bindings.save(
            binding.copyWith(
              subtitleOrigin:
                  subtitleOrigin ?? RemoteAudioBinding.subtitleOriginLocal,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          );
        }
      });
    } catch (_) {
      // 没提交成：库里仍是旧字幕。这次新落的副本没有行指着它，收走（新字幕就是
      // 持久目录里那份旧副本时 `persistFileWithProgress` 返回的是它自己，不能删）。
      book.srtPath = previousSrt;
      if (!p.equals(persistedSrt, subtitlePath)) {
        await discardPersistedSubtitleCopy(
          db: db,
          persistDir: persistDir,
          oldPath: persistedSrt,
          keepPath: previousSrt,
        );
      }
      rethrow;
    }

    // ④ 旧副本已没有行指着它，删掉。keepPath：新字幕就是那份旧副本（重新喂回
    // 自己）时不删。只删持久目录里的（引用的原件不碰）。
    await discardPersistedSubtitleCopy(
      db: db,
      persistDir: persistDir,
      oldPath: previousSrt,
      keepPath: persistedSrt,
    );
  }

  if (wantAudio) {
    report(0.85, messages.persisting);
    final int previousAudioCount = wantSubtitle
        ? 0
        : (await resolveAudiobookPlaybackFiles(
            audioPaths: book.audioPaths,
          )).length;
    // 音频照旧走 `replaceAudio` 唯一写入路径（内部重新 findByUid，故排在字幕
    // 落库之后不会把刚写的 srtPath 覆盖回旧值）。
    await repo.replaceAudio(
      uid: uid,
      pickedPaths: audioPaths,
      copy: copyAudio,
      onProgress: (int copied, int total) => report(0.85, messages.persisting),
    );
    // 只换音频：单时间轴字幕的 cue 归哪个文件取决于各文件时长（BUG-4279），换前或
    // 换后有多个文件就用库里那份字幕按新音频重新切。cue 文本不变，正文不用重建。
    if (!wantSubtitle &&
        (previousAudioCount > 1 || audioPaths.length > 1) &&
        isSingleTimelineSubtitle(book.srtPath) &&
        await File(book.srtPath).exists() &&
        await RemoteAudioBindingRepository(db).get(uid) == null) {
      final SrtBook? updated = await repo.findByUid(uid);
      final List<AudioCue> parsed = await parseCuesForFormat(
        File(book.srtPath),
        uid,
        0,
      );
      if (updated != null && parsed.isNotEmpty) {
        final List<AudioCue> split = takeSplit(
          await splitSingleTimelineCuesAcrossAudioFiles(
            cues: parsed,
            subtitlePath: book.srtPath,
            audioPaths: (await resolveAudiobookPlaybackFiles(
              audioPaths: updated.audioPaths,
            )).paths,
          ),
        );
        await db.transaction(() => persistCues(split));
      }
    }
  }

  report(1, messages.done);
  return SrtBookReimportOutcome(
    audioReplaced: wantAudio,
    subtitleReplaced: wantSubtitle,
    bodyRebuilt: bodyRebuilt,
    cueCount: cueCount,
    cuesNotSplit: cuesNotSplit,
  );
}

/// 可按 cue 重建的正文行；判据（三道闸门）见引擎 [generatedSubtitleBodyRow]。
Future<EpubBookRow?> _rebuildableBodyRow(FushiDatabase db, SrtBook book) =>
    generatedSubtitleBodyRow(db, uid: book.uid, bookKey: book.bookKey);

/// 生产实现：引擎 [rebuildGeneratedSubtitleBody]（与互联收包重建正文同一份）。
Future<bool> _rebuildGeneratedBody({
  required FushiDatabase db,
  required EpubBookRow row,
  required SrtBook book,
  required List<AudioCue> cues,
  required List<String> audioPaths,
}) => rebuildGeneratedSubtitleBody(
  db: db,
  row: row,
  uid: book.uid,
  title: book.title,
  author: book.author,
  cues: cues,
  audioPaths: audioPaths,
);
