import 'dart:async';

import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart'
    show kShelfBookCardAspectRatio;
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/manga/download/manga_download_progress_label.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_client.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_volume_downloader.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';

/// mokuro.moe 目录内容体的外层可见状态快照：标题与动作按钮所需的最小事实。
///
/// 由 [MokuroMoeCatalogViewState] 在状态变更后写入外层传入的
/// [MokuroMoeCatalogView.snapshotNotifier]，对话框壳据此重建标题与 footer
/// 动作。数据只出不进——View 是唯一状态拥有者，壳不回写。
@immutable
class MokuroMoeCatalogSnapshot {
  const MokuroMoeCatalogSnapshot({
    this.seriesName,
    this.inSeriesStage = false,
    this.canDownload = false,
    this.canDownloadAll = false,
  });

  /// series 阶段的系列名（browse 阶段为 null，外层回退到目录标题文案）。
  final String? seriesName;

  /// 是否处于 series 阶段（决定外层动作按钮组合：返回/下载所选）。
  final bool inSeriesStage;

  /// 「下载所选」是否可用（series 阶段且已选中至少一卷）。
  final bool canDownload;

  /// 「下载全部」是否可用（series 阶段且还有可选的卷）。
  final bool canDownloadAll;

  // == 去重是本快照的契约核心：ValueNotifier 靠它吞掉与标题/动作无关的
  // setState（加载态、进度重绘），也保证 initState 期间的同值写入不触发
  // build 期 notify。
  @override
  bool operator ==(Object other) =>
      other is MokuroMoeCatalogSnapshot &&
      other.seriesName == seriesName &&
      other.inSeriesStage == inSeriesStage &&
      other.canDownload == canDownload &&
      other.canDownloadAll == canDownloadAll;

  @override
  int get hashCode =>
      Object.hash(seriesName, inSeriesStage, canDownload, canDownloadAll);
}

/// 内容体所处阶段（下载不再是阶段——它在持久任务表里后台进行）。
enum _CatalogStage { browse, series }

/// mokuro.moe「在线目录」内容体（O1）：浏览/搜索系列 → 选卷 → 入
/// [MangaDownloadService] 的持久任务表（`kind = mokuro_volume`，统一下载中心）。
///
/// 既可被 [MokuroMoeCatalogDialog] 当对话框正文（[embedded] = false：尺寸由
/// 外层约束、动作按钮由对话框 footer 提供），也可 [embedded] = true 直接嵌入
/// 页面（正文撑满可用空间、动作按钮画在 View 内部、不显示关闭按钮）。
///
/// 内容体只负责浏览与 enqueue：下载由 worker 后台执行，**关闭宿主不中断**；
/// 进度既在内联面板显示，也与「下载」页任务 tab 同源可见。书架刷新不依赖
/// 关闭回传——书架页直接监听服务的 mokuroImportedCount 增量。
///
/// 照 [MangaOcrWizardDialog] 范式：依赖全构造注入（[clientOverride] /
/// [downloadsOverride] 供 widget 测试绕网络），dispose 只摘监听不动任务。
class MokuroMoeCatalogView extends ConsumerStatefulWidget {
  const MokuroMoeCatalogView({
    required this.db,
    this.clientOverride,
    this.downloadsOverride,
    this.enabledOverride,
    this.embedded = false,
    this.onClose,
    this.snapshotNotifier,
    super.key,
  });

  /// 目标数据库（查已在库书目用；下载落库由服务持有的 db 完成）。
  final FushiDatabase db;

  /// 测试用 client（null = 按偏好 base URL 构造真实 client）。
  final MokuroMoeClient? clientOverride;

  /// 测试用下载服务（null = 取 [AppModel.mangaDownloadService] 共享实例）。
  final MangaDownloadService? downloadsOverride;

  /// Source gate. Production hosts normally pass/read the AppModel preference;
  /// tests can provide it explicitly without constructing an AppModel.
  final bool? enabledOverride;

  /// false = 对话框语境（正文尺寸受外层约束、动作按钮由对话框 footer 提供）；
  /// true = 页面语境（正文撑满可用空间、动作按钮画在 View 内部底行）。
  final bool embedded;

  /// 对话框语境下外壳的关闭动作（壳在 footer 自建关闭按钮，本参数是语境
  /// 契约的一部分）；embedded 页面语境传 null，View 不显示关闭按钮。
  final VoidCallback? onClose;

  /// 外层（对话框壳）监听标题/动作快照用的 notifier；null = 无外层消费
  /// （embedded 页面语境）。生命周期归外层所有，View 只写值不 dispose。
  final ValueNotifier<MokuroMoeCatalogSnapshot>? snapshotNotifier;

  @override
  ConsumerState<MokuroMoeCatalogView> createState() =>
      MokuroMoeCatalogViewState();
}

/// 公开 State：对话框壳经 GlobalKey 调用 [backToBrowse] / [enqueueSelected] /
/// [enqueueAll] 构建 footer 动作，标题经 [stageTitle] / 快照获取。
class MokuroMoeCatalogViewState extends ConsumerState<MokuroMoeCatalogView> {
  late final MokuroMoeClient _client;
  late final MangaDownloadService _downloads;
  late bool _enabled;
  final TextEditingController _searchCtrl = TextEditingController();

  _CatalogStage _stage = _CatalogStage.browse;

  // browse。
  List<MokuroMoeSeries>? _library;
  bool _loading = false;
  String? _loadError;
  String _query = '';

  // series。
  MokuroMoeSeries? _series;
  final Set<String> _selectedVolumes = <String>{};

  /// 系列详情的加载/失败态。站点的 `catalog/api/library` 只回 `volume_count`，
  /// 卷清单单独住在 `catalog/api/series`，所以详情必须自己去取（见 [_openSeries]）。
  bool _seriesLoading = false;
  String? _seriesError;

  /// 详情请求的作废 token。用户返回浏览、或紧接着开另一个系列时自增；in-flight
  /// 的旧响应回来发现 token 变了就直接丢弃，不会把上一个系列的卷画到这一个上。
  int _seriesToken = 0;

  /// 已在库的书身份 key（`sanitizeTtuFilename(title)`；含本次新导入的）。
  final Set<String> _existingBookKeys = <String>{};

  /// 当前系列的卷任务行（按卷名），任务表一变整体重取。
  Map<String, MangaDownloadJobRow> _jobs =
      const <String, MangaDownloadJobRow>{};
  StreamSubscription<void>? _jobsWatch;

  /// 已处理过完成的任务 id（防重复计 ✓/重复 toast——任务表每次变更都全量扫）。
  final Set<String> _seenDone = <String>{};

  /// 当前阶段标题（browse = 目录标题文案；series = 系列名）。
  String get stageTitle => _stage == _CatalogStage.browse
      ? t.manga_online_catalog_title
      : (_series?.name ?? t.manga_online_catalog_title);

  @override
  @writesSyncKernelTable
  void initState() {
    super.initState();
    _enabled =
        widget.enabledOverride ??
        (widget.clientOverride != null && widget.downloadsOverride != null
            ? true
            : ref.read(appProvider).mangaOnlineCatalogEnabled);
    _client =
        widget.clientOverride ??
        MokuroMoeClient(
          baseUrl: ref.read(appProvider).mangaOnlineCatalogBaseUrl,
        );
    _downloads =
        widget.downloadsOverride ?? ref.read(appProvider).mangaDownloadService;
    if (_enabled) {
      unawaited(_loadLibrary());
      unawaited(_loadExistingBooks());
    }
  }

  @override
  void didUpdateWidget(covariant MokuroMoeCatalogView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool? nextOverride = widget.enabledOverride;
    if (nextOverride == null || nextOverride == _enabled) return;
    _enabled = nextOverride;
    if (_enabled) {
      unawaited(_loadLibrary());
      unawaited(_loadExistingBooks());
    } else {
      _library = null;
      _loadError = null;
      _loading = false;
      _series = null;
      _selectedVolumes.clear();
      _stage = _CatalogStage.browse;
      _publishSnapshot();
    }
  }

  @override
  void dispose() {
    // 只摘监听：下载服务是 app 级的，任务继续（统一下载中心语义）。
    unawaited(_jobsWatch?.cancel());
    _jobsWatch = null;
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    // 每次状态变更后同步外层快照。快照 == 去重保证：与标题/动作无关的
    // setState（加载态/进度重绘、initState 期间 _loadLibrary 的同值写入）
    // 不惊动外层；真正变更都发生在事件回调里，不存在 build 期 notify。
    _publishSnapshot();
  }

  void _publishSnapshot() {
    final bool inSeries = _stage == _CatalogStage.series;
    widget.snapshotNotifier?.value = MokuroMoeCatalogSnapshot(
      seriesName: inSeries ? _series?.name : null,
      inSeriesStage: inSeries,
      canDownload: inSeries && _selectedVolumes.isNotEmpty,
      canDownloadAll: inSeries && _selectableVolumes().isNotEmpty,
    );
  }

  /// 重取当前系列的任务行；[seedHistory] = 首次进系列：表里已 done 的行是历史，
  /// 不算这次的完成事件（不标 ✓ toast）。完成的任务标 ✓（写进
  /// _existingBookKeys，与书架身份同源）并 toast 一次；其余变更只触发重绘。
  Future<void> _refreshJobs({bool seedHistory = false}) async {
    final MokuroMoeSeries? series = _series;
    if (series == null) return;
    final Map<String, MangaDownloadJobRow> jobs = await _downloads
        .mokuroJobsForSeries(series.name);
    if (!mounted || _series?.name != series.name) return;
    bool completed = false;
    for (final MangaDownloadJobRow job in jobs.values) {
      if (job.status != MangaDownloadJobStatus.done) continue;
      if (!_seenDone.add(job.jobId) || seedHistory) continue;
      _existingBookKeys.add(sanitizeTtuFilename(job.title));
      _selectedVolumes.remove(job.chapterKey);
      completed = true;
    }
    setState(() => _jobs = jobs);
    if (completed) {
      FushiToast.show(
        msg: t.manga_ocr_wizard_done,
        severity: ToastSeverity.success,
      );
    }
  }

  void _watchJobs() {
    _jobsWatch ??= _downloads.watchJobs().listen(
      (_) => unawaited(_refreshJobs()),
      onError: (Object error, StackTrace stack) {
        ErrorLogService.instance.log(
          'MokuroMoeCatalogView.watchJobs',
          error,
          stack,
        );
      },
    );
  }

  Future<void> _loadLibrary() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final List<MokuroMoeSeries> library = await _client.fetchLibrary();
      if (!mounted) return;
      setState(() {
        _library = library;
        _loading = false;
      });
    } on Object catch (e, stack) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = describeOnlineSourceError(
          e,
          logTag: 'MokuroMoeCatalogView.library',
          stackTrace: stack,
        );
      });
    }
  }

  Future<void> _loadExistingBooks() async {
    final List<EpubBookMeta> rows = await widget.db.getEpubBookMetas();
    if (!mounted) return;
    setState(() {
      _existingBookKeys.addAll(
        rows.map((EpubBookMeta r) => sanitizeTtuFilename(r.title)),
      );
    });
  }

  /// 一卷可能的入库身份 key（与导入侧 [MokuroMoeVolumeDownloader.volumeTitle]
  /// 同源；旧口径起名、已在库的卷也认，见 [MokuroMoeVolumeDownloader.volumeTitleCandidates]）。
  Iterable<String> _volumeKeys(String volume) =>
      MokuroMoeVolumeDownloader.volumeTitleCandidates(
        _series?.name ?? '',
        volume,
      ).map(sanitizeTtuFilename);

  bool _isImported(String volume) =>
      _volumeKeys(volume).any(_existingBookKeys.contains);

  List<MokuroMoeSeries> get _filteredSeries {
    final List<MokuroMoeSeries> all = _library ?? const <MokuroMoeSeries>[];
    // G6：与库页搜索同一归一化口径——「ふぇいと」要能命中「フェイト」，此前
    // 裸 toLowerCase 子串让同一批日文标题在书架能搜到、在这里搜不到。
    return filterByMediaSearch(
      all,
      _query,
      (MokuroMoeSeries s) => <String>[s.name],
    );
  }

  /// 打开一个系列的卷列表。
  ///
  /// 站点早已把卷清单从 `catalog/api/library` 里挪走（列表条目现在只带
  /// `volume_count`，`volumes` 恒为空数组），只有 `catalog/api/series?name=` 才回带
  /// 卷。旧实现把浏览列表里的条目原样当详情用、一次网络都不发，于是
  /// `series.volumes` 永远是空 → 详情页整片空白。这里补上真正的详情请求。
  Future<void> _openSeries(MokuroMoeSeries series) async {
    final int token = ++_seriesToken;
    setState(() {
      _series = series;
      _selectedVolumes.clear();
      _stage = _CatalogStage.series;
      // 条目自带卷（旧响应形状 / 注入的 fake client）就直接用，不空跑一次网络。
      _seriesLoading = series.volumes.isEmpty;
      _seriesError = null;
      _jobs = const <String, MangaDownloadJobRow>{};
    });
    _watchJobs();
    unawaited(_refreshJobs(seedHistory: true));
    if (!_seriesLoading) return;
    try {
      final MokuroMoeSeries detail = await _client.fetchSeries(series.name);
      if (!mounted || token != _seriesToken) return;
      setState(() {
        // 详情响应不保证回带 name/path/cover；缺了就用列表条目的值兜底，否则
        // _volumeKeys（入库身份）与封面 URL 会拿到空串。
        _series = MokuroMoeSeries(
          name: detail.name.isNotEmpty ? detail.name : series.name,
          path: detail.path.isNotEmpty ? detail.path : series.path,
          cover: detail.cover.isNotEmpty ? detail.cover : series.cover,
          volumes: detail.volumes,
        );
        _seriesLoading = false;
      });
    } on Object catch (e, stack) {
      if (!mounted || token != _seriesToken) return;
      setState(() {
        _seriesLoading = false;
        _seriesError = describeOnlineSourceError(
          e,
          logTag: 'MokuroMoeCatalogView.series',
          stackTrace: stack,
        );
      });
    }
  }

  /// 返回浏览阶段（series 阶段动作，供外层 footer 与内嵌动作行共用）。
  void backToBrowse() {
    // 作废 in-flight 的详情请求：否则它回来时会把已经离开的系列重新写进 _series。
    _seriesToken++;
    setState(() {
      _series = null;
      _selectedVolumes.clear();
      _stage = _CatalogStage.browse;
      _seriesLoading = false;
      _seriesError = null;
    });
  }

  /// 还能选的卷（未在库、无未完成任务），按卷序。
  List<String> _selectableVolumes() {
    final MokuroMoeSeries? series = _series;
    if (series == null) return const <String>[];
    return <String>[
      for (final MokuroMoeVolume volume in series.volumes)
        if (_isSelectable(volume.name)) volume.name,
    ];
  }

  bool _isSelectable(String volume) =>
      !_isImported(volume) && !_isPending(volume);

  /// 该卷是否已排队 / 执行中（行内禁用复选框，防重复入队）。
  bool _isPending(String volume) {
    final MangaDownloadJobRow? job = _jobs[volume];
    return job != null &&
        (job.status == MangaDownloadJobStatus.queued ||
            job.status == MangaDownloadJobStatus.running);
  }

  /// 所选卷入持久任务表（保持卷序），toast 提示后清空选择。下载/落库全在
  /// worker 后台进行——宿主可继续浏览或直接关闭。
  @writesSyncKernelTable
  void enqueueSelected() {
    final MokuroMoeSeries? series = _series;
    if (series == null || _selectedVolumes.isEmpty) return;
    final List<String> volumes = series.volumes
        .map((MokuroMoeVolume v) => v.name)
        .where(_selectedVolumes.contains)
        .toList();
    unawaited(_enqueue(series.name, volumes));
  }

  /// 系列里所有还能选的卷全部入队（「下载全部」）。
  @writesSyncKernelTable
  void enqueueAll() {
    final MokuroMoeSeries? series = _series;
    if (series == null) return;
    final List<String> volumes = _selectableVolumes();
    if (volumes.isEmpty) return;
    unawaited(_enqueue(series.name, volumes));
  }

  /// 全选 / 全不选还能选的卷（header 复选框）。
  void toggleSelectAll() {
    final List<String> selectable = _selectableVolumes();
    setState(() {
      if (_selectedVolumes.length >= selectable.length &&
          selectable.every(_selectedVolumes.contains)) {
        _selectedVolumes.clear();
      } else {
        _selectedVolumes
          ..clear()
          ..addAll(selectable);
      }
    });
  }

  @writesSyncKernelTable
  Future<void> _enqueue(String seriesName, List<String> volumes) async {
    try {
      await _downloads.enqueueMokuroVolumes(
        seriesName: seriesName,
        volumeNames: volumes,
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MokuroMoeCatalogView.enqueue',
        error,
        stack,
      );
      if (mounted) {
        FushiToast.show(
          msg: describeOnlineSourceError(error),
          severity: ToastSeverity.error,
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() => _selectedVolumes.clear());
    FushiToast.show(
      msg: t.manga_online_queue_added,
      severity: ToastSeverity.info,
    );
    await _refreshJobs();
  }

  // ── UI ───────────────────────────────────────────────────────────────

  @override
  @writesSyncKernelTable
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    if (!_enabled) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(tokens.spacing.gap * 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIcon(FushiIcons.globeOff, color: tokens.surfaces.onVariant),
              SizedBox(height: tokens.spacing.gap),
              Text(
                t.manga_online_source_disabled,
                style: tokens.type.listSubtitle,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    final Widget body = _stage == _CatalogStage.browse
        ? _buildBrowse(tokens)
        : _buildSeries(tokens);
    // 对话框语境：正文原样交给外层约束（动作按钮由对话框 footer 提供）。
    if (!widget.embedded) return body;
    // 页面语境：正文撑满可用空间，series 阶段在底部画动作行。
    final bool hasActions = _stage == _CatalogStage.series;
    // 系列阶段只是本视图的内部状态、不是路由：不拦的话页头返回箭头 / 系统返回
    // 会直接 pop 整个目录页（回到发现页），而不是先回到系列列表。
    return PopScope(
      canPop: !hasActions,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop) backToBrowse();
      },
      child: _buildEmbeddedBody(tokens, body, hasActions),
    );
  }

  @writesSyncKernelTable
  Widget _buildEmbeddedBody(
    FushiDesignTokens tokens,
    Widget body,
    bool hasActions,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // BUG-2440：页面语境下 scaffold 的 body 不再扣底部安全区，内部无 padding
        // 的网格/列表会自动把 MediaQuery.padding 当滚动 padding 用（正是要的）；
        // 但动作行在时那段归动作行的 SafeArea，先摘掉，免得两边各补一次、在按钮
        // 上方多顶出一条空白。对话框语境上面已 return，不受影响。
        Expanded(
          child: hasActions
              ? MediaQuery.removePadding(
                  context: context,
                  removeBottom: true,
                  child: body,
                )
              : body,
        ),
        // BUG-2440：动作行是贴屏幕最底的固定元素，自己套 SafeArea 才不会被
        // home indicator / 手势条压住。
        if (hasActions)
          SafeArea(top: false, child: _buildEmbeddedActions(tokens)),
      ],
    );
  }

  /// 页面语境的底部动作行：照 book_css_editor_page.dart 底栏的
  /// OutlinedButton（次要）+ FilledButton（主要）范式；关闭按钮只属于
  /// 对话框语境，这里不画。
  @writesSyncKernelTable
  Widget _buildEmbeddedActions(FushiDesignTokens tokens) {
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacing.gap),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          FushiOutlinedButton(onPressed: backToBrowse, child: Text(t.back)),
          SizedBox(width: tokens.spacing.gap),
          FushiOutlinedButton(
            key: const ValueKey<String>('mokuro_moe_download_all'),
            onPressed: _selectableVolumes().isEmpty ? null : enqueueAll,
            child: Text(t.manga_online_download_all),
          ),
          SizedBox(width: tokens.spacing.gap),
          FushiFilledButton(
            onPressed: _selectedVolumes.isEmpty ? null : enqueueSelected,
            child: Text(t.manga_online_download_selected),
          ),
        ],
      ),
    );
  }

  Widget _buildBrowse(FushiDesignTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSearchBar(
          controller: _searchCtrl,
          hintText: t.manga_online_search_hint,
          onQueryChanged: (String value) => setState(() => _query = value),
        ),
        SizedBox(height: tokens.spacing.gap),
        Expanded(child: _buildBrowseBody(tokens)),
      ],
    );
  }

  Widget _buildBrowseBody(FushiDesignTokens tokens) {
    // 2026-10 体验优化：加载 / 错误态统一 adaptiveIndicator +
    // FushiPlaceholderMessage，重试统一 FilledButton.icon。
    if (_loading) {
      return const FushiLoadingView();
    }
    final String? error = _loadError;
    if (error != null) {
      return FushiPlaceholderMessage(
        icon: FushiIcons.cloudOff,
        tone: FushiPlaceholderTone.error,
        message: t.manga_online_load_failed,
        detail: error,
        action: FushiFilledButton.icon(
          onPressed: _loadLibrary,
          icon: const FushiIcon(FushiIcons.refresh),
          label: Text(t.retry),
        ),
      );
    }
    final List<MokuroMoeSeries> series = _filteredSeries;
    // 千余系列：GridView.builder 懒构建。
    // 2026-10 动效重做：首屏系列错峰淡入，滚动带出的瞬间出现。
    // 与漫画库同一套条目材质（光面书皮）与卡槽比例（2026-10-25 库页定版）；卡
    // 槽宽上限取书架最窄档 150，文字块（两行标题 + 副行）才放得下。
    return ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyBook,
      child: FushiEntranceScope(
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 150,
            childAspectRatio: kShelfBookCardAspectRatio,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
          ),
          itemCount: series.length,
          itemBuilder: (BuildContext context, int index) =>
              FushiStaggeredEntrance(
                index: index,
                child: _buildSeriesTile(tokens, series[index]),
              ),
        ),
      ),
    );
  }

  Widget _buildSeriesTile(FushiDesignTokens tokens, MokuroMoeSeries series) {
    // 无封面占位：MD3 tokens 面色（overlay = 最高 tonal 层），不裸引 scheme 角色。
    final Widget placeholder = ColoredBox(
      color: tokens.surfaces.overlay,
      child: FushiIcon(FushiIcons.books, color: tokens.surfaces.onVariant),
    );
    return FushiHoverLift(
      builder: (BuildContext context, bool _) => shelfCoverCard(
        padding: EdgeInsets.all(tokens.spacing.rowVertical),
        onTap: () => unawaited(_openSeries(series)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: ShelfCoverFrame(
                child: series.cover.isEmpty
                    ? placeholder
                    : Image(
                        image: AppCachedHttpImage(
                          _client.coverUrl(series.cover),
                          cacheKey: 'mokuromoe|${series.name}',
                        ),
                        fit: BoxFit.cover,
                        errorBuilder:
                            (BuildContext _, Object __, StackTrace? ___) =>
                                placeholder,
                      ),
              ),
            ),
            ShelfCardMeta(title: series.name),
          ],
        ),
      ),
    );
  }

  Widget _buildSeries(FushiDesignTokens tokens) {
    final MokuroMoeSeries? series = _series;
    if (series == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_hasUnfinishedJobs) _buildQueuePanel(tokens),
        if (series.volumes.isNotEmpty &&
            !_seriesLoading &&
            _seriesError == null)
          _buildSelectAllHeader(tokens),
        Expanded(child: _buildSeriesBody(tokens, series)),
      ],
    );
  }

  bool get _hasUnfinishedJobs => _jobs.values.any(
    (MangaDownloadJobRow job) =>
        job.status == MangaDownloadJobStatus.queued ||
        job.status == MangaDownloadJobStatus.running,
  );

  /// 卷列表头：全选复选框（只作用于还能选的卷）。
  Widget _buildSelectAllHeader(FushiDesignTokens tokens) {
    final List<String> selectable = _selectableVolumes();
    final bool allSelected =
        selectable.isNotEmpty && selectable.every(_selectedVolumes.contains);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
      child: Row(
        children: <Widget>[
          FushiCheckbox(
            key: const ValueKey<String>('mokuro_moe_select_all'),
            value: allSelected,
            onChanged: selectable.isEmpty ? null : (_) => toggleSelectAll(),
          ),
          SizedBox(width: tokens.spacing.gap),
          Text(t.manga_online_select_all, style: tokens.type.listSubtitle),
        ],
      ),
    );
  }

  /// 详情正文的三态。旧实现直接 `ListView(itemCount: series.volumes.length)`，于是
  /// 「还在加载」「取失败了」「这个系列真的没有卷」三种情况长得一模一样：都是一片
  /// 什么都不画的空白，用户无从判断发生了什么。
  Widget _buildSeriesBody(FushiDesignTokens tokens, MokuroMoeSeries series) {
    if (_seriesLoading) {
      return const FushiLoadingView();
    }
    final String? error = _seriesError;
    if (error != null) {
      return FushiPlaceholderMessage(
        icon: FushiIcons.cloudOff,
        tone: FushiPlaceholderTone.error,
        message: t.manga_online_detail_load_failed,
        detail: error,
        action: FushiFilledButton.icon(
          onPressed: () => unawaited(_openSeries(series)),
          icon: const FushiIcon(FushiIcons.refresh),
          label: Text(t.retry),
        ),
      );
    }
    if (series.volumes.isEmpty) {
      return FushiPlaceholderMessage(
        icon: FushiIcons.books,
        message: t.manga_online_series_empty,
      );
    }
    // M3E 分段卡片列表（首尾大圆角、行间 2）+ 首屏错峰进场。
    final int count = series.volumes.length;
    return FushiEntranceScope(
      child: ListView.builder(
        itemCount: count,
        itemBuilder: (BuildContext context, int index) =>
            FushiStaggeredEntrance(
              index: index,
              child: _buildVolumeRow(
                tokens,
                series.volumes[index],
                index,
                count,
              ),
            ),
      ),
    );
  }

  Widget _buildVolumeRow(
    FushiDesignTokens tokens,
    MokuroMoeVolume volume,
    int index,
    int count,
  ) {
    final MokuroMoeSeries? series = _series;
    final bool imported = _isImported(volume.name);
    final MangaDownloadJobRow? job = series == null ? null : _jobs[volume.name];
    final String? subtitleText = imported
        ? t.manga_online_downloaded
        : switch (job?.status) {
            MangaDownloadJobStatus.running => _progressLabel(job!),
            MangaDownloadJobStatus.queued => t.download_status_queued,
            // 暂停的卷在下载中心 / 作品页恢复；这里重选入队也会让它续跑。
            MangaDownloadJobStatus.paused => t.download_task_status_paused,
            // lastError 是持久化的原始异常串，只给归一后的短句。
            MangaDownloadJobStatus.failed => _failedLabel(job!.lastError),
            _ => null,
          };
    final Widget? subtitle = subtitleText == null
        ? null
        : Text(
            subtitleText,
            style: tokens.type.listSubtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
    final bool selectable = !imported && !_isPending(volume.name);
    // 分段卡片行（FushiGroupedListItem：M3E 首尾大圆角 + 悬停/选中形变；
    // Apple inset grouped），选中卷 = secondaryContainer 底。
    return FushiGroupedListItem(
      index: index,
      count: count,
      selected: _selectedVolumes.contains(volume.name),
      onTap: !selectable
          ? null
          : () => setState(() {
              if (!_selectedVolumes.remove(volume.name)) {
                _selectedVolumes.add(volume.name);
              }
            }),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.gap,
          vertical: tokens.spacing.gap / 2,
        ),
        child: Row(
          children: <Widget>[
            if (imported)
              FushiIcon(
                FushiIcons.filled(FushiIcons.success),
                color: tokens.surfaces.primary,
              )
            else
              FushiCheckbox(
                value: _selectedVolumes.contains(volume.name),
                onChanged: !selectable
                    ? null
                    : (bool? checked) => setState(() {
                        if (checked == true) {
                          _selectedVolumes.add(volume.name);
                        } else {
                          _selectedVolumes.remove(volume.name);
                        }
                      }),
              ),
            SizedBox(width: tokens.spacing.gap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    volume.name,
                    style: tokens.type.listTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (subtitle != null) subtitle,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 执行中任务的进度文案：CBZ 阶段是字节、导入阶段是页——任务行只存比值，
  /// 这里统一显示成「x / y」。
  /// 卷下载失败文案：原因为空时只给「失败」，否则拼上归一后的短句（原始串
  /// 留在任务行里供诊断）。
  static String _failedLabel(String? lastError) {
    final String raw = lastError?.trim() ?? '';
    if (raw.isEmpty) return t.manga_online_failed;
    return '${t.manga_online_failed}: ${describeOnlineSourceErrorText(raw)}';
  }

  /// 进度带单位（CBZ 下载阶段是字节、导入阶段是页），见 [MangaDownloadProgress]。
  String _progressLabel(MangaDownloadJobRow job) =>
      mangaDownloadProgressLabel(_downloads.progressOf(job)) ??
      t.download_status_queued;

  double? _progressValue(MangaDownloadJobRow? job) =>
      job == null ? null : _downloads.progressOf(job).fraction;

  /// 本系列任务的内联进度面板（有未完成任务时显示）：`x/y · 当前卷进度` +
  /// 进度条 + 取消当前卷。与「下载」页任务 tab 同源（同一张任务表）。
  Widget _buildQueuePanel(FushiDesignTokens tokens) {
    final List<MangaDownloadJobRow> jobs = _jobs.values.toList();
    MangaDownloadJobRow? running;
    for (final MangaDownloadJobRow job in jobs) {
      if (job.status == MangaDownloadJobStatus.running) {
        running = job;
        break;
      }
    }
    // 暂停的卷没收尾，不计进「已收尾」。
    final int finished = jobs
        .where(
          (MangaDownloadJobRow job) =>
              !isMangaDownloadJobUnfinished(job.status),
        )
        .length;
    final String label = running == null
        ? t.download_status_queued
        : '${running.title} · ${_progressLabel(running)}';
    final MangaDownloadJobRow? cancelTarget = running;
    return Padding(
      padding: EdgeInsets.only(bottom: tokens.spacing.gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  // 「第 x / y 卷」：x = 已收尾数 + 当前执行中的这卷（保持原语义）。
                  '${t.manga_online_queue_progress(done: finished + (running != null ? 1 : 0), total: jobs.length)}'
                  ' · $label',
                  style: tokens.type.listSubtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (cancelTarget != null)
                FushiIconButton(
                  tooltip: t.dialog_cancel,
                  icon: FushiIcons.close,
                  size: 18,
                  onTap: () => unawaited(_downloads.cancel(cancelTarget.jobId)),
                ),
            ],
          ),
          SizedBox(height: tokens.spacing.gap / 2),
          FushiLinearProgressIndicator(value: _progressValue(running)),
        ],
      ),
    );
  }
}
