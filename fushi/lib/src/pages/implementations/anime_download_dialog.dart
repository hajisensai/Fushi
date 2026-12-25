import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/media/downloads/torrent_download_actions.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_policy.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        MediaSourceRow,
        NativeLibraryUnavailableError,
        VideoDownloadSubtitlePin,
        VideoSubtitlePinProvider;
import 'package:fushi_engine/media/torrent/nyaa_resource_provider.dart'
    show
        NyaaResourceCandidate,
        kNyaaResourceProviderDefaultPriority,
        kNyaaResourceProviderId;
import 'package:fushi_engine/media/torrent/video_resource_provider.dart'
    show VideoResourceCandidate;
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart'
    show VideoMediaReference;
import 'package:fushi_engine/media/video/download/video_discovery_selection.dart';
import 'package:fushi_engine/media/video/download/video_discovery_submit.dart'
    show createLocalVideoDownloadSubscription, enqueueLocalVideoDownload;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart'
    show VideoDownloadBackendTarget;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart'
    show VideoDownloadSubscriptionService;
import 'package:fushi/src/media/video/airing_discovery_mapping.dart'
    show videoMediaReferenceFromAniList;
import 'package:fushi/src/pages/implementations/managed_video_source_prompt.dart'
    show promptManagedVideoSourceSetup;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/pages/implementations/download_notice.dart';
import 'package:fushi/src/pages/implementations/bt_site_settings_route.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

import 'package:fushi/src/media/torrent/anime_download_matching.dart';
import 'package:fushi_engine/utils/net/download_timeouts.dart'
    show kDownloadDiscoveryTimeout;
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/media/video/anilist_failure_notice.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/jimaku_api_key_field.dart';
import 'package:fushi/src/pages/implementations/jimaku_entry_picker.dart';
import 'package:fushi/src/pages/implementations/download_backend_setup_dialog.dart';
import 'package:fushi/src/pages/implementations/browse/browse_download_settings_page.dart';
import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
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
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/header_scroll_split.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 「番剧下载」选种对话框：搜番（AniList）→ 选种（Nyaa）→ 确认字幕（Jimaku）→
/// 交给下载管线（任务在下载页统一列表里；下完整理进受管视频来源并刮削入库）。
///
/// 分节渐进式（同 [JimakuSubtitleDialog] 的节奏）：三个阶段互斥展示（搜番结果 /
/// 种子列表 / 确认推送）；任务本身只在下载页的统一任务列表里。所有网络操作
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
  String? initialSearchQuery,
  AniListMedia? initialMedia,
  int? initialEpisode,
}) {
  return adaptiveModalSheet<void>(
    context: context,
    builder: (BuildContext context) => AnimeDownloadDialog(
      sheet: true,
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
    this.initialSearchQuery,
    this.initialMedia,
    this.initialEpisode,
    this.sheet = false,
    @visibleForTesting this.debugInitialMedia,
    @visibleForTesting this.debugInitialTorrent,
    @visibleForTesting this.debugNyaaMinRequestInterval,
  });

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
    with
        FushiPagePlaceholders<AnimeDownloadDialog>,
        StateResourceScope<AnimeDownloadDialog> {
  final TextEditingController _animeQueryCtrl = TextEditingController();
  final TextEditingController _nyaaQueryCtrl = TextEditingController();
  late final TextEditingController _jimakuKeyCtrl;

  /// 字幕手动搜索：搜索词（选番后预填自动推导标题，可编辑）+ 可选集号，
  /// 供自动搜不到时手改重搜 Jimaku（BUG-896 后续：加手动入口）。
  final TextEditingController _jimakuQueryCtrl = TextEditingController();
  final TextEditingController _jimakuEpisodeCtrl = TextEditingController();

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

  /// 用户亲手动过字幕区（手选条目 / 手动重搜 / 改语言）：这时当前条目 + 语言就是他要
  /// 的字幕，入队时作为任务的钉选交给下载管线（[_subtitlePin]，拍板台
  /// `design-b3-n1-jimaku-pin`）。没动过就不钉，管线照全局字幕语言 + 作品身份自动
  /// 匹配（多来源、可回退），比钉死一条自动选的条目更稳。换番（[_selectMedia]）清掉。
  bool _jimakuChosenByUser = false;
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

  @override
  void initState() {
    super.initState();
    final AppModel appModel = ref.read(appProvider);
    _jimakuKeyCtrl = TextEditingController(
      text: appModel.prefsRepo.jimakuApiKey,
    );
    _showJimakuKeyField = appModel.prefsRepo.jimakuApiKey.trim().isEmpty;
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
      schedulePostFrame((_) {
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
      schedulePostFrame((_) {
        if (mounted) unawaited(_searchAnime());
      });
    }
  }

  @override
  void dispose() {
    _torrentRequestGeneration++;
    _activeNyaaClient?.close();
    _activeNyaaClient = null;
    _animeQueryCtrl.dispose();
    _nyaaQueryCtrl.dispose();
    _jimakuKeyCtrl.dispose();
    _jimakuQueryCtrl.dispose();
    _jimakuEpisodeCtrl.dispose();
    super.dispose();
  }

  /// 下载后端是否就绪（推送按钮禁用条件；浏览选种不禁）。默认（auto）在桌面
  /// 走内置引擎、开箱即用；只有显式外接 qb 且没填地址才算未就绪。
  bool get _backendReady => torrentBackendReady(ref.read(appProvider));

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
      _jimakuChosenByUser = false;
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

  /// 展示层过滤后的结果：先按包形态（合集 / 单集），再按「本集」集号。判据只有
  /// [TorrentEpisodeScope]（[NyaaTorrent.episodeScope]，控制通道资源搜索的 `pack` /
  /// `episode` 过滤同一个）：区间按区间覆盖、整季包与解析不出集号的发布保守保留。
  List<NyaaTorrent> get _visibleTorrents {
    final int? episode = _episodeScope;
    if (_packScope == _TorrentPackScope.all && episode == null) {
      return _torrents;
    }
    return <NyaaTorrent>[
      for (final NyaaTorrent torrent in _torrents)
        if (_matchesScope(torrent.episodeScope, episode)) torrent,
    ];
  }

  bool _matchesScope(TorrentEpisodeScope scope, int? episode) {
    final bool packOk = switch (_packScope) {
      _TorrentPackScope.all => true,
      _TorrentPackScope.batch => scope.isPack,
      _TorrentPackScope.single => !scope.isPack,
    };
    return packOk && (episode == null || scope.covers(episode));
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
    setState(() {
      _appliedJimakuSearch = _currentJimakuSearchInput();
      _jimakuChosenByUser = true;
    });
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
    final String apiKey = ref
        .read(preferencesRepositoryProvider)
        .jimakuApiKey
        .trim();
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
    } on NativeLibraryUnavailableError {
      rethrow;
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
    _jimakuChosenByUser = true;
    await _loadJimakuFilesFor(entry);
  }

  /// 入队时交给下载管线的字幕条目钉选：用户动过字幕区（[_jimakuChosenByUser]）且眼下
  /// 有选中的条目时，钉「这个 Jimaku 条目 + 选中的语言」（选「全部」= 只钉条目，语言照
  /// 全局字幕语言）。管线字幕阶段只在这个条目里按包内真实文件名对位，订阅派生的每一集
  /// 也继承它。
  VideoDownloadSubtitlePin? get _subtitlePin {
    final JimakuEntry? entry = _selectedJimakuEntry;
    if (!_jimakuChosenByUser || entry == null) return null;
    return VideoDownloadSubtitlePin(
      provider: VideoSubtitlePinProvider.jimaku,
      entryId: '${entry.id}',
      language: _jimakuPreferredLanguage,
    );
  }

  /// 切到条目 [entry] 并拉它的文件列表 → 重建索引 → 刷新已选种子的字幕命中。
  /// 手选（[_selectJimakuEntry]）与选种后的季号复核（[_selectTorrent]）共用。
  Future<void> _loadJimakuFilesFor(JimakuEntry entry) async {
    final AniListMedia? media = _selectedMedia;
    if (media == null) return;
    final String apiKey = ref
        .read(preferencesRepositoryProvider)
        .jimakuApiKey
        .trim();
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
      _jimakuChosenByUser = true;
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
      .read(preferencesRepositoryProvider)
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

  /// [torrent] 作为下载管线资源候选（入队与订阅判据共用这一份）。
  VideoResourceCandidate _resourceFor(NyaaTorrent torrent) =>
      NyaaResourceCandidate(
        torrent,
        _animeSite?.id ?? kNyaaResourceProviderId,
        kNyaaResourceProviderDefaultPriority,
      );

  /// 「下载并订阅」的严格订阅规则；null = 不能订阅。按钮是否可用与 [_push] 实际建订阅
  /// 用的是这同一个判据：合集没有下一集可追、认不出集号无从定起点、版本证据不够
  /// （[deriveStrictVideoSubscriptionFilter]：Nyaa 要字幕组 + 分辨率）、订阅服务不在。
  StrictVideoSubscriptionFilter? _subscriptionFilterFor(NyaaTorrent torrent) {
    if (torrent.isBatch || torrent.episode == null) return null;
    if (ref
            .read(appProvider)
            .downloadCenter
            .full
            .videoDownloadSubscriptionService ==
        null) {
      return null;
    }
    return deriveStrictVideoSubscriptionFilter(_resourceFor(torrent));
  }

  /// 入队下载：选中的发布交给下载管线（与发现页资源搜索同一个
  /// [enqueueLocalVideoDownload]，任务出现在下载页的统一任务列表里）。勾了
  /// 「下载并订阅」时再按这条发布的版本证据建一条严格订阅（同发现页订阅）。
  ///
  /// 字幕**不在这一刻下载**（BUG-1206）：此刻手上只有 Nyaa 标题，包里到底有哪些
  /// 文件要等种子元数据才知道。勾了字幕就按 best-effort 入队，管线的字幕阶段
  /// 按包内真实视频文件名逐集反查，集号与条数是事实而非猜测。用户在本页手选过
  /// Jimaku 条目 / 语言时，这份选择作为钉选（[_subtitlePin]）随任务与订阅落库，
  /// 管线只在这个条目里对位；没动过就照全局字幕语言自动匹配（Jimaku 在字幕来源里）。
  Future<void> _push({bool subscribe = false}) async {
    final AppModel appModel = ref.read(appProvider);
    final NyaaTorrent? torrent = _selectedTorrent;
    final AniListMedia? media = _selectedMedia;
    if (!_backendReady) return;
    if (torrent == null || media == null || _pushing) return;
    final VideoDownloadPipelineService? pipeline =
        appModel.downloadCenter.full.videoDownloadPipelineService;
    if (pipeline == null) {
      _snack(t.download_backend_embedded_service_unavailable);
      return;
    }
    if (torrent.infoHash.trim().isEmpty) {
      // RSS 缺 infoHash：管线按 (后端, infohash) 判重与追踪，缺了无从下载。
      _snack(t.download_request_failed);
      return;
    }
    // BT 是 P2P：先说明（勾过「不再提示」就跳过），取消 = 这次不下。
    if (!await confirmP2pDownloadNotice(context) || !mounted) return;
    // 管线把视频整理进受管视频来源：没有落地文件夹就先引导建一个（BUG-1872）。
    final MediaSourceRow? source = await _targetVideoSource(appModel);
    if (source == null || !mounted) return;
    // 首次下载：弹一次「上传/做种」提示（默认关上传、询问是否开启+配限速/时长/
    // 分享率）。仅内置引擎相关（外接 qb 自管上传）；展示后置 flag 不再弹。
    await maybeShowTorrentUploadConsent(context, appModel);
    if (!mounted) return;
    setState(() => _pushing = true);

    final VideoMediaReference reference = videoMediaReferenceFromAniList(media);
    final VideoResourceCandidate resource = _resourceFor(torrent);
    final VideoDiscoveryDownloadSelection selection =
        VideoDiscoveryDownloadSelection(
          media: reference,
          resource: resource,
          source: source,
          subtitlePolicy: _includeSubs
              ? VideoDownloadSubtitlePolicy.bestEffort
              : VideoDownloadSubtitlePolicy.none,
          subtitlePin: _includeSubs ? _subtitlePin : null,
        );
    final StrictVideoSubscriptionFilter? filter = subscribe
        ? _subscriptionFilterFor(torrent)
        : null;
    final VideoDownloadBackendTarget target;
    try {
      target = await appModel.downloadCenter.full
          .currentVideoDownloadBackendTarget();
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('AnimeDownloadDialog.enqueue', error, stack);
      if (mounted) {
        setState(() => _pushing = false);
        _snack(t.download_request_failed);
      }
      return;
    }
    try {
      await enqueueLocalVideoDownload(
        pipeline: pipeline,
        coverUrl: media.coverUrl,
        selection: selection,
        target: target,
      );
    } on VideoDownloadAlreadyQueued {
      // 这条发布已经在队列里：只下载就到此为止；要订阅的照样往下建订阅——上次可能
      // 正是订阅没建成（下面的失败分支），用户再点一次「下载并订阅」就是在补它。
      if (filter == null) {
        if (mounted) {
          setState(() => _pushing = false);
          _snack(t.download_selection_already_queued);
        }
        return;
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('AnimeDownloadDialog.enqueue', error, stack);
      if (mounted) {
        setState(() => _pushing = false);
        _snack(t.download_request_failed);
      }
      return;
    }
    // 判据与按钮可用性同源（[_subscriptionFilterFor]）：按钮能点，这里就一定建。
    final VideoDownloadSubscriptionService? subscriptionService =
        appModel.downloadCenter.full.videoDownloadSubscriptionService;
    if (filter != null && subscriptionService != null) {
      try {
        await createLocalVideoDownloadSubscription(
          database: appModel.database,
          reference: reference,
          coverUrl: media.coverUrl,
          selection: VideoDiscoverySubscriptionSelection(
            download: selection,
            filter: filter,
            startAfterEpisode: torrent.episode,
          ),
          target: target,
          searchQuery: _nyaaQueryCtrl.text.trim().isEmpty
              ? null
              : _nyaaQueryCtrl.text.trim(),
          checkNow: subscriptionService.checkNow,
        );
      } on Exception catch (error, stack) {
        // 任务已经入队，只是订阅没建成：说清楚，并留在对话框里让用户再点一次补订阅
        // （再点时入队报「已在队列」，上面放行到这里）。
        ErrorLogService.instance.log(
          'AnimeDownloadDialog.subscribe',
          error,
          stack,
        );
        if (mounted) {
          setState(() => _pushing = false);
          _snack(t.download_subscription_create_failed_queued);
        }
        return;
      }
    }
    if (!mounted) return;
    // 说清字幕的时序：勾了字幕就必然还没下，别让用户以为「推送时字幕已经拿好」。
    final String pushedMessage = filter != null
        ? t.download_subscription_created
        : t.anime_download_pushed;
    _snack(
      _includeSubs
          ? '$pushedMessage · ${t.anime_download_subs_deferred}'
          : pushedMessage,
    );
    Navigator.pop(context);
  }

  /// 视频落地的受管来源（[DownloadCenterHost.defaultVideoDownloadSource]）；一个都没有时
  /// 引导新建，仍没有就提示并返回 null。
  Future<MediaSourceRow?> _targetVideoSource(AppModel appModel) async {
    final MediaSourceRow? existing = await appModel.downloadCenter.full
        .defaultVideoDownloadSource();
    if (existing != null) return existing;
    if (!mounted) return null;
    if (!await promptManagedVideoSourceSetup(context: context)) return null;
    final MediaSourceRow? created = await appModel.downloadCenter.full
        .defaultVideoDownloadSource();
    if (created == null && mounted) _snack(t.download_no_managed_video_source);
    return created;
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

  /// 「去设置」：push 下载页并直落设置面板，一键走到配置，不让新用户死路。
  void _openBackendSettings() {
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
        borderRadius: fushiNeutralTagRadius(context),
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
            final StrictVideoSubscriptionFilter? subscriptionFilter =
                _subscriptionFilterFor(torrent);
            final bool canSubscribe = subscriptionFilter != null;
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
                  subscriptionFilter != null
                      ? t.download_subscription_choice_hint(
                          group: subscriptionFilter.releaseGroup ?? '-',
                          resolution: subscriptionFilter.resolution ?? '-',
                        )
                      : t.download_subscription_unavailable_hint,
                  textAlign: TextAlign.end,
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
    final bool eink = isEinkTheme(context);
    final _EpisodeBadgeColors badge = _EpisodeBadgeColors.of(context);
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
                        color: badge.background,
                        border: eink ? Border.all(color: scheme.outline) : null,
                      ),
                      child: Text(
                        episode == null ? '—' : '$episode',
                        textAlign: TextAlign.center,
                        style: context.fushiType.labelMediumEmphasized.tabular
                            .copyWith(color: badge.foreground),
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

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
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

/// 字幕清单行首集号圆底的色（样式契约）：M3E secondaryContainer 圆底；Apple 与
/// 墨水屏不铺底，只给 onSurfaceVariant 前景（墨水屏另描边）。
@immutable
class _EpisodeBadgeColors implements FushiSkinStyle {
  const _EpisodeBadgeColors({
    required this.background,
    required this.foreground,
  });

  factory _EpisodeBadgeColors.of(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final _EpisodeBadgeColors plain = _EpisodeBadgeColors(
      background: null,
      foreground: scheme.onSurfaceVariant,
    );
    return fushiStyleBySkin<_EpisodeBadgeColors>(
      context,
      material: () => isEinkTheme(context)
          ? plain
          : _EpisodeBadgeColors(
              background: scheme.secondaryContainer,
              foreground: scheme.onSecondaryContainer,
            ),
      apple: () => plain,
    );
  }

  final Color? background;
  final Color foreground;
}
