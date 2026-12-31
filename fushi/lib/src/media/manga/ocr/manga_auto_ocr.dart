/// 「没有用户在场」的自动整卷 OCR：下载完成钩子（`manga_download_auto_ocr.dart`）
/// 与导入完成钩子（`manga_import_auto_ocr.dart`）共用的唯一排队口。
///
/// 与用户点出来的那条路（`enqueueMangaOcrTargets`）共用同一份引擎探测 / 解析
/// （`manga_ocr_engine_probe.dart`），差别只有「没人能点」：解析不到可用引擎就
/// 跳过并记日志；Google Lens 需要用户逐次同意上传，后台不能替用户点，偏好显式
/// 选了它也跳过。任务一律经 [MangaOcrJobRegistry.enqueue]（BUG-2449 的所有权
/// 规则）：同书上一个还在识别时排在它后面，不会被 `start` 的「同书已有任务则
/// 返回旧的」静默吞掉；跨书再受全局名额约束，一次导入几十卷也只是排队。
library;

import 'package:fushi_cli/fushi_cli.dart' show AiCallContext;
import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi/src/media/manga/manga_ocr_engine_probe.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart' show MangaOcrPageFocus;

/// 一个 OCR 任务的目标目录（章目录或本地卷目录）。
@immutable
class MangaOcrTarget {
  const MangaOcrTarget({
    required this.bookKey,
    required this.directory,
    required this.mangaJsonPath,
    required this.title,
    this.onlyMissing = true,
    this.language,
  });

  final String bookKey;

  /// 识别目录（含 `manga.json` 与页图），页图 url 相对它解析。
  final String directory;

  /// 识别结果落盘的 `manga.json`。
  final String mangaJsonPath;

  /// 任务显示名（进度横幅 / 通知）。
  final String title;

  /// false = 丢掉逐页缓存重新识别（见 [MangaOcrJobSpec.onlyMissing]）。
  final bool onlyMissing;

  /// 书籍 / 来源声明的 BCP-47 语言标签（可选，用于未显式覆盖 OCR 语言时的回退）。
  final String? language;
}

/// 为 [targets] 各排一个后台整卷 OCR 任务（引擎只解析一次）。
///
/// 返回每个任务的「启动」Future（与 [MangaOcrJobRegistry.enqueue] 同义：轮到它
/// 真正开跑时完成，排队期间被取消的以 null 完成），顺序与 [targets] 一致；解析
/// 不到后台可用的引擎时返回空表并以 [logTag] 记一条日志。
///
/// 调用方不该 await 这些 Future 再继续自己的活：同书上一个任务可能还要跑几分钟。
Future<List<Future<MangaOcrRunningJob?>>> enqueueAutoMangaOcrTargets({
  required List<MangaOcrTarget> targets,
  required MangaOcrWizardEngines engines,
  required MangaOcrJobRegistry registry,
  required MangaOcrEnginePreference preference,
  required String? lensLanguage,
  required String logTag,
  String? Function(String? bookLanguage)? resolveLanguage,
  MangaOcrEventsBuilder buildEvents = mangaOcrBackgroundEvents,
}) async {
  if (targets.isEmpty) return const <Future<MangaOcrRunningJob?>>[];
  // 显式偏好只探那一个引擎；auto 要完整能力表，全探。
  final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
    engines,
    only: mangaOcrProbeTargetFor(preference),
  );
  final MangaOcrEngineId? engine = resolveBackgroundMangaOcrEngine(
    preference: preference,
    availability: availability,
  );
  if (engine == null) {
    ErrorLogService.instance.log(
      logTag,
      StateError(
        'No background-capable OCR engine for preference ${preference.key}',
      ),
      StackTrace.current,
    );
    return const <Future<MangaOcrRunningJob?>>[];
  }
  // 下载 / 导入后的自动识别是后台任务，不继承触发它的那次调用。
  return AiCallContext.detached(
    () => <Future<MangaOcrRunningJob?>>[
      for (final MangaOcrTarget target in targets)
        registry.enqueue(
          job: mangaOcrBackgroundJob(
            bookKey: target.bookKey,
            spec: MangaOcrJobSpec(
              engine: engine,
              engines: engines,
              imageDirPath: target.directory,
              // resolveLanguage 回 null = 这本书没有依据，不是「没解析」。
              lensLanguage: resolveLanguage == null
                  ? lensLanguage
                  : resolveLanguage(target.language),
              onlyMissing: target.onlyMissing,
              volumeTitle: target.title,
              remoteTarget: availability.remoteTarget,
              // 读者正读着这一卷时阅读器会接回任务，经它让识别跟着读者翻页走。
              focus: MangaOcrPageFocus(),
            ),
            buildEvents: buildEvents,
          ),
          mangaJsonPath: target.mangaJsonPath,
        ),
    ],
  );
}
