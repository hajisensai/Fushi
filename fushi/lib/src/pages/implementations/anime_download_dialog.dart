import 'dart:async' show scheduleMicrotask, unawaited;
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/downloads/download_source_method.dart';
import 'package:fushi/src/media/downloads/download_execution_target.dart'
    show DownloadExecutionUnreachable;
import 'package:fushi/src/pages/implementations/download_notice.dart';
import 'package:fushi/src/pages/implementations/bt_site_settings_route.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_core/fushi_core.dart'
    show VideoBookRow, writesSyncKernelTable;
import 'package:fushi/src/media/downloads/download_task_entry.dart';
import 'package:fushi/src/media/downloads/download_task_card.dart';

import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi/src/media/torrent/anime_download_fail_reason.dart';
import 'package:fushi/src/media/torrent/anime_download_matching.dart';
import 'package:fushi/src/media/torrent/anime_download_plan.dart';
import 'package:fushi/src/media/torrent/anime_download_service.dart';
import 'package:fushi/src/media/torrent/anime_download_subscription.dart';
import 'package:fushi_engine/media/torrent/download_timeouts.dart'
    show kDownloadDiscoveryTimeout;
import 'package:fushi/src/media/torrent/download_relocate_service.dart';
import 'package:fushi/src/media/torrent/torrent_pause_control.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_task_display.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/media/video/anilist_failure_notice.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/jimaku_api_key_field.dart';
import 'package:fushi/src/pages/implementations/jimaku_entry_picker.dart';
import 'package:fushi/src/pages/implementations/download_actions.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi/src/pages/implementations/download_backend_setup_dialog.dart';
import 'package:fushi/src/pages/implementations/browse_page.dart';
import 'package:fushi/src/pages/implementations/torrent_detail_dialog.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/pages/implementations/video_download_jobs_panel.dart'
    show showDownloadTaskDeleteConfirm;
import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/header_scroll_split.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 「番剧下载」选种对话框：搜番（AniList）→ 选种（Nyaa）→ 确认字幕（Jimaku）→
/// 推送 qBittorrent + 落盘 [AnimeDownloadPlan]（完成后由常驻服务自动入库挂合集）。
///
/// 分节渐进式（同 [JimakuSubtitleDialog] 的节奏）：三个阶段互斥展示（搜番结果 /
/// 种子列表 / 确认推送），底部常驻「下载任务」折叠区列出既有计划。所有网络操作
/// 容错降级为空结果 + 节内提示，不崩对话框。
/// 集号输入框该有多宽：**按 label 的真实测量宽度算出**，而不是写死像素。
///
/// BUG-1184：这里先后写死过 72 和 96——`96` 那一版的注释就写着「72 在界面缩放 >1
/// 时装不下 label」，也就是上一次的修法是在同一个错误里换一个更大的数字。可 label
/// 本身是会变的：中文「集数（可选）」是 6 个全角字，英文 `Episode (optional)` 更长，
/// 再乘上界面缩放与系统字号，96 照样装不下——用户截图里它就被裁成了「集数···」。
/// 而且这跟屏幕宽窄无关，**任何窗口宽度下都裁**。
///
/// 所以宽度必须由 label 决定，而不是反过来指望 label 挤进某个常数：用 [TextPainter]
/// 量出它在当前语言/字号/文字缩放下的实际宽度，再加上 [InputDecoration] 的水平内
/// 边距和集号本身要占的输入宽度。
///
/// [rowWidth] 是整行的可用宽度。上限取它的四成——这个框右边还有搜索按钮、左边是
/// 会被挤压的搜索词输入框，某些语言的超长译文不该把搜索词框挤没。上限同样不写死
/// 像素：宽屏上四成足够放下任何译文，窄屏上才真正起到保护作用。
///
/// [rowWidth] 故意做成必填、且不提供「取不到就退回某个保守常数」的默认值——与
/// [fushiAppBarActionsBudget] 的 `barWidth` 同一口径：有默认值就等于给这个
/// bug 留了一条随时能走回去的路，而这个 bug 的历史恰恰是「换一个更大的常数」。
/// 调用点把这一行包进 [LayoutBuilder] 后传 `constraints.maxWidth` 即可。
///
/// [rowWidth] 非有限（`double.infinity`，Row 在无界约束下就是这个值）时**不设上
/// 限**，而不是退回一个像素常数：上限的唯一职责是「别把同一行的邻居挤没」，而无界
/// 行里根本不存在会被挤没的邻居——此时 label 多长就多宽，反倒是唯一不会裁字的解。
double jimakuEpisodeFieldWidth(
  BuildContext context,
  String label, {
  required double rowWidth,
}) {
  // label 未浮起时按 bodyLarge 渲染（浮起后缩到 75%），按较大的那个量才安全。
  final TextStyle labelStyle =
      Theme.of(context).textTheme.bodyLarge ?? context.fushiType.bodyLarge;
  final TextPainter painter = TextPainter(
    text: TextSpan(text: label, style: labelStyle),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final double labelWidth = painter.width;
  painter.dispose();
  final double cap = (rowWidth.isFinite && rowWidth > 0)
      ? math.max(96.0, rowWidth * 0.4)
      : double.infinity;
  return (labelWidth + kJimakuEpisodeFieldChrome).clamp(96.0, cap);
}

/// [jimakuEpisodeFieldWidth] 里 label 之外要占掉的宽度：`isDense` 的
/// [InputDecoration] 左右内边距各 12，再给集号本身留出约三位数字。
const double kJimakuEpisodeFieldChrome = 24 + 28;

/// 选种结果排序键（一律降序：多的/大的/新的在前）。
enum TorrentSortKey { seeders, size, date }

/// 选种结果排序比较器（一律降序；size/date 缺失值沉底）。纯函数，便于单测。
int compareNyaaTorrents(TorrentSortKey key, NyaaTorrent a, NyaaTorrent b) {
  switch (key) {
    case TorrentSortKey.seeders:
      return b.seeders.compareTo(a.seeders);
    case TorrentSortKey.size:
      return (b.sizeBytes ?? -1).compareTo(a.sizeBytes ?? -1);
    case TorrentSortKey.date:
      final DateTime aDate =
          a.pubDate ?? DateTime.fromMillisecondsSinceEpoch(0);
      final DateTime bDate =
          b.pubDate ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
  }
}

/// 「复制下载链接」给出的链接（拍板台 cxBASRELn9：交给外部离线下载 / 其他客户端）。
///
/// 有合法 infoHash 时给磁力链接（[NyaaTorrent.magnet]，与推送路径交给后端的是
/// 同一串），离线下载服务普遍只认磁力；RSS 缺 / 坏 infoHash 时 magnet 会是
/// `btih:` 空值的废串，此时退回站点的 `.torrent` 地址；两者都没有返回 null
/// （不出复制入口）。纯函数，便于单测。
String? torrentCopyableLink(NyaaTorrent torrent) {
  final String hash = torrent.infoHash.trim();
  if (RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(hash)) return torrent.magnet;
  final String url = torrent.torrentUrl.trim();
  return url.isEmpty ? null : url;
}

/// 手动字幕搜索框的标题候选（罗马字优先 → 日文原名 → 英文；去空、去重，保序）。
/// 首项是默认预填（与 Nyaa 查询词同口径），其余供输入框下拉切换。纯函数。
List<String> animeTitleOptions(AniListMedia media) {
  final List<String> out = <String>[];
  for (final String? title in <String?>[
    media.romaji,
    media.native,
    media.english,
  ]) {
    final String q = title?.trim() ?? '';
    if (q.isNotEmpty && !out.contains(q)) out.add(q);
  }
  return out;
}

class _TorrentSearchSnapshot {
  const _TorrentSearchSnapshot({
    required this.generation,
    required this.query,
    required this.category,
    required this.trustedOnly,
  });

  final int generation;
  final String query;
  final String category;
  final bool trustedOnly;
}

/// Preserve legacy ownership while supplying comparable task metadata.
DownloadTaskEntry animeDownloadTaskEntry({
  required AnimeDownloadPlan plan,
  required WidgetBuilder builder,
  double? progress,
  DownloadTaskStats? stats,
  DownloadTaskActions actions = DownloadTaskActions.none,
}) {
  final DownloadTaskKind kind = switch (plan.contentKind) {
    AnimeDownloadPlan.kindGame => DownloadTaskKind.game,
    AnimeDownloadPlan.kindBook => DownloadTaskKind.novel,
    AnimeDownloadPlan.kindAudiobook => DownloadTaskKind.audiobook,
    _ => DownloadTaskKind.video,
  };
  final TorrentPhase? observed = stats?.phase;
  final DownloadTaskStatus status = switch (plan.status) {
    AnimeDownloadPlan.statusImported => DownloadTaskStatus.completed,
    AnimeDownloadPlan.statusFailed => DownloadTaskStatus.attention,
    _ => switch (observed) {
      TorrentPhase.paused => DownloadTaskStatus.paused,
      TorrentPhase.queued => DownloadTaskStatus.queued,
      TorrentPhase.error => DownloadTaskStatus.attention,
      _ => DownloadTaskStatus.active,
    },
  };
  final String? collectionKey = plan.collectionId != null
      ? 'collection:${plan.collectionId}'
      : plan.anilistId != null
      ? 'series:anilist:${plan.anilistId}'
      : null;
  return DownloadTaskEntry(
    id: 'legacy-plan:${plan.id.trim().toLowerCase()}',
    title: plan.seriesTitle.isEmpty ? plan.torrentTitle : plan.seriesTitle,
    kind: kind,
    status: status,
    createdAt: plan.createdAtMs,
    progress: plan.status == AnimeDownloadPlan.statusImported ? 1 : progress,
    collectionKey: collectionKey,
    collectionTitle: collectionKey == null ? null : plan.seriesTitle,
    subtitle: animeDownloadPlanSubtitle(plan),
    searchTerms: <String>[plan.torrentTitle, plan.qbCategory],
    // 观测值与视频任务同口径投影进 Entry：做种位喂「做种」筛选，速率喂下载中心
    // 顶部合计速度——此前只拿 stats 算状态，合计里 legacy 行恒按 0 计（反馈
    // D8YKoitTvM）。
    seeding: observed == TorrentPhase.seeding,
    downRateBps: stats?.downRateBps,
    upRateBps: stats?.upRateBps,
    // 旧番剧计划唯一记着的作品身份是 AniList id：有它就能被「定位到这部番」精确
    // 命中，不必退回标题兜底。
    workIdentity: DownloadTaskWorkIdentity.maybe(
      'anilist',
      plan.anilistId?.toString(),
    ),
    actions: actions,
    builder: builder,
  );
}

/// 旧番剧计划卡片的副行：种子标题与作品名不同时才列（任务卡与侧栏速览同一句）。
String? animeDownloadPlanSubtitle(AnimeDownloadPlan plan) =>
    plan.torrentTitle == plan.seriesTitle ? null : plan.torrentTitle;

/// 页外（侧栏下载速览）用的旧番剧计划快照：与下载页同一份计划表（新的在上）与
/// 同一份映射 [animeDownloadTaskEntry]，进度 / 观测值取服务此刻的值。速览只读
/// 条目的展示字段：不挂动作，卡片 builder 也不会被调用。
Future<List<DownloadTaskEntry>> animeDownloadTaskSnapshot(
  AppModel appModel,
) async {
  final AnimeDownloadPlanStore? store = appModel.animeDownloadPlanStore;
  if (store == null) return const <DownloadTaskEntry>[];
  final List<AnimeDownloadPlan> plans = await store.loadAll();
  final AnimeDownloadService? service = appModel.animeDownloadService;
  final Map<String, double> progress =
      service?.downloadProgress.value ?? const <String, double>{};
  final Map<String, DownloadTaskStats> stats =
      service?.downloadStats.value ?? const <String, DownloadTaskStats>{};
  return <DownloadTaskEntry>[
    for (final AnimeDownloadPlan plan in plans.reversed)
      animeDownloadTaskEntry(
        plan: plan,
        progress: progress[plan.id],
        stats: stats[plan.id],
        builder: _summaryOnlyTaskCard,
      ),
  ];
}

Widget _summaryOnlyTaskCard(BuildContext _) => const SizedBox.shrink();

/// 合集名 / 关系边标题常带刮削附加的年份后缀（`FX戦士くるみちゃん (2026)`），
/// AniList 搜索对整串字面匹配，带了后缀就 0 条（反馈 4Np5-EyJgE）。预填搜番词
/// 前剥掉尾部的 `(YYYY)` / `（YYYY）` / `[YYYY]`；剥完为空则保持原样。
String animeSearchSeedQuery(String raw) {
  final String trimmed = raw.trim();
  final String stripped = trimmed
      .replaceFirst(RegExp(r'\s*[(（\[]\s*(?:19|20)\d{2}\s*[)）\]]\s*$'), '')
      .trim();
  return stripped.isEmpty ? trimmed : stripped;
}

/// 打开番剧下载（M3E 入口）：窄屏（< 600）出上两角 28 的底部弹层，宽屏出居中
/// 浮动面板（圆角 28 + 图标徽标），Apple 设计系统出 iOS / macOS sheet——形态
/// 全部由共享的 [adaptiveModalSheet] 决定，本函数只装配内容。
Future<void> showAnimeDownloadDialog(
  BuildContext context, {
  bool showTasks = true,
  VoidCallback? onOpenSettings,
  String? initialSearchQuery,
  AniListMedia? initialMedia,
  int? initialEpisode,
}) {
  return adaptiveModalSheet<void>(
    context: context,
    builder: (BuildContext context) => AnimeDownloadDialog(
      sheet: true,
      showTasks: showTasks,
      onOpenSettings: onOpenSettings,
      initialSearchQuery: initialSearchQuery,
      initialMedia: initialMedia,
      initialEpisode: initialEpisode,
    ),
  );
}

/// 选种结果的包形态筛选。
enum _TorrentPackScope { all, batch, single }

class AnimeDownloadDialog extends ConsumerStatefulWidget {
  const AnimeDownloadDialog({
    super.key,
    this.embedded = false,
    this.showTasks = true,
    this.tasksOnly = false,
    this.tasksBuilder,
    this.onTaskPresenceChanged,
    this.onOpenSettings,
    this.initialSearchQuery,
    this.initialMedia,
    this.initialEpisode,
    this.sheet = false,
    @visibleForTesting this.debugInitialMedia,
    @visibleForTesting this.debugInitialTorrent,
    @visibleForTesting this.debugNyaaMinRequestInterval,
  });

  /// 内联模式：直接铺在「下载」页里（无对话框外框、无标题栏、无取消按钮），
  /// 用户要求番剧下载直接摊在页面上而非弹窗按钮。默认 false = 独立对话框。
  final bool embedded;

  /// Whether the compact task section is shown under the discovery flow.
  final bool showTasks;

  /// Renders only the full-height task list for the Downloads page task tab.
  final bool tasksOnly;

  /// Lets the Downloads page combine all sources before sorting/grouping.
  final DownloadTasksBuilder? tasksBuilder;

  /// 旧版番剧计划是否有记录。下载中心据此只在确有旧任务时为兼容列表分配高度，
  /// 避免它的空态与新版持久任务同时出现并遮住半屏。
  final ValueChanged<bool>? onTaskPresenceChanged;

  /// 「后端未配置」横幅上「去设置」的落点：embedded 下由下载页传入
  /// （切到页内设置面板）；null（独立对话框，如视频页入口）则 push 下载设置页。
  final VoidCallback? onOpenSettings;

  /// 初始搜番词（TODO-2485/2484 UI）：非空时预填搜索框并自动发起一次 AniList
  /// 搜索（合集详情页「去下载」等入口预填标题直达）。null = 既有入口行为零变化。
  final String? initialSearchQuery;

  /// 初始即选中的番（TODO-2485）：合集已绑定 anilistId 时由详情页本地合成
  /// （id + 合集名，零网络）直达选种段——与 [debugInitialMedia] 不同，本参数走
  /// **真实** [_selectMedia] 路径（预填查询词 + 并行拉 Nyaa/Jimaku）。
  final AniListMedia? initialMedia;

  /// 与 [initialMedia] 联用的预填集号：写进 Jimaku 集号框（字幕按集过滤）。
  /// null = 不过滤（整季）。
  final int? initialEpisode;

  /// 仅测试：初始即选中的番（跳过 AniList 网络搜索直达选种/确认阶段）。
  final AniListMedia? debugInitialMedia;

  /// 仅测试：初始即选中的种子（与 [debugInitialMedia] 联用直达确认推送阶段）。
  final NyaaTorrent? debugInitialTorrent;

  /// 仅测试：覆盖 Nyaa 同 host 请求节流间隔（null = 生产默认
  /// [kNyaaMinRequestInterval]）。节流按**真实时钟**记在进程级静态表里，
  /// widget 测试的 fake-async 只推进假时间：同一进程里连跑的多条搜索用例会把
  /// 预约时刻越排越远，等待超出骨架闪光的有界动画后 `pumpAndSettle` 提前收敛，
  /// 断言读到的还是加载态。测试注入 [Duration.zero] 与其它 Nyaa 测试同口径。
  final Duration? debugNyaaMinRequestInterval;

  /// 由 [showAnimeDownloadDialog] 经 [adaptiveModalSheet] 打开：只出 M3E 弹层
  /// 外壳（窄屏底部弹层 / 宽屏浮动面板由弹层路由给），不再自套对话框外框。
  /// false = 经 showAppDialog 打开的居中对话框（[FushiDialogFrame]）。
  final bool sheet;

  @override
  ConsumerState<AnimeDownloadDialog> createState() =>
      _AnimeDownloadDialogState();
}

class _AnimeDownloadDialogState extends ConsumerState<AnimeDownloadDialog>
    with FushiPagePlaceholders<AnimeDownloadDialog> {
  final TextEditingController _animeQueryCtrl = TextEditingController();
  final TextEditingController _nyaaQueryCtrl = TextEditingController();
  late final TextEditingController _jimakuKeyCtrl;

  /// 字幕手动搜索：搜索词（选番后预填自动推导标题，可编辑）+ 可选集号，
  /// 供自动搜不到时手改重搜 Jimaku（BUG-896 后续：加手动入口）。
  final TextEditingController _jimakuQueryCtrl = TextEditingController();
  final TextEditingController _jimakuEpisodeCtrl = TextEditingController();

  // ---- 通用下载（粘贴磁力：书/视频/任意）----
  final TextEditingController _magnetCtrl = TextEditingController();
  String _genericKind = AnimeDownloadPlan.kindAuto;
  bool _pushingGeneric = false;

  /// Jimaku key 为空时显示输入行（`onChanged` 直接落偏好）。
  bool _showJimakuKeyField = false;

  /// 最近一次真正发起字幕搜索时的输入框条件（见 [_currentJimakuSearchInput]）。
  /// 与当前输入框不一致 = 用户改了番剧名/集号但还没搜，搜索按钮据此强调。
  String _appliedJimakuSearch = '';

  // ---- 阶段 1：搜番（AniList）----
  bool _searchingAnime = false;
  bool _searchedAnime = false;

  /// 搜番失败/超时（区分「搜索出错」与「真没结果」，避免超时也显示「无结果」）。
  bool _animeSearchError = false;

  /// 搜番失败的真实错误串（异常 toString），错误态原样展示帮助定位网络问题。
  String? _animeSearchErrorDetail;

  /// 搜番失败的类别：决定说哪句话，也决定要不要提代理（见 [_buildErrorRetry]）。
  AniListFailureKind? _animeSearchErrorKind;
  List<AniListMedia> _animeMatches = const <AniListMedia>[];
  AniListMedia? _selectedMedia;

  // ---- 阶段 2：选种（Nyaa）+ 字幕索引（Jimaku）----
  bool _loadingTorrents = false;
  bool _torrentsLoaded = false;

  /// 选种搜索失败/超时（区分出错与真无种子）。
  bool _torrentsError = false;

  /// 选种搜索失败的真实错误串（异常 toString，如 HandshakeException / 超时），
  /// 错误态原样展示：站点被墙 / 代理未配时用户能看出是自己网络的问题。
  String? _torrentsErrorDetail;

  /// 用户没有能搜动画的 BT 站：不发请求，结果区显示去添加 BT 站的引导。
  bool _btSiteMissing = false;
  List<NyaaTorrent> _torrents = const <NyaaTorrent>[];
  int _torrentRequestGeneration = 0;
  NyaaClient? _activeNyaaClient;
  _TorrentSearchSnapshot? _appliedTorrentSearch;
  String _category = '1_0';
  bool _trustedOnly = false;

  /// 「下载本集」入口带进来的集号：结果只留该集的单集发布 + 覆盖它的合集（默认开，
  /// 点芯片可关）。null = 作品级入口，不按集过滤。
  int? _episodeScope;

  /// 结果的包形态筛选（展示层过滤，不重新请求）：全部 / 仅合集 / 仅单集。
  _TorrentPackScope _packScope = _TorrentPackScope.all;
  TorrentSortKey _torrentSort = TorrentSortKey.seeders;
  List<JimakuEntry> _jimakuEntries = const <JimakuEntry>[];
  JimakuEntry? _selectedJimakuEntry;

  /// 用户在 [JimakuEntryPicker] 里**手动**选中过的条目 id（自动选首条不写这里）。
  ///
  /// 「用户手选过」= 他不认可自动选的那条。重搜（换番剧名/改集号）后必须优先沿用
  /// 它，而不是无条件重置成 `entries.first` 把用户的选择静默冲掉。按 id 匹配而非
  /// 下标——重搜的结果集顺序和长度都会变，下标是错的身份。换番（[_selectMedia]）
  /// 才清空：那是另一部番，旧手选没有意义。
  int? _userPickedJimakuEntryId;
  List<JimakuFile> _jimakuFiles = const <JimakuFile>[];
  String? _jimakuPreferredLanguage;
  int? _jimakuSearchEpisode;
  JimakuEpisodeIndex _jimakuIndex = JimakuEpisodeIndex.fromFiles(
    const <JimakuFile>[],
  );
  bool _jimakuLoaded = false;

  /// Jimaku 字幕搜索状态（区分：搜索中 / 缺 API key / 出错 / 已搜到/无），
  /// 避免「没搜就说无字幕」。
  bool _jimakuLoading = false;
  bool _jimakuNoKey = false;
  bool _jimakuError = false;

  // ---- 阶段 3：确认推送 ----
  NyaaTorrent? _selectedTorrent;
  List<(int?, JimakuFile)> _chosenSubs = const <(int?, JimakuFile)>[];
  bool _includeSubs = true;
  bool _pushing = false;

  // ---- 下载任务折叠区 ----
  List<AnimeDownloadPlan> _plans = const <AnimeDownloadPlan>[];
  AnimeDownloadPlanStore? _observedPlanStore;
  int _planLoadGeneration = 0;

  void _onPlanStoreChanged() => unawaited(_reloadPlans());

  @override
  void initState() {
    super.initState();
    final AppModel appModel = ref.read(appProvider);
    _jimakuKeyCtrl = TextEditingController(text: appModel.jimakuApiKey);
    _showJimakuKeyField = appModel.jimakuApiKey.trim().isEmpty;
    // 语言预选沿用设置页的默认字幕语言（此前恒为「全部」，与字幕对话框的语言记忆
    // 各行其是）。用户在本对话框里改选仍只影响本次。
    _jimakuPreferredLanguage = appModel.jimakuDefaultLanguageOrNull;
    // 仅测试：直达指定阶段（绕开 AniList/Nyaa 网络搜索）。
    final AniListMedia? debugMedia = widget.debugInitialMedia;
    if (debugMedia != null) {
      _selectedMedia = debugMedia;
      // 与真实点选路径同口径预填查询词（罗马字），测试直达时行为一致。
      _prefillQueriesFor(debugMedia);
      final NyaaTorrent? debugTorrent = widget.debugInitialTorrent;
      if (debugTorrent != null) {
        _selectedTorrent = debugTorrent;
        _chosenSubs = _chooseSubsFor(debugTorrent);
      }
    }
    // 初始上下文（合集详情页入口，TODO-2485）。二选一：有 initialMedia（合集已
    // 绑 anilistId）→ post-frame 走真实 _selectMedia 直达选种段；否则有初始搜番
    // 词 → 预填并自动搜一次。都 post-frame：两条路径里的 setState 不能在
    // initState 同步触发。
    final AniListMedia? seedMedia = widget.initialMedia;
    final String? seedQuery = widget.initialSearchQuery?.trim();
    if (_selectedMedia == null && seedMedia != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(
            _selectMedia(seedMedia, presetEpisode: widget.initialEpisode),
          );
        }
      });
    } else if (_selectedMedia == null &&
        seedQuery != null &&
        seedQuery.isNotEmpty) {
      _animeQueryCtrl.text = animeSearchSeedQuery(seedQuery);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_searchAnime());
      });
    }
    _observedPlanStore = appModel.animeDownloadPlanStore;
    _observedPlanStore?.revision.addListener(_onPlanStoreChanged);
    unawaited(_reloadPlans());
  }

  @override
  void dispose() {
    _planLoadGeneration++;
    _observedPlanStore?.revision.removeListener(_onPlanStoreChanged);
    _torrentRequestGeneration++;
    _activeNyaaClient?.close();
    _activeNyaaClient = null;
    _animeQueryCtrl.dispose();
    _nyaaQueryCtrl.dispose();
    _jimakuKeyCtrl.dispose();
    _jimakuQueryCtrl.dispose();
    _jimakuEpisodeCtrl.dispose();
    _magnetCtrl.dispose();
    super.dispose();
  }

  /// 下载后端是否就绪（推送按钮禁用条件；浏览选种不禁）。默认（auto）在桌面
  /// 走内置引擎、开箱即用；只有显式外接 qb 且没填地址才算未就绪。
  bool get _backendReady => torrentBackendReady(ref.read(appProvider));

  /// 通用磁链一栏在「下载执行设备」指到互联 host 时不需要本机后端
  /// （`pushGenericMagnet` 会整条交给 host）；番剧计划推送仍只走本机——它的
  /// 字幕意图 / 暂停 / 计划追踪都绑在本机后端上。
  bool get _genericPushEnabled =>
      _backendReady ||
      ref.read(appProvider).prefsRepo.downloadExecutionHostUrl.isNotEmpty;

  /// 后端未就绪（推送禁用 + 提示横幅）。
  bool get _qbMissing => !_backendReady;

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(message)));
  }

  /// 把种子的下载链接（见 [torrentCopyableLink]）放进剪贴板。
  ///
  /// 不过 P2P 首用说明（[confirmP2pDownloadNotice]）：那份说明讲的是「本 app
  /// 加入 swarm 收发数据会暴露 IP / 上传」，复制只是把一串文本交给用户，app
  /// 自己不连任何 peer；用户拿去哪个客户端用，由那个客户端负责提示。
  Future<void> _copyTorrentLink(String link) async {
    await Clipboard.setData(ClipboardData(text: link));
    FushiToast.show(
      msg: t.copied_to_clipboard,
      severity: ToastSeverity.success,
    );
  }

  /// 复制下载链接按钮；拿不到链接时返回 null（不画禁用钮占位）。
  Widget? _copyTorrentLinkButton(NyaaTorrent torrent, {Key? key}) {
    final String? link = torrentCopyableLink(torrent);
    if (link == null) return null;
    return FushiIconButtonControl(
      key: key,
      tooltip: t.anime_download_copy_link,
      icon: const FushiIcon(FushiIcons.copy, size: 20),
      onPressed: () => unawaited(_copyTorrentLink(link)),
    );
  }

  // ---------------------------------------------------------------- 阶段 1

  Future<void> _searchAnime() async {
    final String query = _animeQueryCtrl.text.trim();
    if (query.isEmpty || _searchingAnime) return;
    setState(() {
      _searchingAnime = true;
      _searchedAnime = false;
      _animeSearchError = false;
      _animeSearchErrorDetail = null;
      _animeSearchErrorKind = null;
      _animeMatches = const <AniListMedia>[];
    });
    AniListClient? anilist;
    try {
      anilist = AniListClient(
        client: await ref.read(appProvider).createDownloadHttpClient(),
      );
      final AniListSearchOutcome outcome = await anilist
          .searchAnime(query)
          .timeout(kDownloadDiscoveryTimeout);
      if (!mounted) return;
      // BUG-1782：非 200（含 429 限流）此前被 searchAnime 内部吞成空列表，走不到下面的
      // catch，于是限流被显示成「无结果」。现在如实并入既有失败态，用户拿到重试 + 原因。
      if (outcome.degraded) {
        setState(() {
          _animeSearchError = true;
          _animeSearchErrorDetail = outcome.failure;
          _animeSearchErrorKind = outcome.kind;
        });
        return;
      }
      setState(() {
        _animeMatches = outcome.media;
        _searchedAnime = true;
      });
    } catch (error) {
      // 超时/网络错误：标记失败态（区分「无结果」），UI 给重试 + 真实错误串。
      if (mounted) {
        setState(() {
          _animeSearchError = true;
          _animeSearchErrorDetail = error.toString();
          _animeSearchErrorKind = classifyAniListError(error);
        });
      }
    } finally {
      anilist?.close();
      if (mounted) setState(() => _searchingAnime = false);
    }
  }

  /// 选番后的查询词预填：Nyaa 查询词与手动字幕搜索框都预填罗马字（Jimaku
  /// 条目名多为罗马字，同口径），集号清空；其余标题（日文原名/英文名）在
  /// 输入框下拉里可选，用户可改词/填集号重搜。
  void _prefillQueriesFor(AniListMedia media) {
    final String query = (media.romaji?.trim().isNotEmpty ?? false)
        ? media.romaji!.trim()
        : media.displayTitle;
    _nyaaQueryCtrl.text = query;
    final List<String> titleOptions = _titleOptions(media);
    _jimakuQueryCtrl.text = titleOptions.isNotEmpty
        ? titleOptions.first
        : media.displayTitle;
    _jimakuEpisodeCtrl.clear();
    // 预填即将由选番自动搜使用，视作「已应用」，搜索按钮不该一进来就报待生效。
    _appliedJimakuSearch = _currentJimakuSearchInput();
  }

  /// 输入框当前的字幕搜索条件（查询词 + 集号）。与 [_appliedJimakuSearch] 比对，
  /// 得出「输入框改了但还没搜」。
  String _currentJimakuSearchInput() =>
      '${_jimakuQueryCtrl.text.trim()}|${_jimakuEpisodeCtrl.text.trim()}';

  /// 点选某番：进入选种阶段，并行拉 Nyaa 种子与 Jimaku 字幕索引。
  /// Jimaku 空结果/无 key 不阻塞选种，只是徽标显示无字幕。
  Future<void> _selectMedia(AniListMedia media, {int? presetEpisode}) async {
    _prefillQueriesFor(media);
    // 预填集号（「下载本集」/「补齐缺集」入口）：写进 Jimaku 集号框（按集过滤
    // 字幕），并视作已应用——预填即将被本次自动搜索使用。
    if (presetEpisode != null) {
      _jimakuEpisodeCtrl.text = '$presetEpisode';
      _appliedJimakuSearch = _currentJimakuSearchInput();
    }
    setState(() {
      _episodeScope = presetEpisode;
      _packScope = _TorrentPackScope.all;
      _selectedMedia = media;
      _selectedTorrent = null;
      _chosenSubs = const <(int?, JimakuFile)>[];
      _torrents = const <NyaaTorrent>[];
      _torrentsLoaded = false;
      _jimakuEntries = const <JimakuEntry>[];
      _selectedJimakuEntry = null;
      // 换番：旧番的手选条目对新番没有意义，清掉。
      _userPickedJimakuEntryId = null;
      _jimakuFiles = const <JimakuFile>[];
      _jimakuPreferredLanguage = null;
      _jimakuSearchEpisode = null;
      _jimakuIndex = JimakuEpisodeIndex.fromFiles(const <JimakuFile>[]);
      _jimakuLoaded = false;
    });
    await Future.wait(<Future<void>>[_fetchTorrents(), _fetchJimaku(media)]);
  }

  /// 返回搜番阶段（换番）。
  void _clearSelectedMedia() {
    setState(() {
      _selectedMedia = null;
      _selectedTorrent = null;
      _torrents = const <NyaaTorrent>[];
      _torrentsLoaded = false;
    });
  }

  // ---------------------------------------------------------------- 阶段 2

  /// 按当前查询词/分类/Trusted 过滤搜 Nyaa，结果按 [_torrentSort] 降序。
  Future<void> _fetchTorrents() async {
    final String query = _nyaaQueryCtrl.text.trim();
    if (query.isEmpty) return;
    final BtSiteConfig? site = _animeSite;
    if (site == null) {
      ++_torrentRequestGeneration;
      _activeNyaaClient?.close();
      _activeNyaaClient = null;
      setState(() {
        _btSiteMissing = true;
        _loadingTorrents = false;
        _torrentsLoaded = false;
        _torrentsError = false;
        _torrentsErrorDetail = null;
      });
      return;
    }
    final _TorrentSearchSnapshot request = _TorrentSearchSnapshot(
      generation: ++_torrentRequestGeneration,
      query: query,
      category: _requestCategory(site),
      trustedOnly: _trustedOnly,
    );
    _activeNyaaClient?.close();
    _activeNyaaClient = null;
    setState(() {
      _btSiteMissing = false;
      _loadingTorrents = true;
      _torrentsLoaded = false;
      _torrentsError = false;
      _torrentsErrorDetail = null;
    });
    NyaaClient? nyaa;
    try {
      nyaa = NyaaClient(
        baseUrl: site.baseUrl.toString(),
        client: await ref.read(appProvider).createDownloadHttpClient(),
        minRequestInterval:
            widget.debugNyaaMinRequestInterval ?? kNyaaMinRequestInterval,
      );
      if (!mounted || request.generation != _torrentRequestGeneration) {
        return;
      }
      _activeNyaaClient = nyaa;
      final List<NyaaTorrent> results = await nyaa
          .search(
            request.query,
            category: request.category,
            filter: request.trustedOnly ? '2' : '0',
          )
          .timeout(kDownloadDiscoveryTimeout);
      final List<NyaaTorrent> sorted = List<NyaaTorrent>.of(results)
        ..sort(_compareTorrents);
      if (!mounted || request.generation != _torrentRequestGeneration) return;
      setState(() {
        _torrents = sorted;
        _torrentsLoaded = true;
        _appliedTorrentSearch = request;
      });
    } catch (error) {
      if (mounted && request.generation == _torrentRequestGeneration) {
        setState(() {
          _torrentsError = true;
          _torrentsErrorDetail = error.toString();
        });
      }
    } finally {
      nyaa?.close();
      if (identical(_activeNyaaClient, nyaa)) _activeNyaaClient = null;
      if (mounted && request.generation == _torrentRequestGeneration) {
        setState(() => _loadingTorrents = false);
      }
    }
  }

  /// 展示层过滤后的结果：先按包形态（合集 / 单集），再按「本集」集号。
  /// 合集只要集号区间覆盖该集就留；解析不出集号的单集发布保守保留，免得误杀。
  List<NyaaTorrent> get _visibleTorrents {
    final int? episode = _episodeScope;
    if (_packScope == _TorrentPackScope.all && episode == null) {
      return _torrents;
    }
    return <NyaaTorrent>[
      for (final NyaaTorrent torrent in _torrents)
        if (_packScope != _TorrentPackScope.batch || torrent.isBatch)
          if (_packScope != _TorrentPackScope.single || !torrent.isBatch)
            if (episode == null || _torrentCoversEpisode(torrent, episode))
              torrent,
    ];
  }

  bool _torrentCoversEpisode(NyaaTorrent torrent, int episode) {
    final (int, int)? range = torrent.episodeRange;
    if (range != null) return range.$1 <= episode && episode <= range.$2;
    if (torrent.isBatch) return true;
    final int? own = torrent.episode;
    return own == null || own == episode;
  }

  int _compareTorrents(NyaaTorrent a, NyaaTorrent b) =>
      compareNyaaTorrents(_torrentSort, a, b);

  String _torrentSortLabel(TorrentSortKey key) {
    switch (key) {
      case TorrentSortKey.seeders:
        return t.anime_download_sort_seeders;
      case TorrentSortKey.size:
        return t.anime_download_sort_size;
      case TorrentSortKey.date:
        return t.anime_download_sort_date;
    }
  }

  /// 切换排序键：就地重排已加载结果，不重新请求。
  void _selectTorrentSort(TorrentSortKey key) {
    if (_torrentSort == key) return;
    setState(() {
      _torrentSort = key;
      _torrents = List<NyaaTorrent>.of(_torrents)..sort(_compareTorrents);
    });
  }

  /// 自动拉 Jimaku 字幕索引（选番时）：先按 AniList id 搜、空则回退标题文本搜。
  /// 集号框非空（「下载本集」/「补齐缺集」经 [_selectMedia] 的 presetEpisode
  /// 预填）则按集过滤；常规选番路径 [_prefillQueriesFor] 刚清空过它 → null =
  /// 旧行为不过滤，零变化。
  Future<void> _fetchJimaku(AniListMedia media) async {
    await _runJimakuSearch(
      anilistId: media.id,
      queries: _jimakuFallbackQueries(media),
      episode: _parseEpisodeInput(_jimakuEpisodeCtrl.text),
    );
  }

  /// 手动重搜 Jimaku 字幕：用输入框里的搜索词 + 可选集号，**纯文本搜**（不挂 AniList id，
  /// 绕开「条目未挂 id」限制，让用户改词直达）。搜完若已选种子则同步刷新其字幕命中。
  Future<void> _searchJimakuManual() async {
    final String query = _jimakuQueryCtrl.text.trim();
    if (query.isEmpty || _jimakuLoading) return;
    setState(() => _appliedJimakuSearch = _currentJimakuSearchInput());
    await _runJimakuSearch(
      anilistId: null,
      queries: <String>[query],
      episode: _parseEpisodeInput(_jimakuEpisodeCtrl.text),
    );
  }

  /// Jimaku 搜索核心（自动/手动共用）：searchEntries（先 id 后文本回退）→
  /// 显式保留全部条目供用户选择，默认加载首条 →
  /// listFiles（可按集号过滤）→ 按集索引落 [_jimakuIndex]；已选种子则重算 [_chosenSubs]。
  /// 无 key / 无条目 / 网络失败 → 空索引（徽标显示无字幕），不阻塞选种。用选番 id 做竞态
  /// 守卫：用户换番后旧结果不落到新番上。
  Future<void> _runJimakuSearch({
    required int? anilistId,
    required List<String> queries,
    int? episode,
  }) async {
    final AniListMedia? media = _selectedMedia;
    if (media == null) return;
    final int guardId = media.id;
    final String apiKey = ref.read(appProvider).jimakuApiKey.trim();
    setState(() {
      _jimakuLoading = true;
      _jimakuLoaded = false;
      _jimakuError = false;
      _jimakuNoKey = apiKey.isEmpty;
      _jimakuEntries = const <JimakuEntry>[];
      _selectedJimakuEntry = null;
      _jimakuFiles = const <JimakuFile>[];
      _jimakuIndex = JimakuEpisodeIndex.fromFiles(const <JimakuFile>[]);
      _chosenSubs = const <(int?, JimakuFile)>[];
    });
    // 无 key：不搜（无从搜），提示填 key，不当「无字幕」。
    if (apiKey.isEmpty) {
      if (mounted) {
        setState(() {
          _jimakuLoading = false;
          _jimakuLoaded = true;
        });
      }
      return;
    }
    JimakuClient? jimaku;
    try {
      jimaku = JimakuClient(
        apiKey: apiKey,
        client: await ref.read(appProvider).createDownloadHttpClient(),
      );
      // AniList id 挂靠命中最准，但 Jimaku 大量条目未挂 id（冷门/YouTube 转录番等）——
      // 空结果必须回退按文本搜，否则「其实有字幕」会被误报成「无字幕」（BUG-896）。
      // 回退逻辑收敛在 JimakuClient.searchEntries（与字幕对话框同源）。
      final List<JimakuEntry> entries = await jimaku
          .searchEntries(anilistId: anilistId, queryFallbacks: queries)
          .timeout(kDownloadDiscoveryTimeout);
      // 用户手选过某条目 → 他不认可自动选的那条。新结果里还有它就沿用（按 id
      // 匹配，不是按下标——重搜的结果集顺序/长度都会变），只有它彻底不在新结果里
      // 才回退首条。此前无条件重置成 `entries.first`，换个番剧名重搜就把用户的
      // 手选静默冲掉。必须在 listFiles 之前定下目标，否则拉的是首条的文件。
      final JimakuEntry? target = _resolveJimakuEntryFor(
        entries,
        torrent: _selectedTorrent,
      );
      final List<JimakuFile> files = target == null
          ? const <JimakuFile>[]
          : await jimaku
                .listFiles(target.id, episode: episode)
                .timeout(kDownloadDiscoveryTimeout);
      // 用户可能已换番：结果只落到仍选中的那个番上。
      if (!mounted || _selectedMedia?.id != guardId) return;
      setState(() {
        _jimakuEntries = entries;
        _selectedJimakuEntry = target;
        _jimakuFiles = files;
        _jimakuSearchEpisode = episode;
        _jimakuIndex = JimakuEpisodeIndex.fromFiles(
          files,
          preferredLanguage: _jimakuPreferredLanguage,
        );
        _jimakuLoaded = true;
        // 已选种子则同步刷新其字幕命中（手动重搜后确认阶段的字幕列表实时更新）。
        final NyaaTorrent? torrent = _selectedTorrent;
        if (torrent != null) {
          _chosenSubs = _chooseSubsFor(torrent);
        }
      });
    } catch (_) {
      if (mounted && _selectedMedia?.id == guardId) {
        setState(() => _jimakuError = true);
      }
    } finally {
      jimaku?.close();
      if (mounted && _selectedMedia?.id == guardId) {
        setState(() => _jimakuLoading = false);
      }
    }
  }

  /// 挑选随下载暂存的字幕清单。**所有调用点都必须走这里**，别直接调
  /// [chooseSubtitlesFor]：整季包的条数上界要用当前选中番的应有集数
  /// （[AniListMedia.episodes]）收敛，徽标（[_jimakuCoverageFor]）与确认页列表
  /// 必须喂同一个值，否则「列表说 24 条、点进去 12 条」。
  List<(int?, JimakuFile)> _chooseSubsFor(NyaaTorrent torrent) =>
      chooseSubtitlesFor(
        torrent,
        _jimakuIndex,
        seriesEpisodeCount: _selectedMedia?.episodes,
      );

  /// 整季包的字幕集号**未经核对**——不能画成「有字幕」的确定态。
  ///
  /// 整季包（[TorrentEpisodeScopeKind.season]）标题只写季号/`Complete`，不写集号
  /// 区间，所以本层只能拿字幕侧的集号去配视频侧的集号（落位层
  /// `pairSubtitlesToVideos` 要求集号严格相等）。这里有一整类静默错配：
  /// S2 整季包内的视频文件名是 01-12，而 Jimaku 条目按**绝对集号**编到 13-24，
  /// 或自动选中的首条根本是别的季 → 集号照样「相等」，配上的却是错季字幕，
  /// UI 还显示「有字幕」。改前 season 类一条不给，所以这是从「没有」变成
  /// 「错的且看起来对」，必须显式降级成不确定态。
  ///
  /// 「或自动选中的首条根本是别的季」这一支现在**能测出来了**（第二个判据）：
  /// 当前加载的条目季号与本行种子的季号冲突时，同样退成不确定态。选番阶段还没
  /// 选种，无从在选中前替换条目，但至少不把它画成「字幕齐了」。
  /// range / single 类的集号来自种子标题自身，不属第一个判据。
  bool _subtitleEpisodesUnverified(NyaaTorrent torrent) {
    final List<(int?, JimakuFile)> subs = _chooseSubsFor(torrent);
    if (subs.isEmpty) return false;
    final JimakuEntry? entry = _selectedJimakuEntry;
    if (entry != null &&
        jimakuEntrySeasonConflicts(
          entry: entry,
          torrentSeason: torrent.season,
          anilistId: _selectedMedia?.id,
        )) {
      return true;
    }
    return torrentEpisodeScope(torrent).kind ==
            TorrentEpisodeScopeKind.season &&
        subs.any(((int?, JimakuFile) e) => e.$1 != null);
  }

  /// 字幕覆盖度徽标，与 [_chooseSubsFor] 同源（同一 `seriesEpisodeCount`）。
  ({int covered, int? total}) _jimakuCoverageFor(NyaaTorrent torrent) =>
      jimakuCoverageFor(
        torrent,
        _jimakuIndex,
        seriesEpisodeCount: _selectedMedia?.episodes,
      );

  /// 重搜/选种后该选中哪条字幕来源。纯查找，不改 state；决策收敛在纯函数
  /// [resolveJimakuEntry]（用户手选优先 → 首条季号不冲突的 → 都冲突则 null）。
  ///
  /// [torrent] 已选中时才有包的季号可比；选番阶段还没选种（null）→ 季号校验
  /// 天然是 no-op，行为与改前完全一致（回退首条）。
  JimakuEntry? _resolveJimakuEntryFor(
    List<JimakuEntry> entries, {
    NyaaTorrent? torrent,
  }) => resolveJimakuEntry(
    entries,
    userPickedEntryId: _userPickedJimakuEntryId,
    torrentSeason: torrent?.season,
    anilistId: _selectedMedia?.id,
  );

  /// 自动选中被季号校验拦下：没手选过、有候选条目，但没有一条季号对得上 [torrent]。
  /// 纯派生（不另存 state，避免与 [_selectedJimakuEntry] 漂开）。
  bool _jimakuSeasonBlockedFor(NyaaTorrent torrent) =>
      _jimakuLoaded &&
      _jimakuEntries.isNotEmpty &&
      _resolveJimakuEntryFor(_jimakuEntries, torrent: torrent) == null;

  Future<void> _selectJimakuEntry(JimakuEntry entry) async {
    if (_selectedJimakuEntry?.id == entry.id || _jimakuLoading) return;
    // 记下「用户手选过这一条」，供重搜时优先沿用、并让季号校验对它放行
    // （见 [resolveJimakuEntry]）。**只有这条路径**能置位。
    _userPickedJimakuEntryId = entry.id;
    await _loadJimakuFilesFor(entry);
  }

  /// 切到条目 [entry] 并拉它的文件列表 → 重建索引 → 刷新已选种子的字幕命中。
  /// 手选（[_selectJimakuEntry]）与选种后的季号复核（[_selectTorrent]）共用。
  Future<void> _loadJimakuFilesFor(JimakuEntry entry) async {
    final AniListMedia? media = _selectedMedia;
    if (media == null) return;
    final String apiKey = ref.read(appProvider).jimakuApiKey.trim();
    if (apiKey.isEmpty) return;
    setState(() {
      _selectedJimakuEntry = entry;
      _jimakuLoading = true;
      _jimakuError = false;
      _jimakuFiles = const <JimakuFile>[];
      _jimakuIndex = JimakuEpisodeIndex.fromFiles(const <JimakuFile>[]);
      _chosenSubs = const <(int?, JimakuFile)>[];
    });
    JimakuClient? jimaku;
    try {
      jimaku = JimakuClient(
        apiKey: apiKey,
        client: await ref.read(appProvider).createDownloadHttpClient(),
      );
      final List<JimakuFile> files = await jimaku
          .listFiles(entry.id, episode: _jimakuSearchEpisode)
          .timeout(kDownloadDiscoveryTimeout);
      if (!mounted || _selectedMedia?.id != media.id) return;
      setState(() {
        _jimakuFiles = files;
        _jimakuIndex = JimakuEpisodeIndex.fromFiles(
          files,
          preferredLanguage: _jimakuPreferredLanguage,
        );
        final NyaaTorrent? torrent = _selectedTorrent;
        if (torrent != null) {
          _chosenSubs = _chooseSubsFor(torrent);
        }
      });
    } catch (_) {
      if (mounted && _selectedMedia?.id == media.id) {
        setState(() => _jimakuError = true);
      }
    } finally {
      jimaku?.close();
      if (mounted && _selectedMedia?.id == media.id) {
        setState(() => _jimakuLoading = false);
      }
    }
  }

  void _selectJimakuLanguage(String? language) {
    setState(() {
      _jimakuPreferredLanguage = language;
      _jimakuIndex = JimakuEpisodeIndex.fromFiles(
        _jimakuFiles,
        preferredLanguage: language,
      );
      final NyaaTorrent? torrent = _selectedTorrent;
      if (torrent != null) {
        _chosenSubs = _chooseSubsFor(torrent);
      }
    });
  }

  /// 解析集号输入框：空/非法 → null（= 不按集过滤，列全部）。
  int? _parseEpisodeInput(String raw) {
    final String s = raw.trim();
    if (s.isEmpty) return null;
    return int.tryParse(s);
  }

  /// AniList id 搜不到字幕条目时，按标题文本重搜 Jimaku 的回退查询串。
  /// 顺序：日文原名（Jimaku 条目多以日文命名，命中率最高）→ 罗马字 → 英文；
  /// 去空、去重，保序。
  List<String> _jimakuFallbackQueries(AniListMedia media) {
    final List<String> out = <String>[];
    for (final String? title in <String?>[
      media.native,
      media.romaji,
      media.english,
    ]) {
      final String q = title?.trim() ?? '';
      if (q.isNotEmpty && !out.contains(q)) out.add(q);
    }
    return out;
  }

  /// 手动搜索框的标题候选，见顶层 [animeTitleOptions]。
  List<String> _titleOptions(AniListMedia media) => animeTitleOptions(media);

  /// 手动重搜 Jimaku 字幕（用户填了 key / 出错后重试）。
  Future<void> _retryJimaku() async {
    final AniListMedia? media = _selectedMedia;
    if (media != null) await _fetchJimaku(media);
  }

  /// 选种用的站点：用户 BT 站里第一个启用、能搜动画的 Nyaa 式站点（与番剧订阅
  /// 服务 `animeSiteProvider` 同一选法）。Fushi 不内置任何 BT 站。
  BtSiteConfig? get _animeSite => ref
      .read(appProvider)
      .btSites
      .where(
        (BtSiteConfig site) =>
            site.enabled &&
            site.format == BtSiteFormat.nyaa &&
            site.effectiveDomains.contains(BtSiteDomain.anime),
      )
      .firstOrNull;

  /// 分类条（全部 / 生肉 / 英译 / 非英译）是 `1_x` 动画子类，只有站点的动画分类
  /// 正是大类 `1_0` 时才成立；其余站点一律用站点自己的动画分类。
  static bool _subcategoriesApply(BtSiteConfig? site) =>
      site?.nyaaCategories[BtSiteDomain.anime] == '1_0';

  /// 实际请求（与订阅保存）用的分类号。
  String _requestCategory(BtSiteConfig site) => _subcategoriesApply(site)
      ? _category
      : site.nyaaCategories[BtSiteDomain.anime]!;

  /// 去添加 BT 站，回来后重搜一次。
  Future<void> _openBtSiteSettings() async {
    await pushBtSiteSettingsPage(context);
    if (mounted && _selectedMedia != null) unawaited(_fetchTorrents());
  }

  void _selectCategory(String category) {
    if (_category == category) return;
    setState(() => _category = category);
    unawaited(_fetchTorrents());
  }

  void _toggleTrustedOnly(bool value) {
    setState(() => _trustedOnly = value);
    unawaited(_fetchTorrents());
  }

  // ---------------------------------------------------------------- 阶段 3

  void _selectTorrent(NyaaTorrent torrent) {
    // 选中种子这一刻才知道包的季号 → 复核自动选中的字幕条目。选番阶段
    // （[_runJimakuSearch]）手上还没有种子，只能无条件取首条；那条首条可能
    // 是别的季，落位层的「集号严格相等」拦不住 S1 条目 × S2 包（集号照样相等）。
    final JimakuEntry? previous = _selectedJimakuEntry;
    final JimakuEntry? target = _resolveJimakuEntryFor(
      _jimakuEntries,
      torrent: torrent,
    );
    final bool switched = target?.id != previous?.id;
    setState(() {
      _selectedTorrent = torrent;
      if (switched) {
        // 旧条目的文件/索引属于错季条目，先清干净再按新目标重建。
        _selectedJimakuEntry = target;
        _jimakuFiles = const <JimakuFile>[];
        _jimakuIndex = JimakuEpisodeIndex.fromFiles(const <JimakuFile>[]);
      }
      _chosenSubs = _chooseSubsFor(torrent);
      _includeSubs = true;
    });
    if (switched && target != null && !_jimakuLoading) {
      unawaited(_loadJimakuFilesFor(target));
    }
  }

  void _clearSelectedTorrent() {
    setState(() {
      _selectedTorrent = null;
      _chosenSubs = const <(int?, JimakuFile)>[];
    });
  }

  /// 推送下载：暂存字幕 → 落计划 → 推 qBittorrent（失败回滚计划）→ 催一轮 tick。
  Future<void> _push({bool subscribe = false}) async {
    final AppModel appModel = ref.read(appProvider);
    // null（全新用户没进过设置）→ 默认配置（auto：桌面内置引擎，开箱即用）。
    final QbConnectionConfig config = effectiveTorrentConfig(
      appModel.qbConnectionConfig,
    );
    final NyaaTorrent? torrent = _selectedTorrent;
    final AniListMedia? media = _selectedMedia;
    if (!_backendReady) return;
    if (torrent == null || media == null || _pushing) return;
    final AnimeDownloadPlanStore? store = appModel.animeDownloadPlanStore;
    if (store == null) {
      _snack(t.anime_download_store_unavailable);
      return;
    }
    final String planId = torrent.infoHash.trim().toLowerCase();
    if (planId.isEmpty) {
      // RSS 缺 infoHash：无法与 qb 列表比对，等于计划无法追踪，直接按失败处理。
      _snack(t.anime_download_push_failed);
      return;
    }
    // BT 是 P2P：先说明（勾过「不再提示」就跳过），取消 = 这次不下。
    if (!await confirmP2pDownloadNotice(context) || !mounted) return;
    // 首次下载：弹一次「上传/做种」提示（默认关上传、询问是否开启+配限速/时长/
    // 分享率）。仅内置引擎相关（外接 qb 自管上传）；展示后置 flag 不再弹。
    await maybeShowTorrentUploadConsent(context, appModel);
    if (!mounted) return;
    setState(() => _pushing = true);

    // ① 字幕**不在这一刻下载**（BUG-1206）。此刻手上只有 Nyaa 标题，包里到底
    // 有哪些文件要等种子 add 之后引擎给元数据才知道；照标题猜集号会把绝对编号
    // 条目的字幕配到错季上，还看起来「配好了」。这里只把**意图**（取哪个
    // Jimaku 条目、优先什么语言）记进计划，真正的反查交给完成钩子
    // （`AnimeDownloadService._resolveSubtitles` → `JimakuPlanSubtitleResolver`），
    // 那时按包内真实视频文件名对位，集号与条数都是事实而非猜测。
    final JimakuEntry? subsEntry = _includeSubs ? _selectedJimakuEntry : null;

    // ② 落计划（先写盘再推 qb，推失败回滚删除）。
    final AnimeDownloadPlan plan = AnimeDownloadPlan(
      id: planId,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      seriesTitle: media.displayTitle,
      anilistId: media.id,
      coverUrl: media.coverUrl,
      torrentTitle: torrent.title,
      magnet: torrent.magnet,
      qbCategory: config.category,
      jimakuEntryId: subsEntry?.id,
      jimakuEntryName: subsEntry?.name,
      jimakuLanguage: subsEntry == null ? null : _jimakuPreferredLanguage,
      subtitleStatus: subsEntry == null
          ? AnimeDownloadPlan.subtitleNone
          : AnimeDownloadPlan.subtitlePending,
    );
    await store.save(plan);

    // ③ 推种子后端（顺序下载 + 首尾块优先，支持边下边播）。按配置解析后端
    // （默认桌面走内置 libtorrent 引擎；显式外接才走 qb）——与轮询服务同一
    // 选择逻辑，不再硬编码 qb。
    final TorrentBackend backend = appModel.createTorrentBackend(config);
    bool pushed = false;
    try {
      await backend.prepareCategory(config.category);
      pushed = await backend.addTorrent(
        torrent.magnet,
        category: config.category,
        sequential: true,
        firstLastPiecePrio: true,
      );
    } finally {
      backend.close();
    }
    if (!pushed) {
      await store.delete(planId);
      if (mounted) {
        setState(() => _pushing = false);
        _snack(t.anime_download_push_failed);
      }
      return;
    }
    bool subscribed = false;
    if (subscribe) {
      final String? releaseGroup = torrent.releaseGroup?.trim();
      final int? episode = torrent.episode;
      final AnimeDownloadSubscriptionService? subscriptionService =
          appModel.animeDownloadSubscriptionService;
      if (releaseGroup != null &&
          releaseGroup.isNotEmpty &&
          episode != null &&
          !torrent.isBatch &&
          subscriptionService != null) {
        await subscriptionService.subscribe(
          AnimeDownloadSubscription.fromSelection(
            anilistId: media.id,
            seriesTitle: media.displayTitle,
            coverUrl: media.coverUrl,
            nyaaQuery: _nyaaQueryCtrl.text.trim(),
            category: switch (_animeSite) {
              final BtSiteConfig site => _requestCategory(site),
              null => _category,
            },
            trustedOnly: _trustedOnly,
            releaseGroup: releaseGroup,
            resolution: torrent.resolution,
            startAfterEpisode: episode,
            jimakuEntryId: _includeSubs ? _selectedJimakuEntry?.id : null,
            jimakuEntryName: _includeSubs ? _selectedJimakuEntry?.name : null,
            jimakuLanguage: _includeSubs ? _jimakuPreferredLanguage : null,
          ),
        );
        subscribed = true;
      }
    }
    unawaited(appModel.animeDownloadService?.tick());
    if (!mounted) return;
    // 说清字幕的时序：选了条目就必然还没下，别让用户以为「推送时字幕已经拿好」。
    final String pushedMessage = subscribed
        ? t.download_subscription_created
        : t.anime_download_pushed;
    _snack(
      subsEntry == null
          ? pushedMessage
          : '$pushedMessage · ${t.anime_download_subs_deferred}',
    );
    // BUG-1006：embedded（下载页内联）没有对话框可关——无条件 pop 会把宿主
    // 路由（下载 tab 页/整个页面栈）弹掉。独立对话框才 pop；内联模式复位回
    // 搜番初始阶段并刷新任务区（对照 [_pushGeneric] 成功后的节奏）。
    if (!widget.embedded) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _pushing = false;
      _selectedTorrent = null;
      _chosenSubs = const <(int?, JimakuFile)>[];
      _selectedMedia = null;
      _torrents = const <NyaaTorrent>[];
      _torrentsLoaded = false;
    });
    await _reloadPlans();
  }

  // ------------------------------------------------------------ 下载任务区

  Future<void> _reloadPlans() async {
    final int generation = ++_planLoadGeneration;
    final AnimeDownloadPlanStore? store = ref
        .read(appProvider)
        .animeDownloadPlanStore;
    if (store == null) {
      widget.onTaskPresenceChanged?.call(false);
      return;
    }
    final List<AnimeDownloadPlan> plans = await store.loadAll();
    if (!mounted || generation != _planLoadGeneration) return;
    // loadAll 按创建时间升序；展示新的在上。
    setState(() => _plans = plans.reversed.toList(growable: false));
    widget.onTaskPresenceChanged?.call(plans.isNotEmpty);
  }

  Future<void> _refreshPlans() async {
    await _reloadPlans();
    unawaited(ref.read(appProvider).animeDownloadService?.tick());
  }

  /// 删除旧番剧计划：与 v78 任务面板同一确认框（正文 + 「同时删除已下载文件」）。
  /// 以前这里没有确认框、也从不删文件；勾选后经后端 `removeTorrent(deleteFiles)` 删
  /// 数据，并把已入库、指向这些文件的视频行一并清掉（否则库里留下一排打不开的壳）。
  /// 单条删除：弹确认框问「要不要连文件一起删」，再走 [_deletePlanResolved]。
  @writesSyncKernelTable
  Future<void> _deletePlan(AnimeDownloadPlan plan) async {
    final AppModel appModel = ref.read(appProvider);
    if (appModel.animeDownloadPlanStore == null) return;
    final AnimeDownloadService? service = appModel.animeDownloadService;
    // 「同时删除已下载文件」只在真兑现得了时才摆出来：删数据只能由下载后端执行，
    // 没有 service 或后端没配好时勾了也只会静默丢弃（与两个删除确认框里
    // 「兑现不了就不显示」同一纪律）。
    final bool canDeleteFiles =
        service != null &&
        effectiveTorrentConfig(appModel.qbConnectionConfig).isConfigured;
    final bool? deleteFiles = await showDownloadTaskDeleteConfirm(
      context,
      title: plan.seriesTitle.isNotEmpty ? plan.seriesTitle : plan.torrentTitle,
      keySuffix: plan.id,
      offerDeleteFiles: canDeleteFiles,
    );
    if (deleteFiles == null || !mounted) return;
    await _deletePlanResolved(plan, deleteFiles: deleteFiles);
  }

  /// 删除的执行体：**不弹任何确认框**，[deleteFiles] 由调用方定好。
  /// 批量删除对一整批只问一次，之后逐条走这里。
  @writesSyncKernelTable
  Future<void> _deletePlanResolved(
    AnimeDownloadPlan plan, {
    required bool deleteFiles,
  }) async {
    final AppModel appModel = ref.read(appProvider);
    final AnimeDownloadPlanStore? store = appModel.animeDownloadPlanStore;
    if (store == null) return;
    final AnimeDownloadService? service = appModel.animeDownloadService;
    if (service == null) {
      await store.delete(plan.id);
    } else {
      final AnimeDownloadPlanDeleteResult result = await service.deletePlan(
        plan.id,
        deleteFiles: deleteFiles,
        onFilesDeleted: (List<String> videoAbsolutePaths) async {
          final VideoBookRepository repo = VideoBookRepository(
            appModel.database,
          );
          bool any = false;
          // 整表只读一次建查表，不逐个文件 findByVideoPath（每次都整表读 + 逐行
          // 归一）。同一行只删一次：不同写法的路径可能归一到同一行。
          final VideoPathIndex index = await repo.videoPathIndex();
          final Set<String> deleted = <String>{};
          for (final String path in videoAbsolutePaths) {
            final VideoBookRow? row = index.find(path);
            if (row == null || !deleted.add(row.bookUid)) continue;
            await repo.deleteVideoBookAndReclaimAssets(
              row.bookUid,
              compactDatabase: false,
            );
            any = true;
          }
          if (any) {
            await repo.compactAfterVideoDeleteBestEffort();
            appModel.database.notifyVideoLibraryChanged();
          }
        },
      );
      // 勾了删文件却没删成（后端离线 / 摘种子失败）必须说出来：计划行已经消失，
      // 用户不会再有第二次机会发现盘上的数据还在。
      if (deleteFiles && !result.filesDeleted && mounted) {
        FushiToast.show(
          msg: t.download_task_delete_files_failed,
          severity: ToastSeverity.warning,
        );
      }
    }
    await _reloadPlans();
  }

  /// TODO-1961-e：改名 / 移动入口。
  ///
  /// 为什么必须在 app 里做：引擎按自己记的路径读盘上传，用户在资源管理器里改名
  /// 之后 app 收不到任何通知，等下一轮轮询时文件已经不见了 —— 那种情况**永远**
  /// 救不回来。走这里则由引擎自己改（做种不断），库路径同步迁移。
  @writesSyncKernelTable
  Future<void> _relocatePlan(AnimeDownloadPlan plan) async {
    final AppModel appModel = ref.read(appProvider);
    final QbConnectionConfig config = effectiveTorrentConfig(
      appModel.qbConnectionConfig,
    );
    // 先拿这个种子的当前快照（save_path + 文件列表）：改名要文件下标与旧相对
    // 路径，移动要旧 save_path，都得从后端现问，不能猜。
    final TorrentBackend backend = appModel.createTorrentBackend(config);
    TorrentSnapshot? snapshot;
    List<TorrentFileEntry> files = const <TorrentFileEntry>[];
    try {
      snapshot = await findTorrentByHash(
        backend,
        plan.id,
        category: config.category,
      );
      if (snapshot != null) files = await backend.listFiles(snapshot.hash);
    } catch (_) {
      snapshot = null;
    } finally {
      backend.close();
    }
    if (!mounted) return;
    if (snapshot == null || snapshot.savePath.isEmpty) {
      _snack(t.anime_download_relocate_no_files);
      return;
    }

    final _RelocateChoice? choice = await showAppDialog<_RelocateChoice>(
      context: context,
      builder: (BuildContext context) =>
          _RelocateDialog(snapshot: snapshot!, files: files),
    );
    if (choice == null || !mounted) return;

    final DownloadRelocateService service = appModel.downloadRelocateService;
    final RelocateOutcome outcome = choice.isMove
        ? await service.moveTorrent(
            infoHash: plan.id,
            backendSaveRoot: snapshot.savePath,
            newLocalSaveRoot: choice.value,
          )
        : await service.renameFile(
            infoHash: plan.id,
            fileIndex: choice.fileIndex!,
            currentRelativePath: choice.currentRelativePath!,
            newRelativePath: choice.value,
            backendSaveRoot: snapshot.savePath,
          );
    if (!mounted) return;
    switch (outcome.status) {
      case RelocateStatus.success:
        _snack(t.anime_download_relocate_ok(rows: '${outcome.rowsMigrated}'));
      case RelocateStatus.unchanged:
        break;
      case RelocateStatus.engineFailed:
        _snack(
          t.anime_download_relocate_engine_failed(reason: outcome.error ?? ''),
        );
      case RelocateStatus.libraryFailed:
        _snack(
          t.anime_download_relocate_library_failed(reason: outcome.error ?? ''),
        );
    }
    await _reloadPlans();
  }

  /// 「边下边播」：不等下载完成，立即按计划入库（qb 元数据就绪即可流式播放）。
  Future<void> _playNow(AnimeDownloadPlan plan) async {
    final bool ok =
        await ref.read(appProvider).animeDownloadService?.importNow(plan.id) ??
        false;
    if (!mounted) return;
    _snack(ok ? t.anime_download_play_now_ok : t.anime_download_play_now_fail);
    if (ok) await _reloadPlans();
  }

  // ---------------------------------------------------------------- 渲染

  /// 「开始配置」：直接弹后端配置引导（只问「谁来下载」+ 所选后端的必填项），
  /// 配完当场重算就绪状态。用户不再被丢进整页下载设置自己找字段。
  Future<void> _openBackendSetup() async {
    final bool done = await promptDownloadBackendSetup(
      context: context,
      appModel: ref.read(appProvider),
    );
    if (done && mounted) setState(() {});
  }

  /// 后端没就绪时的统一出口：**先弹引导**再决定要不要继续，而不是甩一句
  /// 「请先配置下载后端」把动作丢掉。返回 true = 现在可以继续原动作。
  Future<bool> _ensureBackendReady() async {
    if (torrentBackendReady(ref.read(appProvider))) return true;
    await _openBackendSetup();
    if (!mounted) return false;
    return torrentBackendReady(ref.read(appProvider));
  }

  /// 「去设置」：embedded 由下载页回调切页内设置面板；独立对话框（视频页入口）
  /// push 下载页并直落设置面板——两个入口都能一键走到配置，不再让新用户死路。
  void _openBackendSettings() {
    final VoidCallback? onOpenSettings = widget.onOpenSettings;
    if (onOpenSettings != null) {
      onOpenSettings();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const BrowseDownloadSettingsPage(),
      ),
    );
  }

  /// qb 未配置提示条（推送按钮禁用，浏览选种不禁）+「去设置」直达按钮。
  Widget _buildQbHintBanner(ThemeData theme) {
    // 提示条走共享 FushiInlineNotice（MD3 中性底 r12 / Apple tertiaryFill r10，
    // 动作是无底强调色文字按钮），不再手拼图标 + 文字 + 按钮行。
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FushiInlineNotice(
        message: t.download_backend_not_configured,
        actions: <Widget>[
          // 主动作是引导（配完就能下）；「去设置」留给要调限速/上传/做种的用户。
          FushiTextButton(
            onPressed: _openBackendSetup,
            child: Text(t.download_backend_setup_start),
          ),
          FushiTextButton(
            onPressed: _openBackendSettings,
            child: Text(t.download_open_settings),
          ),
        ],
      ),
    );
  }

  /// Jimaku key 输入行：仅初始 key 为空时显示，`onChanged` 直接持久化。
  /// 输入框本体是三处共用的 [JimakuApiKeyField]（权威配置入口在设置 → 视频 → 字幕）。
  @writesSyncKernelTable
  Widget _buildJimakuKeyField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: JimakuApiKeyField(
        controller: _jimakuKeyCtrl,
        dense: true,
        showKeyIcon: true,
        onChanged: (String value) =>
            unawaited(ref.read(appProvider).setJimakuApiKey(value.trim())),
      ),
    );
  }

  /// 小徽标 chip（分辨率/组名/体积/seeders/字幕覆盖等）。
  Widget _miniChip(
    ThemeData theme,
    String label, {
    IconData? icon,
    Color? foreground,
  }) {
    final ({Color background, Color foreground}) neutral =
        fushiNeutralTagColors(context);
    final Color fg = foreground ?? neutral.foreground;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: neutral.background,
        // Apple：不可交互小标签是 systemFill 灰胶囊（与 FushiTag 同口径）；
        // M3E 小件圆角 8（corner-small）。
        borderRadius: BorderRadius.circular(isGlassDesign(context) ? 999 : 8),
        // eink：底色随 surface 塌缩成背景色，无边即隐形——补 1px 描边。
        border: isEinkTheme(context)
            ? Border.all(color: theme.colorScheme.outline)
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            FushiIcon(icon, size: 12, color: fg),
            const SizedBox(width: 2),
          ],
          Text(label, style: theme.textTheme.labelSmall?.copyWith(color: fg)),
        ],
      ),
    );
  }

  // ---- 阶段 1：搜番 ----

  Widget _buildAnimeSearchStage(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildGenericMagnetSection(theme),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Expanded(
              child: FushiSearchBar(
                controller: _animeQueryCtrl,
                hintText: t.anime_download_search_hint,
                onSubmitted: (_) => _searchAnime(),
              ),
            ),
            const SizedBox(width: 8),
            FushiFilledButton(
              onPressed: _searchingAnime ? null : _searchAnime,
              child: Text(t.anime_download_search),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(child: _buildAnimeResults(theme)),
      ],
    );
  }

  /// 通用下载区（折叠）：粘贴磁力链接 + 选内容类型（自动/视频/书）+ 直接下载，
  /// 不经番剧搜索流程。可下书、视频等任意种子；完成后按类型自动入库
  /// （视频→视频库、epub→阅读库）。
  Widget _buildGenericMagnetSection(ThemeData theme) {
    // M3E：独立填充卡（圆角 20，FushiCard 默认填充色；Apple 落 inset grouped
    // 分组底），行首是形状底图标，与下面的结果分段卡同一语汇。
    return FushiCard(
      margin: EdgeInsets.zero,
      padding: EdgeInsets.zero,
      pressScale: false,
      child: FushiExpansionTile(
        dense: true,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        leading: const FushiListLeadingIcon(
          FushiIcons.link,
          size: 32,
          iconSize: 18,
        ),
        title: Text(t.anime_download_generic_title),
        children: <Widget>[
          FushiTextFieldControl(
            controller: _magnetCtrl,
            minLines: 1,
            maxLines: 2,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: t.anime_download_generic_hint,
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          _buildGenericKindRow(context),
        ],
      ),
    );
  }

  /// 内容类型分段条 + 下载按钮。
  ///
  /// BUG-1184：原本是 `Row(Expanded(SegmentedButton 三段), 下载按钮)`。下载按钮不可
  /// 压缩，分段条拿到的是「剩余宽/3」——360dp 上每段只剩约 48px，`自动/视频/书`
  /// 三个标签全被裁成半个字。这里按**估算宽度**（随文案与文字缩放变化，不写死断点）
  /// 判断放不放得下：放得下维持原来的一行；放不下就让分段条独占一行、按钮换到下一
  /// 行右对齐，两者都保持完整可读。分段条本身走 [FushiSegmentedStrip]，即使单独
  /// 一行仍不够宽也是横向滚动而非裁字。
  Widget _buildGenericKindRow(BuildContext context) {
    final List<ButtonSegment<String>> segments = <ButtonSegment<String>>[
      ButtonSegment<String>(
        value: AnimeDownloadPlan.kindAuto,
        label: Text(t.anime_download_kind_auto),
      ),
      ButtonSegment<String>(
        value: AnimeDownloadPlan.kindVideo,
        label: Text(t.anime_download_kind_video),
      ),
      ButtonSegment<String>(
        value: AnimeDownloadPlan.kindBook,
        label: Text(t.anime_download_kind_book),
      ),
    ];
    final Widget strip = FushiSegmentedStrip<String>(
      segments: segments,
      selected: _genericKind,
      onChanged: (String kind) {
        if (_pushingGeneric) return;
        setState(() => _genericKind = kind);
      },
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
    );
    final Widget button = FushiFilledButton.icon(
      onPressed: (!_genericPushEnabled || _pushingGeneric)
          ? null
          : _pushGeneric,
      icon: const FushiIcon(FushiIcons.download, size: 18),
      label: Text(t.anime_download_generic_download),
    );

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 分段条 / 按钮标签都是 labelLarge（M3 baseline 14）。
        final double fontSize = context.fushiType.labelLarge.fontSize ?? 14.0;
        final double textScale = MediaQuery.textScalerOf(context).scale(1);
        final double stripWidth = estimateSegmentedStripWidth(
          segmentLabels: segments
              .map<String?>(
                (ButtonSegment<String> s) =>
                    s.label is Text ? (s.label! as Text).data : null,
              )
              .toList(growable: false),
          segmentHasIcon: segmentedStripIconFlags<String>(segments),
          fontSize: fontSize,
          textScaleFactor: textScale,
          metrics: SegmentedStripMetrics.of(context),
        );
        // 下载按钮：图标 18 + 图标/文字间距与左右内边距合计约 46，再加标签字形宽
        // （与 estimateSegmentedStripWidth 同一套保守的 CJK 倾向估算）。
        final double buttonWidth =
            46 +
            t.anime_download_generic_download.length * fontSize * textScale;
        final bool fitsOneRow =
            constraints.maxWidth.isFinite &&
            stripWidth + 8 + buttonWidth <= constraints.maxWidth;
        if (fitsOneRow) {
          return Row(
            children: <Widget>[
              Expanded(child: strip),
              const SizedBox(width: 8),
              button,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            strip,
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerRight, child: button),
          ],
        );
      },
    );
  }

  /// 通用磁力推送：走共享 [pushGenericMagnet]（首用同意 → 解析 → 落计划 →
  /// 推后端），与独立下载页同一逻辑。
  Future<void> _pushGeneric() async {
    if (_pushingGeneric) return;
    final AppModel appModel = ref.read(appProvider);
    if (!await confirmP2pDownloadNotice(context) || !mounted) return;
    setState(() => _pushingGeneric = true);
    DownloadExecutionUnreachable? unreachable;
    final GenericPushOutcome outcome = await pushGenericMagnet(
      context: context,
      appModel: appModel,
      magnet: _magnetCtrl.text,
      contentKind: _genericKind,
      // 远端按域入库只认发现页四域；「自动 / 视频」在 host 上都是视频任务。
      discoveryKind: _genericKind == AnimeDownloadPlan.kindBook
          ? DiscoveryMediaKind.novel
          : null,
      onRemoteUnreachable: (DownloadExecutionUnreachable u) => unreachable = u,
    );
    if (!mounted) return;
    setState(() => _pushingGeneric = false);
    _snack(genericPushMessage(outcome, unreachable: unreachable));
    if (outcome.isSuccess) {
      _magnetCtrl.clear();
      await _reloadPlans();
    }
  }

  /// 出错态：一句提示 + 重试按钮（区分「出错/超时」与「真无结果」）。
  /// [detail] 是真实错误串（异常 toString），原样展示帮助定位（如握手失败 =
  /// 站点被墙）；[offerSettings] 再补一行代理提示 + 「去设置」直达下载设置。
  Widget _buildErrorRetry(
    ThemeData theme,
    String message,
    VoidCallback onRetry, {
    String? detail,
    bool offerSettings = false,
    String? anilistNotice,
  }) {
    // 走共享 [FushiPlaceholderMessage]（MD3 中性卡 / Apple
    // ContentUnavailableView）：接口提示、原始错误串、代理提示依次作说明行。
    // M3E 错误态：图标落在 errorContainer 色块里（tone: error）。
    return FushiPlaceholderMessage(
      icon: FushiIcons.cloudOff,
      tone: FushiPlaceholderTone.error,
      message: message,
      details: <String>[
        ?anilistNotice,
        ?detail,
        if (offerSettings) t.anime_download_search_error_proxy_hint,
      ],
      detailMaxLines: 4,
      action: Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          FushiFilledButton.tonalIcon(
            onPressed: onRetry,
            icon: const FushiIcon(FushiIcons.refresh, size: 18),
            label: Text(t.anime_download_retry),
          ),
          if (offerSettings)
            FushiTextButton(
              onPressed: _openBackendSettings,
              child: Text(t.download_open_settings),
            ),
        ],
      ),
    );
  }

  /// 真正的 0 条结果：服务已正常响应，因此不是网络错误；把这次实际采用的
  /// 查询词与筛选条件直接摆出来，用户能判断是标题别名、分类还是 Trusted
  /// 过滤过严，而不是只看到一句没有行动信息的「无结果」。
  Widget _buildNoResults(
    ThemeData theme, {
    required String query,
    required String filters,
  }) {
    // 空态走共享占位（MD3 分组底卡 / Apple ContentUnavailableView 观感）。
    return FushiPlaceholderMessage(
      icon: FushiIcons.searchOff,
      message: t.anime_download_no_results,
      detail: t.anime_download_no_results_detail(
        query: query,
        filters: filters,
      ),
    );
  }

  /// 结果区（搜番 / 选种阶段的 `Expanded`）里的状态占位：结果区高度由窗口与
  /// 上方查询框 / 筛选条 / 任务区瓜分，空态 / 错误态（M3E 72px 色块 + 多行说明 +
  /// 行动按钮）放不下时必须能滚，而不是溢出裁掉「重试 / 去设置」。放得下时仍
  /// 撑满结果区居中，观感与原先一致。只给有界高度的结果区用——确认阶段字幕区
  /// 本身已嵌在外层滚动区里，不能再套。
  Widget _scrollableResultStatus(Widget status) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(child: status),
          ),
        );
      },
    );
  }

  /// 结果列表骨架（M3E 占位）：与分段结果行同轮廓——行首形状底 + 标题条 +
  /// 说明条，一层共享闪光扫过整组（有界、墨水屏 / 减弱动态效果下静止）。
  /// [shrinkWrap] 给嵌在外层滚动区里的字幕列表用。
  Widget _buildResultsSkeleton({int rows = 5, bool shrinkWrap = false}) {
    return FushiSkeletonShimmer(
      child: ListView(
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        children: <Widget>[
          FushiGroupedList(
            children: <Widget>[
              for (int i = 0; i < rows; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: <Widget>[
                      const FushiSkeleton(width: 40, height: 40, circle: true),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            FushiSkeleton.line(
                              widthFactor: i.isEven ? 0.8 : 0.6,
                              height: 14,
                            ),
                            const SizedBox(height: 8),
                            FushiSkeleton.line(widthFactor: 0.4),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 一行结果的分段卡外壳：首尾大圆角、行间 2（Apple = inset grouped），整行
  /// 可点 / 可聚焦交给外壳（M3E 形变反馈），行内容是不带 onTap 的
  /// [FushiListItem]；错峰进场由列表的 [fushiStaggeredItemBuilder] 包。
  Widget _groupedResultRow({
    required int index,
    required int count,
    required Widget child,
    VoidCallback? onTap,
    Key? key,
  }) {
    return FushiGroupedListItem(
      key: key,
      index: index,
      count: count,
      onTap: onTap,
      child: child,
    );
  }

  Widget _buildAnimeResults(ThemeData theme) {
    if (_searchingAnime) {
      return _buildResultsSkeleton();
    }
    if (_animeSearchError) {
      final AniListFailureKind? kind = _animeSearchErrorKind;
      return _scrollableResultStatus(
        _buildErrorRetry(
          theme,
          t.anime_download_search_failed,
          _searchAnime,
          detail: _animeSearchErrorDetail,
          // 只有真·连不上才谈代理。AniList 官方停服 / 限流时请求已经打到对方并被
          // 明确拒绝，此时提示「配置代理」是把用户往错误方向支使（他配到天亮也
          // 好不了）——所以按类别决定，而不是无脑 true。
          offerSettings:
              kind == null ||
              kind == AniListFailureKind.unreachable ||
              kind == AniListFailureKind.other,
          anilistNotice: anilistFailureNotice(kind),
        ),
      );
    }
    if (_searchedAnime && _animeMatches.isEmpty) {
      return _scrollableResultStatus(
        _buildNoResults(
          theme,
          query: _animeQueryCtrl.text.trim(),
          filters: 'AniList · ANIME',
        ),
      );
    }
    if (_animeMatches.isEmpty) {
      return _scrollableResultStatus(
        FushiPlaceholderMessage(
          icon: FushiIcons.travelExplore,
          message: t.anime_download_search_start_hint,
        ),
      );
    }
    // 每次出新结果都重开进场窗口，结果行错峰淡入上移（spring）。
    return FushiEntranceScope(
      replayKey: _animeMatches,
      child: ListView.builder(
        itemCount: _animeMatches.length,
        itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int i) {
          final AniListMedia media = _animeMatches[i];
          final List<String> parts = <String>[
            if (media.seasonYear != null) '${media.seasonYear}',
            if (media.episodes != null)
              t.anime_download_episode_count(count: media.episodes!),
          ];
          return _groupedResultRow(
            index: i,
            count: _animeMatches.length,
            onTap: () => _selectMedia(media),
            child: FushiListItem(
              leading: const FushiListLeadingIcon(FushiIcons.tv),
              titleMaxLines: 2,
              title: Text(media.displayTitle),
              subtitle: parts.isEmpty ? null : Text(parts.join(' · ')),
            ),
          );
        }),
      ),
    );
  }

  // ---- 阶段 2：选种 ----

  Widget _buildTorrentStage(ThemeData theme) {
    // 窄屏：标题 / 查询词 / 筛选条与种子列表同属一个滚动视图，头部随列表上滑
    // 让出屏幕；宽屏头部固定、只滚种子列表（反馈 XFsZIWYbr8，见 HeaderScrollSplit）。
    return HeaderScrollSplit(
      scrollKey: const ValueKey<String>('anime-download-torrent-scroll'),
      header: _buildTorrentHeader(theme),
      resultSlivers: _buildTorrentResultSlivers(theme),
    );
  }

  /// 选种阶段头部：返回 + 作品名、Nyaa 查询词、分类 / 可信 / 集号 / 合集 / 单集
  /// 筛选与排序。
  Widget _buildTorrentHeader(ThemeData theme) {
    final AniListMedia media = _selectedMedia!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            // M3E：返回是 tonal 圆钮，阶段标题用 titleMedium emphasized。
            FushiIconButtonControl.filledTonal(
              tooltip: t.anime_download_back,
              icon: const FushiIcon(FushiIcons.back, size: 20),
              onPressed: _clearSelectedMedia,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                media.displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.titleMediumEmphasized,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        FushiTextFieldControl(
          controller: _nyaaQueryCtrl,
          decoration: InputDecoration(
            labelText: t.anime_download_nyaa_query,
            isDense: true,
            suffixIcon: FushiIconButtonControl(
              tooltip: t.anime_download_search,
              icon: const FushiIcon(FushiIcons.search, size: 20),
              onPressed: _fetchTorrents,
            ),
          ),
          onSubmitted: (_) => _fetchTorrents(),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            if (_subcategoriesApply(_animeSite))
              for (final (String id, String label) in <(String, String)>[
                ('1_0', t.anime_download_category_all),
                ('1_4', t.anime_download_category_raw),
                ('1_2', t.anime_download_category_english),
                ('1_3', t.anime_download_category_non_english),
              ])
                FushiChoiceChip(
                  label: Text(label),
                  visualDensity: VisualDensity.compact,
                  selected: _category == id,
                  onSelected: (_) => _selectCategory(id),
                ),
            FushiFilterChip(
              label: Text(t.anime_download_trusted_only),
              visualDensity: VisualDensity.compact,
              selected: _trustedOnly,
              onSelected: _toggleTrustedOnly,
            ),
            if (_episodeScope case final int episode)
              FushiFilterChip(
                key: const ValueKey<String>('anime-download-episode-scope'),
                label: Text(t.anime_download_filter_episode(n: episode)),
                visualDensity: VisualDensity.compact,
                selected: true,
                onSelected: (_) => setState(() => _episodeScope = null),
              ),
            FushiFilterChip(
              key: const ValueKey<String>('anime-download-scope-batch'),
              label: Text(t.anime_download_batch),
              visualDensity: VisualDensity.compact,
              selected: _packScope == _TorrentPackScope.batch,
              onSelected: (bool on) => setState(
                () => _packScope = on
                    ? _TorrentPackScope.batch
                    : _TorrentPackScope.all,
              ),
            ),
            FushiFilterChip(
              key: const ValueKey<String>('anime-download-scope-single'),
              label: Text(t.anime_download_filter_single),
              visualDensity: VisualDensity.compact,
              selected: _packScope == _TorrentPackScope.single,
              onSelected: (bool on) => setState(
                () => _packScope = on
                    ? _TorrentPackScope.single
                    : _TorrentPackScope.all,
              ),
            ),
            FushiPopupMenuButton<TorrentSortKey>(
              tooltip: t.sort_by,
              initialValue: _torrentSort,
              enabled: !_loadingTorrents,
              onSelected: _selectTorrentSort,
              itemBuilder: (BuildContext context) =>
                  <PopupMenuEntry<TorrentSortKey>>[
                    for (final TorrentSortKey key in TorrentSortKey.values)
                      PopupMenuItem<TorrentSortKey>(
                        value: key,
                        child: Text(_torrentSortLabel(key)),
                      ),
                  ],
              child: FushiChip(
                avatar: const FushiIcon(FushiIcons.sort, size: 18),
                label: Text('${t.sort_by}: ${_torrentSortLabel(_torrentSort)}'),
                visualDensity: VisualDensity.compact,
                // 菜单触发器：布局边界即可视胶囊，状态层与胶囊同形。
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  /// 种子结果区的 sliver 序列。状态占位用 [SliverFillRemaining]：头部没滚走时
  /// 撑满剩余视口居中，窗口太矮放不下时按自身高度排、随整页滚动，不会溢出裁掉
  /// 「重试 / 去设置」。
  List<Widget> _buildTorrentResultSlivers(ThemeData theme) {
    Widget status(Widget child) =>
        SliverFillRemaining(hasScrollBody: false, child: Center(child: child));
    if (_loadingTorrents) {
      return <Widget>[
        SliverToBoxAdapter(child: _buildResultsSkeleton(shrinkWrap: true)),
      ];
    }
    if (_btSiteMissing) {
      return <Widget>[
        status(
          FushiPlaceholderMessage(
            key: const ValueKey<String>('anime-download-bt-site-missing'),
            icon: FushiIcons.travelExplore,
            message: t.bt_site_missing_status,
            detail: t.bt_site_empty_hint,
            action: FushiFilledButton.tonal(
              key: const ValueKey<String>('anime-download-open-bt-sites'),
              onPressed: () => unawaited(_openBtSiteSettings()),
              child: Text(t.bt_site_open_settings_action),
            ),
          ),
        ),
      ];
    }
    if (_torrentsError) {
      return <Widget>[
        status(
          _buildErrorRetry(
            theme,
            t.anime_download_search_failed,
            _fetchTorrents,
            detail: _torrentsErrorDetail,
            offerSettings: true,
          ),
        ),
      ];
    }
    if (_torrentsLoaded && _torrents.isEmpty) {
      final _TorrentSearchSnapshot applied = _appliedTorrentSearch!;
      final String categoryLabel = switch (applied.category) {
        '1_4' => t.anime_download_category_raw,
        '1_2' => t.anime_download_category_english,
        '1_3' => t.anime_download_category_non_english,
        _ => t.anime_download_category_all,
      };
      return <Widget>[
        status(
          _buildNoResults(
            theme,
            query: applied.query,
            filters:
                '$categoryLabel · ${applied.trustedOnly ? t.anime_download_trusted_only : t.anime_download_unfiltered}',
          ),
        ),
      ];
    }
    final List<NyaaTorrent> visible = _visibleTorrents;
    if (_torrentsLoaded && visible.isEmpty) {
      // 原始结果非空、被筛选器滤光：不是「没搜到」，提示放宽筛选。
      return <Widget>[
        status(
          FushiPlaceholderMessage(
            icon: FushiIcons.searchOff,
            message: t.anime_download_no_results,
          ),
        ),
      ];
    }
    // replayKey = 本次结果列表 + 筛选：重搜 / 换排序 / 换筛选都重播一次进场。
    return <Widget>[
      FushiEntranceScope(
        replayKey: (_torrents, _packScope, _episodeScope),
        child: SliverList.builder(
          key: const ValueKey<String>('anime-download-torrent-results'),
          itemCount: visible.length,
          itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int i) {
            final NyaaTorrent torrent = visible[i];
            return _groupedResultRow(
              index: i,
              count: visible.length,
              onTap: () => _selectTorrent(torrent),
              child: FushiListItem(
                // 合集包 / 单集用形状区分（饼干 = 合集），可信发布组走 primary 色块。
                leading: FushiListLeadingIcon(
                  torrent.isBatch ? FushiIcons.collection : FushiIcons.download,
                  shape: torrent.isBatch
                      ? FushiLeadingShape.cookie
                      : FushiLeadingShape.circle,
                  tone: torrent.trusted
                      ? FushiCardTone.primary
                      : FushiCardTone.secondary,
                ),
                titleMaxLines: 2,
                subtitleMaxLines: 4,
                title: Text(torrent.title),
                // 复制下载链接：不必先点进确认页，直接交给外部离线下载。
                trailing: _copyTorrentLinkButton(
                  torrent,
                  key: ValueKey<String>(
                    'anime-download-copy-link-${torrent.infoHash}-$i',
                  ),
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: _torrentChips(theme, torrent),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    ];
  }

  /// 单个种子行的徽标：分辨率/组名/体积/seeders/trusted/合集区间/字幕覆盖。
  List<Widget> _torrentChips(ThemeData theme, NyaaTorrent torrent) {
    final ColorScheme scheme = theme.colorScheme;
    final List<Widget> chips = <Widget>[];
    final String? resolution = torrent.resolution;
    if (resolution != null) chips.add(_miniChip(theme, resolution));
    final String? group = torrent.releaseGroup;
    if (group != null) chips.add(_miniChip(theme, group));
    if (torrent.sizeText.isNotEmpty) {
      chips.add(_miniChip(theme, torrent.sizeText));
    }
    // 徽标一律中性底；语义只体现在前景色上（做种数 = 强调色、可信 = 成功色），
    // 不再一行里并排 secondary / tertiary / primary 三种彩色块。
    chips.add(
      _miniChip(
        theme,
        '▲${torrent.seeders}',
        foreground: fushiAccentForeground(context),
      ),
    );
    if (torrent.trusted) {
      chips.add(
        _miniChip(
          theme,
          t.anime_download_trusted,
          icon: FushiIcons.verified,
          foreground: fushiStatusColor(context, FushiStatusTone.success),
        ),
      );
    }
    if (torrent.isBatch) {
      final (int, int)? range = torrent.episodeRange;
      final String label = range == null
          ? t.anime_download_batch
          : '${range.$1.toString().padLeft(2, '0')}'
                '-${range.$2.toString().padLeft(2, '0')}';
      chips.add(_miniChip(theme, label, icon: FushiIcons.collection));
    }
    if (_jimakuLoaded) {
      final ({int covered, int? total}) coverage = _jimakuCoverageFor(torrent);
      if (coverage.covered == 0) {
        chips.add(
          _miniChip(
            theme,
            t.anime_download_no_subs,
            foreground: scheme.outline,
          ),
        );
      } else {
        // 应有集数未知（整季包 / 剧场版）→ 只报实际能给出的条数，不报 `?`：
        // 徽标数必须与确认页字幕列表条数一致，否则「列表说有、点进去说无」。
        final String count = coverage.total == null
            ? '${coverage.covered}'
            : '${coverage.covered}/${coverage.total}';
        // 整季包的集号未经核对（见 [_subtitleEpisodesUnverified]）→ 加 `~`
        // 并退成中性配色，不画成「字幕齐了」的确定态。
        final bool unverified = _subtitleEpisodesUnverified(torrent);
        chips.add(
          _miniChip(
            theme,
            '${t.anime_download_subs_badge} ${unverified ? '~' : ''}$count',
            icon: FushiIcons.subtitles,
            foreground: unverified
                ? scheme.onSurfaceVariant
                : fushiAccentForeground(context),
          ),
        );
      }
    }
    return chips;
  }

  // ---- 阶段 3：确认推送 ----

  Widget _buildConfirmStage(ThemeData theme) {
    final NyaaTorrent torrent = _selectedTorrent!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            FushiIconButtonControl.filledTonal(
              tooltip: t.anime_download_back,
              icon: const FushiIcon(FushiIcons.back, size: 20),
              onPressed: _pushing ? null : _clearSelectedTorrent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                torrent.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.titleMediumEmphasized,
              ),
            ),
            ?_copyTorrentLinkButton(
              torrent,
              key: const ValueKey<String>('anime-download-confirm-copy-link'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        // BUG-1309：中段（手动搜索 → 条目选择器 → 语言 → 开关 → 字幕列表）是
        // **一个**可滚动区，不是两块互相抢高度的弹性块。此前条目选择器按自然高度
        // 排（上限 148），字幕列表拿剩下的 `Expanded`；`JimakuEntryPicker` 换成整宽
        // 卡片后剩余高度掉到 62px，说明行折行就直接 RenderFlex 溢出，列表被压成
        // 0 高度——用户在「确认推送」这一步反而看不到要下哪些字幕。收进单一滚动区
        // 后没有任何一块会被压成 0，底部按钮组仍然贴底。
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _buildJimakuManualSearch(theme),
                if (_jimakuEntries.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  // BUG-1309：不再套 `ConstrainedBox(maxHeight: 148)` + 内层滚动。
                  // 那个 148 的窗口本来只是为了给下面的字幕列表腾高度；中段整体可滚
                  // 之后它就成了纯负担——嵌套滚动，而且第二条起的卡片被 ClipRect 切掉
                  // 一半，连点都点不中（命中测试落在 RenderClipRect 上）。
                  JimakuEntryPicker(
                    entries: _jimakuEntries,
                    selectedEntryId: _selectedJimakuEntry?.id,
                    enabled: !_pushing && !_jimakuLoading,
                    onSelected: _selectJimakuEntry,
                  ),
                  const SizedBox(height: 8),
                  JimakuLanguagePicker(
                    selectedLanguage: _jimakuPreferredLanguage,
                    enabled: !_pushing && !_jimakuLoading,
                    onSelected: _selectJimakuLanguage,
                  ),
                ],
                const SizedBox(height: 4),
                if (_chosenSubs.isNotEmpty)
                  // BUG-1425：这是一个「设置开关」，不是候选行/字幕行/任务行——
                  // 本文件的 reviewed 豁免通篇只讲内容行，从没覆盖过开关。走共享
                  // MD3 开关行（与 games_library_page 同款收口）。
                  AdaptiveSettingsSwitchRow(
                    title: t.anime_download_include_subs,
                    value: _includeSubs,
                    onChanged: _pushing
                        ? null
                        : (bool value) => setState(() => _includeSubs = value),
                  ),
                _buildChosenSubsList(theme),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Builder(
          builder: (BuildContext context) {
            final NyaaTorrent torrent = _selectedTorrent!;
            final String? group = torrent.releaseGroup?.trim();
            final bool canSubscribe =
                !torrent.isBatch &&
                torrent.episode != null &&
                group != null &&
                group.isNotEmpty &&
                ref.read(appProvider).animeDownloadSubscriptionService != null;
            final Widget progressIcon = _pushing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: FushiCircularProgressIndicator(strokeWidth: 2),
                  )
                : const FushiIcon(FushiIcons.download);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    FushiOutlinedButton.icon(
                      onPressed: (_qbMissing || _pushing || !canSubscribe)
                          ? null
                          : () => _push(subscribe: true),
                      icon: const FushiIcon(FushiIcons.notifications),
                      label: Text(t.download_subscription_download_and_create),
                    ),
                    FushiFilledButton.icon(
                      onPressed: (_qbMissing || _pushing)
                          ? null
                          : () => _push(),
                      icon: progressIcon,
                      label: Text(t.anime_download_push),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  canSubscribe
                      ? t.download_subscription_choice_hint(
                          group: group,
                          resolution: torrent.resolution ?? '-',
                        )
                      : t.download_subscription_unavailable_hint,
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (canSubscribe && _selectedJimakuEntry != null)
                  Text(
                    '${t.video_jimaku_source}: '
                    '${_selectedJimakuEntry!.name}'
                    '${_jimakuPreferredLanguage == null ? '' : ' · '
                              '${jimakuLanguageLabel(_jimakuPreferredLanguage!)}'}',
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  /// 字幕手动搜索行：可编辑搜索词（预填罗马字，下拉可换日文原名/英文名）+
  /// 集号 + 搜索按钮。自动搜不到或命中错版时，用户改词/填集号重搜 Jimaku
  /// （i18n 复用视频字幕对话框同款 key）。
  Widget _buildJimakuManualSearch(ThemeData theme) {
    // BUG-1184：集号框宽度由 label 实测宽度决定，上限取整行宽的四成——所以需要
    // 先拿到整行可用宽。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) =>
          _buildJimakuManualSearchRow(theme, constraints.maxWidth),
    );
  }

  Widget _buildJimakuManualSearchRow(ThemeData theme, double rowWidth) {
    final AniListMedia? media = _selectedMedia;
    final List<String> titleOptions = media == null
        ? const <String>[]
        : _titleOptions(media);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: FushiTextFieldControl(
            controller: _jimakuQueryCtrl,
            decoration: InputDecoration(
              labelText: t.video_jimaku_query,
              isDense: true,
              // 标题候选下拉（≥2 个才显示）：罗马字/日文原名/英文名一键切换。
              // 选中即重搜——只改输入框文本不搜，用户看到的是「番剧名换了、下面
              // 的字幕来源纹丝不动」，会误判成功能坏了（BUG-1190）。
              suffixIcon: titleOptions.length < 2
                  ? null
                  : FushiPopupMenuButton<String>(
                      tooltip: t.video_jimaku_query,
                      icon: const FushiIcon(FushiIcons.dropDown),
                      onSelected: (String value) {
                        _jimakuQueryCtrl.text = value;
                        unawaited(_searchJimakuManual());
                      },
                      itemBuilder: (BuildContext context) =>
                          <PopupMenuEntry<String>>[
                            for (final String title in titleOptions)
                              PopupMenuItem<String>(
                                value: title,
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                    ),
            ),
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _searchJimakuManual(),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: jimakuEpisodeFieldWidth(
            context,
            t.video_jimaku_episode,
            rowWidth: rowWidth,
          ),
          child: FushiTextFieldControl(
            controller: _jimakuEpisodeCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: t.video_jimaku_episode,
              isDense: true,
            ),
            onSubmitted: (_) => _searchJimakuManual(),
          ),
        ),
        // 输入框改了但没搜时按钮转强调色：手改番剧名/集号后「下面没变」不是坏了，
        // 是还没触发搜索——把这件事显式画出来（BUG-1190）。
        ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[
            _jimakuQueryCtrl,
            _jimakuEpisodeCtrl,
          ]),
          builder: (BuildContext context, Widget? child) {
            final bool dirty =
                _jimakuQueryCtrl.text.trim().isNotEmpty &&
                _currentJimakuSearchInput() != _appliedJimakuSearch;
            return FushiIconButtonControl(
              tooltip: t.anime_download_search,
              icon: const FushiIcon(FushiIcons.search, size: 20),
              color: dirty ? theme.colorScheme.primary : null,
              onPressed: _jimakuLoading ? null : _searchJimakuManual,
            );
          },
        ),
      ],
    );
  }

  Widget _buildChosenSubsList(ThemeData theme) {
    // 字幕状态区分（不再「没搜就说无字幕」）：搜索中 / 缺 key / 出错 / 空。
    if (_jimakuLoading) {
      // 嵌在确认段中段的单一滚动区里（BUG-1309），骨架按内容撑高、不自滚。
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _buildResultsSkeleton(rows: 3, shrinkWrap: true),
      );
    }
    if (_jimakuNoKey) {
      // 缺 key 不是错误，是待办：走共享提示条（M3E tonal 底 / Apple 系统填充）。
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: FushiInlineNotice(
          icon: FushiIcons.key,
          message: t.anime_download_subs_need_key,
        ),
      );
    }
    if (_jimakuError) {
      return _buildErrorRetry(
        theme,
        t.anime_download_subs_failed,
        _retryJimaku,
      );
    }
    if (_chosenSubs.isEmpty) {
      // 季号校验拦下自动选中时**必然**落到这条空态分支（没条目 ⇒ 没文件 ⇒
      // 没字幕）。不能只说「无字幕」——那是静默：候选条目就在上面的 picker 里，
      // 只是没有一条季号对得上这个包。用与「集号未核对」同一排版的提示行说清
      // 原因，用户手选任意一条即可放行（手选不受本校验拦截）。
      final NyaaTorrent? blockedTorrent = _selectedTorrent;
      final bool seasonBlocked =
          blockedTorrent != null && _jimakuSeasonBlockedFor(blockedTorrent);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (seasonBlocked)
            _buildSubsHintRow(
              theme,
              FushiIcons.help,
              t.anime_download_subs_season_mismatch(
                season: blockedTorrent.season ?? 1,
              ),
            ),
          // 空态走共享占位（M3E 色块图标 + 弹入；Apple ContentUnavailableView）。
          FushiPlaceholderMessage(
            icon: FushiIcons.subtitles,
            message: t.anime_download_no_subs,
            action: FushiFilledButton.tonalIcon(
              onPressed: _retryJimaku,
              icon: const FushiIcon(FushiIcons.refresh, size: 18),
              label: Text(t.anime_download_retry),
            ),
          ),
        ],
      );
    }
    // 这份列表是**预览**（按种子标题猜的），不是最终会下的清单：真正配哪些
    // 字幕要等种子 add 之后按包内真实文件名反查（BUG-1206）。所以恒显示一行
    // 时序说明；整季包再叠一行「集号未核对」（PR#515 的不确定态表达仍然准确
    // ——选种这一刻确实没核对，根治只保证错配不会真的落到磁盘上）。
    final NyaaTorrent? torrent = _selectedTorrent;
    final bool unverified =
        torrent != null && _subtitleEpisodesUnverified(torrent);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _buildSubsHintRow(
          theme,
          FushiIcons.schedule,
          t.anime_download_subs_deferred,
        ),
        if (unverified)
          _buildSubsHintRow(
            theme,
            FushiIcons.help,
            t.anime_download_subs_episodes_unverified,
          ),
        _buildChosenSubsListView(theme),
      ],
    );
  }

  /// 字幕列表上方的说明行（时序 / 未核对共用同一排版）。
  Widget _buildSubsHintRow(ThemeData theme, IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          FushiIcon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChosenSubsListView(ThemeData theme) {
    // BUG-1309：由确认阶段中段那一个 `SingleChildScrollView` 统一滚动，本列表只
    // 按内容撑高（否则嵌套两层滚动，且高度不足时条目根本不构建 → 用户看不见）。
    // M3E：分段卡（首尾大圆角、行间 2）；行首集号放进 secondaryContainer 圆底。
    final ColorScheme scheme = theme.colorScheme;
    final bool glass = isGlassDesign(context);
    final bool eink = isEinkTheme(context);
    return FushiEntranceScope(
      replayKey: _chosenSubs,
      child: FushiGroupedList(
        children: <Widget>[
          for (int i = 0; i < _chosenSubs.length; i++)
            FushiStaggeredEntrance(
              index: i,
              child: Builder(
                builder: (BuildContext context) {
                  final (int? episode, JimakuFile file) = _chosenSubs[i];
                  final String? language = detectSubtitleLanguage(file.name);
                  return FushiListItem(
                    density: FushiListDensity.compact,
                    titleMaxLines: 2,
                    leading: Container(
                      width: 36,
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: glass || eink ? null : scheme.secondaryContainer,
                        border: eink ? Border.all(color: scheme.outline) : null,
                      ),
                      child: Text(
                        episode == null ? '—' : '$episode',
                        textAlign: TextAlign.center,
                        style: context.fushiType.labelMediumEmphasized.tabular
                            .copyWith(
                              color: glass || eink
                                  ? scheme.onSurfaceVariant
                                  : scheme.onSecondaryContainer,
                            ),
                      ),
                    ),
                    title: Text(file.name, style: theme.textTheme.bodySmall),
                    trailing: language == null
                        ? null
                        : _miniChip(theme, jimakuLanguageLabel(language)),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  // ---- 下载任务折叠区 ----

  @writesSyncKernelTable
  Widget _buildTasksSection(ThemeData theme) {
    return FushiExpansionTile(
      tilePadding: EdgeInsets.zero,
      shape: const Border(),
      collapsedShape: const Border(),
      leading: const FushiListLeadingIcon(
        FushiIcons.downloading,
        size: 32,
        iconSize: 18,
      ),
      title: Text(
        '${t.anime_download_tasks} (${_plans.length})',
        style: theme.textTheme.titleSmall,
      ),
      onExpansionChanged: (bool expanded) {
        if (expanded) unawaited(_reloadPlans());
      },
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 200),
          child: _plans.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: FushiInlineNotice(
                    icon: FushiIcons.downloading,
                    message: t.anime_download_no_tasks,
                  ),
                )
              : FushiEntranceScope(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _plans.length,
                    itemBuilder: fushiStaggeredItemBuilder(
                      (BuildContext context, int i) => FushiGroupedListItem(
                        key: ValueKey<String>('anime-plan:${_plans[i].id}'),
                        index: i,
                        count: _plans.length,
                        // 行本身内边距 4（它也嵌在统一任务卡的详情里），进分段卡再补 8。
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: _buildPlanRow(theme, _plans[i]),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: FushiTextButton.icon(
            onPressed: _refreshPlans,
            icon: const FushiIcon(FushiIcons.refresh, size: 18),
            label: Text(t.anime_download_refresh),
          ),
        ),
      ],
    );
  }

  /// 重试失败的计划：重推同一 magnet 走现有推送路径（prepareCategory +
  /// addTorrent 顺序/首尾块优先），成功后计划复位 downloading（重置计时，
  /// torrent-missing 超时从头算）。addTorrent 报失败但种子已在后端列表
  /// （入库失败类重试的常态——重复添加被后端拒绝）也算在下，交回轮询重走完成流程。
  /// 批量路径专用的暂停/恢复：失败**抛错**而不是弹 SnackBar。
  ///
  /// _togglePausePlan 在后端拒绝时只 _snack 一句就 return，对单条是合适的，但批量
  /// 走它会变成「先排队弹 10 条『操作失败』，最后再弹一条『已处理 10 项』」——
  /// 既刷屏又把失败计数骗成 0。抛出来交给 runDownloadTaskBatch 聚合。
  Future<void> _batchPausePlan(
    AnimeDownloadPlan plan, {
    required bool pause,
  }) async {
    if (!await _ensureBackendReady()) {
      throw StateError('torrent backend unavailable');
    }
    final AppModel appModel = ref.read(appProvider);
    final RoutedTorrentBackend backend = appModel.createTorrentBackend(
      effectiveTorrentConfig(appModel.qbConnectionConfig),
    );
    try {
      // 闸门问种子所在的那台（auto 落点翻转后旧任务可能在另一台上）。
      switch (await setTorrentPaused(backend, plan.id, pause: pause)) {
        case TorrentPauseOutcome.done:
          break;
        case TorrentPauseOutcome.unsupported:
          throw StateError('backend does not support pause control');
        case TorrentPauseOutcome.rejected:
          throw StateError('backend rejected pause/resume');
      }
    } finally {
      backend.close();
    }
    await _reloadPlans();
  }

  /// 批量路径专用的重试：后端没准备好时抛错而不是静默 return。
  Future<void> _batchRetryPlan(AnimeDownloadPlan plan) async {
    if (!await _ensureBackendReady()) {
      throw StateError('torrent backend unavailable');
    }
    await _retryPlan(plan);
  }

  /// 统一下载列表里一条 legacy 计划支持的批量动作。
  ///
  /// 四项在服务层本来就齐（pauseTorrent/resumeTorrent、_retryPlan 重新 addTorrent、
  /// deletePlan 含 deleteFiles），此前只是 [DownloadTaskEntry] 上没有槽位可填。
  /// 不填 setPriority：torrent 后端只有**文件级** priority，没有任务级调度优先级，
  /// 硬凑一个只会让批量「设为高优先级」对 legacy 行静默无效。
  @writesSyncKernelTable
  DownloadTaskActions _planActions(
    AnimeDownloadPlan plan,
    DownloadTaskStats? stats,
  ) {
    final AppModel appModel = ref.read(appProvider);
    final bool imported = plan.status == AnimeDownloadPlan.statusImported;
    final bool failed = plan.status == AnimeDownloadPlan.statusFailed;
    final TorrentPhase? observed = stats?.phase;
    final bool paused = observed == TorrentPhase.paused;
    // 后端不支持暂停控制时两个槽位都留 null——摆出来点了没反应比没有更糟。
    final bool pauseCapable = !imported && !failed && _pauseCapableFor(plan);
    // 计划仓库没装配（Profile 切换中 / 初始化未完成）时 _deletePlanResolved 会
    // 静默 return，批量却会把它记成「已处理」。删不了就别填槽位。
    final bool canDelete = appModel.animeDownloadPlanStore != null;
    // 删磁盘数据只能由下载后端执行，判据与单条删除确认框逐字一致。
    final bool canDeleteFiles =
        canDelete &&
        appModel.animeDownloadService != null &&
        effectiveTorrentConfig(appModel.qbConnectionConfig).isConfigured;
    return DownloadTaskActions(
      // pause / resume 都排除 failed：卡片上的暂停/恢复只在 downloading 时渲染
      // （见 _buildPlanRowInner），批量比卡片宽会变成「卡片上没有、批量却能做」。
      pause: pauseCapable && !imported && !failed && !paused
          ? () => _batchPausePlan(plan, pause: true)
          : null,
      resume: pauseCapable && !imported && !failed && paused
          ? () => _batchPausePlan(plan, pause: false)
          : null,
      retry: failed ? () => _batchRetryPlan(plan) : null,
      delete: canDelete
          ? ({required bool deleteFiles}) =>
                _deletePlanResolved(plan, deleteFiles: deleteFiles)
          : null,
      deletesFiles: canDeleteFiles,
    );
  }

  Future<void> _retryPlan(AnimeDownloadPlan plan) async {
    if (!await _ensureBackendReady()) return;
    final AppModel appModel = ref.read(appProvider);
    final AnimeDownloadPlanStore? store = appModel.animeDownloadPlanStore;
    if (store == null) {
      _snack(t.anime_download_store_unavailable);
      return;
    }
    final QbConnectionConfig config = effectiveTorrentConfig(
      appModel.qbConnectionConfig,
    );
    final TorrentBackend backend = appModel.createTorrentBackend(config);
    bool pushed = false;
    try {
      await backend.prepareCategory(config.category);
      pushed = await backend.addTorrent(
        plan.magnet,
        category: config.category,
        sequential: true,
        firstLastPiecePrio: true,
      );
      if (!pushed) {
        pushed =
            await findTorrentByHash(
              backend,
              plan.id,
              category: config.category,
            ) !=
            null;
      }
    } finally {
      backend.close();
    }
    if (!pushed) {
      _snack(t.anime_download_push_failed);
      return;
    }
    await store.save(
      plan.copyWith(
        status: AnimeDownloadPlan.statusDownloading,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    unawaited(appModel.animeDownloadService?.tick());
    _snack(t.anime_download_pushed);
    await _reloadPlans();
  }

  /// TODO-2481：这颗种子所在的那台后端是否支持暂停/恢复（内置引擎老 DLL 缺原语时
  /// 缺席）。问的是种子所在那台（[RoutedTorrentBackend.capabilitiesOf]），不是新任务
  /// 落点那一台：`auto` 落点翻转后，落点是能力全齐的 qB、种子却在旧 DLL 的内置引擎上
  /// 时，按落点放行的暂停只会被后端拒绝。不认识的种子按落点答（新任务就投在那里）。
  ///
  /// 能力是种子所在后端的运行期事实，对话框生命周期内按计划缓存；还没问到时先当
  /// 不支持（不摆按钮），后台一批问完再刷新。
  final Map<String, bool> _pauseCapableByPlan = <String, bool>{};
  final Set<String> _pauseProbeQueued = <String>{};
  bool _pauseProbeScheduled = false;

  bool _pauseCapableFor(AnimeDownloadPlan plan) {
    final bool? cached = _pauseCapableByPlan[plan.id];
    if (cached != null) return cached;
    if (!_backendReady) return false;
    if (_pauseProbeQueued.add(plan.id) && !_pauseProbeScheduled) {
      _pauseProbeScheduled = true;
      // build 期间只登记，问后端放到这一帧之后，同一帧里的计划合成一批。
      scheduleMicrotask(() => unawaited(_probePauseCapable()));
    }
    return false;
  }

  Future<void> _probePauseCapable() async {
    _pauseProbeScheduled = false;
    final List<String> ids = _pauseProbeQueued.toList(growable: false);
    _pauseProbeQueued.clear();
    if (ids.isEmpty || !mounted) return;
    final AppModel appModel = ref.read(appProvider);
    RoutedTorrentBackend? backend;
    Map<String, bool> resolved;
    try {
      backend = appModel.createTorrentBackend(
        effectiveTorrentConfig(appModel.qbConnectionConfig),
      );
      resolved = await probeTorrentPauseSupport(backend, ids);
    } on Object catch (error, stack) {
      // 问不出来就按不支持记下（不摆按钮），不留成未处理的异步错误、也不在下一次
      // build 里反复重问。与种子详情定不出后端时同一口径。
      ErrorLogService.instance.log(
        'AnimeDownloadDialog.probePauseCapable',
        error,
        stack,
      );
      resolved = <String, bool>{for (final String id in ids) id: false};
    } finally {
      backend?.close();
    }
    if (!mounted) return;
    setState(() => _pauseCapableByPlan.addAll(resolved));
  }

  /// TODO-2481：暂停/恢复单个任务；成功即踢一轮 tick 刷新快照与状态文本。
  Future<void> _togglePausePlan(
    AnimeDownloadPlan plan, {
    required bool pause,
  }) async {
    if (!await _ensureBackendReady()) return;
    final AppModel appModel = ref.read(appProvider);
    final RoutedTorrentBackend backend = appModel.createTorrentBackend(
      effectiveTorrentConfig(appModel.qbConnectionConfig),
    );
    TorrentPauseOutcome outcome;
    try {
      // 按钮只在能暂停时才摆，但缓存的能力位可能过期：动作前按种子所在那台再过一次闸门。
      outcome = await setTorrentPaused(backend, plan.id, pause: pause);
    } finally {
      backend.close();
    }
    if (outcome != TorrentPauseOutcome.done) {
      _snack(t.download_task_toggle_failed);
      return;
    }
    unawaited(appModel.animeDownloadService?.tick());
  }

  /// TODO-2481：显示状态 → i18n 文案；unknown 返回 null（该段不渲染）。
  String? _torrentStatusLabel(TorrentPhase status) {
    return switch (status) {
      TorrentPhase.downloading => t.download_task_status_downloading,
      TorrentPhase.seeding => t.download_task_status_seeding,
      TorrentPhase.finished => t.download_task_status_completed,
      TorrentPhase.paused => t.download_task_status_paused,
      TorrentPhase.queued => t.download_task_status_queued,
      TorrentPhase.stalled => t.download_task_status_stalled,
      TorrentPhase.checking => t.download_task_status_checking,
      TorrentPhase.metadata => t.download_task_status_metadata,
      TorrentPhase.moving => t.download_task_status_moving,
      TorrentPhase.error => t.download_task_status_error,
      TorrentPhase.unknown => null,
    };
  }

  /// 单条任务行（[FushiListItem] compact，自动接焦点系统）。
  ///
  /// - 下载中：轮询服务透传的真实进度（[AnimeDownloadService.downloadProgress]）
  ///   渲染确定进度环 + 行内百分比；进度未知（服务未接/后端未上列表）回退
  ///   不定进度环。eink 一律静态图标（转圈=墨水屏残影）。
  /// - 失败：failReason 直接显示为 subtitle 第二行（error 色，触屏/键盘/手柄
  ///   可读，不再只藏 hover Tooltip）+ trailing 重试按钮。
  @writesSyncKernelTable
  Widget _buildPlanRow(ThemeData theme, AnimeDownloadPlan plan) {
    if (plan.status == AnimeDownloadPlan.statusDownloading) {
      final AnimeDownloadService? service = ref
          .read(appProvider)
          .animeDownloadService;
      if (service != null) {
        // BUG-1296：百分比与确定进度环只认 [AnimeDownloadService.downloadProgress]
        // ——它是恒发布的规范通道。BUG-1294 的速度/流量走 downloadStats，只是**增强
        // 位**：拿不到观测值时少一截后缀即可，不能把百分比一起吞掉（`_importNowUnlocked`
        // 那条路径就会短暂只发进度不发观测值）。
        return ValueListenableBuilder<Map<String, double>>(
          valueListenable: service.downloadProgress,
          builder: (BuildContext context, Map<String, double> progress, _) =>
              ValueListenableBuilder<Map<String, DownloadTaskStats>>(
                valueListenable: service.downloadStats,
                builder:
                    (
                      BuildContext context,
                      Map<String, DownloadTaskStats> stats,
                      _,
                    ) => _buildPlanRowInner(
                      theme,
                      plan,
                      progress[plan.id],
                      stats[plan.id],
                    ),
              ),
        );
      }
    }
    return _buildPlanRowInner(theme, plan, null, null);
  }

  @writesSyncKernelTable
  Widget _buildPlanRowInner(
    ThemeData theme,
    AnimeDownloadPlan plan,
    double? progress,
    DownloadTaskStats? stats,
  ) {
    final ColorScheme scheme = theme.colorScheme;
    final bool eink = isEinkTheme(context);
    final bool downloading = plan.status == AnimeDownloadPlan.statusDownloading;
    final bool failed = plan.status == AnimeDownloadPlan.statusFailed;
    // M3E 行首：状态落在形状底色块里——完成 = primary 圆、失败 = error 色块
    // （Apple 落系统绿 / 系统红方块）；下载中是同尺寸的进度环（确定 / 不定），
    // 墨水屏一律静态图标（转圈 = 墨水屏残影）。
    final Widget statusIcon = switch (plan.status) {
      AnimeDownloadPlan.statusImported => FushiListLeadingIcon(
        FushiIcons.success,
        size: 36,
        iconSize: 20,
        tone: isGlassDesign(context)
            ? FushiCardTone.tertiary
            : FushiCardTone.primary,
      ),
      AnimeDownloadPlan.statusFailed => const FushiListLeadingIcon(
        FushiIcons.error,
        size: 36,
        iconSize: 20,
        tone: FushiCardTone.error,
        shape: FushiLeadingShape.square,
      ),
      _ =>
        eink
            ? const FushiListLeadingIcon(
                FushiIcons.downloading,
                size: 36,
                iconSize: 20,
              )
            : SizedBox(
                width: 36,
                height: 36,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: FushiCircularProgressIndicator(
                    strokeWidth: 3,
                    value: progress,
                  ),
                ),
              ),
    };
    // BUG-1294：进度百分比之外补速度与累计流量（单位串是纯数字/符号，无需
    // i18n key）。速率为 0 时仍显示（「0 B/s 卡住了」本身就是有效信息）。
    // BUG-1296：百分比只依赖 progress；观测值缺席就只渲染百分比，不整条消失。
    // TODO-2481：再补状态文本 / ETA / 分享率 —— 三者都是增强位，算不出
    // （未知词 / 零速度 / 零分母）就整段不渲染，绝不把百分比一起吞掉。
    final TorrentPhase? displayStatus = stats?.phase;
    final String? statusLabel = displayStatus == null
        ? null
        : _torrentStatusLabel(displayStatus);
    final String? etaText = stats == null
        ? null
        : formatTorrentEta(
            amountLeft: stats.amountLeft,
            downRateBps: stats.downRateBps,
          );
    final String? ratioText = stats == null
        ? null
        : formatShareRatio(
            uploadedBytes: stats.uploadedBytes,
            downloadedBytes: stats.downloadedBytes,
          );
    final String? progressText = (downloading && progress != null)
        ? <String>[
            '${(progress * 100).toStringAsFixed(0)}%',
            if (statusLabel != null) statusLabel,
            if (stats != null) ...<String>[
              '↓ ${FushiByteFormat.speed(stats.downRateBps.toDouble())}',
              '↑ ${FushiByteFormat.speed(stats.upRateBps.toDouble())}',
              FushiByteFormat.bytes(stats.downloadedBytes),
            ],
            if (etaText != null) '${t.download_task_eta} $etaText',
            if (ratioText != null) '${t.download_task_ratio} $ratioText',
          ].join(' · ')
        : null;
    final String? failReason =
        (failed && (plan.failReason?.isNotEmpty ?? false))
        ? describeAnimeDownloadFailReason(plan.failReason!)
        : null;
    // 字幕的时序对用户是可见的（BUG-1206）：推送时不再预下字幕，所以必须在这里
    // 说清「还没配」「没配上」，否则用户会以为字幕功能没了。
    // resolved / none 不占行——前者字幕已经贴成 sidecar，后者用户压根没要字幕。
    final (String, Color)? subtitleNote = switch (plan.subtitleStatus) {
      AnimeDownloadPlan.subtitlePending => (
        t.anime_download_subs_pending,
        scheme.onSurfaceVariant,
      ),
      // BUG-1696 起 unavailable 不再是终态：还排得上 backoff 重试的说「稍后自动
      // 重试」，重试次数用完了才说「未匹配到（可手动补）」。两种对用户是完全不同
      // 的处境——前者什么都不用做，后者要么手动补要么改条目。
      AnimeDownloadPlan.subtitleUnavailable => (
        plan.subtitleRetryPossible
            ? t.anime_download_subs_retrying
            : t.anime_download_subs_unmatched,
        scheme.tertiary,
      ),
      _ => null,
    };
    return FushiListItem(
      density: FushiListDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      // TODO-2482：行点击 = 打开任务详情（四 tab）。详情对话框自己探测
      // 后端能力并降级，这里不做前置门槛。
      onTap: () => _openTaskDetail(plan),
      subtitleMaxLines: plan.importedEarly ? 5 : 3,
      // BUG-1184：番剧名 + 种子名都很长，而这一行右侧还挂着最多 3 个操作按钮，窄屏
      // 上标题只剩百来像素。行高自由（在可滚动列表里，只有 minHeight 下限），放宽到
      // 两行；种子名同样从死板的单行放宽到两行。
      titleMaxLines: 2,
      leading: statusIcon,
      title: Text(plan.seriesTitle),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            plan.torrentTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
          if (progressText != null)
            Text(progressText, maxLines: 1, style: theme.textTheme.bodySmall),
          if (plan.importedEarly)
            Text(
              t.anime_download_streaming_ready,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
            ),
          if (subtitleNote != null)
            Text(
              subtitleNote.$1,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: subtitleNote.$2,
              ),
            ),
          if (failReason != null)
            Text(
              failReason,
              // 入库被挡下的原因带补救说明（BUG-2775），两行放不下。
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // TODO-2481：暂停/恢复（仅后端具备该能力时显示）。图标随当前
          // 状态切换；操作成功由 tick 刷出新状态，无本地乐观态。
          if (downloading && _pauseCapableFor(plan))
            if (displayStatus == TorrentPhase.paused)
              FushiIconButton(
                tooltip: t.download_task_resume,
                icon: FushiIcons.play,
                size: 20,
                onTap: () => _togglePausePlan(plan, pause: false),
              )
            else
              FushiIconButton(
                tooltip: t.download_task_pause,
                icon: FushiIcons.pause,
                size: 20,
                onTap: () => _togglePausePlan(plan, pause: true),
              ),
          if (downloading && !plan.importedEarly)
            FushiIconButton(
              tooltip: t.anime_download_play_now,
              icon: FushiIcons.playCircle,
              size: 20,
              onTap: () => _playNow(plan),
            ),
          if (failed)
            FushiIconButton(
              tooltip: t.anime_download_retry,
              icon: FushiIcons.refresh,
              size: 20,
              onTap: () => _retryPlan(plan),
            ),
          FushiIconButton(
            tooltip: t.anime_download_relocate,
            icon: FushiIcons.moveFile,
            size: 20,
            onTap: () => _relocatePlan(plan),
          ),
          FushiIconButton(
            tooltip: t.anime_download_delete,
            icon: FushiIcons.delete,
            size: 20,
            onTap: () => _deletePlan(plan),
          ),
        ],
      ),
    );
  }

  /// TODO-2482：打开任务详情对话框（入口 = 任务行点击）。
  void _openTaskDetail(AnimeDownloadPlan plan) {
    showAppDialog<void>(
      context: context,
      builder: (BuildContext context) => TorrentTaskDetailDialog(
        plan: plan,
        networkIssue: ref.read(appProvider).torrentNetworkIssue,
      ),
    );
  }

  @writesSyncKernelTable
  Widget _buildTasksPage(ThemeData theme) {
    final DownloadTasksBuilder? tasksBuilder = widget.tasksBuilder;
    if (tasksBuilder != null) {
      Widget buildEntries(
        Map<String, double> progress,
        Map<String, DownloadTaskStats> stats,
      ) {
        return tasksBuilder(context, <DownloadTaskEntry>[
          for (final AnimeDownloadPlan plan in _plans)
            animeDownloadTaskEntry(
              plan: plan,
              progress: progress[plan.id],
              stats: stats[plan.id],
              // torrent 侧四项服务层本来就有，此前只是 Entry 上没有槽位可填，
              // 于是统一列表里的 legacy 行既进不了批量重试也进不了批量清理。
              // 优先级不填：后端只有文件级 priority，没有任务级调度优先级。
              actions: _planActions(plan, stats[plan.id]),
              builder: (BuildContext context) => DownloadTaskCard(
                key: ValueKey<String>('legacy-plan:${plan.id}'),
                taskId: 'legacy-plan:${plan.id.trim().toLowerCase()}',
                // 旧番剧下载计划全是 BT（Nyaa 磁力 / 通用磁力）。
                method: DownloadTransferMethod.torrent,
                externalSource: true,
                title: plan.seriesTitle.isEmpty
                    ? plan.torrentTitle
                    : plan.seriesTitle,
                subtitle: animeDownloadPlanSubtitle(plan),
                status: plan.status == AnimeDownloadPlan.statusImported
                    ? t.download_task_status_completed
                    : plan.status == AnimeDownloadPlan.statusFailed
                    ? t.download_task_status_error
                    : _torrentStatusLabel(
                            stats[plan.id]?.phase ?? TorrentPhase.unknown,
                          ) ??
                          t.download_task_status_downloading,
                progress: plan.status == AnimeDownloadPlan.statusImported
                    ? 1
                    : progress[plan.id],
                details: _buildPlanRow(Theme.of(context), plan),
              ),
            ),
        ]);
      }

      final AnimeDownloadService? service = ref
          .read(appProvider)
          .animeDownloadService;
      if (service == null) return buildEntries(const {}, const {});
      return ValueListenableBuilder<Map<String, double>>(
        valueListenable: service.downloadProgress,
        builder: (BuildContext context, Map<String, double> progress, _) =>
            ValueListenableBuilder<Map<String, DownloadTaskStats>>(
              valueListenable: service.downloadStats,
              builder:
                  (
                    BuildContext context,
                    Map<String, DownloadTaskStats> stats,
                    _,
                  ) => buildEntries(progress, stats),
            ),
      );
    }
    return FushiRefreshIndicator(
      onRefresh: _refreshPlans,
      child: _plans.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(24),
              children: <Widget>[
                const SizedBox(height: 72),
                FushiPlaceholderMessage(
                  icon: FushiIcons.downloading,
                  message: t.anime_download_no_tasks,
                ),
              ],
            )
          : FushiEntranceScope(
              child: ListView.builder(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                itemCount: _plans.length,
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int index) => FushiGroupedListItem(
                    key: ValueKey<String>('anime-plan:${_plans[index].id}'),
                    index: index,
                    count: _plans.length,
                    // 行本身内边距 4（它也嵌在统一任务卡的详情里），进分段卡再补 8。
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: _buildPlanRow(theme, _plans[index]),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  @override
  @writesSyncKernelTable
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    if (widget.tasksOnly) {
      // 统一任务列表自己按页边（spacing.page）排版，这里不再叠一层内边距。
      return _buildTasksPage(theme);
    }
    final String stageId;
    final Widget stage;
    if (_selectedMedia == null) {
      stageId = 'search';
      stage = _buildAnimeSearchStage(theme);
    } else if (_selectedTorrent == null) {
      stageId = 'torrents';
      stage = _buildTorrentStage(theme);
    } else {
      stageId = 'confirm';
      stage = _buildConfirmStage(theme);
    }
    // 阶段切换（搜番 → 选种 → 确认）：新阶段整块错峰进场（淡入走 effects、上移
    // 走 M3E spatial 弹簧；墨水屏 / 减弱动态效果下瞬间到位）。键随阶段变，旧阶段
    // 直接卸下，不与新阶段叠放（旧阶段的列表 builder 读的是已清空的状态）。
    final Widget animatedStage = FushiStaggeredEntrance(
      key: ValueKey<String>('anime-download-stage:$stageId'),
      index: 0,
      child: stage,
    );

    // 内联模式：直接铺进「下载」页（Scaffold body 给有界高度，Expanded 分配空间、
    // 各阶段内部 ListView 正常滚动）。无外框、无标题（页头已有）、无取消。
    if (widget.embedded) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (_qbMissing) _buildQbHintBanner(theme),
            if (_showJimakuKeyField) _buildJimakuKeyField(),
            Expanded(child: animatedStage),
            if (widget.showTasks) const SizedBox(height: 4),
            if (widget.showTasks) _buildTasksSection(theme),
          ],
        ),
      );
    }

    // 对话框 / 弹层共用同一个 M3E 外壳 [FushiModalSheetFrame]：放在
    // [FushiDialogFrame]（圆角 28）或 [adaptiveModalSheet] 宽屏浮动面板里时出
    // 居中的图标徽标（形状库饼干底）+ 标题；窄屏底部弹层出左对齐头部；Apple 设计
    // 系统出 macOS / iOS sheet 头部。
    // scrollable:false：外框给整个对话框有界高度，body 的 Expanded 正常分配空间、
    // 各阶段内部 ListView 正常滚动（同 JimakuSubtitleDialog 的 BUG-279 不变量）。
    final Widget frame = FushiModalSheetFrame(
      title: t.anime_download_title,
      leadingIcon: FushiIcons.download,
      maxHeightFactor: widget.sheet ? 0.92 : null,
      bodyPadding: const EdgeInsets.symmetric(horizontal: 24),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_qbMissing) _buildQbHintBanner(theme),
          if (_showJimakuKeyField) _buildJimakuKeyField(),
          Expanded(child: animatedStage),
          if (widget.showTasks) const SizedBox(height: 4),
          if (widget.showTasks) _buildTasksSection(theme),
          const SizedBox(height: 8),
        ],
      ),
      footer: FushiTextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t.dialog_cancel),
      ),
    );
    if (widget.sheet) return frame;
    return FushiDialogFrame(
      maxWidth: 720,
      maxHeightFactor: 0.86,
      scrollable: false,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: frame,
    );
  }
}

/// TODO-1961-e：用户在改名/移动对话框里做出的选择。
class _RelocateChoice {
  const _RelocateChoice.move(this.value)
    : isMove = true,
      fileIndex = null,
      currentRelativePath = null;

  const _RelocateChoice.rename({
    required this.value,
    required int this.fileIndex,
    required String this.currentRelativePath,
  }) : isMove = false;

  /// true = 移动整个种子到 [value]（新 save_path）；false = 把某个文件改成 [value]。
  final bool isMove;

  /// 移动 = 目标目录绝对路径；改名 = 种子内新相对路径。
  final String value;

  /// 改名时的文件下标（移动时为 null）。
  final int? fileIndex;

  /// 改名时该文件当前的种子内相对路径（移动时为 null）。
  final String? currentRelativePath;
}

/// 改名 / 移动对话框：上半是「移动整个任务到某目录」，下半是逐文件改名。
///
/// 刻意**不**做成两个入口：用户想的是「整理这个下载」，移动和改名是同一件事的
/// 两个面，放一个弹窗里他一眼能看到自己有哪些文件、现在在哪。
class _RelocateDialog extends StatefulWidget {
  const _RelocateDialog({required this.snapshot, required this.files});

  final TorrentSnapshot snapshot;
  final List<TorrentFileEntry> files;

  @override
  State<_RelocateDialog> createState() => _RelocateDialogState();
}

class _RelocateDialogState extends State<_RelocateDialog> {
  /// 逐文件的改名输入框（key = 文件下标），初值 = 当前种子内相对路径。
  late final Map<int, TextEditingController> _controllers =
      <int, TextEditingController>{
        for (final TorrentFileEntry f in widget.files)
          f.index: TextEditingController(text: f.name),
      };

  @override
  void dispose() {
    for (final TextEditingController c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDestination() async {
    // 迁移目标目录长期承载下载文件，必须是真实路径（见 pickRealDirectoryPath）。
    final String? picked = await pickRealDirectoryPath(
      context: context,
      appModel: ProviderScope.containerOf(
        context,
        listen: false,
      ).read(appProvider),
      dialogTitle: t.anime_download_relocate_pick_folder,
    );
    if (picked == null || picked.trim().isEmpty || !mounted) return;
    Navigator.pop(context, _RelocateChoice.move(picked.trim()));
  }

  void _submitRename(TorrentFileEntry file) {
    final String next = _controllers[file.index]?.text.trim() ?? '';
    if (next.isEmpty) return;
    Navigator.pop(
      context,
      _RelocateChoice.rename(
        value: next,
        fileIndex: file.index,
        currentRelativePath: file.name,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return FushiAlertDialog(
      // M3E：图标徽标（形状库饼干底），Apple 下退成单色图标。
      icon: const FushiIcon(FushiIcons.moveFile),
      title: Text(t.anime_download_relocate),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // 为什么必须在 app 里改名，而不是去资源管理器 —— 说清楚，否则用户
            // 改完再来问「怎么做种断了」。
            Text(
              t.anime_download_relocate_hint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              t.anime_download_relocate_move_title,
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Text(widget.snapshot.savePath, style: theme.textTheme.bodySmall),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: FushiFilledButton.tonalIcon(
                onPressed: _pickDestination,
                icon: const FushiIcon(FushiIcons.folderOpen, size: 18),
                label: Text(t.anime_download_relocate_pick_folder),
              ),
            ),
            if (widget.files.isNotEmpty) ...<Widget>[
              const FushiDividerControl(height: 28),
              Text(
                t.anime_download_relocate_rename_title,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              for (final TorrentFileEntry file in widget.files)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: FushiTextFieldControl(
                          controller: _controllers[file.index],
                          decoration: const InputDecoration(
                            isDense: true,
                            border: FushiOutlinedFieldBorder(),
                          ),
                          onSubmitted: (_) => _submitRename(file),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FushiIconButton(
                        tooltip: t.anime_download_relocate_rename_title,
                        icon: FushiIcons.rename,
                        size: 20,
                        onTap: () => _submitRename(file),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.dialog_cancel),
        ),
      ],
    );
  }
}
