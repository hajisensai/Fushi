/// 「在阅读器外给漫画排 OCR」的共享路径：作品页「识别本章 / 识别全部已下载」、
/// 库页卡菜单「识别文字」与多选「识别文字」（BUG-3341）都走这里。
///
/// 一本漫画书在磁盘上有两种形态，识别目标随之不同：
/// - **在线作品**（`sourceMetadata` 能解析成 [OnlineMangaLibraryEntry]）：每章一个
///   受管目录，目标是「已下载且还没识别」的章；
/// - **本地卷**：整卷一个目录（`extractDir`，`manga.json` 在 `epubPath`），目标是
///   还没识别的卷本身。
///
/// 引擎解析与作品页此前那份逐字相同（用户在场：Lens 可以选，但要先过上传同意
/// 闸门）；任务一律经 [MangaOcrJobRegistry.enqueue] 按 bookKey 排队（BUG-2449
/// 所有权 + 同书 FIFO），阅读器按 bookKey + 目录接回进度。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_ocr_engine_probe.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart' show MangaOcrPageFocus;
import 'package:path/path.dart' as p;

export 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart'
    show MangaOcrTarget;

/// 一份 `manga.json` 的识别状态：一个 block 都没有 = 还没识别过（[empty]）；
/// 读不出来单独一态（[unreadable]）——坏文件既不排进批量识别，也不当作「已有
/// 结果」去丢缓存重跑。
enum MangaOcrResultState { empty, hasResult, unreadable }

/// 读 [mangaJson] 的识别状态（见 [MangaOcrResultState]）。
Future<MangaOcrResultState> readMangaOcrResultState(File mangaJson) async {
  try {
    return mangaOcrResultStateOf(
      parseMangaJson(await mangaJson.readAsString()),
    );
  } on Object {
    return MangaOcrResultState.unreadable;
  }
}

/// 已解析的 [payload] 的识别状态（[MangaOcrResultState.empty] / `hasResult`）。
MangaOcrResultState mangaOcrResultStateOf(MokuroPayload payload) {
  final bool empty =
      payload.images.isNotEmpty &&
      payload.images.every((MokuroImage image) => image.blocks.isEmpty);
  return empty ? MangaOcrResultState.empty : MangaOcrResultState.hasResult;
}

/// [chapterKeys] 里**已有识别结果**的章（章 `manga.json` 至少一个 block，
/// [MangaOcrResultState.hasResult]）。章节列表逐章「已识别文字」标识的唯一来源：
/// 直接读识别结果本身，不另存镜像状态（反馈 wCgL364tgM）。调用方只该传已下载的
/// 章——没下载的章没有 `manga.json`，读失败会被当作 [MangaOcrResultState.unreadable]
/// 排除。
///
/// 每章都要整份解析 `manga.json`（识别过的章带全部 blocks，常见几百 KB 到数
/// MB），已下载章一多就是几十 ms 以上：放后台 isolate 跑，不卡作品页。
Future<Set<String>> ocrCompletedChapterKeys(
  String bookDir,
  Iterable<String> chapterKeys,
) {
  final List<String> keys = chapterKeys.toList(growable: false);
  if (keys.isEmpty) return Future<Set<String>>.value(const <String>{});
  return runIsolateWithRoots(() => _ocrCompletedChapterKeys(bookDir, keys));
}

Future<Set<String>> _ocrCompletedChapterKeys(
  String bookDir,
  List<String> keys,
) async {
  final List<MangaOcrResultState> states =
      await Future.wait(<Future<MangaOcrResultState>>[
        for (final String key in keys)
          readMangaOcrResultState(
            mangaChapterJsonFile(mangaChapterDirectory(bookDir, key)),
          ),
      ]);
  return <String>{
    for (int i = 0; i < keys.length; i++)
      if (states[i] == MangaOcrResultState.hasResult) keys[i],
  };
}

/// 在线作品某一章的识别目标（章目录约定见 `manga_download_auto_ocr.dart`）。
MangaOcrTarget mangaChapterOcrTarget({
  required String bookKey,
  required String bookDir,
  required OnlineMangaLibraryEntry entry,
  required OnlineMangaChapter chapter,
  bool onlyMissing = true,
}) {
  final Directory chapterDir = mangaChapterDirectory(bookDir, chapter.key);
  return MangaOcrTarget(
    bookKey: bookKey,
    directory: chapterDir.path,
    mangaJsonPath: mangaChapterJsonFile(chapterDir).path,
    title: '${entry.series.title} ${mangaChapterDisplayName(chapter)}',
    onlyMissing: onlyMissing,
  );
}

/// 一个可识别单元（本地卷本身 / 在线作品的一个已下载章）和它当前的识别状态。
@immutable
class MangaOcrUnit {
  const MangaOcrUnit({required this.target, required this.state});

  /// 「只补还没识别的」形态的目标（`onlyMissing: true`）。
  final MangaOcrTarget target;

  final MangaOcrResultState state;
}

/// 一本漫画的识别状态：每个单元的 `manga.json` **只读一次**得出的结果。书卡 /
/// 多选 / 合集的「识别文字」、勾选面板、导入钩子、ctl 路由的「待识别目标」「可识别
/// 数」「整卷重跑目标」都从这一份派生，不各自再读一遍文件。
@immutable
class MangaBookOcrStatus {
  const MangaBookOcrStatus({
    required this.bookKey,
    required this.title,
    required this.units,
  });

  final String bookKey;
  final String title;

  /// 本地卷恰好一个（卷本身）；在线作品 = 已下载的章（旧到新）。未下载的章不在内，
  /// `manga.json` 读不出的单元在内（[MangaOcrResultState.unreadable]）。
  final List<MangaOcrUnit> units;

  /// 还没识别的目标（本地卷至多一个；在线作品是已下载且未识别的章）。
  List<MangaOcrTarget> get pending => <MangaOcrTarget>[
    for (final MangaOcrUnit unit in units)
      if (unit.state == MangaOcrResultState.empty) unit.target,
  ];

  bool get hasPending =>
      units.any((MangaOcrUnit unit) => unit.state == MangaOcrResultState.empty);

  /// 能识别的单元数（含已识别的）：本地卷 0 或 1，在线作品 = 已下载且读得出的章数。
  /// 0 = 这本没有可识别的内容（没下载 / `manga.json` 读不出）。
  int get recognizableCount => units
      .where(
        (MangaOcrUnit unit) => unit.state != MangaOcrResultState.unreadable,
      )
      .length;

  /// 识别目标。[force] 为假 = [pending]；为真 = 连已识别的部分也算进来，且目标带
  /// `onlyMissing: false`（丢掉逐页缓存整卷重跑，阅读器「重新识别本卷」同一语义）。
  /// 读不出的 `manga.json` 两种模式都跳过。
  List<MangaOcrTarget> targets({bool force = false}) {
    if (!force) return pending;
    return <MangaOcrTarget>[
      for (final MangaOcrUnit unit in units)
        if (unit.state != MangaOcrResultState.unreadable)
          MangaOcrTarget(
            bookKey: unit.target.bookKey,
            directory: unit.target.directory,
            mangaJsonPath: unit.target.mangaJsonPath,
            title: unit.target.title,
            onlyMissing: false,
          ),
    ];
  }
}

/// 一个候选单元：目标 + 「是否已下载」要查的章（本地卷为 null，卷目录就是书目录）。
typedef _OcrUnitCandidate = ({
  MangaOcrTarget target,
  String? bookDir,
  String? chapterKey,
});

/// 后台 isolate 要读的一个单元：`manga.json` 路径；在线章另带书目录 + 章 key，
/// 「下没下载」与识别状态由同一次解析得出。
typedef _OcrUnitProbe = ({
  String mangaJsonPath,
  String? bookDir,
  String? chapterKey,
});

/// [row] 的候选单元（纯计算，不碰磁盘）：本地卷一个，在线作品每章一个（旧到新）。
List<_OcrUnitCandidate> _ocrUnitCandidates(EpubBookRow row) {
  // [row] 是书架行本身（不是章目录副本），extractDir 就是书目录。
  final String bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
  final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
    row.sourceMetadata,
  );
  if (entry == null) {
    return <_OcrUnitCandidate>[
      (
        target: MangaOcrTarget(
          bookKey: row.bookKey,
          directory: bookDir,
          mangaJsonPath: p.join(bookDir, row.epubPath),
          title: row.title,
        ),
        bookDir: null,
        chapterKey: null,
      ),
    ];
  }
  return <_OcrUnitCandidate>[
    for (final OnlineMangaChapter chapter in entry.chapters.reversed)
      (
        target: mangaChapterOcrTarget(
          bookKey: row.bookKey,
          bookDir: bookDir,
          entry: entry,
          chapter: chapter,
        ),
        bookDir: bookDir,
        chapterKey: chapter.key,
      ),
  ];
}

/// 后台 isolate 入口：逐个单元读识别状态，未下载的章回 null。
Future<List<MangaOcrResultState?>> _probeOcrUnits(List<_OcrUnitProbe> probes) =>
    Future.wait(<Future<MangaOcrResultState?>>[
      for (final _OcrUnitProbe probe in probes) _probeOcrUnit(probe),
    ]);

Future<MangaOcrResultState?> _probeOcrUnit(_OcrUnitProbe probe) async {
  final String? bookDir = probe.bookDir;
  final String? chapterKey = probe.chapterKey;
  if (bookDir == null || chapterKey == null) {
    return readMangaOcrResultState(File(probe.mangaJsonPath));
  }
  // 「已下载」的判据本身就要解析这一章的 `manga.json`（见
  // [readDownloadedChapterPayload]）：判过关的 payload 直接拿来定识别状态。
  final MokuroPayload? payload = await readDownloadedChapterPayload(
    mangaChapterDirectory(bookDir, chapterKey),
  );
  return payload == null ? null : mangaOcrResultStateOf(payload);
}

/// [rows]（每行都是漫画）各自的识别状态，顺序与 [rows] 一致。
///
/// 每个单元的 `manga.json` 只读、只解析一次；识别过的卷这份文件常见几百 KB 到数
/// MB，一套合集几十卷就是几十份——与 [ocrCompletedChapterKeys] 同样放后台 isolate，
/// 整批一次往返，不在 UI isolate 上逐卷解析。
Future<List<MangaBookOcrStatus>> readMangaOcrStatuses(
  Iterable<EpubBookRow> rows,
) async {
  final List<EpubBookRow> books = rows.toList(growable: false);
  if (books.isEmpty) return const <MangaBookOcrStatus>[];
  final List<List<_OcrUnitCandidate>> candidates = <List<_OcrUnitCandidate>>[
    for (final EpubBookRow row in books) _ocrUnitCandidates(row),
  ];
  final List<MangaOcrResultState?> states =
      await computeWithRoots(_probeOcrUnits, <_OcrUnitProbe>[
        for (final List<_OcrUnitCandidate> units in candidates)
          for (final _OcrUnitCandidate unit in units)
            (
              mangaJsonPath: unit.target.mangaJsonPath,
              bookDir: unit.bookDir,
              chapterKey: unit.chapterKey,
            ),
      ]);
  final List<MangaBookOcrStatus> statuses = <MangaBookOcrStatus>[];
  int next = 0;
  for (int i = 0; i < books.length; i++) {
    final List<MangaOcrUnit> units = <MangaOcrUnit>[];
    for (final _OcrUnitCandidate unit in candidates[i]) {
      final MangaOcrResultState? state = states[next++];
      if (state != null) {
        units.add(MangaOcrUnit(target: unit.target, state: state));
      }
    }
    statuses.add(
      MangaBookOcrStatus(
        bookKey: books[i].bookKey,
        title: books[i].title,
        units: units,
      ),
    );
  }
  return statuses;
}

/// [bookKeys]（保持给定顺序、去重）里每一本**漫画**的识别状态；不在库里的、不是
/// 漫画格式的直接略过。
Future<List<MangaBookOcrStatus>> loadMangaOcrStatusesForBooks(
  FushiDatabase database,
  Iterable<String> bookKeys,
) async {
  final List<EpubBookRow> rows = <EpubBookRow>[];
  for (final String bookKey in <String>{...bookKeys}) {
    final EpubBookRow? row = await database.getEpubBook(bookKey);
    if (row == null || row.format != BookFormat.manga.dbValue) continue;
    rows.add(row);
  }
  return readMangaOcrStatuses(rows);
}

/// [row] 这本漫画里**还没识别**的目标：在线作品 = 已下载且未识别的章（旧到新），
/// 本地卷 = 未识别的卷本身。已识别 / 未下载 / 读不出的都不在内。
Future<List<MangaOcrTarget>> pendingMangaOcrTargets(EpubBookRow row) =>
    mangaOcrTargetsForBook(row);

/// [pendingMangaOcrTargets] 的一般形态（[force] 见 [MangaBookOcrStatus.targets]）。
/// 未下载的章永远不在内。
Future<List<MangaOcrTarget>> mangaOcrTargetsForBook(
  EpubBookRow row, {
  bool force = false,
}) async {
  final List<MangaBookOcrStatus> statuses = await readMangaOcrStatuses(
    <EpubBookRow>[row],
  );
  return statuses.single.targets(force: force);
}

/// 解析引擎（一次）、逐个目标排任务。返回排上的任务数；解析不到可用引擎 /
/// 用户拒绝 Lens 上传 → 0（前者提示「没有可用的识别引擎」）。
///
/// [enginesOverride] / [lensGate] 只是测试缝，生产传 null。
Future<int> enqueueMangaOcrTargets({
  required BuildContext context,
  required AppModel appModel,
  required MangaOcrJobRegistry registry,
  required List<MangaOcrTarget> targets,
  MangaOcrWizardEngines? enginesOverride,
  GoogleLensDisclosureGate? lensGate,
  MangaOcrEngineId? engineChoice,
}) async {
  if (targets.isEmpty) return 0;
  final MangaOcrWizardEngines engines =
      enginesOverride ??
      resolveMangaOcrWizardEngines(context: context, db: appModel.database);
  final MangaOcrEnginePreference preference =
      MangaOcrEnginePreferenceKey.fromKey(
        appModel.prefsRepo.mangaOcrEnginePreference,
      );
  // 本次点名的引擎 / 显式偏好只探那一个；auto 要完整能力表，全探。
  final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
    engines,
    only: mangaOcrProbeTargetFor(preference, engineChoice: engineChoice),
  );
  // [engineChoice]：调用方为**本次**点名的引擎（整卷 OCR 向导选引擎同一语义，
  // 不写偏好）；null = 按用户偏好解析。可用性判据两条路一样（isUsable）。
  final MangaOcrEngineId? engine =
      engineChoice ??
      resolveMangaOcrEngine(
        preference: preference,
        hasExistingMetadata: false,
        capabilities: availability.capabilities,
      );
  if (!context.mounted) return 0;
  if (engine == null || !availability.isUsable(engine)) {
    FushiToast.show(
      msg: t.manga_series_ocr_no_engine,
      severity: ToastSeverity.error,
    );
    return 0;
  }
  if (engine == MangaOcrEngineId.googleLens) {
    final GoogleLensDisclosureGate gate =
        lensGate ?? ensureGoogleLensDisclosure;
    if (!await gate(context)) return 0;
    if (!context.mounted) return 0;
  }
  for (final MangaOcrTarget target in targets) {
    final MangaOcrPageFocus focus = MangaOcrPageFocus();
    final MangaOcrJobSpec spec = MangaOcrJobSpec(
      engine: engine,
      engines: engines,
      imageDirPath: target.directory,
      lensLanguage: appModel.prefsRepo.mangaOcrLensLanguage,
      onlyMissing: target.onlyMissing,
      volumeTitle: target.title,
      remoteTarget: availability.remoteTarget,
      focus: focus,
    );
    // 刻意不 await 启动：同书上一章还在识别时 enqueue 要等它结束。
    unawaited(
      registry.enqueue(
        job: mangaOcrBackgroundJob(bookKey: target.bookKey, spec: spec),
        mangaJsonPath: target.mangaJsonPath,
      ),
    );
  }
  return targets.length;
}

/// 库页入口（卡菜单「识别文字」/ 多选「识别文字」）：把 [bookKeys] 里每本漫画
/// 还没识别的部分排上，并给出结果提示。返回排上的任务数。
///
/// [enginesOverride] / [lensGate] 只是测试缝，生产传 null。
Future<int> enqueuePendingMangaOcrForBooks({
  required BuildContext context,
  required AppModel appModel,
  required MangaOcrJobRegistry registry,
  required Iterable<String> bookKeys,
  MangaOcrWizardEngines? enginesOverride,
  GoogleLensDisclosureGate? lensGate,
}) async {
  final List<MangaBookOcrStatus> statuses = await loadMangaOcrStatusesForBooks(
    appModel.database,
    bookKeys,
  );
  final List<MangaOcrTarget> targets = <MangaOcrTarget>[
    for (final MangaBookOcrStatus status in statuses) ...status.pending,
  ];
  if (!context.mounted) return 0;
  if (targets.isEmpty) {
    FushiToast.show(msg: t.manga_library_ocr_none);
    return 0;
  }
  final int queued = await enqueueMangaOcrTargets(
    context: context,
    appModel: appModel,
    registry: registry,
    targets: targets,
    enginesOverride: enginesOverride,
    lensGate: lensGate,
  );
  if (queued > 0) FushiToast.show(msg: t.manga_series_ocr_queued);
  return queued;
}
