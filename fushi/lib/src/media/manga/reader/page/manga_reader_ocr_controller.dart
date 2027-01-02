import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/diagnostics/manga_ocr_diag.dart';
import 'package:fushi/src/media/manga/manga_json_writeback.dart'
    show readMangaJsonInBackground, MangaJsonDocument, decodeMangaJsonInSlices;
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/online_manga_reader_session.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_cache_recovery.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_run_error_text.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart'
    show isSystemOcrModelUnavailableFailure;
import 'package:fushi/src/media/manga/reader/manga_read_aloud_controller.dart'
    show MangaPageTextUnavailableReason;
import 'package:fushi/src/media/manga/reader/manga_reader_auto_ocr.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart' show EpubBookRow, rootRegistry;
import 'package:fushi_engine/media/manga/manga_page_identity.dart';
import 'package:fushi_engine/media/manga/manga_pdf_text_layer.dart'
    show mangaVolumeOcrSettled, preservePdfTextLayerPage;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart'
    show mangaPayloadLostAiAnchors;
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart'
    show isMangaOcrRelayoutCandidate, isMangaOcrRelayoutPending;
import 'package:fushi_engine/ocr/manga_ocr_selected_service.dart'
    show resolveMangaOcrEngineSignature;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:path/path.dart' as p;

/// 漫画页交给 [MangaReaderOcrController] 的最小视图：当前在读哪一卷 / 哪一章、怎么
/// 把识别结果写回正文与 WebView 覆盖层、要弹窗时借页面的 `BuildContext`。OCR 本身
/// 不碰 widget 树，也不持有正文 payload（payload 仍归页面，单一真相源）。
abstract interface class MangaReaderOcrHost {
  /// 页面还挂着（`State.mounted`）。迟到的引擎探测 / 任务事件在页面卸载后一律丢弃。
  bool get ocrHostAlive;

  /// 本页的书身份（整卷任务在注册表里按它登记）。
  String get ocrHostBookKey;

  /// 当前卷 / 章的书行；换章期间可能为空。`extractDir` 就是本章的章目录。
  EpubBookRow? get ocrHostBookRow;

  /// 当前正文（页表 + 已有 OCR 块）。
  MokuroPayload? get ocrHostPayload;

  /// 当前页源；直读章是 [OnlineMangaReaderSession]。
  MangaReaderSession? get ocrHostPageSession;

  /// 读者眼前的页（0-based，与 payload 页号同一口径）。
  int get ocrHostCurrentPage;

  /// 当前章是在线直读章（没有章目录，只做页级边看边识别）。
  bool get ocrHostStreamingChapter;

  /// 当前是「本章未下载」态。
  bool get ocrHostChapterNotDownloaded;

  /// 正文装载失败（错误态）。
  bool get ocrHostLoadFailed;

  /// 页面正在做出处复习（复习期间不自动识别）。
  bool get ocrHostSourceReviewActive;

  /// 整卷任务的展示标题（通知 / 任务列表）。
  String get ocrHostVolumeTitle;

  /// 阅读器偏好 `ocrTrigger`（`'automatic'` / `'manual'` / `'off'`），按本书覆盖解析
  /// 后的值。
  String get ocrHostTrigger;

  /// 本页可用的 OCR 引擎（测试可注入；否则按 app 配置解析）。
  MangaOcrWizardEngines ocrHostEngines();

  /// Google Lens 上传前的同意弹窗；返回用户是否同意。
  Future<bool> ocrHostConfirmLensUpload();

  /// 打开整卷 OCR 向导（可选引擎，整卷重跑）；用户取消返回 null。
  Future<MangaOcrBackgroundJob?> ocrHostOpenRerunWizard(
    EpubBookRow row,
    int startPage,
  );

  /// 系统 OCR 缺模型 / Play 服务时的本地化引导弹窗（BUG-4705）。
  void ocrHostShowSystemOcrSetup();

  /// 正文 payload 被识别结果替换（页面 `setState` 写回自己的 payload）。
  void ocrHostApplyPayload(MokuroPayload payload);

  /// [pageIndex] 页的识别结果变了：不重建 WebView 文档，只把这一页告诉正文文档。挂不挂
  /// OCR 字符节点由窗口装载器按 OCR 窗口决定（`MangaWindowDocumentLoader
  /// .replacePageOcrOverlay`）——本控制器对每一页变化都报，不自己筛。
  Future<void> ocrHostReplacePageOverlay(int pageIndex, MokuroImage page);

  /// 当前窗口文档的 OCR 窗口（挂着 OCR 字符节点的页）。
  Set<int> ocrHostLoadedPageIndices();

  /// OCR 的可见状态（进度浮标 / 顶栏动作）变了，页面重建。
  void ocrHostChanged();

  /// 一页的识别结果被热替换（伴屏等快照订阅方要立刻刷新）。
  void ocrHostPageRecognized();

  // ── 页文字出口（漫画朗读的等待者，见 `manga_read_aloud_support.dart`）──────────────

  /// 正在等文字的页（直读识别器起来后逐一 request）。
  Iterable<int> get ocrPendingTextPages;

  /// 一页的 OCR 落定（热替换 / 整卷逐页）。
  void ocrPageTextArrived(int pageIndex, MokuroImage page);

  /// 一页识别失败。
  void ocrPageTextFailed(int pageIndex);

  /// 所有在等的页以 [reason] 落定（无引擎 / Lens 被拒 / 失败 / 取消）。
  void ocrPageTextUnavailable(MangaPageTextUnavailableReason reason);

  /// 识别来源变了（任务结束 / 放弃）：没有任何东西会再交出页文字时让等待者落定。
  void ocrPageTextSourcesChanged();

  /// 整卷完成：等待者按落盘结果落定。
  void ocrVolumeTextSettled(MokuroPayload payload);

  /// 开书时从逐页缓存补回了页（本卷 OCR 变了，在播的成品要重新核对）。
  void ocrVolumeTextRecovered();
}

/// 漫画阅读页的 OCR（会话态）：整卷任务的观察（任务本体归 app 级
/// [MangaOcrJobRegistry]，本对象只「开书时排上」+ 观察 HUD 进度、逐页热替换、取消）、
/// 在线直读章的边看边识别（[MangaStreamPageOcr]）、系统 OCR 引导、Google Lens 同意
/// 闸门、只缺行几何的旧卷升级（重排候选）与开书时的逐页缓存补回都在这里。页面只把
/// 识别结果写回自己的 payload 与 WebView 覆盖层（[MangaReaderOcrHost]）。
final class MangaReaderOcrController {
  MangaReaderOcrController({
    required MangaReaderOcrHost host,
    required MangaOcrJobRegistry registry,
    required PreferencesRepository prefs,
    required MangaOcrService Function() ocrService,
    required Future<void> Function(EpubBookRow row) repairAiGeometry,
  }) : _host = host,
       _registry = registry,
       _prefs = prefs,
       _ocrService = ocrService,
       _repairAiGeometry = repairAiGeometry {
    _registryChanges = registry.changes.listen((_) => _syncVolumeJob());
    _textEdits = registry.textEdits.listen(_reloadEditedText);
  }

  final MangaReaderOcrHost _host;
  final PreferencesRepository _prefs;
  final MangaOcrService Function() _ocrService;

  /// 修好这一卷里大模型改过字、丢了逐字热区的块；修完经注册表通知回来
  /// （[_reloadEditedText]）。
  final Future<void> Function(EpubBookRow row) _repairAiGeometry;

  /// 整卷 OCR 任务归 app 级注册表所有（BUG-2449）；本页只观察。
  /// [_volumeSubscription] 是观察者订阅，取消它不影响底层任务。
  final MangaOcrJobRegistry _registry;
  MangaOcrRunningJob? _observedJob;
  StreamSubscription<void>? _volumeSubscription;

  /// 注册表任务集合变化的订阅（[_syncVolumeJob]）。
  StreamSubscription<void>? _registryChanges;

  /// 识别文字被外部改过的通知（[_reloadEditedText]）。
  StreamSubscription<String>? _textEdits;
  int _textEditSerial = 0;

  /// 本页实例已自动排过的目录。取消 / 失败后不再自动重排（否则用户点了取消，下一次
  /// 设置变更又把它排回去）；换书重进页面才重来。
  final Set<String> _scheduledDirs = <String>{};
  bool _volumeStarting = false;

  /// 本卷的任务排在同书上一章之后、还没轮到（顶栏显示「排队中」）。
  bool _volumeQueued = false;

  /// 自动排任务时没有可用引擎：顶栏挂一颗琥珀色胶囊说明原因。
  bool _volumeNoEngine = false;

  /// 本进程内用户在哪个引擎偏好下拒绝过 Google Lens 自动上传：同一偏好下不再每开
  /// 一卷都弹同意框。[maybeStartVolume] / [maybeStartStreaming] 一旦看到偏好变了
  /// （设置面板换走引擎）就清掉，换回 Lens 时重新问；重启 app 也重新问。拒绝期间
  /// 顶栏给「识别本卷」，用户不必重启就能主动识别。
  static String? _lensAutoDeclinedFor;

  /// 本卷是否已经被整卷流程识别过（mokuro 导入 / 整卷 OCR / 下载自动 OCR）。
  ///
  /// 只有整卷流程**跑完**才把带文字块的结果写进 manga.json（中途取消 / 退出只留
  /// 逐页缓存）。所以开书时磁盘上的 payload 带 OCR 元数据或任何非空文字块 = 整卷
  /// 识别过，其中剩下的空页是真空白（扉页、纯图页），不再自动排任务——引擎是
  /// Google Lens 时那等于把整本书的空白页上传一遍。没跑完的卷下次进入会续跑，
  /// 已缓存的页直接命中。
  bool _volumeSettled = false;

  /// 本卷已由本地引擎识别过，但结果是只缺行几何的旧版（BUG-2813：多列气泡里点字
  /// 会命中别的列）。开书时自动排一次本地整卷任务，逐页只补几何、文字不重认；
  /// 只交给本地引擎，偏好解析到别的引擎就不动它（不会因此上传 Lens）。只凭元数据
  /// 判定，是**候选**：排之前还要确认当前本地模型真能原地升级
  /// （[_localEngineCanRelayout]）。
  bool _relayoutCandidate = false;

  bool _volumeRunning = false;
  int _volumeDone = 0;
  int _volumeTotal = 0;

  /// 远程引擎还在上传页图（计数是已上传页数，不是已识别页数，BUG-3605）。
  bool _volumeUploading = false;

  /// 本次整卷 OCR 实际生效的推理加速状态（BUG-1163：降级必须看得见）。
  MangaOcrAcceleration? _volumeAcceleration;

  /// 降级提示只弹一次，避免逐页事件刷屏。
  bool _volumeDegradeNotified = false;

  /// 在线直读章的边看边识别（[MangaStreamPageOcr]）；只在直读章、自动触发时有。
  MangaStreamPageOcr? _stream;
  bool _streamStarting = false;
  bool _streamBusy = false;

  /// 直读识别失败只提示一次（离线 / 源坏了时逐页失败会刷屏）。
  bool _streamFailureNotified = false;

  /// 诊断（CL9cgrzfJ1）：已到达、还没处理完的整卷进度事件数。只在诊断开着时接线
  /// 计数（[_observeVolumeJob]），关着恒为 0。
  int _diagBacklog = 0;

  /// 本次打开阅读器已弹过系统 OCR 引导（BUG-4705）：直读逐页 / 整卷两条路径都
  /// 可能报同一个设备级原因，弹一次就够。
  bool _systemOcrSetupShown = false;

  // ── 只读视图（页面 chrome / 伴屏 / 朗读读这些）──────────────────────────

  bool get volumeRunning => _volumeRunning;
  int get volumeDone => _volumeDone;
  int get volumeTotal => _volumeTotal;
  bool get volumeUploading => _volumeUploading;
  MangaOcrAcceleration? get volumeAcceleration => _volumeAcceleration;
  bool get volumeQueued => _volumeQueued;
  bool get volumeNoEngine => _volumeNoEngine;
  bool get volumeSettled => _volumeSettled;
  bool get streamBusy => _streamBusy;

  /// 阅读器里有识别在跑（整卷任务或直读识别），伴屏据此显示忙碌。
  bool get busy => _volumeRunning || _streamBusy;

  bool get _lensAutoDeclined =>
      _lensAutoDeclinedFor != null &&
      _lensAutoDeclinedFor == _prefs.mangaOcrEnginePreference;

  /// 本作品停用了阅读时的文字识别：打开、翻页、换章、改设置、补行几何、朗读都不
  /// 发起识别；只有用户点「识别」（本卷 / 重新识别 / 伴屏识别这一页）才识别。
  /// 已有的识别结果与逐页缓存照常显示。
  bool get _ocrOff => _host.ocrHostTrigger == 'off';

  /// 停用时停掉已经自动起来的识别（直读识别器会跟着翻页一直认下去，整卷任务会把整
  /// 卷认完），返回是否停用。
  bool _stopIfOcrOff() {
    if (!_ocrOff) return false;
    if (_stream != null) closeStream();
    if (_registry.cancelReaderAutomatic(_host.ocrHostBookKey)) {
      // 是停用停掉的、不是用户点了取消：改回「打开即识别」要能重新排上。
      _scheduledDirs.clear();
    }
    if (_volumeNoEngine) {
      _volumeNoEngine = false;
      _host.ocrHostChanged();
    }
    return true;
  }

  /// 当前章没有可供 OCR 读写的章目录：「本章未下载」态，或在线直读章（OCR 只对
  /// 下载完成的章在阅读器外起，设计稿 2026-09-12 §1.2 / §1.3）。
  bool get _noChapterOcr =>
      _host.ocrHostChapterNotDownloaded || _host.ocrHostStreamingChapter;

  /// 顶栏「识别本卷」：只在手动 / 停用、本卷还没识别过、也没有任务在跑 / 排队时出现。
  bool get showManualVolumeAction =>
      !_noChapterOcr &&
      (_host.ocrHostTrigger != 'automatic' || _lensAutoDeclined) &&
      !_volumeSettled &&
      !_volumeRunning &&
      !_volumeQueued;

  /// 顶栏「重新识别本卷」：本卷已识别过、也没有任务在跑 / 排队时出现。自动路径对
  /// 已识别的卷永不重排（不重送 Lens），换引擎重跑 / 识别质量不满意只能从这里来。
  bool get showRerunVolumeAction =>
      !_noChapterOcr && _volumeSettled && !_volumeRunning && !_volumeQueued;

  /// 还有东西会交出页文字：直读章看识别器在不在 / 在不在启动，本地卷看任务在不在
  /// 观察 / 排队 / 启动。朗读的等待者据此决定要不要以「失败」落定。
  bool get textSourcePending => _host.ocrHostStreamingChapter
      ? _stream != null || _streamStarting
      : _observedJob != null || _volumeQueued || _volumeStarting;

  /// 页源 [session] 还被本书在跑的整卷任务拿着（在线 OCR 靠它取页图）：任务还在跑
  /// 就由注册表在任务结束时关，页面不关。
  bool ownsSession(MangaReaderSession session) =>
      _registry.running(_host.ocrHostBookKey)?.ownsSession(session) ?? false;

  // ── 生命周期 ──────────────────────────────────────────────────────────

  /// 页面卸载。BUG-2449：这里只是不再观察；整卷 OCR 任务归注册表所有，退出页面照跑。
  void dispose() {
    unawaited(_volumeSubscription?.cancel());
    _volumeSubscription = null;
    _observedJob = null;
    unawaited(_registryChanges?.cancel());
    _registryChanges = null;
    unawaited(_textEdits?.cancel());
    _textEdits = null;
    closeStream();
  }

  /// 换章装正文之前：上一章直读识别的页图目录随会话一起关，识别器先停；排队 / 无引擎
  /// 胶囊只对上一章成立。
  void beginChapter() {
    closeStream();
    clearChapterFlags();
  }

  /// 「排队中」「没有引擎」两颗胶囊只对上一章成立（调用方随后 `setState`）。
  void clearChapterFlags() {
    _volumeQueued = false;
    _volumeNoEngine = false;
  }

  /// 新正文装上（在页面的 `setState` 里调）：按磁盘上的 payload 判定本卷识别过没有、
  /// 是不是只缺行几何的旧卷。PDF 文字层块不算识别结果（见 [mangaVolumeOcrSettled]）。
  void adoptPayload(MokuroPayload payload) {
    _volumeSettled = mangaVolumeOcrSettled(payload);
    _relayoutCandidate = isMangaOcrRelayoutCandidate(payload.ocr);
  }

  /// 正文首屏装好之后：直读章起页级识别；本地卷补回逐页缓存、接回在跑的任务、按需
  /// 排整卷任务。
  void onChapterPresented({
    required EpubBookRow row,
    required MokuroPayload payload,
    required bool streaming,
  }) {
    // 在线直读章没有章目录可供整卷 OCR 读写：缓存恢复、任务接回、整卷识别全部
    // 跳过，改由页级识别从读者当前页起边看边识别。
    if (streaming) {
      unawaited(maybeStartStreaming());
      return;
    }
    final String directory = rootRegistry.localPathOrEmpty(row.extractDir);
    // A cancelled/background task intentionally does not replace manga.json,
    // but every atomic page cache is already safe to use. Restore those pages
    // after the first paint so opening a large book stays fast and both local
    // ONNX and Lens results remain queryable across reader restarts.
    unawaited(
      _recoverIncrementalCache(
        directory,
        p.join(directory, row.epubPath),
        payload,
      ),
    );
    if (mangaPayloadLostAiAnchors(payload)) unawaited(_repairLostAnchors(row));
    _reattachRunningJob(directory);
    unawaited(maybeStartVolume());
  }

  /// 读者翻页：在跑的整卷任务改道到这页，直读识别窗口跟到这页。起点只在开跑时定
  /// 一次，而手机上本地模型一页几十秒、读者翻得比识别快，不改道的话翻到的页永远
  /// 还没轮到，体感就是「要等整卷识别完才能查词」。
  void onReaderPageChanged(int pageIndex) {
    if (mangaOcrDiagEnabled()) _diagTurn(pageIndex);
    focusVolumeOn(pageIndex);
    _stream?.focus(pageIndex);
  }

  /// 诊断：每次翻页一行队列 / 缓存快照（CL9cgrzfJ1「翻页越来越慢」要看的就是这几个
  /// 数是不是随页数一路涨）。
  void _diagTurn(int pageIndex) {
    final MokuroPayload? payload = _host.ocrHostPayload;
    final int pages = payload?.images.length ?? 0;
    final int ocrPages =
        payload?.images.where((MokuroImage i) => i.blocks.isNotEmpty).length ??
        0;
    final MangaStreamPageOcr? stream = _stream;
    mangaOcrDiag(
      'reader turn page=$pageIndex '
      'volume=${_volumeRunning ? 'running' : 'idle'} '
      'done=$_volumeDone/$_volumeTotal backlog=$_diagBacklog '
      'ocr-pages=$ocrPages/$pages '
      'stream=${stream == null ? '-' : stream.diagSnapshot} '
      '${mangaImageCacheSnapshot()}',
    );
  }

  /// 诊断：一次热替换（写 payload + 换覆盖层）的耗时。[watch] 在写 payload 前起表，
  /// [setMs] 是写 payload 那段。
  void _diagApplied(String path, int pageIndex, Stopwatch watch, int setMs) {
    mangaOcrDiag(
      'reader apply path=$path page=$pageIndex set=${setMs}ms '
      'overlay=${watch.elapsedMilliseconds - setMs}ms backlog=$_diagBacklog',
    );
  }

  /// 伴屏「识别这一页」：已有在跑的整卷任务或直读识别器时改道给它，返回 true；
  /// 都没有时返回 false，由调用方一次性识别。
  bool delegatePage(int pageIndex) {
    final MangaOcrRunningJob? job = _observedJob;
    if (job != null) {
      focusVolumeOn(pageIndex, job: job);
      return true;
    }
    final MangaStreamPageOcr? stream = _stream;
    if (stream != null) {
      stream.focus(pageIndex);
      return true;
    }
    return false;
  }

  /// 朗读要 [pageIndex] 页的文字：直读章起识别器（手动触发也起）并按需识别这一页；
  /// 本地卷排整卷任务并改道到这一页。
  ///
  /// 直读章按需识别而不是 focus：focus 是读者翻页语义（挪识别窗口、同一页原地不
  /// 重试），预取下一页会把读者眼前的窗口挪走，失败过的页再要时也不会重跑。request
  /// 保证这一页一定有结局（[MangaReaderOcrHost.ocrPageTextArrived] /
  /// [MangaReaderOcrHost.ocrPageTextFailed]）。识别器还在启动时这里拿不到它，由启动
  /// 完成处把在等的页逐一 request（[maybeStartStreaming]）。
  ///
  /// 作品停用了文字识别时朗读不起新识别（点的是朗读，不是识别）：用户点出来的任务
  /// 在跑就改道过去等它，否则以 [MangaPageTextUnavailableReason.ocrOff] 落定。
  Future<void> requestPageText(int pageIndex) async {
    if (_stopIfOcrOff()) {
      if (textSourcePending) {
        focusVolumeOn(pageIndex);
      } else {
        _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.ocrOff);
      }
      return;
    }
    if (_host.ocrHostStreamingChapter) {
      await maybeStartStreaming(userInitiated: true);
      _stream?.request(pageIndex);
    } else {
      await maybeStartVolume(userInitiated: true);
      focusVolumeOn(pageIndex);
    }
  }

  // ── 整卷任务 ──────────────────────────────────────────────────────────

  /// 打开整卷 OCR 向导（可选引擎，含外部 mokuro / 已配对主机），整卷重跑本卷 / 本章
  /// 并把任务交给注册表；完成后由既有的观察链（[_syncVolumeJob]）热替换正文。
  Future<void> rerunVolume() async {
    final EpubBookRow? row = _host.ocrHostBookRow;
    if (!_host.ocrHostAlive ||
        row == null ||
        _host.ocrHostPayload == null ||
        _noChapterOcr) {
      return;
    }
    final String directory = rootRegistry.localPathOrEmpty(row.extractDir);
    final MangaOcrBackgroundJob? job = await _host.ocrHostOpenRerunWizard(
      row,
      _host.ocrHostCurrentPage,
    );
    if (job == null || !_host.ocrHostAlive) return;
    unawaited(
      _registry.enqueue(
        job: job,
        mangaJsonPath: p.join(directory, row.epubPath),
      ),
    );
    _syncVolumeJob();
  }

  /// 注册表任务集合变化（起了 / 结束了 / 入队了 / 轮到了）：刷新「排队中」胶囊，
  /// 并在本卷的任务开跑时接上观察——排在同书上一章之后的任务、作品页或下载钩子
  /// 排的任务都从这里接回，不依赖是谁排的。
  void _syncVolumeJob() {
    final EpubBookRow? row = _host.ocrHostBookRow;
    if (!_host.ocrHostAlive ||
        row == null ||
        _host.ocrHostPayload == null ||
        _noChapterOcr) {
      return;
    }
    final bool queued = _registry
        .queuedDirectories(_host.ocrHostBookKey)
        .any(
          (String directory) => p.equals(
            directory,
            rootRegistry.localPathOrEmpty(row.extractDir),
          ),
        );
    if (queued != _volumeQueued) {
      _volumeQueued = queued;
      _host.ocrHostChanged();
    }
    if (_observedJob == null) {
      _reattachRunningJob(rootRegistry.localPathOrEmpty(row.extractDir));
    }
    // 排队的任务被放弃 / 结束了又没接上新任务：朗读等的页文字不会再来。
    _host.ocrPageTextSourcesChanged();
  }

  /// 进入即整卷识别：本卷 / 本章还没识别过就排一个整卷任务，从当前页开始跑。
  ///
  /// 开书完成、设置面板改了引擎 / 触发方式时各调一次；[userInitiated] 是手动模式
  /// 下顶栏的「识别本卷」。自动路径在本页实例里对同一目录只排一次（用户取消 / 任务
  /// 失败后不会被下一次设置变更悄悄排回去）；没有可用引擎不记账，下完模型再调就会排。
  Future<void> maybeStartVolume({bool userInitiated = false}) async {
    if (!userInitiated && _stopIfOcrOff()) return;
    // 直读章没有整卷任务可排，走页级的边看边识别（设置面板改了触发方式 / 引擎
    // 时也经这里进来）。
    if (_host.ocrHostStreamingChapter && !userInitiated) {
      unawaited(maybeStartStreaming());
      return;
    }
    final EpubBookRow? row = _host.ocrHostBookRow;
    if (!_host.ocrHostAlive ||
        row == null ||
        _host.ocrHostPayload == null ||
        _host.ocrHostLoadFailed ||
        _noChapterOcr ||
        _host.ocrHostSourceReviewActive ||
        (_volumeSettled && !_relayoutCandidate) ||
        _volumeStarting) {
      return;
    }
    // 已识别、只缺行几何的本地卷：只补几何，不是新的一次识别——不看触发方式，
    // 也不接受除本地引擎之外的任何引擎（BUG-2813）。
    final bool relayout = _volumeSettled && _relayoutCandidate;
    final String directory = rootRegistry.localPathOrEmpty(row.extractDir);
    if (relayout) {
      final bool canRelayout = await _localEngineCanRelayout();
      if (!_host.ocrHostAlive) return;
      if (!canRelayout) {
        // 当前本地模型推不出这份旧缓存（换了本地模型或模型文件）：排下去就是一次
        // 整卷重新识别而不是升级，自动路径什么都不做，本页也不再为它排。
        _relayoutCandidate = false;
        _host.ocrHostChanged();
        return;
      }
    }
    final String enginePreference = _prefs.mangaOcrEnginePreference;
    _forgetStaleLensDecline(enginePreference);
    if (!userInitiated &&
        ((!relayout && _host.ocrHostTrigger == 'manual') ||
            _scheduledDirs.contains(directory))) {
      return;
    }
    _volumeStarting = true;
    try {
      final MangaReaderVolumeOcrOutcome outcome =
          await startMangaReaderVolumeOcr(
            bookKey: _host.ocrHostBookKey,
            imageDirPath: directory,
            mangaJsonPath: p.join(directory, row.epubPath),
            volumeTitle: _host.ocrHostVolumeTitle,
            startPage: _host.ocrHostCurrentPage,
            engines: _host.ocrHostEngines(),
            registry: _registry,
            preference: MangaOcrEnginePreferenceKey.fromKey(enginePreference),
            lensLanguage: _ocrLanguage,
            requiredEngine: relayout ? MangaOcrEngineId.localOnnx : null,
            automatic: !userInitiated,
            confirmLensUpload: () =>
                _confirmLensUpload(enginePreference, userInitiated),
          );
      // 探测引擎期间用户把本作品停用了：刚排上的自动任务一并停掉。
      if (!userInitiated && _stopIfOcrOff()) return;
      final EpubBookRow? now = _host.ocrHostBookRow;
      if (!_host.ocrHostAlive ||
          _noChapterOcr ||
          now == null ||
          !p.equals(rootRegistry.localPathOrEmpty(now.extractDir), directory)) {
        return;
      }
      switch (outcome) {
        case MangaReaderVolumeOcrQueued():
        case MangaReaderVolumeOcrAlreadyScheduled():
          _scheduledDirs.add(directory);
          if (_volumeNoEngine) {
            _volumeNoEngine = false;
            _host.ocrHostChanged();
          }
          _syncVolumeJob();
        case MangaReaderVolumeOcrNotApplicable():
          // 行几何升级只交给本地引擎；偏好已换成别的引擎就保持原样。
          _scheduledDirs.add(directory);
        case MangaReaderVolumeOcrNoEngine() when relayout:
          // 本地模型被删了：旧结果照常可用，不挂「没有引擎」胶囊。
          _scheduledDirs.add(directory);
        case MangaReaderVolumeOcrNoEngine():
          if (userInitiated) {
            FushiToast.show(
              msg: t.manga_reader_ocr_unavailable,
              severity: ToastSeverity.error,
            );
          }
          _volumeNoEngine = true;
          _host.ocrHostChanged();
          _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.noEngine);
        case MangaReaderVolumeOcrLensDeclined():
          // 刷新顶栏：拒绝后「识别本卷」要出现。
          _host.ocrHostChanged();
          _host.ocrPageTextUnavailable(
            MangaPageTextUnavailableReason.lensDeclined,
          );
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.autoVolumeOcr',
        error,
        stack,
      );
      _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.failed);
    } finally {
      _volumeStarting = false;
      // 探测引擎 / 等授权期间换了章：上面因目录不符直接返回，而新章那次调用又被
      // _volumeStarting 挡掉了——这里替新章补排一次（按目录去重，不会循环）。
      final EpubBookRow? now = _host.ocrHostBookRow;
      if (_host.ocrHostAlive &&
          now != null &&
          !p.equals(rootRegistry.localPathOrEmpty(now.extractDir), directory)) {
        unawaited(maybeStartVolume());
      }
    }
  }

  /// 偏好已经换走了被拒的那个引擎：清掉「拒绝过 Lens」，换回 Lens 时重新问。
  void _forgetStaleLensDecline(String enginePreference) {
    if (_lensAutoDeclinedFor != null &&
        _lensAutoDeclinedFor != enginePreference) {
      _lensAutoDeclinedFor = null;
    }
  }

  /// Lens 同意闸门（整卷 / 直读同一口径）：自动路径在本偏好下被拒过就不再问；自动
  /// 路径被拒记账，用户主动发起的不记。
  Future<bool> _confirmLensUpload(
    String enginePreference,
    bool userInitiated,
  ) async {
    if ((!userInitiated && (_lensAutoDeclined || _ocrOff)) ||
        !_host.ocrHostAlive) {
      return false;
    }
    final bool accepted = await _host.ocrHostConfirmLensUpload();
    if (!accepted && !userInitiated) {
      _lensAutoDeclinedFor = enginePreference;
    }
    return accepted;
  }

  /// 当前本地模型能否从本卷记录的旧版逐页缓存原地只补行几何（BUG-2813）：整卷
  /// 任务的缓存签名（与 [_recoverIncrementalCache] 同一个解析入口）必须推得出
  /// 本卷 manga.json 记录的旧签名。解析失败按「不能」处理——宁可不自动升级，也不
  /// 能排出一次用户没要求的整卷重认。
  Future<bool> _localEngineCanRelayout() async {
    try {
      final String? signature = await resolveMangaOcrEngineSignature(
        _ocrService(),
      );
      if (signature == null) return false;
      return isMangaOcrRelayoutPending(
        _host.ocrHostPayload?.ocr,
        localEngineSignature: signature,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.relayoutCheck',
        error,
        stack,
      );
      return false;
    }
  }

  Future<void> _recoverIncrementalCache(
    String managedDirectory,
    String mangaJsonPath,
    MokuroPayload loadedPayload,
  ) async {
    try {
      final String? localSignature = await resolveMangaOcrEngineSignature(
        _ocrService(),
      );
      final MangaOcrCacheRecovery recovery = await recoverCachedMangaOcr(
        managedDirectory: managedDirectory,
        basePayload: loadedPayload,
        mangaJsonPath: mangaJsonPath,
        localEngineSignature: localSignature,
      );
      final MokuroPayload? current = _host.ocrHostPayload;
      if (!_host.ocrHostAlive ||
          recovery.recoveredPageIndices.isEmpty ||
          current == null ||
          current.images.length != recovery.payload.images.length ||
          _host.ocrHostBookRow?.extractDir !=
              rootRegistry.toStoredNullable(managedDirectory)) {
        return;
      }
      final List<MokuroImage> merged = List<MokuroImage>.of(current.images);
      for (final int pageIndex in recovery.recoveredPageIndices) {
        final MokuroImage recovered = recovery.payload.images[pageIndex];
        final MokuroImage existing = merged[pageIndex];
        if (existing.blocks.isNotEmpty) continue;
        merged[pageIndex] = MokuroImage(
          url: existing.url,
          size: recovered.size,
          blocks: recovered.blocks,
        );
      }
      final MokuroPayload recoveredPayload = MokuroPayload(
        images: merged,
        ocr: recovery.payload.ocr ?? current.ocr,
      );
      _host.ocrHostApplyPayload(recoveredPayload);
      // 补回的页改变了本卷 OCR：在播的成品对不上就停（不带错位下标高亮）。
      _host.ocrVolumeTextRecovered();

      for (final int pageIndex in recovery.recoveredPageIndices) {
        // 逐页等脚本期间可能换了章，或这一页又被整卷任务热替换过：报的是此刻正文里的页。
        final MokuroPayload? latest = _host.ocrHostPayload;
        if (!_host.ocrHostAlive ||
            latest == null ||
            pageIndex >= latest.images.length ||
            _host.ocrHostBookRow?.extractDir !=
                rootRegistry.toStoredNullable(managedDirectory)) {
          return;
        }
        await _host.ocrHostReplacePageOverlay(
          pageIndex,
          latest.images[pageIndex],
        );
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.recoverIncrementalOcrCache',
        error,
        stack,
      );
    }
  }

  Future<void> _repairLostAnchors(EpubBookRow row) async {
    try {
      await _repairAiGeometry(row);
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.repairAiGeometry',
        error,
        stack,
      );
    }
  }

  /// 重进一本正在跑整卷 OCR 的书 / 章：接回注册表里的任务，HUD 从当前进度接着显示。
  ///
  /// 只接目录一致的任务：在线书按章各有章目录（`chapters/<digest>`），A 章的任务
  /// 不能把结果热替换到 B 章的页上。
  void _reattachRunningJob(String imageRoot) {
    final MangaOcrRunningJob? running = _registry.running(_host.ocrHostBookKey);
    if (running == null) return;
    if (p.equals(running.job.managedDirectory, imageRoot)) {
      _observeVolumeJob(running);
    }
  }

  /// 换章：先不再观察旧章的整卷任务（任务本身照跑），装好新章后按目录接回。
  void detachVolumeObserver() {
    unawaited(_volumeSubscription?.cancel());
    _volumeSubscription = null;
    _observedJob = null;
    _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.cancelled);
    if (_host.ocrHostAlive && _volumeRunning) {
      _volumeRunning = false;
      _host.ocrHostChanged();
    }
  }

  /// 让在跑的整卷任务（默认是正在观察的那个）改道到阅读器第 [pageIndex] 页。
  ///
  /// 交给任务的是这页的页身份（[mangaPageId]），不是页号：任务按自己枚举的目录
  /// 编页号，与本卷页表不一定一一对应（反馈 -5BJ11GqOk）。
  void focusVolumeOn(int pageIndex, {MangaOcrRunningJob? job}) {
    final MangaOcrRunningJob? target = job ?? _observedJob;
    final MokuroPayload? payload = _host.ocrHostPayload;
    if (target == null ||
        payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return;
    }
    target.focusPage(mangaPageId(payload.images[pageIndex].url));
  }

  /// 观察注册表里的任务：进度态、逐页热替换、完成刷新都从这里来。
  void _observeVolumeJob(MangaOcrRunningJob running) {
    if (identical(_observedJob, running)) return;
    unawaited(_volumeSubscription?.cancel());
    _observedJob = running;
    // 接回的可能是下载钩子 / 作品页从第一页排的任务：先让它从读者眼前这页跑。
    focusVolumeOn(_host.ocrHostCurrentPage, job: running);
    final MangaOcrBackgroundEvent? snapshot = running.lastEvent;
    _volumeRunning = true;
    _volumeDone = snapshot?.pagesDone ?? 0;
    _volumeTotal = snapshot?.pagesTotal ?? 0;
    _volumeUploading = snapshot?.uploading ?? false;
    _volumeAcceleration = null;
    _volumeDegradeNotified = false;
    _host.ocrHostChanged();
    _diagBacklog = 0;
    Stream<MangaOcrBackgroundEvent> events = running.events;
    if (mangaOcrDiagEnabled()) {
      events = events.map((MangaOcrBackgroundEvent event) {
        _diagBacklog++;
        return event;
      });
    }
    _volumeSubscription = events
        .asyncMap(_handleVolumeEvent)
        .listen(
          (_) {},
          onError: (Object error, StackTrace stack) {
            ErrorLogService.instance.log(
              'MangaFushiPage.wholeVolumeOcr',
              error,
              stack,
            );
            _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.failed);
            if (!_host.ocrHostAlive) return;
            _volumeRunning = false;
            _host.ocrHostChanged();
            if (_showSystemOcrSetupFor(running.job.engine, error)) return;
            FushiToast.show(
              msg:
                  '${t.manga_ocr_wizard_failed}: '
                  '${mangaOcrRunErrorMessage(error, language: _ocrLanguage)}',
              severity: ToastSeverity.error,
            );
          },
          onDone: () {
            _volumeSubscription = null;
            _observedJob = null;
            _host.ocrPageTextSourcesChanged();
            if (_host.ocrHostAlive && _volumeRunning) {
              _volumeRunning = false;
              _host.ocrHostChanged();
            }
          },
        );
  }

  Future<void> _handleVolumeEvent(MangaOcrBackgroundEvent event) async {
    if (_diagBacklog > 0) _diagBacklog--;
    if (!_host.ocrHostAlive) return;
    _observeAcceleration(event.acceleration);
    if (event.finished) {
      await _finishVolume(event);
      return;
    }
    _volumeDone = event.pagesDone;
    _volumeTotal = event.pagesTotal;
    _volumeUploading = event.uploading;
    _host.ocrHostChanged();
    final MokuroImage? page = event.page;
    final MokuroPayload? current = _host.ocrHostPayload;
    if (page == null || current == null) return;
    // 按页身份对回本卷的页：event.pageIndex 是任务自己枚举目录得到的页号，目录里
    // 多一张不在页表里的图时与阅读器页号错开，按它写会把框挂到邻页（反馈
    // -5BJ11GqOk）。不在页表里的图（任务多识别的那张）没有可挂的页。
    final int? pageIndex = mangaPageIndexOf(
      current.images.map((MokuroImage image) => image.url),
      mangaPageId(page.url),
    );
    if (pageIndex == null) return;
    final List<MokuroImage> images = List<MokuroImage>.of(current.images);
    // 逐页进度只带 OCR 块：保留这页的 PDF 文字层（与落盘时同一合并规则）。
    final MokuroImage merged = preservePdfTextLayerPage(
      current.images[pageIndex],
      page,
    );
    images[pageIndex] = merged;
    final Stopwatch? watch = mangaOcrDiagEnabled()
        ? (Stopwatch()..start())
        : null;
    _host.ocrHostApplyPayload(MokuroPayload(images: images, ocr: current.ocr));
    _host.ocrPageTextArrived(pageIndex, merged);
    final int setMs = watch?.elapsedMilliseconds ?? 0;
    await _host.ocrHostReplacePageOverlay(pageIndex, merged);
    if (watch != null) _diagApplied('volume', pageIndex, watch, setMs);
  }

  /// 记录并（首次）提示本次任务真正生效的执行后端。
  ///
  /// BUG-1163：GPU EP 被插件拒绝时实现会静默重建 CPU 会话；不提示的话用户在
  /// 整卷 OCR 上只会觉得「怎么这么慢」，无从判断自己根本没在用 GPU。
  void _observeAcceleration(MangaOcrAcceleration? acceleration) {
    if (acceleration == null) return;
    if (identical(acceleration, _volumeAcceleration)) return;
    _volumeAcceleration = acceleration;
    _host.ocrHostChanged();
    if (!acceleration.degraded || _volumeDegradeNotified) return;
    _volumeDegradeNotified = true;
    FushiToast.show(
      msg: t.manga_ocr_acceleration_degraded(
        engine: acceleration.label,
        reason: acceleration.degradeReasons.join('; '),
      ),
      severity: ToastSeverity.warning,
    );
  }

  /// 眼前这一卷 / 章的识别文字被外部改过（`rewriteMangaPageTexts`，已落盘）：从盘上重读，
  /// 换正文与覆盖层。只换了框里的字，翻页位置与任务状态都不动。
  Future<void> _reloadEditedText(String directory) async {
    final int serial = ++_textEditSerial;
    String? path() {
      final EpubBookRow? row = _host.ocrHostBookRow;
      if (!_host.ocrHostAlive ||
          row == null ||
          _host.ocrHostPayload == null ||
          _host.ocrHostStreamingChapter ||
          !p.equals(rootRegistry.localPathOrEmpty(row.extractDir), directory)) {
        return null;
      }
      return p.join(directory, row.epubPath);
    }

    final String? at = path();
    if (at == null) return;
    try {
      final MokuroPayload payload = await readMangaJsonInBackground(at);
      // 读盘期间换了章，或又改了一次（那一次自己会读到更新的）。
      if (path() != at || serial != _textEditSerial) return;
      _host.ocrHostApplyPayload(payload);
      // 按内容算签名的卷，签名跟着文字变：手里那份成品要重新核对。
      _host.ocrVolumeTextRecovered();
      await _replaceLoadedOverlays(payload);
      // 盘上没有逐页缓存补回的那些页（它们只在内存里），整卷换成盘上的之后再补一次。
      await _recoverIncrementalCache(directory, at, payload);
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.reloadEditedText',
        error,
        stack,
      );
    }
  }

  /// 正文整卷换过之后，把当前窗口里挂着的页换成新的覆盖层。
  Future<void> _replaceLoadedOverlays(MokuroPayload payload) async {
    for (final int pageIndex in _host.ocrHostLoadedPageIndices()) {
      if (pageIndex >= 0 && pageIndex < payload.images.length) {
        await _host.ocrHostReplacePageOverlay(
          pageIndex,
          payload.images[pageIndex],
        );
      }
    }
  }

  Future<void> _finishVolume(MangaOcrBackgroundEvent event) async {
    // 落盘已由注册表在转发 finished 之前完成（BUG-2449）；这里只刷新本页显示。
    final MangaOcrRunningJob? job = _observedJob;
    final MangaJsonDocument? written = job?.result;
    if (written == null || !_host.ocrHostAlive) return;
    final MokuroPayload payload = await decodeMangaJsonInSlices(written);
    // 解码期间换了章 / 用户取消了：这份结果不是现在这一卷的。
    if (!_host.ocrHostAlive || !identical(_observedJob, job)) return;
    _volumeSettled = true;
    _relayoutCandidate = isMangaOcrRelayoutCandidate(payload.ocr);
    _volumeDone = event.pagesTotal;
    _volumeTotal = event.pagesTotal;
    _volumeUploading = false;
    _volumeRunning = false;
    _host.ocrHostApplyPayload(payload);
    _host.ocrVolumeTextSettled(payload);
    await _replaceLoadedOverlays(payload);
    // 整卷 OCR 只是就地重写已入库书的 manga.json，没有发生任何导入：这里必须用
    // OCR 语义的文案，不能复用向导的「漫画已导入」（用户在阅读器里跑完 OCR 却看到
    // 「导入已完成」）。
    FushiToast.show(msg: t.manga_ocr_done, severity: ToastSeverity.success);
  }

  /// HUD 取消按钮：这是用户**真停**任务的入口（区别于退出页面的仅不再观察）。
  void cancelVolume() {
    // 用户真停了：本页实例里不再自动把这一卷排回去（重开这卷才会续跑）。
    final String? directory = rootRegistry.tryResolveNullable(
      _host.ocrHostBookRow?.extractDir,
    );
    if (directory != null) _scheduledDirs.add(directory);
    unawaited(_registry.cancel(_host.ocrHostBookKey));
    unawaited(_volumeSubscription?.cancel());
    _volumeSubscription = null;
    _observedJob = null;
    _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.cancelled);
    if (_host.ocrHostAlive) {
      _volumeRunning = false;
      _volumeDone = 0;
      _volumeTotal = 0;
      _volumeUploading = false;
      _host.ocrHostChanged();
    }
  }

  // ── 在线直读章的边看边识别 ────────────────────────────────────────────

  /// 在线直读章的边看边识别：从读者当前页起识别眼前这页与后面几页，识别完一页
  /// 热替换一页（[MangaStreamPageOcr]）。手动触发模式下不自动识别；
  /// [userInitiated]（漫画朗读要这页的文字）不受手动模式限制；作品停用时一律不起（直读章没有
  /// 「识别」按钮，伴屏「识别这一页」是一次性的、不经这里）。
  Future<void> maybeStartStreaming({bool userInitiated = false}) async {
    if (_stopIfOcrOff()) return;
    final MangaReaderSession? session = _host.ocrHostPageSession;
    if (!_host.ocrHostAlive ||
        !_host.ocrHostStreamingChapter ||
        session is! OnlineMangaReaderSession ||
        _stream != null ||
        _streamStarting ||
        _host.ocrHostSourceReviewActive ||
        (!userInitiated && _host.ocrHostTrigger == 'manual')) {
      return;
    }
    final String enginePreference = _prefs.mangaOcrEnginePreference;
    _forgetStaleLensDecline(enginePreference);
    _streamStarting = true;
    MangaStreamOcrSetup? setup;
    try {
      setup = await prepareMangaStreamOcr(
        imageDirPath: session.directory.path,
        engines: _host.ocrHostEngines(),
        preference: MangaOcrEnginePreferenceKey.fromKey(enginePreference),
        lensLanguage: _ocrLanguage,
        confirmLensUpload: () =>
            _confirmLensUpload(enginePreference, userInitiated),
      );
      // 引擎探测 / 等授权期间换了章或退出了（这个会话已经不是当前的），或本作品停用了。
      if (_ocrOff ||
          !_host.ocrHostAlive ||
          !identical(_host.ocrHostPageSession, session) ||
          session.isClosed) {
        if (setup is MangaStreamOcrReady) {
          unawaited(setup.recognizer.close());
        }
        return;
      }
      switch (setup) {
        case MangaStreamOcrReady(
          :final MangaOcrEngineId engine,
          :final MangaStreamPageRecognizer recognizer,
          :final MangaStreamAiRefinement? ai,
        ):
          if (_volumeNoEngine) {
            _volumeNoEngine = false;
            _host.ocrHostChanged();
          }
          final MangaStreamPageOcr ocr = MangaStreamPageOcr(
            pageCount: session.pageCount,
            pageFile: session.localFile,
            recognizer: recognizer,
            ai: ai,
            onAiError: (Object error, StackTrace stack) => ErrorLogService
                .instance
                .log('MangaFushiPage.streamOcrAi', error, stack),
            onPage: _applyStreamPage,
            onPageFailed: _host.ocrPageTextFailed,
            onBusyChanged: (bool busy) {
              if (_host.ocrHostAlive && _streamBusy != busy) {
                _streamBusy = busy;
                _host.ocrHostChanged();
              }
            },
            onError: (Object error, StackTrace stack) =>
                _onStreamError(engine, error, stack),
          );
          _stream = ocr;
          ocr.focus(_host.ocrHostCurrentPage);
          // 启动期间登记的朗读等待者（当时识别器还不存在）：逐页按需识别，
          // 保证每一页都有结局，而不是只靠读者窗口碰巧覆盖到。
          for (final int page in _host.ocrPendingTextPages.toList()) {
            ocr.request(page);
          }
        case MangaStreamOcrNoEngine():
          _volumeNoEngine = true;
          _host.ocrHostChanged();
          _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.noEngine);
        case MangaStreamOcrLensDeclined():
          _host.ocrPageTextUnavailable(
            MangaPageTextUnavailableReason.lensDeclined,
          );
        case MangaStreamOcrUnsupported():
          _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.failed);
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.streamOcr', error, stack);
      _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.failed);
    } finally {
      _streamStarting = false;
      // 探测引擎 / 等授权期间换了章：新章那次调用被 _streamStarting 挡掉了，
      // 这里替它补一次（新章不是直读章时直接返回）。
      if (_host.ocrHostAlive && !identical(_host.ocrHostPageSession, session)) {
        unawaited(maybeStartStreaming());
      }
    }
  }

  /// 直读页识别完：只换这一页的文字层，不重建 WebView 文档、不打断阅读。
  void _applyStreamPage(int pageIndex, MokuroImage page) {
    final MokuroPayload? current = _host.ocrHostPayload;
    if (!_host.ocrHostAlive ||
        !_host.ocrHostStreamingChapter ||
        current == null ||
        pageIndex < 0 ||
        pageIndex >= current.images.length) {
      return;
    }
    putRecognizedPage(pageIndex, page);
  }

  /// Hot-swaps one page's recognised text into the payload and its overlay
  /// without rebuilding the WebView document (streaming page OCR, the
  /// companion's "OCR this page").
  void putRecognizedPage(int pageIndex, MokuroImage page) {
    final MokuroPayload? current = _host.ocrHostPayload;
    if (current == null ||
        pageIndex < 0 ||
        pageIndex >= current.images.length) {
      return;
    }
    final MokuroImage existing = current.images[pageIndex];
    // url 保留直读占位那份（WebView 按它取图）；尺寸取识别时的真实像素，框坐标
    // 就在这个坐标系里。
    final MokuroImage merged = MokuroImage(
      url: existing.url,
      size: page.size,
      blocks: page.blocks,
    );
    final List<MokuroImage> images = List<MokuroImage>.of(current.images);
    images[pageIndex] = merged;
    final Stopwatch? watch = mangaOcrDiagEnabled()
        ? (Stopwatch()..start())
        : null;
    _host.ocrHostApplyPayload(MokuroPayload(images: images, ocr: current.ocr));
    _host.ocrPageTextArrived(pageIndex, merged);
    final int setMs = watch?.elapsedMilliseconds ?? 0;
    final Future<void> overlay = _host.ocrHostReplacePageOverlay(
      pageIndex,
      merged,
    );
    unawaited(
      watch == null
          ? overlay
          : overlay.whenComplete(
              () => _diagApplied('page', pageIndex, watch, setMs),
            ),
    );
    _host.ocrHostPageRecognized();
  }

  void _onStreamError(MangaOcrEngineId engine, Object error, StackTrace stack) {
    ErrorLogService.instance.log('MangaFushiPage.streamOcrPage', error, stack);
    if (!_host.ocrHostAlive || _streamFailureNotified) return;
    _streamFailureNotified = true;
    if (_showSystemOcrSetupFor(engine, error)) return;
    FushiToast.show(
      msg:
          '${t.manga_ocr_wizard_failed}: '
          '${mangaOcrRunErrorMessage(error, language: _ocrLanguage)}',
      severity: ToastSeverity.error,
    );
  }

  /// 当前卷 / 章有依据的 OCR 语言：显式覆盖 → 书行语言；都没有时为 null（识别按日语）。
  String? get _ocrLanguage =>
      _prefs.mangaOcrLanguageFor(bookLanguage: _host.ocrHostBookRow?.language);

  /// 系统 OCR 因「没有可用模型 / Play 服务」失败（BUG-4705）：弹本地化的引导弹窗
  /// （说明缺什么、能修的给修复入口、修不了的指向本机模型），不把原始异常
  /// `SystemOcrUnavailableException(model_unavailable)` 糊进 toast。返回 true = 已
  /// 由弹窗接管提示，调用方不必再弹 toast。
  bool _showSystemOcrSetupFor(MangaOcrEngineId engine, Object error) {
    if (!isSystemOcrModelUnavailableFailure(engine, error)) return false;
    if (_systemOcrSetupShown) return true;
    _systemOcrSetupShown = true;
    _host.ocrHostShowSystemOcrSetup();
    return true;
  }

  /// 停掉直读识别器（换章 / 卸载）；在等页文字的朗读以「取消」落定。
  void closeStream() {
    final MangaStreamPageOcr? ocr = _stream;
    _stream = null;
    _streamBusy = false;
    if (ocr != null) unawaited(ocr.close());
    _host.ocrPageTextUnavailable(MangaPageTextUnavailableReason.cancelled);
  }
}
