import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/anti_leech.dart';
import 'package:fushi_engine/storage/download_save_root.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_memory.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart'
    show kEmbeddedTorrentFastResumeExtension;
import 'package:fushi_engine/media/torrent/torrent_retention.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:fushi_engine/media/torrent/torrent_upload_policy.dart';
import 'package:fushi_torrent/fushi_torrent.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';
import 'package:collection/collection.dart';

typedef _NetworkDiscoveryState = ({bool dht, bool lsd, bool upnp, bool natpmp});

/// 内置 libtorrent 引擎的 app 侧宿主：拥有**常驻**引擎 + 单个 session
/// （所有内置下载共享），按需派发短命 [EmbeddedTorrentBackend] 适配器给
/// 下载管线等调用方用（适配器 close 不连累会话）。
///
/// 生命周期：**首次真的要用下载后端时**懒建（见 `AppModel._ensureEmbeddedTorrentHost`），
/// AppModel 释放时 `dispose`。DLL 加载失败（未构建/缺依赖）返回 null，上层回退外接
/// qb 或静默不动作，绝不 crash 启动流程。
///
/// BUG-1053：绝不能在 app 启动时无条件 [open]。[open] 会创建 libtorrent session ——
/// 绑 6881（TCP+UDP，全网卡）并**默认开 DHT**，于是一个种子都没有的用户，只要开着
/// Fushi 就在持续收发全球 DHT 小包，把家用路由器的 NAT/conntrack 表撑爆，表现为
/// 「每隔一段时间整机网络高延迟，关掉 Fushi 就好」。能力探测请用 [probeAvailable]，
/// 它只加载 DLL、**不建 session、不碰网络**。
///
/// 反吸血：持有全局单例 [AntiLeechEngine]（共享连坐段），`sweepAntiLeech`
/// 每次把所有种子的 peer 喂进引擎判定，新增封段全量重建 libtorrent
/// ip_filter（见 [project_libtorrent_phase1b_pr227] 的阶段3 接线）。
class EmbeddedTorrentHost {
  EmbeddedTorrentHost._({
    required EmbeddedTorrentEngine engine,
    required EmbeddedTorrentSession session,
    required DownloadSaveRoots saveRoots,
    required String resumeDir,
    required int Function() clockMs,
    required bool initialDhtEnabled,
  }) : _engine = engine,
       _session = session,
       _saveRoots = saveRoots,
       _resumeDir = resumeDir,
       _clockMs = clockMs,
       _appliedNetworkDiscovery = (
         dht: initialDhtEnabled,
         lsd: false,
         upnp: false,
         natpmp: false,
       );

  final EmbeddedTorrentEngine _engine;
  final EmbeddedTorrentSession _session;
  final int Function() _clockMs;

  /// resume data 目录（`<计划目录>/resume`，每种子一个 `<infohash>.resume`）。
  ///
  /// TODO-1961-a：它**跟数据根走、不跟下载根走** —— resume 描述的是「哪些种子
  /// 该活着」这一 app 状态，不是下载内容本身。用户改下载目录时它不该被搬走。
  final String _resumeDir;

  /// 上次成功保存 resume 的时刻（节流基准，0 = 本次会话还没存过）。
  int _lastResumeSaveMs = 0;

  /// resume 保存最小间隔。每 tick（20s）都全量写盘没有收益：resume 只在
  /// 「进度显著推进」后才有新信息，而崩溃丢失最多一分钟进度会由 libtorrent
  /// 启动时的文件校验补回来（校验只读盘，不重下）。
  static const Duration resumeSaveInterval = Duration(minutes: 1);

  /// 维护时钟的周期（反吸血 + 上传 / 做种策略扫描 + resume 周期落盘）。
  static const Duration maintenanceInterval = Duration(seconds: 20);

  /// 周期保存时给 native 的等待预算（毫秒）。
  ///
  /// BUG-3577 起宿主整体跑在专用工作 isolate（`embedded_torrent_worker.dart`），
  /// 这段同步等待不再冻结 UI；预算仍压在 1.5s，是因为它会顺延同一 isolate 里
  /// 排在后面的命令（列种子、暂停等）。没收齐的种子下一轮再存，盘上仍是上一轮
  /// 的 resume，不丢数据。
  static const int periodicSaveTimeoutMs = 1500;

  /// 释放 session 前最后一次保存的等待预算（毫秒）：比周期保存宽（这是最后
  /// 机会），但仍远小于 native 默认 5s。
  static const int shutdownSaveTimeoutMs = 2500;

  /// 进程退出 flush 的等待预算（毫秒）。必须落在 app 退出注册表单个回调的
  /// 硬上限（`ExitFlushRegistry.perCallbackTimeout` = 2s）之内，否则保存还没
  /// 回来进程就被 `exit(0)` 掉了，等于没存。
  static const int exitFlushSaveTimeoutMs = 1500;

  /// 是否已经按**完整**登记恢复过一次。宿主可能先于登记完整被建出来，那次
  /// open 跳过恢复；登记第一次完整时 [updateRetention] 自己补做。
  bool _hasRestored = false;
  bool get hasRestored => _hasRestored;

  /// 宿主持有的保留集合（由所有者的 [TorrentRetentionLedger] 派生后推来）。
  /// 剪枝、恢复、保存、关闭都只读它，调用方不再逐次传集合。
  TorrentRetention _retention = TorrentRetention.incomplete;
  TorrentRetention get retention => _retention;

  /// 最近一次 resume 保存的引擎回执（诊断用；从未保存过为 null）。
  FtResumeSaveResult? _lastResumeSaveResult;
  FtResumeSaveResult? get lastResumeSaveResult => _lastResumeSaveResult;

  /// 本会话是否已记过一条「首次保存成功」日志（避免每分钟刷屏）。
  bool _loggedFirstResumeSave = false;

  /// 下载根集合：[DownloadSaveRoots.active] 收新任务，历史根只参与列表过滤。
  /// TODO-1961：**非 final** —— 用户在设置里改下载目录时 [setActiveSaveRoot] 就地
  /// 换活动根，旧根降级为历史根。不能重建 host 来换根：重建 = 销毁 session =
  /// 掐断当前所有下载与做种，正是「只影响新增任务」要避免的。
  DownloadSaveRoots _saveRoots;

  /// 全局反吸血引擎（共享连坐段，见 anti_leech.dart 类 doc 建议）。用户在设置里
  /// 调开关/阈值时 [applyAntiLeechConfig] 会用新 [AntiLeechConfig] 重建它。
  AntiLeechEngine _antiLeech = AntiLeechEngine();

  /// 反吸血总开关（关时 [sweepAntiLeech] 清空 ip_filter 且不再判定）。
  bool _antiLeechEnabled = true;

  /// 当前 ip_filter 里的封段快照（避免无变化时重复 set_ip_filter）。
  Set<String> _appliedBans = <String>{};

  /// 上传/做种策略（默认开箱即关上传）。config 变更时由 AppModel 更新。
  QbConnectionConfig _uploadConfig = const QbConnectionConfig();

  /// 用户配置的会话设置。发现协议会根据实际下载/做种需求门控，但每次重新
  /// 唤醒都必须恢复用户逐项配置（不能把用户关掉的协议强行打开）。
  QbConnectionConfig _sessionConfig = const QbConnectionConfig();

  /// 当前已下发到 libtorrent 的四个发现/映射协议状态。session 创建时只可能
  /// 单独开启 DHT，其余三项由 native 明确初始化为 false。
  _NetworkDiscoveryState? _appliedNetworkDiscovery;

  /// 同步 add/resume 前的临时网络唤醒深度。必须计数而不是 bool：多个嵌套调用
  /// 不能由先结束的那一个提前关掉协议。
  int _networkWakeDepth = 0;

  /// 最近一次成功读取的 torrent 状态。native/JSON 瞬时失败不能被解释成“空
  /// session”，否则 active magnet 会被误关 DHT；失败时保留这份可靠快照。
  List<FtTorrentStatus>? _lastKnownTorrentStatuses;

  /// discovery 设置下发失败每个连续失败段只记一次，成功后复位。
  bool _loggedNetworkDiscoveryApplyFailure = false;

  /// 是否已经收到过用户会话配置。启动 open 内的首次 restore 发生在配置接管前，
  /// 必须保持静默；防御性的延迟 restore 则要像 add 一样先 wake。
  bool _hasAppliedSessionSettings = false;

  /// 老 DLL 不导出 fastResume 累计做种时长时的兼容基准（epoch ms）。它会落盘，
  /// 避免每次重启都把做种时限从零开始。
  final Map<String, int> _seedStartMs = <String, int>{};
  bool _hasLoadedSeedStarts = false;

  /// 已下发的会话级上传开关（null = 尚未下发；避免每 tick 重复 FFI）。
  /// BUG-1293：「关上传」的正确原语是会话级 unchoke 槽位清零，不是
  /// upload_mode（那是「停止下载」，正好相反）。
  bool? _appliedSessionUploadEnabled;

  /// 已下发的 per-torrent 暂停状态（做种超限/关上传时停止做种用）。
  final Map<String, bool> _appliedPaused = <String, bool>{};

  /// 已下发的单种子「上传截停」状态（fRmEhU4XIK：分享率按整个生命周期算，
  /// 下载途中达标也停上传、继续下载）。键缺失 = 本会话尚未下发：该限速会随
  /// fastResume 落盘，启动后首轮 sweep 必须对每个种子重新下发真实意图。
  final Map<String, bool> _appliedUploadBlocked = <String, bool>{};

  /// 老 DLL 缺 `ht_set_torrent_upload_blocked` 时只记一次日志。
  bool _loggedTorrentUploadBlockUnsupported = false;

  /// TODO-2481/2482：用户显式暂停的种子（infohash 小写）。与策略暂停
  /// [_appliedPaused] 分开记：[sweepUploadPolicy] 对这里的种子整体跳过，
  /// 不得替用户 resume。
  ///
  /// TODO-2482 起**跨会话持久**：落盘 `<resumeDir>/user_paused.json`
  /// （见 [readUserPausedFile]），[restoreFromResume] 加回种子后按它补
  /// pause。选宿主落盘而不是 native 保留 paused 旗标，理由：① native
  /// 「add 即开始跑」契约不动，老 DLL/新 Dart 组合行为不漂；② 引擎的
  /// paused 旗标分不清「用户按的」与「策略按的」——策略暂停恢复条件解除
  /// 后应自动 resume，混进一个旗标就没法裁决了；用户意图本来就是 app 态，
  /// 真相源在宿主。
  final Set<String> _userPaused = <String>{};

  /// TODO-2526：暂停记录里「本轮瞬时加载失败但 `.resume` 还在盘上」的部分。
  /// 与 [_userPaused]（本会话已真实按下暂停的种子）分开持有：这些种子不在
  /// session 里，无处可 pause，但用户意图仍然有效 —— 下次启动加载成功时
  /// 必须还能按暂停落。所有写盘点经 [_persistUserPaused] 把两者并集写出，
  /// 否则任何一处「拿内存集整写覆盖文件」都会把这些记录冲掉。
  ///
  /// 两个消费点（都表达「用户最新动作否决了旧暂停记录」）：
  /// - [sweepUploadPolicy]：记录的种子出现在 session 里 = 用户本会话把它
  ///   重新 add 回来了（restore 只在启动跑一次），最新意图是「跑」；
  /// - [resumeTorrentByUser]：显式恢复必须连这里的记录一起清，否则并集
  ///   写盘仍记暂停，下次启动吞掉这次恢复。
  final Set<String> _pausedAwaitingRestore = <String>{};

  /// 用户暂停集的唯一写盘出口（[_userPaused] ∪ [_pausedAwaitingRestore]）。
  void _persistUserPaused() {
    writeUserPausedFile(_resumeDir, _userPaused.union(_pausedAwaitingRestore));
  }

  /// 是否已做过一次性「清 upload_mode 残留」治愈（BUG-1293：旧版本给种子打上
  /// 的 upload_mode flag 会随 resume 复活，掐死下载；开机清一次即可）。
  bool _healedUploadMode = false;

  /// 底层 DLL 不支持上传策略原语时只记一次日志（避免每 tick 刷屏）。
  bool _loggedUploadControlUnsupported = false;

  /// 底层引擎版本串（诊断/probe 用）。
  String get libtorrentVersion => _engine.libtorrentVersion();

  /// 打开宿主。[libraryPath] 显式 DLL 路径（缺省按平台默认名搜系统路径）；
  /// [baseSavePath] 内置下载根目录（新任务落点）；[legacySavePaths] 历史下载根
  /// （用户改过下载目录时的旧根，只参与列表过滤，永不写入）；[listenInterfaces]
  /// 监听接口（默认 v4+v6 双栈 6881，与 `ht_apply_session_settings` 的端口
  /// 重设保持同形——此前建号 v4-only、改端口后才双栈，同一开关两种行为；
  /// 端口占用时 libtorrent 自行回退）；[clockMs]
  /// 单调毫秒时钟注入（反吸血引擎判定基准，测试可注入假时钟）。
  /// 任何失败（DLL 加载 / session 创建）返回 null。
  static EmbeddedTorrentHost? open({
    String? libraryPath,
    required String baseSavePath,
    Iterable<String> legacySavePaths = const <String>[],
    required String resumeDir,
    TorrentRetention retention = TorrentRetention.incomplete,
    String listenInterfaces = '0.0.0.0:6881,[::]:6881',
    bool enableDht = true,
    int Function()? clockMs,
  }) {
    // 可选库（缺库回退外接 qBittorrent）：加载不了就没有内置引擎，原因由 [probeCapabilities] 留档。
    final EmbeddedTorrentEngine? engine = EmbeddedTorrentEngine.tryOpen(
      libraryPath: libraryPath,
    );
    if (engine == null) return null;
    final EmbeddedTorrentSession? session = EmbeddedTorrentSession.open(
      engine,
      listenInterfaces: listenInterfaces,
      enableDht: enableDht,
    );
    if (session == null) return null;
    final EmbeddedTorrentHost host = EmbeddedTorrentHost._(
      engine: engine,
      session: session,
      saveRoots: DownloadSaveRoots(
        active: baseSavePath,
        legacy: legacySavePaths,
      ),
      resumeDir: resumeDir,
      clockMs: clockMs ?? _defaultClockMs,
      initialDhtEnabled: enableDht,
    );
    // TODO-1961-a：会话一建起来就把上次的种子加回来（续传 + 继续做种）。
    // [retention] 是持有登记派生的保留集合：用户删掉的任务不能靠残留的 resume
    // 文件复活成一个 UI 里看不见、却在偷偷做种的种子；登记不完整时不恢复。
    host.updateRetention(retention);
    return host;
  }

  static int _defaultClockMs() => DateTime.now().millisecondsSinceEpoch;

  /// 仅测试用：用现成 engine/session（可为 fromLookup 假绑定）构造宿主，
  /// 跳过 DLL 加载与 resume 恢复。存在的理由与
  /// `apply_limits_local_peers_test` 相同：要 DLL 的用例在 CI 整组 skip，
  /// 上传策略「绝不下发 upload_mode、关上传走 unchoke/pause」这条命脉
  /// （BUG-1293）必须有任何环境都会跑的用例守着。
  @visibleForTesting
  static EmbeddedTorrentHost forTesting({
    required EmbeddedTorrentEngine engine,
    required EmbeddedTorrentSession session,
    required String baseSavePath,
    required String resumeDir,
    int Function()? clockMs,
  }) {
    return EmbeddedTorrentHost._(
      engine: engine,
      session: session,
      saveRoots: DownloadSaveRoots(active: baseSavePath),
      resumeDir: resumeDir,
      clockMs: clockMs ?? _defaultClockMs,
      initialDhtEnabled: false,
    );
  }

  /// 宿主能力（DLL 符号组 + 版本串）。客户端在 UI isolate 上同步读它。
  EmbeddedTorrentHostCapabilities get capabilities =>
      EmbeddedTorrentHostCapabilities.ofEngine(_engine);

  /// 缓存的能力探测结果（DLL 只需加载一次，`DynamicLibrary` 也无法卸载）。
  static bool? _availabilityCache;
  static EmbeddedTorrentHostCapabilities? _capabilitiesCache;

  /// 内置引擎在本机是否可用——**只加载 DLL，不创建 session**（不绑端口、不起
  /// DHT、不产生任何网络流量）。
  ///
  /// BUG-1053：UI 的「内置引擎就绪」判定（下载对话框/下载页）以前是
  /// `_embeddedTorrentHost != null`，逼得 AppModel 必须在启动时就把真 session 开
  /// 起来才能让按钮可用。拆成「能力探测」与「真实会话」两件事之后，就绪判定走
  /// 这里，session 留到真的要下载时再建。
  static bool probeAvailable({String? libraryPath}) =>
      probeCapabilities(libraryPath: libraryPath) != null;

  /// [probeAvailable] 的完整形态：可用时一并带回 DLL 能力位与版本串（都是
  /// 符号查找 / 静态串，**不建 session**），不可用返回 null。下载页、详情页
  /// 的「当前后端支持暂停 / 详情吗」在工作 isolate 起来之前就要同步作答，
  /// 答案只取决于 DLL 里有没有那组符号，没必要等会话。
  static EmbeddedTorrentHostCapabilities? probeCapabilities({
    String? libraryPath,
  }) {
    final bool? cached = _availabilityCache;
    if (cached != null) return cached ? _capabilitiesCache : null;
    bool ok;
    try {
      final EmbeddedTorrentEngine engine = EmbeddedTorrentEngine.open(
        libraryPath: libraryPath,
      );
      _capabilitiesCache = EmbeddedTorrentHostCapabilities.ofEngine(engine);
      ok = true;
      _lastProbeFailure = null;
    } on Object catch (e, s) {
      // BUG-3284：加载失败的**原因**必须留下。「文件不在」与「文件在但 dlopen 因
      // 未定义符号失败」在 UI 上是同一句「缺少运行库」，以前这里把错误整个吞掉，
      // 用户上传的日志里一个字都没有，只能靠真机复现才定位到 libc++ 符号缺失。
      ok = false;
      _lastProbeFailure = e.toString();
      engineLog.log('EmbeddedTorrentHost.probeAvailable', e, s);
    }
    _availabilityCache = ok;
    return ok ? _capabilitiesCache : null;
  }

  static String? _lastProbeFailure;

  /// 最近一次 [probeAvailable] 失败时原生库加载抛出的错误文本（成功 / 未探测为
  /// null）。诊断用：区分「库不在」与「库在但链接失败」。
  static String? get lastProbeFailure => _lastProbeFailure;

  /// 仅测试用：清掉 [probeAvailable] 的缓存。
  static void resetAvailabilityProbeForTesting() {
    _availabilityCache = null;
    _capabilitiesCache = null;
    _lastProbeFailure = null;
  }

  /// 见顶层 [pruneResumeFiles]（宿主内唯一的剪枝入口）。
  int _pruneResumeFiles() =>
      pruneResumeFiles(resumeDir: _resumeDir, retention: _retention);

  /// 换上所有者最新的保留集合。登记**第一次完整**时顺带做那次被推迟的恢复
  /// （[restoreFromResume]），返回加回来的种子数；其余情况返回 0。
  int updateRetention(TorrentRetention retention) {
    _retention = retention;
    if (!retention.complete || _hasRestored) return 0;
    return restoreFromResume();
  }

  /// TODO-1961-a：把上次会话存下的种子加回来（续传 + 继续做种）。
  /// 先按 [retention] 剪枝再加载，保证被删任务的种子不会复活。
  /// 返回真正加回来的种子数。
  ///
  /// 登记不完整（[TorrentRetention.incomplete]）时**既不剪枝也不加载**：没有完整
  /// 登记就无法判断哪些 `.resume` 属于已被删掉的任务，加回来就是幽灵做种；登记
  /// 完整时 [updateRetention] 补做。
  int restoreFromResume() {
    if (!_retention.complete) {
      fushiDebugPrint(
        '[torrent] resume restore skipped: retention not complete yet',
      );
      return 0;
    }
    _pruneResumeFiles();
    _hasRestored = true;
    final bool wakeDuringRestore = _hasAppliedSessionSettings;
    if (wakeDuringRestore) {
      beginNetworkWake();
    } else {
      _lastKnownTorrentStatuses = null;
    }
    try {
      final List<String> ids = _session.loadResumeDir(_resumeDir);
      if (ids.isNotEmpty) {
        fushiDebugPrint(
          '[torrent] restored ${ids.length} torrent(s) from resume',
        );
      }
      _restoreUserPaused(ids);
      return ids.length;
    } on Object catch (e) {
      fushiDebugPrint('[torrent] resume restore failed: $e');
      return 0;
    } finally {
      if (wakeDuringRestore) endNetworkWake();
    }
  }

  /// TODO-2482：按落盘的用户暂停集把刚加回来的种子重新按下暂停。
  ///
  /// `ht_load_resume_dir` 的契约是「加回来即开始跑」（清 paused 旗标），
  /// 所以用户暂停必须在这里补执行。add 与 pause 之间种子有一瞬是跑态（可能
  /// 发出 announce），这是该方案的已知代价，换来 native 契约零变更。
  ///
  /// TODO-2526：无主记录的剪除判据是「resume 目录里是否还有对应 `.resume`
  /// 文件」（见 [retainUserPausedRecords]），**不是**「本轮是否加载成功」——
  /// 加载失败可能是瞬时的（文件被占用/坏一次），按加载结果剪会让下次成功
  /// 加载的种子以跑态复活，用户按过的暂停凭空消失。文件还在但没加载成功的
  /// 记录进 [_pausedAwaitingRestore] 保留。
  void _restoreUserPaused(List<String> restoredIds) {
    final Set<String> wanted = readUserPausedFile(_resumeDir);
    if (wanted.isEmpty) return;
    final Set<String> restored = <String>{
      for (final String id in restoredIds) id.toLowerCase(),
    };
    for (final String id in wanted) {
      if (!restored.contains(id)) continue;
      if (_session.pauseTorrent(id, pause: true)) {
        _userPaused.add(id);
      }
    }
    final Set<String> keep = retainUserPausedRecords(
      resumeDir: _resumeDir,
      wanted: wanted,
      restoredIds: restoredIds,
    );
    _pausedAwaitingRestore
      ..clear()
      ..addAll(keep.difference(restored));
    if (!const SetEquality<Object?>().equals(keep, wanted)) {
      _persistUserPaused();
    }
  }

  /// TODO-1961-a：把当前所有种子的 resume data 落盘（每 [resumeSaveInterval]
  /// 至多一次；[force] 忽略节流，退出前用）。保存后按 [retention] 剪枝，
  /// 把本轮写出的无主种子文件一并清掉；登记不完整时**只保存不剪枝**
  /// （保存是非破坏性的，剪枝不是——见 [pruneResumeFiles]）。
  ///
  /// 返回本轮实际落盘的种子数（被节流跳过时返回 null，出错返回 0）。
  /// 失败/超时/异常一律 [debugPrint]：resume 长期写不进去是「重启后所有下载
  /// 蒸发」的前兆，静默吞掉等于让用户和开发者都看不见它坏了。
  int? saveResumeSnapshot({bool force = false, int? timeoutMs}) {
    final int nowMs = _clockMs();
    if (!force &&
        _lastResumeSaveMs != 0 &&
        nowMs - _lastResumeSaveMs < resumeSaveInterval.inMilliseconds) {
      return null;
    }
    _lastResumeSaveMs = nowMs;
    final Stopwatch sw = Stopwatch()..start();
    try {
      final FtResumeSaveResult result = _session.saveResumeData(
        _resumeDir,
        timeoutMs:
            timeoutMs ??
            (force ? shutdownSaveTimeoutMs : periodicSaveTimeoutMs),
      );
      sw.stop();
      _lastResumeSaveResult = result;
      if (result.failed > 0 || result.timedOut > 0) {
        fushiDebugPrint(
          '[torrent] resume save: ${result.saved} saved, '
          '${result.failed} failed, ${result.timedOut} timed out '
          '(${sw.elapsedMilliseconds}ms)',
        );
      } else if (!_loggedFirstResumeSave && result.saved > 0) {
        _loggedFirstResumeSave = true;
        fushiDebugPrint(
          '[torrent] resume save: ${result.saved} saved '
          '(${sw.elapsedMilliseconds}ms)',
        );
      } else if (sw.elapsedMilliseconds >= 500) {
        // 工作 isolate 里卡这么久不冻 UI，但会顺延后面排队的命令，留痕。
        fushiDebugPrint(
          '[torrent] resume save took '
          '${sw.elapsedMilliseconds}ms (${result.saved} saved)',
        );
      }
      _pruneResumeFiles();
      return result.saved;
    } on Object catch (e) {
      fushiDebugPrint('[torrent] resume save threw: $e');
      return 0;
    }
  }

  /// 底层 DLL 是否支持把限速套到局域网 peer（老的预编译 DLL 没有该符号）。
  bool get supportsLocalPeerRateLimit => _session.supportsLocalPeerRateLimit;

  /// 应用用户可调的全局资源限制（速率 + 连接数）。[downloadKbps]/[uploadKbps]
  /// 单位 KB/s（0 = 不限），[maxConnections]（0 = 引擎默认）。config 变更时
  /// 由 AppModel 调用，即时生效。
  ///
  /// [limitLocalPeers] = true 时限速同时作用于局域网 peer（默认 false =
  /// libtorrent 原生行为：局域网 peer 不受限速）。底层 DLL 太旧不支持时返回
  /// false（全局限速仍已应用）。
  bool applyLimits({
    int downloadKbps = 0,
    int uploadKbps = 0,
    int maxConnections = 0,
    bool limitLocalPeers = false,
  }) {
    return _session.applyLimits(
      downloadBps: downloadKbps > 0 ? downloadKbps * 1024 : 0,
      uploadBps: uploadKbps > 0 ? uploadKbps * 1024 : 0,
      connectionsLimit: maxConnections,
      limitLocalPeers: limitLocalPeers,
    );
  }

  /// 应用内存占用设置（把 libtorrent 压进内存预算，见 [TorrentMemorySettings]）。
  /// [connectionsLimit] 传 0 时不覆盖（让用户显式 maxConnections 或 applyLimits
  /// 决定）。config 变更/启动时由 AppModel 调用。
  bool applyMemorySettings(
    TorrentMemorySettings settings, {
    int connectionsLimit = 0,
  }) {
    return _session.applyMemorySettings(
      connectionsLimit: connectionsLimit,
      maxQueuedDiskBytes: settings.maxQueuedDiskBytes,
      sendBufferWatermark: settings.sendBufferWatermark,
      maxPeerlistSize: settings.maxPeerlistSize,
    );
  }

  /// 应用会话级设置（qb 关键项：端口/DHT/LSD/UPnP/NAT-PMP/加密/匿名/活跃数/
  /// 上传槽）到常驻 session。config 变更/启动时由 AppModel 调用。
  ///
  /// BUG-1648：DHT/LSD/UPnP/NAT-PMP 不能仅凭用户配置常驻开启。这里保存用户
  /// 意图，但实际下发值还要经过 [_desiredNetworkDiscoveryState]：无未完成下载、
  /// 也无允许做种的任务时四项全部关闭，避免空闲 DHT/网关映射流量周期性冲击
  /// 家用路由器；新任务到来时再逐项恢复用户配置。
  ///
  /// native 侧会把 `maxUploadSlots > 0` 写进 unchoke_slots_limit——这会覆盖
  /// [sweepUploadPolicy] 下发的「关上传 = 0 槽位」，所以这里把已下发缓存置空，
  /// 让下一次 sweep（AppModel 在本调用之后紧接着 setUploadPolicy）重新裁决。
  bool applySessionSettings(QbConnectionConfig config) {
    _sessionConfig = config;
    _hasAppliedSessionSettings = true;
    _appliedSessionUploadEnabled = null;
    final _NetworkDiscoveryState discovery = _desiredNetworkDiscoveryState();
    final bool applied = _session.applySessionSettings(
      listenPort: config.listenPort,
      enableDht: discovery.dht,
      enableLsd: discovery.lsd,
      enableUpnp: discovery.upnp,
      enableNatpmp: discovery.natpmp,
      encPolicy: config.encryptionMode,
      anonymousMode: config.anonymousMode,
      activeDownloads: libtorrentActiveLimitArg(config.maxActiveDownloads),
      activeSeeds: libtorrentActiveLimitArg(config.maxActiveSeeds),
      maxUploadSlots: config.maxUploadSlots,
    );
    if (applied) {
      _appliedNetworkDiscovery = discovery;
      _loggedNetworkDiscoveryApplyFailure = false;
    } else {
      _logNetworkDiscoveryApplyFailure();
    }
    return applied;
  }

  /// 最近一次成功下发给 session 的 P2P 代理（null = 直连）；`_hasAppliedProxy`
  /// 为 false 表示还没下发过——新建 session 本身就是直连，所以「要直连」时
  /// 不必为此走一次 FFI（老 DLL 没这个符号也不会白报一次失败）。
  String? _appliedProxyHostPort;
  bool _appliedProxyMixed = false;
  bool _hasAppliedProxy = false;

  /// 下发 P2P 代理：[hostPort] null/空 = 直连（默认）；[mixed] true = 混合档
  /// （tracker 经代理、peer/DHT 直连；仅在有代理目标时有意义）。只在目标或
  /// 档位变化时走 FFI。
  ///
  /// 这里不 import 代理解析层——host 只认「一个 host:port 或没有」，决定「该不该
  /// 走、走哪个」是 AppModel 的事（`resolveP2pProxyHostPort`）；守卫
  /// `download_http_client_proxy_test.dart` 钉死 torrent 宿主不碰 app_proxy。
  bool applyProxy(String? hostPort, {bool mixed = false}) {
    final String trimmed = hostPort?.trim() ?? '';
    final String? target = trimmed.isEmpty ? null : trimmed;
    final bool effectiveMixed = target != null && mixed;
    if (_hasAppliedProxy &&
        _appliedProxyHostPort == target &&
        _appliedProxyMixed == effectiveMixed) {
      return true;
    }
    if (!_hasAppliedProxy && target == null) {
      _hasAppliedProxy = true;
      return true;
    }
    if (effectiveMixed && !_session.supportsProxyMode) {
      // 老 DLL 无 ht_apply_proxy_mode：engine 会降级全代理。说清降级而不是
      // 假装混合生效。
      fushiDebugPrint(
        '[torrent] mixed proxy mode unsupported by loaded library; '
        'falling back to full proxy',
      );
    }
    final bool ok = _session.applyProxy(hostPort: target, mixed: mixed);
    if (ok) {
      _hasAppliedProxy = true;
      _appliedProxyHostPort = target;
      _appliedProxyMixed = effectiveMixed;
    } else {
      fushiDebugPrint(
        '[torrent] proxy apply failed (${target ?? 'direct'}): '
        '${_session.supportsProxy ? 'native rejected' : 'library lacks ht_apply_proxy'}',
      );
    }
    return ok;
  }

  /// BUG-2950：宿主级附加 tracker（plain 字符串，通常是 fake-ip DNS 下由 DoH
  /// 解析出的 `udp://<真实IP>:<port>/announce`）。由 AppModel 经
  /// [setExtraTrackers] 下发；新任务由 [backendView] 派发的后端在 add 后追加。
  List<String> _extraTrackers = const <String>[];

  /// 当前宿主级附加 tracker（只读快照）。
  List<String> get extraTrackers => _extraTrackers;

  /// 设置宿主级附加 tracker（去重、去空白），并立即追加到 session 里现有的
  /// 每个种子（native 侧对已存在的 URL 去重，重复调用无副作用）。之后经
  /// [backendView] 新加的种子也会带上它们。私有种子由原生 `ht_add_trackers`
  /// 一律拒绝、元数据未到的先挂起再判，这里不另判。传空列表只清空记录——libtorrent
  /// 没有「撤回已加 tracker」的必要，已追加的保持原样。
  void setExtraTrackers(List<String> trackers) {
    final List<String> normalized = trackers
        .map((String value) => value.trim())
        .where((String value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
    _extraTrackers = List<String>.unmodifiable(normalized);
    if (normalized.isEmpty) return;
    final List<FtTorrentStatus>? torrents = _session.tryListTorrents();
    if (torrents == null) return;
    for (final FtTorrentStatus torrent in torrents) {
      _session.addTrackers(torrent.id, normalized);
    }
  }

  /// BUG-2950：运行期向 DHT 补节点（每项 "host:port"）。返回 native 添加的
  /// 条数；库不支持 / session 已关 / 列表为空返回 -1。
  int addDhtNodes(List<String> hostPorts) {
    if (!_session.supportsAddDhtNodes) {
      fushiDebugPrint(
        '[torrent] loaded library lacks ht_add_dht_nodes; '
        'cannot inject ${hostPorts.length} DHT node(s)',
      );
      return -1;
    }
    final int added = _session.addDhtNodes(hostPorts);
    if (added < 0 && hostPorts.isNotEmpty) {
      fushiDebugPrint(
        '[torrent] add DHT nodes failed '
        '(${hostPorts.length} candidate(s))',
      );
    }
    return added;
  }

  /// 会话协议状态（DHT 节点数、监听端口等；见
  /// [EmbeddedTorrentSession.sessionStatus] 的轮次契约）。库不支持返回 null。
  FtSessionStatus? sessionStatus() => _session.sessionStatus();

  /// 在同步 native add/resume 之前暂时唤醒发现协议。调用方必须用 finally 配对
  /// [endNetworkWake]；begin 到真正 native 操作之间不得插入 await。
  void beginNetworkWake() {
    if (_networkWakeDepth == 0) {
      // 接下来 session 可能发生 add/resume；旧快照不能用于裁决操作后的状态。
      _lastKnownTorrentStatuses = null;
    }
    _networkWakeDepth++;
    reconcileNetworkDiscoveryState();
  }

  /// 结束一次临时唤醒，并按 session 里的真实任务集合立即收回不再需要的协议。
  void endNetworkWake() {
    if (_networkWakeDepth > 0) {
      _networkWakeDepth--;
    }
    reconcileNetworkDiscoveryState();
  }

  /// 按当前任务与做种策略协调 DHT/LSD/UPnP/NAT-PMP。仅目标状态变化时走一次
  /// FFI；这个调用不会动端口或上传槽位，因此不会覆盖关上传策略。
  ///
  /// 活跃名额必须原样带上当前配置：native 每次都写名额全值（0 = libtorrent
  /// 默认），漏传就会在每次 add / resume 唤醒时把「不限 / 自定义」静默冲回
  /// 默认 3/5（HBK-AUDIT-020 修复的反面）。
  bool reconcileNetworkDiscoveryState() {
    try {
      final _NetworkDiscoveryState desired = _desiredNetworkDiscoveryState();
      if (_appliedNetworkDiscovery == desired) return true;
      final bool applied = _session.applySessionSettings(
        enableDht: desired.dht,
        enableLsd: desired.lsd,
        enableUpnp: desired.upnp,
        enableNatpmp: desired.natpmp,
        encPolicy: _sessionConfig.encryptionMode,
        anonymousMode: _sessionConfig.anonymousMode,
        activeDownloads: libtorrentActiveLimitArg(
          _sessionConfig.maxActiveDownloads,
        ),
        activeSeeds: libtorrentActiveLimitArg(_sessionConfig.maxActiveSeeds),
      );
      if (applied) {
        _appliedNetworkDiscovery = desired;
        _loggedNetworkDiscoveryApplyFailure = false;
      } else {
        _logNetworkDiscoveryApplyFailure();
      }
      return applied;
    } on Object catch (error) {
      _logNetworkDiscoveryApplyFailure(error);
      return false;
    }
  }

  _NetworkDiscoveryState _desiredNetworkDiscoveryState() {
    final bool active;
    if (_networkWakeDepth > 0) {
      active = true;
    } else {
      final List<FtTorrentStatus>? current = _session.tryListTorrents();
      if (current != null) {
        _recordTorrentStatuses(current);
        active = _hasNetworkWork(current);
      } else {
        final List<FtTorrentStatus>? lastKnown = _lastKnownTorrentStatuses;
        if (lastKnown != null) {
          active = _hasNetworkWork(lastKnown);
        } else {
          // 首次读取就失败时没有依据把协议从关切到开；保留当前状态，并只允许
          // 用户配置把某项进一步关闭。add/resume 会由 wakeDepth 明确保持开启。
          final _NetworkDiscoveryState applied =
              _appliedNetworkDiscovery ??
              const (dht: false, lsd: false, upnp: false, natpmp: false);
          return (
            dht: applied.dht && _sessionConfig.enableDht,
            lsd: applied.lsd && _sessionConfig.enableLsd,
            upnp: applied.upnp && _sessionConfig.enableUpnp,
            natpmp: applied.natpmp && _sessionConfig.enableNatpmp,
          );
        }
      }
    }
    return (
      dht: active && _sessionConfig.enableDht,
      lsd: active && _sessionConfig.enableLsd,
      upnp: active && _sessionConfig.enableUpnp,
      natpmp: active && _sessionConfig.enableNatpmp,
    );
  }

  bool _hasNetworkWork(List<FtTorrentStatus> torrents) {
    final int nowMs = _clockMs();
    for (final FtTorrentStatus torrent in torrents) {
      final String id = torrent.id.toLowerCase();
      if (_userPaused.contains(id)) continue;
      if (!torrent.isFinished) return true;
      final bool allowSeeding = shouldAllowUpload(
        _uploadConfig,
        TorrentUploadMetrics(
          isSeeding: torrent.isFinished,
          uploaded: torrent.uploaded,
          downloaded: torrent.downloaded,
          seedingElapsedMs: _seedingElapsedMs(torrent, nowMs),
        ),
      );
      if (allowSeeding) return true;
    }
    return false;
  }

  int _seedingElapsedMs(FtTorrentStatus torrent, int nowMs) {
    if (torrent.seedingDurationSeconds >= 0) {
      return torrent.seedingDurationSeconds * 1000;
    }
    _ensureSeedStartsLoaded();
    final String id = torrent.id.toLowerCase();
    if (torrent.isFinished && !_seedStartMs.containsKey(id)) {
      _seedStartMs[id] = nowMs;
      _persistSeedStarts();
    }
    final int? startMs = _seedStartMs[id];
    if (startMs == null || nowMs <= startMs) return 0;
    return nowMs - startMs;
  }

  void _ensureSeedStartsLoaded() {
    if (_hasLoadedSeedStarts) return;
    _hasLoadedSeedStarts = true;
    _seedStartMs.addAll(_readSeedStarts(_resumeDir));
  }

  void _recordTorrentStatuses(List<FtTorrentStatus> torrents) {
    _lastKnownTorrentStatuses = List<FtTorrentStatus>.unmodifiable(torrents);
    _ensureSeedStartsLoaded();
    final Set<String> live = <String>{
      for (final FtTorrentStatus torrent in torrents) torrent.id.toLowerCase(),
    };
    final int before = _seedStartMs.length;
    _seedStartMs.removeWhere((String id, int _) => !live.contains(id));
    if (_seedStartMs.length != before) _persistSeedStarts();
  }

  void _persistSeedStarts() {
    _writeSeedStarts(_resumeDir, _seedStartMs);
  }

  void _logNetworkDiscoveryApplyFailure([Object? error]) {
    if (_loggedNetworkDiscoveryApplyFailure) return;
    _loggedNetworkDiscoveryApplyFailure = true;
    fushiDebugPrint(
      '[torrent] network discovery settings apply failed'
      '${error == null ? '' : ': $error'}; will retry',
    );
  }

  /// 用配置里的反吸血开关/阈值重建反吸血引擎（丢弃旧封禁状态，会自然重建）。
  /// 总开关关时下一次 [sweepAntiLeech] 会清空 ip_filter。config 变更时调用。
  void applyAntiLeechConfig(QbConnectionConfig config) {
    _antiLeechEnabled = config.antiLeechEnabled;
    _antiLeech = AntiLeechEngine(
      config: AntiLeechConfig(
        banByProgressUploaded: config.banProgressCheat,
        banByRelativeProgressUploaded: config.banRelativeProgressCheat,
        maxIpPortCount: config.maxIpPortCount,
        banTimeMs: config.banTimeMinutes > 0
            ? config.banTimeMinutes * 60 * 1000
            : 0,
      ),
    );
  }

  /// 整份替换「不给上传」名单（空 = 清空）。名单来自订阅
  /// （`UploadBlocklistFeed`），与 [AntiLeechEngine] 的封禁分开：它不断开连接，
  /// 仍可从名单里的 peer 下载；地址从名单里消失就自动恢复。
  bool setUploadBlocklist(List<String> cidrs) =>
      _session.setUploadBlocklist(cidrs);

  /// 派发一个短命后端适配器（共享常驻 session；其 close 不销毁会话）。
  /// 供下载管线 / 改名移动等调用方按需取用。
  ///
  /// TODO-2481：暂停状态的真相在本宿主（适配器每 tick 重建，自持状态活
  /// 不过一轮），暂停/恢复/显示查询经 [EmbeddedPauseControl] 回注宿主。
  EmbeddedTorrentBackend backendView({
    TrackerSubscriptionService? trackerSubscriptionService,
    bool autoAddTrackerSubscription = false,
    String trackerSubscriptionUrl = '',
  }) {
    return EmbeddedTorrentBackend(
      session: _session,
      saveRoots: _saveRoots,
      closesSession: false,
      pauseControl: EmbeddedPauseControl(
        available: () => supportsPauseControl,
        pause: pauseTorrentByUser,
        resume: resumeTorrentByUser,
        isPaused: isTorrentPausedForDisplay,
      ),
      beginNetworkWake: beginNetworkWake,
      endNetworkWake: endNetworkWake,
      reconcileNetworkDiscovery: reconcileNetworkDiscoveryState,
      trackerSubscriptionService: trackerSubscriptionService,
      autoAddTrackerSubscription: autoAddTrackerSubscription,
      trackerSubscriptionUrl: trackerSubscriptionUrl,
      extraTrackers: () => _extraTrackers,
    );
  }

  /// TODO-2481：底层 DLL 是否具备 per-torrent 暂停/恢复原语
  /// （与上传策略同一组符号；老随包 DLL 没有）。
  bool get supportsPauseControl => _session.supportsUploadControl;

  /// TODO-2481：用户显式暂停一个种子（清 auto_managed 再 pause，
  /// 否则队列管理器会自动恢复）。成功后记入 [_userPaused]。
  bool pauseTorrentByUser(String infoHash) {
    final String id = infoHash.toLowerCase();
    if (!_session.pauseTorrent(id, pause: true)) return false;
    _userPaused.add(id);
    // TODO-2482：用户暂停跨会话持久（真相源在宿主，落盘随 fastResume 目录）。
    _persistUserPaused();
    reconcileNetworkDiscoveryState();
    return true;
  }

  /// TODO-2481：用户显式恢复。同时清掉策略暂停记录 [_appliedPaused]，
  /// 让 [sweepUploadPolicy] 下一轮重新裁决 —— 做种超限的种子会被策略再次
  /// 暂停，这是策略语义使然，不是抢用户的手。
  bool resumeTorrentByUser(String infoHash) {
    final String id = infoHash.toLowerCase();
    beginNetworkWake();
    try {
      if (!_session.pauseTorrent(id, pause: false)) return false;
      _userPaused.remove(id);
      // TODO-2526：该种子可能带着 awaiting 暂停记录（启动瞬时加载失败）又被
      // 用户重新 add 进 session —— 显式恢复必须两处记录都清，否则并集写盘
      // 仍记暂停，下次启动把用户这次恢复吞掉、强制按回暂停。
      _pausedAwaitingRestore.remove(id);
      _appliedPaused.remove(id);
      _persistUserPaused();
      return true;
    } finally {
      endNetworkWake();
    }
  }

  /// TODO-2481：该种子当前是否处于（用户或策略）暂停态。native 的
  /// state_label 不导出 paused（libtorrent 里 paused 是 flag 不是 state），
  /// 快照层据此把 state 覆写成 pausedDL/pausedUP 供 UI 显示。
  bool isTorrentPausedForDisplay(String infoHash) {
    final String id = infoHash.toLowerCase();
    return _userPaused.contains(id) || _appliedPaused[id] == true;
  }

  /// 当前下载根集合（活动根 + 历史根）。诊断/设置页展示用。
  DownloadSaveRoots get saveRoots => _saveRoots;

  /// TODO-1961：用户在设置里改下载目录时就地换活动根 —— **只影响之后新增的任务**。
  /// 已在跑的种子保持各自的 savePath 不动（不 move_storage、不重建 session），
  /// 旧根降级为历史根后仍被 [EmbeddedTorrentBackend.listTorrents] 认得，
  /// 下载页不会因为改目录而丢任务。
  void setActiveSaveRoot(String newActiveRoot) {
    _saveRoots = _saveRoots.withActive(newActiveRoot);
  }

  /// 维护时钟的一拍（工作 isolate 按 [maintenanceInterval] 自己打拍，见
  /// `embedded_torrent_worker.dart`）：反吸血封禁、上传 / 做种策略各扫一轮（做种时长 /
  /// 分享率上限只能靠周期扫描兑现），再按保留集合周期落一次 resume（自身按
  /// [resumeSaveInterval] 节流，进程被强杀也不丢续传进度）。
  ///
  /// 时钟由宿主自己持有，不挂在 app 或服务端的任何服务上：以前 app 由旧下载服务的
  /// tick 驱动、服务端另起一个定时器（BUG-5160 之前服务端根本没有），两份时钟各自
  /// 漏一样就是一类分叉 bug。三步各自兜错，一步失败不连累另两步。
  void runMaintenance() {
    sweepAntiLeech();
    sweepUploadPolicy();
    saveResumeSnapshot();
  }

  /// 反吸血扫描：遍历所有种子的 peer，喂进 [AntiLeechEngine] 判定，
  /// 若封段集较上次有变化则全量重建 libtorrent ip_filter。返回本轮新增
  /// 封禁的 peer 数（诊断用）。异常静默吞（不打断下载轮询）。
  int sweepAntiLeech() {
    try {
      // 总开关关：清掉可能残留的 ip_filter 封段，之后不判定。
      if (!_antiLeechEnabled) {
        if (_appliedBans.isNotEmpty && _session.applyIpFilter(<String>{})) {
          _appliedBans = <String>{};
        }
        return 0;
      }
      final int nowMs = _clockMs();
      int newlyBanned = 0;
      for (final FtTorrentStatus t in _session.listTorrents()) {
        final List<FtPeerInfo>? peers = _session.torrentPeers(t.id);
        if (peers == null || peers.isEmpty) continue;
        final TorrentContext ctx = TorrentContext(
          infoHash: t.id,
          totalSize: t.total,
          completedSize: t.done,
          isSeeding: t.isSeeding,
        );
        final List<PeerSnapshot> snapshots = <PeerSnapshot>[
          for (final FtPeerInfo pi in peers)
            PeerSnapshot(
              ip: pi.ip,
              peerId: pi.peerId,
              client: pi.client,
              reportedProgress: pi.progress,
              totalUpload: pi.totalUpload,
              totalDownload: pi.totalDownload,
              port: pi.port,
              uploadSpeed: pi.upSpeed,
              peerInterested: pi.remoteInterested,
            ),
        ];
        final Map<String, BanVerdict> verdicts = _antiLeech.evaluate(
          snapshots,
          ctx,
          nowMs: nowMs,
        );
        newlyBanned += verdicts.values.where((BanVerdict v) => v.banned).length;
      }
      // 抄 ClientBlocker banTime：清理到期封段（banTimeMs>0 时生效）→ 变化随
      // 下面的 setEquals 比较自然触发 ip_filter 重建。
      _antiLeech.pruneExpired(nowMs);
      final Set<String> bans = _antiLeech.bannedCidrs;
      if (!_setEquals(bans, _appliedBans)) {
        if (_session.applyIpFilter(bans)) {
          _appliedBans = Set<String>.from(bans);
        }
      }
      return newlyBanned;
    } on Object {
      return 0;
    }
  }

  /// 把一份完整的内置引擎配置按序铺到会话：限速 / 连接数 → 内存预算 → 会话级设置
  /// （端口 / 发现协议 / 加密 / 活跃数 / 上传槽）→ 反吸血 → 上传 / 做种策略。app 与
  /// 无头服务端共用这一处（BUG-5160）。
  ///
  /// 整套在**一次调用里**跑完：工作 isolate 的维护时钟（[runMaintenance]）与命令排在
  /// 同一条队列上，拆成多条命令投递时，一拍维护可能插在中间，按半新半旧的配置扫一轮
  /// （[applySessionSettings] 已把上传开关缓存置空、[setUploadPolicy] 还没到）。打开时
  /// 由工作 isolate 在开始打维护拍子**之前**调用一次（[EmbeddedTorrentHostOpenArgs.config]），
  /// 宿主从不按默认配置跑策略（BUG-6236）。
  ///
  /// [totalRamMb] 用于推导内存预算（0 = 探不到，按保守预算）。
  void applyConfig(QbConnectionConfig config, {required int totalRamMb}) {
    applyLimits(
      downloadKbps: config.downloadLimitKbps,
      uploadKbps: config.uploadLimitKbps,
      maxConnections: config.maxConnections,
      limitLocalPeers: config.limitLocalPeers,
    );
    // 用户显式设了 maxConnections 就不用内存预算的连接数覆盖它（传 0）。
    final TorrentMemorySettings mem = computeTorrentMemorySettings(
      memoryLimitMb: config.memoryLimitMb,
      totalRamMb: totalRamMb,
    );
    applyMemorySettings(
      mem,
      connectionsLimit: config.maxConnections > 0 ? 0 : mem.connectionsLimit,
    );
    // 顺序有依赖：applySessionSettings 会把已下发的上传开关缓存置空（native 可能
    // 改写 unchoke 槽位），必须紧跟一次 setUploadPolicy 重新裁决。
    applySessionSettings(config);
    applyAntiLeechConfig(config);
    setUploadPolicy(config);
  }

  /// 更新上传/做种策略并立即重扫一次让新策略生效（用户在设置里改上传开关/
  /// 做种上限时由 AppModel 调用）。
  void setUploadPolicy(QbConnectionConfig config) {
    _uploadConfig = config;
    sweepUploadPolicy();
  }

  /// 上传/做种策略扫描（BUG-1293 重写）。
  ///
  /// 旧实现把「不上传」翻译成 per-torrent `setUploadMode(enabled: false)`，而
  /// libtorrent 的 `upload_mode` flag 语义是「不再发出 piece 请求」= **停止
  /// 下载**——默认关上传的用户所有种子在 add 后一个 tick 内下载速率归零。
  ///
  /// 现映射（policy 本身不变，见 [shouldAllowUpload]）：
  /// - **会话级**：总开关 [QbConnectionConfig.uploadEnabled] 关 →
  ///   [EmbeddedTorrentSession.setUnchokeSlots] 清零（不给任何 peer unchoke
  ///   槽位 = 停止上传 payload；我们的下载请求是协议消息，不受影响）。开 →
  ///   还原为用户的 maxUploadSlots（未设则 libtorrent 默认）。
  /// - **per-torrent 停上传**（fRmEhU4XIK）：总开关开、但分享率（整个生命周期
  ///   累计）或做种时长达到上限 → [EmbeddedTorrentSession.setTorrentUploadBlocked]
  ///   ——下载中的种子也照停上传、继续下载；条件解除 → 清除。
  /// - **per-torrent 暂停**：做种（isFinished）超时/分享率达标/总开关关 →
  ///   [EmbeddedTorrentSession.pauseTorrent]（数据已完整，暂停只停做种，
  ///   与 qb 到达分享率后暂停同语义）；条件解除 → resume。
  ///   **绝不 pause 未完成的种子**（那才是真的掐死下载）。
  ///
  /// 老 DLL 没有新原语时整体降级为不动作（宁可上传也不掐下载），只记一次日志。
  /// 每个维护时钟节拍（[runMaintenance]）调用一次；仅状态变化时下发 FFI。异常静默吞。
  /// 返回本轮实际改变的对象数（会话开关算 1，每个种子算 1）。
  int sweepUploadPolicy() {
    try {
      final int nowMs = _clockMs();
      int changed = 0;

      // 一次性治愈：清掉旧版本/旧 resume 打在种子上的 upload_mode 残留
      // （新旧 DLL 对 enabled: true 都是「只清 flag」，幂等且无副作用）。
      if (!_healedUploadMode) {
        if (_session.setUploadMode(enabled: true)) {
          _healedUploadMode = true;
        }
      }

      if (!_session.supportsUploadControl) {
        if (!_loggedUploadControlUnsupported) {
          _loggedUploadControlUnsupported = true;
          fushiDebugPrint(
            '[torrent] upload policy skipped: bundled DLL lacks '
            'ht_set_unchoke_slots/ht_pause_torrent (upload stays enabled; '
            'downloads unaffected)',
          );
        }
        return 0;
      }

      // ① 会话级总开关。
      final bool uploadEnabled = _uploadConfig.uploadEnabled;
      if (_appliedSessionUploadEnabled != uploadEnabled) {
        final int slots = uploadEnabled
            ? (_uploadConfig.maxUploadSlots > 0
                  ? _uploadConfig.maxUploadSlots
                  : -1)
            : 0;
        if (_session.setUnchokeSlots(slots)) {
          _appliedSessionUploadEnabled = uploadEnabled;
          changed++;
        }
      }

      // ② per-torrent：只对已完成（做种）种子暂停/恢复。状态读取失败与
      // “成功为空”必须区分；失败时保留现状，下一轮重试。
      final List<FtTorrentStatus>? torrents = _session.tryListTorrents();
      if (torrents == null) return changed;
      _recordTorrentStatuses(torrents);
      final Set<String> live = <String>{};
      for (final FtTorrentStatus t in torrents) {
        live.add(t.id);
        // TODO-2481：用户显式暂停的种子策略整体跳过 —— 既不重复 pause，
        // 也绝不替用户 resume（否则下一 tick 就把用户按下的暂停偷偷抢回）。
        if (_userPaused.contains(t.id)) continue;
        final bool allow = shouldAllowUpload(
          _uploadConfig,
          TorrentUploadMetrics(
            isSeeding: t.isFinished,
            uploaded: t.uploaded,
            downloaded: t.downloaded,
            seedingElapsedMs: _seedingElapsedMs(t, nowMs),
          ),
        );
        // fRmEhU4XIK：上限（分享率 / 做种时长）触发 = 单种子停上传。总开关
        // 关时会话级 unchoke=0 已经覆盖，不再逐种子下发；下载中的种子只能
        // 走这条（绝不 pause），已完成的种子另外 pause 停做种。
        changed += _applyTorrentUploadBlocked(
          t.id,
          blocked: _uploadConfig.uploadEnabled && !allow,
        );
        if (!t.isFinished) continue;
        final bool wantPaused = !allow;
        if (_appliedPaused[t.id] != wantPaused) {
          if (_session.pauseTorrent(t.id, pause: wantPaused)) {
            _appliedPaused[t.id] = wantPaused;
            changed++;
          }
        }
      }
      // 清理已移除种子的残留状态。
      _appliedPaused.removeWhere((String k, bool v) => !live.contains(k));
      _appliedUploadBlocked.removeWhere(
        (String k, bool v) => !live.contains(k),
      );
      final int pausedBefore = _userPaused.length;
      _userPaused.removeWhere((String k) => !live.contains(k));
      // TODO-2526：awaiting 记录的种子出现在 live 里 = 用户本会话把它重新
      // add 回来了（restore 只在启动跑一次，不会二次入 session）——最新
      // 意图是「跑」，旧暂停记录随之作废。不清的话它整个会话跑态、下次
      // 启动却被按回暂停，吞掉用户的重新添加。
      final int awaitingBefore = _pausedAwaitingRestore.length;
      _pausedAwaitingRestore.removeWhere(live.contains);
      // 种子被删掉时把它的用户暂停记录一并从盘上剪掉（与内存同步）。
      // 只剪 [_userPaused]（本会话在 session 里出现过的）；不在 live 里的
      // [_pausedAwaitingRestore] 记录不能据此误剪，它们的去留由下次启动
      // 的 .resume 文件存在性裁决。
      if (_userPaused.length != pausedBefore ||
          _pausedAwaitingRestore.length != awaitingBefore) {
        _persistUserPaused();
      }
      return changed;
    } on Object {
      return 0;
    } finally {
      // BUG-1648：状态推进到完成、策略到达做种上限、最后一个任务被暂停后，
      // 最迟在本轮维护 tick 关闭发现/映射协议。老 DLL 缺上传暂停原语时也必须
      // 执行——协议门控只依赖用户策略，不能被 native 的旧 paused 状态误导。
      reconcileNetworkDiscoveryState();
    }
  }

  /// 单种子上传截停的幂等下发（仅状态变化时跨 FFI）。返回改变数（0/1）。
  /// 老 DLL 无该原语时整体不动作并记一次日志：下载阶段达标的种子继续上传，
  /// 做种阶段仍由 pause 截停。
  int _applyTorrentUploadBlocked(String id, {required bool blocked}) {
    if (_appliedUploadBlocked[id] == blocked) return 0;
    if (!_session.supportsTorrentUploadBlock) {
      if (!_loggedTorrentUploadBlockUnsupported) {
        _loggedTorrentUploadBlockUnsupported = true;
        fushiDebugPrint(
          '[torrent] per-torrent upload block skipped: bundled '
          'DLL lacks ht_set_torrent_upload_blocked (ratio limit only stops '
          'seeding, not uploads during download)',
        );
      }
      return 0;
    }
    if (!_session.setTorrentUploadBlocked(id, blocked: blocked)) return 0;
    _appliedUploadBlocked[id] = blocked;
    return 1;
  }

  static bool _setEquals(Set<String> a, Set<String> b) {
    if (a.length != b.length) return false;
    for (final String e in a) {
      if (!b.contains(e)) return false;
    }
    return true;
  }

  /// 进程退出前的最后一次 resume 保存（app 退出注册表调用）。**不关 session**：
  /// 进程马上 `exit(0)`，libtorrent 析构还会等 tracker 的 stopped announce，
  /// 白白吃掉退出预算；要的只是把最新 resume 写穿。
  int? flushResumeForExit() =>
      saveResumeSnapshot(force: true, timeoutMs: exitFlushSaveTimeoutMs);

  /// 释放常驻 session（数据根迁移 / AppModel 释放时）。
  ///
  /// TODO-1961-a：关 session **之前**强制存一次 resume —— 这是「下次启动能
  /// 续传/继续做种」的最后一道保存点，节流在这里必须让路（[force]）。
  ///
  /// 幂等。保存抛错也照样关 session：这是 session 的最后一个释放点（工作
  /// isolate 退出前的兜底也走这里），漏关 = 监听端口 / DHT / 文件句柄留在进程
  /// 里直到退出。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    try {
      saveResumeSnapshot(force: true);
    } finally {
      _session.close();
    }
  }

  bool _disposed = false;
}

/// TODO-1961-a：resume 目录里**无主**（不在 [retention] 里）的文件全删，返回删除数。
///
/// 唯一的剪枝入口（load 与 save 之后都走它）—— 持有登记是真相源，resume
/// 目录只是它的落盘镜像。不剪枝的后果很具体：用户删掉一个下载任务后，残留的
/// `.resume` 会在下次启动把种子加回来，UI 里看不见它，却在后台占带宽做种。
///
/// **登记不完整（[TorrentRetention.incomplete]）→ 拒绝剪枝，返回 -1。**
/// 必须能与「真的一个持有者都没有」（完整的空集合 → 全删，合法）区分开：把两者
/// 混为一谈，启动竞态里一次「还没加载完」的剪枝就会用空集合删光用户所有
/// `.resume`（= 全部下载/做种任务永久蒸发，且 UI 上无声无息）。
///
/// 顶层函数而非 [EmbeddedTorrentHost] 私有方法，是为了让这条不变量能在**没有
/// 原生 DLL 的环境**（含 CI）里被直接测到——host 的行为层用例要 DLL，永远 skip。
///
/// 单个文件删不掉不影响其它；目录不存在返回 0。
///
/// [TorrentRetention] 内部一律小写（infohash 的大小写只是书写差异）。
int pruneResumeFiles({
  required String resumeDir,
  required TorrentRetention retention,
}) {
  final Set<String>? keep = retention.keep;
  if (keep == null) {
    fushiDebugPrint('[torrent] resume prune refused: retention not complete');
    return -1;
  }
  int removed = 0;
  try {
    final Directory dir = Directory(resumeDir);
    if (!dir.existsSync()) return 0;
    for (final FileSystemEntity entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.resume')) continue;
      final String id = p.basenameWithoutExtension(entity.path).toLowerCase();
      if (keep.contains(id)) continue;
      try {
        entity.deleteSync();
        removed++;
      } on FileSystemException catch (e) {
        fushiDebugPrint('[torrent] resume prune failed for ${entity.path}: $e');
      }
    }
  } on FileSystemException catch (e) {
    fushiDebugPrint('[torrent] resume prune aborted: $e');
    return removed;
  }
  return removed;
}

/// 老 DLL 不导出 `seeding_duration` 时的做种起点兼容文件。新 DLL 始终以
/// fastResume 的累计秒数为准，不依赖此文件。
const String _kSeedStartsFileName = 'seed_starts.json';

Map<String, int> _readSeedStarts(String resumeDir) {
  try {
    final File file = File(p.join(resumeDir, _kSeedStartsFileName));
    if (!file.existsSync()) return <String, int>{};
    final Object? decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) return <String, int>{};
    return <String, int>{
      for (final MapEntry<Object?, Object?> entry in decoded.entries)
        if (entry.key is String &&
            entry.key.toString().isNotEmpty &&
            entry.value is num &&
            (entry.value! as num).toInt() >= 0)
          entry.key.toString().toLowerCase(): (entry.value! as num).toInt(),
    };
  } on Object catch (error) {
    fushiDebugPrint('[torrent] seed starts read failed: $error');
    return <String, int>{};
  }
}

void _writeSeedStarts(String resumeDir, Map<String, int> starts) {
  try {
    final Directory dir = Directory(resumeDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final String target = p.join(resumeDir, _kSeedStartsFileName);
    final File tmp = File('$target.tmp');
    final List<String> ids = starts.keys.toList()..sort();
    tmp.writeAsStringSync(
      jsonEncode(<String, int>{
        for (final String id in ids) id.toLowerCase(): starts[id]!,
      }),
      flush: true,
    );
    tmp.renameSync(target);
  } on Object catch (error) {
    fushiDebugPrint('[torrent] seed starts write failed: $error');
  }
}

/// TODO-2482：用户暂停集落盘文件名（放 resume 目录旁，跟数据根走 ——
/// 它和 fastResume 一样描述「哪些种子该处于什么态」这一 app 状态）。
const String kUserPausedFileName = 'user_paused.json';

/// 读用户暂停集（`<resumeDir>/user_paused.json`，JSON 字符串数组，
/// infohash 小写）。文件不存在/坏 JSON 返回空集 —— 暂停态丢了顶多是
/// 种子恢复跑（用户可再按一次），不是数据损坏，不值得为它失败。
///
/// 顶层函数而非宿主私有方法：与 [pruneResumeFiles] 同理，让这条持久化
/// 契约能在没有原生 DLL 的环境（含 CI）被直接测到。
Set<String> readUserPausedFile(String resumeDir) {
  try {
    final File file = File(p.join(resumeDir, kUserPausedFileName));
    if (!file.existsSync()) return <String>{};
    final Object? json = jsonDecode(file.readAsStringSync());
    if (json is! List) return <String>{};
    return <String>{
      for (final Object? id in json)
        if (id is String && id.isNotEmpty) id.toLowerCase(),
    };
  } on Object catch (e) {
    fushiDebugPrint('[torrent] user paused read failed: $e');
    return <String>{};
  }
}

/// TODO-2526：重启恢复时用户暂停集里哪些记录该保留。
///
/// 判据：种子本轮真的加回来了（在 [restoredIds] 里），**或** resume 目录里
/// 还有它的 `<infohash>.resume` 文件。后者覆盖「瞬时加载失败」——文件还在
/// 说明任务没被删，暂停意图必须保留到下次成功加载；只有文件已不存在
/// （计划已删/已被剪枝）才是真无主。
///
/// 顶层函数而非宿主私有方法：与 [pruneResumeFiles] 同理，让这条不变量能在
/// 没有原生 DLL 的环境（含 CI）被直接测到。比对一律小写归一。
Set<String> retainUserPausedRecords({
  required String resumeDir,
  required Set<String> wanted,
  required Iterable<String> restoredIds,
}) {
  final Set<String> restored = <String>{
    for (final String id in restoredIds) id.toLowerCase(),
  };
  return <String>{
    for (final String id in wanted)
      if (restored.contains(id.toLowerCase()) ||
          File(p.join(resumeDir, '${id.toLowerCase()}.resume')).existsSync())
        id.toLowerCase(),
  };
}

/// 原子写用户暂停集（先写 `.tmp` 再 rename，与 native resume 落盘同姿态，
/// 绝不留半个文件）。失败 [debugPrint] 不抛（下一次状态变更会再写）。
void writeUserPausedFile(String resumeDir, Set<String> infoHashes) {
  try {
    final Directory dir = Directory(resumeDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final String target = p.join(resumeDir, kUserPausedFileName);
    final File tmp = File('$target.tmp');
    tmp.writeAsStringSync(
      jsonEncode(<String>[
        for (final String id in infoHashes) id.toLowerCase(),
      ]),
      flush: true,
    );
    tmp.renameSync(target);
  } on Object catch (e) {
    fushiDebugPrint('[torrent] user paused write failed: $e');
  }
}

/// 活跃名额配置值 → `ht_apply_session_settings` 的入参（BUG-5160）。
///
/// native 每次都写全值：`> 0` 原值、`0` = libtorrent 默认（取
/// `lt::default_settings()`，从「不限 / 自定义」热切回 0 也真恢复默认，
/// HBK-AUDIT-020）、`< 0` = 不限。「不限」（负数，见
/// [QbConnectionConfig.activeLimitUnlimited]）仍换成 int32 最大值下发：
/// libtorrent 读这两项时本来就把负数映射成 int 最大值，两者等价，且老 DLL
/// （`<= 0` 不写）也走 `> 0` 分支生效。0 原样传。
int libtorrentActiveLimitArg(int configured) =>
    configured < 0 ? 0x7fffffff : configured;

/// 平台默认内置 DLL 路径解析：flutter runner 把 native 依赖放在可执行文件
/// 旁（Windows）。阶段2 未接进 windows runner 前，这里返回 null 让
/// [EmbeddedTorrentHost.open] 走系统搜索路径（或由调用方显式传 libraryPath）。
String? defaultEmbeddedTorrentLibraryPath() {
  if (Platform.isWindows) {
    // runner 集成后 DLL 与 fushi.exe 同目录，DynamicLibrary 按名即可命中；
    // 此处不硬编码 build 产物路径（那是 standalone 测试的事）。
    return null;
  }
  return null;
}

/// 宿主的不变能力：DLL 符号组 + 版本串。跨 isolate 发送，UI isolate 同步读。
@immutable
class EmbeddedTorrentHostCapabilities {
  const EmbeddedTorrentHostCapabilities({
    required this.libtorrentVersion,
    required this.supportsLocalPeerRateLimit,
    required this.supportsPauseControl,
    required this.supportsDetailInfo,
    required this.supportsProxy,
    required this.supportsProxyMode,
    required this.supportsAddDhtNodes,
  });

  /// 从已加载的引擎读出（只查符号与静态版本串，不建 session）。
  factory EmbeddedTorrentHostCapabilities.ofEngine(
    EmbeddedTorrentEngine engine,
  ) {
    final FushiTorrentBindings b = engine.bindings;
    String version;
    try {
      version = engine.libtorrentVersion();
    } on ArgumentError {
      version = ''; // 缺版本符号的库（只在假绑定里出现）：版本未知。
    }
    return EmbeddedTorrentHostCapabilities(
      libtorrentVersion: version,
      supportsLocalPeerRateLimit: b.hasApplyLimitsEx,
      supportsPauseControl: b.hasUploadControl,
      supportsDetailInfo: b.hasDetailInfo,
      supportsProxy: b.hasApplyProxy,
      supportsProxyMode: b.hasApplyProxyMode,
      supportsAddDhtNodes: b.hasAddDhtNodes,
    );
  }

  final String libtorrentVersion;
  final bool supportsLocalPeerRateLimit;
  final bool supportsPauseControl;
  final bool supportsDetailInfo;

  /// 本组符号探测结果对应的后端能力（宿主代理、能力探测共用这一个换算）。
  TorrentBackendCapabilities get backendCapabilities =>
      TorrentBackendCapabilities.probed(
        pauseControl: supportsPauseControl,
        detail: supportsDetailInfo,
      );
  final bool supportsProxy;
  final bool supportsProxyMode;
  final bool supportsAddDhtNodes;
}

/// 内置引擎的 fast-resume 目录 [resumeDir] 里可能有种子（同步、只看文件名，不建
/// session、不加载引擎）：目录不存在 → false；有 `.resume` 文件 → true；读不了（权限 /
/// IO 错误）→ true，说不清就当可能有（宿主的
/// `EmbeddedTorrentBackendSource.holdsTorrents` 用它判「要不要把内置引擎算进已有内容」，
/// 漏算会让整理文件名把在做种的文件当普通文件改名）。
bool embeddedTorrentResumeDirMayHoldTorrents(String resumeDir) {
  final Directory dir = Directory(resumeDir);
  if (!dir.existsSync()) return false;
  try {
    return dir
        .listSync(followLinks: false)
        .any(
          (FileSystemEntity e) =>
              e is File && e.path.endsWith(kEmbeddedTorrentFastResumeExtension),
        );
  } on FileSystemException {
    return true;
  }
}
