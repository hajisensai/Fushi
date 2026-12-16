/// 复习（SRS）同步的调度：什么时候、用哪个后端跑一轮同步 v2（`srsSync2Round`，
/// docs/specs/2026-10-25-srs-sync-v2-design.md）。每条已认证的同步通道就是一个存储位置（同步 + 媒体用途，
/// 设计 §6.5 的「已登录过的网盘账号直接复用」），布局 `fushi-srs/<profileUid>/v3/`（旧根 `v2/` 只剩围栏，见 srs_v1_fence.dart）。
///
/// 三个触发点，都只在复习模块开着时存在（由 `srs_app_runtime.dart` 装配）：
/// 1. 常规同步每条通道成功后（`syncChannelPostRunHook`，与常规同步同一把互斥锁、同一个
///    已认证后端，云盘与互联都算）；
/// 2. 进入复习 tab 时（组合见 `srsSyncOnTabEntry`）：经互联 host 的那一路有已知缺口（[hasHostLaneGap]）、且不在
///    选路 / 推送退避与 [kSrsSyncMinInterval] 节流期内，才补跑**这一路**（[syncHostLaneGap]：互联通道 + 本机目录）；
///    不经 host 的位置（云盘 / 文件夹）始终只节流拉（[pullDirectLocationsThrottled]）。自动同步关着 / 首次同步没确认
///    时退回节流全量 [syncThrottled]；
/// 3. 牌组列表「立即同步」/ AnkiConnect `sync` 动作（不节流）。
/// 2、3 除各条通道外还跑本机直接读写的目录（[SrsLocalDirectory]：本机作为互联 host 时
/// 客户端写进来的那块目录——host 自己不是任何一条通道的客户端）。
/// 4. 本机作为互联 host、已配对设备往 SRS 目录写了文件（[notifyLocalDirectoryWritten]，去抖
///    [kSrsHostWriteDebounce]）：只跑本机目录。host 自己经本机文件系统读写这块目录，不走互联，
///    所以它的同步不会再触发自己；客户端也不因 host 同步而被触发——没有循环。
///
/// 自动同步开关（[SrsSyncScheduler.isAutoSyncEnabled]，设置 › 同步「自动同步复习数据」，反馈 VNz9dsLeIy）
/// 只管不由用户直接发起的那几处：1（[autoSyncWithBackend]，互联快速通道同走它）、4（[notifyLocalDirectoryWritten]）与本机写入后的
/// 推送（[autoPush]，互联与云盘通道都推，反馈 O4MSorhpie）；app 侧互联快速通道也读它。关掉后只剩 2、3：用户点了「立即同步」，或自己进了复习页。
///
/// 目录身份拿不到（云盘账户还没认出来）时这一轮跳过该后端（报告 error =
/// [kSrsSyncDirectoryIdentityUnavailable]），不把同一个目录当成新目录起步 / 重发。
///
/// 每条通道 / 目录各跑一轮引擎，进度按目录记（[SrsSyncEngine.directoryKey]，身份见
/// `srs_directory_key.dart`）：同一份本机数据同时经云盘与互联同步，每个目录都收到全部批次。
///
/// 每轮成功拿到服务器时间后 `store.anchorTime(...)`（铁律 F 第一层校时）；后端拿不到
/// 服务器时间（报告 error = `server time unavailable`）时提示一次「当前同步后端不支持
/// 复习数据同步」；可信时间与墙钟偏差超过 10 分钟时提示一次「系统时间不准」。
/// 没配置任何同步后端时什么都不做。
///
/// 每个目录跑引擎之前先做 profile 关联（[SrsProfileLinker]，铁律 E）：profileUid 是每台设备
/// 本机随机生成的，不关联的话两台设备各写各的 `fushi-srs/<profileUid>/`，互联 / 云盘「同步成功」
/// 而复习数据从不互通。跑完再在本机写入者目录里发布 profile 说明文件（必须在引擎之后：引擎靠
/// 「本机写入者目录不见了」判断自己被当作退役设备清理过，先建目录会把这个信号盖掉）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, setEquals, visibleForTesting;
import 'package:fushi/src/diagnostics/previous_exit_log.dart';
import 'package:fushi/src/srs/srs_device_identity.dart';
import 'package:fushi/src/srs/srs_sync_progress.dart';
import 'package:fushi/src/sync/dropbox_sync_backend.dart';
import 'package:fushi/src/sync/obfuscating_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart' show SyncPeerUnreachableError;
import 'package:fushi/src/sync/sync_module_gate.dart'
    show SyncRunTicket, syncModuleGate;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/srs/srs_collection_binding.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/srs/sync2/srs_location_runner.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_location_wipe.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_engine/srs/sync2/srs_sync4_steps.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart';
import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:fushi_engine/srs/srs_profile_link.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsCore, SrsKernelOp;
import 'package:path/path.dart' as p;

/// 两次「进入复习 tab」触发之间的最小间隔。
const Duration kSrsSyncMinInterval = Duration(seconds: 60);

/// 本轮既没收到远端操作、也没发出本机段时，媒体对账最多隔多久仍跑一次（补上次没下载成的文件）。
/// 有新操作的一轮（新笔记引用了新媒体 / 别的设备传来了笔记）照常立刻对账。
const Duration kSrsMediaReconcileInterval = Duration(minutes: 30);

/// 发段之后那一遍完整媒体对账在一轮里最多占的时长：到点不再开始新的媒体项，剩下的下一轮接着传（这个位置不记成已对账，
/// 下一轮照样对账）。一轮在通道锁里串行：以前整份媒体（反馈 arw7eXO895 里 1.1 GB）一次传完才放开，期间新背的卡
/// 推不出去，手机端一直在传（BUG-5061）。
const Duration kSrsMediaRoundBudget = Duration(minutes: 2);

/// 同一个（候选没变的）profile 冲突隔多久再通知一次（[SrsSyncNotice.profileNotLinked]）。判定本身每一轮都重做、不复用：
/// 冲突会被另一边解决（对方采用了本机的 profile 之后，本机 uid 的目录里就有了对方），复用检出时的结论会把已经解决的
/// 冲突、连同检出那一刻的笔记数，留到很久以后再拿出来问用户。
const Duration kSrsProfileConflictRecheck = Duration(minutes: 30);

/// 可信时间与系统时钟的偏差超过它就提示一次。
const int kSrsClockSkewWarnMs = 10 * 60 * 1000;

/// 后端拿不到服务器时间时的错误串（v2 不依赖服务器时间同步，保留给只想校时的调用方识别）。
const String kSrsSyncServerTimeUnavailable = 'server time unavailable';

/// 后端所指同步目录的稳定身份暂时拿不到（例如云盘账户还没认出来）：这一轮不同步它。
const String kSrsSyncDirectoryIdentityUnavailable =
    'directory identity unavailable';

/// 本机的 SRS 副本此刻打不开（模块关着 / 还在打开 / 调度器已卸下）：这一轮没同步。
const String kSrsSyncStoreUnavailable = 'srs store unavailable';

/// 升级到同步 v2 后还没确认过首次同步（设计 §13 第 5 条：首次 v2 同步弹窗确认一次，说明「并入、不覆盖」）。
const String kSrsSyncAwaitingConfirm = 'srs first v2 sync not confirmed';

/// 用户在同步与历史页关掉了这个位置的复习同步：这一轮跳过它（不算成功，也不算失败）。
const String kSrsSyncLocationDisabled = 'srs sync location disabled';

/// 只说明「本机此刻不该同步」、与网络 / 对端无关的报告错误：推送不为它们退避。
const Set<String> kSrsSyncLocalStateErrors = <String>{
  kSrsSyncStoreUnavailable,
  kSrsSyncAwaitingConfirm,
  kSrsSyncLocationDisabled,
};

/// 复习同步一轮的活动面包屑名（[ActivityBreadcrumb]）。
const String kSrsSyncActivity = 'srs_sync';

/// 一条同步路径（一类后端，见 [SrsSyncScheduler.roundStatsFor] / [SrsSyncScheduler.folderRoundStats]）的
/// 轮次统计：排队数、在跑数、被合并的请求数、连续失败数与上次失败时刻。只用于诊断（面包屑 / 失败日志）。
/// 各路径各记一份：文件夹位置成功不会清掉云盘攒下的连续失败，面包屑里的排队数也只是这条路径自己的。
class SrsSyncRoundStats {
  int queued = 0;
  int running = 0;
  int coalesced = 0;
  int consecutiveFailures = 0;
  DateTime? lastFailureAt;

  /// 这串连续失败里最近一次记进诊断的失败原因；null = 这条路径此刻没有在失败。
  /// 诊断只在状态切换时记（成功→失败、失败原因变了、失败→恢复），同一原因每轮重复
  /// 失败不再逐轮刷（BUG-5262）。
  String? loggedFailure;

  String describe() =>
      'queued=$queued running=$running coalesced=$coalesced '
      'consecutiveFailures=$consecutiveFailures';
}

/// 已配对设备往本机 host 的 SRS 目录写入后，等这么久没有新写入再跑一次本机目录。
/// 一轮客户端同步会连写探针 / 批次 / cursor 几个文件，去抖把它们并成一次。
const Duration kSrsHostWriteDebounce = Duration(seconds: 3);

/// 一次 SRS 同步（测试注入假实现）。[directoryKey] 是 [backend] 所指同步目录的稳定身份；[locationKey] = 本机为
/// 这个位置记的密钥（调度器一律传进来，注入的实现与生产实现走同一条加密路径）。
typedef SrsSyncRunner =
    Future<SrsSync2Report> Function(
      SyncAssetStore backend,
      SrsDbStore store,
      String directoryKey, {
      SrsLocationKey? locationKey,
    });

/// [backend] 上同时在途的写 / 删上限（[SrsAssetLocationStore.maxConcurrentWrites]）：Dropbox 同一命名空间的并发写会
/// 互相锁冲突（429 `too_many_write_operations`），逐个写；其余后端不限，由一轮同步的并发上限决定。
int? srsMaxConcurrentWritesOf(SyncAssetStore backend) =>
    srsBackendIdentityOf(backend) is DropboxSyncBackend ? 1 : null;

/// [backend] 的身份（[SrsAssetLocationStore.backendIdentity]）：防扫盘混淆每次解析都新包一层、`ensureFolder` 原样
/// 透传给里层的单例后端，按里层认。一轮同步、发段前的媒体上传、完整媒体对账、后台旧根迁移各建各的位置实例，同一
/// 身份上建文件夹进程内单飞，才不会在 Google Drive 上并发建出同名的 `media/<前2>/`（PR #2768 审查）。
Object srsBackendIdentityOf(SyncAssetStore backend) =>
    backend is ObfuscatingSyncBackend ? backend.inner : backend;

/// [backend] 在引擎同步位置里的样子：身份按里层后端认、Dropbox 逐个写（见 [srsBackendIdentityOf] /
/// [srsMaxConcurrentWritesOf]）。
SrsLocationBackend srsLocationBackendOf(SyncAssetStore backend) =>
    SrsLocationBackend(
      backend,
      maxConcurrentWrites: srsMaxConcurrentWritesOf(backend),
      identity: srsBackendIdentityOf(backend),
    );

/// [backend] 上 `fushi-srs/<profileUid>/<folder>/` 的位置实例（见 [srsBackendIdentityOf]）。
SrsAssetLocationStore srsAssetLocation(
  SyncAssetStore backend,
  String profileUid, {
  String folder = kSrsSync2Folder,
}) => srsLocationBackendOf(backend).location(profileUid, folder: folder);

/// 生产实现：引擎的 [srsRunLocationRound]，带上本机设备信息（[srsPublishDeviceInfo]）。
Future<SrsSync2Report> srsDefaultSyncRunner(
  SyncAssetStore backend,
  SrsDbStore store,
  String directoryKey, {
  SrsLocationKey? locationKey,
  void Function(int done, int total)? onFetchProgress,
  void Function()? onUploadStart,
  Future<void> Function(String? keyHex)? beforeUpload,
  bool Function()? shouldStop,
  SrsSyncStepCallback? onStep,
}) => srsRunLocationRound(
  srsLocationBackendOf(backend),
  store,
  directoryKey,
  locationKey: locationKey,
  publishDeviceInfo: srsPublishDeviceInfo,
  onFetchProgress: onFetchProgress,
  onUploadStart: onUploadStart,
  beforeUpload: beforeUpload,
  shouldStop: shouldStop,
  onStep: onStep,
);

/// 本机直接读写的同步目录：本机作为互联 host 时，别的设备经互联写进来的就是这块目录，
/// 本机自己的复习数据也要在这里发布、从这里读别人的（它不是任何一条同步通道）。
class SrsLocalDirectory {
  const SrsLocalDirectory({required this.directoryKey, required this.store});

  final String directoryKey;
  final SyncAssetStore store;
}

/// 一轮媒体同步（测试注入假实现）。[cipher] = 位置开了加密时的媒体封装（调度器一律传进来）；[locationId] = 位置的
/// 稳定身份（[SrsSyncEngine.directoryKey] 同一身份）：位置上有什么读日志投影，不每轮列媒体目录。
typedef SrsMediaSyncRunner =
    Future<SrsMediaSyncReport> Function(
      SyncAssetStore backend,
      SrsDbStore store,
      Directory mediaRoot, {
      SrsMediaCipher? cipher,
      required String locationId,
      void Function(int done, int total)? onProgress,
      bool Function()? deferRemaining,
    });

/// 生产实现：引擎的 [srsRunLocationMedia]。
Future<SrsMediaSyncReport> srsDefaultMediaSyncRunner(
  SyncAssetStore backend,
  SrsDbStore store,
  Directory mediaRoot, {
  SrsMediaCipher? cipher,
  required String locationId,
  bool uploadOnly = false,
  void Function(int done, int total)? onProgress,
  bool Function()? deferRemaining,
}) => srsRunLocationMedia(
  srsLocationBackendOf(backend),
  store,
  mediaRoot,
  cipher: cipher,
  locationId: locationId,
  uploadOnly: uploadOnly,
  onProgress: onProgress,
  deferRemaining: deferRemaining,
);

/// 本机写入后推送失败时，同一条推送的诊断日志最多隔这么久记一次（[SrsSyncScheduler.autoPush]）：每次去抖 / 退避
/// 到点都会再推一次，host 长时间不在时不刷屏、也不至于完全看不到。稳定的跳过原因（模块关着、没配对、不在前台）只在
/// 原因变化时记一次。
const Duration kSrsAutoPushSkipLogInterval = Duration(minutes: 10);

/// [SrsSyncScheduler.autoPushSkipReason]：这组通道全部因对端离线
/// （[SyncPeerUnreachableError]）没推出去。
const String kSrsAutoPushPeerOffline =
    'peer offline (paired device unreachable)';

/// 「对所有已认证通道跑一次」的入口（生产：`runOnAuthenticatedSyncChannels`）。
/// 返回跑成功的通道数与抛错通道的异常。
typedef SrsChannelRunner =
    Future<({int ran, List<Object> errors})> Function(
      Future<void> Function(SyncAssetStore backend) body,
    );

/// 一轮同步报告里带回的错误（[SrsSyncReport.error]）：引擎没抛异常，但这个目录这轮没同步成。
class SrsSyncReportError implements Exception {
  const SrsSyncReportError(this.message, {this.locationDir});

  final String message;

  /// 出错那一轮的集合目录名（[SrsSync2Report.locationDir]）：恢复提示要写出位置上的真实路径。
  final String? locationDir;

  @override
  String toString() => message;
}

/// 「立即同步」的结果：[ran] = 同步成功的目录数，[errors] = 没同步成的目录各自的原因。
/// 两者都为空 = 没配置任何同步后端、本机也没开互联服务。
class SrsSyncNowResult {
  const SrsSyncNowResult({
    required this.ran,
    this.errors = const <Object>[],
    this.peersNotJoined = 0,
  });

  final int ran;
  final List<Object> errors;

  /// 跑成了、但那头的设备（互联 host）报告还没加入复习同步的位置数（BUG-4320，[SrsSync2Report.peerNotJoined]）：
  /// 本机的改动发出去了，对端既没并入也没发布它的数据，不能说「已同步」。
  final int peersNotJoined;

  bool get unconfigured => ran == 0 && errors.isEmpty;
}

/// 一个位置最近一轮的加密状态。
class SrsLocationCryptoState {
  const SrsLocationCryptoState({this.kdf, this.encrypted = false, this.error});

  /// 位置开了加密时它的参数（输入口令时用同一份盐派生）。
  final SrsKdf? kdf;

  /// 这一轮用密钥收发了。
  final bool encrypted;

  /// [kSrsLocationCryptoErrors] 之一，或 null。
  final String? error;
}

/// 位置的加密握手没过、这一轮不同步该位置的原因（同步与历史页按它提示用户）。
const Set<String> kSrsLocationCryptoErrors = <String>{
  kSrsSync2NeedsKey,
  kSrsSync2WrongKey,
  kSrsSync2EncryptionMissing,
  kSrsSync2BadKdf,
};

/// 文件夹位置一轮报告的分类（[classifySrsFolderReport]）。
///
/// - `stopped`：收手了（库要关 / 位置被关掉），不是这个位置的错，下一轮接着做；
/// - `locationError`：这个位置这一轮没同步成的原因（握手没过但不是口令类问题：`meta.json` 读不到 / 位置来自
///   更新版本 / 操作同步出错）；成功、收手或口令类问题（[kSrsLocationCryptoErrors]，由
///   [SrsSyncScheduler.locationCrypto] 显示）为 null。
typedef SrsFolderRoundOutcome = ({bool stopped, String? locationError});

/// 文件夹位置一轮报告的唯一分类：诊断里的连续失败与界面上的 [SrsSyncScheduler.folderErrors] 都按它，不各写一份。
/// 口令类问题（缺口令 / 口令不对 / 加密设置不见了）是用户还没处理的配置状态，每一轮都会原样再报，不算这一轮失败——
/// 否则没配口令的位置每轮都刷一条 roundFailed 诊断、连续失败数一直涨。
SrsFolderRoundOutcome classifySrsFolderReport(SrsFolderSyncReport r) {
  if (r.ops?.error == kSrsSync2Stopped) {
    return (stopped: true, locationError: null);
  }
  final String? error = (r.crypto?.needsUpgrade ?? false)
      ? kSrsSyncNeedsUpgrade
      : r.crypto?.error;
  return (
    stopped: false,
    locationError: error != null && !kSrsLocationCryptoErrors.contains(error)
        ? error
        : null,
  );
}

/// 只提示一次的通知类别。
/// 一个位置上没法自动关联的 profile（[SrsSyncNotice.profileNotLinked]）：目录里有多个有数据的同一 profile，或本机
/// 与对方都有用户笔记（见 srs_profile_link.dart [SrsProfileLinkChoose]）。由用户选采用哪一个。
class SrsProfileConflict {
  const SrsProfileConflict({
    required this.directoryKey,
    required this.localUid,
    required this.candidates,
    required this.localHasNotes,
    this.localNoteCount = 0,
  });

  /// 冲突所在的同步位置（[SrsSyncEngine.directoryKey] 同一身份）。
  final String directoryKey;

  /// 判定时本机 profile 的 uid：冲突只属于这个 profile（用户之后切了 profile，这个冲突就不再适用）。
  final String localUid;

  /// 可以采用的 profile（按 uid 排序）。
  final List<SrsRemoteProfile> candidates;

  /// 本机 profile 有用户笔记：选定后并入，而不是直接改用。
  final bool localHasNotes;

  /// 本机 profile 的用户笔记数：弹窗里与各候选报的笔记数并排给用户对比。
  final int localNoteCount;

  /// 「保持本机独立」按它记（本机 profile + 位置 + 候选）：同一位置出现了别的候选、或换了本机 profile 会再提示。
  String get ignoreKey => <String>[
    directoryKey,
    localUid,
    for (final SrsRemoteProfile c in candidates) c.uid,
  ].join('|');
}

/// [SrsSyncScheduler.adoptProfile] 按同步位置的现状重判之后，用户选的候选已经不再是冲突的一方（检出之后对方采用了
/// 本机的 profile、候选的目录清掉了、换了一批候选……）：什么都没动。[current] 是此刻仍成立的冲突（候选与笔记数都是
/// 现在的），冲突已经不成立时为 null。
class SrsProfileConflictStale implements Exception {
  const SrsProfileConflictStale(this.current);

  final SrsProfileConflict? current;

  @override
  String toString() =>
      'SrsProfileConflictStale: the chosen profile is no longer a conflict '
      'candidate at this sync location'
      '${current == null ? ' (conflict resolved)' : ''}';
}

enum SrsSyncNotice {
  /// 当前同步后端拿不到服务器时间，复习数据没法同步。
  backendUnsupported,

  /// 系统时间与可信时间偏差超过 10 分钟。
  clockSkew,

  /// 同步目录里有另一台设备的同一个 profile，但两边都有用户笔记，没法自动关联
  /// （详情见 [SrsSyncScheduler.profileConflict]；app 侧弹窗让用户处理，不走 toast）。
  profileNotLinked,

  /// 升级到同步 v2 后首次同步还没确认（[kSrsSyncAwaitingConfirm]），复习数据暂不同步。
  awaitingConfirm,

  /// 有同步位置只有协议 1 旧根 `v2/`（[kSrsLocationProtocol1Root]）：要在另一台装 3.3.0 的设备上同步一次把它升级（只有 3.3.0 会升级位置，3.0.x 与协议 1 预发布版不会），或换一个位置（本机库已封存，装回 3.x 打不开，交接 §第四波 G8-7c）。
  locationProtocol1,
}

class SrsSyncScheduler {
  SrsSyncScheduler({
    required Future<SrsDbStore?> Function() readStore,
    required SrsChannelRunner channels,
    required Future<String?> Function(SyncAssetStore backend) directoryKeyOf,
    required void Function() onDataChanged,
    required void Function(SrsSyncNotice notice) onNotice,
    Future<List<SrsLocalDirectory>> Function()? localDirectories,
    Future<List<SrsFolderLocation>> Function()? folderLocations,
    SrsProfileLinker? profileLinker,
    SrsProfileDepartures? departures,
    SrsSyncRunner? runner,
    Future<Directory?> Function()? readMediaRoot,
    SrsMediaSyncRunner mediaRunner = srsDefaultMediaSyncRunner,
    DateTime Function()? clock,
    Duration hostWriteDebounce = kSrsHostWriteDebounce,
    bool Function()? canRun,
    bool Function()? firstSyncConfirmed,
    void Function()? onLocalDirectoryPublished,
    SrsLocationKey? Function(String locationId)? locationKey,
    Future<void> Function(String locationId, SrsLocationKey key)?
    onEncryptionEnabled,
    Future<bool> Function()? autoSyncEnabled,
    bool Function(String locationId)? locationDisabled,
    Future<bool?> Function(SyncAssetStore backend)? peerJoined,
    Set<String> Function()? pendingForgets,
    Future<void> Function(String locationId)? onForgotten,
    bool Function(SyncAssetStore backend)? viaHost,
    // 先加入是有时限的一次性关联：固定时长（与改成按进度判之前的旧库迁移拉取预算同值）。
    Duration joinBudget = const Duration(minutes: 2),
  }) : _viaHost = viaHost,
       _profileLinker = profileLinker,
       _departures = departures,
       _peerJoined = peerJoined,
       _pendingForgets = pendingForgets,
       _onForgotten = onForgotten,
       _joinBudget = joinBudget,
       _locationDisabled = locationDisabled,
       _autoSyncEnabled = autoSyncEnabled,
       _locationKey = locationKey,
       _onEncryptionEnabled = onEncryptionEnabled,
       _onLocalDirectoryPublished = onLocalDirectoryPublished,
       _firstSyncConfirmed = firstSyncConfirmed ?? _alwaysRun,
       _canRun = canRun ?? _alwaysRun,
       _hostWriteDebounce = hostWriteDebounce,
       _readMediaRoot = readMediaRoot,
       _mediaRunner = mediaRunner,
       _readStore = readStore,
       _channels = channels,
       _directoryKeyOf = directoryKeyOf,
       _localDirectories = localDirectories,
       _folderLocations = folderLocations,
       _onDataChanged = onDataChanged,
       _onNotice = onNotice,
       _injectedRunner = runner,
       _clock = clock ?? DateTime.now;

  final Future<SrsDbStore?> Function() _readStore;
  final SrsChannelRunner _channels;
  final Future<String?> Function(SyncAssetStore backend) _directoryKeyOf;
  final SrsProfileLinker? _profileLinker;

  /// 删 Profile 之后给同步对端的离开通知（`srs_profile_departure.dart`）：每轮同步成功后在这个位置上投递本机
  /// 发件箱里的记录、读别的设备留下的通知。null = 不收发。
  final SrsProfileDepartures? _departures;
  final Duration _hostWriteDebounce;
  Timer? _hostWriteTimer;

  /// 坏文件只记一次日志（每轮都会再跳过同一个文件）。
  final Set<String> _loggedSkipped = <String>{};

  /// 清本机旧身份目录没做成的原因（[SrsSync2Report.formerSweepErrors]）记日志：不算这一轮失败，同一个原因只记一次
  /// （内核每个周期让看一次，持续性的故障每次都是同一句）。
  void _logFormerSweep(String key, SrsSync2Report report) {
    for (final String f in report.formerSweepErrors) {
      if (_loggedSkipped.add('former|$key|$f')) {
        ErrorLogService.instance.log(
          'SrsSyncScheduler.formerIdentitySweep',
          StateError(
            'SRS sync could not tidy a former identity directory in $key: $f',
          ),
          StackTrace.current,
        );
      }
    }
    // 清 v3.0.x 写入者目录没做成的（[SrsSync2Report.legacyWriterErrors]，BUG-5017）：同理不算失败、同一个原因只记一次。
    for (final String f in report.legacyWriterErrors) {
      if (_loggedSkipped.add('legacy|$key|$f')) {
        ErrorLogService.instance.log(
          'SrsSyncScheduler.legacyWriterSweep',
          StateError(
            'SRS sync could not remove a v3.0.x writer directory in $key: $f',
          ),
          StackTrace.current,
        );
      }
    }
  }

  final Future<List<SrsLocalDirectory>> Function()? _localDirectories;
  final Future<List<SrsFolderLocation>> Function()? _folderLocations;

  /// 移除了、内核还没忘掉的位置身份（偏好里的待忘清单，移除时与位置配置同一个事务写进去）；null = 没有这类位置。
  final Set<String> Function()? _pendingForgets;

  /// 内核已经忘掉这个位置：调用方把它从待忘清单里划掉。
  final Future<void> Function(String locationId)? _onForgotten;

  /// 每个文件夹位置最近一次的错误（同步与历史页显示；成功一轮即清掉）。
  final Map<String, Object> folderErrors = <String, Object>{};

  /// 位置那头自己也跑复习同步的设备（互联 host）此刻加入了没有（BUG-4320；见 srs_directory_key.dart
  /// `srsChannelPeerJoined`）；null = 不问（测试 / 没有这类后端）。
  final Future<bool?> Function(SyncAssetStore backend)? _peerJoined;

  final ValueNotifier<Set<String>> _peersNotJoined = ValueNotifier<Set<String>>(
    const <String>{},
  );

  /// 最近一轮里那头的设备报告「还没加入复习同步」的位置（directoryKey）。同步与历史页的摘要据此说「已配对设备还没
  /// 开启复习同步」，而不是按本机未上传条数说「所有改动都已同步」。那台设备报告已加入后即移除。
  ValueListenable<Set<String>> get peersNotJoined => _peersNotJoined;

  final ValueNotifier<Set<String>> _heritagePending =
      ValueNotifier<Set<String>>(const <String>{});

  /// 本机有、但因作者在本机**待确认**而不替传的承袭日志的作者（设备 ID，[SrsSync2Report.heritagePending]）：同步与
  /// 历史页据此提示「有旧设备的数据等你确认该设备后才会继续上传」。已拒绝的作者同样不替传，但不在这里——用户有意拒绝
  /// 的设备不该一直被催着去确认。这是本机库的事实、与位置无关，取最近一轮走到承袭上传那一步的结论；确认或拒绝之后
  /// 下一轮回包里没有它即消失。
  ValueListenable<Set<String>> get heritagePending => _heritagePending;

  /// 一轮的报告里有承袭上传的结论（[SrsSync2Report.heritagePending] 非 null）就更新 [heritagePending]。
  void _noteHeritagePending(SrsSync2Report? report) {
    final List<String>? pending = report?.heritagePending;
    if (pending == null) return;
    final Set<String> next = Set<String>.unmodifiable(pending.toSet());
    if (!setEquals(next, _heritagePending.value)) {
      _heritagePending.value = next;
    }
  }

  final void Function() _onDataChanged;
  final void Function(SrsSyncNotice notice) _onNotice;

  /// 测试注入的一轮；null = 生产实现（[srsDefaultSyncRunner]，带进度与收手检查）。
  final SrsSyncRunner? _injectedRunner;

  Future<SrsSync2Report> _runner(
    SyncAssetStore backend,
    SrsDbStore store,
    String directoryKey, {
    SrsLocationKey? locationKey,
  }) =>
      _injectedRunner?.call(
        backend,
        store,
        directoryKey,
        locationKey: locationKey,
      ) ??
      srsDefaultSyncRunner(
        backend,
        store,
        directoryKey,
        locationKey: locationKey,
        onFetchProgress: _reportFetchProgress,
        onUploadStart: _reportUploadStart,
        beforeUpload: (String? keyHex) =>
            _mediaBeforeUpload(backend, store, directoryKey, keyHex),
        // 每批之后看一次：位置被关 / 调度器卸下，或这一轮用的副本开始作废（换配置 / 重开，见 [_syncWithBackend]）。
        shouldStop: () => _locationStopped(directoryKey) || store.isWindingDown,
        onStep: _step,
      );

  /// 一轮的阶段进度（云盘 / 互联 / 文件夹位置三条路径共用）：拉段 + 收段按段数报、开始发件报一次、开始传媒体报一次。
  static void _reportFetchProgress(int done, int total) =>
      srsSyncProgress.value = SrsSyncProgress(
        stage: SrsSyncStage.downloading,
        done: done,
        total: total,
      );

  static void _reportUploadStart() => srsSyncProgress.value =
      const SrsSyncProgress(stage: SrsSyncStage.uploading);

  static void _reportMediaStart() =>
      srsSyncProgress.value = const SrsSyncProgress(stage: SrsSyncStage.media);

  /// 媒体阶段按项报进度（BUG-5061：以前只报一个「同步卡片媒体」，积压上千个文件时看不出在不在动）。
  static void _reportMediaProgress(int done, int total) =>
      srsSyncProgress.value = SrsSyncProgress(
        stage: SrsSyncStage.media,
        done: done,
        total: total,
      );

  /// 对账中途本机文件没了而没传的（[SrsMediaSyncReport.vanished]）记一条诊断：整轮照常做完，这里只留个痕迹。
  static void _noteMediaVanished(String source, SrsMediaSyncReport? media) {
    if (media == null || media.vanished.isEmpty) return;
    final List<String> names = media.vanished.toList()..sort();
    ErrorLogService.instance.logDiagnostic(
      source,
      'local media vanished during sync (${names.length}): '
      '${names.take(5).join(', ')}',
    );
  }

  /// 当前这一轮的细分步骤写进活动面包屑（[_trackRound] 装上、跑完卸下）：进程死在一轮里时，下次启动报
  /// 「上次进程在 srs_sync 进行中没了」带上死在哪一步、那一刻的内存（反馈 i8qNDs_V_D：大库上卡在「开始」
  /// 4.5 分钟后被系统杀，原本只知道阶段名）。
  void _step(String step) => _stepSink?.call(step);
  void Function(String step)? _stepSink;

  /// 发段之前先把本机的媒体传上去（设计 §6.1 写入纪律 3，审查 S-10）：本机新加 / 改过的媒体的绑定随这一轮的段
  /// 发出，读到这些段的设备马上就能拿到内容。只在本机内容可能变了（内容指纹与本位置上次对账时不同）或本位置还没
  /// 对账过时跑；失败只记日志，不影响复习数据本身的同步。最多占 [kSrsMediaBeforeUploadBudget]：积压的媒体不挡
  /// 复习记录段（BUG-5061），剩下的由发段之后的完整对账（[kSrsMediaRoundBudget]）与之后的轮次接着传。
  Future<void> _mediaBeforeUpload(
    SyncAssetStore backend,
    SrsDbStore store,
    String key,
    String? keyHex,
  ) async {
    final Future<Directory?> Function()? readMediaRoot = _readMediaRoot;
    if (readMediaRoot == null || _locationStopped(key)) return;
    if (_mediaReconciledAt[key] != null &&
        _mediaReconciledContent[key] == store.contentFingerprint) {
      return;
    }
    try {
      final Directory? root = await readMediaRoot();
      if (root == null) return;
      _reportMediaStart();
      final SrsMediaSyncReport media = await srsDefaultMediaSyncRunner(
        backend,
        store,
        root,
        cipher: keyHex == null ? null : SrsMediaCipher(store, keyHex),
        locationId: key,
        uploadOnly: true,
        onProgress: _reportMediaProgress,
        deferRemaining: srsMediaDeadline(
          kSrsMediaBeforeUploadBudget,
          shouldStop: () => _locationStopped(key) || store.isWindingDown,
        ),
      );
      _noteMediaVanished('SrsSyncScheduler.mediaBeforeUpload', media);
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'SrsSyncScheduler.mediaBeforeUpload',
        e,
        stack,
      );
    }
  }

  final Future<Directory?> Function()? _readMediaRoot;
  final SrsMediaSyncRunner _mediaRunner;
  final DateTime Function() _clock;

  final Set<SrsSyncNotice> _noticed = <SrsSyncNotice>{};
  DateTime? _lastThrottledAt;

  /// [pullDirectLocationsThrottled] 上次开跑的时刻。
  DateTime? _lastDirectPullAt;

  /// [syncHostLaneGap] 上次开跑的时刻（[hostLaneGapThrottled]）。
  DateTime? _lastHostLaneGapAt;

  /// [backend] 是不是经互联 host 的那一路（app 侧 = `InterconnectSyncBackend`；null = 没有这一路，测试装配）。
  final bool Function(SyncAssetStore backend)? _viaHost;

  /// 经互联 host 那一路（互联通道，及本机作为 host 时的本机目录）一轮没同步成就加一（[_noteRoundFailure] /
  /// [syncLocalDirectories]），含推送、长轮询、常规同步后置步骤触发的轮次。云盘 / 文件夹位置的失败不算：它们由进
  /// tab 的节流拉取自己重试，不该因为一条坏掉的云盘通道让每次进 tab 都去打 host。
  int _hostFailureSeq = 0;

  /// 最近一次完整一轮（[_syncAll]）里经 host 那一路全部同步成时的 [_hostFailureSeq]；null = 本进程还没有这样的一轮。
  int? _hostCleanAt;

  /// 经互联 host 那一路此刻有没有已知缺口（进复习 tab 据此决定要不要跑全部通道，见文件头第 2 条）：本进程还没完整
  /// 成功地跑过一轮，或那之后这一路有一轮没同步成。本机还没推出去的改动由 app 侧的推送（[SrsLocalPush.pending] /
  /// 失败退避）另算；host 上的新数据由长轮询（srs_interconnect_watch.dart）即时同步，不算缺口。
  bool get hasHostLaneGap => _hostCleanAt != _hostFailureSeq;

  /// 经 host 那一路记一个缺口：这一刻之前开跑的轮次都不能再记成「补上了」，之后开跑、且整轮没失败的那一轮才算。
  /// app 侧在这些时候调：互联通道在认证阶段就抛了错（`restoreAuth`，轮次本身没跑到）、复习长轮询失败或 host 不支持
  /// （没有变更通知可依赖）、长轮询第一次拿到基线令牌（拿基线之前 host 上写入的数据令牌看不出，须由基线之后开跑的
  /// 一轮补上）。
  void markHostLaneGap() => _hostFailureSeq++;

  /// [syncHostLaneGap] 距上次开跑不足 [kSrsSyncMinInterval]：进 tab 补缺口的频率不超过改动前的节流全量（host 持续
  /// 报错 / 长轮询一直被切断时，缺口补不上，不能变成每次进 tab 都打 host）。
  bool get hostLaneGapThrottled {
    final DateTime? last = _lastHostLaneGapAt;
    return last != null && _clock().difference(last) < kSrsSyncMinInterval;
  }

  /// 最近一次检出的 profile 冲突（[SrsSyncNotice.profileNotLinked]）；app 侧据此弹窗。
  SrsProfileConflict? profileConflict;

  /// 各（位置, 本机 profile uid）最近一次 profile 关联判定（键见 [_linkKey]）。只有「已关联上」（本机 uid 目录里已有
  /// 别的设备，`conflict == null`）永久复用——它不会因为再列一遍目录而改变。冲突**不复用**：另一边解决冲突（采用了本机
  /// 的 profile）之后它就不成立了，每轮都重判；这里记的冲突只用来决定要不要再通知（`at` = 上次通知的时刻，见
  /// [kSrsProfileConflictRecheck]）。键里必须带 uid：调度器跨 profile 切换常驻，只按位置记会让切过去的 profile 永远
  /// 跳过关联。
  final Map<String, ({DateTime at, SrsProfileConflict? conflict})>
  _linkDecided = <String, ({DateTime at, SrsProfileConflict? conflict})>{};

  /// 各位置最近一次媒体对账成功的时刻（见 [kSrsMediaReconcileInterval]）。
  final Map<String, DateTime> _mediaReconciledAt = <String, DateTime>{};

  /// 各位置最近一次媒体对账开跑时本机内容指纹（[SrsDbStore.contentFingerprint]）。
  final Map<String, String> _mediaReconciledContent = <String, String>{};
  bool _disposed = false;

  /// 底层库此刻能不能用（app 侧 = 库已打开）。关库（备份恢复 / 数据根迁移 / 退出）
  /// 期间为 false：新一轮不开、在跑的一轮在下一个检查点收手；重开后自动恢复。
  final bool Function() _canRun;

  static bool _alwaysRun() => true;

  /// 自动同步开关（null = 恒开）。见文件头。
  final Future<bool> Function()? _autoSyncEnabled;

  /// 用户关掉了复习同步的位置（按位置身份；null = 都开着）。每轮开头现读；在跑的一轮与这个位置的后台迁移在下一个
  /// 检查点也看它（[_locationStopped]），关掉之后马上收手，不等卡住的那一轮自己跑完。
  final bool Function(String locationId)? _locationDisabled;

  bool _isLocationDisabled(String locationId) =>
      _locationDisabled?.call(locationId) ?? false;

  /// [locationId] 上在跑的一轮 / 后台迁移此刻该收手：调度器卸下 / 库关着，或用户关掉了这个位置。
  bool _locationStopped(String locationId) =>
      _halted || _isLocationDisabled(locationId);

  /// 复习数据的自动同步此刻是否开着（每次触发时现读，改设置立即生效）。
  Future<bool> isAutoSyncEnabled() async =>
      await _autoSyncEnabled?.call() ?? true;

  /// 首次 v2 同步是否已确认（没确认前一轮也不跑，见 [kSrsSyncAwaitingConfirm]）。
  final bool Function() _firstSyncConfirmed;

  /// 先加入已有集合（[joinExistingCollection]）最多等多久。
  final Duration _joinBudget;

  /// 正在做的 [joinExistingCollection]（几个入口同时撞上只跑一遍）。
  Future<SrsCollectionJoin>? _joining;

  /// 本机目录（本机作为互联 host 时）的一轮传上了新段：app 据此唤醒已配对设备的长轮询。
  final void Function()? _onLocalDirectoryPublished;

  /// 每个位置的本机密钥（设计 §9：每个位置一个可选的端到端加密开关；见 srs_location_crypto.dart）。
  final SrsLocationKey? Function(String locationId)? _locationKey;

  /// 本机刚开的加密已写进位置的 `meta.json`：调用方把密钥标成已生效。
  final Future<void> Function(String locationId, SrsLocationKey key)?
  _onEncryptionEnabled;

  /// 各位置最近一轮看到的加密状态（同步与历史页显示「已加密 / 需要口令 / 口令不对」）。
  final Map<String, SrsLocationCryptoState> locationCrypto =
      <String, SrsLocationCryptoState>{};

  /// 记下一轮的加密结论；本机刚开的加密生效了就交给调用方保存。
  Future<void> _noteCrypto(String locationId, SrsSync2Report? r) async {
    if (r == null) return;
    locationCrypto[locationId] = SrsLocationCryptoState(
      kdf: r.kdf,
      encrypted: r.encrypted,
      error: kSrsLocationCryptoErrors.contains(r.error) ? r.error : null,
    );
    final SrsLocationKey? k = _locationKey?.call(locationId);
    if (r.encryptionEnabled && k != null) {
      await _onEncryptionEnabled?.call(locationId, k.enabled());
    }
  }

  /// 媒体对账在 [locationId] 上有内容对象用这把密钥解不开（第一块就认证不过：密钥证明不了是对的，见
  /// srs_media_sync.dart [SrsMediaSyncReport.undecryptable]）：按口令不对提示（[kSrsSync2WrongKey]，与握手报的同一条
  /// 提示）。这些对象不记可疑、持有者也不覆盖重传——修不好的是密钥，不是对象。
  void _noteMediaKey(String locationId, SrsMediaSyncReport? media) {
    if (media == null || media.undecryptable.isEmpty) return;
    final SrsLocationCryptoState? was = locationCrypto[locationId];
    locationCrypto[locationId] = SrsLocationCryptoState(
      kdf: was?.kdf,
      encrypted: was?.encrypted ?? true,
      error: kSrsSync2WrongKey,
    );
  }

  /// 调度器已卸下，或库正关着：这一轮不该开始 / 不该继续。
  bool get _halted => _disposed || !_canRun();

  /// 已经提示过的通知（测试读）。
  Set<SrsSyncNotice> get noticed => Set<SrsSyncNotice>.unmodifiable(_noticed);

  void dispose() {
    _disposed = true;
    _hostWriteTimer?.cancel();
    _hostWriteTimer = null;
  }

  /// 关库前调用：撤掉待触发的本机目录同步，等在跑（及已排队）的一轮结束。
  ///
  /// 调用方先让 [canRun] 变 false（app 侧先把库标成未初始化），排队中的轮次一进来就
  /// 收手；在跑的一轮在下一个检查点收手，并且它此刻还持着 store 独占区——关库若不等
  /// 它，就会在半截同步上把连接关掉（反馈 OMWOurRQKb 日志：`SrsDbStore._loadLocal`
  /// 「connection was closed」）。
  Future<void> quiesce() async {
    _hostWriteTimer?.cancel();
    _hostWriteTimer = null;
    await _tail;
  }

  /// 等排队的轮次都停下来。
  @visibleForTesting
  Future<void> settle() async {
    do {
      await _tail;
      await Future<void>.delayed(Duration.zero);
    } while (_queuedRounds.isNotEmpty ||
        _queuedFolderRound != null ||
        _roundStats.values.any((SrsSyncRoundStats s) => s.running > 0));
  }

  /// 已配对设备往本机 host 的 SRS 目录写了文件：去抖后只跑本机目录（见文件头第 4 条）。自动同步关着时
  /// 不跑（开关在到点时读）。
  void notifyLocalDirectoryWritten() {
    if (_disposed || _localDirectories == null) return;
    _hostWriteTimer?.cancel();
    _hostWriteTimer = Timer(_hostWriteDebounce, () {
      _hostWriteTimer = null;
      unawaited(_syncLocalDirectoriesIfAuto());
    });
  }

  Future<void> _syncLocalDirectoriesIfAuto() async {
    if (!await isAutoSyncEnabled()) return;
    await syncLocalDirectories();
  }

  /// 自动触发的一轮（常规同步一条通道跑完后的复习步骤，文件头第 1 条；互联快速通道看到 host 有新数据）：
  /// 自动同步关着时不跑，返回 null。
  Future<SrsSync2Report?> autoSyncWithBackend(SyncAssetStore backend) async {
    if (!await isAutoSyncEnabled()) return null;
    return syncWithBackend(backend);
  }

  /// 本机写了复习数据后的推送（[SrsLocalPush] 去抖 / 攒批到点、离开复习页、进后台时调；反馈 O4MSorhpie）：对
  /// [channels] 给出的那组已认证通道各跑一轮（与「立即同步」/ 进复习 tab 同一个通道抽象 [SrsChannelRunner]，生产是
  /// `runOnAuthenticatedSyncChannels`，自带常规同步的互斥锁与逐条通道的认证），[localDirectories] 为真时再跑本机目录
  /// （本机作为 host 时唤醒连它的设备；只读写本机文件系统、不碰共享后端，放在通道锁外）。
  ///
  /// app 侧按通道分成两条推送（互联 / 云盘，见 `srs_app_runtime.dart`），各自一个 [SrsLocalPush]：两条各自退避，
  /// host 不可达时互联那条退避，不拖住云盘那条。[lane] 是这条推送的名字（限流日志与 [autoPushSkipReason] 用）。
  ///
  /// 不推（返回 true，不算失败、不触发退避）的情形：自动同步关着；「同步与备份 + 互联」模块关着（[syncModuleGate]，
  /// 与常规同步同一道门）；[ready] 说此刻不该联网（app 在后台且不是进后台时的那一次、首次同步还没确认、库关着）；这组里
  /// 没有已认证的通道（没配对 / 没登录 / 通道关着）。这些与推送失败（host 不可达等）都记进 [autoPushSkipReason]，并记
  /// 一条诊断日志（稳定原因只在变化时记，失败按 [kSrsAutoPushSkipLogInterval] 限流）；本机改动仍在本机日志里，
  /// 同步与历史页照常显示「还有 N 条改动没上传」。
  ///
  /// 返回这组通道是否都推成（本机状态类原因 [kSrsSyncLocalStateErrors] 不算失败）：[SrsLocalPush] 据此做失败退避。
  /// 通道抛的错由 [channels] 收集（生产实现已逐条记日志），算失败。
  Future<bool> autoPush(
    SrsChannelRunner channels, {
    required String lane,
    Future<bool> Function()? ready,
    bool localDirectories = false,
  }) async {
    if (!await isAutoSyncEnabled()) return true;
    final SyncRunTicket? ticket = syncModuleGate.enter();
    if (ticket == null) {
      _noteAutoPushSkipped(lane, 'sync module off', steady: true);
      return true;
    }
    try {
      bool ok = true;
      if (ready != null && !await ready()) {
        _noteAutoPushSkipped(
          lane,
          'not ready (app in background / first sync unconfirmed / store closed)',
          steady: true,
        );
      } else {
        final List<String> failed = <String>[];
        final ({int ran, List<Object> errors}) r = await channels((
          SyncAssetStore backend,
        ) async {
          // 安全检查点（[SyncCancellation]）：上一条通道的一轮已落地、这一条还没开始。
          if (ticket.isCancelled) return;
          final String? error = (await syncWithBackend(backend)).error;
          if (error != null && !kSrsSyncLocalStateErrors.contains(error)) {
            failed.add('${_backendLabel(backend)}: $error');
          }
        });
        failed.addAll(r.errors.map((Object e) => '$e'));
        ok = failed.isEmpty;
        if (!ok &&
            failed.length == r.errors.length &&
            r.errors.every((Object e) => e is SyncPeerUnreachableError)) {
          // BUG-5262：对端离线是稳定状态（不是每次细节都不同的推送失败），只在状态
          // 变化时记一次；推送照样算没推成，[SrsLocalPush] 照常退避。
          _noteAutoPushSkipped(lane, kSrsAutoPushPeerOffline, steady: true);
        } else if (!ok) {
          _noteAutoPushSkipped(lane, 'push failed: ${failed.join('; ')}');
        } else if (ticket.isCancelled) {
          // 途中关了模块：后面的通道没跑（通道运行器照样把它们算进 ran），不能说成推成了。
          _noteAutoPushSkipped(lane, 'sync module off', steady: true);
        } else if (r.ran == 0) {
          _noteAutoPushSkipped(
            lane,
            'no authenticated channel (not paired / not signed in / channel off)',
            steady: true,
          );
        } else {
          _autoPushSkips.remove(lane);
        }
      }
      if (localDirectories && !ticket.isCancelled) {
        await syncLocalDirectories();
      }
      return ok;
    } finally {
      ticket.leave();
    }
  }

  /// 各条推送最近一次没推出去的原因（推成即清掉）；见 [autoPush]。
  final Map<String, String> _autoPushSkips = <String, String>{};

  /// 各条推送上次记失败日志的时刻（限流，见 [kSrsAutoPushSkipLogInterval]）。
  final Map<String, DateTime> _autoPushFailureLoggedAt = <String, DateTime>{};

  /// [lane] 这条推送最近一次没推出去的原因；null = 上次推成了（或还没推过）。
  String? autoPushSkipReason(String lane) => _autoPushSkips[lane];

  /// [steady]：稳定的跳过原因（模块关着 / 不该联网 / 没有已认证通道），与上次相同就不再记日志；否则是推送失败，
  /// 失败细节（地址、错误文本）每次可能不同，按条推送限流。
  void _noteAutoPushSkipped(String lane, String reason, {bool steady = false}) {
    final String? previous = _autoPushSkips[lane];
    _autoPushSkips[lane] = reason;
    if (steady) {
      if (previous == reason) return;
    } else {
      final DateTime now = _clock();
      final DateTime? last = _autoPushFailureLoggedAt[lane];
      if (last != null && now.difference(last) < kSrsAutoPushSkipLogInterval) {
        return;
      }
      _autoPushFailureLoggedAt[lane] = now;
    }
    ErrorLogService.instance.logDiagnostic(
      'SrsSyncScheduler.autoPushSkipped',
      'lane=$lane $reason',
    );
  }

  /// 串行化：通道后置步骤（常规同步互斥锁里）、进复习 tab、「立即同步」、本机 host 目录可能同时触发，
  /// 而它们改的是同一份本机同步状态（同一个 SrsDbStore），一次只跑一个目录。
  Future<void> _tail = Future<void>.value();

  Future<T> _serially<T>(Future<T> Function() body) {
    final Future<T> run = _tail.then((_) async {
      if (_halted) return body();
      srsSyncProgress.value = const SrsSyncProgress();
      try {
        return await body();
      } finally {
        srsSyncProgress.value = null;
      }
    });
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// 用一个已认证后端跑一轮（常规同步的通道后置步骤直接调它）。store 打不开（或调度器已卸下）
  /// 时这一轮没跑，报告带 [kSrsSyncStoreUnavailable]——「立即同步」据此如实报未同步，不算成功。
  /// [directoryKey] 缺省时按后端算（[directoryKeyOf]）。
  ///
  /// **排队中的同一请求合并**（反馈 XDV7Mzc2gw / kB2ltk0u9F / U37Aku3oeL）：本机推送（每答一张
  /// 卡去抖 5 s 触发一次）、长轮询、进复习 tab、后置步骤都走这里；host 时断时续时每轮要先花
  /// 数秒逐个探测死地址再失败，旧实现把每次触发都追加进 [_serially] 的 FIFO，队列越排越长、
  /// 同一个后端在一轮长同步之后被连续重放。同一后端 + 同一 [directoryKey] 已有一轮**排着
  /// 还没开跑**时直接复用它的 future：那一轮开跑时会看到此刻之前的全部本机改动，合并不丢数据。
  /// 已经开跑的不复用（它可能已经过了取发件箱那一步）。
  Future<SrsSync2Report> syncWithBackend(
    SyncAssetStore backend, {
    String? directoryKey,
  }) {
    final (SyncAssetStore, String?) requestKey = (backend, directoryKey);
    final String label = _backendLabel(backend);
    final SrsSyncRoundStats stats = _statsOf(label);
    final Future<SrsSync2Report>? queued = _queuedRounds[requestKey];
    if (queued != null) {
      stats.coalesced++;
      return queued;
    }
    stats.queued++;
    late final Future<SrsSync2Report> round;
    round = _serially(() {
      if (identical(_queuedRounds[requestKey], round)) {
        _queuedRounds.remove(requestKey);
      }
      stats.queued--;
      return _trackRound(
        label,
        stats,
        () => _syncWithBackend(backend, directoryKey),
        errorOf: (SrsSync2Report r) => r.error,
        countedOf: (SrsSync2Report r) =>
            !kSrsSyncLocalStateErrors.contains(r.error) &&
            r.error != kSrsSync2Stopped,
        hostLane: _viaHost?.call(backend) ?? false,
      );
    });
    _queuedRounds[requestKey] = round;
    return round;
  }

  /// 排着还没开跑的 [syncWithBackend] 轮次（见其合并说明）。
  final Map<(SyncAssetStore, String?), Future<SrsSync2Report>> _queuedRounds =
      <(SyncAssetStore, String?), Future<SrsSync2Report>>{};

  /// 轮次统计（诊断用），按同步路径分开记：云盘 / 互联按后端类型，文件夹位置一份（[kSrsFolderRoundLabel]）。
  final Map<String, SrsSyncRoundStats> _roundStats =
      <String, SrsSyncRoundStats>{};

  SrsSyncRoundStats _statsOf(String label) =>
      _roundStats.putIfAbsent(label, SrsSyncRoundStats.new);

  static String _backendLabel(SyncAssetStore backend) =>
      backend.runtimeType.toString();

  /// [backend] 这类后端的轮次统计。
  @visibleForTesting
  SrsSyncRoundStats roundStatsFor(SyncAssetStore backend) =>
      _statsOf(_backendLabel(backend));

  /// 文件夹位置的轮次统计。
  @visibleForTesting
  SrsSyncRoundStats get folderRoundStats => _statsOf(kSrsFolderRoundLabel);

  /// 文件夹位置那条路径在面包屑 / 诊断里的后端名。
  static const String kSrsFolderRoundLabel = 'folder';

  /// 一轮的取证：开跑时**同步**写活动面包屑（后端、排队数、连续失败数、RSS），阶段变化时
  /// 覆写，跑完删掉——进程死在同步里（三次小米闪退都在补传积压期间、Dart 零日志），下次
  /// 启动 [PreviousExitLog] 会报「上次进程在 srs_sync 进行中没了」+ 当时的阶段与内存。
  /// 失败时把队列 / 失败计数 / 内存写进诊断段，随反馈上传。
  ///
  /// [stats] 是这条路径自己的统计；[errorOf] 从这一轮的结果里取错误（null = 成功），用来记连续失败。
  /// [countedOf] 为 false 的一轮（收手、本机状态没就绪、位置被关掉）既不算失败也不算成功：连续失败数原样不动。
  Future<T> _trackRound<T>(
    String backendLabel,
    SrsSyncRoundStats stats,
    Future<T> Function() body, {
    required String? Function(T result) errorOf,
    bool Function(T result)? countedOf,
    bool hostLane = false,
  }) async {
    stats.running++;
    String describe(String stage) =>
        'stage=$stage backend=$backendLabel ${stats.describe()} '
        '${_memoryDescription()}';
    SrsSyncStage? lastStage;
    void onProgress() {
      final SrsSyncStage? stage = srsSyncProgress.value?.stage;
      if (stage == null || stage == lastStage) return;
      lastStage = stage;
      ActivityBreadcrumb.mark(kSrsSyncActivity, describe(stage.name));
    }

    ActivityBreadcrumb.mark(kSrsSyncActivity, describe('start'));
    _stepSink = (String step) => ActivityBreadcrumb.mark(
      kSrsSyncActivity,
      describe('${lastStage?.name ?? 'start'}:$step'),
    );
    srsSyncProgress.addListener(onProgress);
    try {
      final T result = await body();
      final String? error = errorOf(result);
      if (!(countedOf?.call(result) ?? true)) {
        // 不计：见上。
      } else if (error == null) {
        _noteRoundRecovered(backendLabel, stats);
        srsSyncRoundsSucceeded.value++;
      } else {
        _noteRoundFailure(
          stats,
          describe,
          'report error: $error',
          hostLane: hostLane,
        );
      }
      return result;
    } catch (e) {
      _noteRoundFailure(stats, describe, e, hostLane: hostLane);
      rethrow;
    } finally {
      srsSyncProgress.removeListener(onProgress);
      _stepSink = null;
      stats.running--;
      ActivityBreadcrumb.clear(kSrsSyncActivity);
    }
  }

  void _noteRoundFailure(
    SrsSyncRoundStats stats,
    String Function(String) describe,
    Object error, {
    bool hostLane = false,
  }) {
    if (hostLane) _hostFailureSeq++;
    final DateTime now = _clock();
    final DateTime? previous = stats.lastFailureAt;
    stats
      ..consecutiveFailures += 1
      ..lastFailureAt = now;
    // BUG-5262（反馈 w8sFMyflft）：只在状态切换时记——这条路径刚开始失败，或失败
    // 原因变了。对端离线时每次推送都会以同一原因失败，逐轮记一条只是把随反馈上传的
    // 日志刷满；连续失败数照常累计，恢复时由 [_noteRoundRecovered] 一并报出。
    final String signature = '$error';
    if (stats.loggedFailure == signature) return;
    stats.loggedFailure = signature;
    ErrorLogService.instance.logDiagnostic(
      'SrsSyncScheduler.roundFailed',
      '${describe('failed')} previousFailureAt=${previous?.toIso8601String()}: '
          '$error',
    );
  }

  /// 一轮成功：清连续失败；此前在失败（记过 roundFailed）就记一条恢复，与失败那条
  /// 成对，日志里看得出这段失败持续了多少轮、到何时为止。
  void _noteRoundRecovered(String backendLabel, SrsSyncRoundStats stats) {
    final int failures = stats.consecutiveFailures;
    final bool wasFailing = stats.loggedFailure != null;
    stats
      ..consecutiveFailures = 0
      ..loggedFailure = null;
    if (!wasFailing) return;
    ErrorLogService.instance.logDiagnostic(
      'SrsSyncScheduler.roundRecovered',
      'backend=$backendLabel after consecutiveFailures=$failures '
          'lastFailureAt=${stats.lastFailureAt?.toIso8601String()}',
    );
  }

  /// 在 [store] 上跑一轮 [_runner]。副本途中被作废（[SrsDbStore.retire]，作废已发起时在检查点收手）按收手交回
  /// （[kSrsSync2Stopped]）：已提交的片留在库里，下一轮从断点续；收段会话由作废那一刻放掉（内核回到空闲）。
  /// 跑完时副本已开始作废也按收手交回：之后的发布 / 校时 / 媒体对账都写这份副本，交给新副本那一轮去做。
  /// 作废的不是这份副本（别的错误）照常抛出。
  Future<SrsSync2Report> _runRoundOn(
    SyncAssetStore backend,
    SrsDbStore store,
    String directoryKey, {
    SrsLocationKey? locationKey,
  }) async {
    final SrsSync2Report report;
    try {
      report = await _runner(
        backend,
        store,
        directoryKey,
        locationKey: locationKey,
      );
    } on SrsStoreRetiredError catch (e) {
      if (!identical(e.store, store)) rethrow;
      return SrsSync2Report()..error = kSrsSync2Stopped;
    }
    if (store.isWindingDown && report.error == null) {
      report.error = kSrsSync2Stopped;
    }
    _noteHeritagePending(report);
    return report;
  }

  static String _memoryDescription() =>
      'rss=${ProcessInfo.currentRss >> 20}MB maxRss=${ProcessInfo.maxRss >> 20}MB';

  /// [replaced]：上一轮用的、途中被作废的副本（[_runRoundOn] 换副本重排时给）；读到的还是它就不再跑。
  Future<SrsSync2Report> _syncWithBackend(
    SyncAssetStore backend,
    String? directoryKey, {
    SrsDbStore? replaced,
  }) async {
    if (_halted) return SrsSync2Report()..error = kSrsSyncStoreUnavailable;
    if (!_firstSyncConfirmed()) {
      _noticeOnce(SrsSyncNotice.awaitingConfirm);
      return SrsSync2Report()..error = kSrsSyncAwaitingConfirm;
    }
    _step('store');
    SrsDbStore? store = await _readStore();
    if (store == null ||
        _halted ||
        identical(store, replaced) ||
        store.isWindingDown) {
      return SrsSync2Report()..error = kSrsSyncStoreUnavailable;
    }
    await _forgetPendingIn(store);
    _step('directoryKey');
    final String? key = directoryKey ?? await _directoryKeyOf(backend);
    if (key == null) {
      // 位置身份拿不到：上传进度按身份记，换个身份只是多传一遍（段名唯一、内容不变），但宁可这轮不同步。
      return SrsSync2Report()..error = kSrsSyncDirectoryIdentityUnavailable;
    }
    if (_isLocationDisabled(key)) {
      _markPeerNotJoined(key, false);
      return SrsSync2Report()..error = kSrsSyncLocationDisabled;
    }
    final SrsProfileLinker? linker = _profileLinker;
    bool adopted = false;
    final ({DateTime at, SrsProfileConflict? conflict})? decided =
        _linkDecided[_linkKey(key, store.profileUid)];
    // 只有「已关联上」复用；冲突每轮重判（另一边可能已经解决了它，见 [_linkDecided]）。
    if (linker != null && (decided == null || decided.conflict != null)) {
      final SrsDbStore linked = await _link(linker, backend, store, key);
      adopted = !identical(linked, store);
      store = linked;
      if (_halted) return SrsSync2Report()..error = kSrsSyncStoreUnavailable;
    }
    // 引擎在一轮开头写探针取服务器时间，整轮（上传 / 拉取 / 快照，大库能跑几十分钟）跑完才回来：
    final SrsLocationKey? locKey = _locationKey?.call(key);
    final SrsDbStore roundStore = store;
    final SrsSync2Report report = await _runRoundOn(
      backend,
      roundStore,
      key,
      locationKey: locKey,
    );
    if (report.error == kSrsSync2Stopped && roundStore.isWindingDown) {
      // 这一轮用的副本途中被换掉（切配置 / profile 关联重开）：已在检查点收手，之后的发布 / 校时 / 媒体对账都不在
      // 它上面做。用新副本马上重排一轮；只重排一次：新副本又在途中被换掉时按收手交回，由下一次触发接着跑。
      if (replaced == null && !_halted && !_isLocationDisabled(key)) {
        _step('storeReplaced');
        return _syncWithBackend(backend, directoryKey, replaced: roundStore);
      }
      return report;
    }
    if (_isLocationDisabled(key)) {
      // 一轮跑到一半用户关掉了这个位置：在下一个检查点收了手（[kSrsSync2Stopped]）或恰好跑完。之后的发布 / 媒体对账
      // 都不做，按「关掉」交回——立即同步不把它算成失败，也不算这个位置同步成功。
      _markPeerNotJoined(key, false);
      return report..error = kSrsSyncLocationDisabled;
    }
    await _noteCrypto(key, report);
    if (report.error == null && !_halted) {
      report.peerNotJoined = await _notePeerJoined(backend, key);
    }
    if (linker != null &&
        report.error == null &&
        !_halted &&
        _conflictAt(key, store.profileUid) == null) {
      // 在这个位置上同步成功、没有待用户选的冲突：集合定下了（只进不退，已定下的不改，见 [SrsCollectionBinding]）。
      // 之后在别的位置上看到别的集合只交给用户选；这个位置上照常按规则收敛。
      try {
        await store.setCollectionBinding(
          SrsCollectionBindingState.settled,
          via: key,
        );
      } catch (e, stack) {
        ErrorLogService.instance.log('SrsSyncScheduler.binding', e, stack);
      }
    }
    if (linker != null && report.error == null && !_halted) {
      try {
        await linker.publish(backend, store, key);
      } catch (e, stack) {
        // 说明文件只用来让别的设备认出同一个 profile，写失败下一轮再写。
        ErrorLogService.instance.log('SrsSyncScheduler.profileInfo', e, stack);
      }
    }
    final SrsProfileDepartures? departures = _departures;
    if (departures != null && report.error == null && !_halted) {
      try {
        final SrsCollectionBinding? binding = await store.collectionBinding();
        await departures.exchange(
          backend,
          directoryKey: key,
          dir: store.sync2Dir,
          device: store.sync2Device,
          // 只提醒本机在这个集合定下之后发生的离开：刚加入的设备不为加入之前的旧事被打扰。
          joinedAt: binding != null && binding.settled ? binding.at : null,
        );
      } catch (e, stack) {
        // 通知只是提醒：这一轮没投递 / 没读到，下一轮再来（发件箱记录还在）。
        ErrorLogService.instance.log('SrsSyncScheduler.departures', e, stack);
      }
    }
    for (final String f in report.errors) {
      if (_loggedSkipped.add('$key|$f')) {
        ErrorLogService.instance.log(
          'SrsSyncScheduler.skippedFile',
          StateError('SRS sync skipped a segment in $key: $f'),
          StackTrace.current,
        );
      }
    }
    _logFormerSweep(key, report);
    // 服务器时间与写 head 那次上传同一刻的开机时钟配对（[SrsSync2Report.serverTimeBootMs]），与这一轮跑了多久无关。
    final int? serverTime = report.serverTimeMs;
    final int? observedAt = report.serverTimeBootMs;
    if (serverTime != null && observedAt != null) {
      await store.anchorTime(serverTime, observedAtBootMs: observedAt);
      final int? skew = store.trustedClock.wallSkewMs;
      if (skew != null && skew.abs() > kSrsClockSkewWarnMs) {
        _noticeOnce(SrsSyncNotice.clockSkew);
      }
    }
    if (report.error == kSrsSyncNeedsUpgrade) {
      _noticeOnce(SrsSyncNotice.backendUnsupported);
    }
    if (report.error == kSrsLocationProtocol1Root) {
      _noticeOnce(SrsSyncNotice.locationProtocol1);
    }
    bool mediaChanged = false;
    final Future<Directory?> Function()? readMediaRoot = _readMediaRoot;
    // 媒体对账要逐个过一遍全部引用的媒体、扫三遍笔记引用：只在媒体引用可能变了（本机或别的设备改了笔记 / 笔记类型
    // = 内容指纹变了）、或本位置还没对账过 / 距上次满 [kSrsMediaReconcileInterval] 时跑。复习日志不引用媒体：以前
    // 「这一轮上传 / 应用过操作」就算，于是边背卡边推送的每一轮都整套对账一遍，同步收尾时 UI 卡顿。
    final DateTime? reconciled = _mediaReconciledAt[key];
    final String content = store.contentFingerprint;
    final bool mediaDue =
        adopted ||
        report.fork ||
        reconciled == null ||
        _mediaReconciledContent[key] != content ||
        _clock().difference(reconciled) >= kSrsMediaReconcileInterval;
    if (report.error == null &&
        readMediaRoot != null &&
        mediaDue &&
        !_locationStopped(key)) {
      // 完整对账跟在事件之后：先拿到引用它们的笔记与绑定，再按内容哈希补齐两边缺的文件（本机的媒体已在发段之前
      // 传过一遍，见 [_mediaBeforeUpload]）。
      // 媒体失败只记日志，不影响复习数据本身的同步结果。
      try {
        final Directory? root = await readMediaRoot();
        if (root != null) {
          _reportMediaStart();
          final SrsDbStore mediaStore = store;
          final SrsMediaSyncReport media = await _mediaRunner(
            backend,
            mediaStore,
            root,
            cipher: report.encrypted && locKey != null
                ? SrsMediaCipher(store, locKey.keyHex)
                : null,
            locationId: key,
            onProgress: _reportMediaProgress,
            deferRemaining: srsMediaDeadline(
              kSrsMediaRoundBudget,
              shouldStop: () =>
                  _locationStopped(key) || mediaStore.isWindingDown,
            ),
          );
          mediaChanged = media.downloaded > 0;
          _noteMediaKey(key, media);
          _noteMediaVanished('SrsSyncScheduler.media', media);
          // 收 v3.0.x 写入者目录媒体没做成的（拍板台 bug-5017-legacy-writer-media）：文件留着下一趟再来，不算失败，
          // 同一个原因只记一次。
          for (final String f in media.legacyWriterErrors) {
            if (_loggedSkipped.add('legacy-media|$key|$f')) {
              ErrorLogService.instance.log(
                'SrsSyncScheduler.legacyWriterMedia',
                StateError(
                  'SRS sync could not move v3.0.x writer media in $key: $f',
                ),
                StackTrace.current,
              );
            }
          }
          // 到点 / 收手留下没做的：不记成已对账，下一轮照样对账、接着传（BUG-5061）。
          if (media.deferred == 0) {
            _mediaReconciledAt[key] = _clock();
            _mediaReconciledContent[key] = content;
          }
        }
      } catch (e, stack) {
        ErrorLogService.instance.log('SrsSyncScheduler.media', e, stack);
      }
    }
    if (adopted ||
        report.changed ||
        report.applied > 0 ||
        report.fork ||
        mediaChanged) {
      _onDataChanged();
    }
    return report;
  }

  /// 一轮成功后问 [backend] 那头的设备加入复习同步了没有（BUG-4320），记进 [peersNotJoined]；返回「没加入」。
  /// 问不到（网络抖动）时沿用上一次的结论并记日志：这一轮本身已经成功，不因状态探测失败改判。
  Future<bool> _notePeerJoined(SyncAssetStore backend, String key) async {
    final Future<bool?> Function(SyncAssetStore backend)? ask = _peerJoined;
    if (ask == null) return false;
    final bool? joined;
    try {
      joined = await ask(backend);
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsSyncScheduler.peerJoined', e, stack);
      return _peersNotJoined.value.contains(key);
    }
    final bool notJoined = joined == false;
    _markPeerNotJoined(key, notJoined);
    return notJoined;
  }

  /// [peersNotJoined] 里记上 / 去掉 [key]。用户关掉的位置也去掉：它不再同步，摘要不该再为它说「对端没加入」。
  void _markPeerNotJoined(String key, bool notJoined) {
    final Set<String> next = <String>{..._peersNotJoined.value};
    if (notJoined) {
      next.add(key);
    } else {
      next.remove(key);
    }
    if (!setEquals(next, _peersNotJoined.value)) {
      _peersNotJoined.value = Set<String>.unmodifiable(next);
    }
  }

  /// [peersNotJoined] 只留 [live] 里的位置（一轮全部通道跑完后调，见 [_syncAll]）。
  void _retainPeersNotJoined(Set<String> live) {
    final Set<String> next = _peersNotJoined.value.intersection(live);
    if (!setEquals(next, _peersNotJoined.value)) {
      _peersNotJoined.value = Set<String>.unmodifiable(next);
    }
  }

  /// 在位置 [key]（[backend]）上做一次 profile 关联判定（[SrsProfileLinker.link]），按结果更新 [profileConflict] 与
  /// [_linkDecided]，返回之后继续同步用的 store（自动采用 / 续做并入时是重开的那个）。
  ///
  /// 判不出冲突时，检出时记下的、属于这个（位置, 本机 profile）的冲突一并作废：对方已经采用了本机的 profile、候选的
  /// 目录清掉了、本机自动采用 / 续做了并入——都说明它不再成立，不能留到之后再拿出来问用户。判出冲突时每次都换成
  /// 这一轮的（候选与笔记数都是现在的）；只在候选变了、或同一个冲突距上次通知满 [kSrsProfileConflictRecheck] 时
  /// 通知（用户选了「稍后」或冲突换了内容，之后还要能再问；但不每轮都通知）。
  Future<SrsDbStore> _link(
    SrsProfileLinker linker,
    SyncAssetStore backend,
    SrsDbStore store,
    String key,
  ) async {
    _step('link');
    final String uid = store.profileUid;
    final String linkKey = _linkKey(key, uid);
    final ({DateTime at, SrsProfileConflict? conflict})? previous =
        _linkDecided[linkKey];
    final SrsProfileLinkOutcome link = await linker.link(
      backend,
      store,
      directoryKey: key,
    );
    final SrsDbStore linked = link.store;
    // 新代认领 / 并入不换 profile uid，store 可能还是同一个对象（绑定变了由它自己重读身份）：调用方按对象身份判「换了」
    // 会漏掉，这里直接通知界面重读。
    if (link.changed && identical(linked, store)) _onDataChanged();
    final List<SrsRemoteProfile>? choose = link.choose;
    if (choose == null) {
      _linkDecided.remove(linkKey);
      final SrsProfileConflict? pending = profileConflict;
      if (pending != null &&
          pending.directoryKey == key &&
          pending.localUid == uid) {
        profileConflict = null;
      }
      if (link.linked) {
        _linkDecided[_linkKey(key, linked.profileUid)] = (
          at: _clock(),
          conflict: null,
        );
      }
      return linked;
    }
    final SrsProfileConflict conflict = SrsProfileConflict(
      directoryKey: key,
      localUid: linked.profileUid,
      candidates: choose,
      localHasNotes: link.localHasNotes,
      localNoteCount: link.localNoteCount,
    );
    profileConflict = conflict;
    final DateTime now = _clock();
    final SrsProfileConflict? before = previous?.conflict;
    final bool notify =
        previous == null ||
        before == null ||
        before.ignoreKey != conflict.ignoreKey ||
        now.difference(previous.at) >= kSrsProfileConflictRecheck;
    _linkDecided[_linkKey(key, linked.profileUid)] = (
      at: notify ? now : previous.at,
      conflict: conflict,
    );
    if (notify) _onNotice(SrsSyncNotice.profileNotLinked);
    return linked;
  }

  /// [profileConflict] 若属于位置 [directoryKey] 上的本机 profile [localUid] 就返回它，否则 null。
  SrsProfileConflict? _conflictAt(String directoryKey, String localUid) {
    final SrsProfileConflict? c = profileConflict;
    return c != null && c.directoryKey == directoryKey && c.localUid == localUid
        ? c
        : null;
  }

  /// 在位置 [directoryKey] 上跑 [body]，返回是否找到了这个位置。锁的顺序与常规轮次相同：通道先拿通道锁、再
  /// [_serially]（通道锁不可重入）；本机直接读写的目录（互联 host）只 [_serially]。[body] 拿到的是那个位置本身
  /// （通道或本机目录的 store）。[body] 抛的错原样抛出。
  Future<bool> _onLocation(
    String directoryKey,
    Future<void> Function(SyncAssetStore backend) body,
  ) async {
    bool found = false;
    Object? failure;
    StackTrace? failureStack;
    await _channels((SyncAssetStore backend) async {
      if (found || await _directoryKeyOf(backend) != directoryKey) return;
      found = true;
      try {
        await _serially(() => body(backend));
      } catch (e, stack) {
        // [_channels] 把每条通道的错误收进 errors：这里截下来原样抛。
        failure = e;
        failureStack = stack;
      }
    });
    final Object? error = failure;
    if (error != null) Error.throwWithStackTrace(error, failureStack!);
    if (found) return true;
    final Future<List<SrsLocalDirectory>> Function()? local = _localDirectories;
    if (local == null || _halted) return false;
    for (final SrsLocalDirectory d in await local()) {
      if (d.directoryKey != directoryKey) continue;
      await _serially(() => body(d.store));
      return true;
    }
    return false;
  }

  /// 弹窗之前按同步位置的现状重判 [conflict]：检出之后另一边可能已经解决了它（采用了本机的 profile），候选和笔记数
  /// 也会变。返回此刻仍成立的冲突（候选与笔记数都是现在的）；已经不成立、本机已经切到别的 profile、或那个位置此刻
  /// 不可用时返回 null——位置不可用时忘掉这个冲突的通知状态，等能连上的那一轮判出来再通知。重判本身失败（位置这一
  /// 刻连不上 / 列目录出错）时同样忘掉通知状态再原样抛：调用方弹窗前已经取走了待弹的冲突，不忘掉的话下一轮判出同一
  /// 个冲突要等满 [kSrsProfileConflictRecheck] 才会再通知。重判里自动采用 / 续做并入换了 store 时与轮次里一样通知
  /// 界面重读（[SrsSyncScheduler] 的 `onDataChanged`）。
  Future<SrsProfileConflict?> recheckProfileConflict(
    SrsProfileConflict conflict,
  ) async {
    final SrsProfileLinker? linker = _profileLinker;
    if (linker == null || _halted) return null;
    SrsProfileConflict? current;
    bool found = false;
    try {
      found = await _onLocation(conflict.directoryKey, (
        SyncAssetStore backend,
      ) async {
        final SrsDbStore? store = await _readStore();
        if (store == null ||
            _halted ||
            store.isWindingDown ||
            store.profileUid != conflict.localUid) {
          return;
        }
        final SrsDbStore linked = await _link(
          linker,
          backend,
          store,
          conflict.directoryKey,
        );
        if (!identical(linked, store)) _onDataChanged();
        current = _conflictAt(conflict.directoryKey, conflict.localUid);
      });
    } finally {
      // 位置不可用或重判抛错：这一次没判成，忘掉通知状态（见上）。
      if (!found) {
        _linkDecided.remove(_linkKey(conflict.directoryKey, conflict.localUid));
      }
    }
    return current;
  }

  /// 用户在冲突弹窗里选了 [uid]（[conflict] 的候选）：本机 profile 改用它（本机有笔记时并入，见
  /// [SrsProfileLinker.adopt]），之后跑一轮「立即同步」把两边的数据收发齐。与同步串行（同一个 store）。
  ///
  /// 弹窗开着的时候用户可能已经切到别的 profile：此刻的 profile 不是 [conflict] 判定时的那个就抛
  /// [StateError]、什么都不动——否则会把另一个 profile 并进不相干的候选。
  ///
  /// [conflict] 是检出那一刻的快照：之后另一边可能已经解决了它（采用了本机的 profile，自己离开的旧 profile 目录也清掉
  /// 了）。并入之前在冲突所在的位置上按现状重判，[uid] 此刻不再是冲突的候选就抛 [SrsProfileConflictStale]、什么都
  /// 不动——照旧并进去会把本机并进对方已经弃用的 profile，两边从此各同步各的（分叉，且两边都不再提示）。冲突所在的
  /// 位置此刻不可用（没法重判）同样什么都不动，抛 [StateError]。
  ///
  /// [onAdopted]：改用 / 并入一结束（跑「立即同步」之前）就回调结果。
  Future<SrsSyncNowResult> adoptProfile(
    SrsProfileConflict conflict,
    String uid, {
    void Function(SrsProfileAdoptResult result)? onAdopted,
  }) async {
    final SrsProfileLinker? linker = _profileLinker;
    if (linker == null) return const SrsSyncNowResult(ran: 0);
    SrsProfileAdoptResult? adoptedResult;
    // 候选在某条通道上：在那条通道的锁里重判、认领；在本机目录上（互联 host）不拿通道锁。两种位置都把它交给
    // [SrsProfileLinker.adopt] 的 `within`：认领从它重读候选的集合标识、在它上面收拾目录 / 放并入提示（本机目录的
    // store 就是关联判定读的那个位置）。
    bool found = false;
    try {
      found = await _onLocation(conflict.directoryKey, (
        SyncAssetStore backend,
      ) async {
        final SrsDbStore? store = await _readStore();
        if (store == null || _halted) return;
        if (store.profileUid != conflict.localUid) {
          throw StateError(
            'active SRS profile changed since the conflict was detected '
            '(${conflict.localUid} -> ${store.profileUid})',
          );
        }
        final SrsDbStore linked = await _link(
          linker,
          backend,
          store,
          conflict.directoryKey,
        );
        final SrsProfileConflict? current = _conflictAt(
          conflict.directoryKey,
          conflict.localUid,
        );
        // 复核里自动采用 / 续做并入换了 store：本机已经换了 uid，与轮次里一样通知界面重读，再按「已经不成立」交回。
        if (!identical(linked, store)) _onDataChanged();
        if (!identical(linked, store) ||
            current == null ||
            !current.candidates.any((SrsRemoteProfile c) => c.uid == uid)) {
          throw SrsProfileConflictStale(current);
        }
        final SrsProfileAdoptResult result = await linker.adopt(
          store,
          uid,
          within: backend,
          directoryKey: conflict.directoryKey,
        );
        adoptedResult = result;
        if (identical(profileConflict, current)) profileConflict = null;
        // 本机换了（或排上了要换的）uid：之前按旧 uid 记的判定全部作废，之后的轮次重判（暂缓时同样）。
        _linkDecided.clear();
        if (result is SrsProfileAdopted) _onDataChanged();
      });
    } on SrsProfileConflictStale {
      // 复核本身判成了（通知状态是这一刻的）：原样交回，app 侧据此提示已解决或按新候选再问。
      rethrow;
    } catch (_) {
      // 复核 / 并入失败（位置连不上、列目录出错、profile 已切走）：app 侧弹窗前已经取走了待弹的冲突，不忘掉通知状态
      // 的话下一轮判出同一个冲突要等满 [kSrsProfileConflictRecheck] 才再通知，用户在这期间没法重试（与
      // [recheckProfileConflict] 失败时同一处理）。
      _linkDecided.remove(_linkKey(conflict.directoryKey, conflict.localUid));
      rethrow;
    }
    if (!found) {
      _linkDecided.remove(_linkKey(conflict.directoryKey, conflict.localUid));
      throw StateError(
        'the sync location of the profile conflict is not available '
        '(${conflict.directoryKey})',
      );
    }
    final SrsProfileAdoptResult? result = adoptedResult;
    if (result != null) onAdopted?.call(result);
    return syncNow();
  }

  static String _linkKey(String directoryKey, String profileUid) =>
      '$directoryKey\u0000$profileUid';

  /// 对所有已认证通道、以及本机直接读写的目录（本机作为互联 host 时）各跑一轮（不节流）。
  /// 通道抛错与报告里带回错误的目录都记进 [SrsSyncNowResult.errors]，不算同步成功。
  ///
  /// 用户明确要求的一轮（「立即同步」、AnkiConnect `sync`）：媒体全量对账、冲突判定重做，不复用上次结论。
  Future<SrsSyncNowResult> syncNow() => _syncAll(fullMediaReconcile: true);

  /// 先加入、后写入（集合身份定稿：新设备在写下用户数据之前先加入同步位置上已有的集合，而不是先各写各的、事后
  /// 合并）。软约束：只是有时限地先关联一遍，**从不挡写入**，离线照常用。
  ///
  /// - 首次同步还没确认（[kSrsSyncAwaitingConfirm]）：什么都不做、不列目录（BUG-4011：确认前不迁移也不拉）；
  /// - 已经定下（`settled`）或本机已有用户数据（[SrsDbStore.hasUserData]，隐式已定：之后的关联交给用户选、合并兜底）：
  ///   不做；
  /// - 否则在每条通道（拿通道锁）与本机目录上只跑关联（[SrsProfileLinker.link]，不迁移、不上传），关联上的位置由
  ///   linker 定为 `settled`。[_joinBudget] 内没跑完、或有位置连不上 / 出错时记为 `provisional`（照常写入，之后的
  ///   同步轮次照常关联、合并兜底）；到点没跑完的那一遍不取消，在锁里接着跑完。
  ///
  /// 由 [_syncAll] 在迁移之前调（确认后的第一轮就是这里）；app 在复习库激活时也调一次（写入之前尽早加入）。
  Future<SrsCollectionJoin> joinExistingCollection() {
    final Future<SrsCollectionJoin>? running = _joining;
    if (running != null) return running;
    final Future<SrsCollectionJoin> join = _joinExistingCollection();
    _joining = join;
    return join.whenComplete(() {
      if (identical(_joining, join)) _joining = null;
    });
  }

  Future<SrsCollectionJoin> _joinExistingCollection() async {
    final SrsProfileLinker? linker = _profileLinker;
    if (linker == null || _halted) return SrsCollectionJoin.unavailable;
    if (!_firstSyncConfirmed()) return SrsCollectionJoin.awaitingConfirm;
    final SrsDbStore? store = await _readStore();
    if (store == null || _halted) return SrsCollectionJoin.unavailable;
    if ((await store.collectionBinding())?.settled ?? false) {
      return SrsCollectionJoin.settled;
    }
    if (await store.hasUserData()) return SrsCollectionJoin.hasData;
    String? lastKey;
    bool failed = false;
    Future<void> linkAt(SyncAssetStore backend, String? known) async {
      final String? key = known ?? await _directoryKeyOf(backend);
      if (key == null || _isLocationDisabled(key) || _halted) return;
      lastKey = key;
      await _serially(() async {
        final SrsDbStore? current = await _readStore();
        if (current == null || _halted) return;
        if ((await current.collectionBinding())?.settledElsewhere(key) ??
            false) {
          // 前面的位置已经定下：这里的判定交给常规轮次（只会判保持 / 交给用户选）。
          return;
        }
        final SrsDbStore linked = await _link(linker, backend, current, key);
        if (!identical(linked, current)) _onDataChanged();
      });
    }

    Future<void> pass() async {
      final ({int ran, List<Object> errors}) channels = await _channels(
        (SyncAssetStore backend) => linkAt(backend, null),
      );
      if (channels.errors.isNotEmpty) failed = true;
      for (final Object e in channels.errors) {
        ErrorLogService.instance.log(
          'SrsSyncScheduler.join',
          e,
          StackTrace.current,
        );
      }
      final Future<List<SrsLocalDirectory>> Function()? local =
          _localDirectories;
      if (local == null || _halted) return;
      for (final SrsLocalDirectory d in await local()) {
        try {
          await linkAt(d.store, d.directoryKey);
        } catch (e, stack) {
          failed = true;
          ErrorLogService.instance.log('SrsSyncScheduler.join', e, stack);
        }
      }
    }

    bool timedOut = false;
    await pass().timeout(
      _joinBudget,
      onTimeout: () {
        timedOut = true;
      },
    );
    final SrsDbStore? after = await _readStore();
    if (after == null || _halted) return SrsCollectionJoin.unavailable;
    if ((await after.collectionBinding())?.settled ?? false) {
      return SrsCollectionJoin.joined;
    }
    if (!timedOut && !failed) return SrsCollectionJoin.alone;
    // 没赶上：记成暂定，照常写入（不挡），之后的同步轮次照常关联。
    try {
      await after.setCollectionBinding(
        SrsCollectionBindingState.provisional,
        via: lastKey ?? '',
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsSyncScheduler.join', e, stack);
    }
    return SrsCollectionJoin.provisional;
  }

  /// 跑一轮全部通道。[fullMediaReconcile] = 不复用上次媒体对账的结论（只有用户手动「立即同步」）；否则媒体对账照
  /// 内容指纹门控（[_mediaReconciledContent] / [kSrsMediaReconcileInterval]），没变就不重做（审查 S-11：以前进复习
  /// 页的节流同步也清空对账时刻，每次进页都把几万个媒体整套对一遍）。
  Future<SrsSyncNowResult> _syncAll({required bool fullMediaReconcile}) async {
    if (_halted) return const SrsSyncNowResult(ran: 0);
    final int hostSeq = _hostFailureSeq;
    final SrsSyncNowResult result = await _syncAllOnce(
      fullMediaReconcile: fullMediaReconcile,
    );
    _noteHostLaneRound(hostSeq, result);
    return result;
  }

  /// 一轮覆盖了经 host 那一路（[_syncAll] / [syncHostLaneGap]）跑完：这一路这一轮没有失败（开跑时的序号 [hostSeq]
  /// 没动——失败、认证阶段的异常、长轮询失败 / 拿基线都会推进它），且不是本机此刻同步不了（库没开 / 首次没确认：那样
  /// 什么都没跑，算不上补上了缺口）：记成补上。
  void _noteHostLaneRound(int hostSeq, SrsSyncNowResult result) {
    final bool localBlocked = result.errors.any(
      (Object e) =>
          e is SrsSyncReportError &&
          kSrsSyncLocalStateErrors.contains(e.message),
    );
    if (!localBlocked && _hostFailureSeq == hostSeq) _hostCleanAt = hostSeq;
  }

  Future<SrsSyncNowResult> _syncAllOnce({
    required bool fullMediaReconcile,
  }) async {
    // 首次同步确认之后（复习页弹框「开始同步」接着就是这一轮；这里还没拿通道锁、也不在 [_serially] 里，可以走
    // [_channels]）。旧库在开库之前已整库换代迁移（SrsGen4Migration），没有推迟的迁移。
    if (_firstSyncConfirmed()) {
      // 先加入、后写入：还没定下集合的新设备在上传任何东西之前，逐个位置先只关联一遍（[joinExistingCollection]）。
      await joinExistingCollection();
    }
    if (fullMediaReconcile) _mediaReconciledAt.clear();
    _linkDecided.removeWhere(
      (String _, ({DateTime at, SrsProfileConflict? conflict}) d) =>
          d.conflict != null,
    );
    // 通道跑完、但报告带错的轮次（runner 已把它记成跑成功）：关掉的位置只扣数、不算错。
    int notSynced = 0;
    int peersNotJoined = 0;
    final List<Object> errors = <Object>[];
    // 这一轮还在的通道位置：[peersNotJoined] 只为它们留着（只有通道会报告「对端没加入」）。
    final Set<String> liveChannels = <String>{};
    final ({int ran, List<Object> errors}) channels = await _channels((
      SyncAssetStore backend,
    ) async {
      // 不把 key 传给 syncWithBackend：排队合并按 (backend, directoryKey) 认，自动轮次传的是 null，传了就合并不上。
      // 经 host 那一路在进轮次之前就抛（目录身份读不到等）也是这一路没同步成（[_runRound] 只管轮次里的失败）。
      final String? key = await _hostLaneGuard(
        backend,
        () => _directoryKeyOf(backend),
      );
      if (key != null) liveChannels.add(key);
      final SrsSync2Report report = await syncWithBackend(backend);
      final String? error = report.error;
      if (error != null) {
        notSynced++;
        if (error != kSrsSyncLocationDisabled) {
          errors.add(
            SrsSyncReportError(error, locationDir: report.locationDir),
          );
        }
      } else if (report.peerNotJoined) {
        peersNotJoined++;
      }
    });
    errors.addAll(channels.errors);
    // 取消配对 / 删掉的通道不会再跑它那一轮，记下的「对端没加入」也就没人去掉：不在这一轮通道里的位置一并移除，
    // 摘要不为已经不存在的对端继续警告。
    _retainPeersNotJoined(liveChannels);
    final SrsSyncNowResult local = await syncLocalDirectories();
    errors.addAll(local.errors);
    final SrsSyncNowResult folders = await syncFolderLocations();
    errors.addAll(folders.errors);
    return SrsSyncNowResult(
      ran: channels.ran - notSynced + local.ran + folders.ran,
      errors: errors,
      peersNotJoined: peersNotJoined,
    );
  }

  /// 让内核忘掉用户移除了的同步位置（文件夹位置的「移除」；内核 `location_forget`，[srsSync4ForgetLocation]）：本机
  /// 忘掉它的同步状态、不再向它转发，位置上的文件与本机卡片不动。要忘的位置来自待忘清单（[_pendingForgets]）：
  /// 移除时配置里去掉它、同一个事务里记进清单，所以移除本身不依赖运行时 / 卡片库在不在（复习模块没起时照样能移除，
  /// 运行时起来后在这里补忘）；忘掉一个划掉一个（[_onForgotten]），没忘掉的留在清单里，下一次再来。清单是设备级的，
  /// 内核也在库文件里每一个 profile 的集合里各忘一次（不只当前打开的这个），所以忘一次就能划掉。
  ///
  /// 排进 [_serially]：不与正在跑的一轮交错（那一轮可能是按移除之前读到的配置在跑这个位置，会把状态行建回来——它
  /// 跑完之后这里才忘）；之后的轮次读到的配置里已经没有它，不会再建。每一轮开头也补一遍（[_forgetPendingIn]）。
  /// 卡片库没打开 = 这次什么都不做（留给下一次）；内核报错抛给调用方。
  Future<void> forgetPendingLocations() => _serially(() async {
    if (_pendingForgets?.call().isEmpty ?? true) return;
    final SrsDbStore? store = await _readStore();
    if (store == null || store.isWindingDown) return;
    await _forgetPending(store);
  });

  Future<void> _forgetPending(SrsDbStore store) async {
    final Set<String> pending = _pendingForgets?.call() ?? const <String>{};
    for (final String id in pending) {
      await srsSync4ForgetLocation(store, id);
      await _onForgotten?.call(id);
    }
  }

  /// 一轮开头补忘待忘清单里的位置（已在 [_serially] 里）。忘不掉不挡这一轮：清单留着下一轮再来，同一个原因只记一次
  /// 日志（持续性的故障每轮都是同一句）。
  Future<void> _forgetPendingIn(SrsDbStore store) async {
    if (_pendingForgets?.call().isEmpty ?? true) return;
    try {
      await _forgetPending(store);
    } on Object catch (e, stack) {
      if (_loggedSkipped.add('forget|$e')) {
        ErrorLogService.instance.log(
          'SrsSyncScheduler.forgetPendingLocations',
          e,
          stack,
        );
      }
    }
  }

  /// 跑用户加的文件夹存储位置（设计 §6.5：U 盘 / NAS / 被别的同步工具同步的目录）。文件夹此刻不在
  /// （U 盘没插）只记进 [folderErrors]，不算这轮「立即同步」失败——它是可选的冗余副本。
  ///
  /// **排队中的请求合并**（同 [syncWithBackend]，PR #2768 审查）：文件夹位置的后台迁移每补一批绑定就请一轮把它发出去，
  /// 本地文件夹一批几百个文件转眼就做完，以前每次都往 [_serially] 的 FIFO 里追加一整轮（对所有文件夹位置跑同步 +
  /// 完整媒体对账），大库排上百轮，又把通道与互联 host 目录的轮次堵在后面。已有一轮**排着还没开跑**就复用它：那一轮
  /// 开跑时会看到此刻之前补上的全部绑定。已经开跑的不复用（它可能已经过了取发件箱那一步）。
  Future<SrsSyncNowResult> syncFolderLocations() {
    final SrsSyncRoundStats stats = folderRoundStats;
    final Future<SrsSyncNowResult>? queued = _queuedFolderRound;
    if (queued != null) {
      stats.coalesced++;
      return queued;
    }
    stats.queued++;
    late final Future<SrsSyncNowResult> round;
    round = _serially(() {
      if (identical(_queuedFolderRound, round)) _queuedFolderRound = null;
      stats.queued--;
      return _syncFolderLocations();
    });
    _queuedFolderRound = round;
    return round;
  }

  /// 排着还没开跑的 [syncFolderLocations]（见其合并说明）。
  Future<SrsSyncNowResult>? _queuedFolderRound;

  Future<SrsSyncNowResult> _syncFolderLocations() async {
    final Future<List<SrsFolderLocation>> Function()? read = _folderLocations;
    if (read == null || _halted || !_firstSyncConfirmed()) {
      return const SrsSyncNowResult(ran: 0);
    }
    final SrsDbStore? store = await _readStore();
    if (store == null || _halted) return const SrsSyncNowResult(ran: 0);
    await _forgetPendingIn(store);
    final Directory? mediaRoot = await _readMediaRoot?.call();
    int ran = 0;
    bool changed = false;
    for (final SrsFolderLocation l in await read()) {
      if (l.idle || _locationStopped(l.locationId)) continue;
      try {
        // 每个位置从「准备」重新报起；进度 / 面包屑与云盘、互联那条路径同一套（以前这里一个都不接：大库首次从
        // 文件夹收几百个段跑好几分钟，界面全程停在「正在准备」，进程死在里面也不留面包屑）。
        srsSyncProgress.value = const SrsSyncProgress();
        // 分类只做一次（[classifySrsFolderReport]）：诊断的连续失败与下面的界面分流用同一个结论。
        final (
          SrsFolderSyncReport r,
          SrsFolderRoundOutcome outcome,
        ) = await _trackRound(
          kSrsFolderRoundLabel,
          folderRoundStats,
          () async {
            await srsPublishDeviceInfo(store);
            final SrsFolderSyncReport report = await srsSyncFolderLocation(
              location: l,
              store: store,
              mediaRoot: mediaRoot,
              key: _locationKey?.call(l.locationId),
              onFetchProgress: _reportFetchProgress,
              onUploadStart: _reportUploadStart,
              onMediaStart: _reportMediaStart,
              onMediaProgress: _reportMediaProgress,
              shouldStop: () =>
                  _locationStopped(l.locationId) || store.isWindingDown,
              onStep: _step,
            );
            return (report, classifySrsFolderReport(report));
          },
          errorOf: ((SrsFolderSyncReport, SrsFolderRoundOutcome) x) =>
              x.$2.locationError,
          countedOf: ((SrsFolderSyncReport, SrsFolderRoundOutcome) x) =>
              !x.$2.stopped,
        );
        if (outcome.stopped) continue;
        final SrsSync2Report? folderOps = r.ops;
        if (folderOps != null) _logFormerSweep(l.locationId, folderOps);
        _noteHeritagePending(folderOps);
        await _noteCrypto(l.locationId, r.crypto);
        _noteMediaKey(l.locationId, r.media);
        _noteMediaVanished('SrsSyncScheduler.folderMedia', r.media);
        // 口令类问题不进 folderErrors，由 [locationCrypto] 显示（需要口令 / 口令不对 / 加密设置不见了）。
        final String? error = outcome.locationError;
        if (error != null) {
          folderErrors[l.id] = SrsSyncReportError(
            error,
            locationDir: folderOps?.locationDir,
          );
          if (error == kSrsLocationProtocol1Root) {
            _noticeOnce(SrsSyncNotice.locationProtocol1);
          }
          continue;
        }
        folderErrors.remove(l.id);
        ran++;
        final SrsSync2Report? ops = r.ops;
        if (ops != null && (ops.changed || ops.applied > 0 || ops.fork)) {
          changed = true;
        }
        if ((r.media?.downloaded ?? 0) > 0) changed = true;
      } catch (e, stack) {
        folderErrors[l.id] = e;
        if (e is! FileSystemException) {
          ErrorLogService.instance.log('SrsSyncScheduler.folder', e, stack);
        }
      }
    }
    if (changed) _onDataChanged();
    return SrsSyncNowResult(ran: ran);
  }

  /// 只跑本机直接读写的目录（本机作为互联 host 时）。
  Future<SrsSyncNowResult> syncLocalDirectories() async {
    final Future<List<SrsLocalDirectory>> Function()? local = _localDirectories;
    if (local == null || _halted) return const SrsSyncNowResult(ran: 0);
    int ran = 0;
    final List<Object> errors = <Object>[];
    for (final SrsLocalDirectory d in await local()) {
      try {
        final SrsSync2Report report = await syncWithBackend(
          d.store,
          directoryKey: d.directoryKey,
        );
        final String? error = report.error;
        if (error == kSrsSyncLocationDisabled) continue;
        if (error != null) {
          if (!kSrsSyncLocalStateErrors.contains(error)) _hostFailureSeq++;
          errors.add(
            SrsSyncReportError(error, locationDir: report.locationDir),
          );
        } else {
          ran++;
          if (report.uploaded > 0) _onLocalDirectoryPublished?.call();
        }
      } catch (e, stack) {
        _hostFailureSeq++;
        errors.add(e);
        ErrorLogService.instance.log(
          'SrsSyncScheduler.localDirectory',
          e,
          stack,
        );
      }
    }
    return SrsSyncNowResult(ran: ran, errors: errors);
  }

  /// 节流版（进入复习 tab）：距上一次节流触发不足 [kSrsSyncMinInterval] 时跳过，返回 false。媒体对账走内容指纹
  /// 门控，不做全量（只有手动「立即同步」做，见 [syncNow]）。
  Future<bool> syncThrottled() async {
    final DateTime now = _clock();
    final DateTime? last = _lastThrottledAt;
    if (last != null && now.difference(last) < kSrsSyncMinInterval) {
      return false;
    }
    _lastThrottledAt = now;
    await _syncAll(fullMediaReconcile: false);
    return true;
  }

  /// 进复习 tab、有 [hasHostLaneGap] 时补**经 host 的那一路**：[hostChannels] 给出的那组通道（app 侧 = 互联通道）+
  /// 本机目录，媒体对账照指纹门控（同 [syncThrottled] 不做全量）。云盘 / 文件夹位置不在这里跑：它们的远端与 host 无关，
  /// 由 [pullDirectLocationsThrottled] 照自己的节流拉（以前缺口轮跑全部通道，host 离线时缺口一直在，每次进 tab 都把
  /// 云盘 / 文件夹整轮跑一遍）。
  ///
  /// 调用方（`srsSyncOnTabEntry`）负责只在不退避、不节流（[hostLaneGapThrottled]）时调；这里记下开跑时刻。
  /// [hostChannels] 抛出的通道异常（认证 / 选路失败）全部算这一路没同步成。缺口补上之后 [hasHostLaneGap] 即为假，
  /// 下次进 tab 不再跑。
  Future<SrsSyncNowResult> syncHostLaneGap(
    SrsChannelRunner hostChannels,
  ) async {
    if (_halted) return const SrsSyncNowResult(ran: 0);
    _lastHostLaneGapAt = _clock();
    final int hostSeq = _hostFailureSeq;
    if (_firstSyncConfirmed()) await joinExistingCollection();
    int notSynced = 0;
    final List<Object> errors = <Object>[];
    final ({int ran, List<Object> errors}) channels = await hostChannels((
      SyncAssetStore backend,
    ) async {
      final SrsSync2Report report = await syncWithBackend(backend);
      final String? error = report.error;
      if (error == null) return;
      notSynced++;
      if (error == kSrsSyncLocationDisabled) return;
      // [_runRound] 只在装配了 [_viaHost] 时按这一路记失败；这组通道本身就是这一路。
      if (!kSrsSyncLocalStateErrors.contains(error)) markHostLaneGap();
      errors.add(SrsSyncReportError(error, locationDir: report.locationDir));
    });
    if (channels.errors.isNotEmpty) markHostLaneGap();
    errors.addAll(channels.errors);
    final SrsSyncNowResult local = await syncLocalDirectories();
    errors.addAll(local.errors);
    final SrsSyncNowResult result = SrsSyncNowResult(
      ran: channels.ran - notSynced + local.ran,
      errors: errors,
    );
    _noteHostLaneRound(hostSeq, result);
    return result;
  }

  /// [body] 是 [backend] 上进轮次之前的一步（目录身份等）：[backend] 经 host（[_viaHost]）且 [body] 抛错时记一个
  /// 缺口（[markHostLaneGap]）再原样抛出。
  Future<T> _hostLaneGuard<T>(
    SyncAssetStore backend,
    Future<T> Function() body,
  ) async {
    try {
      return await body();
    } catch (_) {
      if (_viaHost?.call(backend) ?? false) markHostLaneGap();
      rethrow;
    }
  }

  /// 进复习 tab 的这一轮（没有 [hasHostLaneGap] 时才走这里）：只拉不经互联 host 的位置——[channels] 给出的那组通道
  /// （app 侧 = 云盘通道）与文件夹位置。它们没有变更通知，远端有没有新数据只能问一遍，所以仍按
  /// [kSrsSyncMinInterval] 节流；互联通道与本机目录不在这里跑（有长轮询即时同步，进 tab 再跑一轮只是让 host 白做一串
  /// 读写）。距上次不足间隔返回 false。这里没同步成的下次进 tab 照样按间隔再拉，不记成 host 那一路的缺口。
  Future<bool> pullDirectLocationsThrottled(SrsChannelRunner channels) async {
    if (_halted) return false;
    final DateTime now = _clock();
    final DateTime? last = _lastDirectPullAt;
    if (last != null && now.difference(last) < kSrsSyncMinInterval) {
      return false;
    }
    _lastDirectPullAt = now;
    await channels((SyncAssetStore backend) async {
      await syncWithBackend(backend);
    });
    await syncFolderLocations();
    return true;
  }

  /// Deletes ONLY SRS sync data (`fushi-srs/`) on the sync location identified by
  /// [directoryKey], leaving all other Fushi data (books, videos, settings) untouched.
  Future<int> wipeLocationSrs(String directoryKey, {String? dir}) async {
    if (_halted) return 0;
    int deleted = 0;
    final bool found = await _onLocation(directoryKey, (
      SyncAssetStore backend,
    ) async {
      deleted += await srsWipeRemoteSrs(backend, dir: dir);
    });
    if (!found) {
      final Future<List<SrsFolderLocation>> Function()? read = _folderLocations;
      if (read != null) {
        for (final SrsFolderLocation l in await read()) {
          if (l.locationId == directoryKey) {
            await _serially(() async {
              deleted += await srsWipeFolderSrs(l, dir: dir);
            });
            break;
          }
        }
      }
    }
    _linkDecided.clear();
    if (profileConflict?.directoryKey == directoryKey) {
      profileConflict = null;
    }
    return deleted;
  }

  /// Deletes ONLY SRS sync data (`fushi-srs/`) across all configured channels,
  /// local host directories, and folder locations.
  Future<int> wipeAllRemoteSrs({String? dir}) async {
    if (_halted) return 0;
    int deleted = 0;
    await _channels((SyncAssetStore backend) async {
      await _serially(() async {
        deleted += await srsWipeRemoteSrs(backend, dir: dir);
      });
    });
    final Future<List<SrsLocalDirectory>> Function()? local = _localDirectories;
    if (local != null) {
      for (final SrsLocalDirectory d in await local()) {
        await _serially(() async {
          deleted += await srsWipeRemoteSrs(d.store, dir: dir);
        });
      }
    }
    final Future<List<SrsFolderLocation>> Function()? read = _folderLocations;
    if (read != null) {
      for (final SrsFolderLocation l in await read()) {
        await _serially(() async {
          deleted += await srsWipeFolderSrs(l, dir: dir);
        });
      }
    }
    _linkDecided.clear();
    profileConflict = null;
    return deleted;
  }

  /// Rebuilds this profile's SRS collection into a fresh clean collection from
  /// the current effective projection (excluding rejected/untrusted held
  /// deletes and purges), uploads the new collection first, and only wipes the
  /// old collection's `fushi-srs/<oldDir>` once the upload succeeds.
  Future<SrsSyncNowResult> rebuildCleanCollectionAndSync() async {
    if (_halted) return const SrsSyncNowResult(ran: 0);
    final String? oldDir = await _serially<String?>(() async {
      final SrsDbStore? store = await _readStore();
      if (store == null || _halted) return null;
      final Map<String, Object?> res = (await store.sync2Command(
        SrsKernelOp.collectionRebuild,
        <String, Object?>{
          'profile': store.profileUid,
          'now': _clock().millisecondsSinceEpoch,
        },
      )).map;
      _linkDecided.clear();
      profileConflict = null;
      _onDataChanged();
      return res['oldDir'] as String?;
    });
    if (oldDir == null && _halted) return const SrsSyncNowResult(ran: 0);
    final SrsSyncNowResult uploaded = await syncNow();
    if (oldDir != null && uploaded.ran > 0 && uploaded.errors.isEmpty) {
      try {
        await wipeAllRemoteSrs(dir: oldDir);
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'SrsSyncScheduler.wipeOldRemoteSrs',
          e,
          stack,
        );
      }
    }
    return uploaded;
  }

  /// Pulls the remote candidate [uid] into an isolated staging store first,
  /// exports & verifies it locally, and ONLY then discards this profile's old
  /// local SRS collection (preserving books, dictionaries, and settings) and
  /// imports the staged collection. If pulling fails, local SRS is untouched.
  Future<SrsSyncNowResult> replaceLocalWithRemote(
    SrsProfileConflict conflict,
    String uid,
  ) async {
    final SrsProfileLinker? linker = _profileLinker;
    if (linker == null || _halted) return const SrsSyncNowResult(ran: 0);
    Future<void> stageAndSwap(SyncAssetStore backend) async {
      final SrsDbStore? store = await _readStore();
      if (store == null || _halted) return;
      if (store.profileUid != conflict.localUid) {
        throw StateError(
          'active SRS profile changed since the conflict was detected '
          '(${conflict.localUid} -> ${store.profileUid})',
        );
      }
      final Directory stageDir = await Directory.systemTemp.createTemp(
        'fushi_srs_stage_',
      );
      SrsCore? stageCore;
      SrsDbStore? stageStore;
      try {
        stageCore = SrsCore.open(stageDir.path);
        stageStore = await SrsDbStore.open(
          core: stageCore,
          profileUid: store.profileUid,
          deviceId: store.deviceId,
          engine: store.engine,
        );
        await linker.adopt(
          stageStore,
          uid,
          within: backend,
          directoryKey: conflict.directoryKey,
        );
        final SrsSync2Report stageReport = await _runRoundOn(
          backend,
          stageStore,
          conflict.directoryKey,
          locationKey: _locationKey?.call(conflict.directoryKey),
        );
        if (stageReport.error != null || stageReport.errors.isNotEmpty) {
          throw StateError(
            'staging pull failed: '
            '${stageReport.error ?? stageReport.errors.first}',
          );
        }
        final String stageOpsPath = p.join(stageDir.path, 'stage.ops.bin');
        final Map<String, Object?> manifest = await stageStore.sync2ExportOps(
          stageOpsPath,
        );
        await stageStore.close();
        stageStore = null;
        await stageCore.close();
        stageCore = null;

        await store.sync2Command(SrsKernelOp.profilePurge, <String, Object?>{
          'profile': store.profileUid,
        });
        await store.sync2ImportOps(
          path: stageOpsPath,
          manifest: manifest,
          confirmed: true,
        );
      } finally {
        await stageStore?.close();
        await stageCore?.close();
        try {
          if (stageDir.existsSync()) {
            await stageDir.delete(recursive: true);
          }
        } catch (_) {
          // Best-effort temp cleanup.
        }
      }
      if (identical(profileConflict, conflict) ||
          profileConflict?.directoryKey == conflict.directoryKey) {
        profileConflict = null;
      }
      _linkDecided.clear();
      _onDataChanged();
    }

    final bool found = await _onLocation(conflict.directoryKey, stageAndSwap);
    if (!found) {
      throw StateError(
        'the sync location of the profile conflict is not available '
        '(${conflict.directoryKey})',
      );
    }
    return syncNow();
  }

  void _noticeOnce(SrsSyncNotice notice) {
    if (_noticed.add(notice)) _onNotice(notice);
  }
}

/// [SrsSyncScheduler.joinExistingCollection] 的结果。
enum SrsCollectionJoin {
  /// 调度器卸下 / 库关着 / 没有 profile 关联（测试装配）：什么都没做。
  unavailable,

  /// 首次同步还没确认：不列目录（BUG-4011）。
  awaitingConfirm,

  /// 已经定下集合，不用再加入。
  settled,

  /// 本机已有用户数据：不再先加入（关联照常在同步轮次里做，有冲突交给用户选、合并兜底）。
  hasData,

  /// 在某个位置上关联上了（加入了已有集合，或已有别的设备在本机集合里）：集合定下。
  joined,

  /// 每个位置都跑完了关联，没有可加入的集合：保持本机集合（第一轮同步成功后定下）。
  alone,

  /// 到点没跑完、或有位置连不上 / 出错：记为暂定，照常写入，之后由同步轮次关联、合并兜底。
  provisional,
}
