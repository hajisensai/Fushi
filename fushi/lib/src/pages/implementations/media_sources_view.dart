// TODO-817 M1c / TODO-1274 来源库管理视图：列出某媒体种类（'video' | 'book' | 'music' |
// 'manga'）的来源库，支持添加本地文件夹、添加网络来源、重新扫描、打开文件夹
// （仅 Windows 本地）、移除来源、拖拽重排。
//
// 本文件是**内容体**，两处消费：
// - [MediaSourcesDialog]（`media_sources_dialog.dart`）——旧的对话框入口，逐像素不变；
// - 各模块库页「导入」视图（`BookImportPage` / `MangaSourcesPage` / `VideoImportPage` /
//   `MusicImportView` / 游戏导入区）——[MediaSourcesPresentation.blocks] 色块呈现。
// 提取的动因：来源管理从「藏在页头按钮后的对话框」升级为库页一等视图后，两种语境
// 必须共用同一份行为，否则两份实现必然漂开（本仓在书架/视频页各写一份的教训）。
//
// 🔴 凭据红线（TODO-1274）：网络来源的连接参数（host/port/username/useTls）落
// MediaSources.configJson；密码/私钥经 SourceLibraryCredentialStore 以 base64 单独落
// Preferences（键 `media_source_secret_<id>`），绝不进入 configJson。
//
// 网络来源三域全开放，transport 集按域收窄（[_networkTransports]）：
// - 'book'：SFTP/FTP/WebDAV/AList（EPUB 小体积、扫描时下载后导入）；
// - 'manga'：SFTP/FTP/WebDAV/AList（整卷下载后导入，重扫有标题预检不重下载）；
// - 'video'：SFTP / WebDAV / AList（条目按流媒体书原地入库播放：AList 起播前
//   经 fs/get 换签名直链，SFTP 起播时登记进回环中继按偏移读，见
//   sftp_stream_source.dart；FTP 没有按偏移读、拖不了进度条，扫描器也会拒绝）；
// - 'music'：与视频同一组 SFTP / WebDAV / AList（标签按区间读、起播期取流）。
// - 'game'：只收本地文件夹（exe 要在本机拉起；[addSource] 直达本地分支，反馈 9Rm_8JEkGM）。
// WebDAV 的 rootPath 即完整集合 URL（scheme/host/端口/路径都在里面），无需单独存
// host/port（见 NetworkSourceFileSystem）。

import 'dart:async' show unawaited;
import 'dart:io' show Directory, File, FileSystemEntity, Platform;

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/alist/alist_api_client.dart';
import 'package:fushi/src/media/audio_cd/audio_cd_import.dart';
import 'package:fushi/src/media/source_library/add_local_folder_source.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/import/import_inbox.dart';
import 'package:fushi/src/media/import/import_inbox_text.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/media/alist/alist_source_url.dart';
import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/source_library/source_library_credential_store.dart';
import 'package:fushi/src/media/source_library/source_auto_scan.dart';
import 'package:fushi/src/media/source_library/source_kind_ui.dart';
import 'package:fushi/src/media/source_library/source_library_privacy.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/media/source_library/source_library_removal.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show BookAudiobookTranscribePort;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi/src/media/video/metadata/video_metadata_provider_label.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi/src/media/video/metadata/video_source_scrape_run_detail_dialog.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_cleanup_action.dart';
import 'package:fushi/src/media/video/scraper/video_scrape_diagnostic_exporter.dart';
import 'package:fushi/src/sync/ftp_sync_backend.dart';
import 'package:fushi/src/sync/sftp_sync_backend.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi/src/sync/ssh_host_key_prompt.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/webdav_sync_backend.dart';
import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart';
import 'package:fushi/src/pages/implementations/name_input_dialog.dart';
import 'package:fushi/src/pages/implementations/removed_source_items_dialog.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart';
import 'package:fushi_engine/utils/net/url_input_normalizer.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_column.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/import/apple/apple_import_sources.dart';
import 'package:fushi/src/media/import/import_choice_dialog.dart';
import 'package:fushi/src/media/import/import_dialog_blocks.dart';
import 'package:fushi/src/media/import/import_dialog_frame.dart';
import 'package:fushi/src/media/import/import_source_blocks.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

/// [MediaSourcesView] 的两种呈现：同一份状态与动作，只换画法。
enum MediaSourcesPresentation {
  /// M3E 分段列表（对话框 `MediaSourcesDialog` 与旧来源页）。
  list,

  /// 导入面拼贴的色块（导入稿 v2）：互联块 → 常驻来源块（拖动手柄重排）→
  /// 「添加来源」末块（兼空状态）→ 可选「连接服务器 ›」块。外层是
  /// `ImportPageLayout`，它负责区头与模块色（`ImportToneScope`）。
  blocks,
}

/// 来源库列表内容体：按 [mediaKind] 过滤，提供添加 / 重新扫描 / 打开 / 移除 / 重排。
///
/// 「添加来源」按钮**不在**本视图里——它由外层提供（对话框放页脚、页面放页头动作），
/// 经 `GlobalKey<MediaSourcesViewState>` 调 [MediaSourcesViewState.addSource]。这样
/// 两种语境各自遵守自己的 chrome 约定，而行为只有一份。
class MediaSourcesView extends ConsumerStatefulWidget
    implements AppleImportSourcesComposer {
  const MediaSourcesView({
    required this.kind,
    super.key,
    this.scrollable = false,
    this.onScrapeSource,
    this.onVideoScanCompleted,
    this.scrapeTaskController,
    this.onLibraryChanged,
    this.presentation = MediaSourcesPresentation.list,
    this.entranceIndexOffset = 0,
    this.onBrowseInterconnect,
    this.interconnectBrowseLabel,
    this.interconnectBrowseDisabledHint,
    this.onConnectServer,
    this.connectServerHint,
    this.addSourceHint,
  });

  /// 画法（见 [MediaSourcesPresentation]），默认列表。
  final MediaSourcesPresentation presentation;

  /// 色块呈现在 Cupertino 主题下不画色块，改把数据交给 Apple 导入布局
  /// （[AppleImportScope]，2026-11-24 方案 A）。
  @override
  bool get composesAppleImport =>
      presentation == MediaSourcesPresentation.blocks;

  /// 色块呈现下第一个块的错峰序号（`ImportSurfaceSpec.sourceEntranceIndex`）。
  final int entranceIndexOffset;

  /// 色块呈现：互联块里的「浏览对端… ›」（漫画，IM4）；null = 没有这颗按钮。
  final VoidCallback? onBrowseInterconnect;
  final String? interconnectBrowseLabel;

  /// 互联关闭时按钮下的提示（按钮同时禁用）。
  final String? interconnectBrowseDisabledHint;

  /// 色块呈现：来源区末尾的「连接服务器 ›」块（IM17）；null = 不放。
  final VoidCallback? onConnectServer;

  /// 「连接服务器 ›」块的副文案（本域可接的服务器类型）。
  final String? connectServerHint;

  /// 色块呈现：有来源时「添加来源」块的副文案；null 用通用文案。空状态一律是
  /// `media_source_list_empty`。
  final String? addSourceHint;

  /// 本视图管的来源种类：过滤来源行，UI 能力取自 [sourceKindUiOf]（app 上没接的种类
  /// 不该走到这里，构造时断言）。
  final SourceLibraryKind kind;

  /// true = 自带纵向滚动（页面语境，外层给的是 Expanded 无界高度）；
  /// false = 返回裸内容（对话框语境，由外层 ConstrainedBox + SingleChildScrollView
  /// 限高并滚动，保持 BUG-445 / TODO-1389 的既有修法不变）。
  final bool scrollable;

  /// 单个视频来源的刮削动作。书籍/漫画行永远不渲染该入口。
  final Future<void> Function(SourceLibraryRow source)? onScrapeSource;

  /// 视频扫描完成摘要。上层在此根据来源设置决定是否自动刮削。
  final Future<void> Function(
    SourceLibraryRow source,
    SourceScanSummary summary,
  )?
  onVideoScanCompleted;

  /// 与页面生命周期解耦的刮削任务控制器，仅用于忙状态和进度。
  final VideoSourceScrapeTaskController? scrapeTaskController;

  /// 一次来源扫描收尾后的媒体库变化通知（无论扫描成功、部分成功或记录错误）。
  final VoidCallback? onLibraryChanged;

  @override
  ConsumerState<MediaSourcesView> createState() => MediaSourcesViewState();
}

class MediaSourcesViewState extends ConsumerState<MediaSourcesView>
    with
        FushiPagePlaceholders<MediaSourcesView>,
        StateResourceScope<MediaSourcesView> {
  /// null = 仍在加载；非 null = 已加载（可能为空列表）。
  List<SourceLibraryRow>? _rows;

  /// Fushi 互联不是 `media_sources` 扫描根，但它确实是**本机之外的同一批本地
  /// 文件**（局域网里另一台自己的设备），所以与扫描根同列。
  ///
  /// 🔴 别再往这里加「网站」型来源（BUG-1431）：mokuro.moe 曾挂在这一节，用户口径
  /// 是它不该跟扫描根混在一起。在线漫画源统一归 `MangaSourcesPage` 的「漫画源」
  /// 一节（`MokuroMoeSourceRow`），与扩展提供的源同级。
  bool? _interconnectEnabled;

  /// 每个来源 id → 当前**累计拥有**的媒体条目数（TODO-1036）。
  /// 与列表一起加载，避免逐行 FutureBuilder 抖动。来源不在 map 里时回退 0。
  final Map<int, int> _cumulativeCount = <int, int>{};

  /// 每个视频来源最近一次持久化的刮削记录。
  final Map<int, VideoSourceScrapeRunRow> _latestScrapeRuns =
      <int, VideoSourceScrapeRunRow>{};

  /// 正在扫描中的来源 id 集合（行级 loading）。
  final Set<int> _scanning = <int>{};

  /// 由行按钮启动、但任务控制器尚未发布首个进度的来源。
  final Set<int> _scraping = <int>{};

  VideoSourceScrapePhase _lastObservedScrapePhase = VideoSourceScrapePhase.idle;

  /// 正在生成诊断包的来源 id 集合（与扫描互斥，避免目录快照中途大幅变化）。
  final Set<int> _exportingDiagnostics = <int>{};

  /// 数据库引用在 initState（ProviderScope 必然存活）时捕获一次，之后所有 async
  /// 操作都用它，绝不在 async gap 恢复后再 `ref.read`。否则用户点「重新扫描」后关闭
  /// 对话框，扫描完成的 finally 里若再 `ref.read(appProvider)`，此 State 的
  /// ConsumerStatefulElement 已 dispose、ProviderScope 已销毁，
  /// `containerOf` 抛 `Bad state: No ProviderScope found`（BUG-513）。
  late final FushiDatabase _db;

  /// 同 [_db]：`AppModel` 也在 initState 捕获。[addLocalFolder] 要把它交给
  /// `pickRealDirectoryPath`（安卓那条腿用它申请全文件访问），而系统目录选择器是一段
  /// **很长的 async gap**——用户完全可能在选择器开着时把对话框关掉。捕获成字段后此处
  /// 不再出现任何 `ref.*`，BUG-513 的不变量（ref 只在 initState）继续成立。
  late final AppModel _appModel;

  /// 同 [_db]：隐私开关打开后「从排行榜撤下」的回调也在 initState 捕获。只拿这一个
  /// 惰性回调（[leaderboardPrivacyWithdrawProvider]），不在开页时构造排行榜服务——
  /// 来源页本身不依赖排行榜。
  late final Future<bool> Function() _withdrawFromLeaderboard;

  /// 本域可选的网络传输：书/漫画四 transport 全通（远端文件下载后导入）；
  /// 视频是 SFTP、WebDAV 与 AList/OpenList（条目原地流播——AList 起播前经 fs/get
  /// 换签名直链，SFTP 经回环中继按偏移读；FTP 读不了区间，扫描器会拒）。
  /// 音乐与视频同一组（反馈 QAondMh4M5）：远程扫描按区间读标签、起播期取流，FTP 读不了区间。
  /// 真相源是 [importNetworkTransports]（网络共享块与「添加来源 › 网络」的说明
  /// 也从它派生，IM10）。
  List<String> get _networkTransports => widget.kind.networkTransports;

  /// 主种类（[MediaSourcesView.kind]）在 app 上的 UI 能力（种类登记派生的能力表）。
  /// 只用于视图级入口（导入文件夹、收件箱、网络共享块、一次性导入）；行级判断一律
  /// 按行自己的种类（[_uiOf]）。
  SourceKindUi get _ui => sourceKindUiOf(widget.kind)!;

  /// 本视图列出的来源种类：主种类所属模块下 app 已接的全部种类（[sourceKindsOfModule]；
  /// 书库 = 书 + 有声书文件夹，拍板 design-arch-audiobook-kind）。主种类排第一。
  late final List<SourceLibraryKind> _kinds = sourceKindsOfModule(_ui.module);

  /// [row] 的来源种类。行只从 [_kinds] 的查询里读出来，落库串必然解析得出。
  SourceLibraryKind _kindOf(SourceLibraryRow row) =>
      SourceLibraryKind.tryParse(row.mediaKind)!;

  /// [row] 的 UI 能力（按行自己的种类）。
  SourceKindUi _uiOf(SourceLibraryRow row) => sourceKindUiOf(_kindOf(row))!;

  /// 本视图里有没有要刮削的种类（视频）：刮削任务的忙状态与清理广播只对它们有意义。
  bool get _hasVideoScrape =>
      _kinds.any((SourceLibraryKind k) => sourceKindUiOf(k)!.videoScrape);

  /// 页面级忙状态：页头「添加来源」、重新扫描 / 刮削 / 改分组这些要过扫描与刮削
  /// 互斥门的入口共用。来源自动扫描（首页调度，[sourceScanActivity]）在扫时也算忙。
  ///
  /// 行菜单里只动本来源的 mutation（重命名 / 隐私 / 保留为我的来源 / 移除）**不看**
  /// 它，只看 [_rowMutationBlockReason]：一个来源长扫描时别的来源照样能移除。
  bool get isBusy =>
      _inboxImporting ||
      _scanning.isNotEmpty ||
      !sourceScanActivity.isIdle ||
      _scraping.isNotEmpty ||
      (_hasVideoScrape && widget.scrapeTaskController?.isBusy == true);

  @override
  void initState() {
    super.initState();
    assert(
      _kinds.isNotEmpty && _kinds.first == widget.kind,
      'MediaSourcesView 要用模块的主种类构造（sourceKindsOfModule 的第一个）：'
      '${widget.kind.dbValue}',
    );
    _appModel = ref.read(appProvider);
    _db = _appModel.database;
    _withdrawFromLeaderboard = ref.read(leaderboardPrivacyWithdrawProvider);
    _bindScrapeTask();
    if (_hasVideoScrape) {
      listenTo(videoScrapeCleanupRevision, _onVideoScrapeCleanupChanged);
    }
    // BUG-1560：互联总开关的另一个写入口是同步设置页；不订阅这条广播，本视图的
    // 开关就停在开页那一刻的值（反之亦然）。真值仍从 preferences 重读。
    listenTo(
      SyncRepository.interconnectEnabledRevision,
      _onInterconnectEnabledChanged,
    );
    _observedActiveScans = sourceScanActivity.activeSourceIds;
    listenTo(sourceScanActivity, _onSourceScanActivityChanged);
    if (_kinds.contains(SourceLibraryKind.music)) {
      listenTo(MediaLockSession.instance.unlocked, () {
        setState(() => _rows = null);
        unawaited(_load());
      });
    }
    listenTo(
      sourceScanActivity.progressListenable,
      _onSourceScanProgressChanged,
    );
    _load();
  }

  /// 上一次看到的 [sourceScanActivity] 快照，用来找出「刚扫完」的来源。
  Set<int> _observedActiveScans = const <int>{};

  /// 扫描进度（已找到几个文件 / 导入到第几条）变了：重画行内进度。占用表那边已
  /// 节流，这里直接重建。
  void _onSourceScanProgressChanged() {
    if (mounted) setState(() {});
  }

  /// [row] 在扫时（本页发起或别处发起）的行内进度文案；没在扫返回 null。
  /// 扫描器还没报进度（解析连接、激活书签）或是不报进度的音乐 / 游戏来源时显示
  /// 「正在扫描…」（拍板台 design-nmv-scan-progress）。
  String? _scanProgressText(SourceLibraryRow row) {
    if (!_scanning.contains(row.id) && !sourceScanActivity.isScanning(row.id)) {
      return null;
    }
    final SourceScanProgress? progress = sourceScanActivity.progressOf(row.id);
    if (progress == null) return t.media_source_scan_progress_started;
    final String head = switch (progress.phase) {
      SourceScanPhase.listing => t.media_source_scan_progress_listing(
        count: progress.filesFound,
      ),
      SourceScanPhase.importing => t.media_source_scan_progress_importing(
        current: progress.processed,
        total: progress.total,
      ),
    };
    final String? path = progress.currentPath;
    final String name = path == null ? '' : scanProgressPathLabel(path);
    return name.isEmpty ? head : '$head  ·  $name';
  }

  /// [row] 在扫时行底进度条的完成比例；列目录阶段与没在扫时为 null（不定 / 不画）。
  double? _scanProgressValue(SourceLibraryRow row) =>
      sourceScanActivity.progressOf(row.id)?.fraction;

  /// 别处（首页的自动扫描）扫本页来源时：行级 loading 跟着亮，扫完重读该行与累计数。
  void _onSourceScanActivityChanged() {
    if (!mounted) return;
    final Set<int> current = sourceScanActivity.activeSourceIds;
    final Set<int> finished = _observedActiveScans.difference(current);
    _observedActiveScans = current;
    setState(() {});
    for (final int id in finished) {
      // 本页自己发起的扫描由 [_rescan] 收尾，这里只接别处扫完的。
      if (_scanning.contains(id)) continue;
      if (_rows?.any((SourceLibraryRow r) => r.id == id) != true) continue;
      unawaited(_reloadRow(id));
    }
  }

  Future<void> _reloadRow(int id) async {
    final SourceLibraryRow? updated = await _db.getMediaSourceById(id);
    if (!mounted || updated == null) return;
    if (updated.isMusicLocked && !MediaLockSession.instance.isUnlocked) {
      await _load();
      return;
    }
    setState(() {
      final List<SourceLibraryRow>? rows = _rows;
      if (rows == null) return;
      final int idx = rows.indexWhere((SourceLibraryRow r) => r.id == id);
      if (idx >= 0) rows[idx] = updated;
    });
    await _refreshCount(updated);
  }

  /// 抓取任务控制器的监听：槽位化，换控制器时重挂；为 null 时空撤销顶掉旧槽位。
  void _bindScrapeTask() {
    final VideoSourceScrapeTaskController? controller =
        widget.scrapeTaskController;
    if (controller == null) {
      releaseSlot(#scrapeTask);
      return;
    }
    // EngineChangeNotifier 不是 Listenable，不能走 listenTo。
    controller.addListener(_onScrapeTaskChanged);
    onTeardown(
      () => controller.removeListener(_onScrapeTaskChanged),
      slot: #scrapeTask,
    );
  }

  @override
  void didUpdateWidget(covariant MediaSourcesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrapeTaskController == widget.scrapeTaskController) return;
    _bindScrapeTask();
  }

  void _onInterconnectEnabledChanged() {
    unawaited(_reloadInterconnectEnabled());
  }

  /// 广播只说「变了」，值一律回 preferences 重读——单一真相源仍是那一位偏好，
  /// 本视图和设置页各自持有的都只是它的缓存（BUG-1560）。
  Future<void> _reloadInterconnectEnabled() async {
    final bool value = await SyncRepository(_db).isInterconnectEnabled();
    if (!mounted || _interconnectEnabled == value) return;
    setState(() => _interconnectEnabled = value);
  }

  /// 自动登记的音乐来源（v145）的 owner 视频来源 id → 显示名。
  final Map<int, String> _autoOwnerLabels = <int, String>{};

  int _loadRevision = 0;
  Future<void> _load() async {
    final int revision = ++_loadRevision;
    // 模块下全部种类的来源排成一个列表（重排写的 sortOrder 跨种类连续），顺序与 DAO
    // 的 orderBy(sortOrder, id) 一致。
    final List<SourceLibraryRow> rows = <SourceLibraryRow>[
      for (final SourceLibraryKind kind in _kinds)
        ...await _db.getMediaSourcesByKind(kind.dbValue),
    ]..sort(_compareSourceRowOrder);
    if (!MediaLockSession.instance.isUnlocked) {
      rows.removeWhere((SourceLibraryRow row) => row.isMusicLocked);
    }
    final bool interconnectEnabled = await SyncRepository(
      _db,
    ).isInterconnectEnabled();
    final Map<int, int> counts = await _loadCumulativeCounts(rows);
    final Map<int, VideoSourceScrapeRunRow> latestRuns =
        await _loadLatestScrapeRuns(rows);
    final Map<int, String> ownerLabels = <int, String>{};
    for (final SourceLibraryRow row in rows) {
      final int? owner = row.autoOwnerSourceId;
      if (owner == null || ownerLabels.containsKey(owner)) continue;
      final SourceLibraryRow? ownerRow = await _db.getMediaSourceById(owner);
      if (ownerRow != null) ownerLabels[owner] = ownerRow.label;
    }
    if (!mounted || revision != _loadRevision) return;
    setState(() {
      _rows = rows;
      _autoOwnerLabels
        ..clear()
        ..addAll(ownerLabels);
      _interconnectEnabled = interconnectEnabled;
      _cumulativeCount
        ..clear()
        ..addAll(counts);
      _latestScrapeRuns
        ..clear()
        ..addAll(latestRuns);
    });
  }

  Future<Map<int, VideoSourceScrapeRunRow>> _loadLatestScrapeRuns(
    List<SourceLibraryRow> rows,
  ) async {
    final Map<int, VideoSourceScrapeRunRow> result =
        <int, VideoSourceScrapeRunRow>{};
    for (final SourceLibraryRow row in rows) {
      if (!_uiOf(row).videoScrape) continue;
      final List<VideoSourceScrapeRunRow> runs = await _db
          .getVideoSourceScrapeRuns(sourceId: row.id, limit: 1);
      if (runs.isNotEmpty) result[row.id] = runs.first;
    }
    return result;
  }

  Future<void> _refreshLatestScrapeRun(int sourceId) async {
    final List<VideoSourceScrapeRunRow> runs = await _db
        .getVideoSourceScrapeRuns(sourceId: sourceId, limit: 1);
    if (!mounted) return;
    setState(() {
      if (runs.isEmpty) {
        _latestScrapeRuns.remove(sourceId);
      } else {
        _latestScrapeRuns[sourceId] = runs.first;
      }
    });
  }

  void _onScrapeTaskChanged() {
    if (!mounted) return;
    final VideoSourceScrapeProgress progress =
        widget.scrapeTaskController?.progress ??
        const VideoSourceScrapeProgress();
    final VideoSourceScrapePhase previous = _lastObservedScrapePhase;
    _lastObservedScrapePhase = progress.phase;
    setState(() {});
    if (previous == progress.phase || progress.isRunning) return;
    final Iterable<int> sourceIds =
        progress.report?.sourceIds ??
        (progress.sourceId == null ? const <int>[] : <int>[progress.sourceId!]);
    for (final int sourceId in sourceIds) {
      unawaited(_refreshLatestScrapeRun(sourceId));
    }
  }

  void _onVideoScrapeCleanupChanged() {
    if (mounted) unawaited(_load());
  }

  /// 一次性查出每个来源累计拥有的媒体条目数（按 mediaKind 选表）。
  Future<Map<int, int>> _loadCumulativeCounts(
    List<SourceLibraryRow> rows,
  ) async {
    final Map<int, int> counts = <int, int>{};
    for (final SourceLibraryRow row in rows) {
      counts[row.id] = await _countOwnedMedia(row);
    }
    return counts;
  }

  /// 来源 [sourceId] 累计拥有的条目数（按种类登记的条目落点，见
  /// [FushiDatabase.countMediaBySourceId]）。
  Future<int> _countOwnedMedia(SourceLibraryRow row) =>
      _db.countMediaBySourceId(row.id, _kindOf(row));

  /// 重读单个来源的累计计数（重新扫描后刷新该行用）。
  Future<void> _refreshCount(SourceLibraryRow row) async {
    final int count = await _countOwnedMedia(row);
    if (!mounted) return;
    setState(() => _cumulativeCount[row.id] = count);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget body = widget.presentation == MediaSourcesPresentation.blocks
        ? FushiSkinSwitch(
            apple: _buildApple,
            material: (BuildContext context) => _buildBlocks(),
          )
        : _buildBody(tokens);
    return widget.scrollable ? SingleChildScrollView(child: body) : body;
  }

  Widget _buildBody(FushiDesignTokens tokens) {
    final List<SourceLibraryRow>? rows = _rows;
    final bool? interconnectEnabled = _interconnectEnabled;
    if (rows == null || interconnectEnabled == null) {
      return buildLoading(padding: const EdgeInsets.all(24));
    }
    // M3E 分段列表：互联一行自成一组；扫描根是另一组（可拖拽重排）。
    final List<Widget> sourceRows = <Widget>[
      _buildVirtualSourceRow(
        tokens,
        icon: FushiIcons.devices,
        title: t.audio_source_fushi_interconnect,
        subtitle: t.interconnect_enable_hint,
        value: interconnectEnabled,
        onChanged: _setInterconnectEnabled,
      ),
      SizedBox(height: tokens.spacing.gap + 4),
      if (rows.isEmpty)
        FushiPlaceholderMessage(
          icon: FushiIcons.folderOpen,
          message: t.media_source_list_empty,
        )
      else
        _buildFolderRows(tokens, rows),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: sourceRows,
    );
  }

  /// 色块呈现（导入稿 v2 来源区）：列数按真实宽度断点取（3 / 2 / 1）。
  Widget _buildBlocks() {
    final List<SourceLibraryRow>? rows = _rows;
    final bool? interconnectEnabled = _interconnectEnabled;
    if (rows == null || interconnectEnabled == null) {
      return buildLoading(padding: const EdgeInsets.all(24));
    }
    final bool busy = isBusy;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final WindowSizeClass sizeClass = windowSizeClassReal(
          constraints.maxWidth,
          FushiAppUiScale.of(context),
        );
        final int columns = switch (sizeClass) {
          WindowSizeClass.expanded => 3,
          WindowSizeClass.medium => 2,
          WindowSizeClass.compact => 1,
        };
        final VoidCallback? connectServer = widget.onConnectServer;
        return ImportSourceGrid(
          columns: columns,
          indexOffset: widget.entranceIndexOffset,
          leading: <Widget>[
            ImportInterconnectBlock(
              enabled: interconnectEnabled,
              onChanged: _setInterconnectEnabled,
              onBrowse: widget.onBrowseInterconnect,
              browseLabel: widget.interconnectBrowseLabel,
              browseDisabledHint: widget.interconnectBrowseDisabledHint,
            ),
          ],
          sources: <ImportSourceGridEntry>[
            for (final SourceLibraryRow row in rows)
              ImportSourceGridEntry(
                key: ValueKey<String>('media_source_${row.id}'),
                builder: (BuildContext context, Widget? handle) =>
                    ImportSourceBlock(
                      data: _blockDataFor(row),
                      dragHandle: handle,
                    ),
              ),
          ],
          onReorder: (int from, int to) {
            setState(() {
              final SourceLibraryRow item = rows.removeAt(from);
              rows.insert(to, item);
            });
            _persistOrder();
          },
          trailing: <Widget Function(bool wide)>[
            (bool wide) => ImportAddSourceBlock(
              wide: wide,
              enabled: !busy,
              onTap: () => unawaited(addSource()),
              hint: rows.isEmpty
                  ? t.media_source_list_empty
                  : (widget.addSourceHint ??
                        '${t.media_source_add_local_folder} · '
                            '${t.media_source_add_network}'),
            ),
            if (connectServer != null)
              (bool wide) => ImportConnectServerBlock(
                wide: wide,
                onTap: connectServer,
                hint: widget.connectServerHint ?? '',
              ),
          ],
        );
      },
    );
  }

  /// Cupertino 主题下的导入页来源区（方案 A）：与色块同一份 [_blockDataFor]、同一组
  /// 动作，只交出数据，由外层 Apple 导入布局经 [AppleImportScope] 决定组放在哪一栏
  /// （macOS 档宽窗双栏）；没有外层布局时按单栏自己画。
  Widget _buildApple(BuildContext context) {
    final List<SourceLibraryRow>? rows = _rows;
    final bool? interconnectEnabled = _interconnectEnabled;
    final bool loaded = rows != null && interconnectEnabled != null;
    final bool busy = isBusy;
    final AppleImportSourcesData data = AppleImportSourcesData(
      sources: loaded
          ? <ImportSourceBlockData>[
              for (final SourceLibraryRow row in rows) _blockDataFor(row),
            ]
          : null,
      interconnectEnabled: interconnectEnabled,
      onInterconnectChanged: (bool value) =>
          unawaited(_setInterconnectEnabled(value)),
      onReorder: (int from, int to) {
        final List<SourceLibraryRow>? current = _rows;
        if (current == null) return;
        setState(() {
          final SourceLibraryRow item = current.removeAt(from);
          current.insert(to, item);
        });
        _persistOrder();
      },
      onAddSource: busy ? null : () => unawaited(addSource()),
      addSourceHint: rows == null || rows.isEmpty
          ? t.media_source_list_empty
          : (widget.addSourceHint ??
                '${t.media_source_add_local_folder} · '
                    '${t.media_source_add_network}'),
      onBrowseInterconnect: widget.onBrowseInterconnect,
      browseLabel: widget.interconnectBrowseLabel,
      browseDisabledHint: widget.interconnectBrowseDisabledHint,
      onConnectServer: widget.onConnectServer,
      connectServerHint: widget.connectServerHint,
    );
    final AppleImportScope? scope = AppleImportScope.maybeOf(context);
    if (scope != null) return scope.compose(context, data);
    final List<Widget> network = appleImportNetworkRows(context, data);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (network.isNotEmpty) AdaptiveSettingsSection(children: network),
        AppleImportSourcesSection(data: data),
      ],
    );
  }

  /// 一个扫描根在色块上的数据：与列表行（[_buildRow] / [_buildStatusLine]）
  /// 同一批字段、同一组动作。
  ImportSourceBlockData _blockDataFor(SourceLibraryRow row) {
    final SourceKindUi ui = _uiOf(row);
    final bool isVideo = ui.videoScrape;
    final bool scanning =
        _scanning.contains(row.id) || sourceScanActivity.isScanning(row.id);
    final bool scraping = _isScrapingSource(row.id);
    final bool exporting = _exportingDiagnostics.contains(row.id);
    final bool busy = scanning || scraping || exporting || isBusy;
    final String? rowBlockedReason = _rowMutationBlockReason(row);
    final int total = _cumulativeCount[row.id] ?? row.mediaCount;
    final String count = ui.countLabel(total);
    final DateTime? scannedAt = row.lastScannedAt;
    final VideoSourceScrapeProgress? active = _scrapeProgressFor(row.id);
    String? progressText;
    if (active != null) {
      final String progress = t.video_source_scrape_progress(
        phase: _scrapePhaseLabel(active.phase),
        current: active.current,
        total: active.total,
      );
      final String? title = active.currentWorkTitle;
      progressText = title == null || title.isEmpty
          ? progress
          : '$progress  ·  $title';
    } else {
      progressText = _scanProgressText(row);
    }
    final VideoSourceScrapeRunRow? latest = isVideo
        ? _latestScrapeRuns[row.id]
        : null;
    final String? owner = _autoOwnerLabels[row.autoOwnerSourceId];
    return ImportSourceBlockData(
      id: row.id,
      name: row.label,
      location: _rowLocation(row),
      countText: count,
      lastScanText: scannedAt == null
          ? null
          : t.media_source_last_scan(time: _formatTime(scannedAt)),
      isPrivate: row.isPrivate,
      remote: row.transport != 'local',
      autoOwnerText: owner == null
          ? null
          : t.media_source_auto_added_from(source: owner),
      scanError: row.lastScanError != null,
      working: scanning || scraping || exporting,
      progressValue: scraping || exporting ? null : _scanProgressValue(row),
      progressText: progressText,
      scrapeSummaryText: latest == null
          ? null
          : t.video_source_scrape_last_summary(
              status: videoSourceScrapeRunStatusLabel(latest.status),
              succeeded: latest.succeededWorks,
              pending: latest.pendingConfirmations,
              failed: latest.failedWorks,
            ),
      scrapeSummaryFailed: (latest?.failedWorks ?? 0) > 0,
      onScrapeSummary: latest == null
          ? null
          : () => unawaited(_openScrapeRunDetail(row, latest)),
      onRescan: busy ? null : () => _rescan(row),
      rescanBusy: scanning,
      actions: <ImportSourceIconAction>[
        if (isVideo && widget.onScrapeSource != null)
          ImportSourceIconAction(
            icon: FushiIcons.manageSearch,
            tooltip: row.videoGroupingMode == 'folder'
                ? t.video_source_grouping_folder_hint
                : t.video_source_scrape_action,
            busy: scraping,
            onTap: busy || row.videoGroupingMode == 'folder'
                ? null
                : () => _scrapeSource(row),
          ),
        if (isVideo)
          ImportSourceIconAction(
            icon: FushiIcons.settings,
            tooltip: t.video_source_scrape_settings,
            onTap: busy ? null : () => _openVideoScrapeSettings(row),
          ),
      ],
      menu: _menuActionsFor(
        row,
        globalBusy: busy,
        rowBlockedReason: rowBlockedReason,
      ),
    );
  }

  Widget _buildFolderRows(
    FushiDesignTokens tokens,
    List<SourceLibraryRow> rows,
  ) {
    // 自实现的 FushiReorderableColumn（局部坐标长按拖拽，消祖先 FushiAppUiScale
    // 缩放），与 LocalAudioSourcesDialog 同款，而非 SDK ReorderableListView。
    // 行间缝由列表插（分段行不自带缝），拖拽浮层只包住行本身。
    return FushiReorderableColumn(
      itemCount: rows.length,
      spacing: fushiGroupedListGap(context),
      feedbackBorderRadius: FushiM3eShape.cardRadius,
      keyForIndex: (int index) =>
          ValueKey<String>('media_source_${rows[index].id}'),
      onReorder: (int from, int to) {
        setState(() {
          final SourceLibraryRow item = rows.removeAt(from);
          rows.insert(to, item);
        });
        _persistOrder();
      },
      itemBuilder: (BuildContext context, int index) => FushiGroupedListItem(
        index: index,
        count: rows.length,
        includeGap: false,
        separatorIndent: tokens.spacing.rowHorizontal + 40 + 12,
        child: _buildRow(tokens, rows[index]),
      ),
    );
  }

  Widget _buildVirtualSourceRow(
    FushiDesignTokens tokens, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return FushiGroupedListItem(
      index: 0,
      count: 1,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.rowHorizontal,
          vertical: tokens.spacing.gap + 4,
        ),
        child: Row(
          children: <Widget>[
            FushiListLeadingIcon(
              icon,
              shape: FushiLeadingShape.cookie,
              tone: value ? FushiCardTone.primary : FushiCardTone.neutral,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(title, style: context.fushiType.titleSmallEmphasized),
                  Text(
                    subtitle,
                    style: context.fushiType.bodySmall.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            SizedBox(width: tokens.spacing.gap),
            adaptiveSwitch(
              context: context,
              value: value,
              onChanged: onChanged,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _setInterconnectEnabled(bool value) async {
    setState(() => _interconnectEnabled = value);
    try {
      await SyncRepository(_db).setInterconnectEnabled(value);
    } catch (_) {
      if (!mounted) return;
      setState(() => _interconnectEnabled = !value);
    }
  }

  /// 一个扫描根的分段行（M3E）：行首形状图标、名称 / 位置 / 状态三行，行尾只留
  /// 高频动作（重新扫描；视频另有刮削与刮削设置）+「⋯」菜单（改名、诊断包、
  /// 打开文件夹、移除）。扫描 / 刮削进行中行底亮波浪进度。
  Widget _buildRow(FushiDesignTokens tokens, SourceLibraryRow row) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final TextStyle subStyle = context.fushiType.bodySmall.copyWith(
      color: cs.onSurfaceVariant,
    );
    final bool isLocal = row.transport == 'local';
    final bool isVideo = _uiOf(row).videoScrape;
    final bool scanning =
        _scanning.contains(row.id) || sourceScanActivity.isScanning(row.id);
    final bool scraping = _isScrapingSource(row.id);
    final bool exporting = _exportingDiagnostics.contains(row.id);
    final bool busy = scanning || scraping || exporting || isBusy;
    final bool working = scanning || scraping || exporting;
    final FushiMotionScheme motion = context.fushiMotion;
    final List<_SourceRowMenuAction> menu = _menuActionsFor(
      row,
      globalBusy: busy,
      rowBlockedReason: _rowMutationBlockReason(row),
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        tokens.spacing.rowHorizontal,
        tokens.spacing.gap + 2,
        tokens.spacing.gap,
        tokens.spacing.gap + 2,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              FushiListLeadingIcon(
                isLocal ? FushiIcons.folder : FushiIcons.cloud,
                shape: FushiLeadingShape.square,
                tone: working ? FushiCardTone.primary : FushiCardTone.secondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            row.label,
                            style: context.fushiType.titleSmallEmphasized,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        // 自动扫描开着：名字后挂一个时钟，淡入淡出。
                        AnimatedSwitcher(
                          duration: motion.effectsDefault.duration,
                          switchInCurve: motion.effectsDefault.curve,
                          switchOutCurve: motion.effectsDefault.curve,
                          child: row.autoScan
                              ? Padding(
                                  key: ValueKey<String>(
                                    'media_source_auto_scan_badge_${row.id}',
                                  ),
                                  padding: const EdgeInsetsDirectional.only(
                                    start: 6,
                                  ),
                                  child: FushiTooltip(
                                    message: t.media_source_auto_scan_badge,
                                    child: Semantics(
                                      label: t.media_source_auto_scan_badge,
                                      child: FushiIcon(
                                        FushiIcons.schedule,
                                        size: 16,
                                        color: cs.primary,
                                      ),
                                    ),
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        // 隐私来源：名字后挂一把锁，一眼看出这一行不上排行榜。
                        if (row.isPrivate) ...<Widget>[
                          const SizedBox(width: 6),
                          FushiTooltip(
                            key: ValueKey<String>(
                              'media_source_private_badge_${row.id}',
                            ),
                            message: t.media_source_privacy_badge,
                            child: Semantics(
                              label: t.media_source_privacy_badge,
                              child: FushiIcon(
                                FushiIcons.lock,
                                size: 16,
                                color: cs.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    Text(
                      _rowLocation(row),
                      style: subStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (_autoOwnerLabels[row.autoOwnerSourceId]
                        case final String owner)
                      Text(
                        t.media_source_auto_added_from(source: owner),
                        key: ValueKey<String>(
                          'media_source_auto_owner_${row.id}',
                        ),
                        style: subStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    _buildStatusLine(theme, cs, subStyle, row),
                  ],
                ),
              ),
              SizedBox(width: tokens.spacing.gap),
              FushiIconButton(
                icon: FushiIcons.refresh,
                size: 18,
                tooltip: t.media_source_rescan,
                busy: scanning,
                enabled: !busy,
                padding: EdgeInsets.all(tokens.spacing.gap / 2),
                onTap: () => _rescan(row),
              ),
              if (isVideo && widget.onScrapeSource != null)
                FushiIconButton(
                  icon: FushiIcons.manageSearch,
                  size: 18,
                  tooltip: row.videoGroupingMode == 'folder'
                      ? t.video_source_grouping_folder_hint
                      : t.video_source_scrape_action,
                  busy: scraping,
                  enabled: !busy && row.videoGroupingMode != 'folder',
                  padding: EdgeInsets.all(tokens.spacing.gap / 2),
                  onTap: () => _scrapeSource(row),
                ),
              if (isVideo)
                FushiIconButton(
                  icon: FushiIcons.settings,
                  size: 18,
                  tooltip: t.video_source_scrape_settings,
                  enabled: !busy,
                  padding: EdgeInsets.all(tokens.spacing.gap / 2),
                  onTap: () => _openVideoScrapeSettings(row),
                ),
              FushiPopupMenuButton<_SourceRowMenuAction>(
                key: ValueKey<String>('media_source_menu_${row.id}'),
                tooltip: t.common_more_actions,
                icon: const FushiIcon(FushiIcons.more, size: 20),
                onSelected: (_SourceRowMenuAction action) =>
                    action.onTap?.call(),
                itemBuilder: (BuildContext context) =>
                    <PopupMenuEntry<_SourceRowMenuAction>>[
                      for (final _SourceRowMenuAction action in menu)
                        PopupMenuItem<_SourceRowMenuAction>(
                          key: action.key,
                          value: action,
                          enabled: action.onTap != null,
                          child: ImportSourceMenuItemContent(action: action),
                        ),
                    ],
              ),
            ],
          ),
          // 扫描 / 刮削 / 导出进行中：行底波浪进度（spring 展开收起）。
          FushiAnimatedSize(
            duration: motion.spatialDefault.duration,
            curve: motion.spatialDefault.curve,
            alignment: Alignment.topCenter,
            child: working
                ? Padding(
                    padding: EdgeInsetsDirectional.only(
                      top: tokens.spacing.gap,
                      end: tokens.spacing.gap,
                    ),
                    child: FushiLinearProgressIndicator(
                      value: scraping || exporting
                          ? null
                          : _scanProgressValue(row),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  /// 这一行（扫描根）此刻不能重命名 / 改隐私 / 转成自己的来源 / 移除的原因；null =
  /// 可以。
  ///
  /// 只看**会碰到本来源数据**的工作，不看页面级 [isBusy]：别的来源在扫 / 在刮只动它
  /// 自己名下的行，移除本来源也只在一个事务里动本来源名下的行
  /// （`removeSourceLibrary` / `deleteMediaSource`），两边不相交。会碰到本来源的：
  /// - 本来源在扫（本页发起、别处发起、或刮削控制器的扫描门占着它）；
  /// - 本来源在刮，或刮削控制器里还有本来源的手动重刮请求在排队——移除后它们会对着
  ///   已删的来源跑；
  /// - 本来源在导出刮削诊断；
  /// - 本来源是视频来源自动登记的音乐来源，而 owner 视频来源在扫：扫描会对账它名下
  ///   的自动音乐来源（新建 / 撤销 / 改挂曲目）。
  ///
  /// 反过来「视频来源名下的自动音乐来源在扫」要查库才知道，由 [_removalBlockReason]
  /// 在移除时核对。
  String? _rowMutationBlockReason(SourceLibraryRow row) {
    final VideoSourceScrapeTaskController? scrape = widget.scrapeTaskController;
    if (_scanning.contains(row.id) ||
        sourceScanActivity.isScanning(row.id) ||
        scrape?.scanningSourceId == row.id) {
      return t.media_source_action_blocked_scanning;
    }
    if (_isScrapingSource(row.id) ||
        scrape?.activeManualRequest?.source.id == row.id ||
        scrape?.queuedManualRequests.any(
              (VideoSourceScrapeManualRequest r) => r.source.id == row.id,
            ) ==
            true) {
      return t.media_source_action_blocked_scraping;
    }
    if (_exportingDiagnostics.contains(row.id)) {
      return t.media_source_action_blocked_busy;
    }
    final int? owner = row.autoOwnerSourceId;
    if (owner != null && sourceScanActivity.isScanning(owner)) {
      return t.media_source_action_blocked_owner_scanning;
    }
    return null;
  }

  /// 移除前的完整核对：[_rowMutationBlockReason] + 视频来源名下自动登记的音乐来源
  /// 是否在扫（移除视频来源会把它们一并撤掉）。确认框打开前、用户确认后各查一次——
  /// 确认框开着的期间扫描可能已经开始。
  Future<String?> _removalBlockReason(SourceLibraryRow row) async {
    final String? own = _rowMutationBlockReason(row);
    if (own != null) return own;
    // 自动登记的音乐来源只挂在「纯音频交给音乐库」的种类名下（种类能力表）。
    if (_uiOf(row).pureAudioToMusic) {
      final List<SourceLibraryRow> owned = await _db.listAutoMusicSourcesOf(
        row.id,
      );
      if (owned.any(
        (SourceLibraryRow s) => sourceScanActivity.isScanning(s.id),
      )) {
        return t.media_source_remove_blocked_auto_music_scanning;
      }
    }
    return null;
  }

  void _showBlocked(String reason) {
    FushiToast.show(msg: reason, severity: ToastSeverity.warning);
  }

  /// 一个扫描根的「⋯」菜单清单：列表行（[_buildRow]）与色块（[_blockDataFor]）
  /// 共用这一份，菜单项与可用条件只写一次。
  ///
  /// 两类可用条件：
  /// - 只动本来源的 mutation（重命名 / 隐私 / 保留为我的来源 / 移除）只看
  ///   [rowBlockedReason]（[_rowMutationBlockReason]）；
  /// - 要过扫描 / 刮削互斥门的动作（恢复自动归组会重扫、导出诊断、批量生成字幕）
  ///   仍随 [globalBusy]（本行忙或页面级 [isBusy]）。
  /// 置灰时都带上原因（菜单项下一行小字），不让用户以为按钮坏了。
  List<_SourceRowMenuAction> _menuActionsFor(
    SourceLibraryRow row, {
    required bool globalBusy,
    required String? rowBlockedReason,
  }) {
    final bool isLocal = row.transport == 'local';
    final SourceKindUi ui = _uiOf(row);
    final bool isVideo = ui.videoScrape;
    final bool rowBlocked = rowBlockedReason != null;
    final bool busy = globalBusy;
    final String? globalBlockedReason = !busy
        ? null
        : rowBlockedReason ?? t.media_source_action_blocked_global;
    return <_SourceRowMenuAction>[
      _SourceRowMenuAction(
        key: ValueKey<String>('media_source_rename_${row.id}'),
        label: t.media_source_rename,
        icon: FushiIcons.rename,
        onTap: rowBlocked ? null : () => _rename(row),
        disabledReason: rowBlockedReason,
      ),
      if (isVideo)
        _SourceRowMenuAction(
          key: ValueKey<String>('video_source_restore_grouping_${row.id}'),
          label: t.video_source_restore_grouping_action,
          icon: FushiIcons.collections,
          onTap: busy ? null : () => _restoreAutomaticGrouping(row),
          disabledReason: globalBlockedReason,
        ),
      if (isVideo && isLocal)
        _SourceRowMenuAction(
          key: ValueKey<String>('video_scrape_diagnostic_export_${row.id}'),
          label: t.video_scrape_diagnostic_export,
          icon: FushiIcons.backup,
          onTap: busy ? null : () => _exportVideoScrapeDiagnostics(row),
          disabledReason: globalBlockedReason,
        ),
      // 音乐本地来源：整个来源批量生成日语字幕（已有生成字幕的曲目跳过）。
      if (ui.musicSubtitleGeneration &&
          isLocal &&
          musicSubtitleGenerationSupported())
        _SourceRowMenuAction(
          key: ValueKey<String>('music_source_generate_subtitles_${row.id}'),
          label: t.music_subtitle_generate_source,
          icon: FushiIcons.subtitles,
          onTap: busy
              ? null
              : () => unawaited(
                  openMusicSubtitleGenerateSheet(
                    context: context,
                    appModel: _appModel,
                    resolve: (targets) => targets.forSource(row.id, row.label),
                  ),
                ),
          disabledReason: globalBlockedReason,
        ),
      // 从库里移除过、文件还在来源里的条目：看得到、恢复得了。音乐的移除是曲目自己的软删 /
      // 隐藏（音乐库里有「已隐藏的曲目」），不走这里。
      if (row.mediaKind != SourceLibraryKind.music.dbValue)
        _SourceRowMenuAction(
          key: ValueKey<String>('media_source_removed_items_${row.id}'),
          label: t.media_source_removed_title,
          icon: FushiIcons.history,
          onTap: busy ? null : () => _openRemovedItems(row),
          disabledReason: globalBlockedReason,
        ),
      // 自动扫描（v157）：启动 / 回前台时按节流自动重扫，全部来源种类都有。
      _SourceRowMenuAction(
        key: ValueKey<String>('media_source_auto_scan_${row.id}'),
        label: row.autoScan
            ? t.media_source_auto_scan_disable
            : t.media_source_auto_scan_enable,
        icon: FushiIcons.schedule,
        // 只写一列、不碰扫描状态：不随全局忙置灰——慢速网络来源扫描途中也要能关掉。
        onTap: () => _toggleAutoScan(row),
      ),
      if (row.mediaKind == SourceLibraryKind.manga.dbValue &&
          row.transport != 'local')
        _SourceRowMenuAction(
          key: ValueKey<String>('media-source-manga-index-${row.id}'),
          label: sourceIndexesManga(row.configJson)
              ? t.media_source_manga_full
              : t.media_source_manga_index,
          icon: FushiIcons.link,
          onTap: rowBlocked
              ? null
              : () async {
                  await _db.updateMediaSourceConfigJson(
                    row.id,
                    configWithMangaIndex(
                      row.configJson,
                      !sourceIndexesManga(row.configJson),
                    ),
                  );
                  await _reloadRow(row.id);
                },
          disabledReason: rowBlockedReason,
        ),
      // 引用原地（拍板台 1DaVBFXQEIa）：书籍来源的有声书音频留在来源文件夹、不复制进
      // 数据目录。只在它真能生效的来源上给入口（本地、非 iOS 书签来源；判据与扫描同一个
      // [sourceReferencesAudioInPlace]，这里先按「打开后」的配置问一遍）。
      if (ui.bookAudiobooks && _canReferenceInPlace(row))
        _SourceRowMenuAction(
          key: ValueKey<String>('media_source_reference_in_place_${row.id}'),
          label: sourceReferenceInPlaceFromConfig(row.configJson)
              ? t.media_source_reference_in_place_disable
              : t.media_source_reference_in_place_enable,
          icon: FushiIcons.link,
          // 只写来源行的配置、不碰扫描状态；下一次扫描起生效。
          onTap: rowBlocked ? null : () => _toggleReferenceInPlace(row),
          disabledReason: rowBlockedReason,
        ),
      _SourceRowMenuAction(
        label: t.media_source_open_folder,
        icon: FushiIcons.folderOpen,
        // 打开文件夹只在桌面（有文件管理器契约）+ 本地来源可用；网络来源
        // 无本地目录可开。
        onTap: isLocal && currentRevealHost() != null
            ? () => _openFolder(row)
            : null,
      ),
      // 隐私开关（v140）：书、漫画、有声书、视频、音乐来源（条目挂来源外键，
      // `MediaPrivacySnapshot` 按 source_id 判）。游戏行不挂来源外键，来源级私密
      // 管不到它们，给了入口也是空开关。
      if (ui.privacy)
        _SourceRowMenuAction(
          key: ValueKey<String>('media_source_privacy_${row.id}'),
          label: t.media_source_privacy_action,
          icon: row.isPrivate ? FushiIcons.lock : FushiIcons.lockOpen,
          onTap: rowBlocked ? null : () => _openPrivacy(row),
          disabledReason: rowBlockedReason,
        ),
      // 视频来源自动登记的音乐来源：转成手动来源后，删视频来源时它也留着。
      if (row.autoOwnerSourceId != null)
        _SourceRowMenuAction(
          key: ValueKey<String>('media_source_keep_as_own_${row.id}'),
          label: t.media_source_keep_as_own,
          icon: FushiIcons.folder,
          onTap: rowBlocked ? null : () => _keepAsOwnSource(row),
          disabledReason: rowBlockedReason,
        ),
      _SourceRowMenuAction(
        key: ValueKey<String>('media_source_remove_${row.id}'),
        label: t.media_source_remove,
        icon: FushiIcons.delete,
        destructive: true,
        onTap: rowBlocked ? null : () => _remove(row),
        disabledReason: rowBlockedReason,
      ),
    ];
  }

  /// 行副标题的「位置」文案：本地=路径；网络=`TRANSPORT · user@host  rootPath`。
  String _rowLocation(SourceLibraryRow row) {
    if (row.transport == 'local') {
      return row.rootPath;
    }
    final SourceConfig config = decodeSourceConfig(row.configJson);
    final String host = config.string('host') ?? '';
    final String user = config.string('username') ?? '';
    final String prefix = row.transport.toUpperCase();
    final String authority = user.isEmpty
        ? host
        : (host.isEmpty ? user : '$user@$host');
    return '$prefix · $authority  ${row.rootPath}';
  }

  Widget _buildStatusLine(
    ThemeData theme,
    ColorScheme cs,
    TextStyle? subStyle,
    SourceLibraryRow row,
  ) {
    final VideoSourceScrapeProgress? active = _scrapeProgressFor(row.id);
    if (active != null) {
      final String phase = _scrapePhaseLabel(active.phase);
      final String progress = t.video_source_scrape_progress(
        phase: phase,
        current: active.current,
        total: active.total,
      );
      final String? title = active.currentWorkTitle;
      return Text(
        title == null || title.isEmpty ? progress : '$progress  ·  $title',
        style: subStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    if (_scanProgressText(row) case final String scanProgress) {
      return Text(
        scanProgress,
        key: ValueKey<String>('media_source_scan_progress_${row.id}'),
        style: subStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    if (row.lastScanError != null) {
      return Text(
        t.media_source_scan_error,
        style: subStyle?.copyWith(color: cs.error),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    final VideoSourceScrapeRunRow? latest = _latestScrapeRuns[row.id];
    if (_uiOf(row).videoScrape && latest != null) {
      // 「待确认 N，失败 N」必须是可点的：这两个数字背后是逐条作品级事实，
      // 用户唯一想做的事就是点进去处理它们（BUG-1720）。
      return InkWell(
        key: ValueKey<String>('media-source-scrape-summary-${row.id}'),
        onTap: () => unawaited(_openScrapeRunDetail(row, latest)),
        child: Text(
          t.video_source_scrape_last_summary(
            status: videoSourceScrapeRunStatusLabel(latest.status),
            succeeded: latest.succeededWorks,
            pending: latest.pendingConfirmations,
            failed: latest.failedWorks,
          ),
          style: subStyle?.copyWith(
            color: latest.failedWorks > 0 ? cs.error : null,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    // TODO-1036：显示该来源**累计拥有**的条目数（不是上次扫描新增数 mediaCount，
    // 后者在重扫已全部导入的来源时会因去重跳过而显示 0）。
    final int total = _cumulativeCount[row.id] ?? row.mediaCount;
    final String count = _uiOf(row).countLabel(total);
    final DateTime? scannedAt = row.lastScannedAt;
    final String text = scannedAt == null
        ? count
        : '$count  ·  ${t.media_source_last_scan(time: _formatTime(scannedAt))}';
    return Text(
      text,
      style: subStyle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// 本地化无关的简洁时间格式（YYYY-MM-DD HH:MM）；不引 intl，跨 17 语言一致。
  String _formatTime(DateTime time) => FushiTimeFormat.dateHourMinute(time);

  bool _isScrapingSource(int sourceId) {
    if (_scraping.contains(sourceId)) return true;
    final VideoSourceScrapeProgress? progress =
        widget.scrapeTaskController?.progress;
    return progress != null &&
        progress.isRunning &&
        progress.sourceId == sourceId;
  }

  VideoSourceScrapeProgress? _scrapeProgressFor(int sourceId) {
    final VideoSourceScrapeProgress? progress =
        widget.scrapeTaskController?.progress;
    if (progress == null || !progress.isRunning) return null;
    return progress.sourceId == sourceId ? progress : null;
  }

  String _scrapePhaseLabel(VideoSourceScrapePhase phase) => switch (phase) {
    VideoSourceScrapePhase.planning => t.video_source_scrape_phase_planning,
    VideoSourceScrapePhase.recognizing =>
      t.video_source_scrape_phase_recognizing,
    VideoSourceScrapePhase.fetching => t.video_source_scrape_phase_fetching,
    VideoSourceScrapePhase.applying => t.video_source_scrape_phase_applying,
    VideoSourceScrapePhase.writingSidecars =>
      t.video_source_scrape_phase_writing_sidecars,
    _ => t.video_source_scrape_action,
  };

  /// 上次刮削摘要 → 该次 run 的可操作详情。重刮走的是行上那颗「刮削此来源」
  /// 按钮的同一个回调，手动指定走 controller 的同一条绑定保存路径。
  Future<void> _openScrapeRunDetail(
    SourceLibraryRow row,
    VideoSourceScrapeRunRow run,
  ) async {
    final Future<void> Function(SourceLibraryRow source)? scrape =
        widget.onScrapeSource;
    final bool changed = await showVideoSourceScrapeRunDetailDialog(
      context: context,
      run: run,
      source: row,
      controller: widget.scrapeTaskController,
      onRescrapeSource: scrape == null || _isScrapingSource(row.id)
          ? null
          : (SourceLibraryRow source) => _scrapeSource(source),
    );
    if (changed && mounted) await _refreshLatestScrapeRun(row.id);
  }

  /// 拖拽重排后逐行回写 sortOrder（与 DAO orderBy(sortOrder, id) 对齐）。
  Future<void> _persistOrder() async {
    final List<SourceLibraryRow> rows = _rows ?? const <SourceLibraryRow>[];
    await _db.reorderMediaSources(<int>[
      for (final SourceLibraryRow row in rows) row.id,
    ]);
  }

  /// 计算新来源的 sortOrder（现有最大值 +1，空则 0）。
  int _nextSortOrder() {
    final List<SourceLibraryRow> existing = _rows ?? const <SourceLibraryRow>[];
    return existing.isEmpty
        ? 0
        : existing
                  .map((SourceLibraryRow r) => r.sortOrder)
                  .reduce((int a, int b) => a > b ? a : b) +
              1;
  }

  /// 添加来源：让用户选本地文件夹或网络来源（各域可选的传输见种类登记的
  /// `networkTransports`）；模块下有多种来源时（书库 = 书 + 有声书文件夹），主种类之外的
  /// 种类各多一项（文案取能力表的 [SourceKindUi.addFolderTitle]），同一个选择框。
  ///
  /// 公开给外层的唯一动作入口（对话框页脚 / 页面页头按钮都调它）。
  Future<void> addSource() async {
    if (isBusy) return;
    final List<ImportChoiceOption<_AddSourceChoice>> options =
        <ImportChoiceOption<_AddSourceChoice>>[
          for (final SourceLibraryKind kind in _kinds) ..._addOptionsFor(kind),
        ];
    // 只有一种可能（游戏：只收本地文件夹，exe 要在本机拉起）就不弹二选一。
    final _AddSourceChoice? choice = options.length == 1
        ? options.single.value
        : await showImportChoiceDialog<_AddSourceChoice>(
            context: context,
            title: t.media_source_add,
            options: options,
          );
    if (!mounted || choice == null) return;
    if (choice.network) {
      await _addNetworkSource(choice.kind);
    } else {
      await addLocalFolder(kind: choice.kind);
    }
  }

  /// [kind] 在「添加来源」选择框里的选项：本地文件夹 + （有网络传输时）网络来源。
  /// 网络选项的说明从本种类真实可选的传输派生（BUG-4858 / IM10）。
  List<ImportChoiceOption<_AddSourceChoice>> _addOptionsFor(
    SourceLibraryKind kind,
  ) {
    final SourceKindUi ui = sourceKindUiOf(kind)!;
    final bool primary = kind == widget.kind;
    final String? hint = ui.addFolderHint?.call();
    return <ImportChoiceOption<_AddSourceChoice>>[
      ImportChoiceOption<_AddSourceChoice>(
        key: ValueKey<String>(
          primary
              ? 'media-source-add-local'
              : 'media-source-add-local-${kind.dbValue}',
        ),
        value: _AddSourceChoice(kind, network: false),
        icon: FushiIcons.folder,
        title: ui.addFolderTitle?.call() ?? t.media_source_add_local_folder,
        hint: hint,
      ),
      if (kind.networkTransports.isNotEmpty)
        ImportChoiceOption<_AddSourceChoice>(
          key: ValueKey<String>(
            primary
                ? 'media-source-add-network'
                : 'media-source-add-network-${kind.dbValue}',
          ),
          value: _AddSourceChoice(kind, network: true),
          icon: FushiIcons.cloud,
          title: t.media_source_add_network,
          hint: importNetworkTransportsSummary(kind),
        ),
    ];
  }

  /// 「导入文件夹」统一入口：先问去向（设为常驻来源 / 仅导入这一次），再分发到
  /// [addLocalFolder] / [importLocalFolderOnce]。各媒体域的快速导入区共用同一个
  /// 对话框，仅「设为常驻来源」的提示语按 [MediaSourcesView.mediaKind] 说本域的话。
  Future<void> importFolder() async {
    if (isBusy) return;
    final String asSourceHint =
        (_ui.folderImportAsSourceHint ??
        () => t.book_import_folder_as_source_hint)();
    final _FolderImportChoice? choice =
        await showImportChoiceDialog<_FolderImportChoice>(
          context: context,
          title: t.media_import_folder,
          options: <ImportChoiceOption<_FolderImportChoice>>[
            ImportChoiceOption<_FolderImportChoice>(
              key: const ValueKey<String>('media-import-folder-as-source'),
              value: _FolderImportChoice.asSource,
              icon: FushiIcons.folder,
              title: t.media_import_folder_as_source,
              hint: asSourceHint,
            ),
            ImportChoiceOption<_FolderImportChoice>(
              key: const ValueKey<String>('media-import-folder-once'),
              value: _FolderImportChoice.once,
              icon: FushiIcons.download,
              title: t.media_import_folder_once,
            ),
          ],
        );
    if (!mounted || choice == null) return;
    switch (choice) {
      case _FolderImportChoice.asSource:
        await addLocalFolder();
      case _FolderImportChoice.once:
        await importLocalFolderOnce();
    }
  }

  /// 视频域选中的若是音频 CD（只有 `.cda` 快捷方式），抓轨后按「仅此一次」导入，
  /// 不登记常驻来源（BUG-3312）。返回 true 表示已接管，调用方就此结束。
  Future<bool> _importedAsAudioCd(String picked) async {
    if (!_ui.audioCdImport) return false;
    final bool handled = await _whileTempSourceScans(
      (void Function(int sourceId) onScanning) => importAudioCdIfPresent(
        context,
        db: _db,
        dir: picked,
        onScanning: onScanning,
      ),
    );
    if (!handled) return false;
    widget.onLibraryChanged?.call();
    return true;
  }

  /// 一次性导入（[importLocalFolderOnceAt]）的临时来源行不进 [_rows]（中途不
  /// `_load`），但扫描期间计入 [_scanning] 让 [isBusy] 生效，与常驻来源扫描共享同一套
  /// 忙态与重入保护；[body] 结束（含抛出）即撤掉。来源页「仅此一次」与音频 CD 抓轨导入
  /// 共用这一份，不各自记账。
  Future<T> _whileTempSourceScans<T>(
    Future<T> Function(void Function(int sourceId) onScanning) body,
  ) async {
    int? scanningId;
    try {
      return await body((int id) {
        scanningId = id;
        if (mounted) setState(() => _scanning.add(id));
      });
    } finally {
      final int? id = scanningId;
      if (id != null && mounted) setState(() => _scanning.remove(id));
    }
  }

  /// 添加本地文件夹为常驻来源（选目录 → 去重 → 落库 → 立即扫描）。
  ///
  /// 公开：除 [addSource] 的本地分支外，「导入」视图快速导入区的「导入文件夹 →
  /// 设为常驻来源」也直接调它，跳过对话框里那层本地/网络二选一。[kind] 默认主种类；
  /// 只收本视图列出的种类（[_kinds]）。
  Future<void> addLocalFolder({SourceLibraryKind? kind}) async {
    final SourceLibraryKind addKind = kind ?? widget.kind;
    assert(_kinds.contains(addKind), '${addKind.dbValue} 不在本视图的种类里');
    // 扫描根是**长期存储并反复复扫**的路径，必须是 `dart:io` 真读得动的绝对路径：
    // 安卓上裸 `getDirectoryPath()` 只是把 tree URI 拼成路径串（映射不出 volume 时
    // 还会退化成 `/`），而 SAF 授的是 URI 权限不是路径权限——没有全文件访问，扫描
    // 器读它必失败，于是「加了来源却永远扫不出书」。统一走 [_pickSourceFolder]
    // （安卓先取全文件访问再经原生 SAF 解析真实路径；iOS 建安全作用域书签；桌面原样）。
    final ({String path, String? bookmark})? pick = await _pickSourceFolder(
      t.media_source_add_local_folder,
    );
    if (!mounted || pick == null) return;
    final String picked = pick.path;
    final String? bookmark = pick.bookmark;
    // 音频 CD 抓轨只挂在主种类上（能力表 audioCdImport；视频库）。
    if (addKind == widget.kind && await _importedAsAudioCd(picked) ||
        !mounted) {
      return;
    }

    if (addKind == SourceLibraryKind.music) {
      final bool? locked = await chooseMusicFolderLock(context, _db);
      if (locked == null || !mounted) return;
      final AddLocalFolderResult result = await addLocalFolderAsSource(
        db: _db,
        transcribeAudiobook: null,
        kind: addKind,
        path: picked,
        bookmark: bookmark,
        locked: locked,
      );
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      if (locked) {
        FushiToast.show(
          msg: MediaLockSession.instance.isUnlocked
              ? t.media_lock_marked_toast
              : t.media_lock_marked_hidden_toast,
        );
      } else if (result.outcome == AddLocalFolderOutcome.duplicate &&
          result.sourceId != null) {
        final SourceLibraryRow? row = await _db.getMediaSourceById(
          result.sourceId!,
        );
        if (mounted &&
            row != null &&
            (!row.isMusicLocked || MediaLockSession.instance.isUnlocked)) {
          await _rescan(await _adoptFreshBookmark(row, bookmark));
        }
      }
      return;
    }

    final String norm = normalizeSourceRootPath(picked, transport: 'local');
    final List<SourceLibraryRow> existing = _rows ?? const <SourceLibraryRow>[];
    // 手动添加：撞上自动登记的音乐来源就转成手动来源、解除「不再登记」（与
    // addLocalFolderAsSource 同一个函数，去重判据也同一个）。
    await claimLocalSourceRootAsManual(
      _db,
      addKind,
      norm,
      existing
          .where(
            (SourceLibraryRow r) =>
                r.mediaKind == addKind.dbValue && sameLocalSourceRoot(r, norm),
          )
          .firstOrNull,
    );
    // 该根已是常驻来源（BUG-2368）：旧行为是播一条**只有路径**的 toast 就 return。
    // 用户视角就是「选完文件夹被静默弹回」——既不知道为什么，也没有任何进展。
    // 「这个文件夹我要它进库」在根已登记时的正确落地是**重扫那一行**，和
    // [importLocalFolderOnce] 撞同根时的处理逐字一致；提示语说清原因再重扫。同模块的
    // 另一种来源（书来源与有声书文件夹）占着同一个根也算：同一批文件不该被两种来源各
    // 导入一遍。
    for (final SourceLibraryRow row in existing) {
      if (sameLocalSourceRoot(row, norm)) {
        FushiToast.show(
          msg: t.media_source_root_already_added(path: norm),
          severity: ToastSeverity.warning,
        );
        await _rescan(await _adoptFreshBookmark(row, bookmark));
        return;
      }
    }

    final String? groupingMode = await _pickVideoGroupingMode(addKind);
    if (!mounted || groupingMode == null) return;
    final int newId = await _db.insertMediaSource(
      MediaSourcesCompanion(
        label: Value(defaultLabelFromRoot(norm, transport: 'local')),
        mediaKind: Value(addKind.dbValue),
        transport: const Value('local'),
        rootPath: Value(norm),
        // iOS：安全作用域书签，扫描 / 播放前据此重新取得访问权（BUG-3697）。
        configJson: sourceConfigValueForBookmark(bookmark),
        recursive: const Value(true),
        videoGroupingMode: Value(groupingMode),
        sortOrder: Value(_nextSortOrder()),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    await _load();
    // 插入后立即扫描新行（拿回带 scanResult 的最新行刷新统计）。
    final SourceLibraryRow? fresh = await _db.getMediaSourceById(newId);
    if (fresh != null) await _rescan(fresh);
  }

  /// 「导入文件夹（仅此一次）」：与常驻来源共用**同一条**扫描-导入管线，但登记的
  /// 来源行只作为这一次扫描的载体，扫完即删——已导入媒体保留（FK setNull 把
  /// sourceId 归 NULL，等价于手动单件导入），不留下常驻扫描根。
  ///
  /// 这样一次性批量导入不需要第二套导入实现：导入管线只有 scanner 一份，
  /// 去重（[DuplicatePolicy.skip]）、字幕/音频 sidecar 关联等行为与来源扫描
  /// 逐字一致。
  Future<void> importLocalFolderOnce() async {
    if (isBusy) return;
    final ({String path, String? bookmark})? pick = await _pickSourceFolder(
      t.media_import_folder,
    );
    if (!mounted || pick == null) return;
    final String picked = pick.path;
    if (await _importedAsAudioCd(picked) || !mounted) return;

    final String norm = normalizeSourceRootPath(picked, transport: 'local');
    // 该根已是常驻来源：不再造同根的一次性影子，直接重扫那一行。重扫本身在来源页
    // 之外（快速导入区）没有可见痕迹，因此和 [addLocalFolder] 一样先说明再扫
    // （BUG-2368），否则用户看到的同样是「选完文件夹什么都没发生」。
    final List<SourceLibraryRow> existing = _rows ?? const <SourceLibraryRow>[];
    for (final SourceLibraryRow row in existing) {
      if (row.transport == 'local' && row.rootPath == norm) {
        FushiToast.show(
          msg: t.media_source_root_already_added(path: norm),
          severity: ToastSeverity.warning,
        );
        await _rescan(await _adoptFreshBookmark(row, pick.bookmark));
        return;
      }
    }

    final String? groupingMode = await _pickVideoGroupingMode(widget.kind);
    if (!mounted || groupingMode == null) return;
    await _runOneShotFolderImport(
      path: norm,
      bookmark: pick.bookmark,
      groupingMode: groupingMode,
    );
  }

  /// 「仅此一次」导入 [path] 并报结果：[importLocalFolderOnce] 与 iOS 收件箱导入
  /// （[importFromInbox]）共用，两处的忙态、成功 / 失败提示与有声书摘要逐字一致。
  ///
  /// 返回扫描摘要；扫描抛出时异常照常上抛（不会返回 null 以外的「成功」）。
  Future<SourceScanSummary?> _runOneShotFolderImport({
    required String path,
    required String? bookmark,
    required String groupingMode,
  }) async {
    final VoidCallback? onLibraryChanged = widget.onLibraryChanged;
    SourceScanSummary? summary;
    try {
      summary = await _whileTempSourceScans(
        (void Function(int sourceId) onScanning) => importLocalFolderOnceAt(
          db: _db,
          kind: widget.kind,
          path: path,
          videoGroupingMode: groupingMode,
          bookmark: bookmark,
          transcribeAudiobook: _bookTranscribePortFor(widget.kind),
          onScanning: onScanning,
        ),
      );
    } finally {
      if (mounted) {
        // summary == null 只发生在 scan 意外抛出（scanner 常规失败会把错误写进
        // summary.error）；此时不播成功，让异常沿 unawaited 链路进错误日志。
        if (summary != null) {
          final String? error = summary.error;
          if (error != null) {
            FushiToast.show(msg: error, severity: ToastSeverity.error);
          } else {
            FushiToast.show(
              msg: _ui.countLabel(summary.importedMediaCount),
              severity: ToastSeverity.success,
            );
            _showAudiobookScanSummary(summary);
          }
        }
      }
      onLibraryChanged?.call();
    }
    return summary;
  }

  /// iOS 收件箱导入进行中（从列目录到最后一批扫完）。计入 [isBusy]：连点两次时第二次
  /// 直接返回，不会两次列出同一批条目、互相抢 rename、起两次扫描。
  bool _inboxImporting = false;

  /// iOS「文件」App 收件箱导入（拍板台 nLXhu0d7gV，见 `import_inbox.dart`），走与「导入
  /// 文件夹（仅此一次）」同一条管线。收件箱是空的（且没有待续导的批次）时告诉用户往哪放。
  Future<void> importFromInbox() async {
    // 同步检查并置忙（中间没有 await），重入被挡在这里。
    if (isBusy) return;
    final String? folder = ImportInbox.folderNameFor(widget.kind);
    if (folder == null) return;
    setState(() => _inboxImporting = true);
    try {
      await _offerInboxRootFiles(folder);
      if (!mounted) return;
      if (ImportInbox.movesIntoDataRoot(widget.kind)) {
        await _importInboxIntoDataRoot(folder);
      } else {
        await _importInboxInPlace(folder);
      }
    } finally {
      if (mounted) {
        setState(() => _inboxImporting = false);
      } else {
        _inboxImporting = false;
      }
    }
  }

  void _showInboxEmpty(String folder) => FushiToast.show(
    msg:
        '${importInboxEmptyText(folder: folder)} ${t.media_import_inbox_itunes_tip}',
    severity: ToastSeverity.info,
  );

  /// 根上散文件最多在确认框里列几个名字（其余以「…」带过）。
  static const int _inboxRootPreviewLimit = 5;

  /// iTunes 文件共享进不了分类子目录（拍板台 kmfCiXlIU_），只用 iTunes 的用户只能把文件
  /// 放在 Fushi 文件夹最外层。根上有本页认的散文件时先问用户：确认就移进本页的分类
  /// 子目录（之后与「文件」App 放进去的文件同路导入），跳过就原样留在根上。媒体种类仍由
  /// 当前页面决定，只是多一步确认，不静默扫根（见 [ImportInbox.pendingRootFiles]）。
  Future<void> _offerInboxRootFiles(String folder) async {
    final Directory inbox = await AppPaths.importInboxDirectory();
    final List<File> rootFiles = await ImportInbox.pendingRootFiles(
      inbox: inbox,
      mediaKind: widget.kind,
    );
    if (rootFiles.isEmpty || !mounted) return;
    final List<String> names = <String>[
      for (final File f in rootFiles.take(_inboxRootPreviewLimit))
        '• ${p.basename(f.path)}',
      if (rootFiles.length > _inboxRootPreviewLimit) '…',
    ];
    final bool adopt = await showFushiConfirmDialog(
      context: context,
      icon: FushiIcons.folder,
      title: t.media_import_inbox_root_title(n: rootFiles.length),
      message:
          '${t.media_import_inbox_root_message(folder: folder)}\n\n'
          '${names.join('\n')}',
      confirmLabel: t.media_import_inbox_root_confirm,
      cancelLabel: t.media_import_inbox_root_skip,
    );
    if (!adopt || !mounted) return;
    final List<String> failures = await ImportInbox.adoptRootFiles(
      inbox: inbox,
      mediaKind: widget.kind,
      files: rootFiles,
    );
    if (failures.isEmpty) return;
    for (final String failure in failures) {
      ErrorLogService.instance.log('ImportInbox.adoptRootFiles', failure);
    }
    FushiToast.show(
      msg: t.media_import_inbox_move_failed(n: failures.length),
      severity: ToastSeverity.warning,
    );
  }

  /// 书 / 漫画：导入器把内容复制进书库，直接对收件箱子目录原地扫描，原件留给用户在
  /// 「文件」App 里处置（见 [ImportInbox.movesIntoDataRoot]）。
  Future<void> _importInboxInPlace(String folder) async {
    final Directory inbox = await AppPaths.importInboxDirectory();
    await ImportInbox.ensureKindFolders(inbox);
    final List<FileSystemEntity> pending = await ImportInbox.pendingEntries(
      inbox: inbox,
      mediaKind: widget.kind,
    );
    if (!mounted) return;
    if (pending.isEmpty) {
      _showInboxEmpty(folder);
      return;
    }
    final String? groupingMode = await _pickVideoGroupingMode(widget.kind);
    if (!mounted || groupingMode == null) return;
    await _runOneShotFolderImport(
      path: ImportInbox.kindFolder(inbox, widget.kind)!.path,
      bookmark: null,
      groupingMode: groupingMode,
    );
  }

  /// 视频：库条目原地引用文件，先把文件移进数据根内的批次目录再扫。上次没导入成功的
  /// 批次（扫描报错 / 抛出、扫描途中 app 被杀）先续导，文件不会卡在「文件」App 看不见、
  /// 库里也没有的地方。批次一旦移走就扫到底，不因页面卸载半途返回。
  Future<void> _importInboxIntoDataRoot(String folder) async {
    final Directory inbox = await AppPaths.importInboxDirectory();
    await ImportInbox.ensureKindFolders(inbox);
    final Directory stagingRoot = await AppPaths.inboxImportsDirectory();
    final List<Directory> batches = <Directory>[
      ...await ImportInbox.unfinishedBatches(
        stagingRoot: stagingRoot,
        mediaKind: widget.kind,
      ),
    ];
    final List<FileSystemEntity> pending = await ImportInbox.pendingEntries(
      inbox: inbox,
      mediaKind: widget.kind,
    );
    if (!mounted) return;
    if (pending.isEmpty && batches.isEmpty) {
      _showInboxEmpty(folder);
      return;
    }
    // 先问分组再移文件：用户在对话框里取消时收件箱原封不动。
    final String? groupingMode = await _pickVideoGroupingMode(widget.kind);
    if (!mounted || groupingMode == null) return;
    if (pending.isNotEmpty) {
      final ImportInboxBatch? batch = await ImportInbox.takeBatch(
        inbox: inbox,
        stagingRoot: stagingRoot,
        mediaKind: widget.kind,
      );
      if (batch != null) {
        if (batch.failures.isNotEmpty) {
          for (final String failure in batch.failures) {
            ErrorLogService.instance.log('ImportInbox.takeBatch', failure);
          }
          FushiToast.show(
            msg: t.media_import_inbox_move_failed(n: batch.failures.length),
            severity: ToastSeverity.warning,
          );
        }
        if (batch.movedEntries.isNotEmpty) batches.add(batch.directory);
      }
    }
    for (final Directory batch in batches) {
      final SourceScanSummary? summary = await _runOneShotFolderImport(
        path: batch.path,
        bookmark: null,
        groupingMode: groupingMode,
      );
      // 有错（含逐文件失败）就不打标记：下次点导入时整批再扫一遍，已入库的视频按
      // 路径复用，不会重复。
      if (summary != null && summary.error == null) {
        await ImportInbox.markBatchImported(batch);
      }
    }
  }

  /// [kind] 来源扫描的转录端口（反馈 z398R0ndAw）：书配上了有声书音频却没有字幕时排
  /// 转录。只有书籍来源要（能力表 [SourceKindUi.bookAudiobooks]），其余种类显式 null。
  BookAudiobookTranscribePort? _bookTranscribePortFor(SourceLibraryKind kind) =>
      sourceKindUiOf(kind)!.bookAudiobooks
      ? _appModel.folderImportTranscribePort
      : null;

  /// 来源扫描的有声书摘要：新挂上几本、排了几本转录、几本有音频没字幕（书来源里配上
  /// 音频的书、有声书文件夹里只有音频的书）、几本因音频归属不清被跳过。「导入文件夹
  /// （仅此一次）」、常驻来源重扫与「添加本地文件夹」（经 [_rescan]）三处共用；各项都
  /// 只在扫描真的报了数时才有，种类不产生这些数（视频 / 漫画 / 音乐 / 游戏）就是全零，
  /// 全为零时不打扰。
  void _showAudiobookScanSummary(SourceScanSummary summary) {
    if (!mounted) return;
    final List<String> lines = <String>[
      if (summary.attachedAudiobookCount > 0)
        t.media_source_audiobook_attached(n: summary.attachedAudiobookCount),
      if (summary.audiobookTranscribeQueuedCount > 0)
        t.media_source_audiobook_transcribe_queued(
          n: summary.audiobookTranscribeQueuedCount,
        ),
      if (summary.audiobookMissingSubtitleCount > 0)
        t.media_source_audiobook_missing_subtitle(
          n: summary.audiobookMissingSubtitleCount,
        ),
      if (summary.ambiguousAudiobookBookPaths.isNotEmpty)
        t.media_source_audiobook_ambiguous(
          n: summary.ambiguousAudiobookBookPaths.length,
        ),
    ];
    if (lines.isEmpty) return;
    final bool needsAttention =
        summary.audiobookMissingSubtitleCount > 0 ||
        summary.ambiguousAudiobookBookPaths.isNotEmpty;
    FushiToast.show(
      msg: lines.join('\n'),
      severity: needsAttention ? ToastSeverity.warning : ToastSeverity.info,
    );
  }

  /// 选一个要登记成来源（常驻或仅此一次）的本地文件夹。
  ///
  /// iOS 走 [SourceFolderAccess.pickFolder]：系统目录选择器 + 在访问窗口内建安全作用域
  /// 书签（BUG-3697）。file_picker 的 `getDirectoryPath()` 交回的沙盒外路径从未激活
  /// 访问，`dart:io` 读不了，存下来也永远扫不出东西。其它平台（以及集成测试注入路径
  /// 时）走 [pickRealDirectoryPath]，书签恒为 null。
  ///
  /// 返回 null = 取消或失败（失败已提示）。
  Future<({String path, String? bookmark})?> _pickSourceFolder(
    String dialogTitle,
  ) async {
    final SourceFolderAccess access = SourceFolderAccess.instance;
    if (access.requiresBookmark && !isRealDirectoryPathOverridden) {
      final SourceFolderBookmarkPick? pick;
      try {
        pick = await access.pickFolder();
      } on SourceFolderAccessException catch (e) {
        FushiToast.show(
          msg: t.media_source_folder_access_pick_failed(reason: e.message),
          severity: ToastSeverity.error,
        );
        return null;
      }
      if (pick == null || pick.path.isEmpty) return null;
      return (path: pick.path, bookmark: pick.bookmark);
    }
    final String? picked = await pickRealDirectoryPath(
      context: context,
      appModel: _appModel,
      dialogTitle: dialogTitle,
    );
    if (picked == null || picked.isEmpty) return null;
    return (path: picked, bookmark: null);
  }

  /// 撞同根时用户刚为这个文件夹重新授过权：把新书签写回已有行并丢掉旧访问，返回
  /// 带新 configJson 的行供重扫。这是修复之前在 iOS 上加的、没有书签的来源的恢复
  /// 路径（扫描报「未保存访问授权」时提示用户重新添加同一个文件夹）。
  /// [bookmark] 为 null（非 iOS）时原样返回 [row]。
  Future<SourceLibraryRow> _adoptFreshBookmark(
    SourceLibraryRow row,
    String? bookmark,
  ) async {
    if (bookmark == null) return row;
    await _db.updateMediaSourceConfigJson(
      row.id,
      configWithSourceBookmark(row.configJson, bookmark),
    );
    await SourceFolderAccess.instance.invalidate(row.id);
    return await _db.getMediaSourceById(row.id) ?? row;
  }

  /// 从库里重读来源行（来源在本视图之外被登记 / 改动后由外层调用，如视频导入
  /// 视图的整页拖入文件夹，BUG-4857）。
  Future<void> reload() => _load();

  /// 直接打开网络来源表单（导入面「网络共享」方式块，IM7：不先弹本地 / 网络
  /// 二选一）。本域没有网络传输（游戏）时不做任何事。
  Future<void> addNetworkSource() async {
    if (isBusy || _networkTransports.isEmpty) return;
    await _addNetworkSource(widget.kind);
  }

  /// 添加 [kind] 的网络来源：弹连接表单（transport 集按种类收窄，见种类登记的
  /// `networkTransports`）→ 落库连接参数 + 单独存凭据 → 立即扫描。
  Future<void> _addNetworkSource(SourceLibraryKind kind) async {
    final List<String> transports = kind.networkTransports;
    final _NetworkSourceResult? result =
        await showAppDialog<_NetworkSourceResult>(
          context: context,
          builder: (BuildContext ctx) => _NetworkSourceFormDialog(
            db: _db,
            transports: transports,
            manga: kind == SourceLibraryKind.manga,
          ),
        );
    if (!mounted || result == null) return;

    final String norm = normalizeSourceRootPath(
      result.remotePath,
      transport: result.transport,
    );
    final List<SourceLibraryRow> existing = _rows ?? const <SourceLibraryRow>[];
    // 去重：同传输 + 同 host + 同 rootPath 视为同一来源。命中时与本地分支同样处理
    // （BUG-2368）：说明原因 + 重扫已有行，而不是播一条裸路径 toast 就 return。
    for (final SourceLibraryRow row in existing) {
      if (row.transport != result.transport || row.rootPath != norm) continue;
      final SourceConfig cfg = decodeSourceConfig(row.configJson);
      if (cfg.string('host') != result.host) continue;
      FushiToast.show(
        msg: t.media_source_root_already_added(path: norm),
        severity: ToastSeverity.warning,
      );
      // 重复添加时也尊重显式的「仅索引」，不能转身按旧配置下完整库。
      // 未勾选是表单默认值，不用它关闭已有来源的按需读取。
      if (result.indexOnly && !sourceIndexesManga(row.configJson)) {
        await _db.updateMediaSourceConfigJson(
          row.id,
          configWithMangaIndex(row.configJson, true),
        );
        final SourceLibraryRow? updated = await _db.getMediaSourceById(row.id);
        if (!mounted || updated == null) return;
        await _rescan(updated);
        return;
      }
      await _rescan(row);
      return;
    }

    final String label = result.label.trim().isNotEmpty
        ? result.label.trim()
        : defaultLabelFromRoot(norm, transport: result.transport);
    final String? configJson = encodeSourceConfig(<String, Object?>{
      'host': result.host,
      'port': result.port,
      'username': result.username,
      'useTls': result.useTls,
      // AList：站点根单独存（rootPath 是 `<根>/d/<目录>`，根带子路径时从
      // rootPath 反推不唯一）。其它 transport 为 null，encodeSourceConfig 会丢。
      'baseUrl': result.baseUrl,
      if (result.indexOnly) kSourceMangaIndexKey: true,
    });

    final int newId = await _db.insertMediaSource(
      MediaSourcesCompanion(
        label: Value(label),
        mediaKind: Value(kind.dbValue),
        transport: Value(result.transport),
        rootPath: Value(norm),
        configJson: Value(configJson),
        recursive: const Value(true),
        sortOrder: Value(_nextSortOrder()),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    // 凭据单独落库（绝不进 configJson）。
    await SourceLibraryCredentialStore(_db).saveSecret(
      newId,
      password: result.password,
      privateKey: result.privateKey,
    );
    await _load();
    final SourceLibraryRow? fresh = await _db.getMediaSourceById(newId);
    if (fresh != null) await _rescan(fresh);
  }

  /// 「恢复自动分组」：确认后带 `restoreDissolvedGroups` 重扫一次。
  ///
  /// 解散合集（库页多选删除合集卡、合集详情删除）会留下按合集名的墓碑，普通重扫
  /// 据此不再自动归组（BUG-1739）。整批解散后系列就永久散成单集、重扫也救不回来，
  /// 而界面上看不到这层状态——这里是唯一的显式出路（BUG-3654）。
  Future<void> _restoreAutomaticGrouping(SourceLibraryRow row) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.video_source_restore_grouping_action,
      message: t.video_source_restore_grouping_confirm,
      icon: FushiIcons.collections,
    );
    if (!mounted || !confirmed) return;
    await _rescan(row, restoreDissolvedGroups: true);
  }

  /// 「已移除的条目」：恢复了任何一条就重扫这个来源，把它加回库里。
  Future<void> _openRemovedItems(SourceLibraryRow row) async {
    final bool restored = await showRemovedSourceItemsDialog(
      context: context,
      database: _db,
      sourceId: row.id,
    );
    if (mounted && restored) await _rescan(row);
  }

  /// 重新扫描一个来源：行级 loading → scanner.scan（内部吞异常写 lastScanError）→
  /// 重读该行刷新统计/时间/错误。
  Future<void> _rescan(
    SourceLibraryRow row, {
    bool restoreDissolvedGroups = false,
  }) async {
    if (isBusy) return;
    final VoidCallback? onLibraryChanged = widget.onLibraryChanged;
    final Future<void> Function(SourceLibraryRow, SourceScanSummary)?
    onVideoScanCompleted = widget.onVideoScanCompleted;
    SourceScanSummary? summary;
    // 视频刮削资料正在清理：扫描没开始。两条路——带刮削 controller 时由它的互斥门抛
    // 类型化错误，不带时扫描器回 [SourceScanSummary.blocked]——都要告诉用户，
    // 否则点了「重新扫描」什么也不发生。
    bool blockedByScrapeCleanup = false;
    setState(() => _scanning.add(row.id));
    // BUG-5387：扫描 + 扫完的刮削回调整段登记成当前库的后台工作。备份恢复等换库前
    // 关库会取消它并等它退出；取消后不再回读来源行（那时库已在关，回读只会打在
    // 已关闭的连接上——反馈 hfLuOcL7n0 日志里 `_rescan` 的「connection was closed」）。
    try {
      await _db.runBackgroundWork<void>('source.rescan', (
        DatabaseWorkToken _,
      ) async {
        try {
          // 扫描器自己登记进全局扫描占用表（[sourceScanActivity]，每来源锁）：首页的自动
          // 扫描看到它在扫就排队，不并发扫。
          Future<SourceScanSummary> scan() => SourceLibraryScanner(
            _db,
            transcribeAudiobook: _bookTranscribePortFor(_kindOf(row)),
          ).scan(row, restoreDissolvedGroups: restoreDissolvedGroups);
          final VideoSourceScrapeTaskController? controller =
              _uiOf(row).videoScrape ? widget.scrapeTaskController : null;
          summary = controller == null
              ? await scan()
              : await controller.runSourceScan(row.id, scan);
        } on VideoScrapeMaintenanceActiveError {
          blockedByScrapeCleanup = true;
        } finally {
          try {
            final SourceLibraryRow? updated = await _db.getMediaSourceById(
              row.id,
            );
            final SourceScanSummary? scanned = summary;
            if (_uiOf(row).videoScrape &&
                scanned != null &&
                onVideoScanCompleted != null) {
              // 回调属于 HomePage，页面在扫描期间被切走也要继续执行。
              // 保持 _scanning 到回调结束，确保同来源扫描与自动刮削不会重入。
              await onVideoScanCompleted(updated ?? row, scanned);
            }
            if (mounted) {
              setState(() {
                _scanning.remove(row.id);
                final List<SourceLibraryRow>? rows = _rows;
                if (rows != null && updated != null) {
                  final int idx = rows.indexWhere(
                    (SourceLibraryRow r) => r.id == row.id,
                  );
                  if (idx >= 0) rows[idx] = updated;
                }
              });
              // 扫描可能新增条目，刷新累计计数（TODO-1036）。
              await _refreshCount(updated ?? row);
              final SourceScanSummary? done = summary;
              if (done != null && done.succeeded) {
                _showAudiobookScanSummary(done);
              }
              if (blockedByScrapeCleanup || done?.blocked != null) {
                // 扫描器给的 error 就是按 blocked 种类写的本地化文案（清理中 / 来源已移除）。
                FushiToast.show(
                  msg: done?.blocked != null && done?.error != null
                      ? done!.error!
                      : t.media_source_scan_blocked_scrape_cleanup,
                  severity: ToastSeverity.warning,
                );
              }
            }
          } finally {
            onLibraryChanged?.call();
          }
        }
      });
    } on DatabaseWorkCancelledException {
      if (mounted) setState(() => _scanning.remove(row.id));
      return;
    }
    if (summary?.error == null || row.transport != 'sftp' || !mounted) return;
    // 主机密钥变了：扫描已拒绝连接。这里是用户亲手点的重扫，当场问要不要改信。
    final SourceConfig config = decodeSourceConfig(row.configJson);
    final SshHostKeyChangedException? change = refusedSshHostKey(
      config.string('host') ?? '',
      config.integer('port') ?? 22,
    );
    if (change != null &&
        await confirmTrustSshHostKey(
          context: context,
          db: _db,
          change: change,
        ) &&
        mounted) {
      await _rescan(row, restoreDissolvedGroups: restoreDissolvedGroups);
    }
  }

  Future<void> _scrapeSource(SourceLibraryRow row) async {
    if (row.videoGroupingMode == 'folder') {
      FushiToast.show(msg: t.video_source_grouping_folder_hint);
      return;
    }
    final Future<void> Function(SourceLibraryRow source)? scrape =
        widget.onScrapeSource;
    if (scrape == null || isBusy) {
      return;
    }
    final VoidCallback? onLibraryChanged = widget.onLibraryChanged;
    setState(() => _scraping.add(row.id));
    try {
      await scrape(row);
    } finally {
      await _refreshLatestScrapeRun(row.id);
      if (mounted) setState(() => _scraping.remove(row.id));
      onLibraryChanged?.call();
    }
  }

  /// 切换来源的自动扫描开关（v157）。打开时提示何时会扫；扫描本身由首页调度在下一次
  /// 启动 / 回前台时进行，这里不立即扫（要立刻扫用旁边的「重新扫描」）。
  Future<void> _toggleAutoScan(SourceLibraryRow row) async {
    final bool next = !row.autoScan;
    await _db.updateMediaSourceAutoScan(row.id, next);
    await _reloadRow(row.id);
    FushiToast.show(
      msg: next
          ? t.media_source_auto_scan_enabled_toast
          : t.media_source_auto_scan_disabled_toast,
    );
  }

  /// 这个来源打开「引用原地」后会不会真的引用原件（本地、非 iOS 书签来源）。
  bool _canReferenceInPlace(SourceLibraryRow row) =>
      sourceReferencesAudioInPlace(
        transport: row.transport,
        configJson: configWithSourceReferenceInPlace(row.configJson, true),
      );

  /// 切换书籍来源的「引用原地」（拍板台 1DaVBFXQEIa）。只改来源行的配置，下一次扫描起
  /// 生效：打开后重扫会把已复制进来的音频副本换成引用原件；关掉只影响之后新挂的有声书。
  Future<void> _toggleReferenceInPlace(SourceLibraryRow row) async {
    final bool next = !sourceReferenceInPlaceFromConfig(row.configJson);
    await _db.updateMediaSourceConfigJson(
      row.id,
      configWithSourceReferenceInPlace(row.configJson, next),
    );
    await _reloadRow(row.id);
    FushiToast.show(
      msg: next
          ? t.media_source_reference_in_place_enabled_toast
          : t.media_source_reference_in_place_disabled_toast,
    );
  }

  /// 来源的隐私开关对话框（撤下回调用 initState 捕获的
  /// [_withdrawFromLeaderboard]）。
  Future<void> _openPrivacy(SourceLibraryRow row) async {
    final bool? changed = await showSourceLibraryPrivacyDialog(
      context,
      db: _db,
      source: row,
      withdrawFromLeaderboard: _withdrawFromLeaderboard,
    );
    if (changed == null || !mounted) return;
    await _load();
  }

  Future<void> _openVideoScrapeSettings(SourceLibraryRow row) async {
    if (!_uiOf(row).videoScrape || isBusy) {
      return;
    }
    final VideoSourceScrapeSettingRow? existing = await _db
        .getVideoSourceScrapeSettings(row.id);
    if (!mounted) return;
    final _VideoSourceScrapeSettingsDraft? draft =
        await showAppDialog<_VideoSourceScrapeSettingsDraft>(
          context: context,
          builder: (BuildContext context) => _VideoSourceScrapeSettingsDialog(
            initial: _VideoSourceScrapeSettingsDraft.fromRow(
              existing,
              groupingMode: row.videoGroupingMode,
            ),
          ),
        );
    if (draft == null) return;
    // 刮削设置先落库：分组方式变了会立即重扫，重扫收尾的「扫描后自动刮削」读的
    // 必须是这次保存的设置。
    await _db.upsertVideoSourceScrapeSettings(
      VideoSourceScrapeSettingsCompanion.insert(
        sourceId: Value<int>(row.id),
        enabled: Value<bool>(draft.enabled),
        // 来源级主资料源覆盖；NULL = 跟随全局默认。
        providerOverride: Value<String?>(draft.providerOverride),
        // 来源级资料语言；NULL = 跟随全局 video_metadata_locale。
        metadataLocale: Value<String?>(draft.metadataLocale),
        autoAfterScan: Value<bool>(draft.autoAfterScan),
        writeNfo: Value<bool>(draft.writeNfo),
        writeImages: Value<bool>(draft.writeImages),
        nfoPolicy: Value<String>(draft.nfoPolicy),
        imagePolicy: Value<String>(draft.imagePolicy),
        allowExternalOverwrite: Value<bool>(draft.allowExternalOverwrite),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await applyVideoGroupingMode(row, draft.groupingMode);
    await _load();
    widget.onLibraryChanged?.call();
  }

  /// 改视频来源的分组方式（按作品 / 按文件夹），变了就**立即按新方式重扫**该来源。
  ///
  /// 分组方式是扫描的输入：作品合集（playlist）只由按作品模式的扫描
  /// （`VideoFolderGroupCoordinator.groupPaths`）建出来，目录合集只由目录模式的扫描
  /// 建出来。而它的两个读者是**即时**按来源当前模式取舍的：
  /// - 视频库折叠（`applyVideoFolderCollectionPolicy`）在按作品模式下不再把成员折进
  ///   目录合集；
  /// - 刮削计划（`VideoSourceWorkPlanner.plan`）不拿目录合集当作品单元。
  ///
  /// 只写模式、等「下次扫描」再归组，中间这段时间目录合集里的整部剧在「系列」页
  /// 散成每集一张卡，期间刮削还会把每一集当成一部独立作品去识别（反馈 YUH015QaF2，
  /// BUG-4362）。所以模式与归组必须一起变：写完模式就走同一条扫描管线重扫。
  ///
  /// [_rescan] 在 [isBusy] 时直接返回；设置对话框开着的期间另一条扫描 / 刮削可能已经
  /// 开始。此时若照写模式就会重新落进「模式已变、归组没跟」的状态，所以忙时**不改
  /// 模式**并提示用户稍后再改，保证模式只在能立即重扫时才变。
  Future<void> applyVideoGroupingMode(
    SourceLibraryRow row,
    String groupingMode,
  ) async {
    if (!_uiOf(row).videoGrouping || row.videoGroupingMode == groupingMode) {
      return;
    }
    if (!mounted) return;
    if (isBusy) {
      FushiToast.show(
        msg: t.video_source_grouping_change_busy,
        severity: ToastSeverity.warning,
      );
      return;
    }
    await (_db.update(_db.mediaSources)..where((tbl) => tbl.id.equals(row.id)))
        .write(MediaSourcesCompanion(videoGroupingMode: Value(groupingMode)));
    final SourceLibraryRow? fresh = await _db.getMediaSourceById(row.id);
    if (fresh == null) return;
    await _rescan(fresh);
  }

  Future<String?> _pickVideoGroupingMode(SourceLibraryKind kind) async {
    if (!sourceKindUiOf(kind)!.videoGrouping) return 'series';
    return await showAppDialog<String>(
      context: context,
      builder: (BuildContext context) => FushiSimpleDialog(
        title: Text(t.video_source_grouping_mode),
        children: <Widget>[
          for (final String mode in <String>['series', 'folder'])
            FushiSimpleDialogOption(
              onPressed: () => Navigator.pop(context, mode),
              child: FushiListItem(
                padding: EdgeInsets.zero,
                subtitleMaxLines: 6,
                title: Text(
                  mode == 'folder'
                      ? t.video_source_grouping_folder
                      : t.video_source_grouping_series,
                ),
                subtitle: Text(
                  mode == 'folder'
                      ? t.video_source_grouping_folder_hint
                      : t.video_source_grouping_series_hint,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 打开来源根目录（桌面三端本地来源）。走文件管理器原语的「打开目录」形态
  /// [openDirectoryInFileManager]：rootPath 由 normalizeSourceRootPath 归一化为正
  /// 斜杠，而 Windows explorer.exe 只认反斜杠（传正斜杠会改开「文档」，BUG-920）——
  /// 这层方向转换收在原语的 Windows 分支里，这里不再自己拼 explorer 调用。
  ///
  /// 根目录可以是符号链接 / 联接点：必须按目录打开，不能交给按 `followLinks: false`
  /// 判类型的 [revealInFileManager]（会被当成文件、在父目录里选中它，BUG-3090）。
  /// 打不开（根目录已不存在 / 盘没挂 / 启动失败）要告诉用户，不能点了没反应。
  Future<void> _openFolder(SourceLibraryRow row) async {
    if (row.transport != 'local') return;
    final bool opened = await openDirectoryInFileManager(row.rootPath);
    if (!opened && mounted) {
      FushiToast.show(
        msg: t.media_source_open_folder_failed,
        severity: ToastSeverity.error,
      );
    }
  }

  /// 导出当前本地视频来源的 AI 可读刮削诊断包。
  ///
  /// 包内只有相对目录树、原始 NFO 和结构化刮削摘要；绝不复制媒体、配置、数据库或
  /// 绝对路径。原始 NFO 与文件名仍可能含个人信息，因此分享前必须二次确认。
  Future<void> _exportVideoScrapeDiagnostics(SourceLibraryRow row) async {
    if (row.transport != 'local' || !_uiOf(row).videoScrape) return;
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.video_scrape_diagnostic_confirm_title,
      message: t.video_scrape_diagnostic_confirm_body,
      icon: Icons.ios_share,
      confirmLabel: t.dialog_export,
    );
    if (!mounted || !confirmed) return;

    setState(() => _exportingDiagnostics.add(row.id));
    final bool isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    File? temporaryPackage;
    try {
      final List<VideoBookRow> allBooks = await _db.allVideoBooks();
      final List<VideoScrapeMetaRow> allMetadata = await _db
          .getAllVideoScrapeMeta();
      final Directory temporaryDirectory =
          await AppPaths.sessionTempDirectory();
      final DateTime now = DateTime.now();
      final String timestamp =
          '${now.year.toString().padLeft(4, '0')}'
          '${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}-'
          '${now.hour.toString().padLeft(2, '0')}'
          '${now.minute.toString().padLeft(2, '0')}'
          '${now.second.toString().padLeft(2, '0')}';
      final String fileName = 'fushi-video-scrape-diagnostics-$timestamp.zip';
      temporaryPackage = File(p.join(temporaryDirectory.path, fileName));
      final String version =
          '${_appModel.packageInfo.version}+${_appModel.packageInfo.buildNumber}';
      await const VideoScrapeDiagnosticExporter().export(
        source: row,
        books: allBooks
            .where((VideoBookRow book) => book.sourceId == row.id)
            .toList(growable: false),
        scrapeMetadata: allMetadata,
        outputFile: temporaryPackage,
        applicationVersion: version,
        platform: Platform.operatingSystem,
        exportedAt: now,
      );

      if (isDesktop) {
        final String? savePath = await FilePicker.platform.saveFile(
          dialogTitle: t.video_scrape_diagnostic_export,
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: <String>['zip'],
        );
        if (savePath != null) {
          await temporaryPackage.copy(savePath);
          FushiToast.show(
            msg: t.video_scrape_diagnostic_saved,
            severity: ToastSeverity.success,
          );
        }
      } else {
        await FushiShare.shareFiles(<XFile>[
          XFile(temporaryPackage.path, mimeType: 'application/zip'),
        ], subject: t.video_scrape_diagnostic_share_subject);
      }
    } catch (error) {
      FushiToast.show(
        msg: t.video_scrape_diagnostic_failed(reason: error.toString()),
        severity: ToastSeverity.error,
      );
    } finally {
      // 移动端系统分享面板会异步读取文件，不能在 shareFiles 返回后立即删除。
      if (isDesktop && temporaryPackage != null) {
        try {
          await temporaryPackage.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _exportingDiagnostics.remove(row.id));
      }
    }
  }

  /// 移除来源：确认对话框强调移除来源不会删除已导入的媒体（FK setNull 自动
  /// 把归属媒体的 source_id 归 NULL，条目保留）→ 确认则 deleteMediaSource +
  /// 清除该来源的网络凭据 → 刷新。
  /// 改扫描根的显示名。只动 `media_sources.label` 这一列——身份是自增 `id`，
  /// 扫描、凭据、刮削设置、条目归属全都按 id 走，改名不牵动任何一处。
  ///
  /// 添加本地文件夹时 label 是从 rootPath 末段推导的（`defaultLabelFromRoot`），
  /// 同名文件夹挂多个根时全叫一样的名字；网络来源的可选显示名也只能在添加时填
  /// 一次。这里是事后唯一的修改入口。
  Future<void> _rename(SourceLibraryRow row) async {
    final String? name = await showNameInputDialog(
      context: context,
      title: t.media_source_rename,
      labelText: t.media_source_rename_label,
      initialName: row.label,
      leadingIcon: Icons.drive_file_rename_outline,
    );
    // 弹窗已 trim 且拒绝空名，这里只需短路「没改」。
    if (!mounted || name == null || name == row.label) return;
    await _db.updateMediaSourceLabel(row.id, name);
    await _load();
  }

  /// 自动登记的音乐来源转成用户自己的来源（之后删 owner 视频来源它也留着）。
  Future<void> _keepAsOwnSource(SourceLibraryRow row) async {
    await _db.setMediaSourceAutoOwner(row.id, null);
    await _load();
  }

  Future<void> _remove(SourceLibraryRow row) async {
    // 只拦会碰到本来源数据的工作（[_removalBlockReason]）；别的来源在扫 / 在刮不拦。
    final String? blocked = await _removalBlockReason(row);
    if (!mounted) return;
    if (blocked != null) {
      _showBlocked(blocked);
      return;
    }
    // BUG-2755：视频来源可能还挂着下载订阅 / 未整理完的下载任务。FK 删来源时只会
    // 把它们的目标来源静默清空，订阅从此每轮失败、在途任务整理时报来源不存在，
    // 所以有引用时让用户在同一个确认框里选迁移目标（或不迁移、暂停订阅）。
    final SourceKindUi ui = _uiOf(row);
    final ({int subscriptions, int pendingJobs}) refs = ui.videoDownloadTarget
        ? await _db.countVideoDownloadReferencesToSource(row.id)
        : (subscriptions: 0, pendingJobs: 0);
    final bool hasDownloadRefs = refs.subscriptions > 0 || refs.pendingJobs > 0;
    // v145：视频来源自动登记的音乐来源会一并移除，确认框里说清有几个、几首。
    final ({int sources, int tracks}) autoMusic = ui.pureAudioToMusic
        ? await autoMusicSourcesRemovalPreview(_db, row.id)
        : (sources: 0, tracks: 0);
    final List<MediaSourceRow> targets = hasDownloadRefs
        ? (await _appModel.downloadCenter.getManagedVideoDownloadSources())
              .where((MediaSourceRow source) => source.id != row.id)
              .toList(growable: false)
        : const <MediaSourceRow>[];
    if (!mounted) return;
    final _SourceRemovalChoice? choice =
        await showAppDialog<_SourceRemovalChoice>(
          context: context,
          builder: (BuildContext ctx) => _SourceRemovalDialog(
            subscriptions: refs.subscriptions,
            pendingJobs: refs.pendingJobs,
            showDownloadMigration: hasDownloadRefs,
            targets: targets,
            autoMusicSources: autoMusic.sources,
            autoMusicTracks: autoMusic.tracks,
          ),
        );
    if (!mounted || choice == null) return;
    final String? blockedNow = await _removalBlockReason(row);
    if (!mounted) return;
    if (blockedNow != null) {
      _showBlocked(blockedNow);
      return;
    }
    // 持本来源的扫描锁删（判定与占锁之间没有 await）：删到一半不会有自动扫描或别处
    // 的重扫对着它开扫；拿不到锁说明刚好有人开始扫它，留给用户扫完再删。
    final Future<void>? removal = sourceScanActivity.tryRun<void>(
      row.id,
      () => removeSourceLibrary(
        database: _db,
        prefs: _appModel.prefsRepo,
        sourceId: row.id,
        migrateVideoDownloadsTo: choice.migrateVideoDownloadsTo,
        disableVideoDownloadSubscriptions:
            hasDownloadRefs && choice.migrateVideoDownloadsTo == null,
        videoDownloadPipeline:
            _appModel.downloadCenter.videoDownloadPipelineService,
      ),
    );
    if (removal == null) {
      _showBlocked(t.media_source_action_blocked_scanning);
      return;
    }
    await removal;
    await _load();
  }
}

/// 移除来源确认框的结果；[migrateVideoDownloadsTo] 为 null = 不迁移下载引用。
/// 扫描根行「⋯」菜单里的一个动作（[onTap] 为 null = 当前不可用）。
/// 「⋯」菜单项：列表呈现与色块呈现共用同一个公开类型（导入稿 v2 来源块）。
typedef _SourceRowMenuAction = ImportSourceMenuAction;

class _SourceRemovalChoice {
  const _SourceRemovalChoice(this.migrateVideoDownloadsTo);

  final int? migrateVideoDownloadsTo;
}

/// 移除来源的确认框。来源还被下载订阅 / 未整理完的任务引用时，额外给一个迁移
/// 目标下拉（默认选第一个可用来源；可选「不迁移」）。
class _SourceRemovalDialog extends StatefulWidget {
  const _SourceRemovalDialog({
    required this.subscriptions,
    required this.pendingJobs,
    required this.showDownloadMigration,
    required this.targets,
    this.autoMusicSources = 0,
    this.autoMusicTracks = 0,
  });

  /// 这个视频来源自动登记、会一并移除的音乐来源数与它们的曲目数（v145）。
  final int autoMusicSources;
  final int autoMusicTracks;

  final int subscriptions;
  final int pendingJobs;
  final bool showDownloadMigration;
  final List<MediaSourceRow> targets;

  @override
  State<_SourceRemovalDialog> createState() => _SourceRemovalDialogState();
}

class _SourceRemovalDialogState extends State<_SourceRemovalDialog> {
  /// 0 = 不迁移（来源 id 恒为正的自增值）。
  late int _target = widget.targets.firstOrNull?.id ?? 0;

  @override
  Widget build(BuildContext context) {
    return FushiAlertDialog(
      title: Text(t.media_source_remove),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(t.media_source_remove_keeps_media),
          if (widget.autoMusicSources > 0) ...<Widget>[
            const SizedBox(height: 16),
            Text(
              t.media_source_remove_auto_music_sources(
                count: widget.autoMusicSources,
                tracks: widget.autoMusicTracks,
              ),
              key: const ValueKey<String>('media-source-remove-auto-music'),
            ),
          ],
          if (widget.showDownloadMigration) ...<Widget>[
            const SizedBox(height: 16),
            Text(
              t.media_source_remove_download_refs(
                subscriptions: widget.subscriptions,
                jobs: widget.pendingJobs,
              ),
            ),
            const SizedBox(height: 8),
            Material(
              type: MaterialType.transparency,
              child: FushiDropdownButton<int>(
                key: const ValueKey<String>('media-source-remove-migrate'),
                isExpanded: true,
                value: _target,
                items: <DropdownMenuItem<int>>[
                  for (final MediaSourceRow source in widget.targets)
                    DropdownMenuItem<int>(
                      value: source.id,
                      child: Text(
                        source.label,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  DropdownMenuItem<int>(
                    value: 0,
                    child: Text(
                      t.media_source_remove_download_keep,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                onChanged: (int? value) {
                  if (value == null) return;
                  setState(() => _target = value);
                },
              ),
            ),
          ],
        ],
      ),
      actions: <Widget>[
        adaptiveDialogAction(
          context: context,
          onPressed: () => Navigator.pop(context),
          child: Text(t.dialog_cancel),
        ),
        adaptiveDialogAction(
          context: context,
          isDestructiveAction: true,
          onPressed: () => Navigator.pop(
            context,
            _SourceRemovalChoice(
              widget.showDownloadMigration && _target > 0 ? _target : null,
            ),
          ),
          child: Text(t.media_source_remove),
        ),
      ],
    );
  }
}

class _VideoSourceScrapeSettingsDraft {
  const _VideoSourceScrapeSettingsDraft({
    this.groupingMode = 'series',
    required this.enabled,
    required this.autoAfterScan,
    required this.writeNfo,
    required this.writeImages,
    required this.nfoPolicy,
    required this.imagePolicy,
    required this.allowExternalOverwrite,
    this.providerOverride,
    this.metadataLocale,
  });

  factory _VideoSourceScrapeSettingsDraft.fromRow(
    VideoSourceScrapeSettingRow? row, {
    String groupingMode = 'series',
  }) {
    return _VideoSourceScrapeSettingsDraft(
      groupingMode: groupingMode,
      // 历史值（bangumi / douban / anilist / anidb）不是可选主源，按「跟随全局」显示。
      providerOverride: parseSelectableVideoMetadataProvider(
        row?.providerOverride,
      )?.name,
      metadataLocale: switch (row?.metadataLocale?.trim()) {
        final String value when value.isNotEmpty => value,
        _ => null,
      },
      enabled: row?.enabled ?? true,
      autoAfterScan: row?.autoAfterScan ?? false,
      writeNfo: row?.writeNfo ?? true,
      writeImages: row?.writeImages ?? true,
      nfoPolicy: _validPolicy(row?.nfoPolicy),
      imagePolicy: _validPolicy(row?.imagePolicy),
      allowExternalOverwrite: row?.allowExternalOverwrite ?? false,
    );
  }

  /// 此来源的刮削总闸。协调器早就检查它（关 = 手动/扫描后/导入后/补刮全部
  /// 短路），但 UI 从没画过这个开关、保存时还硬编码回写旧值（BUG-1999）。
  final bool enabled;
  final String groupingMode;
  final bool autoAfterScan;
  final bool writeNfo;
  final bool writeImages;
  final String nfoPolicy;
  final String imagePolicy;
  final bool allowExternalOverwrite;

  /// 此来源的主资料源覆盖：`mal` / `tmdb`；`null` = 跟随全局默认。
  final String? providerOverride;

  /// 此来源的资料语言覆盖（BCP-47）；`null` = 跟随全局 `video_metadata_locale`。
  final String? metadataLocale;

  static String _validPolicy(String? value) =>
      const <String>{'skip', 'missingOnly', 'overwrite'}.contains(value)
      ? value!
      : 'missingOnly';
}

class _VideoSourceScrapeSettingsDialog extends StatefulWidget {
  const _VideoSourceScrapeSettingsDialog({required this.initial});

  final _VideoSourceScrapeSettingsDraft initial;

  @override
  State<_VideoSourceScrapeSettingsDialog> createState() =>
      _VideoSourceScrapeSettingsDialogState();
}

class _VideoSourceScrapeSettingsDialogState
    extends State<_VideoSourceScrapeSettingsDialog> {
  late bool _enabled = widget.initial.enabled;
  late String _groupingMode = widget.initial.groupingMode;
  late bool _autoAfterScan = widget.initial.autoAfterScan;
  late bool _writeNfo = widget.initial.writeNfo;
  late bool _writeImages = widget.initial.writeImages;
  late String _nfoPolicy = widget.initial.nfoPolicy;
  late String _imagePolicy = widget.initial.imagePolicy;
  late bool _allowExternalOverwrite = widget.initial.allowExternalOverwrite;

  /// 选择器的值：'' = 跟随全局；否则为 provider 名。
  late String _providerOverride = widget.initial.providerOverride ?? '';

  /// 资料语言输入框：空串 = 跟随全局。
  late final TextEditingController _metadataLocale = TextEditingController(
    text: widget.initial.metadataLocale ?? '',
  );

  @override
  void dispose() {
    _metadataLocale.dispose();
    super.dispose();
  }

  void _save() {
    Navigator.pop(
      context,
      _VideoSourceScrapeSettingsDraft(
        groupingMode: _groupingMode,
        providerOverride: _providerOverride.isEmpty ? null : _providerOverride,
        metadataLocale: _metadataLocale.text.trim().isEmpty
            ? null
            : _metadataLocale.text.trim(),
        enabled: _enabled,
        autoAfterScan: _autoAfterScan,
        writeNfo: _writeNfo,
        writeImages: _writeImages,
        nfoPolicy: _nfoPolicy,
        imagePolicy: _imagePolicy,
        allowExternalOverwrite: _allowExternalOverwrite,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FushiAlertDialog(
      title: Text(t.video_source_scrape_settings),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SettingsFieldGroup(
              bottomSpacing: _groupingMode == 'folder' ? 0 : null,
              footnote: <String>[
                _groupingMode == 'folder'
                    ? t.video_source_grouping_folder_hint
                    : t.video_source_grouping_series_hint,
                t.video_source_grouping_change_rescan_hint,
              ].join('\n'),
              fields: <Widget>[
                AdaptiveSettingsPickerRow<String>(
                  title: t.video_source_grouping_mode,
                  selected: _groupingMode,
                  options: <AdaptiveSettingsPickerOption<String>>[
                    AdaptiveSettingsPickerOption<String>(
                      value: 'series',
                      label: t.video_source_grouping_series,
                    ),
                    AdaptiveSettingsPickerOption<String>(
                      value: 'folder',
                      label: t.video_source_grouping_folder,
                    ),
                  ],
                  onChanged: (String value) =>
                      setState(() => _groupingMode = value),
                  controlBelow: true,
                ),
              ],
            ),
            if (_groupingMode != 'folder') ...<Widget>[
              SettingsFieldGroup(
                footnote: t.video_metadata_primary_provider_hint,
                fields: <Widget>[
                  AdaptiveSettingsPickerRow<String>(
                    title: t.video_metadata_primary_provider,
                    selected: _providerOverride,
                    options: <AdaptiveSettingsPickerOption<String>>[
                      AdaptiveSettingsPickerOption<String>(
                        value: '',
                        label: t.video_source_scrape_provider_follow_global,
                      ),
                      for (final VideoMetadataProviderKind kind
                          in kSelectableVideoMetadataProviders)
                        AdaptiveSettingsPickerOption<String>(
                          value: kind.name,
                          label: videoMetadataProviderLabel(kind),
                        ),
                    ],
                    onChanged: (String value) =>
                        setState(() => _providerOverride = value),
                    controlBelow: true,
                  ),
                ],
              ),
              SettingsFieldGroup(
                bottomSpacing: 0,
                fields: <Widget>[
                  FushiTextFieldControl(
                    controller: _metadataLocale,
                    decoration: InputDecoration(
                      labelText: t.video_source_scrape_metadata_locale,
                      helperText: t.video_source_scrape_metadata_locale_hint,
                      helperMaxLines: 3,
                    ),
                  ),
                  AdaptiveSettingsSwitchRow(
                    title: t.video_source_scrape_enabled_toggle,
                    subtitle: t.video_source_scrape_enabled_toggle_hint,
                    value: _enabled,
                    onChanged: (bool value) => setState(() => _enabled = value),
                  ),
                  AdaptiveSettingsSwitchRow(
                    title: t.video_source_scrape_auto_after_scan,
                    subtitle: t.video_source_scrape_auto_after_scan_hint,
                    value: _autoAfterScan,
                    onChanged: (bool value) =>
                        setState(() => _autoAfterScan = value),
                  ),
                  AdaptiveSettingsSwitchRow(
                    title: t.video_source_scrape_write_nfo,
                    value: _writeNfo,
                    onChanged: (bool value) =>
                        setState(() => _writeNfo = value),
                  ),
                  AdaptiveSettingsSwitchRow(
                    title: t.video_source_scrape_write_images,
                    value: _writeImages,
                    onChanged: (bool value) =>
                        setState(() => _writeImages = value),
                  ),
                  AdaptiveSettingsPickerRow<String>(
                    title: t.video_source_scrape_nfo_policy,
                    selected: _nfoPolicy,
                    options: _policyOptions(),
                    onChanged: (String value) =>
                        setState(() => _nfoPolicy = value),
                    controlBelow: true,
                  ),
                  AdaptiveSettingsPickerRow<String>(
                    title: t.video_source_scrape_image_policy,
                    selected: _imagePolicy,
                    options: _policyOptions(),
                    onChanged: (String value) =>
                        setState(() => _imagePolicy = value),
                    controlBelow: true,
                  ),
                  AdaptiveSettingsSwitchRow(
                    title: t.video_source_scrape_external_overwrite,
                    subtitle: t.video_source_scrape_external_overwrite_hint,
                    value: _allowExternalOverwrite,
                    onChanged: (bool value) =>
                        setState(() => _allowExternalOverwrite = value),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        adaptiveDialogAction(
          context: context,
          onPressed: () => Navigator.pop(context),
          child: Text(t.dialog_cancel),
        ),
        adaptiveDialogAction(
          context: context,
          isDefaultAction: true,
          onPressed: _save,
          child: Text(t.dialog_save),
        ),
      ],
    );
  }

  List<AdaptiveSettingsPickerOption<String>> _policyOptions() =>
      <AdaptiveSettingsPickerOption<String>>[
        AdaptiveSettingsPickerOption<String>(
          value: 'skip',
          label: t.video_source_scrape_policy_skip,
        ),
        AdaptiveSettingsPickerOption<String>(
          value: 'missingOnly',
          label: t.video_source_scrape_policy_missing_only,
        ),
        AdaptiveSettingsPickerOption<String>(
          value: 'overwrite',
          label: t.video_source_scrape_policy_overwrite,
        ),
      ];
}

/// 来源行的显示顺序：与 DAO 的 `orderBy(sortOrder, id)` 一致（多个种类的行合成一个列表时用）。
int _compareSourceRowOrder(SourceLibraryRow a, SourceLibraryRow b) {
  final int bySort = a.sortOrder.compareTo(b.sortOrder);
  return bySort != 0 ? bySort : a.id.compareTo(b.id);
}

/// 「添加来源」选中的一项：加哪种来源（[kind]），本地文件夹还是网络来源（[network]）。
@immutable
class _AddSourceChoice {
  const _AddSourceChoice(this.kind, {required this.network});

  final SourceLibraryKind kind;
  final bool network;
}

/// 「导入文件夹」的两个去向：设为常驻来源 / 仅导入这一次。
enum _FolderImportChoice { asSource, once }

/// 网络来源表单返回值（连接参数 + 凭据；凭据不落 configJson）。
class _NetworkSourceResult {
  final bool indexOnly;
  const _NetworkSourceResult({
    required this.indexOnly,
    required this.transport,
    required this.host,
    required this.port,
    required this.username,
    required this.remotePath,
    required this.label,
    this.password,
    this.privateKey,
    this.useTls = false,
    this.baseUrl,
  });

  final String transport; // 'sftp' | 'ftp' | 'webdav' | 'alist'
  final String host;
  final int port;
  final String username;
  final String remotePath;
  final String label;
  final String? password;
  final String? privateKey;
  final bool useTls;

  /// 仅 AList：站点根地址。
  final String? baseUrl;
}

/// 网络来源连接表单：在 [transports] 里选 transport，填 host/port/user/password
/// （SFTP 可用私钥、FTP 可开 TLS；WebDAV 用整 URL；AList 用站点根 + 站内目录，
/// 账号可空 = 游客）+ 远端根路径 + 可选显示名，附「测试连接」（复用 sync 后端 /
/// AList API）。
class _NetworkSourceFormDialog extends StatefulWidget {
  final bool manga;
  const _NetworkSourceFormDialog({
    required this.db,
    required this.manga,
    this.transports = const <String>['sftp', 'ftp', 'webdav'],
  });

  final FushiDatabase db;

  /// 本域可选的传输集（视频域收窄到 WebDAV/AList）。首项是初始选中。
  final List<String> transports;

  @override
  State<_NetworkSourceFormDialog> createState() =>
      _NetworkSourceFormDialogState();
}

class _NetworkSourceFormDialogState extends State<_NetworkSourceFormDialog> {
  bool _indexOnly = false;
  late String _transport = widget.transports.first;
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _portController = TextEditingController(
    text: '22',
  );
  final TextEditingController _userController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _keyController = TextEditingController();
  final TextEditingController _pathController = TextEditingController();
  final TextEditingController _labelController = TextEditingController();
  // WebDAV 专用：完整集合 URL（既是连接目标，也是来源 rootPath）。
  final TextEditingController _urlController = TextEditingController();
  bool _useTls = false;
  bool _testing = false;
  bool _portTouched = false;

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _keyController.dispose();
    _pathController.dispose();
    _labelController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  bool get _isSftp => _transport == 'sftp';

  bool get _isWebDav => _transport == 'webdav';

  bool get _isAList => _transport == 'alist';

  /// 输入框里的 URL 类字段（WebDAV 集合 URL / AList 站点根）都在 [_urlController]。
  bool get _usesUrlField => _isWebDav || _isAList;

  int get _port =>
      int.tryParse(_portController.text.trim()) ?? (_isSftp ? 22 : 21);

  void _onTransportChanged(String value) {
    if (value == _transport) return;
    setState(() {
      _transport = value;
      // 未手动改过端口时，切协议自动填默认端口（WebDAV/AList 无独立端口字段，端口在 URL 里）。
      if (!_portTouched && !_usesUrlField) {
        _portController.text = _isSftp ? '22' : '21';
      }
      if (_isSftp || _usesUrlField) _useTls = false;
    });
  }

  /// 校验必填项：
  /// - WebDAV：URL（http/https）+ 用户名 + 密码。
  /// - AList：站点根 URL（http/https）；账号密码可空（游客）。
  /// - SFTP/FTP：host / username / remotePath 非空，且密码或私钥至少一个。
  String? _validate() {
    if (_isAList) {
      final String url = _urlController.text.trim();
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        return t.media_source_alist_missing_fields;
      }
      return null;
    }
    if (_isWebDav) {
      final String url = _urlController.text.trim();
      if (url.isEmpty ||
          _userController.text.trim().isEmpty ||
          _passwordController.text.isEmpty) {
        return t.sync_webdav_missing_fields;
      }
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        return t.sync_webdav_missing_fields;
      }
      return null;
    }
    if (_hostController.text.trim().isEmpty ||
        _userController.text.trim().isEmpty ||
        _pathController.text.trim().isEmpty) {
      return t.media_source_network_missing_fields;
    }
    final bool hasPass = _passwordController.text.isNotEmpty;
    final bool hasKey = _isSftp && _keyController.text.trim().isNotEmpty;
    if (!hasPass && !hasKey) {
      return t.media_source_network_missing_fields;
    }
    return null;
  }

  Future<void> _testConnection() async {
    final String? error = _validate();
    if (error != null) {
      FushiToast.show(msg: error, severity: ToastSeverity.error);
      return;
    }
    String? hostKey;
    setState(() => _testing = true);
    try {
      final String host = _hostController.text.trim();
      final String user = _userController.text.trim();
      final String pass = _passwordController.text;
      final String key = _keyController.text.trim();
      if (_isAList) {
        // 真列一次站内目录：游客关掉 / 账号错 / 目录不存在都会在这里报出来。
        final AListApiClient api = AListApiClient(
          baseUrl: normalizeUrlInput(_urlController.text),
          providerId: 'alist-source',
          username: user,
          password: pass,
          client: createAppHttpIoClient(),
        );
        try {
          await api.list(_alistFolder, perPage: 1);
        } finally {
          api.close();
        }
      } else if (_isWebDav) {
        // 复用 sync 子系统的 WebDAV 后端探活（PROPFIND Depth:0）。
        await WebDavSyncBackend.instance.testConnection(
          url: _urlController.text.trim(),
          username: user,
          password: pass,
        );
      } else if (_isSftp) {
        hostKey = await withSshHostKeyPrompt(
          context: context,
          db: widget.db,
          run: () => SftpSyncBackend.instance.testConnection(
            db: widget.db,
            host: host,
            port: _port,
            username: user,
            password: pass.isEmpty ? null : pass,
            privateKey: key.isEmpty ? null : key,
          ),
        );
      } else {
        await FtpSyncBackend.testConnection(
          host: host,
          port: _port,
          username: user,
          password: pass,
          useTls: _useTls,
        );
      }
      if (mounted) {
        FushiToast.show(
          msg: hostKey == null
              ? t.sync_connection_success
              : '${t.sync_connection_success}\n$hostKey',
          severity: ToastSeverity.success,
        );
      }
    } catch (e) {
      // BUG-2631：走同步层统一的友好文案，而不是 `$e`——后者把
      // `SyncAuthError: Server refused (403): PROPFIND https://…` 连类型名带原文
      // 一起裸灌进 toast；同步设置页的「测试连接」早就是这么做的。
      if (mounted) {
        FushiToast.show(
          msg: '${t.sync_connection_failed}: ${friendlySyncErrorDetail(e)}',
          severity: ToastSeverity.error,
        );
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  /// AList 站内目录：空 = 站点根 `/`；补前导斜杠、去尾斜杠。
  String get _alistFolder {
    String folder = _pathController.text.trim();
    if (folder.isEmpty) return '/';
    if (!folder.startsWith('/')) folder = '/$folder';
    while (folder.length > 1 && folder.endsWith('/')) {
      folder = folder.substring(0, folder.length - 1);
    }
    return folder;
  }

  void _submit() {
    final String? error = _validate();
    if (error != null) {
      FushiToast.show(msg: error, severity: ToastSeverity.error);
      return;
    }
    final String pass = _passwordController.text;
    final String key = _keyController.text.trim();
    if (_isAList) {
      // AList：rootPath = `<站点根>/d/<站内目录>`（alist_source_url.dart），站点根另存
      // configJson.baseUrl。全角同样折（同 WebDAV）。
      final String baseUrl = normalizeAListBaseUrl(
        normalizeUrlInput(_urlController.text),
      );
      final Uri u = Uri.tryParse(baseUrl) ?? Uri();
      final String folder = _alistFolder;
      final String label = _labelController.text.trim().isNotEmpty
          ? _labelController.text.trim()
          // 站点根目录没有可用的末段名，回退主机名。
          : (folder == '/' ? u.host : '');
      Navigator.pop(
        context,
        _NetworkSourceResult(
          indexOnly: _indexOnly,
          transport: 'alist',
          host: u.host,
          port: u.hasPort ? u.port : (u.scheme == 'https' ? 443 : 80),
          username: _userController.text.trim(),
          remotePath: alistSourceUrlFor(baseUrl: baseUrl, path: folder),
          label: label,
          password: pass.isEmpty ? null : pass,
          useTls: false,
          baseUrl: baseUrl,
        ),
      );
      return;
    }
    if (_isWebDav) {
      // WebDAV：URL 既是连接目标也是来源 rootPath；host/port 仅供列表展示，从 URL 派生。
      // 归一化必须在这里做而不是只靠输入框的 url 键盘：这串 url 会原样存进
      // remotePath，粘贴进来的全角会被一起存下去，之后每次连接都用错的地址。
      final String url = normalizeUrlInput(_urlController.text);
      final Uri u = Uri.tryParse(url) ?? Uri();
      Navigator.pop(
        context,
        _NetworkSourceResult(
          indexOnly: _indexOnly,
          transport: 'webdav',
          host: u.host,
          port: u.hasPort ? u.port : (u.scheme == 'https' ? 443 : 80),
          username: _userController.text.trim(),
          remotePath: url,
          label: _labelController.text,
          password: pass.isEmpty ? null : pass,
          useTls: false,
        ),
      );
      return;
    }
    Navigator.pop(
      context,
      _NetworkSourceResult(
        indexOnly: _indexOnly,
        transport: _transport,
        // 主机名同样折全角：FTP/SFTP 的 host 常是 `ssh.example.com` 或局域网 IP，
        // 中文输入法把点转成句号后会原样存库（BUG-1807）。
        host: normalizeUrlInput(_hostController.text),
        port: _port,
        username: _userController.text.trim(),
        remotePath: _pathController.text.trim(),
        label: _labelController.text,
        password: pass.isEmpty ? null : pass,
        privateKey: _isSftp && key.isNotEmpty ? key : null,
        useTls: _isSftp ? false : _useTls,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 导入对话框统一（2026-11）：共享 ImportDialogFrame 头部 / 按钮区，字段一律
    // M3E 填充式，按「连接 / 认证 / 位置」放进三块同一色系（网络色 indigo）的
    // 色块（主机与端口同一行）；「测试连接」
    // 是次要动作，放按钮区左侧。
    return ImportDialogFrame(
      tone: ImportTone.indigo,
      title: t.media_source_add_network,
      maxWidth: 520,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // 走共享分段条而非裸 SegmentedButton：手机上对话框内容区只有
          // ~230dp，裸控件把 4 段各钳到 1/4 宽，标签被逐字断行成竖排；
          // FushiSegmentedStrip 装不下就横向滚动，段宽不小于标签。
          FushiSegmentedStrip<String>(
            segments: <ButtonSegment<String>>[
              for (final String tp in widget.transports)
                ButtonSegment<String>(
                  value: tp,
                  label: Text(switch (tp) {
                    'sftp' => 'SFTP',
                    'ftp' => 'FTP',
                    'alist' => 'AList',
                    _ => 'WebDAV',
                  }),
                ),
            ],
            selected: _transport,
            onChanged: _onTransportChanged,
          ),
          SizedBox(height: tokens.spacing.card),
          FushiAnimatedSize(
            duration: context.fushiMotion.spatialDefault.duration,
            curve: context.fushiMotion.spatialDefault.curve,
            alignment: Alignment.topCenter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ImportSectionBlock(
                  tone: ImportTone.indigo,
                  icon: FushiIcons.lan,
                  title: t.media_source_network_section_connection,
                  children: _connectionFields(),
                ),
                SizedBox(height: tokens.spacing.gap * 1.5),
                ImportSectionBlock(
                  tone: ImportTone.indigo,
                  icon: FushiIcons.lock,
                  title: t.media_source_network_section_auth,
                  children: <Widget>[
                    FushiTextField(
                      controller: _userController,
                      labelText: t.sync_username,
                      autocorrect: false,
                    ),
                    FushiTextField(
                      controller: _passwordController,
                      labelText: t.sync_password,
                      obscureText: true,
                    ),
                    if (_isSftp)
                      FushiTextField(
                        controller: _keyController,
                        labelText: t.sync_private_key,
                        hintText: '-----BEGIN OPENSSH PRIVATE KEY-----',
                        maxLines: 4,
                        autocorrect: false,
                      ),
                  ],
                ),
                SizedBox(height: tokens.spacing.gap * 1.5),
                ImportSectionBlock(
                  tone: ImportTone.indigo,
                  icon: FushiIcons.folder,
                  title: t.media_source_network_section_location,
                  children: <Widget>[
                    if (!_isWebDav)
                      FushiTextField(
                        controller: _pathController,
                        labelText: _isAList
                            ? t.media_source_alist_folder
                            : t.media_source_network_remote_path,
                        hintText: _isAList ? '/' : '/books',
                        autocorrect: false,
                      ),
                    FushiTextField(
                      controller: _labelController,
                      labelText: t.media_source_network_label_optional,
                    ),
                    if (widget.manga)
                      AdaptiveSettingsSwitchRow(
                        title: t.media_source_manga_index,
                        subtitle: t.media_source_manga_index_hint,
                        value: _indexOnly,
                        onChanged: (bool next) =>
                            setState(() => _indexOnly = next),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      secondaryActions: <Widget>[
        FushiFilledButton.tonalIcon(
          onPressed: _testing ? null : _testConnection,
          icon: _testing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: FushiCircularProgressIndicator(strokeWidth: 2),
                )
              : const FushiIcon(FushiIcons.lan, size: 18),
          label: Text(t.sync_test_connection),
        ),
      ],
      actions: <Widget>[
        FushiSheetAction.cancel(
          child: adaptiveDialogAction(
            context: context,
            onPressed: () => Navigator.pop(context),
            child: Text(t.dialog_cancel),
          ),
        ),
        FushiSheetAction.confirm(
          child: adaptiveDialogAction(
            context: context,
            isDefaultAction: true,
            onPressed: _submit,
            child: Text(t.media_source_add),
          ),
        ),
      ],
    );
  }

  /// 「连接」组：WebDAV 只填集合 URL（含 scheme / host / 端口 / 路径）；AList
  /// 填站点根（账号可空 = 游客）；SFTP / FTP 是主机、端口各一行，FTP 另有 TLS。
  List<Widget> _connectionFields() {
    if (_isWebDav) {
      return <Widget>[
        FushiTextField(
          controller: _urlController,
          labelText: t.sync_webdav_url,
          hintText: 'https://dav.example.com/dav/books',
          keyboardType: TextInputType.url,
          autocorrect: false,
        ),
      ];
    }
    if (_isAList) {
      return <Widget>[
        FushiTextField(
          controller: _urlController,
          labelText: t.media_source_alist_url,
          hintText: 'https://od.example.com',
          helperText: t.media_source_alist_account_hint,
          keyboardType: TextInputType.url,
          autocorrect: false,
        ),
      ];
    }
    return <Widget>[
      FushiTextField(
        controller: _hostController,
        labelText: t.sync_host,
        hintText: _isSftp ? 'ssh.example.com' : 'ftp.example.com',
        keyboardType: TextInputType.url,
        autocorrect: false,
      ),
      FushiTextField(
        controller: _portController,
        labelText: t.sync_port,
        keyboardType: TextInputType.number,
        // 只装几位数字，不需要输入辅助钮。
        showInputAssist: false,
        onChanged: (_) => _portTouched = true,
      ),
      if (!_isSftp)
        AdaptiveSettingsSwitchRow(
          title: t.sync_use_tls,
          value: _useTls,
          onChanged: (bool v) => setState(() => _useTls = v),
        ),
    ];
  }
}
