import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/mining/gal_voice_resource_name.dart';
import 'package:fushi/src/mining/galgame_system_ui_filter.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_attach_probe.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_feed.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_frame.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_game_detect.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_launch.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_session.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_voice.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

/// 为一次 launch 规划 TyranoScript DOM 源的调试端口与追加参数（非 Tyrano 游戏返回 null）。
typedef GalTyranoDomLaunchPlanner =
    Future<TyranoDomLaunchPlan?> Function(
      String exePath, {
      required List<String> userArgs,
    });

/// 连接游戏页面的 DOM 数据源（等页面目标出现，最长 [timeout]）。
typedef GalTyranoDomConnector =
    Future<TyranoDomFrameSource> Function({
      required int port,
      required Duration timeout,
    });

/// 取一条 DOM 语音事件对应的游戏原件（解析位置 + 读 asar 成员 / 文件 + 校验签名）。
typedef GalTyranoDomVoiceFetcher =
    Future<({TyranoDomVoiceBytes? voice, TyranoDomVoiceSkip? skip})> Function(
      TyranoDomVoiceEvent event,
    );

/// 从已运行进程的命令行读 `--remote-debugging-port`；读不到返回 null。
typedef GalRemoteDebuggingPortProbe = int? Function(int pid);

/// TyranoScript DOM 源产出的 texthooker 行的 `sourceLabel`（来源仍是
/// [TexthookerLineSource.engineHook]：它就是游戏引擎自己的正文，需要与引擎行同样的
/// 折叠 / 统计 / 制卡待遇）。
const String kTyranoDomLineSourceLabel = 'tyrano_dom';

/// 会话停下时这句的 DOM 语音原件还没取到：引擎说这句有语音，但原件已不会再来。
/// 与「没配音」不同，也不允许改按时间去别处猜（见 [GalTyranoDomBridge.lineVoiceAbandoned]）。
const String kTyranoDomVoiceAbandonedReason = 'tyrano_dom_voice_abandoned';

/// DOM 桥接事件级别（解耦 `GalHookEventSeverity`，避免对主控制器的循环依赖）。
enum GalTyranoDomLogLevel { info, success, warning }

/// 记录一条 DOM 桥接诊断事件的回调。
typedef GalTyranoDomEventRecorder =
    void Function({
      required GalTyranoDomLogLevel level,
      required String category,
      required String code,
      required String message,
      Map<String, Object?>? details,
    });

/// 把 DOM 语音原件写入语音 dump 目录的回调。
typedef GalTyranoDomVoiceStore =
    Future<({String? resourceId, String? failureReason})> Function({
      required String fileName,
      required Uint8List bytes,
    });

/// TyranoScript（Electron / NW.js）DOM 数据源与语音绑定子模块（#5575 PR 2）。
///
/// 职责边界：
/// - 规划启动调试端口（[planLaunch]）与附着端口探测（[startForAttach]）；
/// - 独占 CDP 连接（[TyranoDomFrameSource]）、[TyranoDomFeed]、帧/语音流订阅与
///   断线重连定时器的完整生命周期，[stop] / [dispose] 时统一取消并释放；
/// - 追踪逐字帧开始时刻并把完整台词送入 [TexthookerService]，同时按脚本句序号
///   归属 DOM 语音原件（`[voconfig]` 声明语音缓冲区时以 DOM 语音为权威仲裁）。
/// - 仅管理 TyranoScript DOM 桥接与语音归属状态，不持有引擎注入或全局会话状态。
class GalTyranoDomBridge {
  GalTyranoDomBridge({
    required TexthookerService textService,
    required int Function() tickNow,
    required int? Function() currentGamePid,
    required bool Function(int pid) isGameProcessAlive,
    required bool Function(int sessionGeneration) isSessionGenerationCurrent,
    required VoidCallback onStateChanged,
    required GalTyranoDomEventRecorder recordEvent,
    required bool Function(int tick) isEngineResourceReadyForTick,
    required GalTyranoDomVoiceStore storeDomVoiceResource,
    required void Function(TexthookerLineEntry entry, {required int tick})
    onLineAppended,
    required void Function(
      TexthookerLineEntry entry, {
      required int tick,
      required bool resourceReady,
    })
    onPairNonDomVoice,
    required void Function(TexthookerLineEntry entry) onScheduleLoopbackFreeze,
    required void Function(TexthookerLineEntry entry) onLineFinalized,
    GalTyranoDomLaunchPlanner? launchPlanner,
    GalTyranoDomConnector? connector,
    GalTyranoDomVoiceFetcher? voiceFetcher,
    GalRemoteDebuggingPortProbe? remoteDebuggingPortProbe,
    bool Function(String exePath)? isTyranoGame,
    Duration connectTimeout = const Duration(seconds: 60),
    Duration reconnectTimeout = const Duration(seconds: 10),
    Duration reconnectDelay = const Duration(seconds: 2),
    int maxReconnects = 3,
  }) : _textService = textService,
       _tickNow = tickNow,
       _currentGamePid = currentGamePid,
       _isGameProcessAlive = isGameProcessAlive,
       _isSessionGenerationCurrent = isSessionGenerationCurrent,
       _onStateChanged = onStateChanged,
       _recordEvent = recordEvent,
       _isEngineResourceReadyForTick = isEngineResourceReadyForTick,
       _storeDomVoiceResource = storeDomVoiceResource,
       _onLineAppended = onLineAppended,
       _onPairNonDomVoice = onPairNonDomVoice,
       _onScheduleLoopbackFreeze = onScheduleLoopbackFreeze,
       _onLineFinalized = onLineFinalized,
       _launchPlanner = launchPlanner ?? _defaultLaunchPlanner,
       _connector = connector ?? _defaultConnector,
       _voiceFetcher = voiceFetcher,
       _remoteDebuggingPortProbe =
           remoteDebuggingPortProbe ?? readRemoteDebuggingPortForPid,
       _isTyranoGame = isTyranoGame ?? isTyranoElectronGameDirectory,
       _connectTimeout = connectTimeout,
       _reconnectTimeout = reconnectTimeout,
       _reconnectDelay = reconnectDelay,
       _maxReconnects = maxReconnects;

  static const int _voiceGroupLimit = 64;
  static const int _voiceOwnedLineLimit = 2048;

  final TexthookerService _textService;
  final int Function() _tickNow;
  final int? Function() _currentGamePid;
  final bool Function(int pid) _isGameProcessAlive;
  final bool Function(int sessionGeneration) _isSessionGenerationCurrent;
  final VoidCallback _onStateChanged;
  final GalTyranoDomEventRecorder _recordEvent;
  final bool Function(int tick) _isEngineResourceReadyForTick;
  final GalTyranoDomVoiceStore _storeDomVoiceResource;
  final void Function(TexthookerLineEntry entry, {required int tick})
  _onLineAppended;
  final void Function(
    TexthookerLineEntry entry, {
    required int tick,
    required bool resourceReady,
  })
  _onPairNonDomVoice;
  final void Function(TexthookerLineEntry entry) _onScheduleLoopbackFreeze;
  final void Function(TexthookerLineEntry entry) _onLineFinalized;

  final GalTyranoDomLaunchPlanner _launchPlanner;
  final GalTyranoDomConnector _connector;
  final GalTyranoDomVoiceFetcher? _voiceFetcher;
  final TyranoDomVoiceReader _voiceReader = TyranoDomVoiceReader();
  final GalRemoteDebuggingPortProbe _remoteDebuggingPortProbe;
  final bool Function(String exePath) _isTyranoGame;
  final Duration _connectTimeout;
  final Duration _reconnectTimeout;
  final Duration _reconnectDelay;
  final int _maxReconnects;

  /// 每次停源 +1；连接 / 重连 / 结束回调凭它判断自己是否已作废。
  int _domGeneration = 0;
  TyranoDomFrameSource? _source;
  TyranoDomFeed? _feed;
  StreamSubscription<TyranoDomFrame>? _frameSubscription;
  Timer? _reconnectTimer;

  /// 本次连接是否已经产出过一句正文（仲裁「DOM 源在线」的判据，见 [textOnline]）。
  bool _deliveredLine = false;
  int _lastLineGeneration = -1;
  String _previousFrameText = '';
  int? _lineStartTick;

  // DOM 语音：按脚本句序号归属（见 [_onVoice]）。
  StreamSubscription<TyranoDomVoiceEvent>? _voiceSubscription;
  String _voiceDocument = '';
  final SplayTreeMap<int, _TyranoDomVoiceGroup> _voiceGroups =
      SplayTreeMap<int, _TyranoDomVoiceGroup>();
  int _lastVoiceGroupId = 0;

  /// 语音归属由 DOM 语音事件决定的行（页面声明了语音缓冲区时入库的 DOM 行）→ 它的语音组
  /// （续行折叠后一行可能对应几句，故是集合）。制卡取音对它们只认已绑定的资源，不按时间戳
  /// 去 native dump 里补猜（见 [_appendLine]）。
  ///
  /// 归属是**行**的事实，不是连接的事实：断线、停源、[dispose] 都不清它。在途取音每轮都来
  /// 问一次，中途清掉等于把这句放回按时间配对（BUG-7021）。[_voiceGroups] 只是当前页面
  /// 「句序号 → 组」的查找表，随连接清空。
  final LinkedHashMap<String, Set<_TyranoDomVoiceGroup>> _voiceOwnedLines =
      LinkedHashMap<String, Set<_TyranoDomVoiceGroup>>();

  /// 本代次的取原件串行队列；停源时换新的，下一局不排在上一局没取完的原件后面。
  Future<void> _voiceQueue = Future<void>.value();
  bool _disposed = false;

  /// 当前已连上的 DOM 源（查词几何的实测排版路线消费）；未连接为 null。
  TyranoDomFeed? get feed => _feed;

  /// 正文来源仲裁：DOM 源已连上，**且**本次连接已经产出过一句完成的正文。
  ///
  /// 为真时 LunaHook 引擎文本道的行不再作为正文进 texthooker（线程目录照常观测）。
  /// 只连上还不够：观察脚本找不到消息层（非标准 Tyrano 页面）时 DOM 一句也给不出，
  /// 这时把引擎文本也掐掉就成了「什么都没有」。代价是连上后的第一句可能两路各进一份。
  bool get textOnline => _feed != null && _deliveredLine;

  /// 测试可见：当前是否持有活跃的帧/语音流订阅。
  @visibleForTesting
  bool get debugHasActiveSubscriptions =>
      _frameSubscription != null || _voiceSubscription != null;

  /// 测试可见：当前是否挂着待触发的重连定时器。
  @visibleForTesting
  bool get debugHasReconnectTimer => _reconnectTimer != null;

  /// 测试可见：等待当前 DOM 语音落盘串行队列排空。
  @visibleForTesting
  Future<void> get debugVoiceQueueIdle => _voiceQueue;

  static Future<TyranoDomLaunchPlan?> _defaultLaunchPlanner(
    String exePath, {
    required List<String> userArgs,
  }) => planTyranoDomLaunch(exePath, userArgs: userArgs);

  static Future<TyranoDomFrameSource> _defaultConnector({
    required int port,
    required Duration timeout,
  }) => TyranoDomSession.connect(port: port, timeout: timeout);

  /// 为 launch 规划 TyranoScript 远程调试端口；非 Tyrano 或探测失败返回 null。
  Future<TyranoDomLaunchPlan?> planLaunch(
    String executablePath,
    List<String> launchArguments,
  ) async {
    try {
      return await _launchPlanner(executablePath, userArgs: launchArguments);
    } on Object catch (error) {
      // 判定读的是游戏目录 / asar 头：读不了就当不是 Tyrano，照常启动。
      _log(
        level: GalTyranoDomLogLevel.warning,
        category: 'launch',
        code: 'tyrano_dom.plan_failed',
        message:
            'Could not inspect the game directory for a TyranoScript build',
        details: <String, Object?>{'error': '$error'},
      );
      return null;
    }
  }

  /// attach：只复用游戏命令行里已有的调试端口；没有就不启用 DOM 源并记一条诊断，
  /// 不替用户重启游戏。
  void startForAttach(
    int sessionGeneration, {
    required String? executablePath,
    required int pid,
  }) {
    if (_disposed ||
        executablePath == null ||
        executablePath.isEmpty ||
        pid <= 0) {
      return;
    }
    bool isTyrano;
    try {
      isTyrano = _isTyranoGame(executablePath);
    } on Object {
      isTyrano = false;
    }
    if (!isTyrano) return;
    final int? port = _remoteDebuggingPortProbe(pid);
    if (port == null) {
      _log(
        level: GalTyranoDomLogLevel.warning,
        category: 'text',
        code: 'tyrano_dom.attach_no_debug_port',
        message:
            'This TyranoScript game was started without a remote debugging '
            'port; launch it from Fushi to read dialogue and in-game lookup '
            'geometry from the page',
        details: <String, Object?>{'pid': pid},
      );
      return;
    }
    start(sessionGeneration, port: port, pid: pid);
  }

  /// 启动一轮 DOM 连接（挂在当前会话代次 [sessionGeneration] 上）。
  void start(int sessionGeneration, {required int port, int? pid}) {
    if (_disposed || !_isSessionGenerationCurrent(sessionGeneration)) return;
    final int domGeneration = _domGeneration;
    _log(
      level: GalTyranoDomLogLevel.info,
      category: 'text',
      code: 'tyrano_dom.connecting',
      message:
          'Connecting to the TyranoScript page over the remote debugging port',
      details: <String, Object?>{'port': port, 'pid': ?pid},
    );
    unawaited(
      _connect(
        sessionGeneration,
        domGeneration,
        port: port,
        pid: pid,
        attempt: 0,
      ),
    );
  }

  /// 停源：作废所有在途连接 / 重连 / 取原件，取消订阅与定时器，关闭当前连接。
  Future<void> stop({bool notify = true}) async {
    _domGeneration++;
    _voiceQueue = Future<void>.value();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final Future<void> released = _releaseConnection(notify: notify);
    if (!_disposed) _settleAbandonedLines();
    await released;
  }

  /// 停源作废了还没取到的原件：把还挂着「匹配中」的行收束成 missing。
  void _settleAbandonedLines() {
    for (final String lineId in _voiceOwnedLines.keys.toList()) {
      if (!lineVoiceAbandoned(lineId)) continue;
      if (_textService.entryById(lineId)?.audioStatus !=
          TexthookerLineAudioStatus.pending) {
        continue;
      }
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.missing,
        fallbackReason: kTyranoDomVoiceAbandonedReason,
      );
    }
  }

  /// 控制器销毁时释放全部订阅、定时器与连接句柄（幂等）。行的语音归属保留：销毁那一刻
  /// 还在途的取音仍要据此拒绝按时间猜（见 [_voiceOwnedLines]）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(stop(notify: false));
  }

  /// [lineId] 是否由 DOM 语音仲裁管辖（页面声明了语音缓冲区时入库的 DOM 行）。
  bool isVoiceOwnedLine(String lineId) => _voiceOwnedLines.containsKey(lineId);

  /// [lineId] 是 DOM 语音仲裁管辖的行，且已经定论无语音：它的语音组一条语音事件都没
  /// 收到、没有在取的原件、也没有已落盘的资源。结论跟着行走，断线 / 页面重载 / 组被
  /// 淘汰之后不变。
  bool lineHasNoVoice(String lineId) {
    final Set<_TyranoDomVoiceGroup>? groups = _voiceOwnedLines[lineId];
    if (groups == null) return false;
    return groups.every(
      (_TyranoDomVoiceGroup group) =>
          group.events == 0 && group.inFlight == 0 && group.resourceIds.isEmpty,
    );
  }

  /// [lineId] 有语音，但会话停下（[stop] / [dispose]）时原件还没取到，之后也不会再来。
  /// 取音据此直接以「没拿到」收口，不空等，也不改按时间去猜。
  bool lineVoiceAbandoned(String lineId) {
    final Set<_TyranoDomVoiceGroup>? groups = _voiceOwnedLines[lineId];
    if (groups == null) return false;
    return groups.every(
          (_TyranoDomVoiceGroup group) => group.resourceIds.isEmpty,
        ) &&
        groups.any(
          (_TyranoDomVoiceGroup group) =>
              group.inFlight > 0 && !_isVoiceCurrent(group),
        );
  }

  /// 取原件归**会话**（停源代次）而不归连接：对端断线时会话还在，已收到的语音事件照样
  /// 取完、绑到它自己那句；停源 / 销毁后才作废。
  bool _isVoiceCurrent(_TyranoDomVoiceGroup group) =>
      !_disposed && group.domGeneration == _domGeneration;

  /// 诊断事件的唯一出口：[dispose] 之后宿主已不能再通知，晚到的在途回调不再上报。
  void _log({
    required GalTyranoDomLogLevel level,
    required String category,
    required String code,
    required String message,
    Map<String, Object?>? details,
  }) {
    if (_disposed) return;
    _recordEvent(
      level: level,
      category: category,
      code: code,
      message: message,
      details: details,
    );
  }

  bool _isCurrent(int sessionGeneration, int domGeneration) =>
      !_disposed &&
      _isSessionGenerationCurrent(sessionGeneration) &&
      domGeneration == _domGeneration;

  Future<void> _connect(
    int sessionGeneration,
    int domGeneration, {
    required int port,
    required int? pid,
    required int attempt,
  }) async {
    final TyranoDomFrameSource source;
    try {
      source = await _connector(
        port: port,
        timeout: attempt == 0 ? _connectTimeout : _reconnectTimeout,
      );
    } on Object catch (error) {
      if (!_isCurrent(sessionGeneration, domGeneration)) return;
      _log(
        level: GalTyranoDomLogLevel.warning,
        category: 'text',
        code: 'tyrano_dom.connect_failed',
        message:
            'Could not connect to the TyranoScript page; DOM dialogue and '
            'in-game lookup geometry are unavailable',
        details: <String, Object?>{
          'port': port,
          'attempt': attempt,
          'error': '$error',
        },
      );
      // 首连已经等满了整段超时（页面始终没出现）：不再重试。重连失败才继续计数。
      if (attempt > 0) {
        _scheduleReconnect(
          sessionGeneration,
          domGeneration,
          port: port,
          pid: pid,
          failedAttempts: attempt,
        );
      }
      return;
    }
    if (!_isCurrent(sessionGeneration, domGeneration)) {
      await source.close();
      return;
    }
    final TyranoDomFeed feed = TyranoDomFeed(
      port: port,
      gamePid: pid ?? _currentGamePid(),
    );
    _source = source;
    _feed = feed;
    _deliveredLine = false;
    _lastLineGeneration = -1;
    _previousFrameText = '';
    _lineStartTick = null;
    _frameSubscription = source.frames.listen(
      (TyranoDomFrame frame) => _onFrame(feed, frame),
    );
    _voiceSubscription = source.voices.listen(
      (TyranoDomVoiceEvent voice) => _onVoice(feed, voice),
    );
    _log(
      level: GalTyranoDomLogLevel.success,
      category: 'text',
      code: 'tyrano_dom.connected',
      message:
          'Connected to the TyranoScript page; dialogue and lookup geometry '
          'now come from the page',
      details: <String, Object?>{'port': port, 'attempt': attempt},
    );
    unawaited(
      source.done.then(
        (TyranoDomEndReason reason) => _onEnded(
          sessionGeneration,
          domGeneration,
          feed,
          reason,
          port: port,
          pid: pid,
        ),
      ),
    );
  }

  Future<void> _onEnded(
    int sessionGeneration,
    int domGeneration,
    TyranoDomFeed feed,
    TyranoDomEndReason reason, {
    required int port,
    required int? pid,
  }) async {
    // 停源路径自己收（feed 已被换掉）；这里只处理对端断开。
    if (!identical(_feed, feed)) return;
    await _releaseConnection(notify: true);
    _log(
      level: GalTyranoDomLogLevel.warning,
      category: 'text',
      code: 'tyrano_dom.disconnected',
      message:
          'The TyranoScript page connection ended; in-game lookup geometry was '
          'withdrawn',
      details: <String, Object?>{'port': port, 'reason': reason.name},
    );
    if (!_isCurrent(sessionGeneration, domGeneration)) return;
    _scheduleReconnect(
      sessionGeneration,
      domGeneration,
      port: port,
      pid: pid,
      failedAttempts: 0,
    );
  }

  void _scheduleReconnect(
    int sessionGeneration,
    int domGeneration, {
    required int port,
    required int? pid,
    required int failedAttempts,
  }) {
    final int next = failedAttempts + 1;
    if (next > _maxReconnects) {
      _log(
        level: GalTyranoDomLogLevel.warning,
        category: 'text',
        code: 'tyrano_dom.reconnect_gave_up',
        message: 'Gave up reconnecting to the TyranoScript page',
        details: <String, Object?>{'port': port, 'attempts': failedAttempts},
      );
      return;
    }
    // 游戏进程已经不在 = 正常退出，不重连（会话本身由退出监视收）。
    final int? gamePid = pid ?? _currentGamePid();
    if (gamePid == null || !_isGameProcessAlive(gamePid)) {
      _log(
        level: GalTyranoDomLogLevel.info,
        category: 'text',
        code: 'tyrano_dom.game_gone',
        message: 'The TyranoScript game is no longer running; not reconnecting',
        details: <String, Object?>{'port': port, 'pid': ?gamePid},
      );
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(_reconnectDelay, () {
      _reconnectTimer = null;
      if (!_isCurrent(sessionGeneration, domGeneration)) return;
      _log(
        level: GalTyranoDomLogLevel.info,
        category: 'text',
        code: 'tyrano_dom.reconnecting',
        message: 'Reconnecting to the TyranoScript page',
        details: <String, Object?>{'port': port, 'attempt': next},
      );
      unawaited(
        _connect(
          sessionGeneration,
          domGeneration,
          port: port,
          pid: pid,
          attempt: next,
        ),
      );
    });
  }

  Future<void> _releaseConnection({required bool notify}) async {
    final TyranoDomFrameSource? source = _source;
    final TyranoDomFeed? feed = _feed;
    final Future<void>? cancelled = _frameSubscription?.cancel();
    _frameSubscription = null;
    final Future<void>? voicesCancelled = _voiceSubscription?.cancel();
    _voiceSubscription = null;
    _voiceGroups.clear();
    _voiceDocument = '';
    _source = null;
    _feed = null;
    _deliveredLine = false;
    _lastLineGeneration = -1;
    _previousFrameText = '';
    _lineStartTick = null;
    // 先把 feed 换成 null 再通知：central sync 看到「没有 feed」就把查词几何整面撤掉
    // （attached 控制器也会在 feed 结束时自行 attachedDetach）。
    if (notify && !_disposed && feed != null) _onStateChanged();
    if (cancelled != null) await cancelled;
    if (voicesCancelled != null) await voicesCancelled;
    if (feed != null) await feed.close();
    if (source != null) await source.close();
  }

  void _onFrame(TyranoDomFeed feed, TyranoDomFrame frame) {
    if (!identical(feed, _feed)) return;
    // 句子开始的时刻 = 正文换成「不是上一帧的延续」的那一帧。语音在句子开始时播放，
    // 而 complete 帧要等逐字显示结束（可能晚几秒），所以配对用开始时刻而不是完成时刻。
    if (frame.text != _previousFrameText) {
      final bool continuation =
          _previousFrameText.isNotEmpty &&
          frame.text.startsWith(_previousFrameText);
      if (!continuation || _lineStartTick == null) {
        _lineStartTick = _tickNow();
      }
      _previousFrameText = frame.text;
    }
    if (frame.complete &&
        frame.generation != _lastLineGeneration &&
        frame.text.trim().isNotEmpty) {
      _lastLineGeneration = frame.generation;
      _appendLine(frame.text, tick: _lineStartTick ?? 0, frame: frame);
    }
    // 几何在 texthooker 行之后发：attached 控制器拿到的帧与刚入库的行是同一句。
    feed.add(frame);
  }

  void _appendLine(
    String text, {
    required int tick,
    required TyranoDomFrame frame,
  }) {
    if (isGalgameSystemUiLine(text)) return;
    // 仲裁：页面用 [voconfig] 声明了语音缓冲区时，这句有没有语音、是哪条，由 DOM 语音
    // 事件（引擎在语音缓冲区上播放的原件，按句序号归属）权威给出，DOM 行**只接受 DOM
    // 语音**，不再按时间戳去 native dump 里猜 —— 否则 native asar 截获（判据是
    // `data/sound/v_` 文件名猜测）的同一份语音会被时间邻近配到相邻句上，或与 DOM 语音
    // 重复配对。没声明语音缓冲区的游戏没有 DOM 语音事件，保持原有按时间戳配对。
    final _TyranoDomVoiceGroup? voiceGroup = frame.voiceDeclared
        ? _voiceGroupFor(frame.documentId, frame.lineSeq)
        : null;
    final bool resourceReady =
        voiceGroup == null && _isEngineResourceReadyForTick(tick);
    final TexthookerLineAudioStatus initialStatus;
    if (voiceGroup != null) {
      initialStatus =
          voiceGroup.resourceIds.isNotEmpty || voiceGroup.inFlight > 0
          ? TexthookerLineAudioStatus.pending
          : TexthookerLineAudioStatus.unavailable;
    } else {
      initialStatus = resourceReady
          ? TexthookerLineAudioStatus.pending
          : TexthookerLineAudioStatus.unavailable;
    }
    final TexthookerLineEntry? entry = _textService.appendLine(
      text,
      source: TexthookerLineSource.engineHook,
      sourceLabel: kTyranoDomLineSourceLabel,
      // DOM 行没有 native 文本事件 seq；时间戳是 GetTickCount64，与语音资源事件同一时基。
      hookTimestampMs: tick > 0 ? tick : null,
      audioStatus: initialStatus,
    );
    if (entry == null) return;
    final bool firstDomLine = !_deliveredLine;
    _deliveredLine = true;
    // 第一句 DOM 正文翻转了 `requiresTextThreadSelection`：工作台的「等待选择台词线程」
    // 由会话通知驱动，必须在这里通知一次，不能等别的事件顺带刷新。
    if (firstDomLine) _onStateChanged();
    _onLineAppended(entry, tick: tick);
    if (voiceGroup != null) {
      voiceGroup.lineId = entry.id;
      _voiceOwnedLines
          .putIfAbsent(entry.id, () => <_TyranoDomVoiceGroup>{})
          .add(voiceGroup);
      while (_voiceOwnedLines.length > _voiceOwnedLineLimit) {
        _voiceOwnedLines.remove(_voiceOwnedLines.keys.first);
      }
      if (voiceGroup.resourceIds.isNotEmpty) {
        _applyVoice(voiceGroup);
      } else if (voiceGroup.inFlight == 0 && voiceGroup.events > 0) {
        // 引擎说这句有语音，但原件一条都取不到（远程 / base64 / 签名不符…）：明确降级。
        _onScheduleLoopbackFreeze(entry);
      }
      // 没有语音事件 = 引擎没在语音缓冲区上播放任何东西：这句无语音，保持 unavailable，
      // 不借时间邻近的 native 资源，也不录 Loopback（录到的只会是 BGM / 环境音）。
    } else {
      _onPairNonDomVoice(entry, tick: tick, resourceReady: resourceReady);
    }
    _onLineFinalized(entry);
  }

  // ── DOM 语音：按句序号把引擎原件绑到 DOM 行 ─────────────────────────────────
  //
  // 观察脚本在 `master_tag.playbgm.start`（target="se" 且 buf ∈ stat.map_vo.vobuf）上
  // 推语音事件，带脚本句序号 `ln`；帧带同一计数。Dart 以 (文档 id, ln) 为一句建一个
  // 组：语音先到（[vostart] 自动语音在正文出现前播放）就先把原件取出落盘、等行入库时
  // 绑定；行先到就记下行 id、等原件落盘后绑定。同一句的多条语音（多人同时配音）落进同
  // 一组，文件名带同一个 `fushi_domvoice<组 id>` 标记：主语音（组内第一条）作为行的
  // resourceId，制卡时 `EngineHookGalAudioSource.grabPairedVoiceBytes` 按组标记把其余
  // 作为伴音一起取（BUG-1605 约定）。组 id 取 GetTickCount64 且严格递增，跨会话不会撞号。
  // 原件按事件顺序串行取（[_voiceQueue]），主语音因此恒为最先播放的那条。

  _TyranoDomVoiceGroup _voiceGroupFor(String documentId, int lineSeq) {
    if (documentId != _voiceDocument) {
      // 页面重载 / 观察脚本重注入：句序号重新从 0 数，旧组作废。
      _voiceDocument = documentId;
      _voiceGroups.clear();
    }
    final _TyranoDomVoiceGroup? existing = _voiceGroups[lineSeq];
    if (existing != null) return existing;
    final int now = _tickNow();
    _lastVoiceGroupId = now > _lastVoiceGroupId ? now : _lastVoiceGroupId + 1;
    final _TyranoDomVoiceGroup group = _TyranoDomVoiceGroup(
      _lastVoiceGroupId,
      _domGeneration,
    );
    _voiceGroups[lineSeq] = group;
    while (_voiceGroups.length > _voiceGroupLimit) {
      _voiceGroups.remove(_voiceGroups.firstKey());
    }
    return group;
  }

  void _onVoice(TyranoDomFeed feed, TyranoDomVoiceEvent voice) {
    if (!identical(feed, _feed)) return;
    final _TyranoDomVoiceGroup group = _voiceGroupFor(
      voice.documentId,
      voice.lineSeq,
    );
    // 同一句里同一个原件播两次（重播 / 回退重放）仍是同一条语音。
    if (!group.storages.add(voice.storagePath)) return;
    group.events++;
    group.inFlight++;
    final int tick = _tickNow();
    final String? lineId = group.lineId;
    if (lineId != null && group.resourceIds.isEmpty) {
      // 行已入库（语音晚于正文）：先标成等待，原件落盘后绑定。
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.pending,
        clearResourceId: true,
      );
    }
    _voiceQueue = _voiceQueue.then(
      (void _) => _materializeVoice(group, voice, tick),
    );
  }

  Future<({TyranoDomVoiceBytes? voice, TyranoDomVoiceSkip? skip})> _fetchVoice(
    TyranoDomVoiceEvent voice,
  ) async {
    final GalTyranoDomVoiceFetcher? injected = _voiceFetcher;
    if (injected != null) return injected(voice);
    final ({TyranoDomVoiceLocation? location, TyranoDomVoiceSkip? skip})
    resolved = resolveTyranoDomVoiceLocation(
      pageUrl: voice.pageUrl,
      storagePath: voice.storagePath,
      base64: voice.base64,
    );
    final TyranoDomVoiceLocation? location = resolved.location;
    if (location == null) return (voice: null, skip: resolved.skip);
    return _voiceReader.read(location);
  }

  Future<void> _materializeVoice(
    _TyranoDomVoiceGroup group,
    TyranoDomVoiceEvent voice,
    int tick,
  ) async {
    // 作废的组不减 inFlight：「有语音、没取到」就是它的终态（见 [lineVoiceAbandoned]）。
    if (!_isVoiceCurrent(group)) return;
    String? resourceId;
    String? failure;
    String? member;
    try {
      final ({TyranoDomVoiceBytes? voice, TyranoDomVoiceSkip? skip}) fetched =
          await _fetchVoice(voice);
      // 取原件期间停了源：宿主的语音目录可能已经属于下一局，不能再往里写。
      if (!_isVoiceCurrent(group)) return;
      final TyranoDomVoiceBytes? bytes = fetched.voice;
      if (bytes == null) {
        failure = fetched.skip?.name ?? 'unreadable';
      } else {
        member = bytes.asarMember;
        final ({String? resourceId, String? failureReason}) stored =
            await _storeDomVoiceResource(
              fileName: galDomVoiceResourceName(
                tick: tick > 0 ? tick : group.id,
                group: group.id,
                basename: tyranoVoiceDumpBasename(
                  bytes.sourcePath,
                  bytes.container,
                ),
              ),
              bytes: bytes.bytes,
            );
        resourceId = stored.resourceId;
        if (resourceId == null) {
          failure = stored.failureReason ?? 'store_failed';
        }
      }
    } on Object catch (error) {
      failure = 'error: $error';
    }
    if (!_isVoiceCurrent(group)) return;
    group.inFlight--;
    if (resourceId != null) {
      group.resourceIds.add(resourceId);
      _log(
        level: GalTyranoDomLogLevel.info,
        category: 'audio',
        code: 'tyrano_dom.voice_stored',
        message:
            'Stored the original voice resource the TyranoScript engine played '
            'on a declared voice buffer',
        details: <String, Object?>{
          'resourceId': resourceId,
          'buffer': voice.buffer,
          'lineSeq': voice.lineSeq,
          if (member != null) 'asarMember': member,
        },
      );
    } else {
      group.failed++;
      _log(
        level: GalTyranoDomLogLevel.warning,
        category: 'audio',
        code: 'tyrano_dom.voice_unpaired',
        message:
            'A TyranoScript voice could not be read from the game files; the '
            'line is not paired with it',
        details: <String, Object?>{
          'reason': failure,
          'buffer': voice.buffer,
          'lineSeq': voice.lineSeq,
        },
      );
    }
    _applyVoice(group);
  }

  /// 把组里的原件绑到组的行上；组里一条都取不到且已无在途时按降级处理。
  void _applyVoice(_TyranoDomVoiceGroup group) {
    final String? lineId = group.lineId;
    if (lineId == null) return;
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    if (entry == null) return;
    if (group.resourceIds.isNotEmpty) {
      if (entry.audioResourceId == group.resourceIds.first &&
          entry.audioStatus == TexthookerLineAudioStatus.matched) {
        return;
      }
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.matched,
        backend: 'game_resource',
        resourceId: group.resourceIds.first,
      );
      return;
    }
    if (group.inFlight == 0 && group.events > 0) {
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.unavailable,
        clearResourceId: true,
      );
      _onScheduleLoopbackFreeze(entry);
    }
  }
}

/// TyranoScript DOM 的一句（脚本句序号）上的语音组。
class _TyranoDomVoiceGroup {
  _TyranoDomVoiceGroup(this.id, this.domGeneration);

  /// 组 id（写进文件名的 `fushi_domvoice<id>` 标记）。
  final int id;

  /// 建组时的停源代次；与当前代次不同 = 所属会话已停，在途原件作废。
  final int domGeneration;

  /// 已收到的语音存储路径（去重）。
  final Set<String> storages = <String>{};

  /// 已落盘的资源 ID，按播放顺序；首个是主语音。
  final List<String> resourceIds = <String>[];

  /// 收到的语音事件数。
  int events = 0;

  /// 还在取 / 写的原件数；会话停下时没取完的不再减（见 [GalTyranoDomBridge.lineVoiceAbandoned]）。
  int inFlight = 0;

  /// 取不到的原件数。
  int failed = 0;

  /// 这一句入库后的 texthooker 行 id（续行折叠后指向最新一行）。
  String? lineId;
}
