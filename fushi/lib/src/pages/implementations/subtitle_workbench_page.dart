/// 字幕工作台：**全屏页面**，取代原来的字幕下载弹窗。两个作用域：
/// - 本集：[SubtitleSearchPanel]（搜索 → 版本组/文件 → 下载一个 → 回给播放页应用）；
/// - 整个合集：[SubtitleCollectionPanel]（绑定系列 → 挑来源 → 逐集批量下载 + 合集级
///   语言/版本配置）。
///
/// 页面本身只是「AppBar + 作用域开关 + 面板」的壳，搜索/批量状态机各自只有一份
/// （面板文件）。播放页、媒体库右键、合集详情页三处入口都推这一页。
library;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:http/http.dart' as http;

import 'package:fushi_engine/media/collections/collection_season_groups.dart';
import 'package:fushi_engine/media/collections/collection_section_loader.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_search_seed.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/subtitle_collection_panel.dart';
import 'package:fushi/src/pages/implementations/subtitle_search_panel.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi_core/fushi_core.dart';

enum SubtitleWorkbenchScope { episode, collection }

/// 工作台关闭后播放页要登记并应用的字幕（按应用优先级排序，首条应用、其余只登记）。
///
/// 「本集」作用域下载的 [episodePaths] 是用户关页前最后的显式选择，排在前面；
/// 「整个合集」批量落到当前集的 [collectionPathForCurrent] 排在其后（已在列表里就
/// 不重复）。两样都没有返回空列表（BUG-4496）。
List<String> workbenchPathsToApply({
  required List<String>? episodePaths,
  required String? collectionPathForCurrent,
}) => <String>[
  ...?episodePaths,
  if (collectionPathForCurrent != null &&
      !(episodePaths?.contains(collectionPathForCurrent) ?? false))
    collectionPathForCurrent,
];

/// 工作台关闭时「本集」作用域要带回播放页的字幕路径（BUG-4802）。
///
/// [explicit] 是面板下载完成后主动关页带回的那批（用户最后一次显式选择，排前面）；
/// [savedWhileOpen] 是多选下载期间逐条落盘、但没随关页带回的那些——部分失败后面板
/// 留着显示原因，用户之后自己点返回；或批量途中直接离开。两样都没有返回 null
/// （= 用户直接返回，什么也没下）。纯函数。
List<String>? workbenchEpisodePaths({
  required List<String>? explicit,
  required List<String> savedWhileOpen,
}) {
  final List<String> paths = <String>[
    ...?explicit,
    for (final String path in savedWhileOpen)
      if (!(explicit?.contains(path) ?? false)) path,
  ];
  return paths.isEmpty ? null : paths;
}

/// BUG-4496：把「整个合集」批量的逐集持久化回调路由到播放页。
///
/// 批量不随工作台关闭而取消（页头返回 / 系统返回在批量途中照样能 pop，
/// [SubtitleCollectionPanel] 的落盘在 dispose 之后仍会跑完并回调），所以应用时机
/// 必须跟「持久化完成」这个事件走，而不是只在关闭时读一次快照：
/// - 工作台还开着：先收下，关闭时由 [close] 交给播放页，与「本集」下载合并应用；
/// - 工作台已关：直接交给 [applyLate]（播放页自己再判是否仍在同一集）。
/// 只认打开工作台时的那一集 [workbenchBookUid]，其余集的回调忽略。
class WorkbenchCollectionPersistRouter {
  WorkbenchCollectionPersistRouter({
    required this.workbenchBookUid,
    required this.applyLate,
  });

  final String workbenchBookUid;
  final void Function(String path) applyLate;

  bool _closed = false;
  String? _pathForCurrent;

  /// 面板 `onSubtitlePersisted` 的订阅入口。
  void onPersisted(String bookUid, String path) {
    if (bookUid != workbenchBookUid) return;
    if (_closed) {
      applyLate(path);
      return;
    }
    _pathForCurrent = path;
  }

  /// 工作台关闭：返回关闭前已落到当前集的那条（没有为 null），此后到达的回调
  /// 改走 [applyLate]。
  String? close() {
    _closed = true;
    final String? path = _pathForCurrent;
    _pathForCurrent = null;
    return path;
  }
}

/// 「本集」作用域的输入：搜索种子 + 记忆键。
class SubtitleEpisodeSearchSpec {
  const SubtitleEpisodeSearchSpec({
    required this.initialQuery,
    required this.seriesKey,
    this.seed = const SubtitleSearchSeed(),
    this.videoPath,
    this.episode,
    this.season,
  });

  /// 预填搜索词（文件名解析出的番名 / 刮削名）。
  final String initialQuery;

  /// 语言记忆键（番名小写 trim，与 prefs `jimaku_pref_langs` 约定一致）。
  final String seriesKey;

  /// 身份种子（AniList/TMDB id + 日文原名）。
  final SubtitleSearchSeed seed;

  /// 本地视频路径（OSDb 指纹用；远端流 null）。
  final String? videoPath;

  /// BUG-2626：预填的集号；null = 输入框留空（列出全部版本，旧行为）。调用方算不出
  /// 可靠集号时必须传 null，不要拿播放序凑——填错的集号会把用户引到另一集的字幕上。
  final int? episode;

  /// 文件名 / 远端标题解析出的季号；null = 不知道。面板据此在 AniList 同名多季的
  /// 候选里挑对应那一季（相关度首条恒为第一季）。
  final int? season;
}

/// 「整个合集」作用域的输入。
class SubtitleCollectionSpec {
  const SubtitleCollectionSpec({
    required this.collection,
    required this.members,
    required this.directorySeasons,
    this.initialSeason,
    this.sectionKeys = const <String, String>{},
  });

  final MediaCollectionRow collection;

  /// 合集里**有序**的视频成员。
  final List<VideoBookRow> members;

  /// 多季合集打开时优先选中的季号；null = 第一季。入口按
  /// [subtitleCollectionSeasonOfMember]（与面板分季同口径）算，不各自另解文件名。
  final int? initialSeason;

  /// 成员的生效分栏（`book_uid → 键`，入口经 `loadCollectionSections` 解析：手动
  /// 分栏 / 手动季集指定优先，拍板台 iR6ccUys9H）；缺的成员按文件名派生。
  final Map<String, String> sectionKeys;

  /// 所在目录被用户指定过季号的成员（`book_uid → 季号`，`assignedDirectorySeasonsOf`）。
  final Map<String, int> directorySeasons;

  /// 语言记忆键（合集名小写 trim，与批量对话框约定一致）。
  String get seriesKey => collection.name.trim().toLowerCase();
}

/// 「为合集获取字幕」入口用：按 [subtitleCollectionDerivedSeasonKeys] 整批派生，叠上
/// 手动分栏 / 手动季集指定，得到喂给 [SubtitleCollectionPanel.sectionKeys] 的表。
Future<Map<String, String>> loadCollectionSubtitleSectionKeys(
  FushiDatabase database,
  List<VideoBookRow> members,
) async {
  final Map<String, CollectionSectionResolution> resolved =
      await loadCollectionSections(
        database,
        subtitleCollectionDerivedSeasonKeys(members),
      );
  return <String, String>{
    for (final MapEntry<String, CollectionSectionResolution> entry
        in resolved.entries)
      entry.key: entry.value.groupKey,
  };
}

/// 合集成员所在季的季号，与面板分季（[subtitleCollectionSeasonKeyOf]）同口径：没写
/// 季号的集算第 1 季，PV·特典为 null。入口据此算 [SubtitleCollectionSpec.initialSeason]。
int? subtitleCollectionSeasonOfMember(
  VideoBookRow member, {
  Map<String, String> sectionKeys = const <String, String>{},
}) => seasonNumberOfGroupKey(
  subtitleCollectionSeasonKeyOf(member, sectionKeys: sectionKeys),
);

/// 工作台依赖的宿主能力（全部可注入，便于 widget 测试不碰 AppModel）。
abstract interface class SubtitleWorkbenchHost {
  /// 交互式查字幕用的字幕来源（每次搜索 / 下载现取：填 key 会重建 runtime）。
  /// null = 一个来源都没配。**不能**依赖下载管线是否已启动（BUG-3000）。
  Future<VideoSubtitleRegistry?> subtitleRegistry();
  String get jimakuApiKey;
  Future<void> setJimakuApiKey(String key);
  Future<http.Client> createHttpClient();
  String? preferredLanguageFor(String seriesKey);
  Future<void> setPreferredLanguage(String seriesKey, String langCode);
  String? get defaultContentLanguage;
  FushiDatabase get database;
  Future<void> persistRemoteSubtitle(String bookUid, String path);

  /// 下载落盘前按视频内嵌字幕轨对时间轴；null = 不对齐。
  AutomaticSubtitleAligner? get subtitleAligner;
}

/// 生产宿主：全部转发到 [AppModel]。
class AppSubtitleWorkbenchHost implements SubtitleWorkbenchHost {
  const AppSubtitleWorkbenchHost(this.appModel);

  final AppModel appModel;

  @override
  Future<VideoSubtitleRegistry?> subtitleRegistry() =>
      appModel.downloadCenter.subtitleSearchRegistry();

  @override
  String get jimakuApiKey => appModel.prefsRepo.jimakuApiKey;

  @override
  Future<void> setJimakuApiKey(String key) => appModel.setJimakuApiKey(key);

  @override
  Future<http.Client> createHttpClient() => appModel.createDownloadHttpClient();

  /// 该系列没有记忆时兜底设置页的默认字幕语言（`''` = 跟随视频语言 → null）。
  @override
  String? preferredLanguageFor(String seriesKey) =>
      appModel.prefsRepo.jimakuPreferredLanguages[seriesKey] ??
      appModel.jimakuDefaultLanguageOrNull;

  @override
  Future<void> setPreferredLanguage(String seriesKey, String langCode) =>
      appModel.prefsRepo.setJimakuPreferredLanguage(seriesKey, langCode);

  @override
  String? get defaultContentLanguage {
    final String value = appModel.prefsRepo.defaultContentLanguage.trim();
    return value.isEmpty ? null : value;
  }

  @override
  FushiDatabase get database => appModel.database;

  /// 远端/流媒体集：episodeIndex 0 = 该 stream book 自身。
  @override
  Future<void> persistRemoteSubtitle(String bookUid, String path) =>
      appModel.prefsRepo.setRemoteSubtitleSource(bookUid, 0, path);

  /// 开关在 [AppModel.alignDownloadedSubtitle] 里每次现读。
  @override
  AutomaticSubtitleAligner? get subtitleAligner =>
      appModel.alignDownloadedSubtitle;
}

class SubtitleWorkbenchPage extends StatefulWidget {
  const SubtitleWorkbenchPage({
    required this.host,
    required this.saveDirectory,
    this.episode,
    this.collection,
    this.initialScope = SubtitleWorkbenchScope.episode,
    this.onCollectionSubtitlePersisted,
    this.onEpisodeSubtitleSaved,
    super.key,
  }) : assert(episode != null || collection != null);

  final SubtitleWorkbenchHost host;

  /// 下载字幕保存目录（绝对路径，调用方已 `AppPaths.videoSubtitlesDirectory()`）。
  final String saveDirectory;

  /// null = 没有「本集」上下文（媒体库/合集页入口）。
  final SubtitleEpisodeSearchSpec? episode;

  /// null = 当前视频不属于任何合集。
  final SubtitleCollectionSpec? collection;

  final SubtitleWorkbenchScope initialScope;

  /// 「整个合集」批量下载每落好一集就回调 `(bookUid, 路径)`（见
  /// [SubtitleCollectionPanel.onSubtitlePersisted]）。播放页据此在关闭工作台后把
  /// 当前集的新字幕登记进字幕列表并应用（BUG-4496）。
  final void Function(String bookUid, String path)?
  onCollectionSubtitlePersisted;

  /// 「本集」多选下载每落盘一条就回调（见 [SubtitleSearchPanel.onSubtitleSaved]）。
  /// [open] 用它收下「已落盘但面板没主动关页」的路径，关页时一并返回（BUG-4802）。
  final void Function(String path)? onEpisodeSubtitleSaved;

  /// 推整页路由。返回「本集」作用域下载落盘的**全部**字幕绝对路径，按用户勾选
  /// 顺序（用户直接返回且什么也没下为 null）。多选下载部分失败后用户自己点返回、
  /// 或批量途中离开时，已落盘的那几条同样在返回值里（[workbenchEpisodePaths]）。
  ///
  /// 多选下载完成后由调用方「全部登记进字幕轨列表、只应用第一条」——单值返回
  /// 表达不了这件事，所以这里是 List。
  ///
  /// `fullscreenDialog` + root navigator：播放页全屏态自建的路由在 root 上，工作台
  /// 必须盖在它之上；关闭后由调用方归还播放器焦点。
  static Future<List<String>?> open(
    BuildContext context, {
    required SubtitleWorkbenchHost host,
    required String saveDirectory,
    SubtitleEpisodeSearchSpec? episode,
    SubtitleCollectionSpec? collection,
    SubtitleWorkbenchScope initialScope = SubtitleWorkbenchScope.episode,
    void Function(String bookUid, String path)? onCollectionSubtitlePersisted,
  }) async {
    // 收在路由外面：页头返回 / 系统返回 / 侧滑哪条路关页都拿得到，不必拦截 pop。
    // 能拿到的是「pop 那一刻之前」落盘的；pop 之后面板不再落盘（它看的是路由是否
    // 仍活动，见 `_SubtitleSearchPanelState._pageClosed`），所以这里读走之后不会
    // 再有新路径进来。
    final List<String> savedWhileOpen = <String>[];
    final List<String>? explicit =
        await Navigator.of(context, rootNavigator: true).push<List<String>>(
          MaterialPageRoute<List<String>>(
            fullscreenDialog: true,
            builder: (_) => SubtitleWorkbenchPage(
              host: host,
              saveDirectory: saveDirectory,
              episode: episode,
              collection: collection,
              initialScope: initialScope,
              onCollectionSubtitlePersisted: onCollectionSubtitlePersisted,
              onEpisodeSubtitleSaved: savedWhileOpen.add,
            ),
          ),
        );
    return workbenchEpisodePaths(
      explicit: explicit,
      savedWhileOpen: savedWhileOpen,
    );
  }

  @override
  State<SubtitleWorkbenchPage> createState() => _SubtitleWorkbenchPageState();
}

class _SubtitleWorkbenchPageState extends State<SubtitleWorkbenchPage> {
  late SubtitleWorkbenchScope _scope = _resolveInitialScope();

  SubtitleWorkbenchScope _resolveInitialScope() {
    if (widget.episode == null) return SubtitleWorkbenchScope.collection;
    if (widget.collection == null) return SubtitleWorkbenchScope.episode;
    return widget.initialScope;
  }

  bool get _canSwitchScope =>
      widget.episode != null && widget.collection != null;

  /// 「本集」面板有下载在途（[SubtitleSearchPanel.onDownloadingChanged]）。期间锁住作用域
  /// 开关：换到「整个合集」会把本集面板移出树，在途的下载按「页面已关」静默放弃（不
  /// 落盘），勾着的其余几条也不再下，用户看不到任何提示。
  bool _episodeDownloading = false;

  Widget _buildEpisodePanel() {
    final SubtitleEpisodeSearchSpec spec = widget.episode!;
    final SubtitleWorkbenchHost host = widget.host;
    return SubtitleSearchPanel(
      key: const ValueKey<String>('subtitle-workbench-episode'),
      showTitle: false,
      seed: spec.seed,
      videoPath: spec.videoPath,
      subtitleAligner: host.subtitleAligner,
      initialQuery: spec.initialQuery,
      initialEpisode: spec.episode,
      initialSeason: spec.season,
      initialApiKey: host.jimakuApiKey,
      onApiKeyChanged: host.setJimakuApiKey,
      subtitleRegistry: host.subtitleRegistry,
      saveDirectory: widget.saveDirectory,
      httpClientFactory: host.createHttpClient,
      initialPreferredLanguage: host.preferredLanguageFor(spec.seriesKey),
      globalDefaultContentLanguage: host.defaultContentLanguage,
      onPreferredLanguageChanged: (String lang) =>
          host.setPreferredLanguage(spec.seriesKey, lang),
      onDownloaded: (List<String> paths) => Navigator.of(context).pop(paths),
      onSubtitleSaved: widget.onEpisodeSubtitleSaved,
      onDownloadingChanged: (bool downloading) {
        if (mounted) setState(() => _episodeDownloading = downloading);
      },
    );
  }

  Widget _buildCollectionPanel() {
    final SubtitleCollectionSpec spec = widget.collection!;
    final SubtitleWorkbenchHost host = widget.host;
    return SubtitleCollectionPanel(
      key: const ValueKey<String>('subtitle-workbench-collection'),
      showTitle: false,
      database: host.database,
      collection: spec.collection,
      members: spec.members,
      subtitleRegistry: host.subtitleRegistry,
      initialApiKey: host.jimakuApiKey,
      onApiKeyChanged: host.setJimakuApiKey,
      saveDirectory: widget.saveDirectory,
      httpClientFactory: host.createHttpClient,
      initialPreferredLanguage: host.preferredLanguageFor(spec.seriesKey),
      onPreferredLanguageChanged: (String lang) =>
          host.setPreferredLanguage(spec.seriesKey, lang),
      globalDefaultContentLanguage: host.defaultContentLanguage,
      onRemoteSubtitlePersist: host.persistRemoteSubtitle,
      onSubtitlePersisted: widget.onCollectionSubtitlePersisted,
      subtitleAligner: host.subtitleAligner,
      initialSeason: spec.initialSeason,
      sectionKeys: spec.sectionKeys,
      directorySeasons: spec.directorySeasons,
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget panel = _scope == SubtitleWorkbenchScope.episode
        ? _buildEpisodePanel()
        : _buildCollectionPanel();
    // M3E：FushiPageScaffold 浮动页头（返回 + 标题胶囊 + 动作胶囊），滚动收起；
    // Apple 设计系统下仍是同一套页头的玻璃形态。
    return FushiPageScaffold(
      title: t.video_subtitle_workbench_title,
      // 不叠放：正文是字幕面板（内部 Column + Expanded 的定高版面：顶部控件行
      // 固定、只有列表区各自滚动），不是单一滚动视图，叠到页头底下顶部控件会被
      // 胶囊盖住。
      extendBodyBehindHeader: false,
      // 作用域开关与标题**同一行**。原来它挂在 `AppBar.bottom` 上独占 56px：
      // 标题行右侧整条空着，开关与面板之间又多一截死白。
      //
      // 开关**只放图标、文案落 tooltip**。页头动作区不给子级任何宽度上界，
      // 带文字标签的分段开关按自身固有宽度摊开，宽度随译文长度走：实测
      // zh 220.8px / ru 474.6px / de 502.8px / en 559.2px / fr 643.8px，360 宽
      // 的手机上后四种当场 `RenderFlex overflowed by 127~296 pixels`、标题被压成
      // 0 宽（zh 只是压到 44px，所以只按中文验会整批漏掉）。按屏宽设阈值挡不住：
      // 「放不放得下」同时取决于宽度、语言和字体，一个常量在任一维度上都必然选错。
      // 去掉文字标签，这三个变量一起消失——图标宽度是常量，再窄也不会溢出。
      actions: <Widget>[
        // 作用域开关是动作胶囊里两枚可选中的图标按钮：放分段按钮会在胶囊里再套
        // 一层胶囊（2026-10-30 用户「被胶囊包住有点丑」）。
        if (_canSwitchScope)
          Row(
            key: const ValueKey<String>('subtitle-workbench-scope'),
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final (
                    SubtitleWorkbenchScope scope,
                    IconData icon,
                    String tip,
                  )
                  in <(SubtitleWorkbenchScope, IconData, String)>[
                    (
                      SubtitleWorkbenchScope.episode,
                      FushiIcons.subtitles,
                      t.video_subtitle_scope_episode,
                    ),
                    (
                      SubtitleWorkbenchScope.collection,
                      FushiIcons.collection,
                      t.video_subtitle_scope_collection,
                    ),
                  ])
                FushiIconButton(
                  key: ValueKey<String>(
                    'subtitle-workbench-scope-${scope.name}',
                  ),
                  icon: icon,
                  // 锁住时 tooltip 说明原因：只置灰的话用户不知道为什么切不过去。
                  tooltip: _episodeDownloading && _scope != scope
                      ? t.video_subtitle_scope_locked_downloading
                      : tip,
                  selected: _scope == scope,
                  enabled: !_episodeDownloading || _scope == scope,
                  onTap: () => setState(() => _scope = scope),
                ),
            ],
          ),
      ],
      body: Padding(
        padding: withBottomSafeInset(
          context,
          const EdgeInsets.fromLTRB(16, 4, 16, 8),
        ),
        // 切换作用域：两块面板交叉淡入 + 轻微上浮（effects 弹簧，不过冲）。
        child: AnimatedSwitcher(
          duration: context.fushiMotion.effectsDefault.duration,
          switchInCurve: context.fushiMotion.effectsDefault.curve,
          switchOutCurve: context.fushiMotion.effectsFast.curve,
          // 面板要吃满正文（内部 Column + Expanded），默认居中松约束的 Stack
          // 会把它缩成内容宽。
          layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
            fit: StackFit.expand,
            children: <Widget>[...previous, ?current],
          ),
          transitionBuilder: (Widget child, Animation<double> animation) =>
              FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.02),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
          child: panel,
        ),
      ),
    );
  }
}
