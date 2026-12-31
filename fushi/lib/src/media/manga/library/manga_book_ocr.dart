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

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/manga/library/manga_ocr_status.dart';
import 'package:fushi/src/media/manga/library/manga_ocr_volume_picker.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_ocr_engine_probe.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart' show MangaOcrPageFocus;

export 'package:fushi/src/media/manga/library/manga_ocr_status.dart';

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
      resolveMangaOcrWizardEngines(
        context: context,
        db: appModel.database,
        bookLanguage: _firstTargetLanguage(targets),
      );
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
      lensLanguage: appModel.prefsRepo.mangaOcrLanguageFor(
        bookLanguage: target.language,
      ),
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

String? _firstTargetLanguage(List<MangaOcrTarget> targets) {
  for (final MangaOcrTarget target in targets) {
    final String? lang = target.language?.trim();
    if (lang != null && lang.isNotEmpty) return lang;
  }
  return null;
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

/// 一组漫画卷（一个合集）的「识别文字」入口，合集右键菜单与合集页头部按钮共用：
/// [pickVolumes] 为假 = 一键把这组里还没识别的卷全部排上（与书卡 / 多选同一条
/// [enqueuePendingMangaOcrForBooks]）；为真 = 弹勾选面板只识别勾中的卷。返回排上的
/// 任务数。
///
/// [enginesOverride] / [lensGate] 只是测试缝，生产传 null。
Future<int> recognizeMangaTextForBooks({
  required BuildContext context,
  required AppModel appModel,
  required MangaOcrJobRegistry registry,
  required Iterable<String> bookKeys,
  required bool pickVolumes,
  MangaOcrWizardEngines? enginesOverride,
  GoogleLensDisclosureGate? lensGate,
}) => pickVolumes
    ? showMangaOcrVolumePicker(
        context: context,
        appModel: appModel,
        registry: registry,
        bookKeys: bookKeys,
        enginesOverride: enginesOverride,
        lensGate: lensGate,
      )
    : enqueuePendingMangaOcrForBooks(
        context: context,
        appModel: appModel,
        registry: registry,
        bookKeys: bookKeys,
        enginesOverride: enginesOverride,
        lensGate: lensGate,
      );

/// 弹勾选面板并把勾中的卷排进识别队列。返回排上的任务数（取消 / 没有可排的 → 0）。
///
/// [enginesOverride] / [lensGate] 只是测试缝，生产传 null。
Future<int> showMangaOcrVolumePicker({
  required BuildContext context,
  required AppModel appModel,
  required MangaOcrJobRegistry registry,
  required Iterable<String> bookKeys,
  MangaOcrWizardEngines? enginesOverride,
  GoogleLensDisclosureGate? lensGate,
}) async {
  final List<String> keys = bookKeys.toList(growable: false);
  final int? queued = await showAppDialog<int>(
    context: context,
    builder: (_) => MangaOcrVolumePickerDialog(
      database: appModel.database,
      bookKeys: keys,
      enqueue: (BuildContext context, List<MangaOcrTarget> targets) =>
          enqueueMangaOcrTargets(
            context: context,
            appModel: appModel,
            registry: registry,
            targets: targets,
            enginesOverride: enginesOverride,
            lensGate: lensGate,
          ),
    ),
  );
  return queued ?? 0;
}
