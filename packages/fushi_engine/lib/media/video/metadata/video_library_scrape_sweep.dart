/// 库内自动补刮：把「已入库但从未刮出规范身份」的作品捞出来自动刮一轮。
///
/// 判据只有一条：计划器作品对应的规范作品行（`video_metadata_works`，按合集
/// id / bookUid 锚定）不存在，或没有任何作品级 provider 身份——即这个作品从未
/// 被任何资料源认领过（BUG-2000）。带 NFO/TMDB 历史身份的作品视为已刮削，
/// 不重复打扰；整来源重刮走既有 autoAfterScan / 手动入口。
///
/// 自动尝试只做「严格唯一命中」：复用来源刮削管线的解析器，命中→落库写
/// sidecar；歧义/查无→计入 run 的待确认/失败并留在待确认队列里等人工指定。
/// 集号标签型标题（[VideoSourceScrapeWork.hasIdentifiableTitle] 为 false）不做
/// 自动尝试——那类标题要么必失败、要么按目录候选把特典误绑成正片，只该人工
/// 处理（BUG-2001）。**AniDB 哈希就绪时例外**：那正是哈希识别最该派上用场的
/// 场景（按内容认，不看文件名），照常进批次（BUG-2586）。
///
/// 哈希就绪时还多一类排队对象（对齐 Shoko「新文件先哈希」）：作品已有规范身份，
/// 但成员里有还没记过 `anidb_file_identities` 的文件（新下载的一集、新拷进来的
/// 文件）。它们不进待确认清单（作品身份没问题），只静默进批次把文件身份补上。
///
/// 触发：进入视频 tab、切回视频 tab、以及视频库新增条目时（任意导入路径，含
/// 内置下载管线）。批次经 [VideoSourceScrapeTaskController] 走全应用统一互斥门；
/// 忙时不发批次、记下请求，批次结束时由调度器自己兑现（监听 controller 的
/// 忙→闲，不依赖视频页挂载）。幂等键是**作品**不是进程
/// （BUG-2199），重复触发廉价。刮削结果落库（含补刮批次自己的写入）**不是**
/// 触发点，只刷新待确认清单（BUG-3072）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart' show AiCallContext;
import 'package:drift/drift.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/metadata/download_confirmed_identity.dart';
import 'package:fushi_engine/media/video/metadata/anidb_video_metadata_provider.dart'
    show AniDbVideoMetadataProvider;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ignored_works.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_sweep_ledger.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoMemberExists;
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';

/// 「[since] 之后 TMDB 上有变动的剧 id」探针（生产装配
/// `TmdbVideoMetadataProvider.changedTvShowIds`）。
typedef TmdbChangedTvIdsProbe =
    Future<Set<int>> Function({required DateTime since});

/// 一条待确认（未识别）作品：来源 + 当前计划里的作品。
///
/// 条目直接从当前计划派生、不落任何新状态：作品存在性由计划器保证，队列里
/// 的「手动指定」永远指向真实存在的作品——不可能再撞
/// `VideoSourceScrapeWorkNotFound`（BUG-1998 的结构性根治）。
class VideoPendingScrapeWork {
  const VideoPendingScrapeWork({
    required this.source,
    required this.work,
    this.pendingNote,
    this.pendingNoteAt,
  });

  final SourceLibraryRow source;
  final VideoSourceScrapeWork work;

  /// [pendingNote] 所在那次运行的开始时刻（待确认清单显示「上次尝试」）。
  final DateTime? pendingNoteAt;

  /// 最近一次刮削留下的「为什么没认出来」；近期运行记录里没有它的标记时为 null。
  /// 只有 [VideoLibraryScrapeSweep.pendingWorksWithReasons] 填它（待确认清单要
  /// 显示），计数 / 补刮路径不为它多查运行记录。
  final VideoScrapePendingNote? pendingNote;
}

/// 在所有本地视频来源的刮削计划里定位某个合集对应的作品单元。
///
/// 「重新刮削这个合集」需要的三样东西——来源行、作品标题、稳定键——只有计划器
/// 知道：合集本身不记 sourceId（成员才记），而作品单元是计划器按来源现推出来的。
/// 所以入口不是「查一张表」，而是「问计划器要同一份计划」，与自动补刮、待确认
/// 队列、批次刮削看到的作品定义**逐字节同源**。
///
/// 关键点（BUG-2433）：计划器对同一个合集有**两种同样合法**的表示。成员数 >=2
/// 且文件名解析出集号时，整个合集是一个 `collection:<id>` 单元；否则每个成员各
/// 自是一个 `book:<uid>` 单元——单成员合集、剧场版合集、目录合集都落在后者。
/// 旧实现只按 `collection:<id>` 字面匹配，于是对后者一律报「不在刮削计划里」，
/// 而成员明明就在计划里，用户拿到的是一句假话 + 死胡同。
///
/// 所以定位判据是**成员归属**而不是 key 字面：
/// * 存在合集级单元 -> 只返回它（既有行为一字不变，且它已覆盖全部有集号成员）；
/// * 否则返回该合集成员对应的全部 book 级单元。
///
/// 返回空列表才是真的无从下手——成员全是远端占位、来源已删、成员被特典分类器
/// 判为非正片、或该来源是目录分组模式（计划器对它返回空计划）。调用方据此给可
/// 见提示；返回多个时调用方须让用户选，不得默选第一个（合集里是 N 个独立作品，
/// 猜哪个都可能把身份写错）。
Future<List<VideoPendingScrapeWork>> planScrapeWorksForCollection(
  FushiDatabase database,
  int collectionId,
) async {
  final String stableKey = 'collection:$collectionId';
  final Set<String> memberUids = <String>{
    for (final MediaCollectionItemRow item in await database.getCollectionItems(
      collectionId,
    ))
      if (item.mediaType == MediaKind.video.dbValue) item.entryKey,
  };
  final List<SourceLibraryRow> sources = await localVideoScrapeScopes(database);
  final List<VideoPendingScrapeWork> memberWorks = <VideoPendingScrapeWork>[];
  for (final SourceLibraryRow source in sources) {
    final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
      database,
    ).plan(source);
    for (final VideoSourceScrapeWork work in works) {
      if (work.stableKey == stableKey) {
        return <VideoPendingScrapeWork>[
          VideoPendingScrapeWork(source: source, work: work),
        ];
      }
      if (work.collection == null &&
          memberUids.contains(work.members.single.bookUid)) {
        memberWorks.add(VideoPendingScrapeWork(source: source, work: work));
      }
    }
  }
  return List<VideoPendingScrapeWork>.unmodifiable(memberWorks);
}

/// 在视频自己所属来源的刮削计划里定位包含它的作品单元（「重新刮削这个视频」）。
///
/// 与 [planScrapeWorksForCollection] 同一份计划、同一套判据，只是锚点换成单个
/// 成员：独立电影不在任何合集里，合集菜单那条入口对它是断头路（BUG-2737）。
/// 计划器把每个成员恰好分进一个单元，所以答案至多一个——可能是它自己的
/// `book:<uid>` 单元，也可能是它所在剧集的 `collection:<id>` 单元（身份是作品级
/// 的，重刮一集就是重认整部剧）。
///
/// 返回 null：视频不存在，或 [videoBookHasScrapePlan] 不成立。库页入口用同一个判
/// 据决定画不画，所以这里的 null 只剩「菜单打开后来源被改 / 被删」这类竞态；调用
/// 方仍给可见提示。
Future<VideoPendingScrapeWork?> planScrapeWorkForVideoBook(
  FushiDatabase database,
  String bookUid,
) async {
  final VideoBookRow? book = await database.getVideoBookByBookUid(bookUid);
  if (book == null) return null;
  final int? sourceId = book.sourceId;
  final SourceLibraryRow? source = sourceId == null
      ? sourcelessLocalVideoScrapeScope
      : await database.getMediaSourceById(sourceId);
  if (source == null || !videoBookHasScrapePlan(book, source)) return null;
  for (final VideoSourceScrapeWork work in await VideoSourceWorkPlanner(
    database,
  ).plan(source)) {
    if (work.members.any((VideoBookRow m) => m.bookUid == bookUid)) {
      return VideoPendingScrapeWork(source: source, work: work);
    }
  }
  return null;
}

/// 同 [planScrapeWorkForVideoBook]，一次问一批视频：含有其中任何一个的作品单元，各出现一次。
/// 每个来源只规划一遍。
Future<List<VideoPendingScrapeWork>> planScrapeWorksForVideoBooks(
  FushiDatabase database,
  Set<String> bookUids,
) async {
  if (bookUids.isEmpty) return const <VideoPendingScrapeWork>[];
  final List<VideoBookRow> books = await database.getVideoBooksByBookUids(
    bookUids,
  );
  return <VideoPendingScrapeWork>[
    for (final SourceLibraryRow source in await localVideoScrapeScopes(
      database,
    ))
      if (books.any(
        (VideoBookRow b) =>
            videoBookHasScrapePlan(b, source) &&
            videoBookInScrapeScope(b, source),
      ))
        for (final VideoSourceScrapeWork work in await VideoSourceWorkPlanner(
          database,
        ).plan(source))
          if (work.members.any(
            (VideoBookRow m) => bookUids.contains(m.bookUid),
          ))
            VideoPendingScrapeWork(source: source, work: work),
  ];
}

/// [book] 在它所属范围的刮削计划里有没有作品单元、且能被协调器真的刮
/// （BUG-2737）：范围是本机视频来源（远端流 / 互联来源没有本机计划，协调器也只刮
/// `transport == 'local'`；「仅此一次」导入的临时行不立项），或 `sourceId` 为 NULL
/// 的本机视频所在的无来源范围（拍板台 gtpgyff3l7-oneshot-scrape 方案 b）；且计划器
/// 会为这个范围、这个视频出单元（非目录分组模式、非特典）。
///
/// [source] 是 [book] 所属来源的行；`book.sourceId` 为 NULL 时不看它（调用方可传
/// null），按无来源范围判。
///
/// 纯函数、不跑计划器：库页「重新刮削」入口用它决定画不画，
/// [planScrapeWorkForVideoBook] 用它提前返回——两处同口径，入口不会画出点了
/// 必然扑空的按钮（远端流 / 媒体服务器视频没有本机文件，在这里被挡掉）。
bool videoBookHasScrapePlan(VideoBookRow book, SourceLibraryRow? source) {
  final SourceLibraryRow? scope = book.sourceId == null
      ? sourcelessLocalVideoScrapeScope
      : source;
  return scope != null &&
      isVideoScrapeScope(scope) &&
      videoBookInScrapeScope(book, scope) &&
      videoSourcePlansScrapeWorks(scope) &&
      videoBookJoinsScrapePlan(book);
}

/// 一轮补刮（[VideoLibraryScrapeSweep.sweepRound]）怎么收的场。
enum VideoScrapeSweepStatus {
  /// 发了批次并跑完；[VideoScrapeSweepRound.report] 是这一批自己的报告。
  completed,

  /// 没有可自动补刮的作品（都试过 / 都已识别），没发批次。
  nothingToDo,

  /// 自动补刮总闸关着，没发批次。
  disabled,

  /// 已有一轮补刮或别的刮削批次在跑，本轮没发批次；请求已记下，门空了由调度器
  /// 兑现（[VideoScrapeSweepRound.fulfilment]）。
  deferred,

  /// 计划或批次出错（[VideoScrapeSweepRound.error]）。
  failed,

  /// 被取消：批次被取消、关库 / 换库、调度器已释放。
  cancelled,
}

/// 一轮补刮的结果。
///
/// 补刮是静默的后台动作，出错只记日志、不抛给页面；但「这一轮到底做没做、做成
/// 没有」必须能被调用方读到——服务端把一次补刮登记成带终态的任务，CLI 据此如实
/// 报告。所以结果是返回值，不靠调用方事后去猜控制器的状态。
class VideoScrapeSweepRound {
  const VideoScrapeSweepRound({
    required this.status,
    this.pendingAtPlan = const <VideoPendingScrapeWork>[],
    this.report,
    this.error,
    this.fulfilment,
  });

  final VideoScrapeSweepStatus status;

  /// 这一轮**计划阶段**算出的待确认清单（没重算的轮次是上一份）——发批次之前
  /// 的清单，批次跑完后不重算（每次重算都要把所有来源重新规划一遍）。要「这一批
  /// 跑完之后还剩多少」的调用方必须自己再读一次
  /// （[VideoLibraryScrapeSweep.pendingWorks]），不能拿它当结果。
  final List<VideoPendingScrapeWork> pendingAtPlan;

  /// 这一轮自己那一批的报告；没发批次或批次出错时为 null。
  final SourceScrapeReport? report;

  /// [VideoScrapeSweepStatus.failed] 的原因。
  final Object? error;

  /// 只有 [VideoScrapeSweepStatus.deferred] 有：兑现这次请求的那一轮的结果（那一轮
  /// 又被挡下就接着等，永远不是 deferred）。调度器释放时以 cancelled 结束，不会
  /// 一直挂着。
  final Future<VideoScrapeSweepRound>? fulfilment;
}

/// 自动补刮调度器。生命周期跟随 HomePage 的刮削 controller。
class VideoLibraryScrapeSweep {
  VideoLibraryScrapeSweep({
    required FushiDatabase database,
    required VideoSourceScrapeTaskController controller,
    bool Function()? isEnabled,
    bool Function()? isHashReady,
    bool Function()? isAniDbDetailReady,
    TmdbChangedTvIdsProbe? tmdbChangedTvIds,
    DateTime Function()? now,
    VideoScrapeSweepLedger? ledger,
    String configFingerprint = '',
    String? Function()? aiCapabilityKey,
    Future<bool> Function(String videoPath)? memberExists,
    this.refreshProbeInterval = const Duration(hours: 12),
    this.staleAfter = const Duration(days: 14),
    this.maxRefreshPerSweep = 20,
  }) : _database = database,
       _controller = controller,
       _isEnabled = isEnabled,
       _isHashReady = isHashReady,
       _isAniDbDetailReady = isAniDbDetailReady,
       _tmdbChangedTvIds = tmdbChangedTvIds,
       _ledger = ledger ?? VideoScrapeSweepLedger(),
       _configFingerprint = configFingerprint,
       _aiCapabilityKey = aiCapabilityKey,
       _memberExists = memberExists ?? videoMemberExists,
       _now = now ?? DateTime.now {
    _controller.addListener(_onControllerChanged);
  }

  final FushiDatabase _database;
  final DateTime Function() _now;

  /// 对齐 Shoko 的资料刷新（`TmdbMetadataService.UpdateShow` + 每日
  /// `/tv/changes` 增量）：已识别作品不是刮完就永远不动——
  ///  * 探针每 [refreshProbeInterval] 问一次 TMDB「自最早一次刮削以来谁变了」，
  ///    与本地作品的 TMDB id 求交集，只重刷真变过的（分集补齐、标题/简介修订、
  ///    季结构调整都会触发）；
  ///  * 上次刮削早于 [staleAfter] 的作品超出 changes 回看窗口，直接整部重刷，
  ///    每轮最多 [maxRefreshPerSweep] 部（保护配额，下轮接着刷）。
  /// 重刷走既有 `scrapeWorkSubsets`：已确认身份原样复用（不重新标题搜索）、
  /// 集级链接按新资料重算——Shoko 刷新后 `MatchAnidbToTmdbEpisodes` 重跑、
  /// UserVerified 保留，这里手动指定的身份就是那份 UserVerified。null = 不探针
  /// （测试 / 没有 TMDB）。
  final TmdbChangedTvIdsProbe? _tmdbChangedTvIds;
  final Duration refreshProbeInterval;
  final Duration staleAfter;
  final int maxRefreshPerSweep;

  /// 「自动试过」「刷新过」「探针问过」三样记账（见 [VideoScrapeSweepLedger]）。
  /// 生产装配落盘、跨进程有效；默认纯内存（= 旧的每进程语义）。
  final VideoScrapeSweepLedger _ledger;

  /// 刮削配置指纹：配置变了，旧配置下「试过没中」的记账作废。
  final String _configFingerprint;

  /// 视频作品识别当前的 AI 能力键（null = 没配 AI），**每轮现取**。
  ///
  /// 「试过没中」是某套刮削配置 + 某套 AI 配置下的结论：没配 AI 时歧义 / 查无的
  /// 作品，配上 AI 后就可能认得出。以前账本指纹只看刮削配置，配好 AI 后旧作品
  /// 还要再等最多 7 天才会重刮、才会问到 AI（2026-10-01）。
  final String? Function()? _aiCapabilityKey;

  /// 账本实际使用的指纹：刮削配置 + AI 能力。没配 AI 时与旧指纹逐字相同——
  /// 不配 AI 的用户（含无头服务端）升级后不该平白清一次账本。
  String get _ledgerFingerprint {
    final String? ai = _aiCapabilityKey?.call();
    return ai == null ? _configFingerprint : '$_configFingerprint|ai=$ai';
  }

  /// 库条目「还在不在磁盘上」的判据（默认 [videoMemberExists]；测试注入）。
  ///
  /// BUG-4055：app 的来源重扫有意保留磁盘上暂缺的行（#792：拔掉的移动盘、
  /// 离线的网络盘回来后观看进度与资料都得还在），所以「行在库里」≠「文件还在」。
  /// 待确认队列 / 自动补刮 / 资料刷新只该处理此刻还在的作品——文件都不在了，
  /// 哈希算不出、sidecar 写不了，拿去问资料源只会一轮轮挂成「资料源不可用」。
  final Future<bool> Function(String videoPath) _memberExists;

  /// AniDB 哈希识别开关已开且账号 / 客户端配齐（`config.anidbHashReady`）。
  final bool Function()? _isHashReady;

  /// AniDB HTTP anime XML 此刻拿得到（已登记的 HTTP 客户端身份、未被拒、未封禁；
  /// 生产装配 `AniDbVideoMetadataProvider.isHttpApiAvailable`）。null = 不设闸
  /// （测试）。
  ///
  /// 只管「标题目录摘要」存量作品的补全（[_refreshBacklog]）：AniDB HTTP 客户端
  /// 登记之前（#3563）刮成 catalogOnly 的作品只有标题、没类型 / 年份 / 集数，XML
  /// 拿得到时它们优先进刷新、不等 [staleAfter]；拿不到时补刮只会再得一份摘要，
  /// 不白跑。
  final bool Function()? _isAniDbDetailReady;
  final VideoSourceScrapeTaskController _controller;

  /// 自动补刮总闸（`AppModel.videoLibraryAutoBackfillScrape`，默认开，设置页
  /// 「视频 → 媒体库」可关）。null = 不设闸（测试）。
  final bool Function()? _isEnabled;

  // 已自动尝试过的作品（[VideoSourceScrapeWork.stableKey]）记在 [_ledger] 里。
  //
  // 幂等键是**作品**不是进程（BUG-2199）：旧实现用一个 `bool _swept` 编码「这
  // 一轮跑过了」，于是进视频 tab 那一刻库里有什么就永远只有什么——本次会话里
  // 下载入库的番（管线 import 落库比首轮 sweep 晚几秒）结构上再也进不来，必须
  // 重启 app 才被认领，正好废掉 BUG-2004 留下的「无 AniDB 身份的下载作品由自动
  // 补刮认领」承诺。改成按作品记账后重复触发是廉价的：新作品每次都能进来，而
  // 查无/歧义的老作品在 [VideoScrapeSweepLedger.retryAttemptAfter] 内只自动试一次
  // ——它们永远满足待确认判据，没有这层记账就会被每一轮（旧实现：每次启动）重刮，
  // 白占 AniDB 的进程级限流队列。

  /// 防重入：一轮还在飞时再次触发直接返回（[pendingWorks] 要全量查库）。
  bool _sweeping = false;

  /// 有一次「库里的条目变了」的补刮请求撞上了在飞的一轮（本调度器自己的，或
  /// 别处发起的批次）而没跑成。它不能丢：下载入库常落在批次期间（BUG-2199）。
  /// 由调度器自己兑现：本轮收尾（`finally`）或 controller 忙→闲
  /// （[_onControllerChanged]）。以前只靠视频页「批次忙→闲」时调
  /// [refreshPendingAfterScrapeResults] 兑现——视频页没挂载（用户在别的 tab、
  /// 无头服务端根本没有页面）就一直拖着，页面那边的在飞闸门还可能把这次兑现
  /// 整个吞掉（BUG-3085）。
  ///
  /// 只有 [sweepAndListPending]（库里条目变了的真实请求）会置位它；刮削结果的
  /// 写入（运行记录、作品资料，含补刮批次自己的）绝不置位，否则一轮的写入会
  /// 触发下一轮，临时失败的作品被无限重刮（BUG-3072）。
  bool _sweepDeferred = false;

  /// 被挡下的请求在等的那一轮的结果（[VideoScrapeSweepRound.fulfilment]）。与
  /// [_sweepDeferred] 同时置位；真正起跑的那一轮把它取走、收尾时填上。
  Completer<VideoScrapeSweepRound>? _deferredFulfilment;

  /// 最近一次由调度器自己发起的兑现（见 [whenDeferredSettled]）。
  Future<void>? _deferredRun;

  bool _disposed = false;

  /// controller 每次通知都看一眼：有被挡下的请求、自己没在跑、批次已闲 → 兑现。
  /// [sweepAndListPending] 的同步前缀就会置 [_sweeping]，同一轮通知里不会重复发起。
  void _onControllerChanged() {
    if (_disposed || !_sweepDeferred || _sweeping || _controller.isBusy) return;
    _runDeferred();
  }

  void _runDeferred() {
    // 调度器自己的后台补刮，可能是外部 AI 那一批的收尾触发的：不继承那次调用。
    final Future<void> run = AiCallContext.detached(sweepRound).then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) =>
          engineLog.log('VideoLibraryScrapeSweep.deferred', error, stack),
    );
    _deferredRun = run;
  }

  /// 等调度器自己发起的兑现（含兑现期间又被挡下、接着再跑的那一轮）全部跑完。
  @visibleForTesting
  Future<void> whenDeferredSettled() async {
    while (true) {
      final Future<void>? run = _deferredRun;
      if (run == null) return;
      await run;
      if (identical(run, _deferredRun)) return;
    }
  }

  /// 断开与 controller 的监听。controller 换代 / 关停前调用：之后在途批次结束
  /// 也不会再由这一代调度器发起补刮。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _controller.removeListener(_onControllerChanged);
    // 之后不会再有兑现的那一轮：还在等的请求以 cancelled 结束。
    _settleDeferred(
      VideoScrapeSweepRound(
        status: VideoScrapeSweepStatus.cancelled,
        pendingAtPlan: _lastPending,
      ),
    );
  }

  void _settleDeferred(VideoScrapeSweepRound round) {
    final Completer<VideoScrapeSweepRound>? waiting = _deferredFulfilment;
    _deferredFulfilment = null;
    waiting?.complete(round);
  }

  /// 最近一次算出的待确认清单。批次在跑（含本调度器自己发起的那一批）时，
  /// 重复触发直接回它：每次重算都要把所有来源重新规划一遍 + 逐作品查身份，
  /// 批次期间每写一部作品就触发一次，正是刮削时库页卡顿的来源之一。批次结束
  /// 后库页会再触发一轮，届时重算。
  List<VideoPendingScrapeWork> _lastPending = const <VideoPendingScrapeWork>[];

  /// 当前所有本地视频来源里「从未刮出规范身份」的作品——待确认队列的数据源。
  /// 只读：不发起补刮。用户忽略过的作品不在内（见 [ignoredWorks]）。
  Future<List<VideoPendingScrapeWork>> pendingWorks() async =>
      _lastPending = (await _plannedWorks()).pending;

  /// 没有规范身份、但用户在待确认队列里选了「忽略」的作品（反馈 Fbchzxuq6f），
  /// 带挂起原因。它们不计入提醒条、不进自动补刮，只在待确认队列的「已忽略」里
  /// 列出、供撤销。
  Future<List<VideoPendingScrapeWork>> ignoredWorks() async =>
      _withPendingNotes((await _plannedWorks()).ignored);

  /// 忽略（[ignored] = true）或撤销忽略这些作品（按 stableKey）。忽略永久生效，
  /// 直到撤销；撤销后作品回到待确认清单，自动补刮照常按退避记账认领它。
  Future<void> setWorksIgnored(
    Iterable<String> stableKeys, {
    required bool ignored,
  }) => setVideoScrapeWorksIgnored(_database, stableKeys, ignored: ignored);

  /// 刮削结果落库 / 批次结束后刷新待确认清单（提醒条计数）。
  ///
  /// 只读，**不**发起补刮——刮削结果的写入（含补刮批次自己的）会触发这里，若它
  /// 也发起补刮，一轮的写入就会启动下一轮（BUG-3072）。批次期间被挡下的真实请求
  /// 由调度器自己在批次结束时兑现（[_onControllerChanged]），不经这里。
  Future<List<VideoPendingScrapeWork>> refreshPendingAfterScrapeResults() =>
      pendingWorks();

  /// 同 [pendingWorks]，每部作品再带上最近一次刮削留下的挂起原因（见
  /// `video_scrape_pending_note.dart`）。待确认清单用；只要计数的地方别用它。
  Future<List<VideoPendingScrapeWork>> pendingWorksWithReasons() async =>
      _withPendingNotes(await pendingWorks());

  /// 每个来源回看多少次「留下了待确认 / 失败作品」的运行：挂起原因只要最近的，
  /// 全部成功的运行不占窗口（见 `getUnresolvedVideoSourceScrapeRuns`）。
  static const int _pendingNoteRunLookback = 20;

  Future<List<VideoPendingScrapeWork>> _withPendingNotes(
    List<VideoPendingScrapeWork> pending,
  ) async {
    final Map<int, Map<String, (VideoScrapePendingNote, DateTime)>> bySource =
        <int, Map<String, (VideoScrapePendingNote, DateTime)>>{};
    for (final VideoPendingScrapeWork entry in pending) {
      bySource[entry.source.id] ??= await _pendingNotesOf(entry.source);
    }
    return <VideoPendingScrapeWork>[
      for (final VideoPendingScrapeWork entry in pending)
        if (bySource[entry.source.id]![entry.work.stableKey]
            case final (VideoScrapePendingNote, DateTime) found)
          VideoPendingScrapeWork(
            source: entry.source,
            work: entry.work,
            pendingNote: found.$1,
            pendingNoteAt: found.$2,
          )
        else
          VideoPendingScrapeWork(source: entry.source, work: entry.work),
    ];
  }

  /// 每个作品键最近一次的挂起原因 + 那次运行的开始时刻。逐次运行（新 → 旧）
  /// 解析、先到先得，与 [latestVideoScrapePendingNotes] 一次喂全部运行的结果
  /// 逐条相同，只是多带出运行时刻。
  Future<Map<String, (VideoScrapePendingNote, DateTime)>> _pendingNotesOf(
    SourceLibraryRow scope,
  ) async {
    final List<VideoSourceScrapeRunRow> runs = await _database
        .getUnresolvedVideoSourceScrapeRuns(
          sourceId: persistedScrapeSourceId(scope),
          limit: _pendingNoteRunLookback,
        );
    final Map<String, (VideoScrapePendingNote, DateTime)> notes =
        <String, (VideoScrapePendingNote, DateTime)>{};
    for (final VideoSourceScrapeRunRow run in runs) {
      final SourceScrapeReport? report = decodeSourceScrapeReport(
        run.summaryJson,
      );
      if (report == null) continue;
      final DateTime at = DateTime.fromMillisecondsSinceEpoch(run.startedAt);
      final Map<String, VideoScrapePendingNote>
      inRun = latestVideoScrapePendingNotes(<Iterable<String>>[
        <String>[
          for (final SourceScrapeIssue issue in report.warnings) issue.message,
          for (final SourceScrapeIssue issue in report.errors) issue.message,
        ],
      ]);
      for (final MapEntry<String, VideoScrapePendingNote> e in inRun.entries) {
        notes.putIfAbsent(e.key, () => (e.value, at));
      }
    }
    return notes;
  }

  /// 一次计划两用：待确认清单 + 哈希待补文件所在的已识别作品。
  Future<_PlannedWorks> _plannedWorks() async {
    final List<VideoPendingScrapeWork> pending = <VideoPendingScrapeWork>[];
    final List<VideoPendingScrapeWork> ignored = <VideoPendingScrapeWork>[];
    final List<VideoPendingScrapeWork> identified = <VideoPendingScrapeWork>[];
    final Set<String> ignoredKeys = await loadIgnoredVideoScrapeWorks(
      _database,
    );
    // 三张整表与规范身份索引都与来源无关：一轮计划各读一次，所有来源、所有
    // 作品共用（原先每个来源三次整表读、每部作品 2～2N 次查询）。
    VideoLibraryPlanSnapshot? snapshot;
    VideoCanonicalIdentityIndex? identities;
    for (final SourceLibraryRow source in await _localVideoSources()) {
      final VideoSourceScrapeSettingRow? settings = await _database
          .getVideoSourceScrapeSettings(source.id);
      if (settings?.enabled == false) continue;
      final VideoLibraryPlanSnapshot tables = snapshot ??=
          await VideoLibraryPlanSnapshot.load(_database);
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        _database,
      ).plan(source, snapshot: tables);
      for (final VideoSourceScrapeWork work in works) {
        // 成员文件全都不在磁盘上的作品不进任何一份清单（BUG-4055）。行与进度
        // 原样保留；文件回来（重新插盘 / 网络盘上线）下一次计划就自然回到队列。
        if (!await _hasPresentMember(work)) continue;
        final VideoPendingScrapeWork entry = VideoPendingScrapeWork(
          source: source,
          work: work,
        );
        final VideoCanonicalIdentityIndex index = identities ??=
            await VideoCanonicalIdentityIndex.load(_database);
        if (index.hasIdentity(work)) {
          identified.add(entry);
        } else if (ignoredKeys.contains(work.stableKey)) {
          // 已识别的作品照常进 identified（资料刷新 / 哈希补齐不受忽略影响）；
          // 忽略只作用于「没有身份」这一个判据。
          ignored.add(entry);
        } else {
          pending.add(entry);
        }
      }
    }
    return _PlannedWorks(
      pending: pending,
      ignored: ignored,
      identified: identified,
    );
  }

  /// [work] 至少有一个成员文件此刻还在磁盘上。逐个判、命中即停：正常作品只
  /// 碰一次文件系统，只有整部都不在的作品才会把成员判完。
  ///
  /// 已归档的成员（`archivedAt`：用户删了原件、留了记录）不探盘：它的文件按用户意愿
  /// 不在，资料留作纪念、不再自动刮；整部都归档的作品不进任何清单。
  Future<bool> _hasPresentMember(VideoSourceScrapeWork work) async {
    for (final VideoBookRow member in work.members) {
      if (member.archivedAt != null) continue;
      if (await _memberExists(
        rootRegistry.localPathOrEmpty(member.videoPath),
      )) {
        return true;
      }
    }
    return false;
  }

  /// 需要刷新资料的已识别作品（见 [_tmdbChangedTvIds] 的说明）。
  Future<List<VideoPendingScrapeWork>> _refreshBacklog(
    List<VideoPendingScrapeWork> identified,
  ) async {
    if (identified.isEmpty) return const <VideoPendingScrapeWork>[];
    final DateTime now = _now();
    // 主身份是 AniDB、details 快照还是标题目录摘要的作品：XML 拿得到就优先补全。
    // 走同一份刷新记账，补完快照换成完整 XML 后自然退出；XML 仍没取到（临时
    // 失败）的在 [refreshProbeInterval] 之后再试，不每轮重刮。
    final Set<int> catalogOnlyIds = (_isAniDbDetailReady?.call() ?? true)
        ? await anidbCatalogOnlyVideoWorkIds(_database)
        : const <int>{};
    final List<VideoPendingScrapeWork> catalogOnly = <VideoPendingScrapeWork>[];
    final List<VideoPendingScrapeWork> stale = <VideoPendingScrapeWork>[];
    final List<(VideoPendingScrapeWork, int, DateTime)> fresh =
        <(VideoPendingScrapeWork, int, DateTime)>[];
    final List<VideoPendingScrapeWork> due = <VideoPendingScrapeWork>[
      for (final VideoPendingScrapeWork entry in identified)
        if (switch (_ledger.refreshedAt(entry.work.stableKey)) {
          null => true,
          final DateTime refreshed =>
            now.difference(refreshed) >= refreshProbeInterval,
        })
          entry,
    ];
    final Map<String, VideoMetadataWorkRow> rows =
        await _canonicalWorksByStableKey(due);
    final Map<int, List<VideoMetadataProviderIdentityRow>> identities =
        await _database.getVideoMetadataIdentitiesOfWorks(<int>[
          for (final VideoMetadataWorkRow row in rows.values) row.id,
        ]);
    for (final VideoPendingScrapeWork entry in due) {
      final VideoMetadataWorkRow? row = rows[entry.work.stableKey];
      if (row == null) continue;
      if (catalogOnlyIds.contains(row.id)) {
        catalogOnly.add(entry);
        continue;
      }
      final DateTime scrapedAt = DateTime.fromMillisecondsSinceEpoch(
        row.updatedAt,
      );
      if (now.difference(scrapedAt) >= staleAfter) {
        if (stale.length < maxRefreshPerSweep) stale.add(entry);
        continue;
      }
      final int? tmdbId = _tmdbShowId(
        identities[row.id] ?? const <VideoMetadataProviderIdentityRow>[],
        row,
      );
      if (tmdbId != null) fresh.add((entry, tmdbId, scrapedAt));
    }
    // 上限 [maxRefreshPerSweep] 三类合算（保护 AniDB / TMDB 配额，下轮接着刷），
    // 摘要补全排最前。
    final List<VideoPendingScrapeWork> result = <VideoPendingScrapeWork>[
      ...catalogOnly,
      ...stale,
    ].take(maxRefreshPerSweep).toList();
    final TmdbChangedTvIdsProbe? probe = _tmdbChangedTvIds;
    final DateTime? lastProbe = _ledger.lastRefreshProbeAt;
    if (probe != null &&
        fresh.isNotEmpty &&
        (lastProbe == null ||
            now.difference(lastProbe) >= refreshProbeInterval)) {
      DateTime since = fresh.first.$3;
      for (final (_, _, DateTime scrapedAt) in fresh) {
        if (scrapedAt.isBefore(since)) since = scrapedAt;
      }
      _ledger.markRefreshProbe(now);
      final Set<int> changed;
      try {
        changed = await probe(since: since);
      } catch (_) {
        // 探针失败只是这一轮不刷；下次到点再问。
        return result;
      }
      for (final (VideoPendingScrapeWork entry, int tmdbId, _) in fresh) {
        if (changed.contains(tmdbId) && result.length < maxRefreshPerSweep) {
          result.add(entry);
        }
      }
    }
    return result;
  }

  /// 作品级 TMDB 剧 id（只对电视剧；电影不走 `/tv/changes`）。
  static int? _tmdbShowId(
    List<VideoMetadataProviderIdentityRow> identities,
    VideoMetadataWorkRow row,
  ) {
    if (row.mediaType != VideoMetadataMediaKind.tv.name) return null;
    for (final VideoMetadataProviderIdentityRow identity in identities) {
      if (identity.provider == VideoMetadataProviderKind.tmdb.name) {
        return int.tryParse(identity.externalId);
      }
    }
    return null;
  }

  /// 已识别作品里还有成员没记过文件级 AniDB 身份的那些（哈希待补）。
  Future<List<VideoPendingScrapeWork>> _hashBacklog(
    List<VideoPendingScrapeWork> identified,
  ) async {
    if (identified.isEmpty) return const <VideoPendingScrapeWork>[];
    final Set<StoredPath> known = await _database.anidbFileIdentityPaths(
      identified.expand(
        (VideoPendingScrapeWork entry) => <StoredPath>[
          for (final VideoBookRow m in entry.work.members) ?m.videoPath,
        ],
      ),
    );
    return <VideoPendingScrapeWork>[
      for (final VideoPendingScrapeWork entry in identified)
        if (entry.work.members.any(
          (VideoBookRow m) =>
              m.videoPath != null && !known.contains(m.videoPath),
        ))
          entry,
    ];
  }

  /// 自动补刮一轮，并返回当前待确认作品清单（[sweepRound] 的清单那一半）。
  ///
  /// 只在「库里可能有新作品」时调用（进视频页、条目集合变化、服务端扫描后）；
  /// 刮削结果变化走 [refreshPendingAfterScrapeResults]。
  ///
  /// 一次查库两用：清单喂视频页的待确认提醒条，其中没自动试过的作品同时进补刮
  /// 批次。总闸关、controller 忙、作品已试过都只是不发起批次，**清单照常返回**
  /// ——「不自动刮」不等于「不告诉用户有东西待确认」。
  ///
  /// BUG-5387：整轮登记成本库的后台工作。关库 / 换库（备份恢复等）时被取消，取消后的
  /// SQL 发不出去，关库等它退出才真关；被取消的这轮沿用上一份清单。
  Future<List<VideoPendingScrapeWork>> sweepAndListPending() async =>
      (await sweepRound()).pendingAtPlan;

  /// 自动补刮一轮，返回这一轮的结果（见 [VideoScrapeSweepRound]）。被挡下的轮次
  /// 立刻以 deferred 返回，要等兑现的那一轮用 [sweepUntilSettled]。
  Future<VideoScrapeSweepRound> sweepRound() async {
    try {
      return await _database.runBackgroundWork<VideoScrapeSweepRound>(
        'video.scrapeSweep',
        (DatabaseWorkToken _) => _sweepRoundInWork(),
      );
    } on DatabaseWorkCancelledException {
      final VideoScrapeSweepRound cancelled = VideoScrapeSweepRound(
        status: VideoScrapeSweepStatus.cancelled,
        pendingAtPlan: _lastPending,
      );
      // 库关了，兑现的那一轮也发不出去：还在等的请求一并以 cancelled 结束。
      _settleDeferred(cancelled);
      return cancelled;
    }
  }

  /// 补刮到「这次请求对应的那一轮」真的收场为止：本轮被挡下就等兑现它的那一轮。
  /// 返回值永远不是 deferred。
  Future<VideoScrapeSweepRound> sweepUntilSettled() async {
    final VideoScrapeSweepRound round = await sweepRound();
    final Future<VideoScrapeSweepRound>? fulfilment = round.fulfilment;
    return fulfilment == null ? round : await fulfilment;
  }

  Future<VideoScrapeSweepRound> _sweepRoundInWork() async {
    if (_sweeping || _controller.isBusy) return _deferUntilIdle(_lastPending);
    _sweeping = true;
    _sweepDeferred = false;
    // 这一轮兑现此前被挡下的请求：收尾时把结果交给等它的人。
    final Completer<VideoScrapeSweepRound>? serving = _deferredFulfilment;
    _deferredFulfilment = null;
    VideoScrapeSweepRound? settled;
    Object? thrown;
    try {
      return settled = await _runRound();
    } catch (error) {
      thrown = error;
      rethrow;
    } finally {
      _sweeping = false;
      if (serving != null) {
        if (settled == null) {
          final bool cancelled = thrown is DatabaseWorkCancelledException;
          serving.complete(
            VideoScrapeSweepRound(
              status: cancelled
                  ? VideoScrapeSweepStatus.cancelled
                  : VideoScrapeSweepStatus.failed,
              pendingAtPlan: _lastPending,
              error: cancelled ? null : thrown,
            ),
          );
        } else {
          // 这一轮中途又被挡下：接着等兑现它的那一轮。
          serving.complete(settled.fulfilment ?? settled);
        }
      }
      // 本轮在飞期间有条目变化被挡下：这里兑现（控制器仍忙则等它忙→闲时由
      // [_onControllerChanged] 兑现）。
      if (!_disposed && _sweepDeferred && !_controller.isBusy) {
        _runDeferred();
      }
    }
  }

  /// 一轮的正文：计划 → 选作品 → 发批次并等它跑完。调用方已置 [_sweeping]。
  Future<VideoScrapeSweepRound> _runRound() async {
    final _PlannedWorks planned;
    try {
      planned = await _plannedWorks();
    } catch (error, stack) {
      if (error is DatabaseWorkCancelledException) rethrow;
      // 计划失败 ≠ 「没有待确认作品」：留痕，沿用上一份清单（不拿空清单盖掉
      // 提醒条），本轮不发批次。
      engineLog.log('VideoLibraryScrapeSweep.plan', error, stack);
      return VideoScrapeSweepRound(
        status: VideoScrapeSweepStatus.failed,
        pendingAtPlan: _lastPending,
        error: error,
      );
    }
    final List<VideoPendingScrapeWork> pending = _lastPending = planned.pending;
    if (_isEnabled != null && !_isEnabled()) {
      return VideoScrapeSweepRound(
        status: VideoScrapeSweepStatus.disabled,
        pendingAtPlan: pending,
      );
    }
    // 不排队：已有批次在跑就不发批次，避免和手动刮削抢互斥门；请求记下，
    // 批次结束时兑现。
    if (_controller.isBusy) return _deferUntilIdle(pending);
    await _ledger.ensureLoaded(fingerprint: _ledgerFingerprint);
    final DateTime startedAt = _now();
    final bool hashReady = _isHashReady?.call() ?? false;
    final Map<SourceLibraryRow, List<VideoSourceScrapeWork>> subsets =
        <SourceLibraryRow, List<VideoSourceScrapeWork>>{};
    final List<String> claimed = <String>[];
    void claim(VideoPendingScrapeWork entry) {
      if (_ledger.wasAttemptedRecently(entry.work.stableKey, startedAt)) {
        return;
      }
      claimed.add(entry.work.stableKey);
      subsets
          .putIfAbsent(entry.source, () => <VideoSourceScrapeWork>[])
          .add(entry.work);
    }

    // 下载任务确认过身份的作品不看标题能不能认：协调器会照那份身份直取
    // （见 `downloadConfirmedLookupsForWorks`）。
    final Set<String> downloadConfirmed = (await _downloadConfirmedKeys(
      pending,
    ));
    for (final VideoPendingScrapeWork entry in pending) {
      if (!entry.work.hasIdentifiableTitle &&
          !hashReady &&
          !downloadConfirmed.contains(entry.work.stableKey)) {
        continue;
      }
      claim(entry);
    }
    if (hashReady) {
      for (final VideoPendingScrapeWork entry in await _hashBacklog(
        planned.identified,
      )) {
        claim(entry);
      }
    }
    // 资料刷新（变过的 / 过期的已识别作品）：不走「自动试过」记账（那是
    // 「查无就不再自动试」的记账，刷新要能周期性重来），按刷新时刻自己记。
    final List<String> refreshing = <String>[];
    for (final VideoPendingScrapeWork entry in await _refreshBacklog(
      planned.identified,
    )) {
      if (claimed.contains(entry.work.stableKey)) continue;
      refreshing.add(entry.work.stableKey);
      subsets
          .putIfAbsent(entry.source, () => <VideoSourceScrapeWork>[])
          .add(entry.work);
    }
    if (subsets.isEmpty) {
      await _saveLedger();
      return VideoScrapeSweepRound(
        status: VideoScrapeSweepStatus.nothingToDo,
        pendingAtPlan: pending,
      );
    }
    if (_controller.isBusy) return _deferUntilIdle(pending);
    // 记账放在真正提交批次前一刻：中途被互斥门挡回的作品不算「已尝试」，
    // 否则再也不会自动碰它们。
    //
    // 从上面这次 isBusy 判定到提交批次之间**没有 await**：控制器在「已有批次
    // 在跑」时会把那个批次原样交回来，中间一让出，别处起的批次就会被当成本轮
    // 的——作品记了账却没刮，报告也不是这一批的。记账先落内存，落盘与批次
    // 并行。
    final DateTime submittedAt = _now();
    _ledger.markAttempted(claimed, submittedAt);
    _ledger.markRefreshed(refreshing, submittedAt);
    final Future<_BatchOutcome> batch = _controller
        .scrapeWorkSubsets(subsets)
        .then<_BatchOutcome>(
          (SourceScrapeReport report) =>
              (report: report, error: null, stack: null),
          onError: (Object error, StackTrace stack) =>
              (report: null, error: error, stack: stack),
        );
    await _saveLedger();
    final _BatchOutcome outcome = await batch;
    final SourceScrapeReport? report = outcome.report;
    if (report == null) {
      // 后台静默批次：单轮失败不打扰页面（不抛、不提示），但原因必须留痕。
      // 失败的作品已记账，不反复重试。
      final Object error = outcome.error!;
      engineLog.log('VideoLibraryScrapeSweep.batch', error, outcome.stack);
      final bool cancelled = error is DatabaseWorkCancelledException;
      return VideoScrapeSweepRound(
        status: cancelled
            ? VideoScrapeSweepStatus.cancelled
            : VideoScrapeSweepStatus.failed,
        pendingAtPlan: pending,
        error: cancelled ? null : error,
      );
    }
    // 只因资料源 / AI 临时不可用（504 / 握手失败 / 超时 / 限流 / AI 请求失败）
    // 而没认出的作品不是「查无」：改按短间隔
    // （[VideoScrapeSweepLedger.transientRetryAfter]）退避，而不是挡 7 天
    // （BUG-2796）；也不是直接撤账——撤账后任意一次触发都会重新认领它，
    // 资料源连不上期间同一作品被反复重刮（BUG-3072）。AI 失败记在 warnings
    // （作品本身是待确认，不算错）。
    final List<String> transient = <String>[
      for (final SourceScrapeIssue issue in <SourceScrapeIssue>[
        ...report.errors,
        ...report.warnings,
      ])
        if (issue.providerUnavailable &&
            issue.workKey != null &&
            claimed.contains(issue.workKey))
          issue.workKey!,
    ];
    if (transient.isNotEmpty) {
      _ledger.markTransientFailure(transient, _now());
      await _saveLedger();
    }
    return VideoScrapeSweepRound(
      status: report.cancelled
          ? VideoScrapeSweepStatus.cancelled
          : VideoScrapeSweepStatus.completed,
      pendingAtPlan: pending,
      report: report,
    );
  }

  VideoScrapeSweepRound _deferUntilIdle(List<VideoPendingScrapeWork> pending) {
    // 调度器已释放：不会再有兑现的那一轮（[_onControllerChanged] 已摘、收尾也
    // 不再发起），登记一个等待只会让等它的人永远等下去。
    if (_disposed) {
      return VideoScrapeSweepRound(
        status: VideoScrapeSweepStatus.cancelled,
        pendingAtPlan: pending,
      );
    }
    _sweepDeferred = true;
    final Completer<VideoScrapeSweepRound> waiting = _deferredFulfilment ??=
        Completer<VideoScrapeSweepRound>();
    return VideoScrapeSweepRound(
      status: VideoScrapeSweepStatus.deferred,
      pendingAtPlan: pending,
      fulfilment: waiting.future,
    );
  }

  Future<void> _saveLedger() =>
      _ledger.save(now: _now(), refreshWindow: refreshProbeInterval);

  /// 本机全部可刮削范围（来源 + 无来源本机视频；「仅此一次」导入的临时行不在内，
  /// 见 [localVideoScrapeScopes]）。
  Future<List<SourceLibraryRow>> _localVideoSources() =>
      localVideoScrapeScopes(_database);

  Future<Set<String>> _downloadConfirmedKeys(
    List<VideoPendingScrapeWork> pending,
  ) async {
    try {
      return (await downloadConfirmedLookupsForWorks(
        _database,
        <VideoSourceScrapeWork>[
          for (final VideoPendingScrapeWork entry in pending) entry.work,
        ],
      )).keys.toSet();
    } catch (error, stack) {
      // 查不到下载记录只是少一条「绕过标题判据」的通道，照常按标题补刮；原因
      // 必须留痕。
      engineLog.log('VideoLibraryScrapeSweep.downloadConfirmed', error, stack);
      return const <String>{};
    }
  }

  /// [entries] 各自的规范作品行（锚定同 [canonicalVideoMetadataWork]），按
  /// `stableKey` 索引；没有行的不在表里。
  Future<Map<String, VideoMetadataWorkRow>> _canonicalWorksByStableKey(
    List<VideoPendingScrapeWork> entries,
  ) async => <String, VideoMetadataWorkRow>{
    for (final VideoMetadataWorkRow row
        in await _database.getVideoMetadataWorksFor(
          collectionIds: <int>[
            for (final VideoPendingScrapeWork entry in entries)
              ?entry.work.collection?.id,
          ],
          bookUids: <String>[
            for (final VideoPendingScrapeWork entry in entries)
              if (entry.work.collection == null)
                entry.work.members.single.bookUid,
          ],
        ))
      if (row.collectionId case final int collectionId)
        'collection:$collectionId': row
      else
        'book:${row.bookUid}': row,
  };
}

/// 计划器作品对应的规范作品行（按合集 id / bookUid 锚定）。
Future<VideoMetadataWorkRow?> canonicalVideoMetadataWork(
  FushiDatabase database,
  VideoSourceScrapeWork work,
) => work.collection == null
    ? database.getVideoMetadataWorkByBook(work.members.single.bookUid)
    : database.getVideoMetadataWorkByCollection(work.collection!.id);

/// 主身份是 AniDB、且 details 快照仍是标题目录摘要
/// （[AniDbVideoMetadataProvider.catalogOnlyPayloadKey]）的规范作品 id。
///
/// AniDB HTTP anime XML 不可用时 provider 退回离线标题目录：作品只有标题，没有
/// 类型 / 年份 / 集数。完整 XML 刮完后快照整份替换（不再带这个键），所以这份
/// 集合就是「还缺 AniDB 详情」的作品。一条查询读完，不逐作品查库。
Future<Set<int>> anidbCatalogOnlyVideoWorkIds(FushiDatabase database) async {
  const String key = AniDbVideoMetadataProvider.catalogOnlyPayloadKey;
  final List<QueryRow> rows = await database
      .customSelect(
        'SELECT i.work_id AS wid, s.raw_json AS raw '
        'FROM video_metadata_provider_identities i '
        'JOIN video_metadata_raw_snapshots s '
        "ON s.identity_key = i.identity_key AND s.snapshot_kind = 'details' "
        "WHERE i.provider = 'anidb' AND i.is_primary = 1 "
        'AND i.work_id IS NOT NULL AND s.raw_json LIKE ?',
        variables: <Variable<Object>>[Variable<String>('%$key%')],
      )
      .get();
  final Set<int> ids = <int>{};
  for (final QueryRow row in rows) {
    final Object? decoded;
    try {
      decoded = jsonDecode(row.read<String>('raw'));
    } on FormatException {
      continue;
    }
    if (decoded is Map && decoded[key] == true) ids.add(row.read<int>('wid'));
  }
  return ids;
}

/// 规范身份存在判据：works 行存在且至少有一条作品级 provider 身份。合集单元
/// 没有合集级作品行时，成员**各自**拥有带身份的作品行也算（按 AniDB 作品拆成
/// 多部电影的目录——它不是待确认，也不该反复进自动补刮）。
///
/// 补刮（选谁进批次）与协调器（下载确认身份只给还没有规范身份的作品，不覆盖
/// 用户后来手动改过的绑定）共用这一个判据。
Future<bool> hasCanonicalVideoMetadataIdentity(
  FushiDatabase database,
  VideoSourceScrapeWork work,
) async {
  final VideoMetadataWorkRow? row = await canonicalVideoMetadataWork(
    database,
    work,
  );
  if (row != null) {
    return (await database.getVideoMetadataProviderIdentities(
      workId: row.id,
    )).isNotEmpty;
  }
  if (work.collection == null || work.members.isEmpty) return false;
  final Set<String> members = <String>{
    for (final VideoBookRow member in work.members) member.bookUid,
  };
  final List<VideoMetadataWorkRow> owned = await database
      .getVideoMetadataWorksFor(
        collectionIds: const <int>[],
        bookUids: members,
      );
  if (owned.length < members.length) return false;
  // 只含有身份的作品：每个成员的作品都要在里面。
  final Map<int, List<VideoMetadataProviderIdentityRow>> identities =
      await database.getVideoMetadataIdentitiesOfWorks(<int>[
        for (final VideoMetadataWorkRow row in owned) row.id,
      ]);
  return identities.length == owned.length;
}

/// [hasCanonicalVideoMetadataIdentity] 的整库批量版：作品行与「带作品级
/// provider 身份的作品 id」各读一次，之后逐作品判定不再查库。判据与单作品版
/// 逐条相同（合集行优先；合集没有作品行时要求每个成员各自有带身份的作品行）。
///
/// 只在一轮计划内使用，不跨轮缓存——刮削写身份后下一轮重新读。
class VideoCanonicalIdentityIndex {
  VideoCanonicalIdentityIndex._({
    required Map<int, int> workIdByCollection,
    required Map<String, int> workIdByBook,
    required Set<int> identifiedWorkIds,
  }) : _workIdByCollection = workIdByCollection,
       _workIdByBook = workIdByBook,
       _identifiedWorkIds = identifiedWorkIds;

  final Map<int, int> _workIdByCollection;
  final Map<String, int> _workIdByBook;
  final Set<int> _identifiedWorkIds;

  static Future<VideoCanonicalIdentityIndex> load(
    FushiDatabase database,
  ) async {
    final Map<int, int> byCollection = <int, int>{};
    final Map<String, int> byBook = <String, int>{};
    for (final VideoMetadataWorkRow row
        in await database.getAllVideoMetadataWorks()) {
      final int? collectionId = row.collectionId;
      if (collectionId != null) byCollection[collectionId] = row.id;
      final String? bookUid = row.bookUid;
      if (bookUid != null) byBook[bookUid] = row.id;
    }
    final $VideoMetadataProviderIdentitiesTable table =
        database.videoMetadataProviderIdentities;
    final List<TypedResult> rows =
        await (database.selectOnly(table, distinct: true)
              ..addColumns(<Expression<Object>>[table.workId])
              ..where(table.workId.isNotNull()))
            .get();
    return VideoCanonicalIdentityIndex._(
      workIdByCollection: byCollection,
      workIdByBook: byBook,
      identifiedWorkIds: <int>{
        for (final TypedResult row in rows)
          if (row.read(table.workId) case final int workId) workId,
      },
    );
  }

  bool hasIdentity(VideoSourceScrapeWork work) {
    final MediaCollectionRow? collection = work.collection;
    final int? workId = collection == null
        ? _workIdByBook[work.members.single.bookUid]
        : _workIdByCollection[collection.id];
    if (workId != null) return _identifiedWorkIds.contains(workId);
    if (collection == null) return false;
    for (final VideoBookRow member in work.members) {
      final int? owned = _workIdByBook[member.bookUid];
      if (owned == null || !_identifiedWorkIds.contains(owned)) return false;
    }
    return work.members.isNotEmpty;
  }
}

/// 一批补刮的收场：报告，或批次抛出的错误。
typedef _BatchOutcome = ({
  SourceScrapeReport? report,
  Object? error,
  StackTrace? stack,
});

class _PlannedWorks {
  const _PlannedWorks({
    this.pending = const <VideoPendingScrapeWork>[],
    this.ignored = const <VideoPendingScrapeWork>[],
    this.identified = const <VideoPendingScrapeWork>[],
  });

  /// 没有规范身份、用户也没忽略的作品（待确认清单 + 自动补刮候选）。
  final List<VideoPendingScrapeWork> pending;

  /// 没有规范身份、但用户选了「忽略」的作品：不提醒、不自动补刮。
  final List<VideoPendingScrapeWork> ignored;

  /// 已有规范身份的作品（只在哈希就绪时看成员是否缺文件身份）。
  final List<VideoPendingScrapeWork> identified;
}
