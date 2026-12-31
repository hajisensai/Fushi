/// 「跑一卷漫画 OCR」的事件流，与任何 UI 无关。
///
/// 这段编排以前住在 `MangaOcrWizardDialog` 的 State 里，于是「想跑 OCR」在结构上
/// 等价于「先弹一个对话框」。导入向导是这样，阅读器的整卷按钮也是这样——而阅读器
/// 里「点一下气泡就查词」的按需路径根本不该弹任何东西。把编排搬到这里之后，
/// 对话框只剩下「选参数」这一件事，跑任务的能力谁都能直接调。
///
/// 本机逐页引擎（本地 ONNX / Google Lens / 系统 OCR）共用一条
/// [mangaOcrPerPageEvents]（整卷编排在 fushi_engine 的 [MangaOcrVolume]，只写一份）；
/// 外部 mokuro CLI 与已配对主机整卷交给别人跑，各占一个分支。输出统一成
/// [MangaOcrBackgroundEvent]：逐页 progress（带该页的 [MokuroImage] 供 UI 热替换
/// 文字层）+ 末尾 finished（带 manga.json 路径）。
library;

import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart' show AiCallContext;
import 'package:fushi/src/media/manga/external_mokuro_runner.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart';
import 'package:fushi/src/media/manga/ocr/manga_ai_ocr_stream.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart'
    show mangaOcrRecognitionLanguage;
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart'
    show normalizeMangaOcrCacheLanguage;
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_selected_service.dart'
    show resolveMangaOcrEngineSignature;
import 'package:fushi_engine/ocr/manga_ocr_pipeline.dart'
    show mangaOcrPageOrder;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:fushi_engine/ocr/manga_ocr_volume_runner.dart';
import 'package:fushi/src/sync/interconnect_manga_ocr_client.dart';

/// 一次 OCR 任务的全部输入。
///
/// 刻意做成值对象而不是一串位置参数：四个引擎分支需要的东西不同（Lens 要语言、
/// 远程要 target、本地一个都不要），散成参数表就会重演「某个入口抄漏一项」那类
/// 编译期无痕的遗漏（[MangaOcrWizardEngines] 的文档里记着同形的 BUG-1418）。
class MangaOcrJobSpec {
  const MangaOcrJobSpec({
    required this.engine,
    required this.engines,
    required this.imageDirPath,
    required this.lensLanguage,
    this.startPage = 0,
    this.onlyMissing = true,
    this.volumeTitle,
    this.remoteTarget,
    this.focus,
  });

  final MangaOcrEngineId engine;

  /// 四个引擎的 runner 集合（唯一装配点：[resolveMangaOcrWizardEngines]）。
  final MangaOcrWizardEngines engines;

  /// 待识别的图片目录（已入库漫画就是它的 extractDir）。
  final String imageDirPath;

  /// Google Lens 与系统 OCR 共用的、**有依据**的语言（显式设置或书籍语言，
  /// `evidencedMangaOcrLanguage`）；null = 没有依据。大模型重读的期望语言只用它
  /// （[mangaAiOcrContextFor]）。本地 ONNX / 外部 CLI / 配对主机忽略。
  final String? lensLanguage;

  /// 实际交给识别器、也进逐页缓存签名的语言：没有依据时回落日语。
  String get recognitionLanguage => mangaOcrRecognitionLanguage(lensLanguage);

  /// 从哪一页开始跑。Lens 会绕回开头补齐前面的页，「当前页优先」正是靠它。
  final int startPage;

  /// 跳过已有结果的页。
  ///
  /// false = **重新识别**：逐页引擎先丢掉本引擎签名下的逐页缓存再跑（所有逐页引擎
  /// 同一语义，[MangaOcrVolume.discardPageCaches]），
  /// 「整卷已缓存 → 直接回放」的短路随之失效。作品页「识别本章」对已有结果的章
  /// 传 false（用户点它就是要重跑，不是要看一遍旧结果）；没结果的章保持 true，
  /// 中断过的任务还能从缓存续跑。
  final bool onlyMissing;

  final String? volumeTitle;

  /// 已配对主机目标；`pairedHost` 引擎必填（由 `remoteRunner.probe()` 得到）。
  final MangaOcrRemoteTarget? remoteTarget;

  /// 读者当前页：运行中跟着读者改道（本地 / Lens / 系统 OCR；远端与外部 CLI
  /// 不按页序处理，忽略）。阅读器经 `MangaOcrRunningJob.focusPage` 写入。
  final MangaOcrPageFocus? focus;

  /// 暂停后继续用的同目录 spec：只补缺页（[onlyMissing] 恒为 true——重新识别的
  /// 任务开跑时已丢过旧缓存，续跑时缓存里的都是本轮新结果），改道通道换一个新的
  /// （旧的随旧任务一起结束）。
  MangaOcrJobSpec resumed() => MangaOcrJobSpec(
    engine: engine,
    engines: engines,
    imageDirPath: imageDirPath,
    lensLanguage: lensLanguage,
    startPage: startPage,
    volumeTitle: volumeTitle,
    remoteTarget: remoteTarget,
    focus: focus == null ? null : MangaOcrPageFocus(),
  );
}

/// 事件流构造口（测试注入；生产是 [mangaOcrBackgroundEvents]）。
typedef MangaOcrEventsBuilder =
    Stream<MangaOcrBackgroundEvent> Function(MangaOcrJobSpec spec);

/// 由 [spec] 构造交给注册表的后台任务（唯一装配点）：事件流、改道通道、跟随步骤、
/// 显示名与「暂停后继续」的重建口都从同一个 spec 来，入口之间不会抄漏某一项。
MangaOcrBackgroundJob mangaOcrBackgroundJob({
  required String bookKey,
  required MangaOcrJobSpec spec,
  MangaOcrEventsBuilder buildEvents = mangaOcrBackgroundEvents,
  bool readerAutomatic = false,
}) => MangaOcrBackgroundJob(
  bookKey: bookKey,
  readerAutomatic: readerAutomatic,
  managedDirectory: spec.imageDirPath,
  engine: spec.engine,
  events: buildEvents(spec),
  focus: spec.focus,
  follower: mangaOcrJobFollower(spec),
  title: spec.volumeTitle,
  // 续跑仍算发起这个任务的那次调用：大模型重读由谁做不因为在哪里点了继续而变。
  resume: AiCallContext.bound(
    () => mangaOcrBackgroundJob(
      bookKey: bookKey,
      spec: spec.resumed(),
      buildEvents: buildEvents,
    ),
  ),
);

/// 按引擎分发，产出统一的后台事件流。
Stream<MangaOcrBackgroundEvent> mangaOcrBackgroundEvents(MangaOcrJobSpec spec) {
  switch (spec.engine) {
    case MangaOcrEngineId.localOnnx:
    case MangaOcrEngineId.systemOcr:
    case MangaOcrEngineId.googleLens:
      return mangaOcrPerPageEvents(spec);
    case MangaOcrEngineId.externalMokuro:
      return mangaOcrExternalEvents(spec);
    case MangaOcrEngineId.pairedHost:
      return mangaOcrRemoteEvents(spec);
  }
}

/// 设置里开了大模型识别时，给这个任务配一个跟随步骤（[MangaAiOcrJobFollower]，
/// 与引擎无关：框是谁检测的都行）；没开 / 没指派提供商时 null。
///
/// 和 [mangaOcrBackgroundEvents] 用同一个 [spec] 构造、一起交给
/// [MangaOcrBackgroundJob]——由注册表驱动，任务结束（释放名额）后它仍可收尾。
/// [MangaOcrJobSpec.onlyMissing] 为 false（重新识别）时先清掉本卷大模型缓存。
MangaOcrJobFollower? mangaOcrJobFollower(MangaOcrJobSpec spec) {
  final MangaAiOcrRefiner? refiner = spec.engines.aiRefinerFactory?.call();
  if (refiner == null) return null;
  refiner.context = mangaAiOcrContextFor(
    engine: spec.engine,
    lensLanguage: spec.lensLanguage,
    title: spec.volumeTitle,
  );
  return MangaAiOcrJobFollower(
    imageDirPath: spec.imageDirPath,
    refiner: refiner,
    discardCache: !spec.onlyMissing,
  );
}

/// 本机逐页引擎（本地 ONNX / Google Lens / 系统 OCR）的**一份**事件流：整卷编排全在
/// [MangaOcrVolume]（重新识别先清缓存 → 整卷命中直接回放 → 否则逐页跑），这里只决定
/// 本引擎的签名与「谁来跑逐页循环」，再把逐页进度连同该页结果（读回逐页缓存）交给 UI。
Stream<MangaOcrBackgroundEvent> mangaOcrPerPageEvents(
  MangaOcrJobSpec spec,
) async* {
  final MangaPageSnapshot sources = await MangaPageSnapshot.take(
    spec.imageDirPath,
  );
  final MangaOcrVolume volume = MangaOcrVolume.open(
    engine: spec.engine,
    imageDirPath: spec.imageDirPath,
    engineSignature: await _engineSignature(spec),
  );
  if (!spec.onlyMissing) {
    await volume.discardPageCaches();
  }
  final MangaOcrCachedVolume? cached = await volume.completeFromCache();
  if (cached != null) {
    final int total = cached.pages.length;
    final List<int> order = mangaOcrPageOrder(total, spec.startPage);
    for (int orderIndex = 0; orderIndex < order.length; orderIndex++) {
      final int pageIndex = order[orderIndex];
      yield MangaOcrBackgroundEvent.progress(
        pagesDone: orderIndex + 1,
        pagesTotal: total,
        pageIndex: pageIndex,
        page: cached.pages[pageIndex],
      );
    }
    yield MangaOcrBackgroundEvent.finished(
      pagesTotal: total,
      resultPath: cached.mangaJsonPath,
      sources: sources,
      external: false,
    );
    return;
  }
  // 必须 `yield*` 一条流，不能在这里 `await for`：async* 挂在 await for 上时收不到
  // 取消，要等下一页的进度事件到了、走到下一个 yield 才收尾——取消请求晚一页才
  // 传到执行体，它因此还要再多跑一页才退出（BUG-4800）。`yield*` 期间的取消
  // 直接转给这条流的订阅，取消的 Future（isolate 已退出）也原样传回去。
  yield* _perPageExecutor(spec, volume).asyncMap((
    MangaOcrVolumeEvent event,
  ) async {
    if (event.finished) {
      return MangaOcrBackgroundEvent.finished(
        pagesTotal: event.pagesTotal,
        resultPath: event.mangaJsonPath!,
        sources: sources,
        external: false,
        acceleration: event.acceleration,
      );
    }
    // 执行体如实报页号（从 startPage 旋转、跟着读者改道，完成计数不是页号）；
    // 不报页号的实现（没按起点重排）才退回「第 N 个完成的就是第 N 页」。
    final int pageIndex = event.pageIndex ?? event.pagesDone - 1;
    final MokuroImage? page = pageIndex < 0 || pageIndex >= volume.pages.length
        ? null
        : await volume.store.readImage(pageIndex);
    return MangaOcrBackgroundEvent.progress(
      pagesDone: event.pagesDone,
      pagesTotal: event.pagesTotal,
      pageIndex: pageIndex,
      page: page,
      acceleration: event.acceleration,
    );
  });
}

/// 本次任务在 [MangaOcrJobSpec.engine] 下的逐页缓存签名。
///
/// 本地 ONNX 的签名只由执行任务的服务自己给出（[resolveMangaOcrEngineSignature]，
/// 与会话 isolate 读写缓存同一个口径），「整卷已缓存」的探测必须与真实任务用同一
/// 个签名，否则换模型后会拿旧模型的缓存冒充新结果（BUG-1173）。服务报不出签名就
/// 直接报错，不按默认模型去猜。Lens / 系统 OCR 的签名是带版本前缀 + 识别语言。
Future<String> _engineSignature(MangaOcrJobSpec spec) async {
  switch (spec.engine) {
    case MangaOcrEngineId.localOnnx:
      final MangaOcrService service = spec.engines.service;
      final String? signature = await resolveMangaOcrEngineSignature(service);
      if (signature == null) {
        throw StateError(
          '${service.runtimeType} reports no engine signature; '
          'local ONNX jobs need a MangaOcrEngineSignatureSource',
        );
      }
      return signature;
    case MangaOcrEngineId.systemOcr:
    case MangaOcrEngineId.googleLens:
      return spec.engine.languageSignature(spec.recognitionLanguage);
    case MangaOcrEngineId.externalMokuro:
    case MangaOcrEngineId.pairedHost:
      throw StateError('${spec.engine.wireName} has no per-page cache');
  }
}

/// 谁来跑逐页循环：本地 ONNX 在自己的后台 isolate 里跑（模型会话不出 isolate），
/// Lens / 系统 OCR 在本 isolate 用 [MangaOcrVolume.imagePageEvents] 跑、只注入
/// 「识别一页」。
Stream<MangaOcrVolumeEvent> _perPageExecutor(
  MangaOcrJobSpec spec,
  MangaOcrVolume volume,
) {
  switch (spec.engine) {
    case MangaOcrEngineId.localOnnx:
      final MangaOcrService service = spec.engines.service;
      final MangaOcrPageFocus? focus = spec.focus;
      return focus != null && service is MangaOcrFocusableService
          ? (service as MangaOcrFocusableService).ocrFolder(
              imageDirPath: spec.imageDirPath,
              volumeTitle: spec.volumeTitle,
              startPage: spec.startPage,
              focus: focus,
            )
          : service.ocrFolder(
              imageDirPath: spec.imageDirPath,
              volumeTitle: spec.volumeTitle,
              startPage: spec.startPage,
            );
    case MangaOcrEngineId.googleLens:
      final GoogleLensMangaOcrRunner lens = spec.engines.lensRunner!;
      final String lensLang = normalizeMangaOcrCacheLanguage(
        spec.recognitionLanguage,
      );
      return volume.imagePageEvents(
        startPage: spec.startPage,
        focus: spec.focus,
        recognize: (MangaOcrPageFile page) async => lens.recognizePageBytes(
          await page.file.readAsBytes(),
          relativeUrl: page.relativeUrl,
          language: lensLang,
        ),
      );
    case MangaOcrEngineId.systemOcr:
      final SystemOcrMangaRunner system = spec.engines.systemOcrRunner!;
      return volume.imagePageEvents(
        startPage: spec.startPage,
        focus: spec.focus,
        recognize: (MangaOcrPageFile page) async => system.recognizePageBytes(
          await page.file.readAsBytes(),
          relativeUrl: page.relativeUrl,
          language: spec.recognitionLanguage,
        ),
      );
    case MangaOcrEngineId.externalMokuro:
    case MangaOcrEngineId.pairedHost:
      throw StateError('${spec.engine.wireName} does not run per page');
  }
}

// 外部 / 远程两条也必须 `yield*` 映射后的流、不在 async* 里 `await for`：挂在
// await for 上时取消订阅传不到底层（要等下一个事件走到 yield 才收尾，BUG-4800），
// 向导前台取消时 host 端清理就晚一拍甚至不发生。
Stream<MangaOcrBackgroundEvent> mangaOcrExternalEvents(
  MangaOcrJobSpec spec,
) async* {
  final MangaPageSnapshot sources = await MangaPageSnapshot.take(
    spec.imageDirPath,
  );
  yield* spec.engines.externalRunner!
      .run(spec.imageDirPath)
      .map(
        (MokuroRunEvent event) => event.finished
            ? MangaOcrBackgroundEvent.finished(
                pagesTotal: event.total,
                resultPath: event.mokuroPath!,
                sources: sources,
                external: true,
              )
            : MangaOcrBackgroundEvent.progress(
                pagesDone: event.done,
                pagesTotal: event.total,
              ),
      );
}

Stream<MangaOcrBackgroundEvent> mangaOcrRemoteEvents(
  MangaOcrJobSpec spec,
) async* {
  final MangaOcrRemoteTarget? target = spec.remoteTarget;
  if (target == null) {
    throw const MangaOcrRemoteException('no_host');
  }
  // 远程 finished 事件不带页数（done/total 恒 0）：用前面进度事件报过的总页数。
  int pagesTotal = 0;
  final MangaPageSnapshot sources = await MangaPageSnapshot.take(
    spec.imageDirPath,
  );
  yield* spec.engines.remoteRunner!
      .run(
        target: target,
        imageDirPath: spec.imageDirPath,
        volumeTitle: spec.volumeTitle,
      )
      .map((MangaOcrRemoteEvent event) {
        if (event.finished) {
          return MangaOcrBackgroundEvent.finished(
            pagesTotal: pagesTotal,
            resultPath: event.mangaJsonPath!,
            sources: sources,
            external: false,
          );
        }
        if (event.total > 0) pagesTotal = event.total;
        // 上传与 host 识别是两段各自从 0 数到总页数的进度：阶段必须带出去，否则
        // 消费方只看到同一条进度走完又从 0 再走一遍（BUG-3605）。
        return MangaOcrBackgroundEvent.progress(
          pagesDone: event.done,
          pagesTotal: event.total,
          uploading: event.uploading,
        );
      });
}
