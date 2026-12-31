/// 制作出来的有声书 = 一组按章（EPUB spine 下标）认的成品。
///
/// 「这本有声书覆盖了哪几章」只有一个来源：持久目录里每章的成品 + 清单
/// （`<stem>.m4a` + `<stem>.tts-chapter.json`，清单里记着 `section`）。不另记一份，
/// 也不拿队列里最近一个任务的 `sections` 当这本有声书的记录（那个任务可能是之后
/// 取消掉的另一次、也可能早被取代）。
///
/// - 认章按清单里的 `section`，不按文件名：旧版按任务内位置命名的成品（`tts_000`）
///   照样认得，下一次入库时改成按章命名（[ttsChapterFileStem]）。
/// - 一次制作只换它做了的章：没做的已有章原样保留（cue 换算到新的文件下标），成品
///   按 spine 顺序排；SRT、health、配对的 srt 行与 `audioPaths` 都按合并后的整组重写。
///   要保留哪些章只在 [ttsChaptersKeptByRun] 一处决定。
/// - 从互联对端同步来的制作成品照样按章认：清单随包走（`audiobook_chapter_manifest.dart`），
///   装在同步自己的版本目录里（[isInstalledAudiobookAudio]）。下一次入库把保留的章拷回持久
///   目录、把那个版本目录交给回收。
/// - 这本书现有的有声书不是制作出来的（导入的，或有文件没有清单）时，制作结果整组
///   替换它，绝不把制作的章混进导入的音频里。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show serializeAudioCuesToSrt;
import 'package:fushi_engine/media/import/epub_backed_srt_book.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart'
    show SyncAssetPackageService, isInstalledAudiobookAudio;
import 'package:fushi_engine/tts/render/tts_render_queue.dart'
    show TtsRenderFailure, TtsRenderFlag, kTtsAudiobookChangedCode;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart'
    show remoteAudiobookRevisionKeyForBook;
import 'package:fushi/src/sync/remote_audiobook_revision_store.dart'
    show localAudiobookContentRevision;

/// 入库后持久目录里的单时间轴字幕文件名。
const String kTtsRenderSrtFileName = 'tts_audiobook.srt';

/// 盘上一章已编好的成品：音频 + 清单。身份是清单里的 [section]，与文件名无关。
class TtsStoredChapter {
  const TtsStoredChapter({
    required this.audioPath,
    required this.manifestPath,
    required this.manifest,
  });

  final String audioPath;
  final String manifestPath;
  final TtsChapterManifest manifest;

  int get section => manifest.section;

  /// 文件名主干（`tts_s0003`，旧成品是 `tts_000`）。
  String get stem => p.basenameWithoutExtension(audioPath);

  /// 已经是按章命名（[ttsChapterFileStem]）。
  bool get canonical => stem == ttsChapterFileStem(section);
}

/// 列出 [dir] 里所有已编好的章（成品非空 + 清单能解析）。[manifestSuffix]：持久目录
/// 用 [kTtsPersistedManifestSuffix]，任务工作目录用 [kTtsWorkManifestSuffix]。按文件名
/// 排序，结果确定。
///
/// 同步列目录：目录里只有几十个文件；`await for` 遍历 `list()` 在 widget 测试的
/// fake-async 里收不到完成事件（与 [TtsRenderQueue] 的孤儿扫描同一原因）。
List<TtsStoredChapter> readTtsStoredChapters(
  Directory dir, {
  required String manifestSuffix,
}) {
  if (!dir.existsSync()) return const <TtsStoredChapter>[];
  final List<String> names = <String>[
    for (final FileSystemEntity e in dir.listSync())
      if (e is File) p.basename(e.path),
  ]..sort();
  final List<TtsStoredChapter> out = <TtsStoredChapter>[];
  for (final String name in names) {
    if (!name.endsWith(manifestSuffix)) continue;
    final String stem = name.substring(0, name.length - manifestSuffix.length);
    if (!isTtsChapterStem(stem)) continue;
    final File audio = File(p.join(dir.path, '$stem.m4a'));
    if (!audio.existsSync() || audio.lengthSync() == 0) continue;
    final File sidecar = File(p.join(dir.path, name));
    final TtsChapterManifest? manifest;
    try {
      manifest = TtsChapterManifest.decode(sidecar.readAsStringSync());
    } on FileSystemException {
      continue;
    }
    if (manifest == null) continue;
    out.add(
      TtsStoredChapter(
        audioPath: audio.path,
        manifestPath: sidecar.path,
        manifest: manifest,
      ),
    );
  }
  return out;
}

/// 按章索引；同一章有两份（改名中途被打断留下的旧名 + 新名）时取按章命名的那份。
Map<int, TtsStoredChapter> ttsStoredChaptersBySection(
  Iterable<TtsStoredChapter> stored,
) {
  final Map<int, TtsStoredChapter> out = <int, TtsStoredChapter>{};
  for (final TtsStoredChapter c in stored) {
    final TtsStoredChapter? have = out[c.section];
    if (have == null || (!have.canonical && c.canonical)) out[c.section] = c;
  }
  return out;
}

/// 把一章成品放进任务工作目录、按章命名（`<stem>.m4a` + `<stem>.json`），当作本任务
/// 编好的章（校对、入库都按工作目录里的路径走）。来自持久目录的拷贝；本来就在
/// 工作目录里、只是旧名字的（旧版本留下的续跑目录）就地改名。
Future<void> adoptTtsStoredChapter(
  TtsStoredChapter stored,
  Directory workDir,
) async {
  await workDir.create(recursive: true);
  final String stem = ttsChapterFileStem(stored.section);
  final File audio = File(p.join(workDir.path, '$stem.m4a'));
  final File sidecar = File(
    p.join(workDir.path, '$stem$kTtsWorkManifestSuffix'),
  );
  final bool inWork = p.equals(
    p.canonicalize(p.dirname(stored.audioPath)),
    p.canonicalize(workDir.path),
  );
  if (inWork) {
    if (stored.canonical) return;
    await File(stored.audioPath).rename(audio.path);
  } else {
    final File part = File('${audio.path}.part');
    await File(stored.audioPath).copy(part.path);
    await part.rename(audio.path);
  }
  await sidecar.writeAsString(stored.manifest.encode(), flush: true);
  if (inWork) {
    final File old = File(stored.manifestPath);
    if (await old.exists()) await old.delete();
  }
}

/// 这次要做的 [section] 有没有现成的成品可用：先看本任务工作目录（续跑），再看
/// 已入库的（[regenerate] = 这章有句子被要求重新生成，不沿用已入库的）。返回可用的
/// 那份，没有返回 null。[upToDate] 判这份是不是就是这次要编的那一章。
TtsStoredChapter? findTtsReusableChapter({
  required int section,
  required Map<int, TtsStoredChapter> work,
  required Map<int, TtsStoredChapter> persisted,
  required bool Function(TtsChapterManifest manifest) upToDate,
  required bool regenerate,
}) {
  final TtsStoredChapter? inWork = work[section];
  if (inWork != null && upToDate(inWork.manifest)) return inWork;
  if (regenerate) return null;
  final TtsStoredChapter? inLibrary = persisted[section];
  if (inLibrary != null && upToDate(inLibrary.manifest)) return inLibrary;
  return null;
}

/// 这本书现有的有声书是什么。
enum TtsExistingAudiobookKind {
  /// 没有有声书（没有行，或行上没有音频）。
  none,

  /// 制作出来的：每个音频文件都是持久目录里带清单的一章。
  generated,

  /// 别的（导入的、目录模式、有文件没有清单）：制作结果整组替换它。
  imported,
}

/// 这本书现有的有声书。[chapters] 只在 [TtsExistingAudiobookKind.generated] 时非空，
/// 顺序 = 现有的音频文件顺序（= cue 的 `audioFileIndex`）。
class TtsExistingAudiobook {
  const TtsExistingAudiobook._(this.kind, this.chapters);

  const TtsExistingAudiobook.none()
    : kind = TtsExistingAudiobookKind.none,
      chapters = const <TtsStoredChapter>[];

  const TtsExistingAudiobook.imported()
    : kind = TtsExistingAudiobookKind.imported,
      chapters = const <TtsStoredChapter>[];

  final TtsExistingAudiobookKind kind;
  final List<TtsStoredChapter> chapters;

  bool get isGenerated => kind == TtsExistingAudiobookKind.generated;

  /// 已经有音频的章（只有制作出来的有声书才按章认）。
  Set<int> get sections => <int>{
    for (final TtsStoredChapter c in chapters) c.section,
  };
}

/// 判 [audiobook] 是不是制作出来的：文件列表模式、每个文件都是 [stored] 里的一章、
/// 各章互不重复。本机解析不了的登记路径（视图里是空串）对不上任何一章，按导入的算。
/// [stored] = 这些文件所在目录里的全部成品（[readTtsLibraryChapters]）。
TtsExistingAudiobook classifyTtsExistingAudiobook({
  required Audiobook? audiobook,
  required List<TtsStoredChapter> stored,
}) {
  if (audiobook == null) return const TtsExistingAudiobook.none();
  final List<String> paths = audiobook.audioPaths ?? const <String>[];
  final String? root = audiobook.audioRoot;
  // 目录扫描来的文件列表（行上带 `audio_root`）一定是导入的：制作从不按目录登记。同步
  // 安装也在这一列记本书目录，但文件都在它自己的版本目录里，不算扫描来的。
  final bool folder =
      (audiobook.audioFromFolderScan || (root != null && root.isNotEmpty)) &&
      !isInstalledAudiobookAudio(audioRoot: root, audioPaths: paths);
  if (folder) return const TtsExistingAudiobook.imported();
  if (paths.isEmpty) return const TtsExistingAudiobook.none();
  final Map<String, TtsStoredChapter> byPath = <String, TtsStoredChapter>{
    for (final TtsStoredChapter c in stored) p.canonicalize(c.audioPath): c,
  };
  final List<TtsStoredChapter> chapters = <TtsStoredChapter>[];
  final Set<int> sections = <int>{};
  for (final String path in paths) {
    final TtsStoredChapter? c = byPath[p.canonicalize(path)];
    if (c == null || !sections.add(c.section)) {
      return const TtsExistingAudiobook.imported();
    }
    chapters.add(c);
  }
  return TtsExistingAudiobook._(
    TtsExistingAudiobookKind.generated,
    List<TtsStoredChapter>.unmodifiable(chapters),
  );
}

/// 读这本书现有的有声书（库里的行 + 持久目录里的成品）。
Future<TtsExistingAudiobook> readTtsExistingAudiobook({
  required FushiDatabase db,
  required String bookKey,
  required Directory persistDir,
}) async {
  // 「这本书现有的有声书」一律经身份登记（含只剩配对行的书，v183 I1）。
  final Audiobook? audiobook = await AudiobookRepository(
    db,
  ).registrationForBook(bookKey);
  return classifyTtsExistingAudiobook(
    audiobook: audiobook,
    stored: readTtsLibraryChapters(audiobook, persistDir: persistDir),
  );
}

/// 已入库的全部按章成品：[audiobook] 装在同步的版本目录里时先列那里的（登记着的那份），
/// 再列本机制作的持久目录 [persistDir]。
List<TtsStoredChapter> readTtsLibraryChapters(
  Audiobook? audiobook, {
  required Directory persistDir,
}) {
  final List<String> paths = audiobook?.audioPaths ?? const <String>[];
  final Set<String> dirs = <String>{
    if (isInstalledAudiobookAudio(
      audioRoot: audiobook?.audioRoot,
      audioPaths: paths,
    ))
      for (final String path in paths) p.dirname(path),
    persistDir.path,
  };
  return <TtsStoredChapter>[
    for (final String dir in dirs)
      ...readTtsStoredChapters(
        Directory(dir),
        manifestSuffix: kTtsPersistedManifestSuffix,
      ),
  ];
}

/// 这本书此刻会被制作结果整组替换的有声书的内容标识；没有（没有有声书，或制作出来的、
/// 按章合并）为 null。排任务时记下、入库时核对（`TtsRenderJob.replaces`）。
Future<String?> ttsReplacedAudiobook({
  required FushiDatabase db,
  required String bookKey,
  required Directory persistDir,
}) async {
  final TtsExistingAudiobook existing = await readTtsExistingAudiobook(
    db: db,
    bookKey: bookKey,
    persistDir: persistDir,
  );
  if (existing.kind != TtsExistingAudiobookKind.imported) return null;
  return await localAudiobookContentRevision(
        db,
        remoteAudiobookRevisionKeyForBook(bookKey),
      ) ??
      'imported';
}

/// 这本书库里的登记此刻是哪一份（音频清单、对齐路径、cue 代次）。入库计划按读到的现状合并，
/// 写库那一刻登记若已换过（同步恰好装了另一份），计划就作废。只看库、不看文件：入库过程
/// 自己会挪动持久目录里的旧音频。
Future<String> ttsRegistrationStamp(FushiDatabase db, String bookKey) async {
  final Audiobook? row = await AudiobookRepository(
    db,
  ).registrationForBook(bookKey);
  return jsonEncode(<Object?>[
    row?.audioPaths,
    row?.audioRoot,
    row?.alignmentPath,
    await db.cueGenerationOf(bookKey),
  ]);
}

/// 一次制作入库时，现有有声书里哪些章原样保留——**合并还是替换只在这里决定**。
///
/// 现有的是制作出来的：没在这次做的章都留下（这次做了的章换成新的）。导入的 / 没有：
/// 什么都不留（整组替换）。制作台的提示（[ttsChaptersKeptByRun] 的章数）与入库
/// （[planTtsChapterCommit]）都只问这里。
Set<int> ttsChaptersKeptByRun(
  TtsExistingAudiobook existing,
  Set<int> renderedSections,
) => existing.isGenerated
    ? existing.sections.difference(renderedSections)
    : <int>{};

/// 这次任务编好（或沿用）的一章，等着入库。
class TtsRenderedChapter {
  const TtsRenderedChapter({
    required this.section,
    required this.audioPath,
    required this.manifest,
    required this.cues,
    required this.fileDurationMs,
  });

  final int section;

  /// 工作目录里的成品（按章命名）。
  final String audioPath;

  /// 这章的清单（入库时存进持久目录；校对结果已经写进去）。
  final TtsChapterManifest manifest;

  /// 本章的 cue（时间相对本章文件；`audioFileIndex` 入库时重排）。
  final List<AudioCue> cues;

  /// 成品文件时长（含首尾与句间停顿）。
  final int fileDurationMs;
}

/// 把这次的校对结果写进各章清单（[TtsChapterManifest.verification]）。没校对
/// （[verified] 为 false）时原样返回：沿用的章带着它上次入库时的结果（音频没变），
/// 新编的章没有结果。校对时补上的逐字时间（[TtsVerifySentence] 的识别结果，已挂在 cue 上）
/// 一并写回清单，之后沿用这章时还在。
List<TtsRenderedChapter> ttsRenderedWithVerification(
  List<TtsRenderedChapter> chapters, {
  required bool verified,
  required List<TtsRenderFlag> flags,
}) {
  if (!verified) return chapters;
  final Set<int> flagged = <int>{
    for (final TtsRenderFlag f in flags) f.sentence,
  };
  return <TtsRenderedChapter>[
    for (final TtsRenderedChapter c in chapters)
      TtsRenderedChapter(
        section: c.section,
        audioPath: c.audioPath,
        manifest: c.manifest
            .withVerification(
              TtsChapterVerification(
                checked: c.cues.length,
                flagged: c.cues
                    .where(
                      (AudioCue cue) => flagged.contains(cue.sentenceIndex),
                    )
                    .length,
              ),
            )
            .withTimings(<CueTokenTiming?>[
              for (final AudioCue cue in c.cues) cue.tokenTiming,
            ]),
        cues: c.cues,
        fileDurationMs: c.fileDurationMs,
      ),
  ];
}

/// 入库后的一章。
class TtsChapterCommitEntry {
  const TtsChapterCommitEntry({
    required this.section,
    required this.sourcePath,
    required this.manifest,
    required this.cues,
    required this.fileDurationMs,
    required this.rendered,
  });

  final int section;

  /// 这章音频从哪来：这次做的 = 工作目录里的成品；保留的 = 持久目录里现有的文件。
  final String sourcePath;
  final TtsChapterManifest manifest;

  /// 本章的 cue，`audioFileIndex` 已是入库后的下标。
  final List<AudioCue> cues;
  final int fileDurationMs;

  /// 这次做的（true）还是原样保留的（false）。
  final bool rendered;

  /// 入库后的文件名主干。
  String get stem => ttsChapterFileStem(section);
}

/// 入库计划：按 spine 顺序排好的整组章。
class TtsChapterCommitPlan {
  const TtsChapterCommitPlan({
    required this.entries,
    required this.keptSections,
    required this.replacesImported,
  });

  final List<TtsChapterCommitEntry> entries;

  /// 原样保留的现有章。
  final Set<int> keptSections;

  /// 现有有声书不是制作出来的，整组被替换。
  final bool replacesImported;

  List<AudioCue> get cues => <AudioCue>[
    for (final TtsChapterCommitEntry e in entries) ...e.cues,
  ];

  List<int> get fileDurationsMs => <int>[
    for (final TtsChapterCommitEntry e in entries) e.fileDurationMs,
  ];
}

/// 合并（纯函数）：这次做的章 [rendered] + 现有有声书里保留的章
/// （[ttsChaptersKeptByRun]），按 spine 顺序排，cue 的 `audioFileIndex` 换成新下标。
/// 保留章的 cue 取库里现有的那份（[existingCues]，按旧下标归属到章）。
TtsChapterCommitPlan planTtsChapterCommit({
  required TtsExistingAudiobook existing,
  required List<AudioCue> existingCues,
  required List<TtsRenderedChapter> rendered,
}) {
  final Set<int> renderedSections = <int>{
    for (final TtsRenderedChapter c in rendered) c.section,
  };
  final Set<int> kept = ttsChaptersKeptByRun(existing, renderedSections);
  final List<_PendingEntry> pending = <_PendingEntry>[
    for (final TtsRenderedChapter c in rendered)
      _PendingEntry(
        section: c.section,
        sourcePath: c.audioPath,
        manifest: c.manifest,
        cues: c.cues,
        fileDurationMs: c.fileDurationMs,
        rendered: true,
      ),
    for (int i = 0; i < existing.chapters.length; i++)
      if (kept.contains(existing.chapters[i].section))
        _keptEntry(existing.chapters[i], <AudioCue>[
          for (final AudioCue cue in existingCues)
            if (cue.audioFileIndex == i) cue,
        ]),
  ]..sort((_PendingEntry a, _PendingEntry b) => a.section.compareTo(b.section));
  return TtsChapterCommitPlan(
    entries: <TtsChapterCommitEntry>[
      for (int i = 0; i < pending.length; i++)
        TtsChapterCommitEntry(
          section: pending[i].section,
          sourcePath: pending[i].sourcePath,
          manifest: pending[i].manifest,
          cues: <AudioCue>[
            for (final AudioCue cue in pending[i].cues) _cueInFile(cue, i),
          ],
          fileDurationMs: pending[i].fileDurationMs,
          rendered: pending[i].rendered,
        ),
    ],
    keptSections: kept,
    replacesImported: existing.kind == TtsExistingAudiobookKind.imported,
  );
}

class _PendingEntry {
  const _PendingEntry({
    required this.section,
    required this.sourcePath,
    required this.manifest,
    required this.cues,
    required this.fileDurationMs,
    required this.rendered,
  });

  final int section;
  final String sourcePath;
  final TtsChapterManifest manifest;
  final List<AudioCue> cues;
  final int fileDurationMs;
  final bool rendered;
}

/// 保留的一章：文件时长取清单（含停顿）；旧清单没记停顿时退回这章 cue 的最大
/// `endMs`（只差章尾静音）。
_PendingEntry _keptEntry(TtsStoredChapter chapter, List<AudioCue> cues) {
  int fromCues = 0;
  for (final AudioCue cue in cues) {
    if (cue.endMs > fromCues) fromCues = cue.endMs;
  }
  return _PendingEntry(
    section: chapter.section,
    sourcePath: chapter.audioPath,
    manifest: chapter.manifest,
    cues: cues,
    fileDurationMs: chapter.manifest.fileDurationMs ?? fromCues,
    rendered: false,
  );
}

AudioCue _cueInFile(AudioCue c, int fileIndex) => AudioCue()
  ..bookKey = c.bookKey
  ..chapterHref = c.chapterHref
  ..sentenceIndex = c.sentenceIndex
  ..text = c.text
  ..textFragmentId = c.textFragmentId
  ..startMs = c.startMs
  ..endMs = c.endMs
  ..tokenTiming = c.tokenTiming
  ..audioFileIndex = fileIndex;

/// 合并后整本的 health：按章汇总入库时的校对结果（[TtsChapterManifest.verification]）。
/// 一章都没校对过 = 「未校对」（100%，与以前一致）；部分章校对过 = 按校对过的句子算
/// 通过率，原因里写明几章没校对。
AudiobookHealth ttsMergedHealth(List<TtsChapterCommitEntry> entries) {
  int checked = 0, flagged = 0, unchecked = 0;
  for (final TtsChapterCommitEntry e in entries) {
    final TtsChapterVerification? v = e.manifest.verification;
    if (v == null) {
      unchecked++;
      continue;
    }
    checked += v.checked;
    flagged += v.flagged;
  }
  if (unchecked == entries.length) {
    return AudiobookHealth.fromRatePct(
      ratePct: 100,
      reason: 'tts render, not verified',
    );
  }
  return AudiobookHealth.fromRatePct(
    ratePct: checked == 0 ? 0 : ((checked - flagged) * 100 / checked).round(),
    reason: <String>[
      '${checked - flagged}/$checked sentences passed ASR check (tts render)',
      if (unchecked > 0) '$unchecked of ${entries.length} chapters not checked',
    ].join('; '),
  );
}

/// 把一次任务做好的章 [rendered] 入库：现有有声书与它们合并（[planTtsChapterCommit]），
/// 整组换进持久目录与库（[commitTtsChapterPlan]）。调用前先停掉这本书的播放。
///
/// 现有的以入库这一刻为准：渲染期间同步拉来了更新的一份、仍是制作出来的，就按新现状
/// 合并。现有的按章合不进去（导入的）时，只有它就是排任务时那一份（[replaces]，
/// [ttsReplacedAudiobook]）才整组替换；是期间才换来的就抛 [TtsRenderFailure]
/// （[kTtsAudiobookChangedCode]），什么都不改，由用户决定要不要重试替换它。
Future<List<String>> landTtsRenderedChapters({
  required FushiDatabase db,
  required String bookKey,
  required String title,
  required String? author,
  required Directory workDir,
  required List<TtsRenderedChapter> rendered,
  required String? replaces,
}) async {
  // 持久目录到这一步才建：渲染可能跑好几个小时，空目录会被对账当成未登记的孤儿收走
  // （BUG-5825）；之后马上写成品、落库。
  final Directory persistDir = await AudiobookStorage.ensurePersistDir(bookKey);
  final String registration = await ttsRegistrationStamp(db, bookKey);
  final TtsExistingAudiobook existing = await readTtsExistingAudiobook(
    db: db,
    bookKey: bookKey,
    persistDir: persistDir,
  );
  if (existing.kind == TtsExistingAudiobookKind.imported &&
      await ttsReplacedAudiobook(
            db: db,
            bookKey: bookKey,
            persistDir: persistDir,
          ) !=
          replaces) {
    throw const TtsRenderFailure(kTtsAudiobookChangedCode);
  }
  final List<AudioCue> existingCues = existing.isGenerated
      ? await AudiobookRepository(db).cuesForBook(bookKey)
      : const <AudioCue>[];
  return commitTtsChapterPlan(
    db: db,
    bookKey: bookKey,
    title: title,
    author: author,
    persistDir: persistDir,
    workDir: workDir,
    registration: registration,
    plan: planTtsChapterCommit(
      existing: existing,
      existingCues: existingCues,
      rendered: rendered,
    ),
  );
}

/// 按 [plan] 入库：持久目录同步成恰好这组章（`AudiobookStorage.syncAudioFiles`，
/// 写库是它的 commit——写库失败时音频原样撤回，BUG-4810），SRT 与库里的音频列表、
/// cue、health、配对的 srt 行在同一个事务里换掉；成功后各章清单存进持久目录、删掉
/// 不属于这组的旧清单。返回落地后的音频路径（顺序 = cue 的 `audioFileIndex`）。
///
/// 保留的旧名字成品（`tts_000`）先在 [workDir] 里拷一份按章命名的，让同步把旧文件
/// 换下——改名也走同一个全有或全无的同步，不在库还指着旧名字时先动文件。
///
/// 清单最后写：它是「这章是什么」的唯一记录，绝不能先于音频落地（同步撤回时会留下
/// 描述新内容、实际却是旧音频的清单，沿用时就拿错了音频）。清单写到一半被打断时，
/// 缺清单的文件让这本书在下一次制作时按「导入的」整组替换，不会错用音频。
///
/// [registration] 是做 [plan] 之前读到的登记（[ttsRegistrationStamp]）：写库事务里再核对一次，
/// 登记已换成别的一份就抛 [TtsRenderFailure]（[kTtsAudiobookChangedCode]），什么都不改。
Future<List<String>> commitTtsChapterPlan({
  required FushiDatabase db,
  required String bookKey,
  required String title,
  required String? author,
  required Directory persistDir,
  required Directory workDir,
  required TtsChapterCommitPlan plan,
  String? registration,
}) async {
  // 现有的是同步装来的一份：入库后登记改指持久目录，它的版本目录交给回收。
  final Audiobook? before = await AudiobookRepository(
    db,
  ).registrationForBook(bookKey);
  final bool installed = isInstalledAudiobookAudio(
    audioRoot: before?.audioRoot,
    audioPaths: before?.audioPaths ?? const <String>[],
  );
  final Directory? installDir = installed
      ? Directory(before!.audioRoot!)
      : null;
  final SyncAssetPackageService packages = SyncAssetPackageService(db: db);
  final List<String> installedFiles = installed
      ? await packages.registeredFilesOfBook(bookKey)
      : const <String>[];

  // 1. 音频来源：这次做的取工作目录；保留的就地（零拷贝），旧名字的先拷成新名字。
  final List<String> sources = <String>[];
  for (final TtsChapterCommitEntry e in plan.entries) {
    if (p.basenameWithoutExtension(e.sourcePath) != e.stem) {
      await workDir.create(recursive: true);
      final File renamed = File(p.join(workDir.path, '${e.stem}.m4a'));
      final File part = File('${renamed.path}.part');
      await File(e.sourcePath).copy(part.path);
      await part.rename(renamed.path);
      sources.add(renamed.path);
    } else {
      sources.add(e.sourcePath);
    }
  }

  // 2. 单时间轴 SRT 先写进临时文件（文件起点按真实文件时长累加，含章尾静音）。
  final List<AudioCue> cues = plan.cues;
  final String srtPath = p.join(persistDir.path, kTtsRenderSrtFileName);
  final File srtPart = File('$srtPath.part');
  await srtPart.writeAsString(
    serializeAudioCuesToSrt(
      ttsCuesOnSingleTimeline(cues, fileDurationsMs: plan.fileDurationsMs),
    ),
    flush: true,
  );
  final AudiobookHealth health = ttsMergedHealth(plan.entries);

  // 3. 同步音频；写库是同步的 commit。
  final File srt = File(srtPath);
  final File srtPrevious = File('$srtPath.prev');
  final List<String> persisted = await AudiobookStorage.syncAudioFiles(
    persistDir,
    sources,
    contentSink: ManagedLedgerContentSink(db),
    commit: (List<String> landed) async {
      final bool hadSrt = await srt.exists();
      if (hadSrt) await srt.rename(srtPrevious.path);
      try {
        await srtPart.rename(srtPath);
        await db.writeLockedTransaction(() async {
          if (registration != null &&
              await ttsRegistrationStamp(db, bookKey) != registration) {
            throw const TtsRenderFailure(kTtsAudiobookChangedCode);
          }
          final AudiobookRepository repo = AudiobookRepository(db);
          await repo.ensureAudiobook(bookKey);
          if (installDir != null) {
            final SrtBookRow? srtRow = await db.getSrtBookByUid(
              epubBackedSrtBookUid(bookKey),
            );
            await packages.releaseSupersededVersions(
              installDir,
              keep: <String>[
                rootRegistry.tryResolveNullable(srtRow?.coverPath) ?? '',
              ],
            );
            // 保留的章只是搬回持久目录、还是同一份录音：先把登记换到新位置，下面
            // [AudiobookRepository.replaceAudio] 才按「哪些文件真的变了」定断点留不留。
            await db.patchAudiobook(
              bookKey,
              const AudiobooksCompanion(audioRoot: Value<StoredPath?>(null)),
            );
            final Map<String, String> moved = <String, String>{
              for (int i = 0; i < plan.entries.length; i++)
                if (!plan.entries[i].rendered)
                  plan.entries[i].sourcePath: landed[i],
            };
            // 重做的章文件名不变：与持久目录里就地重做同一口径，算同一个位置。
            final Map<String, String> byName = <String, String>{
              for (final String path in landed) p.basename(path): path,
            };
            await repo.relocateAudio(
              bookKey: bookKey,
              audioPaths: <String>[
                for (final String path in before!.audioPaths!)
                  moved[path] ?? byName[p.basename(path)] ?? path,
              ],
            );
          }
          await repo.replaceAlignment(
            bookKey: bookKey,
            format: 'srt',
            path: rootRegistry.toStored(srtPath),
          );
          await repo.replaceAudio(bookKey: bookKey, audioPaths: landed);
          await repo.writeHealth(bookKey: bookKey, health: health);
          await writeEpubBackedSrtBook(
            db: db,
            bookKey: bookKey,
            title: title,
            author: author,
            srtPath: srtPath,
            audioPaths: landed,
          );
          await repo.saveCues(bookKey: bookKey, cues: cues);
        });
      } catch (_) {
        if (await srt.exists()) await srt.delete();
        if (hadSrt) await srtPrevious.rename(srtPath);
        rethrow;
      }
    },
  );
  if (await srtPrevious.exists()) await srtPrevious.delete();
  if (await srtPart.exists()) await srtPart.delete();
  if (installDir != null) {
    await packages.discardSupersededFiles(
      bookDir: installDir,
      previous: installedFiles,
      current: await packages.registeredFilesOfBook(bookKey),
    );
  }

  // 4. 清单：这组章的写进去，其余（被换下 / 旧名字的）删掉。
  await writeTtsPersistedManifests(
    persistDir: persistDir,
    manifests: <String, TtsChapterManifest>{
      for (final TtsChapterCommitEntry e in plan.entries) e.stem: e.manifest,
    },
  );
  return persisted;
}

/// 持久目录里的章清单换成恰好 [manifests]（主干 → 清单）：逐个先写临时文件再改名，
/// 再删掉不在其中的旧清单。
Future<void> writeTtsPersistedManifests({
  required Directory persistDir,
  required Map<String, TtsChapterManifest> manifests,
}) async {
  await persistDir.create(recursive: true);
  for (final MapEntry<String, TtsChapterManifest> e in manifests.entries) {
    final File out = File(
      p.join(persistDir.path, '${e.key}$kTtsPersistedManifestSuffix'),
    );
    final File part = File('${out.path}.part');
    await part.writeAsString(e.value.encode(), flush: true);
    if (await out.exists()) await out.delete();
    await part.rename(out.path);
  }
  final Set<String> keep = <String>{
    for (final String stem in manifests.keys)
      '$stem$kTtsPersistedManifestSuffix',
  };
  for (final FileSystemEntity e in persistDir.listSync()) {
    final String name = p.basename(e.path);
    if (e is File &&
        name.endsWith(kTtsPersistedManifestSuffix) &&
        !keep.contains(name)) {
      await e.delete();
    }
  }
}

/// 一章在制作台上的音频状态。
enum TtsChapterAudioState {
  /// 没有音频。
  none,

  /// 有音频，且就是按现在的计划与设置会编出来的那一份（再做会直接沿用）。
  ready,

  /// 有音频，但清单与现在的计划 / 声音 / 设置对不上（再做会重新合成）。
  stale,
}

/// 各章的音频状态。只有制作出来的有声书按章认；导入的 / 没有一律 [none]。
/// [upToDate] 判一章现有的成品是不是就是这次会编出来的那一份。
Map<int, TtsChapterAudioState> ttsChapterAudioStates({
  required TtsExistingAudiobook existing,
  required Iterable<int> sections,
  required bool Function(TtsStoredChapter chapter) upToDate,
}) {
  final Map<int, TtsStoredChapter> have = <int, TtsStoredChapter>{
    for (final TtsStoredChapter c in existing.chapters) c.section: c,
  };
  return <int, TtsChapterAudioState>{
    for (final int section in sections)
      section: switch (have[section]) {
        null => TtsChapterAudioState.none,
        final TtsStoredChapter c =>
          upToDate(c) ? TtsChapterAudioState.ready : TtsChapterAudioState.stale,
      },
  };
}

/// 制作台打开一本书时默认选中的章：已有制作出来的章时只选还没有音频的章；否则
/// （没有有声书 / 导入的）全选。
Set<int> ttsStudioDefaultSelection({
  required Iterable<int> sections,
  required TtsExistingAudiobook existing,
}) {
  if (!existing.isGenerated) return sections.toSet();
  final Set<int> have = existing.sections;
  return <int>{
    for (final int s in sections)
      if (!have.contains(s)) s,
  };
}

/// [sections]（按给的顺序）当初入库时记下的制作参数：第一个在现有有声书里的章的
/// 清单（停顿、响度、是否校对过），以及第一个记了任务默认声音的章的声音。都没有时
/// 为 null（导入的 / 没有有声书 / 旧清单）。
({String? presetId, TtsChapterManifest? manifest}) ttsRecordedRenderSettings(
  TtsExistingAudiobook existing,
  List<int> sections,
) {
  final Map<int, TtsStoredChapter> have = <int, TtsStoredChapter>{
    for (final TtsStoredChapter c in existing.chapters) c.section: c,
  };
  TtsChapterManifest? manifest;
  String? presetId;
  for (final int section in sections) {
    final TtsChapterManifest? m = have[section]?.manifest;
    if (m == null) continue;
    manifest ??= m;
    presetId ??= m.presetId;
  }
  return (presetId: presetId, manifest: manifest);
}

/// 这些句子所在的章（排好序、去重）：补回 / 单句重新生成只重做这些章，其余章靠
/// 合并原样保留。
List<int> ttsSectionsOfSentences(
  List<TtsPlanSentence> sentences,
  Iterable<int> planIndices,
) {
  final Set<int> out = <int>{
    for (final int i in planIndices)
      if (i >= 0 && i < sentences.length) sentences[i].section,
  };
  return out.toList()..sort();
}
