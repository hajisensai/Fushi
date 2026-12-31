import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart'
    show appFontSyncLocal;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/storage/storage_usage_service.dart'
    show formatStorageBytes;
import 'package:fushi/src/sync/sync_activity.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_baseline_scope.dart'
    show signOutSyncBackend;
import 'package:fushi/src/sync/sync_compare_dialog.dart';
import 'package:fushi/src/sync/sync_conflict_decider.dart';
import 'package:fushi/src/sync/sync_conflict_prompter.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_message_dialog.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_peer_gap_ui.dart'
    show syncProgressOnlyLimitReachedLine;
import 'package:fushi/src/sync/sync_progress.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 手动同步完成后的 SnackBar 摘要（消费 [SyncRunReport]）。纯函数，便于单测边界：
/// 全 0 → "无新增"；多类型 → ` · ` 拼接；有失败 → 追加失败计数后缀。
@visibleForTesting
String summarizeSyncReport(SyncRunReport r) {
  final int downloadedBooks = r.booksImported + r.booksRecovered;
  final List<String> parts = <String>[
    if (downloadedBooks > 0) t.sync_now_books_in(count: downloadedBooks),
    if (r.dictionariesImported > 0)
      t.sync_now_dicts_in(count: r.dictionariesImported),
    if (r.dictionariesExported > 0)
      t.sync_now_dicts_out(count: r.dictionariesExported),
    // 两边版本不同却分不出新旧的词典没有动，不能混进「无变化」。
    if (r.dictionariesUndecided.isNotEmpty)
      t.sync_now_dicts_undecided(names: r.dictionariesUndecided.join(', ')),
    if (r.audiobooksImported > 0)
      t.sync_now_audio_in(count: r.audiobooksImported),
    if (r.audiobooksExported > 0)
      t.sync_now_audio_out(count: r.audiobooksExported),
    if (r.localAudioImported > 0)
      t.sync_now_local_audio_in(count: r.localAudioImported),
    if (r.localAudioExported > 0)
      t.sync_now_local_audio_out(count: r.localAudioExported),
    if (r.fontsImported > 0) t.sync_now_fonts_in(count: r.fontsImported),
    if (r.fontsExported > 0) t.sync_now_fonts_out(count: r.fontsExported),
    // BUG-4302：进度 / 断点也是这一轮的变化，各成一类；否则只同步了进度的一轮
    // 显示「无变化」。
    if (r.bookProgressReceived > 0)
      t.sync_now_book_progress_in(count: r.bookProgressReceived),
    if (r.bookProgressSent > 0)
      t.sync_now_book_progress_out(count: r.bookProgressSent),
    if (r.videoPositionsReceived > 0)
      t.sync_now_video_progress_in(count: r.videoPositionsReceived),
    if (r.videoPositionsSent > 0)
      t.sync_now_video_progress_out(count: r.videoPositionsSent),
    if (r.audiobookPositionsReceived > 0)
      t.sync_now_audio_progress_in(count: r.audiobookPositionsReceived),
    if (r.audiobookPositionsSent > 0)
      t.sync_now_audio_progress_out(count: r.audiobookPositionsSent),
    // BUG-4501：设置同步与互联服务配置也是这一轮的变化；只同步了设置的一轮
    // 此前同样落到「无变化」。
    if (r.settingsImported > 0)
      t.sync_now_settings_in(count: r.settingsImported),
    if (r.settingsExported > 0)
      t.sync_now_settings_out(count: r.settingsExported),
    if (r.serviceConfigsImported > 0)
      t.sync_now_service_configs_in(count: r.serviceConfigsImported),
    if (r.sourcesShared > 0)
      t.sync_now_sources_shared_in(count: r.sourcesShared),
    // 来源共享里换了签名者的插件不自动装（凭据与存储会被清空），要用户在本机自己装。
    if (r.sourceShareSignerChanged.isNotEmpty)
      t.sync_now_source_share_signer_changed(
        names: r.sourceShareSignerChanged.join(', '),
      ),
  ];
  final String head = parts.isEmpty ? t.sync_now_no_changes : parts.join(' · ');
  final String done = t.sync_now_done(detail: head);
  if (r.errors.isEmpty) return done;
  String failed = '$done${t.sync_now_failed_suffix(count: r.errors.length)}';
  // 拍板 other-sync-peer-version-errors：对端版本过旧导致没同步的维度不能只混进
  // 「N 项失败」——该做的是升级对端，要直说。具体哪几项在同步任务面板逐行列出。
  // 降级同步的维度（[SyncPeerGapDimension.degraded]）照样同步了，不能算进「没同步」。
  final String? peerOutdated = _peerOutdatedSummary(r.peerGaps);
  if (peerOutdated != null) failed = '$failed · $peerOutdated';
  // progress-only 记录满了不是网络抖动：要去 host 清理旧条目，直说。
  if (r.progressOnlyLimitReached) {
    failed = '$failed · ${syncProgressOnlyLimitReachedLine()}';
  }
  // BUG-1324：鉴权类失败不能和网络抖动一样只计进「N 项失败」——那句话里
  // 没有任何可操作信息。「凭据不被接受」要说去重新登录；「服务端拒绝」要把
  // 服务端给的原因原样摆出来，并说明这不是登录问题（否则用户会去反复重配
  // 一个根本没问题的 token，BUG-1311 的原始症状）。只拿第一条：报告已去重，
  // 同一轮里同因的几百条只会剩一条。
  if (r.authFailures.isEmpty) return failed;
  final SyncAuthFailure auth = r.authFailures.first;
  return '$failed · '
      '${friendlySyncAuthFailure(auth.kind, auth.serverReason)}';
}

/// 「对端版本过旧」那一句：没同步的与降级同步的分开数（拍板
/// other-sync-peer-version-errors）。只算 [SyncPeerGap.outdated]——对端不支持（升级也
/// 解决不了）不叫用户升级。没有就返回 null。
String? _peerOutdatedSummary(List<SyncPeerGap> gaps) {
  int missing = 0;
  int limited = 0;
  for (final SyncPeerGap g in gaps) {
    if (!g.outdated) continue;
    if (g.dimension.degraded) {
      limited++;
    } else {
      missing++;
    }
  }
  if (missing > 0 && limited > 0) {
    return t.sync_now_peer_outdated_mixed(missing: missing, limited: limited);
  }
  if (missing > 0) return t.sync_now_peer_outdated(count: missing);
  if (limited > 0) return t.sync_now_peer_outdated_degraded(count: limited);
  return null;
}

/// 鉴权失败后是否应当登出。这是一个**判断**，不是一个副作用，故抽成纯函数：
/// 登出会毁掉用户的会话，它的判据必须能被直接钉住（BUG-1323）。
///
/// - [SyncAuthFailureKind.credentials]（401 / 未配置 / OAuth 失效）：会话真的完了，
///   必须登出，否则账号行不退回「未登录」，用户无从重新登录（TODO-836）。
/// - [SyncAuthFailureKind.forbidden]（403）：凭据已被接受，只是服务端拒了这一次
///   请求。登出就是用一条服务端策略抢先毁掉一个好端端的会话。
/// - [SyncAuthFailureKind.browserTimeout]（BUG-1348）：浏览器的授权回调压根没回到
///   app，跟凭据毫无关系。登出只会把用户手上可能仍然有效的会话一起毁掉。
/// - [SyncAuthFailureKind.cancelled]（BUG-2120）：用户自己在等待对话框里点了取消。
///   连错误都算不上，更不该动会话。
///
/// **逐值 switch，而不是 `!error.isForbidden`**：后者是「非 A 即 B」，
/// [SyncAuthFailureKind] 一加新值就被默默归进「该登出」那一边，而编译器一声不吭
/// （`browserTimeout` 加进来时就正是如此）。switch 表达式对枚举强制穷尽 —— 新增值
/// 不显式给出登出决定就编译不过。
bool shouldSignOutOnAuthError(SyncAuthError error) => switch (error.kind) {
  SyncAuthFailureKind.credentials => true,
  SyncAuthFailureKind.forbidden => false,
  SyncAuthFailureKind.browserTimeout => false,
  SyncAuthFailureKind.cancelled => false,
  // BUG-2377：互联的「登出」会清空 `sync_hibiki_client_urls`——全部对端地址、
  // TOFU 指纹和 per-peer token 一起没。用一台对端的 401 去清整份配对配置，
  // 正是 BUG-1550 / BUG-1578 要消灭的株连。凭据失效由配对流程处理，不在这
  // 里代劳。（`shouldSignOutChannelOnAuthError` 已按通道拦了一层，这里是同
  // 一决定的第二道：裸 SyncAuthError 走不到那层。）
  SyncAuthFailureKind.pairingRejected => false,
  // 压根没有凭据可丢，登出无事可做。
  SyncAuthFailureKind.pairingNotConfigured => false,
  // BUG-2631：服务端回的是网页，凭据根本没被评估过；要改的是地址，不是会话。
  SyncAuthFailureKind.htmlPage => false,
  // BUG-6813：对方身份可疑，凭据没送出去；登出会把服务器地址和凭据一起清掉。
  SyncAuthFailureKind.hostKeyChanged => false,
};

/// 一条**具名通道**的鉴权失败之后，该不该对这条通道执行登出（BUG-1578）。
///
/// 两层判据，缺一不可：
/// 1. 错误本身是不是「会话真的完了」——沿用 [shouldSignOutOnAuthError]。
/// 2. 这条通道的登出是不是**只**丢会话。互联通道不是：
///    `InterconnectSyncBackend.signOut` 会清空 `sync_hibiki_client_urls`，把全部
///    对端地址、TOFU 指纹和 per-peer token 一并抹掉。而 BUG-1550 把凭据做成
///    per-peer 的全部意义就是「一台对端拒了我，不株连其余对端」——用一台的 401 去
///    清空整份配对配置，正是那条修复要消灭的行为。互联的凭据失效由配对流程处理，
///    不在这里代劳。
///
/// 这个函数**不**负责「登出谁」：那由异常自带的 [SyncChannelAuthError.channel] 决定。
/// 在此之前 UI 是拿 `getBackendType()` 猜的，于是互联对端的一次 401 会去登出用户的
/// Google Drive 会话并清掉云通道的目录缓存 —— 两条通道都被一条错误打坏。
bool shouldSignOutChannelOnAuthError(SyncChannelAuthError e) {
  if (e.channel.isInterconnect) return false;
  return shouldSignOutOnAuthError(e.error);
}

/// 本地化的同步阶段名（进度行用）。
String syncPhaseLabel(SyncPhase phase) {
  switch (phase) {
    case SyncPhase.remoteListing:
      return t.sync_progress_remote_listing;
    case SyncPhase.books:
      return t.sync_progress_books;
    case SyncPhase.readingData:
      return t.sync_progress_reading;
    case SyncPhase.dictionaries:
      return t.sync_progress_dictionaries;
    case SyncPhase.localAudio:
      return t.sync_progress_local_audio;
    case SyncPhase.audiobooks:
      return t.sync_progress_audiobooks;
    case SyncPhase.videos:
      return t.sync_progress_videos;
    case SyncPhase.fonts:
      return t.sync_progress_fonts;
    case SyncPhase.statistics:
      return t.sync_progress_statistics;
    case SyncPhase.collections:
      return t.sync_progress_collections;
    case SyncPhase.settings:
      return t.sync_progress_settings;
    case SyncPhase.deletions:
      return t.sync_progress_deletions;
    case SyncPhase.pendingMines:
      return t.sync_progress_pending_mines;
    case SyncPhase.finishing:
      return t.sync_progress_finishing;
  }
}

/// "阶段 (k/N) 标题 · 速率" —— 阶段没有条目总数时省略计数，没在走字节时省略速率。
String syncProgressLine(SyncProgress p) {
  final String phase = syncPhaseLabel(p.phase);
  if (p.itemTotal <= 0) return phase;
  final String? title = p.title;
  final double? rate = p.bytesPerSecond;
  return <String>[
    '$phase (${p.itemIndex + 1}/${p.itemTotal})',
    if (title != null && title.isNotEmpty) title,
    if (rate != null) '· ${formatStorageBytes(rate.round())}/s',
  ].join(' ');
}

/// 没有阶段 tick 可显示时的兜底行 —— 说清这轮同步**是谁**。
///
/// 全量 sweep 在第一个阶段 tick 之前有一整段准备期（等锁 / 读开关 / 走网络鉴权），
/// 合集与单本两条路径则全程没有阶段结构。以前这三种情况一律显示空白，进度条成了
/// 一条无法解读的线。
String syncActivityLine(SyncActivity a) {
  switch (a.kind) {
    case SyncActivityKind.fullSweep:
      return t.sync_progress_preparing;
    case SyncActivityKind.collections:
      return t.sync_progress_collections;
    case SyncActivityKind.singleBook:
      final String? title = a.title;
      return (title == null || title.isEmpty)
          ? t.sync_progress_book
          : t.sync_progress_book_titled(title: title);
    case SyncActivityKind.assetTransfer:
      return t.sync_progress_asset_transfer;
  }
}

/// 上一轮同步的结局行（设置页「立即同步」在空闲时显示）。
///
/// 关键的是 [SyncOutcomeReason.noChannels]：一条通道都没通过认证意味着**什么也
/// 没同步**，而在补上这行之前它与正常跑完在界面上完全同形。
String syncOutcomeLine(SyncRunOutcome o) {
  switch (o.reason) {
    case SyncOutcomeReason.completed:
      return t.sync_last_completed(count: o.channelsRun);
    case SyncOutcomeReason.noChannels:
      return t.sync_last_no_channels;
    case SyncOutcomeReason.nothingToSync:
      return t.sync_last_nothing;
    case SyncOutcomeReason.autoDisabled:
      return t.sync_last_auto_disabled;
    case SyncOutcomeReason.cooledDown:
      return t.sync_last_cooled_down;
    case SyncOutcomeReason.failed:
      return t.sync_last_failed;
    case SyncOutcomeReason.peerOffline:
      return t.sync_last_peer_offline;
    case SyncOutcomeReason.cancelled:
      return t.sync_last_cancelled;
  }
}

/// 手动同步在 UI 层的**单一入口**：跑 [runManualFullSync]，再统一处理三种 outcome
/// 的提示、逐通道冲突解决、鉴权失效登出。
///
/// 设置页的「立即同步」行和各媒体页的下拉刷新共用这一条路径 —— 否则「跑同步 +
/// 反馈」那套（冲突必须按**各自通道的后端**呈现、[SyncAuthError] 必须登出以让登录
/// 按钮回来）会被复制成 N 份，任何一份漏掉一步就是静默写错端或卡在无效会话。
///
/// [announceNotConfigured] / [announceBusy] / [announceCompleted] 控制三种结果是否
/// 弹 SnackBar。下拉刷新把前两者关掉：绝大多数用户没配云同步，每次下拉都弹「同步
/// 不可用」纯属噪音；已有同步在跑时用户下拉，结果与他期望的一致（数据照样会更
/// 新），不需要打断。冲突提示和错误提示**永远**给 —— 那是不能吞的东西。
///
/// 返回实际发生的 outcome，调用方可据此决定后续（下拉刷新据此不重复刷列表）。
/// 全程不抛：错误都转成用户可读的 SnackBar。
///
/// [onlyChannels] 透传给 [runManualFullSync]：缺省 null = 全部已启用通道。
///
/// [conflictDecider]：非交互裁决器（CLI / AI，见 `sync_conflict_decider.dart`）。给了就
/// 不弹冲突窗，逐通道交给它按策略落地；null = 照旧弹窗让用户选。
Future<ManualSyncOutcome> runManualSyncWithFeedback({
  required BuildContext context,
  required AppModel appModel,
  bool announceNotConfigured = true,
  bool announceBusy = true,
  bool announceCompleted = true,
  Set<SyncAssetChannelScope>? onlyChannels,
  SyncConflictDecider? conflictDecider,
}) {
  return _runWithSyncFeedback(
    context: context,
    appModel: appModel,
    announceNotConfigured: announceNotConfigured,
    announceBusy: announceBusy,
    announceCompleted: announceCompleted,
    conflictDecider: conflictDecider,
    run: () => runManualFullSync(
      onlyChannels: onlyChannels,
      db: appModel.database,
      dictionaryResourceRoot: appModel.dictionaryResourceDirectory,
      audioDatabaseRoot: Directory(
        EngineStorageArea.audiobooks.slashJoinedPathUnder(
          appModel.appDirectory.path,
        ),
      ),
      tempDir: appModel.temporaryDirectory,
      // [run] 在外壳的模块门 / 在飞 guard 之后、第一个 await 之前同步调用，这时 context 还有效。
      localAudioEntries: ProviderScope.containerOf(
        context,
        listen: false,
      ).read(localAudioProvider).global.entries,
      onLocalAudioImported: appModel.importSyncedLocalAudioDb,
      onPostRun: appModel.syncHost.refreshAfterSyncRun,
    ),
  );
}

/// 媒体页「下拉刷新 = 手动同步」的**唯一入口**（书架、视频、词典三页共用）。
///
/// 下拉刷新是同步的隐式入口，必须跟随「同步与备份 + 互联」模块门（反馈 SJeJd5EEZO）。
/// 门本身在同步层（[syncModuleGate]，经 [_runWithSyncFeedback] 与 [runManualFullSync]
/// 兑现），悬浮球「同步」、桌面控制通道 `sync run`、设置页「立即同步」走的是同一道门，
/// 这里不另写一份。
///
/// 模块关时返回 [ManualSyncOutcome.moduleDisabled]、不跑同步、不出任何提示（调用方
/// 照常刷新本地列表）。模块开时等价于关掉 notConfigured / busy 两种提示的
/// [runManualSyncWithFeedback]：绝大多数用户没配云同步，每次下拉都弹「同步不可用」
/// 纯属噪音；已有同步在飞时用户下拉，数据照样会更新，不必打断。冲突 / 错误提示照给。
Future<ManualSyncOutcome> runPullToRefreshSync({
  required BuildContext context,
  required AppModel appModel,
}) => runManualSyncWithFeedback(
  context: context,
  appModel: appModel,
  announceNotConfigured: false,
  announceBusy: false,
);

/// 用户点了一个只关已配对设备的动作（书架「保留本机这份」）后，当场跑一轮互联同步：
/// 只走互联通道，三种结果都给提示。
Future<ManualSyncOutcome> runInterconnectSyncWithFeedback({
  required BuildContext context,
  required AppModel appModel,
}) => runManualSyncWithFeedback(
  context: context,
  appModel: appModel,
  onlyChannels: const <SyncAssetChannelScope>{
    SyncAssetChannelScope.interconnect,
  },
);

/// 设置页「词典 / 本地音频数据库」两行的显式上传 / 下载动作在 UI 层的入口。
///
/// 与 [runManualSyncWithFeedback] 共用同一个反馈外壳 —— 它跑的是
/// [runManualAssetTransfer]（只一类资产、一个方向），其余（busy guard、三种 outcome
/// 的提示、逐通道冲突呈现、鉴权失效登出）逐字相同，不该有第二份实现。
Future<ManualSyncOutcome> runAssetTransferWithFeedback({
  required BuildContext context,
  required AppModel appModel,
  required SyncAssetKind kind,
  required SyncAssetDirection direction,
  SyncAssetChannelScope scope = SyncAssetChannelScope.cloud,
}) {
  return _runWithSyncFeedback(
    context: context,
    appModel: appModel,
    announceNotConfigured: true,
    announceBusy: true,
    announceCompleted: true,
    run: () => runManualAssetTransfer(
      db: appModel.database,
      kind: kind,
      direction: direction,
      scope: scope,
      dictionaryResourceRoot: appModel.dictionaryResourceDirectory,
      audioDatabaseRoot: Directory(
        EngineStorageArea.audiobooks.slashJoinedPathUnder(
          appModel.appDirectory.path,
        ),
      ),
      tempDir: appModel.temporaryDirectory,
      // [run] 在外壳的模块门 / 在飞 guard 之后、第一个 await 之前同步调用，这时 context 还有效。
      localAudioEntries: ProviderScope.containerOf(
        context,
        listen: false,
      ).read(localAudioProvider).global.entries,
      onLocalAudioImported: appModel.importSyncedLocalAudioDb,
      fontSync: appFontSyncLocal(appModel),
      onPostRun: appModel.syncHost.refreshAfterSyncRun,
    ),
  );
}

/// 逐通道呈现冲突：用**各自通道的后端**（合并报告的冲突可能来自互联通道，用云后端
/// 去 apply 会写错端），两条通道共用一本裁决簿。[decider] 非 null 时不弹窗、交给它落地。
/// [mounted] 返回 false（页面已关）时停止弹窗；非交互裁决不看它。
Future<void> _presentChannelConflicts(
  AppModel appModel,
  ManualSyncResult result,
  SyncConflictDecider? decider, {
  bool Function()? mounted,
}) async {
  final Map<String, SyncChoice> decisions = <String, SyncChoice>{};
  for (final ManualSyncChannelReport channel in result.channelReports) {
    if (channel.report.conflicts.isEmpty) continue;
    if (decider == null && !(mounted?.call() ?? true)) return;
    await appModel.syncHost.syncConflictPrompter.present(
      navigatorKey: appModel.navigatorKey,
      db: appModel.database,
      backend: channel.backend,
      conflicts: channel.report.conflicts,
      source: ConflictSource.manual,
      inBook: appModel.isMediaOpen,
      decisions: decisions,
      decider: decider,
    );
  }
}

/// 「跑一轮同步 + 统一反馈」的共享外壳。[run] 决定这一轮**跑的是什么**（全量 sweep
/// 还是一次资产传输），其余全部相同。
///
/// 抽出来是因为这套反馈不能被复制成两份：冲突必须按各自通道的后端呈现、
/// [SyncAuthError] 必须登出以让登录按钮回来，任何一份漏掉一步就是静默写错端或卡在
/// 一个无效会话里。
Future<ManualSyncOutcome> _runWithSyncFeedback({
  required BuildContext context,
  required AppModel appModel,
  required Future<ManualSyncResult> Function() run,
  required bool announceNotConfigured,
  required bool announceBusy,
  required bool announceCompleted,
  SyncConflictDecider? conflictDecider,
}) async {
  // 模块门（[syncModuleGate]，同步层唯一真值）先于在飞 guard：模块关掉后正在收尾
  // 的那一轮也可能还挂着 [syncInProgress]，此时该说的是「模块已关」而不是「忙」。
  // [run] 自己也会再判一次（非 UI 调用方不经这里）。
  if (!syncModuleGate.isOpen) {
    if (announceNotConfigured) {
      showSyncMessage(context, t.sync_now_module_disabled);
    }
    return ManualSyncOutcome.moduleDisabled;
  }
  // 重入 / 已在飞 guard：设置页整行是焦点目标（Activate 也会触发），且后台/开机
  // 自动同步可能已经持有 sweep 锁。两种情况下第二次触发都是 no-op —— 全局
  // [syncInProgress] 已经在驱动进度条（BUG-101），这里没别的事可做。
  if (syncInProgress.value) {
    if (announceBusy) showSyncMessage(context, t.sync_now_busy);
    return ManualSyncOutcome.busy;
  }
  try {
    final ManualSyncResult result = await run();
    // 非交互裁决不依赖界面：页面已经关了也照样按策略落地，只是不再弹提示。
    if (!context.mounted) {
      if (conflictDecider != null) {
        await _presentChannelConflicts(appModel, result, conflictDecider);
      }
      return result.outcome;
    }
    switch (result.outcome) {
      case ManualSyncOutcome.notConfigured:
        if (announceNotConfigured) {
          showSyncMessage(context, t.sync_compare_unavailable);
        }
      case ManualSyncOutcome.busy:
        if (announceBusy) showSyncMessage(context, t.sync_now_busy);
      case ManualSyncOutcome.moduleDisabled:
        if (announceNotConfigured) {
          showSyncMessage(context, t.sync_now_module_disabled);
        }
      case ManualSyncOutcome.hostServesOnly:
        if (announceNotConfigured) {
          showSyncMessage(context, t.sync_server_mode_clients_drive);
        }
      case ManualSyncOutcome.cancelled:
        // 用户途中关掉了同步模块：说一声停了，已跑完通道的冲突不再弹（同步已关）。
        if (announceCompleted) showSyncMessage(context, t.sync_now_cancelled);
      case ManualSyncOutcome.completed:
        final SyncRunReport report = result.report!;
        if (announceCompleted) {
          showSyncMessage(context, summarizeSyncReport(report));
        }
        // 手动同步是用户的显式动作：立刻解冲突，不受 in-book/snooze 约束
        // （ConflictSource.manual）。option B 双通道：逐通道用**各自的**后端呈现
        // 该通道的冲突 —— 合并报告的冲突可能来自互联通道，用云后端去 apply 会
        // 写错端。两条通道共用一本裁决簿：同一本书在两条通道上都分叉时用户只
        // 裁决一次，第二条通道直接按同一裁决应用、不再弹（用户报告 2026-09-22
        // 「点了立即同步还会继续弹」）。
        await _presentChannelConflicts(
          appModel,
          result,
          conflictDecider,
          mounted: () => context.mounted,
        );
    }
    return result.outcome;
  } on SyncChannelAuthError catch (e) {
    // BUG-1578：副作用**只**作用在抛出这条错误的通道上。以前这里是拿云备份的
    // backendType 解析出一个后端来猜对象，于是互联对端的一次 401 会去登出云备份
    // 会话、并清掉云通道的目录缓存——用户没碰过的那条通道被打坏，而真正出问题的
    // 那条一点没动。
    if (shouldSignOutChannelOnAuthError(e)) {
      try {
        // 登出连带的清理（该通道的目录缓存、记下的云账号）都在共用入口里。
        await signOutSyncBackend(appModel.database, e.channel.backend);
      } catch (_) {
        // 尽力登出；绝不因此盖掉原本要给用户的重新登录提示。
      }
    }
    if (context.mounted) showSyncMessage(context, friendlySyncError(e.error));
    return ManualSyncOutcome.notConfigured;
  } on SyncAuthError catch (e) {
    // 没带通道身份的裸鉴权错误（同步通道抛出的都被上一支的
    // [SyncChannelAuthError] 接走；这一支留给通道枚举之前/之外的意外来源）。
    //
    // **不做任何登出**：走到这里说明这条鉴权错误没带通道身份（同步通道抛出的都
    // 被 [SyncChannelAuthError] 包过，见 `_runSyncChannel`），既然不知道是谁的会话
    // 坏了，就绝不能挑一个去毁——猜错的代价是毁掉一个好端端的会话，而猜对也只是
    // 省了用户一次点击。提示照常给。
    if (context.mounted) showSyncMessage(context, friendlySyncError(e));
    return ManualSyncOutcome.notConfigured;
  } catch (e) {
    if (context.mounted) {
      showSyncMessage(
        context,
        t.sync_error(message: friendlySyncErrorDetail(e)),
      );
    }
    return ManualSyncOutcome.notConfigured;
  }
  // 没有本地收尾：进度条由全局 [syncInProgress] / [syncProgress] 驱动，各同步入口
  // 在自己的 finally 里复位。
}
