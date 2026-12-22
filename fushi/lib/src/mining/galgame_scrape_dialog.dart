import 'dart:async';
import 'dart:io';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart'
    show GalgameCoverOrigin, GalgameSourceRow;
import 'package:fushi/src/mining/galgame_cover_download.dart';
import 'package:fushi/src/media/metadata/scrape_cover_preview.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/galgame_scrape_controller.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi_engine/media/metadata/dlsite/dlsite_client.dart';
import 'package:fushi_engine/mining/metadata/galgame_scrape_snapshot.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 游戏「刮削元数据」统一弹窗。
///
/// 此前游戏刮削是三跳：库页卡菜单 → 详情页编辑 tab → 刮削按钮 → 再串行弹
/// 「输入关键词」「纯文本候选」两个对话框，封面还只在无封面时隐式附带。本弹窗
/// 一步到位：打开即按当前显示名自动首搜，搜索框可改词重搜，候选带封面缩略图 +
/// `源 · ID · 发行日` 副行，每行「使用」行内转圈；点「使用」= `fetchById` 补全
/// → [GalgameRepository.saveScrapeResult]（多源 primarySource 记 mixed 规则不变）
/// → **封面与元数据一起落**：用户显式选中候选即覆盖既有封面（用户 2026-07-28
/// 拍板，对齐视频/书籍手动刮削语义，见 [shouldDownloadExplicitScrapedCover]；
/// 自动/隐式路径仍绝不覆盖）。
///
/// 返回 true = 已成功落库（调用方据此刷新库页 / 重载详情页）；false/取消 = 无写库。
Future<bool> showGalgameScrapeDialog({
  required BuildContext context,
  required GalgameEntry game,
  required GalgameRepository repo,
  String? initialQuery,
}) async {
  final bool? applied = await showAppDialog<bool>(
    context: context,
    builder: (BuildContext ctx) =>
        GalgameScrapeDialog(game: game, repo: repo, initialQuery: initialQuery),
  );
  return applied ?? false;
}

/// 游戏「在线搜索封面」弹窗（拍板 left3612：设置封面也能用刮削源的封面）。
///
/// 与 [showGalgameScrapeDialog] 同一个搜索界面（同一组刮削源、同样认条目 URL /
/// 源 ID），区别只在「使用」：**只取所选候选的封面**落到 `game_covers`，不写源
/// 快照、不改显示名 / 简介 / 背景，也不改 primarySource（见
/// [applyGalgameCandidateCover]）。对应视频单集的「在线搜索封面」（只取图、不改作品
/// 身份）。
///
/// 返回 true = 封面已换；false / 取消 = 无写入。
Future<bool> showGalgameOnlineCoverDialog({
  required BuildContext context,
  required GalgameEntry game,
  required GalgameRepository repo,
}) async {
  final bool? applied = await showAppDialog<bool>(
    context: context,
    builder: (BuildContext ctx) =>
        GalgameScrapeDialog(game: game, repo: repo, coverOnly: true),
  );
  return applied ?? false;
}

/// [applyGalgameCandidateCover] 的结局：已换 / 该条目在源上没有封面图 / 失败（查
/// 详情或下载失败，旧封面原样保留）。
enum GalgameCandidateCoverOutcome { applied, noCover, failed }

/// 「在线搜索封面」的落地：只把 [candidate] 的封面换成游戏封面，不碰元数据。
///
/// 封面 URL 与 [applyGalgameScrapeCandidate] 同口径：先 `fetchById` 取详情里的完整
/// 封面，详情没有再退回候选缩略图 URL。下载走 [downloadGalgameCoverToFile]（统一
/// 封面落盘入口、`game_covers/<id>.<ext>`），成功才经 [GalgameRepository.replaceCover]
/// 把指针与来源（[GalgameCoverOrigin.scrapePicked]：用户亲手选的，存储页只读）成对写进库；
/// 任何一步失败都不动旧封面。
/// [coverHttpClient] / [coverDirectory] 是测试接缝。
Future<GalgameCandidateCoverOutcome> applyGalgameCandidateCover({
  required GalgameRepository repo,
  required String gameId,
  required SourceCandidate candidate,
  GalgameScrapeController? controller,
  HttpClient? coverHttpClient,
  Directory? coverDirectory,
}) async {
  if (repo.byId(gameId) == null) return GalgameCandidateCoverOutcome.failed;
  final GalgameScrapeController used =
      controller ?? GalgameScrapeController.instance;
  String? url;
  bool lookupFailed = false;
  try {
    final GalgameMetadataDraft? draft = await used.fetchById(
      candidate.source,
      candidate.externalId,
    );
    url = _nonEmptyUrl(draft?.coverUrl);
  } catch (e, stack) {
    // 详情取失败不致命：候选自带缩略图 URL 时照样能换；两头都没有才算失败。
    lookupFailed = true;
    ErrorLogService.instance.log('galgame.onlineCover.lookup', e, stack);
  }
  url ??= _nonEmptyUrl(candidate.coverUrl);
  if (url == null) {
    return lookupFailed
        ? GalgameCandidateCoverOutcome.failed
        : GalgameCandidateCoverOutcome.noCover;
  }
  final String coverUrl = url;
  // 用户亲手选的候选：记成 [GalgameCoverOrigin.scrapePicked]（存储页只读）。下载失败或
  // 期间条目被移除都不写。
  final GalgameCoverWrite? saved = await repo.replaceCover(gameId, () async {
    final String? path = await downloadGalgameCoverToFile(
      gameId: gameId,
      url: coverUrl,
      client: coverHttpClient,
      coverDirectory: coverDirectory,
    );
    return path == null
        ? null
        : (path: path, origin: GalgameCoverOrigin.scrapePicked);
  });
  return saved == null
      ? GalgameCandidateCoverOutcome.failed
      : GalgameCandidateCoverOutcome.applied;
}

String? _nonEmptyUrl(String? url) {
  final String? trimmed = url?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// 纯函数：把用户贴进搜索框的**条目页 URL** 归一化成源裸 ID，其余输入原样透传。
///
/// 「添加/修改 Bangumi 映射」需求的游戏侧一环：用户从浏览器地址栏复制条目 URL
/// 直接贴进来即可改绑，无需自己抠 ID。[GalgameScrapeController.search] 的
/// validateId 链路已认裸 ID（命中即跳过搜索直取详情），缺的只是 URL 形态——
/// 本函数补上这一步，归一化后交给既有链路，controller 零改动。
///
/// - Bangumi 条目页（`bgm.tv` / `bangumi.tv` / `chii.in` 的 `/subject/<数字>`，
///   允许尾随斜杠/多余路径段/query/fragment）→ 数字串裸 ID；
/// - VNDB 条目页（`vndb.org` 的 `/v<数字>`，同样宽容尾随内容）→ `v<数字>`；
/// - SteamGridDB 条目页（`steamgriddb.com` 的 `/game/<数字>`）→ `sgdb<数字>`；
/// - DLsite 作品页（`dlsite.com` 任意分站，路径里带 `product_id/<编号>`）→ 编号；
/// - 其它输入（裸 ID、普通关键词、非条目 URL）**原样返回，零行为变化**。
String normalizeGalgameScrapeQuery(String input) {
  final Uri? uri = _tryParseEntryUrl(input);
  if (uri == null) return input;
  final String rawHost = uri.host.toLowerCase();
  final String host = rawHost.startsWith('www.')
      ? rawHost.substring(4)
      : rawHost;
  final List<String> segments = <String>[
    for (final String s in uri.pathSegments)
      if (s.isNotEmpty) s,
  ];
  const Set<String> bangumiHosts = <String>{'bgm.tv', 'bangumi.tv', 'chii.in'};
  if (bangumiHosts.contains(host) &&
      segments.length >= 2 &&
      segments[0] == 'subject' &&
      RegExp(r'^\d+$').hasMatch(segments[1])) {
    return segments[1];
  }
  if (host == 'vndb.org' && segments.isNotEmpty) {
    final RegExpMatch? m = RegExp(
      r'^v(\d+)$',
      caseSensitive: false,
    ).firstMatch(segments[0]);
    if (m != null) return 'v${m.group(1)!}';
  }
  if (host == 'api.nextmoe.dev' &&
      segments.length == 4 &&
      segments[0] == 'v2' &&
      segments[1] == 'catalog' &&
      segments[2] == 'works' &&
      RegExp(r'^[1-9][0-9]*$').hasMatch(segments.last)) {
    return 'nm${segments.last}';
  }
  if (host == 'steamgriddb.com' &&
      segments.length >= 2 &&
      segments[0] == 'game' &&
      RegExp(r'^[1-9][0-9]*$').hasMatch(segments[1])) {
    return 'sgdb${segments[1]}';
  }
  if (host == 'dlsite.com' || host.endsWith('.dlsite.com')) {
    final DlsiteWorkId? id = DlsiteWorkId.findIn(uri.path);
    if (id != null) return id.value;
  }
  return input;
}

/// 纯函数：弹窗搜索框的预填词。
///
/// 预填词里带 DLsite 编号就只填编号——编号命中即按 ID 直取，比拿名字去搜准得多。
///
/// 调用方**显式给了** [initialQuery]（详情页编辑框里用户手填的名字）时，那就是
/// 用户要搜的词：里面没编号就原样用，**不**再去 exe 路径里找编号覆盖它。只有没给
/// 预填词（缺省 = 显示名）时，才回退到游戏 exe 路径（安装目录多以编号命名）认编号。
String galgameScrapeInitialQuery(GalgameEntry game, String? initialQuery) {
  final String explicit = initialQuery?.trim() ?? '';
  if (explicit.isNotEmpty) {
    return DlsiteWorkId.findIn(explicit)?.value ?? explicit;
  }
  final String query = game.displayName;
  final DlsiteWorkId? id =
      DlsiteWorkId.findIn(query) ?? DlsiteWorkId.findIn(game.exePath);
  return id?.value ?? query;
}

/// 把输入解析成 http/https URL；解析不出（裸词/裸 ID/含空格）返回 null。
/// 用户从地址栏复制偶尔丢协议（`bgm.tv/subject/4885`）：无 scheme 但长得像
/// 「域名/路径」时补 `https://` 再试一次。
Uri? _tryParseEntryUrl(String input) {
  final String trimmed = input.trim();
  if (trimmed.isEmpty || trimmed.contains(' ')) return null;
  final Uri? direct = Uri.tryParse(trimmed);
  if (direct != null &&
      (direct.isScheme('http') || direct.isScheme('https')) &&
      direct.host.isNotEmpty) {
    return direct;
  }
  if (!trimmed.contains('://') &&
      trimmed.contains('.') &&
      trimmed.contains('/')) {
    final Uri? prefixed = Uri.tryParse('https://$trimmed');
    if (prefixed != null && prefixed.host.isNotEmpty) return prefixed;
  }
  return null;
}

/// 落库一条**用户显式选中**的候选（库页与详情页共用，取代旧 `_scrape()` 的落库段）：
/// `fetchById` 补全 draft → [GalgameRepository.saveScrapeResult]（多源快照时
/// primarySource 记 [kGalgamePrimarySourceMixed]，单源记该源 key——规则不变）→
/// 封面下载默认使用显式语义（有 URL 即下载并**覆盖**既有封面）；批量自动入口传
/// [replaceExistingCover] = false，只在没有可用封面时补图。下载失败静默降级，
/// 不影响返回值。[coverHttpClient] / [coverDirectory] 是测试接缝。
///
/// 返回 false = 该 ID 在源上未找到（draft 为 null）；网络/解析失败由
/// [GalgameMetadataException] 上抛给调用方提示。
Future<bool> applyGalgameScrapeCandidate({
  required GalgameRepository repo,
  required String gameId,
  required SourceCandidate candidate,
  GalgameScrapeController? controller,
  HttpClient? coverHttpClient,
  Directory? coverDirectory,
  bool replaceExistingCover = true,
  GalgameScrapeJournal? journal,
}) async {
  final GalgameScrapeController used =
      controller ?? GalgameScrapeController.instance;
  final GalgameMetadataDraft? draft = await used.fetchById(
    candidate.source,
    candidate.externalId,
  );
  if (draft == null) return false;
  // 多个源都有快照时主显示源记 mixed（契约 §1.1）。
  final List<GalgameSourceRow> existing = await repo.sourcesOf(gameId);
  final Set<String> sources = <String>{
    for (final GalgameSourceRow row in existing) row.source,
    candidate.source.key,
  };
  await repo.saveScrapeResult(
    journal: journal,
    gameId: gameId,
    source: candidate.source,
    draft: draft,
    primarySource: sources.length > 1
        ? kGalgamePrimarySourceMixed
        : candidate.source.key,
  );
  await _downloadScrapedCover(
    journal: journal,
    repo: repo,
    gameId: gameId,
    draft: draft,
    candidate: candidate,
    httpClient: coverHttpClient,
    coverDirectory: coverDirectory,
    replaceExistingCover: replaceExistingCover,
  );
  // v155：源给了横版截图（VNDB）就落成游戏的横版背景，语义同封面（显式换、自动补）。
  final String? backdropUrl = draft.backdropUrl;
  if (backdropUrl != null) {
    await repo.applyScrapedBackdrop(
      gameId,
      backdropUrl,
      replaceExisting: replaceExistingCover,
      journal: journal,
    );
  }
  return true;
}

/// 刮削候选落地后的封面应用：优先 draft 的完整封面 URL，缺了退回候选缩略图 URL。
///
/// 决策走 [shouldDownloadExplicitScrapedCover]——本函数只服务统一刮削弹窗的
/// 显式「使用」路径：用户亲手选中候选 = 明确要绑到这个条目，封面随元数据一起
/// 换（**覆盖**既有封面；与视频「在线匹配封面」、书籍「在线刮削封面」的显式
/// 语义一致，用户 2026-07-28 拍板）。自动/隐式补齐路径请走
/// [shouldAutoDownloadScrapedCover]（绝不覆盖）。
/// 下载失败静默降级不打断（原因由 [downloadGalgameCoverToFile] 记 debug 日志，
/// 既有封面此时原样保留）。
Future<void> _downloadScrapedCover({
  GalgameScrapeJournal? journal,
  required GalgameRepository repo,
  required String gameId,
  required GalgameMetadataDraft draft,
  required SourceCandidate candidate,
  HttpClient? httpClient,
  Directory? coverDirectory,
  required bool replaceExistingCover,
}) async {
  // 条目可能在弹窗打开期间被移除：行不在就不下载。
  if (repo.byId(gameId) == null) return;
  final String? coverUrl = (draft.coverUrl?.trim().isNotEmpty ?? false)
      ? draft.coverUrl
      : candidate.coverUrl;
  final bool shouldDownload;
  if (replaceExistingCover) {
    shouldDownload = shouldDownloadExplicitScrapedCover(coverUrl: coverUrl);
  } else {
    final String? existingPath = repo.byId(gameId)?.coverPath;
    shouldDownload = shouldAutoDownloadScrapedCover(
      hasUsableCoverFile:
          existingPath != null &&
          existingPath.isNotEmpty &&
          await File(existingPath).exists(),
      coverUrl: coverUrl,
    );
  }
  if (!shouldDownload) return;
  // 显式「使用」= 用户亲手选的（只读）；自动补齐 = 生成物（存储页可删，没有可用封面时
  // 下次补齐再下）。失败静默：原因已进 debug 日志，旧封面保留；期间条目被移除不写。
  final GalgameCoverOrigin origin = replaceExistingCover
      ? GalgameCoverOrigin.scrapePicked
      : GalgameCoverOrigin.scrapeAuto;
  await repo.replaceCover(gameId, () async {
    final String? path = await downloadGalgameCoverToFile(
      gameId: gameId,
      url: coverUrl!,
      client: httpClient,
      coverDirectory: coverDirectory,
    );
    return path == null ? null : (path: path, origin: origin);
  }, journal: journal);
}

/// 弹窗主体（导出便于 widget 测试直接构造并注入 [controllerOverride]）。
class GalgameScrapeDialog extends StatefulWidget {
  const GalgameScrapeDialog({
    super.key,
    required this.game,
    required this.repo,
    this.initialQuery,
    this.coverOnly = false,
    this.controllerOverride,
    this.coverHttpClientOverride,
    this.coverDirectoryOverride,
  });

  final GalgameEntry game;
  final GalgameRepository repo;

  /// true = 「在线搜索封面」模式：「使用」只换封面（[applyGalgameCandidateCover]），
  /// 不落元数据。见 [showGalgameOnlineCoverDialog]。
  final bool coverOnly;

  /// 搜索框预填词；null 用 [GalgameEntry.displayName]。
  final String? initialQuery;

  /// 测试注入的编排层；null 用 [GalgameScrapeController.instance]。
  final GalgameScrapeController? controllerOverride;

  /// 测试注入的封面下载 HttpClient / 落盘目录（验证显式覆盖语义时喂假响应）。
  final HttpClient? coverHttpClientOverride;
  final Directory? coverDirectoryOverride;

  @override
  State<GalgameScrapeDialog> createState() => _GalgameScrapeDialogState();
}

class _GalgameScrapeDialogState extends State<GalgameScrapeDialog>
    with StateResourceScope<GalgameScrapeDialog> {
  late final TextEditingController _queryCtrl = TextEditingController(
    text: galgameScrapeInitialQuery(widget.game, widget.initialQuery),
  );

  GalgameScrapeController get _controller =>
      widget.controllerOverride ?? GalgameScrapeController.instance;

  List<SourceCandidate> _candidates = const <SourceCandidate>[];

  /// 上一次搜索里失败的源 → 原因。别的源有结果时也要说：凭据填错的源不说就等于静默消失。
  Map<GalgameMetadataSource, String> _failures =
      const <GalgameMetadataSource, String>{};
  bool _searching = false;
  bool _searched = false;

  /// 上一次搜索是否整体失败（全源失败 / 网络异常）。失败态在结果区显示错误行
  /// （区别于「无匹配」空态），用户可改词或直接重搜——不允许静默塌缩成空列表，
  /// 也不再是旧实现那样弹个 toast 后无处重试。
  bool _searchFailed = false;

  /// 正在应用的候选（在其「使用」按钮上转圈；null = 无进行中）。
  SourceCandidate? _applyingCandidate;

  @override
  void initState() {
    super.initState();
    // 首帧后按预填词自动首搜（与书/视频刮削弹窗同款省一次点击）。
    schedulePostFrame((_) => _search());
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    // 贴条目 URL 先归一成源裸 ID（validateId 命中即直取详情），其余输入原样。
    final String keyword = normalizeGalgameScrapeQuery(_queryCtrl.text.trim());
    if (keyword.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _searched = true;
      _searchFailed = false;
    });
    List<SourceCandidate> candidates;
    Map<GalgameMetadataSource, String> failures =
        const <GalgameMetadataSource, String>{};
    bool failed = false;
    try {
      // 单源失败已在编排层降级为空（§2.5）；抛出 = 全源失败，必须给可重试的错误态。
      final GalgameScrapeSearchResult result = await _controller.search(
        keyword,
      );
      candidates = result.candidates;
      failures = result.failures;
    } catch (_) {
      candidates = const <SourceCandidate>[];
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _candidates = candidates;
      _failures = failures;
      _searching = false;
      _searchFailed = failed;
    });
  }

  Future<void> _use(SourceCandidate candidate) async {
    if (_applyingCandidate != null) return; // 再入守卫：一次应用含多次网络往返。
    setState(() => _applyingCandidate = candidate);
    if (widget.coverOnly) {
      await _useCoverOnly(candidate);
      return;
    }
    bool applied = false;
    String? failureMessage;
    try {
      applied = await applyGalgameScrapeCandidate(
        repo: widget.repo,
        gameId: widget.game.id,
        candidate: candidate,
        controller: _controller,
        coverHttpClient: widget.coverHttpClientOverride,
        coverDirectory: widget.coverDirectoryOverride,
      );
    } on GalgameMetadataException catch (e) {
      failureMessage = '${t.game_scrape_failed}: ${e.message}';
    } catch (e) {
      failureMessage = '${t.game_scrape_failed}: $e';
    }
    if (!mounted) return;
    if (!applied) {
      // 失败：复位转圈（否则按钮永久禁用），弹窗保留让用户改选/重试。
      setState(() => _applyingCandidate = null);
      FushiToast.show(
        msg: failureMessage ?? t.game_scrape_no_result,
        severity: ToastSeverity.error,
      );
      return;
    }
    Navigator.of(context).pop(true);
    FushiToast.show(
      msg: t.game_scrape_applied,
      severity: ToastSeverity.success,
    );
  }

  /// 「在线搜索封面」模式的「使用」：只换封面。失败 / 没图时复位转圈、弹窗保留，
  /// 让用户改选别的候选。
  Future<void> _useCoverOnly(SourceCandidate candidate) async {
    final GalgameCandidateCoverOutcome outcome =
        await applyGalgameCandidateCover(
          repo: widget.repo,
          gameId: widget.game.id,
          candidate: candidate,
          controller: _controller,
          coverHttpClient: widget.coverHttpClientOverride,
          coverDirectory: widget.coverDirectoryOverride,
        );
    if (!mounted) return;
    switch (outcome) {
      case GalgameCandidateCoverOutcome.applied:
        Navigator.of(context).pop(true);
        FushiToast.show(
          msg: t.game_cover_updated,
          severity: ToastSeverity.success,
        );
      case GalgameCandidateCoverOutcome.noCover:
        setState(() => _applyingCandidate = null);
        FushiToast.show(
          msg: t.game_cover_online_no_image,
          severity: ToastSeverity.warning,
        );
      case GalgameCandidateCoverOutcome.failed:
        setState(() => _applyingCandidate = null);
        FushiToast.show(
          msg: t.book_scrape_failed,
          severity: ToastSeverity.error,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 560,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: widget.coverOnly ? t.game_cover_online_search : t.game_scrape,
        leadingIcon: widget.coverOnly
            ? FushiIcons.travelExplore
            : FushiIcons.cloudDownload,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildSearchRow(),
            if (widget.coverOnly) ...<Widget>[
              SizedBox(height: tokens.spacing.gap),
              Text(
                t.game_cover_online_hint,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (!_searching && _failures.isNotEmpty) ...<Widget>[
              SizedBox(height: tokens.spacing.gap),
              Text(
                t.game_scrape_sources_failed(
                  reasons: _failures.values.join('; '),
                ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: fushiStatusColor(context, FushiStatusTone.error),
                ),
              ),
            ],
            SizedBox(height: tokens.spacing.gap),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 120),
                child: _buildResults(Theme.of(context), tokens),
              ),
            ),
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            adaptiveDialogAction(
              context: context,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(t.dialog_cancel),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchRow() {
    return Row(
      children: <Widget>[
        Expanded(
          // 共享 M3E 搜索栏：MD3 填充胶囊 / Apple 搜索胶囊，回车即搜。
          child: FushiSearchBar(
            controller: _queryCtrl,
            hintText: t.game_scrape_query,
            onSubmitted: (_) => _search(),
          ),
        ),
        const SizedBox(width: 8),
        FushiFilledButton(
          onPressed: _searching ? null : _search,
          child: Text(t.game_scrape_search),
        ),
      ],
    );
  }

  Widget _buildResults(ThemeData theme, FushiDesignTokens tokens) {
    if (_searching) {
      return const FushiLoadingView(compact: true);
    }
    if (_searchFailed) {
      // 搜索失败错误行：可见反馈 + 重试指引（搜索按钮此时已恢复可点）。
      // 与下方「无结果」同走共享空状态件，只把图标与文案染成错误语义色
      // （MD3 error / Apple systemRed / 墨水屏 onSurface）。
      return FushiPlaceholderMessage(
        icon: FushiIcons.error,
        message: t.game_scrape_search_failed,
        color: fushiStatusColor(context, FushiStatusTone.error),
      );
    }
    if (_searched && _candidates.isEmpty) {
      // 空态收进弹窗内（旧实现 toast 完就散场，用户无处改词重试）。
      return FushiPlaceholderMessage(
        icon: FushiIcons.searchOff,
        message: t.game_scrape_no_result,
      );
    }
    // 每次搜索出新结果都重开进场窗口（replayKey = 本次结果列表），候选行
    // 错峰淡入；墨水屏 / 减弱动效下瞬间到位。
    return FushiEntranceScope(
      replayKey: _candidates,
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: _candidates.length,
        separatorBuilder: (_, __) => const FushiDividerControl(height: 1),
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int index) =>
              _buildCandidateTile(theme, tokens, _candidates[index]),
        ),
      ),
    );
  }

  Widget _buildCandidateTile(
    ThemeData theme,
    FushiDesignTokens tokens,
    SourceCandidate candidate,
  ) {
    final String metaLine = <String>[
      candidate.source.label,
      candidate.externalId,
      if (candidate.releaseDate != null) candidate.releaseDate!,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          ScrapeCoverPreview(url: candidate.coverUrl),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  candidate.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    metaLine,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FushiFilledButton.tonal(
            onPressed: _applyingCandidate != null
                ? null
                : () => _use(candidate),
            child: identical(_applyingCandidate, candidate)
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: FushiCircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(t.game_scrape_use),
          ),
        ],
      ),
    );
  }
}
