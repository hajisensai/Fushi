import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdateQuery, UpdateKind;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/anki/pending_mining/pending_mine_relay.dart';
import 'package:fushi/src/anki/pending_mining/pending_mine_store.dart';
import 'package:fushi/src/media/sources/book_media_identifier.dart'
    show parseBookKeyOfMediaIdentifier;
import 'package:fushi/src/models/local_audio_manager.dart';
import 'package:fushi/src/sync/book_change_gate.dart'
    show publishOwnBookManifestAfterBookSync;
import 'package:fushi/src/sync/book_exit_sync_scope.dart';
import 'package:fushi/src/sync/font_sync.dart';
import 'package:fushi/src/sync/interconnect_book_progress_sync.dart';
import 'package:fushi/src/sync/interconnect_manga_chapter_sync.dart';
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart'
    show HostCapabilities, HostCapability;
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart'
    show kMangaChapterProgressCapability;
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_activity.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteBookProgress;
import 'package:fushi_engine/sync/kinds/sync_kind.dart' show SyncToggle;
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_error_messages.dart'
    show friendlySyncErrorDetail;
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_module_gate.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_progress.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/settings/setting_applicability.dart'
    show SettingApplicabilityInputs;
import 'package:fushi/src/sync/interconnect_role.dart'
    show
        SyncRoleFacts,
        kCloudAutoSyncApplicability,
        kInterconnectClientApplicability,
        kManualSyncApplicability,
        loadSyncApplicabilityInputs,
        syncRoleFactsOf;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_resource_locks.dart';
import 'package:fushi/src/sync/sync_task_board.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi/src/sync/sync_audiobook_pull_tasks.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';

// 模块门与取消信号从这里转出：同步入口的消费方（UI 外壳、桌面控制通道、AppModel）
// 不必另 import。
export 'package:fushi/src/sync/sync_module_gate.dart'
    show syncModuleGate, SyncCancelledException, SyncCancellation;

// 三个在飞状态值改由任务表派生（反馈 kM-Gb_Xnu-），从这里转出，既有消费方不用改 import。
export 'package:fushi/src/sync/sync_task_board.dart'
    show
        syncInProgress,
        syncProgress,
        syncActivity,
        syncTasks,
        SyncTask,
        SyncTaskError;

final _bookKeyPattern = RegExp(r'fushi://book/(.+)');

/// 一条通道失败在后台任务明细里的那一行（BUG-5368）：本地化通道名 + 友好文案。
///
/// 此前五处 catch 各自拼 `'sync channel (interconnect=true): $e'`，原始异常的
/// toString（`SyncBackendError: No reachable Fushi server address`）连同调试用的
/// 前缀原样上屏，绕过了 BUG-1693 的 [friendlySyncErrorDetail]。任务表是用户看的，
/// 不是日志：原始异常照旧进 `developer.log`。
SyncFailure _channelTaskError(
  SyncChannel channel,
  Object error, {
  String? title,
}) {
  final String channelLabel = channel.isInterconnect
      ? t.sync_task_channel_interconnect
      : t.sync_task_channel_cloud;
  final String where = title == null ? channelLabel : '$channelLabel · $title';
  // 鉴权失败在通道层被包成 [SyncChannelAuthError]（BUG-1578），拆开才能按类型分派。
  final Object cause = error is SyncChannelAuthError ? error.error : error;
  return SyncFailure.presented(
    message: '$where: ${friendlySyncErrorDetail(cause)}',
    label: where,
    cause: cause,
  );
}

// [syncInProgress] / [syncProgress] / [syncActivity] 的定义在 `sync_task_board.dart`：
// 按资源加锁后同一时刻可能有好几轮同步在跑，单值装不下，它们改由任务表 [syncTasks]
// 派生（主任务 = 全量 sweep 优先）。

/// 最近结束的那轮同步的**结局**，供设置页非打断式地显示「上次同步」。
///
/// 在此之前，通道全没通过认证（什么也没同步）与正常跑完在 UI 上无从区分：两者都是
/// 进度条转一会儿然后消失。自动路径尤其不能靠 SnackBar 补救（退出书同步必须静默，
/// TODO-132 诉求B），所以结局落成状态而不是提示。
final ValueNotifier<SyncRunOutcome?> lastSyncOutcome =
    ValueNotifier<SyncRunOutcome?>(null);

/// 最近一轮**全量 sweep** 的结局。与 [lastSyncOutcome]（最近一轮**任意**同步）分开，
/// 因为这是两种语义，不是同一个值的两种读法。
///
/// 设置页「立即同步」那一行讲的是全量同步这件事。它以前读 [lastSyncOutcome] 再在
/// 消费端过滤 `kind == fullSweep` —— 那不是过滤，是把「值不精确」的账留给了读的人：
/// 任何一轮别的同步都会把 sweep 的结局挤掉，于是那一行悄悄退回静态提示，用户刚看到
/// 的「上次同步：完成 N 项」凭空消失。资产传输是用户**手点**的，让这个缺陷从后台
/// 偶发变成一点必现。修法是让值本身就精确。
final ValueNotifier<SyncRunOutcome?> lastFullSweepOutcome =
    ValueNotifier<SyncRunOutcome?>(null);
final Set<String> _syncingIds = {};

/// 登记一轮同步开始：在任务表里开一项，返回它的句柄（也是这轮同步在锁表里的 owner）。
///
/// 五条同步路径（开机自动 sweep / 手动全量 / 资产传输 / 合集轻量 / 单本）**必须**经
/// 这一对 [_beginSyncActivity]、[_endSyncActivity] 维护在飞状态，不得各自手写 notifier
/// 赋值（那份四处重复正是「合集与单本路径的 finally 漏清 [syncProgress]」的来源）。
///
/// 也是「同步与备份 + 互联」模块门（[syncModuleGate]）在同步层唯一的入口：门关着
/// 领不到票，返回 null，调用方不得开跑；领到的票随句柄走，模块途中被关掉时
/// [SyncTaskHandle.cancellation] 置位（反馈 SJeJd5EEZO）。
SyncTaskHandle? _beginSyncActivity(SyncActivity activity) {
  final SyncRunTicket? ticket = syncModuleGate.enter();
  if (ticket == null) return null;
  return beginSyncTask(activity.kind, title: activity.title, ticket: ticket);
}

/// 登记一轮同步结束：先公布结局，再把它移出任务表（监听「在飞」翻转的人读到的结局
/// 已经是这一轮的）。
///
/// [outcome] 为 null 只用于「本次整体并进了在飞的那一轮」：结局由那一轮公布，本次
/// 只把自己的任务移出任务表。结束任务仍只在这一处。
void _endSyncActivity(SyncTaskHandle task, SyncRunOutcome? outcome) {
  if (outcome != null) _publishSyncOutcome(outcome);
  task.finish();
}

/// 以 [task] 为 owner 拿齐 [keys] 跑 [body]；排队期间任务表显示它在等谁。
Future<T> _withTaskResources<T>(
  SyncTaskHandle task,
  Set<String> keys,
  Future<T> Function() body,
) {
  Object? wait;
  return syncResourceLocks.withResources(
    keys,
    () {
      task.granted(wait);
      // 安全检查点：排队期间模块可能被关掉。此刻还什么都没做，直接收场（抛出后
      // withResources 的 finally 立刻释放刚拿到的资源）。
      task.cancellation.throwIfCancelled();
      return body();
    },
    owner: task,
    onWait: (List<Object?> holders) => wait = task.waiting(holders),
  );
}

/// 在「整轮」资源下跑 [body]（全量 sweep / 手动同步 / 资产传输 / 合集轻量同步）。
Future<T> _inRound<T>(SyncTaskHandle task, Future<T> Function() body) =>
    _withTaskResources(task, <String>{kSyncRoundResource}, body);

/// 独占 [channel] 的后端跑 [body]：跑完这条通道就放掉，那条通道上排队的退出书同步
/// 不必等整轮结束（BUG-1569③）。
Future<T> _onChannel<T>(
  SyncTaskHandle task,
  SyncChannel channel,
  Future<T> Function() body,
) => _withTaskResources(
  task,
  <String>{syncChannelResource(channel.scope)},
  () async {
    task.setChannel(channel.scope);
    try {
      return await body();
    } finally {
      task.setChannel(null);
    }
  },
);

/// 公布一轮同步（或一次被开关挡下的自动触发）的结局。
void _publishSyncOutcome(SyncRunOutcome outcome) {
  lastSyncOutcome.value = outcome;
  if (outcome.kind == SyncActivityKind.fullSweep) {
    lastFullSweepOutcome.value = outcome;
  }
}

/// 自动同步路径（开机 / 定时 sweep、合集轻量、退出书单本）的开关门，必须在
/// [_beginSyncActivity] **之前**判。
///
/// BUG-3305：这道判断原本在登记在飞**之后**、还排在 同步资源锁（`sync_resource_locks.dart`） 后面。于是把
/// 自动同步关掉的用户，每次定时 tick / 合集表写入 / 切后台都会让 [syncInProgress]
/// 白白置真一段（等锁 + 读偏好），界面上的「同步进行中」与真在跑的同步同形。
/// [syncInProgress] 只为真的要跑的同步置位；被开关挡下的触发只公布结局
/// （[SyncOutcomeReason.autoDisabled]，设置页「上次同步」照旧有字可显示）。
///
/// 这道门只决定「点不点亮在飞标志」，**不是**能不能跑的最终判据：门开之后还要排
/// 同步资源锁（`sync_resource_locks.dart`），前面可能是一轮很长的手动「立即同步」，用户这期间关掉开关，
/// 拿到锁后由 [autoSyncChannels] 再取一次才算数（那次的结果就是本轮实际跑的通道）。
///
/// 门开 = 至少一条通道的自动同步开着（反馈 5nWEirdCs2 起两条通道各有开关）。
///
/// 被挡下时若有整轮 sweep 在飞（`__all__`，含手动「立即同步」），**不公布**结局：
/// 那一轮自己马上会公布真结局，这里抢先写一个 autoDisabled 会让
/// [lastFullSweepOutcome] / [lastSyncOutcome] 在手动同步跑着的整段时间里都报
/// 「自动同步已关」（桌面控制通道照读这两个值）。
Future<bool> _autoSyncGateOpen(FushiDatabase db, SyncActivityKind kind) async {
  SyncOutcomeReason reason;
  try {
    if ((await autoSyncChannels(SyncRepository(db))).isNotEmpty) return true;
    reason = SyncOutcomeReason.autoDisabled;
  } catch (e, stack) {
    developer.log(
      'Auto-sync gate read failed',
      error: e,
      stackTrace: stack,
      name: 'SyncAutoTrigger',
    );
    reason = SyncOutcomeReason.failed;
  }
  if (_syncingIds.contains('__all__')) return false;
  _publishSyncOutcome(
    SyncRunOutcome(
      kind: kind,
      reason: reason,
      channelsRun: 0,
      finishedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );
  return false;
}

/// 一条通道自己的自动同步开关（反馈 5nWEirdCs2）：互联通道读
/// [SyncRepository.isInterconnectAutoSyncEnabled]（默认开），云通道读
/// [SyncRepository.isAutoSyncEnabled]（默认关）。按通道**身份**分（与
/// [resolveChannelSyncFlags] 同一判据）：备份后端被选成互联时那一格跑的就是互联
/// 链路，读互联开关。
///
/// 两个开关都经设置页显隐用的同一个判据读生效值（互联的在「与已配对设备共享」区，随
/// [kInterconnectClientApplicability]；云的随 [kCloudAutoSyncApplicability]）：藏起来的开关
/// 不起作用。
Future<bool> isChannelAutoSyncEnabled(
  SyncRepository repo,
  SyncChannel channel,
) async {
  final SettingApplicabilityInputs inputs = await loadSyncApplicabilityInputs(
    repo,
  );
  return channel.isInterconnect
      ? kInterconnectClientApplicability.effective<bool>(
          inputs,
          stored: await repo.isInterconnectAutoSyncEnabled(),
          inert: false,
        )
      : kCloudAutoSyncApplicability.effective<bool>(
          inputs,
          stored: await repo.isAutoSyncEnabled(),
          inert: false,
        );
}

/// 自动同步路径（开机 / 定时 / 切后台 sweep、合集轻量、退出书单本）这一轮要跑的
/// 通道：[enabledSyncChannelBackends] 里自动同步开关开着的那些。手动「立即同步」
/// 不经此过滤（显式意图恒放行）。
///
/// 空列表 = 每条通道的自动同步都关着，调用方据此判 [SyncOutcomeReason.autoDisabled]。
/// 自动路径在 [_autoSyncGateOpen]（锁外，决定点不点亮在飞标志）与拿到
/// 同步资源锁（`sync_resource_locks.dart`） 之后（最终判据：排队期间用户可能关掉开关）各取一次，后者的结果
/// 就是本轮实际遍历的通道。读失败照常抛给调用方，由它的外层 catch 记成 failed。
Future<List<SyncChannel>> autoSyncChannels(SyncRepository repo) async {
  final List<SyncChannel> channels = <SyncChannel>[];
  for (final SyncChannel channel in await enabledSyncChannelBackends(repo)) {
    if (await isChannelAutoSyncEnabled(repo, channel)) channels.add(channel);
  }
  return channels;
}

// HBK-AUDIT-049: cloud backends (GoogleDrive/Dropbox/OneDrive/WebDAV/SMB) are
// process-wide singletons holding mutable shared state (_accessToken,
// _cachedApi, _rootFolderId, _titleToFolderId) with no per-operation lock.
// 此前这里是一把全局互斥，把每一次同步都串起来；现在拆成按资源加锁
// （`sync_resource_locks.dart`）：整轮 / 通道后端 / 单本书。一条通道的后端仍然只会被
// 一轮同步使用，但全量 sweep 进行中退出一本书，这本书不必再等整轮结束（BUG-1569③）。

/// 「独占全部同步」要占的资源：整轮 + 每一条通道后端。
Set<String> _exclusiveSyncResources() => <String>{
  kSyncRoundResource,
  for (final SyncChannelScope scope in SyncChannelScope.all)
    syncChannelResource(scope),
};

/// Run [body] exclusive with every round-level sync (sweeps, manual sync, asset
/// transfer, collections, SRS) and every channel backend, so operations that
/// touch the shared singleton backend from OUTSIDE the sync pipeline — chiefly
/// the local-vs-remote compare / conflict dialog's network fetch and apply —
/// can never run concurrently with an in-flight sync.
///
/// Without this, opening compare (or the conflict prompter auto-popping it
/// mid-sync) re-listed the remote and rewrote the singleton's folder-id cache
/// while a sync was mutating the same state, which interrupted the sync and made
/// the compare load slowly or even time out on the contended connection
/// (BUG-083). Joining the lock makes the later of the two simply wait.
///
/// 单本书的锁不在这里：[body] 里要改某本书的进度时自己再拿那本书的锁（嵌套请求沿用
/// 本次的 owner，见 [SyncResourceLocks.withResources]）。互联通道的退出书同步只锁那本
/// 书，所以对比弹窗开着时它照样能跑，只在两边碰到同一本书时排队。
///
/// Non-reentrant: [body] must NOT call any sync entry point (or this helper
/// again) that would re-acquire the round or a channel.
Future<T> runExclusiveWithSync<T>(Future<T> Function() body) =>
    syncResourceLocks.withResources(_exclusiveSyncResources(), body);

/// Fired after an auto-sync run produced a [SyncRunReport], carrying the
/// already-resolved+authenticated [SyncRemote] so the caller can drive a
/// conflict-resolution dialog without re-resolving/re-authing. Only invoked when
/// the run actually reached a report (auth ok, sync ran); skipped/aborted runs
/// never call it.
typedef SyncReportCallback =
    void Function(SyncRunReport report, SyncRemote backend);

/// Fired after a full sync run mutates the local library. The sync layer stays
/// UI-agnostic; AppModel uses this hook to refresh caches and visible shelves.
typedef SyncPostRunCallback = Future<void> Function(SyncRunReport report);

/// 一条同步通道**完整同步成功**之后，在同一把同步互斥锁里、用同一个已认证后端
/// 追加跑的步骤（复习模块的 SRS 同步，见 `srs_sync_scheduler.dart`）。
typedef SyncChannelPostRunHook = Future<void> Function(SyncRemote backend);

/// 当前装着的通道后置步骤。**null = 不跑任何东西**：复习模块关着时 SRS 不装它，
/// 常规同步与没有复习模块时逐字节一致。步骤自己抛的异常只记日志，不影响这条
/// 通道的同步结局（SRS 失败不能让书 / 视频同步被判失败）。
SyncChannelPostRunHook? syncChannelPostRunHook;

/// 在同步互斥锁里，对每条**已认证**的同步通道（云备份 + 互联，见
/// [enabledSyncChannelBackends]）跑一次 [body]。一条通道都没配置 / 认证时什么也不做，
/// 返回 0。一条通道抛错只记账，其余通道照跑（与 BUG-1552 同一条纪律）。
///
/// 给不经完整同步编排、只想用现有后端做一件事的调用方用（复习 tab 进入时的 SRS
/// 同步、牌组列表「立即同步」）。返回跑成功的通道数与失败通道的异常：调用方要能
/// 区分「一条都没配置」与「配置了但这次失败」，否则失败会被说成没配置。两者都为空 =
/// 没有任何已配置 / 已认证的通道。
///
/// [where] 只挑出其中一部分通道（在认证之前筛，不为用不到的通道刷新令牌）：复习本机写入后的推送按互联 / 云盘分成
/// 两条、各自退避（反馈 O4MSorhpie，见 `srs_app_runtime.dart`）。null = 全部。
///
/// [onChannelError]：某条通道抛错（认证阶段或 [body] 里）时连同通道一起报给调用方——返回的 `errors` 不带通道归属，
/// 复习同步要据此区分「经互联 host 的那一路没同步成」（BUG-5603）。
Future<({int ran, List<Object> errors})> runOnAuthenticatedSyncChannels({
  required FushiDatabase db,
  required Future<void> Function(SyncRemote backend) body,
  bool Function(SyncChannel channel)? where,
  void Function(SyncChannel channel, Object error)? onChannelError,
}) => runExclusiveWithSync(() async {
  final SyncRepository repo = SyncRepository(db);
  int ran = 0;
  final List<Object> errors = <Object>[];
  for (final SyncChannel channel in await enabledSyncChannelBackends(repo)) {
    if (where != null && !where(channel)) continue;
    try {
      final SyncRemote backend = channel.backend;
      await backend.restoreAuth(repo);
      if (!await backend.isAuthenticated) continue;
      await body(backend);
      ran++;
    } catch (e, stack) {
      errors.add(e);
      onChannelError?.call(channel, e);
      // BUG-5262（反馈 w8sFMyflft）：互联对端离线（电脑没开 / 不在同一网络）是预期
      // 状态，不是应用错误：交还给调用方（推送退避、界面显示「对端离线」），不进用户
      // 可见错误日志。此前每次复习自动推送都在这里记一条带整段堆栈的错误。
      if (e is SyncPeerUnreachableError) continue;
      ErrorLogService.instance.log(
        'runOnAuthenticatedSyncChannels(interconnect=${channel.isInterconnect})',
        e,
        stack,
      );
    }
  }
  return (ran: ran, errors: errors);
});

@visibleForTesting
void logSyncReportErrors(SyncRunReport report) {
  if (report.errors.isEmpty) return;
  ErrorLogService.instance.log(
    'SyncRunReport.errors',
    report.errors.join('\n'),
  );
}

/// option B 双通道：把每轮完整同步要跑的通道后端列出来。两条通道各有一个总开关：
/// 云备份通道（用户选定的 [SyncRepository.getBackendType]）仅当 [SyncRepository
/// .isCloudSyncEnabled]（默认开）时列出（选成互联时还要本机是互联 client），互联通道仅当
/// 本机是互联 client（互联总开关开着、有已配对的 host，`interconnect_role.dart`）时追加——
/// 互联与云备份不再互斥（backendType 曾把互联
/// 当成互斥单选项，现已解耦成两个对称的独立开关）。两条通道各用自己的后端实例、各自认证成功
/// 才真正跑（未配置的通道在 [_runSyncChannel] 里 no-op）。
///
/// 去重：互联后端 [InterconnectSyncBackend] 是单例；若用户把「备份后端」也选成互联
/// （互联页的「用互联做备份后端」按钮），云通道解析出的就是同一单例，只保留一条，
/// 避免同一通道跑两遍。
/// 一条**已配置**的同步通道：设置里的哪一格（[type]）+ 它解析出的后端实例。
///
/// 与 [SyncRemoteChannel] 的分工：这里回答「用户配的是哪条通道、读谁的开关、记谁的
/// 账」，[remote] 回答「这条通道的远端按哪种同步语义跑」。两者都只从 [type] / [backend]
/// 推导，没有第二份「是不是互联」的存值。
class SyncChannel {
  const SyncChannel(this.backend, {required this.type});
  final SyncRemote backend;

  /// 远端按同步语义的分型（互联 host / 文件箱）。
  SyncRemoteChannel get remote => SyncRemoteChannel.of(backend);

  /// 这条通道解析自哪个 [SyncBackendType]。带上它，「本机有没有配置过这条通道」
  /// 之类的问题就能复用同一份通道枚举去问 [SyncRepository.hasStoredBackendConfig]，
  /// 不必在别处重抄一遍「云 + 互联」的枚举逻辑（会漂）。
  final SyncBackendType type;

  /// 这条通道是不是互联那一格：分资产开关读互联专属的上传开关还是云备份共享值
  /// （[resolveChannelSyncFlags]，BUG-988）。由 [type] 决定，不由「它排在第几格」决定：
  /// 备份后端被选成互联时 [type] 就是 [SyncBackendType.fushiServer]。
  bool get isInterconnect => type == SyncBackendType.fushiServer;

  /// 本通道的持久化槽位（BUG-1576 / BUG-1578 / BUG-1579 / BUG-1580）。刻意从
  /// [backend] **实例**反查而不是从 [type] 算：真正写这些键的是 SyncManager /
  /// SyncOrchestrator，它们手上只有后端实例，两处必须是同一个推导，否则「按通道
  /// 记账」会记到两把不同的锁上。
  SyncChannelScope get scope => syncChannelScopeOf(backend);
}

/// 一条同步通道抛出的鉴权失败，**带着它是哪条通道**（BUG-1578）。
///
/// 解耦成双通道后，`runManualFullSync` 里任何一条通道的 [SyncAuthError] 都是裸着
/// 冒到 UI 的，UI 只能拿 `getBackendType()` 猜测「大概是云通道吧」——于是局域网
/// 互联对端的一次 401 会把用户的 Google Drive 会话登出并清掉云通道的目录缓存。
/// 副作用要作用在正确的通道上，异常就必须自己带着通道身份。
class SyncChannelAuthError implements Exception {
  const SyncChannelAuthError({required this.channel, required this.error});

  /// 抛出这条错误的通道（后端实例 / 通道类型 / 是不是互联都在里面）。
  final SyncChannel channel;

  /// 原始鉴权错误（消息、kind、服务端原因一字不变地保留给 UI）。
  final SyncAuthError error;

  @override
  String toString() => 'SyncChannelAuthError(${channel.type.name}): $error';
}

/// BUG-1604 测试缝：注入本轮要跑的通道列表，绕开 [resolveSyncBackend] 返回的真实
/// 单例后端。生产恒为 null（走下面的真实枚举）。
///
/// 为什么必须有这个缝：本文件里「一条通道抛异常，其余通道照跑」是**循环结构**的
/// 不变式，只能用「第一条通道 throw，断言第二条仍被调用」来守。而真实通道来自六个
/// 后端工厂 + 全套编排依赖，单测层拉不起来——BUG-1552 当初修了 sweep 那条循环却
/// 把测试记成欠账（「待补：抽一个可注入的通道列表测试缝」），于是同一个结构缺陷在
/// 另外两条循环里原样存活到 BUG-1604。缝补上，四条循环才都守得住。
@visibleForTesting
Future<List<SyncChannel>> Function(SyncRepository repo)?
debugSyncChannelsOverride;

/// 不再 `@visibleForTesting`：`hasDeletionPropagationChannel` 是生产消费方——
/// 「本机有没有可用于删除传播的通道」必须复用同一份通道枚举，各处重抄必漂。
Future<List<SyncChannel>> enabledSyncChannelBackends(
  SyncRepository repo,
) async {
  final Future<List<SyncChannel>> Function(SyncRepository repo)? override =
      debugSyncChannelsOverride;
  if (override != null) return override(repo);
  final List<SyncChannel> channels = <SyncChannel>[];
  // 两格都由互联角色的单一判据（`interconnect_role.dart`）决定，与设置页显隐读同几把键：
  // 互联总开关关着时一条互联链路都不跑（含备份后端选成互联的那一格）；本机当主机不影响
  // 它连别的 host（角色可并存，拍板台 review-interconnect-role-single-source）。
  final SettingApplicabilityInputs inputs = await loadSyncApplicabilityInputs(
    repo,
  );
  final SyncRoleFacts facts = syncRoleFactsOf(inputs.prefs);
  // 云备份那一格受自己的总开关管（[SyncRepository.isCloudSyncEnabled]，与互联总开关
  // 对称）。关掉只是不列出，后端选择与凭据都不动，重新打开即接着用。
  if (facts.cloudChannelRuns) {
    final SyncBackendType cloudType = facts.backendType;
    final SyncRemote cloud = resolveSyncBackend(cloudType);
    // 备份后端被选成互联时只剩这一条通道，[SyncChannel.isInterconnect] 随 type 为真：
    // 分资产开关跟着读互联专属的上传开关——否则用户在互联页看到的四个上传开关会被静默
    // 忽略、改由云备份开关决定。
    channels.add(SyncChannel(cloud, type: cloudType));
  }
  if (kInterconnectClientApplicability.applies(inputs)) {
    final SyncRemote interconnect = resolveSyncBackend(
      SyncBackendType.fushiServer,
    );
    if (!channels.any((SyncChannel c) => identical(c.backend, interconnect))) {
      channels.add(
        SyncChannel(interconnect, type: SyncBackendType.fushiServer),
      );
    }
  }
  return channels;
}

/// 一条同步通道要用的分资产开关集（喂给 [SyncOrchestrator]）。
class ChannelSyncFlags {
  const ChannelSyncFlags({
    required this.syncStats,
    required this.syncFavorites,
    this.syncWebHistory = false,
    this.syncSettings = false,
    required this.syncAudioBookPosition,
    required this.syncContent,
    required this.syncMangaContent,
    required this.syncAudioBookFiles,
    required this.syncVideoFiles,
  });
  final bool syncStats;

  /// 收藏词 / 收藏句是否参与本通道的聚合同步（BUG-2421 起两条通道都与 [syncStats]
  /// 解绑）：云通道读 `sync_favorites_enabled`，互联通道读 `interconnect_sync_favorites`，
  /// 两者缺行时都继承旧键 `sync_stats_enabled`（不复位关过旧开关的存量用户）。
  final bool syncFavorites;

  /// 浏览器历史是否参与聚合同步：设备级「同步浏览历史」，两条通道读同一个键
  /// （默认关；历史不跟收藏走，见 `kSyncWebHistoryPrefKey`）。
  final bool syncWebHistory;

  /// 可移植偏好设置是否同步：设备级「同步设置」，两条通道读同一个键（默认关，
  /// 见 [SyncRepository.isSettingsSyncEnabled]）。
  final bool syncSettings;
  final bool syncAudioBookPosition;
  final bool syncContent;

  /// 漫画（[BookFormat.manga]）书文件是否上传；与 [syncContent]（EPUB 等其它格式）
  /// 分开（所有者 2026-10-21：书籍和漫画分开）。
  final bool syncMangaContent;
  final bool syncAudioBookFiles;
  final bool syncVideoFiles;

  /// 喂给 [SyncOrchestrator] 的开关集。
  Set<SyncToggle> get toggles => <SyncToggle>{
    if (syncStats) SyncToggle.statistics,
    if (syncFavorites) SyncToggle.favorites,
    if (syncWebHistory) SyncToggle.webHistory,
    if (syncSettings) SyncToggle.settings,
    if (syncAudioBookPosition) SyncToggle.audiobookPosition,
    if (syncContent) SyncToggle.bookFiles,
    if (syncMangaContent) SyncToggle.mangaFiles,
    if (syncAudioBookFiles) SyncToggle.audiobookFiles,
    if (syncVideoFiles) SyncToggle.videoFiles,
  };

  // 词典不在这里：两条通道都不再自动同步词典（云通道早就改成显式动作；互联通道的
  // 「上传词典」开关 BUG-2762 删掉了），只由设置页的显式上传 / 下载驱动
  // （[SyncOrchestrator.runAssetTransferOnly]）。没有自动并集，也就没有「下轮又被拉
  // 回来」的幽灵词典要靠删除传播去防（BUG-1566 那条门控随之退役）；手动传上去的那份
  // 是用户自己放的备份，本地删一本不该连坐删掉它。
}

/// 按通道解析分资产同步开关（BUG-988）。[isInterconnect]==true（互联通道）时「重内容」
/// 三类——书籍/内容、有声书文件、视频文件——读互联专属上传开关（默认 false，让
/// 用户独立控制是否上传给互联对端，不被「启用互联连接」裹挟）；false（云备份通道）读
/// 原共享 sync_*_enabled。统计与收藏也已分通道（互联侧读 `interconnect_sync_stats` /
/// `interconnect_sync_favorites`；这两个新键**缺行时继承旧的 sync_stats_enabled**，
/// 关过旧开关的存量用户升级后不会被静默复位，见 [SyncRepository]）。位置仍不区分通道
/// （轻量进度，跨设备续读是互联本意）。
///
/// 本地音频源数据库与词典**都已不在这里**：它们没有任何自动同步开关了，只由设置页
/// 的显式上传 / 下载动作驱动（[SyncOrchestrator.runAssetTransferOnly]）。
///
/// 互联专属的那几把（「与已配对设备共享」「上传到互联对端」两区）经设置页显隐用的同一个
/// 判据 [kInterconnectClientApplicability] 读生效值：本机不是互联 client 时它们一律不起作用。
Future<ChannelSyncFlags> resolveChannelSyncFlags(
  SyncRepository repo, {
  required bool isInterconnect,
}) async {
  if (!isInterconnect) {
    return ChannelSyncFlags(
      syncStats: await repo.isSyncStatsEnabled(),
      syncFavorites: await repo.isSyncFavoritesEnabled(),
      syncWebHistory: await repo.isWebHistorySyncEnabled(),
      syncSettings: await repo.isSettingsSyncEnabled(),
      syncAudioBookPosition: await repo.isSyncAudioBookEnabled(),
      syncContent: await repo.isSyncContentEnabled(),
      syncMangaContent: await repo.isSyncMangaContentEnabled(),
      syncAudioBookFiles: await repo.isSyncAudioBookFilesEnabled(),
      syncVideoFiles: await repo.isSyncVideoFilesEnabled(),
    );
  }
  final SettingApplicabilityInputs inputs = await loadSyncApplicabilityInputs(
    repo,
  );
  Future<bool> clientFlag(Future<bool> stored) async =>
      kInterconnectClientApplicability.effective<bool>(
        inputs,
        stored: await stored,
        inert: false,
      );
  return ChannelSyncFlags(
    // 统计与收藏在两条通道上各有自己的开关（缺行时继承旧的 sync_stats_enabled，
    // 所以关过旧开关的存量用户仍是关的）。
    syncStats: await clientFlag(repo.isInterconnectSyncStatsEnabled()),
    syncFavorites: await clientFlag(repo.isInterconnectSyncFavoritesEnabled()),
    syncWebHistory: await repo.isWebHistorySyncEnabled(),
    syncSettings: await repo.isSettingsSyncEnabled(),
    syncAudioBookPosition: await repo.isSyncAudioBookEnabled(),
    syncContent: await clientFlag(repo.isInterconnectSyncContentEnabled()),
    syncMangaContent: await clientFlag(
      repo.isInterconnectSyncMangaContentEnabled(),
    ),
    syncAudioBookFiles: await clientFlag(
      repo.isInterconnectSyncAudioBookFilesEnabled(),
    ),
    syncVideoFiles: await clientFlag(
      repo.isInterconnectSyncVideoFilesEnabled(),
    ),
  );
}

/// 为单个 [backend] 通道构建并运行一轮完整同步编排。认证失败（未配置该通道）返回
/// null，调用方视为该通道 no-op 跳过。云备份通道与互联通道各调一次（见
/// [enabledSyncChannelBackends]），互不排斥（option B 双通道）。
Future<SyncRunReport?> _runSyncChannel({
  required FushiDatabase db,
  required SyncRepository repo,
  required SyncChannel channel,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  required List<LocalAudioDbEntry> localAudioEntries,
  required Future<void> Function(LocalAudioPackageContents)
  onLocalAudioImported,
  required void Function(SyncProgress) onProgress,
  required void Function(SyncFailure failure) onError,
  required SyncCancellation cancellation,
}) async {
  try {
    return await _runSyncChannelInner(
      db: db,
      repo: repo,
      channel: channel,
      dictionaryResourceRoot: dictionaryResourceRoot,
      audioDatabaseRoot: audioDatabaseRoot,
      tempDir: tempDir,
      localAudioEntries: localAudioEntries,
      onLocalAudioImported: onLocalAudioImported,
      onProgress: onProgress,
      onError: onError,
      cancellation: cancellation,
    );
  } on SyncAuthError catch (e) {
    // BUG-1578：给这条错误钉上通道身份再放它出去。上层（手动同步 UI）据此把登出
    // 这类破坏性副作用**只**作用在出错的那条通道上，而不是靠 `getBackendType()`
    // 猜一个通常猜错的对象。
    throw SyncChannelAuthError(channel: channel, error: e);
  }
}

Future<SyncRunReport?> _runSyncChannelInner({
  required FushiDatabase db,
  required SyncRepository repo,
  required SyncChannel channel,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  required List<LocalAudioDbEntry> localAudioEntries,
  required Future<void> Function(LocalAudioPackageContents)
  onLocalAudioImported,
  required void Function(SyncProgress) onProgress,
  required void Function(SyncFailure failure) onError,
  required SyncCancellation cancellation,
}) async {
  final SyncRemote backend = channel.backend;
  await backend.restoreAuth(repo);
  if (!await backend.isAuthenticated) return null;
  // BUG-988：互联通道读互联专属上传开关，云备份通道读原共享开关（两通道互不牵连）。
  final ChannelSyncFlags flags = await resolveChannelSyncFlags(
    repo,
    isInterconnect: channel.isInterconnect,
  );
  final String deviceId = await repo.getOrCreateDeviceId();
  final SyncOrchestrator orchestrator = SyncOrchestrator(
    db: db,
    backend: backend,
    dictionaryResourceRoot: dictionaryResourceRoot,
    audioDatabaseRoot: audioDatabaseRoot,
    tempDir: tempDir,
    deviceId: deviceId,
    // 待发制卡跨设备中转：只在完整 sweep 里跑（轻量路径不带）。没有任何设备认领
    // 落地时它只读一次 landing.json，不上传任何卡。每条通道各一个实例，但共用同
    // 一个本机 store：已落地 id 的墓碑在 store 里，任一通道再送来同一张卡都不会
    // 再落（BUG-2778）。
    pendingMineRelay: PendingMineRelay(
      store: pendingMineStoreAtSupportRoot(() => db),
      deviceId: deviceId,
      deviceName: Platform.localHostname,
      landingClaimedAt: await repo.getPendingMineLandingClaimedAt(),
    ),
    // 自动 sweep 一律不碰词典（两条通道都是），见 [ChannelSyncFlags] 末尾注释：
    // [ChannelSyncFlags.toggles] 里没有 [SyncToggle.dictionaries]。
    enabled: flags.toggles,
    localAudioEntries: localAudioEntries,
    onLocalAudioImported: onLocalAudioImported,
    onProgress: onProgress,
    onError: onError,
    cancellation: cancellation,
    // 补拉有声书登记进 app 级下载任务表（书架遮罩 / 后台任务环看得到进度），并跳过
    // 书架上正在手动拉的同一本书（B5trcDxSnf）。
    audiobookPullTasks: syncAudiobookPullTasks,
    // 正在播放器里的有声书这一轮不拉更新覆盖它（BUG-6374）。
    audiobookPlayback: syncAudiobookPlayback,
  );
  final SyncRunReport report = await orchestrator.run();
  // 编排的阶段到此为止；后置步骤（复习同步可能跑很久）与调用方的库页刷新都不发
  // tick，不换掉的话进度行会一直挂着编排的最后一个阶段名。
  onProgress(
    const SyncProgress(phase: SyncPhase.finishing, itemIndex: 0, itemTotal: 0),
  );
  final SyncChannelPostRunHook? postRun = syncChannelPostRunHook;
  // 编排已完整跑完（冷却戳已写），报告照常交回；模块此刻已被关掉就不再起后置的
  // 复习同步（它是这条通道上的又一轮同步，可能跑很久）。
  if (postRun != null && !cancellation.isCancelled) {
    try {
      await postRun(backend);
    } catch (e, stack) {
      ErrorLogService.instance.log('syncChannelPostRunHook', e, stack);
    }
  }
  return report;
}

void triggerAutoSyncAfterClose({
  required FushiDatabase db,
  required String mediaIdentifier,
  required ScaffoldMessengerState messenger,
  SyncReportCallback? onReport,
}) {
  // TODO-132 诉求B：退出书同步是 fire-and-forget（不 await，不阻塞 onWillPop /
  // 退出 UI）。但把这个游离 Future 登记进 app-scope [BookExitSyncScope]，使页面
  // 销毁后它照样跑完，且进程退出路径能有界等它落定——避免「退出书后立刻杀应用」
  // 时关书 export 被打成半截（与 132A/BUG-201 的 baseline 原子化互补）。
  // messenger 仍传入（保留签名 + 留给冲突对话框的祖先上下文经 onReport 走
  // navigatorKey，不依赖它），但**不再**用它弹打断式「同步成功」SnackBar。
  BookExitSyncScope.instance.register(
    _runAutoSync(
      db: db,
      mediaIdentifier: mediaIdentifier,
      messenger: messenger,
      onReport: onReport,
    ),
  );
}

void triggerAutoSyncOnBackground({
  required FushiDatabase db,
  required String mediaIdentifier,
}) {
  // Background (app→paused) intentionally has NO onReport: the user can't see a
  // dialog, so conflicts stay silent until a later visible sync surfaces them.
  _runAutoSync(db: db, mediaIdentifier: mediaIdentifier, messenger: null);
}

/// Full bidirectional sweep on app open: imports remote-only books, syncs all
/// book progress/content, and union-syncs dictionaries + audiobook packages.
/// The asset directories come from [AppModel] (the sync layer must not depend
/// on it) — [audioDatabaseRoot] is where pulled audiobook packages land.
void triggerAutoSyncOnAppOpen({
  required FushiDatabase db,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  required List<LocalAudioDbEntry> localAudioEntries,
  required Future<void> Function(LocalAudioPackageContents)
  onLocalAudioImported,
  SyncReportCallback? onReport,
  SyncPostRunCallback? onPostRun,
}) {
  _runAutoSyncAll(
    db: db,
    dictionaryResourceRoot: dictionaryResourceRoot,
    audioDatabaseRoot: audioDatabaseRoot,
    tempDir: tempDir,
    localAudioEntries: localAudioEntries,
    onLocalAudioImported: onLocalAudioImported,
    onReport: onReport,
    onPostRun: onPostRun,
  );
}

/// BUG-1569① 测试入口：以可 await 的方式跑一轮自动全量 sweep（生产入口
/// [triggerAutoSyncOnAppOpen] 是 fire-and-forget 的 void，测试无从等它落定）。
@visibleForTesting
Future<void> runAutoSyncAllForTest({
  required FushiDatabase db,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  List<LocalAudioDbEntry> localAudioEntries = const <LocalAudioDbEntry>[],
  Future<void> Function(LocalAudioPackageContents)? onLocalAudioImported,
}) => _runAutoSyncAll(
  db: db,
  dictionaryResourceRoot: dictionaryResourceRoot,
  audioDatabaseRoot: audioDatabaseRoot,
  tempDir: tempDir,
  localAudioEntries: localAudioEntries,
  onLocalAudioImported:
      onLocalAudioImported ?? (LocalAudioPackageContents _) async {},
);

/// BUG-1604 测试入口：以可 await 的方式跑一次退出书 per-book 同步（生产入口
/// [triggerAutoSyncOnMediaClosed] 把它注册进 [BookExitSyncScope] 且不回传 future）。
@visibleForTesting
Future<void> runAutoSyncForBookForTest({
  required FushiDatabase db,
  required String mediaIdentifier,
  SyncReportCallback? onReport,
}) => _runAutoSync(
  db: db,
  mediaIdentifier: mediaIdentifier,
  messenger: null,
  onReport: onReport,
);

const _syncCooldownMs = 5 * 60 * 1000;

/// BUG-1569①：整轮自动 sweep 以「失败」结局收场后的退避截止时刻（内存态，不落盘）。
///
/// 根因：成功冷却戳 `lastSyncMs` 由 [SyncOrchestrator.run] 在整轮**完整跑完**后才写
/// （TODO-1332 有意如此，半截 sweep 不得压制下次重试）；而通道异常（典型：只配互联
/// 且对端离线，`findOrCreateRootFolder` 的全候选探测超时抛错）发生在写戳之前——冷却
/// 闸于是永远不推进，首页的每分钟定时 tick（`_periodicSyncInterval`）每次都重新跑一遍
/// 全候选串行探测（2s × 候选数 × 每分钟），零退避。
///
/// 语义（固定退避）：
/// - 任一自动 sweep 以 [SyncOutcomeReason.failed] 或 [SyncOutcomeReason.peerOffline]（BUG-5368）
///   收场 → 记「now + [_syncCooldownMs]」
///   为退避截止；截止前的自动 sweep 直接判 [SyncOutcomeReason.cooledDown] 跳过。
/// - 成功（completed）→ 清零退避（对端活了，恢复正常节奏）；手动同步成功同样清零。
/// - autoDisabled / cooledDown / noChannels 不触碰退避戳。
/// - **不写** `lastSyncMs`（那是「完整跑成」的语义，键结构不动，与并行的按后端拆冷却
///   戳工作正交）；**不落盘**：app 重启后戳归零，「启动即同步」不受上一进程失败影响，
///   保持 TODO-1332 的跨启动重试语义。手动「立即同步」不经此闸（显式意图恒放行）。
int? _autoSweepFailureBackoffUntilMs;

/// BUG-1569① 测试观察点/复位（模块级状态在测试间必须可复位）。
@visibleForTesting
int? get autoSweepFailureBackoffUntilMsForTest =>
    _autoSweepFailureBackoffUntilMs;

@visibleForTesting
void resetAutoSweepFailureBackoffForTest() =>
    _autoSweepFailureBackoffUntilMs = null;

/// BUG-1569①：自动 sweep 是否处于失败退避窗内（生产与测试共用同一判据）。
@visibleForTesting
bool isAutoSweepBackedOff({required int nowMs}) {
  final int? until = _autoSweepFailureBackoffUntilMs;
  return until != null && nowMs < until;
}

/// BUG-1569①：按本轮结局推进/清除失败退避戳（生产与测试共用同一状态机）。
@visibleForTesting
void noteAutoSweepOutcomeForBackoff(
  SyncOutcomeReason reason, {
  required int nowMs,
}) {
  // BUG-5368：对端离线不算失败，但同样要退避——不然每分钟 tick 都重付全候选探测。
  if (reason == SyncOutcomeReason.failed ||
      reason == SyncOutcomeReason.peerOffline) {
    _autoSweepFailureBackoffUntilMs = nowMs + _syncCooldownMs;
  } else if (reason == SyncOutcomeReason.completed) {
    _autoSweepFailureBackoffUntilMs = null;
  }
}

/// 测试缝：模拟「整轮 sweep 进行中」（占住 `__all__` 去重位）。active=true 占住，
/// false 释放。仅测试可用——生产的 `__all__` 归 sweep 两条路径自己管。
@visibleForTesting
bool debugMarkSweepInProgress(bool active) =>
    active ? _syncingIds.add('__all__') : _syncingIds.remove('__all__');

/// 这一轮自动 sweep 此刻不用跑：在失败退避窗内（[isAutoSweepBackedOff]），或每条自动同步通道都还在成功冷却窗里
/// （[SyncRepository.getLastSyncMs]，与通道循环里逐通道的判据相同）。只读本地状态，不登记任务、不排锁。读失败按
/// 「不在冷却」处理，交给正常路径（它在锁里再读一次，失败如实记 failed）。
Future<bool> _autoSweepCooledDown(FushiDatabase db) async {
  final int now = DateTime.now().millisecondsSinceEpoch;
  if (isAutoSweepBackedOff(nowMs: now)) return true;
  try {
    final SyncRepository repo = SyncRepository(db);
    final List<SyncChannel> channels = await autoSyncChannels(repo);
    if (channels.isEmpty) return false;
    for (final SyncChannel channel in channels) {
      final int? lastSync = await repo.getLastSyncMs(channel.scope);
      if (lastSync == null || (now - lastSync) >= _syncCooldownMs) {
        return false;
      }
    }
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> _runAutoSyncAll({
  required FushiDatabase db,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  required List<LocalAudioDbEntry> localAudioEntries,
  required Future<void> Function(LocalAudioPackageContents)
  onLocalAudioImported,
  SyncReportCallback? onReport,
  SyncPostRunCallback? onPostRun,
}) async {
  // 模块门先于自动开关门：模块关掉时整个同步域不存在，不公布「自动同步已关」。
  if (!syncModuleGate.isOpen) return;
  if (!await _autoSyncGateOpen(db, SyncActivityKind.fullSweep)) return;
  // 冷却 / 退避先于登记任务与排整轮锁判（与 [_autoSyncGateOpen] 同理）：以前首页每分钟 tick 都先在任务表开一项、
  // 排到整轮锁之后才发现还在冷却，任务表每分钟闪一项；锁被一轮长的复习同步占着时这一项就一直挂「等待中」。
  // 这里只做锁外的本地读，拿到锁之后通道循环里照旧逐通道再判一次（排队期间别的同步可能刚跑完某条通道）。
  if (await _autoSweepCooledDown(db)) {
    if (!_syncingIds.contains('__all__')) {
      _publishSyncOutcome(
        SyncRunOutcome(
          kind: SyncActivityKind.fullSweep,
          reason: SyncOutcomeReason.cooledDown,
          channelsRun: 0,
          finishedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    return;
  }
  if (!_syncingIds.add('__all__')) return;

  final SyncTaskHandle? task = _beginSyncActivity(
    const SyncActivity(SyncActivityKind.fullSweep),
  );
  if (task == null) {
    _syncingIds.remove('__all__');
    return;
  }
  // 默认 failed：只有走到判定点才会被改写，异常路径原样留下「失败了」这个事实。
  SyncOutcomeReason reason = SyncOutcomeReason.failed;
  int channelsRun = 0;

  try {
    // 整轮互斥（与手动同步 / 合集 / 对比弹窗 / 复习同步串行）；通道后端逐条独占，
    // 跑完一条就放掉（BUG-1569③）。
    await _inRound(task, () async {
      final repo = SyncRepository(db);
      final List<SyncChannel> channels = await autoSyncChannels(repo);
      if (channels.isEmpty) {
        reason = SyncOutcomeReason.autoDisabled;
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      // BUG-1569①：成功冷却戳只在整轮跑成后写（TODO-1332），失败轮不推进它——
      // 只配互联且对端离线时，每分钟 tick 都会全额重付候选串行探测。失败退避戳
      // 补上「失败也要有节奏」这一半：退避窗内直接跳过，语义见戳的文档。
      // （成功冷却已按通道拆维度、移进下方通道循环内逐通道判，BUG-1580。）
      if (isAutoSweepBackedOff(nowMs: now)) {
        reason = SyncOutcomeReason.cooledDown;
        return;
      }

      // option B 双通道：依次跑云备份通道 + 互联通道（若启用），互不排斥。每条通道
      // 各自认证成功才实际跑；未配置的通道 no-op（_runSyncChannel 返回 null）。
      // BUG-1552：**逐通道**隔离异常。一条通道炸了只该记它自己的账，云盘一坏不能
      // 让局域网互联跟着一起哑。
      bool anyChannelFailed = false;
      int cooledChannels = 0;
      int peerOfflineChannels = 0;
      for (final SyncChannel channel in channels) {
        // BUG-1580：冷却窗**按通道**判。冷却是「这条通道刚同步过」，不是设备的属性。
        final int? lastSync = await repo.getLastSyncMs(channel.scope);
        if (lastSync != null && (now - lastSync) < _syncCooldownMs) {
          cooledChannels++;
          continue;
        }
        try {
          final SyncRunReport? report = await _onChannel(
            task,
            channel,
            () => _runSyncChannel(
              db: db,
              repo: repo,
              channel: channel,
              dictionaryResourceRoot: dictionaryResourceRoot,
              audioDatabaseRoot: audioDatabaseRoot,
              tempDir: tempDir,
              localAudioEntries: localAudioEntries,
              onLocalAudioImported: onLocalAudioImported,
              // 进任务表（由它派生全局 [syncProgress]），设置页「立即同步」那行在
              // 开机 sweep 期间也显示实时进度条。
              onProgress: task.progress,
              onError: task.fail,
              cancellation: task.cancellation,
            ),
          );
          if (report == null) continue;
          channelsRun++;
          logSyncReportErrors(report);
          await onPostRun?.call(report);
          onReport?.call(report, channel.backend);
        } on SyncCancelledException {
          // 模块被关掉：整轮收场，不再跑后面的通道（不是这条通道的失败）。
          rethrow;
        } catch (e, stack) {
          // BUG-5368（反馈 AND29vti1l）：互联对端离线（电脑没开 Fushi / 不在同一
          // 网络）是预期状态（BUG-5262），不是这条通道的失败：跳过它，不进任务表的
          // 失败项（否则每轮 sweep 都留一条「已结束，1 项失败」，红点常亮），结局
          // 另记 peerOffline。手动「立即同步」不走这里，照常把它报给用户。
          if (e is SyncPeerUnreachableError) {
            peerOfflineChannels++;
            continue;
          }
          // 记账不吞事实：这条通道失败了，其余通道继续跑，最终 reason 也据此如实
          // 报「失败」而不是伪装成 completed。
          anyChannelFailed = true;
          task.fail(_channelTaskError(channel, e));
          developer.log(
            'Sync channel failed (interconnect=${channel.isInterconnect})',
            error: e,
            stackTrace: stack,
            name: 'SyncAutoTrigger',
          );
        }
      }
      // 一条通道都没跑起来 = 本轮什么也没同步，UI 上必须与「正常跑完」分开说。
      // 对端离线排在 completed 前：云通道跑完了而互联没跑，「上次同步」要说出
      // 互联被跳过，也要靠它推进退避（见 [noteAutoSweepOutcomeForBackoff]）。
      if (anyChannelFailed) {
        reason = SyncOutcomeReason.failed;
      } else if (peerOfflineChannels > 0) {
        reason = SyncOutcomeReason.peerOffline;
      } else if (channelsRun > 0) {
        reason = SyncOutcomeReason.completed;
      } else {
        // 一条也没跑：区分「都还在冷却窗里」和「一条通道都没配置/没认证过」。
        reason = cooledChannels > 0
            ? SyncOutcomeReason.cooledDown
            : SyncOutcomeReason.noChannels;
      }
    });
  } on SyncCancelledException {
    reason = SyncOutcomeReason.cancelled;
  } catch (e) {
    developer.log(
      'Auto-sync on app open failed',
      error: e,
      name: 'SyncAutoTrigger',
    );
  } finally {
    _syncingIds.remove('__all__');
    final int finishedAt = DateTime.now().millisecondsSinceEpoch;
    // BUG-1569①：失败 → 推进退避戳；成功 → 清零。cooledDown/noChannels 不触碰。
    noteAutoSweepOutcomeForBackoff(reason, nowMs: finishedAt);
    _endSyncActivity(
      task,
      SyncRunOutcome(
        kind: SyncActivityKind.fullSweep,
        reason: reason,
        channelsRun: channelsRun,
        finishedAt: finishedAt,
      ),
    );
  }
}

/// 手动「立即同步」的结果。
enum ManualSyncOutcome {
  completed,
  notConfigured,
  busy,

  /// 「同步与备份 + 互联」模块关着（[syncModuleGate]），没有开跑。
  moduleDisabled,

  /// 模块在本轮途中被关掉，同步在安全检查点中止（已跑完的通道结果仍在报告里，
  /// 但不再呈现冲突——用户已经把同步关了）。
  cancelled,

  /// 同步方式选的是互联、本机只当主机（不是别的 host 的 client）：由连进来的 client 发起
  /// 同步，本机没有出站同步可做（BUG-084；判据 [kManualSyncApplicability]，设置页据它藏
  /// 「立即同步」并换成一行说明）。
  hostServesOnly,
}

/// 单条同步通道（云备份 or 互联）的报告 + 它自己的后端实例。手动同步冲突对话框按
/// 通道逐条呈现，用**各自的** backend 去 apply——否则合并报告的冲突可能来自互联
/// 通道却被云后端错误地 apply（option B 双通道）。
class ManualSyncChannelReport {
  const ManualSyncChannelReport(this.backend, this.report);
  final SyncRemote backend;
  final SyncRunReport report;
}

class ManualSyncResult {
  const ManualSyncResult(
    this.outcome, [
    this.report,
    this.channelReports = const <ManualSyncChannelReport>[],
  ]);
  final ManualSyncOutcome outcome;

  /// 合并所有通道后的汇总报告（用于「立即同步」结果 SnackBar 的计数摘要）。
  final SyncRunReport? report;

  /// 逐通道报告（用于把每条通道的冲突用其自身后端呈现/解决）。
  final List<ManualSyncChannelReport> channelReports;
}

/// 一条同步通道属于哪一类（云备份 / 互联）。与 [SyncAssetChannelScope] 同一套
/// 判据：按后端身份 [SyncChannel.isInterconnect]，不按它排在第几格。
SyncAssetChannelScope syncAssetChannelScopeOf(SyncChannel channel) =>
    channel.isInterconnect
    ? SyncAssetChannelScope.interconnect
    : SyncAssetChannelScope.cloud;

/// 用户手点"立即同步"：跑完整双向全量同步（同 [triggerAutoSyncOnAppOpen]），
/// 但绕过自动同步开关与 5 分钟冷却（手动是显式意图）。仍尊重各资产 gate 与后端
/// 认证；与后台同步同样占「整轮」并逐条独占通道后端，避免并发改 singleton backend
/// 状态（见 `sync_resource_locks.dart`）。
///
/// [onlyChannels]：只跑这几类通道（桌面控制通道 `sync run <通道>` 用）。缺省 null =
/// 全部已启用通道，所有既有调用点行为不变；过滤掉的通道既不认证也不计数，过滤后
/// 一条都没跑成的结局与「没配置」同形（[ManualSyncOutcome.notConfigured]）。
Future<ManualSyncResult> runManualFullSync({
  required FushiDatabase db,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  required List<LocalAudioDbEntry> localAudioEntries,
  required Future<void> Function(LocalAudioPackageContents)
  onLocalAudioImported,
  SyncPostRunCallback? onPostRun,
  SyncProgressCallback? onProgress,
  Set<SyncAssetChannelScope>? onlyChannels,
}) async {
  if (!syncModuleGate.isOpen) {
    return const ManualSyncResult(ManualSyncOutcome.moduleDisabled);
  }
  // 与设置页「立即同步」显隐同一个判据：只当主机、同步方式又选的是互联时，答「由 client
  // 发起」，不跑一轮空的再报「没配置」。
  final ManualSyncOutcome? refused = kManualSyncApplicability
      .effective<ManualSyncOutcome?>(
        await loadSyncApplicabilityInputs(SyncRepository(db)),
        stored: null,
        inert: ManualSyncOutcome.hostServesOnly,
      );
  if (refused != null) return ManualSyncResult(refused);
  if (!_syncingIds.add('__all__')) {
    return const ManualSyncResult(ManualSyncOutcome.busy);
  }
  // 用户明说「现在就同步」：不等互联选路的失败退避到期（[InterconnectSyncBackend.resetResolveBackoff]）。
  InterconnectSyncBackend.instance.resetResolveBackoff();
  final SyncTaskHandle task = _beginSyncActivity(
    const SyncActivity(SyncActivityKind.fullSweep),
  )!;
  SyncOutcomeReason reason = SyncOutcomeReason.failed;
  int channelsRun = 0;
  // 已跑完的通道（模块途中被关掉时随 cancelled 一并交回）。
  final SyncRunReport merged = SyncRunReport();
  final List<ManualSyncChannelReport> channelReports =
      <ManualSyncChannelReport>[];
  try {
    return await _inRound(task, () async {
      final repo = SyncRepository(db);
      // option B 双通道：云备份通道 + 互联通道（若启用），互不排斥。合并两条通道的
      // 报告成单一汇总返回；任一通道认证成功即算 completed，两条都未配置才是
      // notConfigured。
      // BUG-1573：手动路径也**逐通道**隔离。BUG-1552 只修了自动 sweep 那个循环；
      // 这里原来整体裸奔——云通道（启用时）恒排第一（见 enabledSyncChannelBackends），它令牌
      // 失效 / WebDAV 不可达时异常直接冒出 runManualFullSync，于是 **已经跑完的通道**
      // 的 channelReports 连同它们的冲突/删除弹窗被整体丢弃，用户只看到一句「同步
      // 失败」。一条通道炸了只该记它自己的账。
      Object? firstError;
      StackTrace? firstStack;
      for (final SyncChannel channel in await enabledSyncChannelBackends(
        repo,
      )) {
        if (onlyChannels != null &&
            !onlyChannels.contains(syncAssetChannelScopeOf(channel))) {
          continue;
        }
        try {
          final SyncRunReport? report = await _onChannel(
            task,
            channel,
            () => _runSyncChannel(
              db: db,
              repo: repo,
              channel: channel,
              dictionaryResourceRoot: dictionaryResourceRoot,
              audioDatabaseRoot: audioDatabaseRoot,
              tempDir: tempDir,
              localAudioEntries: localAudioEntries,
              onLocalAudioImported: onLocalAudioImported,
              // 进任务表（派生全局 [syncProgress]）之外再回调调用方，其它可见的
              // 「立即同步」入口也能显示进度条。
              onProgress: (SyncProgress p) {
                task.progress(p);
                onProgress?.call(p);
              },
              onError: task.fail,
              cancellation: task.cancellation,
            ),
          );
          if (report == null) continue;
          channelsRun++;
          logSyncReportErrors(report);
          await onPostRun?.call(report);
          merged.mergeFrom(report);
          channelReports.add(ManualSyncChannelReport(channel.backend, report));
        } on SyncCancelledException {
          rethrow;
        } catch (e, stack) {
          // 不吞事实：这条通道的失败照样进汇总报告的 errors（鉴权类还会带类型进
          // authFailures，见 SyncRunReport.noteError），「立即同步」的结果提示因此
          // 仍会说「N 项失败」+ 可操作的鉴权原因。
          firstError ??= e;
          firstStack ??= stack;
          merged.noteError(
            'sync channel (interconnect=${channel.isInterconnect})',
            e,
          );
          task.fail(_channelTaskError(channel, e));
          developer.log(
            'Manual sync channel failed '
            '(interconnect=${channel.isInterconnect})',
            error: e,
            stackTrace: stack,
            name: 'SyncAutoTrigger',
          );
        }
      }
      if (channelReports.isEmpty) {
        // 一条都没跑成：把第一个异常原样抛回去，让 UI 层既有的
        // `on SyncAuthError` 分支照旧登出 + 提示重新登录（TODO-836 / BUG-1323）。
        // 这条路径上没有任何「已完成通道的结果」会因此丢失——本就一个都没有。
        if (firstError != null) {
          reason = SyncOutcomeReason.failed;
          Error.throwWithStackTrace(
            firstError,
            firstStack ?? StackTrace.current,
          );
        }
        reason = SyncOutcomeReason.noChannels;
        return const ManualSyncResult(ManualSyncOutcome.notConfigured);
      }
      reason = firstError == null
          ? SyncOutcomeReason.completed
          : SyncOutcomeReason.failed;
      return ManualSyncResult(
        ManualSyncOutcome.completed,
        merged,
        channelReports,
      );
    });
  } on SyncCancelledException {
    reason = SyncOutcomeReason.cancelled;
    return ManualSyncResult(
      ManualSyncOutcome.cancelled,
      merged,
      channelReports,
    );
  } finally {
    _syncingIds.remove('__all__');
    final int finishedAt = DateTime.now().millisecondsSinceEpoch;
    // BUG-1569①：手动同步不受退避闸约束（显式意图恒放行），但结局同样喂给退避
    // 状态机——跑成清零（对端被证实活着），失败推进（避免手动失败后紧跟的定时
    // tick 又立刻全额探测一遍）。
    noteAutoSweepOutcomeForBackoff(reason, nowMs: finishedAt);
    _endSyncActivity(
      task,
      SyncRunOutcome(
        kind: SyncActivityKind.fullSweep,
        reason: reason,
        channelsRun: channelsRun,
        finishedAt: finishedAt,
      ),
    );
  }
}

/// 手动资产传输要跑在哪条通道上（BUG-2494）。
///
/// 云备份页那行「词典 / 本地音频数据库 · 传输 ▾」只跑云通道（[cloud]）；互联页自己
/// 那行只跑互联通道（[interconnect]）。两页各管各的通道，绝不跨：在云备份页点一下
/// 「上传词典」不能把词典推给一台用户从没同意共享的对端（BUG-988 立的规矩）。
enum SyncAssetChannelScope {
  /// 只跑云备份通道（Google Drive / WebDAV / …）。
  cloud,

  /// 只跑互联通道（已配对的 Fushi 对端 host）。
  interconnect,
}

/// 一次手动资产传输的目标：哪一类资产、跑在哪类通道上。
class SyncAssetTransferTarget {
  const SyncAssetTransferTarget(this.kind, this.scope);

  final SyncAssetKind kind;
  final SyncAssetChannelScope scope;

  @override
  bool operator ==(Object other) =>
      other is SyncAssetTransferTarget &&
      other.kind == kind &&
      other.scope == scope;

  @override
  int get hashCode => Object.hash(kind, scope);
}

/// 正在跑的那次手动资产传输的目标；没有资产传输在跑时为 null。
///
/// BUG-2645：设置页「词典 / 本地音频数据库 · 传输 ▾」那几行以前只看全局
/// [syncInProgress]，于是**任何**同步（全量 sweep、退出书单本、合集轻量）在跑时，
/// 互联页那行「词典」都换成转圈 + 别人的阶段进度——用户没点词典传输，一点立即
/// 同步就看见词典在转，以为开关没生效。[syncActivity] 只记最后开始的那一轮、会被并发
/// 同步覆盖，也不带资产种类与通道，所以单独维护这个精确值，由 [runManualAssetTransfer]
/// 独占设置与清空。
final ValueNotifier<SyncAssetTransferTarget?> activeAssetTransfer =
    ValueNotifier<SyncAssetTransferTarget?>(null);

/// 用户在设置页点「上传」/「下载」：只跑**一类资产、一个方向**，且只在 [scope] 指定
/// 的那一类通道上跑（另一类被显式跳过，见循环里的注释）。
///
/// 与 [runManualFullSync] 同纪律：绕过自动同步开关与冷却（显式意图恒放行），与后台
/// 同步同样占「整轮」并逐条独占通道后端（避免并发改 singleton backend 状态），**逐通道**隔离异常
/// （一条云通道令牌失效不得吞掉互联通道已跑完的结果，BUG-1573），一条都没跑成时把第
/// 一个异常原样抛回去，让 UI 层既有的鉴权分支照旧登出 + 提示重新登录。
///
/// 与全量 sweep 的两处**有意**不同：
/// 1. 不喂退避状态机（[noteAutoSweepOutcomeForBackoff]）——这不是一轮探活，一次词典
///    上传失败没有理由压制紧随其后的定时同步；
/// 2. 不碰任何一本书的锁——本轮压根不同步书。
Future<ManualSyncResult> runManualAssetTransfer({
  required FushiDatabase db,
  required SyncAssetKind kind,
  required SyncAssetDirection direction,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  required List<LocalAudioDbEntry> localAudioEntries,
  required Future<void> Function(LocalAudioPackageContents)
  onLocalAudioImported,
  FontSyncLocal? fontSync,
  SyncAssetChannelScope scope = SyncAssetChannelScope.cloud,
  SyncPostRunCallback? onPostRun,
  SyncProgressCallback? onProgress,
}) async {
  if (!syncModuleGate.isOpen) {
    return const ManualSyncResult(ManualSyncOutcome.moduleDisabled);
  }
  if (!_syncingIds.add('__asset_transfer__')) {
    return const ManualSyncResult(ManualSyncOutcome.busy);
  }
  final SyncTaskHandle task = _beginSyncActivity(
    const SyncActivity(SyncActivityKind.assetTransfer),
  )!;
  activeAssetTransfer.value = SyncAssetTransferTarget(kind, scope);
  SyncOutcomeReason reason = SyncOutcomeReason.failed;
  int channelsRun = 0;
  try {
    return await _inRound(task, () async {
      final repo = SyncRepository(db);
      final SyncRunReport merged = SyncRunReport();
      final List<ManualSyncChannelReport> channelReports =
          <ManualSyncChannelReport>[];
      Object? firstError;
      StackTrace? firstStack;
      for (final SyncChannel channel in await enabledSyncChannelBackends(
        repo,
      )) {
        // **只跑 [scope] 指定的那类通道**。云备份页那几行按钮只跑云通道，而「要不要
        // 把内容送给互联对端」是互联页上一组独立的 opt-in（默认全关，BUG-988 立的
        // 规矩：互联的事互联自己决定）。跑遍所有通道 = 用户在云备份页点一下「上传
        // 词典」，就把词典推给了一台他从没同意共享的对端；本地音频数据库更糟，它现在
        // 连互联侧的开关都没有，多 GB 的 .db 会直接塞给 host。反过来，互联页那行
        // 「词典 · 传输 ▾」（BUG-2494）只跑互联通道，不会顺手把词典推上云盘。
        final bool wantInterconnect =
            scope == SyncAssetChannelScope.interconnect;
        if (channel.isInterconnect != wantInterconnect) continue;
        try {
          final SyncRunReport? report = await _onChannel(
            task,
            channel,
            () => _runAssetTransferChannel(
              db: db,
              repo: repo,
              channel: channel,
              kind: kind,
              direction: direction,
              dictionaryResourceRoot: dictionaryResourceRoot,
              audioDatabaseRoot: audioDatabaseRoot,
              tempDir: tempDir,
              localAudioEntries: localAudioEntries,
              onLocalAudioImported: onLocalAudioImported,
              onDictionaryReplaced: _dictionaryReplacedHook(onPostRun),
              fontSync: fontSync,
              onProgress: (SyncProgress p) {
                task.progress(p);
                onProgress?.call(p);
              },
              onError: task.fail,
              cancellation: task.cancellation,
            ),
          );
          if (report == null) continue;
          channelsRun++;
          logSyncReportErrors(report);
          await onPostRun?.call(report);
          merged.mergeFrom(report);
          channelReports.add(ManualSyncChannelReport(channel.backend, report));
        } on SyncCancelledException {
          rethrow;
        } catch (e, stack) {
          firstError ??= e;
          firstStack ??= stack;
          merged.noteError(
            'asset transfer channel (interconnect=${channel.isInterconnect})',
            e,
          );
          task.fail(_channelTaskError(channel, e));
          developer.log(
            'Manual asset transfer channel failed '
            '(interconnect=${channel.isInterconnect})',
            error: e,
            stackTrace: stack,
            name: 'SyncAutoTrigger',
          );
        }
      }
      if (channelReports.isEmpty) {
        if (firstError != null) {
          reason = SyncOutcomeReason.failed;
          Error.throwWithStackTrace(
            firstError,
            firstStack ?? StackTrace.current,
          );
        }
        reason = SyncOutcomeReason.noChannels;
        return const ManualSyncResult(ManualSyncOutcome.notConfigured);
      }
      reason = firstError == null
          ? SyncOutcomeReason.completed
          : SyncOutcomeReason.failed;
      return ManualSyncResult(
        ManualSyncOutcome.completed,
        merged,
        channelReports,
      );
    });
  } on SyncCancelledException {
    reason = SyncOutcomeReason.cancelled;
    return const ManualSyncResult(ManualSyncOutcome.cancelled);
  } finally {
    _syncingIds.remove('__asset_transfer__');
    activeAssetTransfer.value = null;
    _endSyncActivity(
      task,
      SyncRunOutcome(
        kind: SyncActivityKind.assetTransfer,
        reason: reason,
        channelsRun: channelsRun,
        finishedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }
}

/// 同步换掉本机一本旧词典后立刻重载词典（[SyncOrchestrator.onDictionaryReplaced]）：用同一个
/// 后置钩子，只报「导入了词典」。
Future<void> Function()? _dictionaryReplacedHook(
  SyncPostRunCallback? onPostRun,
) => onPostRun == null
    ? null
    : () => onPostRun(SyncRunReport()..dictionariesImported = 1);

/// 单条通道上的一次资产传输。与 [_runSyncChannel] 同形：给鉴权错误钉上通道身份再
/// 放出去，上层才能把登出这类破坏性副作用**只**作用在出错的那条通道上（BUG-1578）。
Future<SyncRunReport?> _runAssetTransferChannel({
  required FushiDatabase db,
  required SyncRepository repo,
  required SyncChannel channel,
  required SyncAssetKind kind,
  required SyncAssetDirection direction,
  required Directory dictionaryResourceRoot,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
  required List<LocalAudioDbEntry> localAudioEntries,
  required Future<void> Function(LocalAudioPackageContents)
  onLocalAudioImported,
  required Future<void> Function()? onDictionaryReplaced,
  required FontSyncLocal? fontSync,
  required void Function(SyncProgress) onProgress,
  required void Function(SyncFailure failure) onError,
  required SyncCancellation cancellation,
}) async {
  try {
    final SyncRemote backend = channel.backend;
    await backend.restoreAuth(repo);
    if (!await backend.isAuthenticated) return null;
    final SyncOrchestrator orchestrator = SyncOrchestrator(
      db: db,
      backend: backend,
      dictionaryResourceRoot: dictionaryResourceRoot,
      audioDatabaseRoot: audioDatabaseRoot,
      tempDir: tempDir,
      deviceId: await repo.getOrCreateDeviceId(),
      // 其余维度一个都不跑：runAssetTransferOnly 只碰 [kind] 这一类，这些 false 是
      // 说清「本轮不是一次 sweep」，与合集轻量路径同纪律。
      enabled: const <SyncToggle>{},
      localAudioEntries: localAudioEntries,
      onLocalAudioImported: onLocalAudioImported,
      onDictionaryReplaced: onDictionaryReplaced,
      fontSync: fontSync,
      onProgress: onProgress,
      onError: onError,
      cancellation: cancellation,
    );
    return await orchestrator.runAssetTransferOnly(
      kind: kind,
      direction: direction,
    );
  } on SyncAuthError catch (e) {
    throw SyncChannelAuthError(channel: channel, error: e);
  }
}

/// 一次按 host 的单本词典传输的结果（[runHostDictionaryTransfer]）。
typedef HostDictionaryTransferResult = ({
  SingleDictionaryTransferOutcome outcome,
  SyncRunReport report,
});

/// 按 host 建一次性互联后端（[InterconnectSyncBackend.scopedToHost]）。测试注入
/// 带假探测的实例；生产恒用默认探测。
typedef ScopedInterconnectBackendFactory =
    InterconnectSyncBackend Function(String hostId);

/// 这台 host 没配对（配对列表里没有这个身份的已启用地址 / 拿不出凭据）。
class HostDictionaryTransferNotPaired implements Exception {
  const HostDictionaryTransferNotPaired(this.hostId);
  final String hostId;

  @override
  String toString() => 'HostDictionaryTransferNotPaired($hostId)';
}

/// 词典管理页「推送到 <服务器>」/「下载到本机」：把**一本**词典传给 / 取自**一台**
/// 指定 host（[hostId] 是 `HostIdentity.key`）。
///
/// 与 [runManualAssetTransfer] 同一套锁与在飞登记：同一个 `__asset_transfer__`
/// 忙闸（另一次资产传输在跑 → 返回 null，不排队）、整轮资源、互联通道资源（与
/// 单例互联后端同一把，[syncChannelScopeOf] 按类型给槽位），[activeAssetTransfer]
/// 照样标「互联 · 词典」。不同的只有后端：用 [InterconnectSyncBackend.scopedToHost]
/// 只连这一台，连不上就失败，绝不改投别的 host。
///
/// 包代码、导入、目录对账都在 [SyncOrchestrator.runSingleDictionaryTransfer]；
/// 导入了词典时 [onPostRun] 收到报告（`SyncHostAssembly.refreshAfterSyncRun`：从库重载
/// 词典 + 重建引擎）。传输失败原样抛出（[SyncAuthError] / [SyncPeerUnreachableError] /
/// 文件系统错误 …），没配对抛 [HostDictionaryTransferNotPaired]。
Future<HostDictionaryTransferResult?> runHostDictionaryTransfer({
  required FushiDatabase db,
  required String hostId,
  required String dictionaryName,
  required SyncAssetDirection direction,
  required Directory dictionaryResourceRoot,
  required Directory tempDir,
  SyncPostRunCallback? onPostRun,
  SyncProgressCallback? onProgress,
  void Function()? onImporting,
  ScopedInterconnectBackendFactory? backendFor,
}) async {
  // 「同步与备份 + 互联」模块关着（[syncModuleGate]）同样不开跑，与另一次资产传输
  // 在跑一样返回 null。
  if (!syncModuleGate.isOpen) return null;
  if (!_syncingIds.add('__asset_transfer__')) return null;
  final SyncTaskHandle task = _beginSyncActivity(
    const SyncActivity(SyncActivityKind.assetTransfer),
  )!;
  activeAssetTransfer.value = const SyncAssetTransferTarget(
    SyncAssetKind.dictionary,
    SyncAssetChannelScope.interconnect,
  );
  SyncOutcomeReason reason = SyncOutcomeReason.failed;
  int channelsRun = 0;
  final InterconnectSyncBackend backend = backendFor != null
      ? backendFor(hostId)
      : InterconnectSyncBackend.scopedToHost(hostId);
  try {
    return await _inRound(task, () async {
      final SyncRepository repo = SyncRepository(db);
      final SyncChannel channel = SyncChannel(
        backend,
        type: SyncBackendType.fushiServer,
      );
      final HostDictionaryTransferResult result = await _onChannel(
        task,
        channel,
        () async {
          if (!await backend.restoreAuth(repo)) {
            reason = SyncOutcomeReason.noChannels;
            throw HostDictionaryTransferNotPaired(hostId);
          }
          final SyncRunReport report = SyncRunReport(onError: task.fail);
          // 换旧本时引擎放开了映射。只传一本，成功时后置钩子紧接着就重载，不在中途多载一次；
          // 失败时没有那一次，在 finally 里补。
          bool engineReleased = false;
          final SyncOrchestrator orchestrator = SyncOrchestrator(
            db: db,
            backend: backend,
            dictionaryResourceRoot: dictionaryResourceRoot,
            onDictionaryReplaced: () async => engineReleased = true,
            tempDir: tempDir,
            deviceId: await repo.getOrCreateDeviceId(),
            // 只传这一本词典，其余维度一个都不跑（与资产传输同纪律）。
            enabled: const <SyncToggle>{},
            onProgress: (SyncProgress p) {
              task.progress(p);
              onProgress?.call(p);
            },
            onError: task.fail,
          );
          try {
            final SingleDictionaryTransferOutcome outcome = await orchestrator
                .runSingleDictionaryTransfer(
                  name: dictionaryName,
                  direction: direction,
                  report: report,
                  onImporting: onImporting,
                );
            channelsRun = 1;
            logSyncReportErrors(report);
            await onPostRun?.call(report);
            if (report.dictionariesImported > 0) engineReleased = false;
            return (outcome: outcome, report: report);
          } finally {
            if (engineReleased) {
              await _dictionaryReplacedHook(onPostRun)?.call();
            }
          }
        },
      );
      reason = SyncOutcomeReason.completed;
      return result;
    });
  } finally {
    backend.closeScopedSession();
    _syncingIds.remove('__asset_transfer__');
    activeAssetTransfer.value = null;
    _endSyncActivity(
      task,
      SyncRunOutcome(
        kind: SyncActivityKind.assetTransfer,
        reason: reason,
        channelsRun: channelsRun,
        finishedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }
}

Timer? _collectionsSyncDebounce;
StreamSubscription<void>? _collectionsWatchSub;
StreamSubscription<Map<String, int>>? _bookFinishMarksWatchSub;
StreamSubscription<void>? _videoArchiveMarksWatchSub;
Duration _collectionsSyncDebounceDuration = const Duration(seconds: 8);

/// 装载「合集变更 → 防抖轻量同步」观察者（AppModel 初始化时调用一次；幂等，
/// 重复调用先撤旧订阅）。
///
/// 根因修复：合集维度只搭载在低频的全量 sweep 上（app 冷启动 + 5 分钟冷却，或
/// 手动「立即同步」），而用户高频触发的关书/切后台同步走单本路径、从不同步合集
/// ——增删合集/成员后长时间不推送，即「合集经常没同步」。现在任何合集表写入
/// （合集行/成员/墓碑，无论来自哪个页面）都会在 [debounce] 后跑一轮只含合集
/// 维度的轻量同步（[SyncOrchestrator.runCollectionsOnly]，云 + 互联双通道）。
///
/// 不成环：同步自身 apply 的写入会再触发一轮，但清单 canonicalJson 相等即不
/// 回写、目标态调和无 diff 即不写库——第二轮收敛为纯读 no-op 后不再有表事件。
void installCollectionsSyncWatcher({
  required FushiDatabase db,
  Duration debounce = const Duration(seconds: 8),
}) {
  uninstallCollectionsSyncWatcher();
  _collectionsSyncDebounceDuration = debounce;
  _collectionsWatchSub = db
      .tableUpdates(
        TableUpdateQuery.allOf(<TableUpdateQuery>[
          TableUpdateQuery.onAllTables([
            db.mediaCollections,
            db.mediaCollectionItems,
            db.collectionMemberTombstones,
            // 标签增删 / 改名同样只跑轻量路径（互联通道里合集之后接着同步标签）。
            db.bookTags,
            db.tagAssignments,
            db.bookTagMembershipTombstones,
            // 作品私密标记搭标签清单走（排行榜上传设备要尽快知道）。
            db.mediaPrivacyFlags,
            // 作品 NSFW 标记同样搭标签清单走（别的设备的封面要跟着模糊）。
            db.mediaNsfwFlags,
            // 作品上锁标记同样搭标签清单走（别的设备上也要藏起来）。
            db.mediaLockedFlags,
            // 解锁口令摘要跟着上锁标记走（同一份标签清单）。
            db.mediaLockCredentials,
            // 作品图谱连接（手动连接 / 确认 / 否决）跟着合集之后同步。
            db.mediaLinks,
          ]),
          // 通知标已读（改行）/ 清除（删行）要尽快到别的设备（反馈 Zb7o3jYFLb）；新发现一条
          // （插行）各设备自己会做，没有要同步的。
          for (final UpdateKind change in const <UpdateKind>[
            UpdateKind.update,
            UpdateKind.delete,
          ])
            TableUpdateQuery.onTable(
              db.updateFeedEntries,
              limitUpdateKind: change,
            ),
        ]),
      )
      .listen((_) => _scheduleCollectionsSync(db));
  // 书的读完标记（BUG-5948）在 `epub_books` 上，那张表的写入远不止标记（导入、元数据、
  // 封面…），不能整表订阅；只看每本书的标记戳——每个写口都会推进它（含「取消一本本来
  // 就没读完的书」这种值不变的写），所以本机标记 / 取消、阅读器读到末尾都会排一轮。
  // 首发是当前快照，跳过；落地对端标记也会推进戳，多排的那一轮清单已互相覆盖，只读不写。
  _bookFinishMarksWatchSub = db
      .watchEpubBookFinishMarkStamps()
      .distinct(mapEquals)
      .skip(1)
      .listen((_) => _scheduleCollectionsSync(db));
  // 用户选了「同步到其他设备」的视频归档 / 取消归档（同步账本里的标记变了才发，只在本机的
  // 归档不触发）。落地对端标记也会发一次，多排的那一轮清单已互相覆盖，只读不写。
  _videoArchiveMarksWatchSub = db.watchSharedVideoArchiveMarks().listen(
    (_) => _scheduleCollectionsSync(db),
  );
}

/// 撤销 [installCollectionsSyncWatcher] 的订阅与未决防抖定时器（测试 teardown /
/// DB 关闭前用；无观察者时 no-op）。
void uninstallCollectionsSyncWatcher() {
  _collectionsWatchSub?.cancel();
  _collectionsWatchSub = null;
  _bookFinishMarksWatchSub?.cancel();
  _bookFinishMarksWatchSub = null;
  _videoArchiveMarksWatchSub?.cancel();
  _videoArchiveMarksWatchSub = null;
  _collectionsSyncDebounce?.cancel();
  _collectionsSyncDebounce = null;
}

/// 测试观察点：观察者此刻是否装着（断言「每条关库 / 销毁路径都把它撤了」用）。
@visibleForTesting
bool get collectionsSyncWatcherInstalledForTest => _collectionsWatchSub != null;

/// 测试观察点：观察者累计排定的防抖次数（仅测试断言「合集写入确实触发调度」用）。
@visibleForTesting
int collectionsSyncScheduledForTest = 0;

void _scheduleCollectionsSync(FushiDatabase db) {
  collectionsSyncScheduledForTest++;
  _collectionsSyncDebounce?.cancel();
  _collectionsSyncDebounce = Timer(_collectionsSyncDebounceDuration, () {
    _collectionsSyncDebounce = null;
    unawaited(_runCollectionsSync(db: db));
  });
}

/// 跑一轮只含合集维度的轻量同步（云备份 + 互联双通道，各自认证成功才跑）。
/// 全量 sweep 进行中则重排到下个防抖窗——sweep 本就带合集维度，且它 apply 的
/// 表写入还会再触发一次本观察者，最终收敛。
@visibleForTesting
Future<void> runCollectionsSyncNow({required FushiDatabase db}) =>
    _runCollectionsSync(db: db);

Future<void> _runCollectionsSync({required FushiDatabase db}) async {
  if (!syncModuleGate.isOpen) return;
  if (!await _autoSyncGateOpen(db, SyncActivityKind.collections)) return;
  if (_syncingIds.contains('__all__')) {
    _scheduleCollectionsSync(db);
    return;
  }
  if (!_syncingIds.add('__collections__')) return;
  final SyncTaskHandle? task = _beginSyncActivity(
    const SyncActivity(SyncActivityKind.collections),
  );
  if (task == null) {
    _syncingIds.remove('__collections__');
    return;
  }
  SyncOutcomeReason reason = SyncOutcomeReason.failed;
  int channelsRun = 0;
  try {
    await _inRound(task, () async {
      final repo = SyncRepository(db);
      final List<SyncChannel> channels = await autoSyncChannels(repo);
      if (channels.isEmpty) {
        reason = SyncOutcomeReason.autoDisabled;
        return;
      }
      // BUG-1604：**逐通道**隔离异常，与 app-open sweep 同一范式。这个 for 原来
      // 整体裸奔，只有外层一个 `catch (e) { developer.log(...) }`——云通道恒排第一
      // （见 enabledSyncChannelBackends），它的 `restoreAuth` 探测不到 WebDAV/FTP、
      // 或 `runCollectionsOnly` 抛裸 SocketException，异常直接终止整个 for，互联
      // 通道的合集同步这一轮**根本不执行**。合集是双端都在改的维度，漏跑一轮就是
      // 「我在手机上建的合集，桌面上一直不出现」。
      bool anyChannelFailed = false;
      int peerOfflineChannels = 0;
      for (final SyncChannel channel in channels) {
        try {
          final SyncRunReport? report = await _onChannel(
            task,
            channel,
            () async {
              final SyncRemote backend = channel.backend;
              await backend.restoreAuth(repo);
              if (!await backend.isAuthenticated) return null;
              final SyncOrchestrator orchestrator = SyncOrchestrator(
                db: db,
                backend: backend,
                onError: task.fail,
                deviceId: await repo.getOrCreateDeviceId(),
                enabled: const <SyncToggle>{},
                cancellation: task.cancellation,
              );
              return orchestrator.runCollectionsOnly();
            },
          );
          if (report == null) continue;
          channelsRun++;
          logSyncReportErrors(report);
        } on SyncCancelledException {
          rethrow;
        } catch (e, stack) {
          // BUG-5368：对端离线是预期状态，跳过而不记失败（与 sweep 同一口径）。
          if (e is SyncPeerUnreachableError) {
            peerOfflineChannels++;
            continue;
          }
          anyChannelFailed = true;
          task.fail(_channelTaskError(channel, e));
          developer.log(
            'Collections sync channel failed '
            '(interconnect=${channel.isInterconnect})',
            error: e,
            stackTrace: stack,
            name: 'SyncAutoTrigger',
          );
        }
      }
      // 部分失败如实报 failed，不伪装成 completed（与 sweep 同一记账口径）。
      if (anyChannelFailed) {
        reason = SyncOutcomeReason.failed;
      } else if (peerOfflineChannels > 0) {
        reason = SyncOutcomeReason.peerOffline;
      } else {
        reason = channelsRun > 0
            ? SyncOutcomeReason.completed
            : SyncOutcomeReason.noChannels;
      }
    });
  } on SyncCancelledException {
    reason = SyncOutcomeReason.cancelled;
  } catch (e) {
    developer.log(
      'Collections auto-sync failed',
      error: e,
      name: 'SyncAutoTrigger',
    );
  } finally {
    _syncingIds.remove('__collections__');
    _endSyncActivity(
      task,
      SyncRunOutcome(
        kind: SyncActivityKind.collections,
        reason: reason,
        channelsRun: channelsRun,
        finishedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }
}

/// 退出书时对**一条**通道同步这一本书；返回需要用户裁决的冲突（没有则 null）。
///
/// 互联（反馈 kM-Gb_Xnu-）：直接走 live 三方同步（`GET` host 进度 → 判定 →
/// `PUT` / 落地），与全量 sweep 的书进度阶段同一份 [InterconnectBookProgressSync
/// .syncOne]。互联后端在类型上就不是文件箱（它只是 [SyncRemote]，没有 [SyncBackend]
/// 的书文件夹操作），[SyncManager.syncBook] 收不到它；统计 / 有声书断点在互联下各走
/// live 聚合与断点 sweep。
///
/// 云通道照旧走 [SyncManager.syncBook]。BUG-988 续：per-book 的分资产门控与 sweep
/// 走**同一份** [resolveChannelSyncFlags]。
@visibleForTesting
Future<SyncConflict?> syncExitedBookOnChannel({
  required FushiDatabase db,
  required SyncRepository repo,
  required SyncRemote backend,
  required EpubBookRow book,
}) async {
  final SyncBackend store;
  switch (SyncRemoteChannel.of(backend)) {
    case FileStoreChannel(store: final SyncBackend s):
      store = s;
    case LiveHostChannel(:final InterconnectSyncBackend host):
      // 章节式互联漫画没有可与 host 对齐的书级进度（BUG-5352），进度按章同步（拍板
      // design-ic-manga-chapter-progress）：按章 LWW，不产生冲突；老 host（404）静默跳过。
      if (InterconnectMangaChapterSync.syncsChapterProgress(book)) {
        await InterconnectMangaChapterSync(db: db, backend: host).syncOne(book);
        return null;
      }
      // 在线源章节式漫画（Mihon / 网页）：章状态对 host 的同键作品或它替配对设备记着的
      // progress-only 章记录按章同步（拍板台 pr4665-chain，设计稿 2026-11-28 §7）。能力表只在
      // 「host 两样都没有、本机有章进度要推」时才读；同样不产生冲突。
      if (progressOnlyEligibleMangaChapters(book)) {
        await InterconnectMangaChapterSync(
          db: db,
          backend: host,
        ).syncProgressOnly(
          book,
          hostKeepsRecords: () async {
            final HostCapabilities caps = await host.hostCapabilities();
            return caps.declaresModule(kMangaChapterProgressCapability) &&
                caps.has(HostCapability.progressOnlyMangaChapters);
          },
        );
        return null;
      }
      if (!book.progressShape.hasBookLevel) return null;
      final InterconnectBookProgressSync sync = InterconnectBookProgressSync(
        db: db,
        backend: host,
      );
      final RegisterSyncStep<RemoteBookProgress> step = await sync.syncOne(
        book,
        remote: await sync.remoteValue(book),
      );
      if (step.action != RegisterSyncAction.conflict) return null;
      return SyncConflict(
        assetKey: book.bookKey,
        dimension: kInterconnectBookProgressDimension,
        title: book.title,
        localVersion: step.local.updatedAtMs,
        remoteVersion: step.remote.updatedAtMs,
      );
  }
  final ChannelSyncFlags flags = await resolveChannelSyncFlags(
    repo,
    isInterconnect: false,
  );
  final SyncBookResult result = await SyncManager(db: db, backend: store)
      .syncBook(
        book: book,
        syncStats: flags.syncStats,
        statsSyncMode: StatisticsSyncMode.merge,
        syncAudioBook: flags.syncAudioBookPosition,
        syncContent: flags.syncContent,
        syncMangaContent: flags.syncMangaContent,
      );
  // wiO0nN8aiG：对端按书级清单判「哪些书变了」，退出书写的进度要马上让它看见。
  await publishOwnBookManifestAfterBookSync(db: db, backend: store);
  if (result.direction != SyncResult.conflict) return null;
  return SyncConflict(
    assetKey: result.conflictAssetKey!,
    dimension: result.conflictDimension!,
    title: result.title,
    localVersion: result.conflictLocalVersion,
    remoteVersion: result.conflictRemoteVersion,
  );
}

/// 退出书在一条通道上的结局（[_syncExitedBookChannel]）。
enum _ExitChannelResult {
  /// 认证通过并同步了。
  ran,

  /// 通道没配置 / 没认证，跳过。
  notAuthenticated,

  /// 排队期间这条通道的自动同步被关掉了（拿到锁后复核）。
  disabled,

  /// 抛错收场。
  failed,

  /// 互联对端离线（BUG-5368）：预期状态，跳过、不记失败。
  peerOffline,

  /// 拿到锁后重读这本书时，它已不在库里。
  bookGone,

  /// 模块在排队期间被关掉，没有开跑（[syncModuleGate]）。
  cancelled,
}

/// 退出书同步在飞的（书, 通道）——去重键见 [_exitChannelKey]。
///
/// BUG-1569③ 回归修复：退出书不再等整轮，云那份可能排在 sweep 后面等好几分钟（sweep
/// 在云通道上传视频）。去重若按整本书算，这段时间同一本书再退出一次（重开读到新进度
/// 再退出 / 切后台）会被直接丢掉，互联 host 就停在第一次的进度。所以去重细化到
/// （书, 通道）：已跑完的通道立刻让位，下次退出照常跑；仍在飞的通道只记一笔重跑。
final Set<String> _exitChannelsInFlight = <String>{};

/// （书, 通道）上「在飞期间又来了退出书请求」的重跑标记；值是最近一个非空的
/// [SyncReportCallback]（有可见入口要冲突对话框时不被后台入口的 null 抹掉）。
///
/// 那一遍**拿到锁开跑时**清掉标记：开跑时重读本地进度，之前到的请求都已被它覆盖；
/// 只有开跑之后到的请求才需要再跑一遍。
final Map<String, SyncReportCallback?> _exitChannelReruns =
    <String, SyncReportCallback?>{};

String _exitChannelKey(String bookKey, SyncChannel channel) =>
    '$bookKey|interconnect=${channel.isInterconnect}|'
    '${syncChannelResource(channel.scope)}';

/// 退出书：在**一条**通道上同步这本书，持有它需要的那几样资源。
///
/// - 互联：只锁这本书。它走 live 端点（`GET` / `PUT` host 进度），和书架、视频页一样
///   本就是并发使用的，不碰后端的 WebDAV 文件箱与 folder 缓存——全量 sweep 正在这条
///   通道上传视频也不用等（BUG-1569③）。sweep 的书进度阶段同样逐本拿书锁，两边不会
///   对同一本书交错判定。
/// - 云：通道后端是无锁单例，先独占通道，**拿到通道后**再拿书锁（加锁顺序「通道 →
///   书」，书锁是嵌套请求）。sweep 跑到这条通道时排队，跑完这条通道就轮到它，不等整轮。
///   不把通道和书合成一个请求去排：那样它在等 sweep 放通道的几分钟里，就是一个排在
///   前面、要这本书的等待者，按先来先得会把之后别的入口对这本书的请求（同一本书再次
///   退出时的互联那份、对比弹窗应用）一起拖到 sweep 跑完云通道之后。
///
/// 拿到锁后复核这条通道的自动同步开关：排队期间用户可能已经关掉它（BUG-3305 的同款
/// 「最终判据」）。书行也在拿到锁后重读，排队几分钟后上传的是那时的本地进度。
///
/// 调用方已把 [key] 记进 [_exitChannelsInFlight]；这一遍跑完若期间又来了请求
/// （[_exitChannelReruns]），在同一处再跑一遍，最后把 [key] 让出来。
Future<_ExitChannelResult> _syncExitedBookChannel({
  required FushiDatabase db,
  required SyncRepository repo,
  required SyncChannel channel,
  required String bookKey,
  required String key,
  required SyncTaskHandle task,
  required SyncReportCallback? onReport,
}) async {
  SyncReportCallback? report = onReport;
  bool anyFailed = false;
  _ExitChannelResult result;
  try {
    Future<_ExitChannelResult> pass() =>
        _withTaskResources(task, <String>{syncBookResource(bookKey)}, () {
          // 开跑即清重跑标记：这一遍读的是此刻的本地进度，已覆盖此前到的请求。
          if (_exitChannelReruns.containsKey(key)) {
            report = _exitChannelReruns.remove(key) ?? report;
          }
          return _syncExitedBookChannelOnce(
            db: db,
            repo: repo,
            channel: channel,
            bookKey: bookKey,
            task: task,
            onReport: report,
          );
        });
    do {
      try {
        result = channel.isInterconnect
            ? await pass()
            : await _withTaskResources(task, <String>{
                syncChannelResource(channel.scope),
              }, pass);
      } on SyncCancelledException {
        // 排队时模块被关掉（[_withTaskResources] 拿到锁即判）：不再重跑。
        result = _ExitChannelResult.cancelled;
      }
      if (result == _ExitChannelResult.failed) anyFailed = true;
      if (result == _ExitChannelResult.cancelled) break;
      // 这里的检查与 finally 里的让位之间没有 await：不会有请求落在两者之间被漏掉。
    } while (_exitChannelReruns.containsKey(key));
  } finally {
    _exitChannelsInFlight.remove(key);
    _exitChannelReruns.remove(key);
  }
  return anyFailed ? _ExitChannelResult.failed : result;
}

/// [_syncExitedBookChannel] 的一遍：已持有资源；重读书行，拿到的是此刻的本地进度。
Future<_ExitChannelResult> _syncExitedBookChannelOnce({
  required FushiDatabase db,
  required SyncRepository repo,
  required SyncChannel channel,
  required String bookKey,
  required SyncTaskHandle task,
  required SyncReportCallback? onReport,
}) async {
  final SyncRemote backend = channel.backend;
  String title = bookKey;
  // 单本的判定 + 落地很短且必须原子：只在开跑前看一眼取消信号，开跑后不打断。
  if (task.cancellation.isCancelled) return _ExitChannelResult.cancelled;
  try {
    if (!await isChannelAutoSyncEnabled(repo, channel)) {
      return _ExitChannelResult.disabled;
    }
    final EpubBookRow? book = await db.getEpubBook(bookKey);
    if (book == null) return _ExitChannelResult.bookGone;
    title = book.title;
    await backend.restoreAuth(repo);
    if (!await backend.isAuthenticated) {
      return _ExitChannelResult.notAuthenticated;
    }
    final SyncConflict? conflict = await syncExitedBookOnChannel(
      db: db,
      repo: repo,
      backend: backend,
      book: book,
    );
    // TODO-132 诉求B：退出书同步静默，不弹「同步成功」。真正需要用户介入的**冲突**
    // 经 onReport → presentAutoConflicts 弹对话框。
    if (onReport != null) {
      final SyncRunReport report = SyncRunReport();
      if (conflict != null) report.conflicts.add(conflict);
      onReport(report, backend);
    }
    return _ExitChannelResult.ran;
  } catch (e, stack) {
    // BUG-5368：对端离线是预期状态（BUG-5262），跳过而不记失败。
    if (e is SyncPeerUnreachableError) return _ExitChannelResult.peerOffline;
    task.fail(_channelTaskError(channel, e, title: title));
    developer.log(
      'Book-exit sync channel failed '
      '(interconnect=${channel.isInterconnect})',
      error: e,
      stackTrace: stack,
      name: 'SyncAutoTrigger',
    );
    return _ExitChannelResult.failed;
  }
}

Future<void> _runAutoSync({
  required FushiDatabase db,
  required String mediaIdentifier,
  required ScaffoldMessengerState? messenger,
  SyncReportCallback? onReport,
}) async {
  final String? bookKey = parseBookKeyOfMediaIdentifier(mediaIdentifier);
  if (bookKey == null || !_bookKeyPattern.hasMatch(mediaIdentifier)) return;
  if (!syncModuleGate.isOpen) return;
  if (!await _autoSyncGateOpen(db, SyncActivityKind.singleBook)) return;
  // BUG-1569③：整轮 sweep 进行中不再记账、等 sweep 收尾补跑——各通道直接排各自的
  // 资源（见 [_syncExitedBookChannel]），不等整轮结束。同一本书的重复退出按
  // （书, 通道）合并，不丢（见 [_exitChannelsInFlight]）。

  final SyncTaskHandle? task = _beginSyncActivity(
    const SyncActivity(SyncActivityKind.singleBook),
  );
  if (task == null) return;
  SyncOutcomeReason reason = SyncOutcomeReason.failed;
  int channelsRun = 0;
  bool merged = false;

  try {
    final repo = SyncRepository(db);
    final List<SyncChannel> channels = await autoSyncChannels(repo);
    if (channels.isEmpty) {
      reason = SyncOutcomeReason.autoDisabled;
      return;
    }
    final EpubBookRow? book = await db.getEpubBook(bookKey);
    if (book == null) {
      // 书没了（导入记录被删/清库）——本轮无对象可同步，与「跑完了」不是一回事。
      reason = SyncOutcomeReason.nothingToSync;
      return;
    }
    // 拿到书才有书名可显示；入口时只有 mediaIdentifier。
    task.setTitle(book.title);

    // option B 双通道：每条启用的通道（云备份 + 互联）各同步一次这本书。两条通道
    // 要的资源不同，**并发**排队：云通道在等 sweep 放掉云后端时，互联那份不陪着等。
    // BUG-1604：逐通道隔离异常——一条通道抛错只记它自己的账。
    // 这本书在某条通道上已有同步在飞：记一笔重跑交给它（还在排队的那一遍拿到锁时
    // 重读最新进度；已开跑的跑完再来一遍），本次不重复排队。认领与检查之间没有 await。
    final List<Future<_ExitChannelResult>> runs =
        <Future<_ExitChannelResult>>[];
    for (final SyncChannel channel in channels) {
      final String key = _exitChannelKey(bookKey, channel);
      if (!_exitChannelsInFlight.add(key)) {
        _exitChannelReruns[key] = onReport ?? _exitChannelReruns[key];
        continue;
      }
      runs.add(
        _syncExitedBookChannel(
          db: db,
          repo: repo,
          channel: channel,
          bookKey: bookKey,
          key: key,
          task: task,
          onReport: onReport,
        ),
      );
    }
    if (runs.isEmpty) {
      // 全部并进了在飞的那一轮：结局由它公布，本次不另报。
      merged = true;
      return;
    }
    final List<_ExitChannelResult> results = await Future.wait(runs);
    channelsRun = results
        .where((_ExitChannelResult r) => r == _ExitChannelResult.ran)
        .length;
    if (results.contains(_ExitChannelResult.failed)) {
      reason = SyncOutcomeReason.failed;
    } else if (results.contains(_ExitChannelResult.cancelled)) {
      reason = SyncOutcomeReason.cancelled;
    } else if (results.contains(_ExitChannelResult.peerOffline)) {
      reason = SyncOutcomeReason.peerOffline;
    } else if (channelsRun > 0) {
      reason = SyncOutcomeReason.completed;
    } else if (results.every(
      (_ExitChannelResult r) => r == _ExitChannelResult.disabled,
    )) {
      reason = SyncOutcomeReason.autoDisabled;
    } else if (results.every(
      (_ExitChannelResult r) => r == _ExitChannelResult.bookGone,
    )) {
      reason = SyncOutcomeReason.nothingToSync;
    } else {
      reason = SyncOutcomeReason.noChannels;
    }
  } catch (e) {
    developer.log(
      'Auto-sync failed for $mediaIdentifier',
      error: e,
      name: 'SyncAutoTrigger',
    );
  } finally {
    _endSyncActivity(
      task,
      merged
          ? null
          : SyncRunOutcome(
              kind: SyncActivityKind.singleBook,
              reason: reason,
              channelsRun: channelsRun,
              finishedAt: DateTime.now().millisecondsSinceEpoch,
            ),
    );
  }
}
