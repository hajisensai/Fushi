import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:bonsoir/bonsoir.dart' show BonsoirBroadcast, BonsoirService;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/platform/desktop/desktop_device_info_service.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart'
    show ExtensionPopupAppearance;
import 'package:fushi_engine/sync/fushi_manga_ocr_host.dart';
import 'package:fushi_engine/sync/fushi_screen_ocr_host.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/screen_ocr_lens_engine.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/sync/game_stream_host.dart';
import 'package:fushi/src/sync/game_stream_mining.dart';
import 'package:fushi_engine/sync/interconnect_graphic_subtitle_export.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_library.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_protocol.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/graphic_subtitle_track_export.dart';
import 'package:fushi_engine/sync/interconnect_device_name.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi/src/sync/app_host_services.dart';
import 'package:fushi/src/sync/lan_discovery_service.dart';
import 'package:fushi/src/sync/interconnect_p2p_app.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/interconnect_role.dart'
    show InterconnectRoles, loadInterconnectRoles;
import 'package:fushi/src/sync/sync_module_gate.dart' show syncModuleGate;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/remote_debug_service.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_module.dart'
    show RemoteDebugHost;
import 'package:fushi/src/sync/sync_root_migration.dart';
import 'package:fushi/src/sync/sync_utils.dart' show kSyncRootFolderName;
import 'package:path/path.dart' as p;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_platform/fushi_platform.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

// P2P 端点操作口的接口在引擎的运行时里；注入假端点的测试从这里拿。
export 'package:fushi_engine/sync/interconnect_host_runtime.dart'
    show InterconnectP2pHostPort;

/// app 当 host 时共用的一份图形字幕整轨抽取（`FushiSyncServer.graphicSubtitleTrackExporter`
/// 在 app 上的生产实现，与无头服务端同一个引擎类）：导出缓存落登记的
/// [EngineStorageArea.graphicSubTracks]（app 上在临时根下），跨 host 重启保留。
final InterconnectGraphicSubtitleExporter _appGraphicSubtitleExporter =
    InterconnectGraphicSubtitleExporter(
      locateExportDirectory: () =>
          AppPaths.areaDirectory(EngineStorageArea.graphicSubTracks),
    );

/// Runs before a game stream session opens. [gameId] is the library id of a
/// remotely launched game, or null when the host streams its running game.
typedef GameStreamStartingCallback = Future<void> Function({String? gameId});

/// 开游戏串流被拒：此刻没有在跑的 Windows 游戏会话、互联服务起不来、或起服务期间游戏会话变了。
/// 都是运行期状态，不是编程错误——游戏首页的 `on Exception` 错误边界把 [message] 拼进失败 toast。
final class GameStreamStartException implements Exception {
  const GameStreamStartException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Result of a [FushiSyncServerController.start] attempt, so the caller (the
/// settings toggle) can surface the right message while a headless app-init
/// start can just log a failure.
sealed class FushiServerStartOutcome {
  const FushiServerStartOutcome();
}

class FushiServerStarted extends FushiServerStartOutcome {
  const FushiServerStarted();
}

class FushiServerPortInUse extends FushiServerStartOutcome {
  const FushiServerPortInUse(this.port);
  final int port;
}

class FushiServerStartError extends FushiServerStartOutcome {
  const FushiServerStartError(this.message);
  final String message;
}

/// App-level owner of the embedded Fushi LAN sync server + its broadcast.
///
/// Previously the [FushiSyncServer] and [LanBroadcastService] were owned by the
/// sync-settings page widget, whose `dispose()` stopped them — so simply
/// navigating away from "Sync & backup" killed the host (BUG-085). This
/// controller is owned by [AppModel] for the whole session (mirroring
/// [SyncConflictPrompter]); it starts on launch when hosting is enabled and only
/// stops when the user disables it or the app exits. The settings page becomes a
/// thin view that drives [start] / [stop] and reflects [isRunning].
///
/// The pairing-approval prompt runs through the app-wide [navigatorKey], so a
/// peer can pair even while the user is on another screen.
class FushiSyncServerController extends ChangeNotifier {
  FushiSyncServerController({
    required GlobalKey<NavigatorState> navigatorKey,
    required FushiDatabase Function() database,
    required String Function() syncDataDir,
    required AppHostServices services,
    PlatformDeviceInfoService? deviceInfo,
    @visibleForTesting
    GraphicSubtitleTrackExporter? graphicSubtitleTrackExporter,
    @visibleForTesting InterconnectP2pHostPort Function()? p2pHostPort,
    @visibleForTesting
    BonsoirBroadcast Function(BonsoirService service)? broadcastFactory,
  }) : _navigatorKey = navigatorKey,
       _database = database,
       _syncDataDir = syncDataDir,
       _services = services,
       _graphicSubtitleTrackExporter =
           graphicSubtitleTrackExporter ?? _appGraphicSubtitleExporter.export,
       // Headless/test construction without an injected service falls back to
       // the desktop (machine-hostname) source; production wires the real
       // per-platform service so mobile hosts advertise their model, not
       // Android's "localhost" (TODO-1356).
       _deviceInfo = deviceInfo ?? DesktopDeviceInfoService(),
       _p2pHostPortFactory = p2pHostPort,
       _broadcastFactory = broadcastFactory;

  final GlobalKey<NavigatorState> _navigatorKey;
  final FushiDatabase Function() _database;
  final String Function() _syncDataDir;

  /// 本机各服务的工厂（[AppHostServices]）：每个都明说了「接了 / 不适用 / 未接」，每次 start 用它拼出
  /// 引擎的 [FushiHostAssembly]。
  final AppHostServices _services;

  /// 图形字幕整轨回传（`GET .../graphicsubtitle`）的抽取实现：引擎的位图字幕抽轨
  /// （[InterconnectGraphicSubtitleExporter.export]，带缓存与在途合并）；测试可换。
  final GraphicSubtitleTrackExporter _graphicSubtitleTrackExporter;
  final PlatformDeviceInfoService _deviceInfo;

  /// P2P 隧道的 host 侧操作口（测试缝）。null = 本进程的真实运行时
  /// （[_AppInterconnectP2pHostPort]）。
  final InterconnectP2pHostPort Function()? _p2pHostPortFactory;
  late final InterconnectP2pHostPort _p2p =
      _p2pHostPortFactory?.call() ?? _AppInterconnectP2pHostPort(() => _repo);

  /// LAN 广播的 Bonsoir 工厂（测试缝），原样转给 [LanBroadcastService]。
  final BonsoirBroadcast Function(BonsoirService service)? _broadcastFactory;

  /// 互联 host 的运行时（引擎 [InterconnectHostRuntime]，与无头服务端同一份）：持有在跑的 server，
  /// 管配对落库、凭据源与 P2P 隧道挂接。本控制器只给它数据库连接的取法、P2P 端点操作口与开关的读法。
  late final InterconnectHostRuntime _runtime = InterconnectHostRuntime(
    database: _database,
    p2p: _p2p,
    p2pEnabled: () => _repo.isInterconnectP2pEnabled(),
    // 端点起不来时运行时自己已留痕；app 这里只把抛出来的错误（原生库加载不了）显示给用户。
    p2pEndpointFailureText: () => null,
    onP2pChanged: notifyListeners,
    // BUG-1558：已配对设备表变了就得告诉视图。新设备的审批发生在 server 线程上，设置页只在
    // initState / 吊销后重拉列表；不通知就是「刚配对成功、列表里压根没这台」。
    onPairedPeersChanged: notifyListeners,
  );

  FushiSyncServer? get _server => _runtime.server;

  // 控制器自己明说「不适用」的那几个引擎槽位：装配（[_startOrchestration]）与钩子表（[hostSlots]）
  // 读的是同一份常量。
  static const HostSlot<HostPairPinSupplier> _kPinSupplierSlot =
      HostNotApplicable<HostPairPinSupplier>(
        'PIN 由引擎逐会话生成，经配对请求交给宿主（宿主不存共享单槽）',
      );
  static const HostSlot<HostTrustedProxies> _kTrustedProxiesSlot =
      HostNotApplicable<HostTrustedProxies>('app 当 host 没有「可信反代」配置项');
  static const HostSlot<HostPairedPeerTokens> _kPairedPeerTokensSlot =
      HostNotApplicable<HostPairedPeerTokens>(
        '走带 peerId 的 pairedPeerCredentialsProvider',
      );
  static const HostSlot<HostAiRelayClientFactory> _kAiRelayClientFactorySlot =
      HostNotApplicable<HostAiRelayClientFactory>('用引擎默认的 AiChatClient');
  // 浏览器扩展连的是 app 自己的扩展端口（FushiApiServer，AppModel.browserExtensionThemeColors
  // 带成品色），不经互联 host（BUG-5905 那条路只给无头服务端）。
  static const HostSlot<ExtensionPopupAppearance>
  _kExtensionPopupAppearanceSlot = HostNotApplicable<ExtensionPopupAppearance>(
    '浏览器扩展连 app 自己的扩展端口（FushiApiServer），主题 / 语言 / 弹窗尺寸在那里下发',
  );

  /// app 这一侧的互联钩子表：[AppHostServices] 的每个槽位，加上控制器自己明说不适用的那几个。
  /// `docs/agent/server-parity-gaps.md` 里 app 那张表从它生成（`app_host_assembly_parity_doc_test.dart`）。
  /// 其余引擎槽位由控制器无条件接上（配对审批、凭据源、地址集……），不在表里。
  List<HostSlotEntry> get hostSlots => <HostSlotEntry>[
    ..._services.slots,
    const HostSlotEntry('onPairPinGenerated', _kPinSupplierSlot),
    const HostSlotEntry('trustedProxiesProvider', _kTrustedProxiesSlot),
    const HostSlotEntry('pairedPeerTokensProvider', _kPairedPeerTokensSlot),
    const HostSlotEntry('aiRelayClientFactory', _kAiRelayClientFactorySlot),
    const HostSlotEntry(
      'extensionPopupAppearance',
      _kExtensionPopupAppearanceSlot,
    ),
  ];

  /// 库换代了（切档案 / 恢复备份 / 重试开库）：互联服务不随之重启；从库派生的状态按连接身份自己失效，
  /// 这一声只让已配对设备列表按新库重拉（[InterconnectHostRuntime.databaseGenerationChanged]）。
  /// `AppModel._beginDatabaseSession` 在新一代连接就位时调。
  void databaseGenerationChanged() => _runtime.databaseGenerationChanged();
  LanBroadcastService? _broadcast;
  FushiRemoteGameStreamService? _gameStreamService;
  FushiGameStreamHost? _gameStreamHost;
  bool _gameStreamTexthookerAttached = false;
  TexthookerLineEntry? _lastPublishedGameLine;
  int? _gameStreamHwnd;
  DateTime? _gameStreamHookStartedAt;

  /// Last remote-presence value reported to the play timer
  /// ([GalHookSessionController.setRemotePlayPresence]).
  bool _gameStreamPlayPresence = false;
  FushiGameStreamMiningAdapter? _gameStreamMining;
  FushiGameStreamHost? get activeGameStreamHost => _gameStreamHost;

  /// Host-side game-stream session registry. The game page creates a session
  /// only after the user explicitly starts streaming; merely enabling LAN sync
  /// never exposes a game window.
  ///
  /// The instance is torn down by [stop] (sessions die with the server), so a
  /// [restart] hands receivers a fresh one. The library is controller-owned
  /// configuration and is re-attached to every instance; binding it to one
  /// instance made every host look "outdated" after a port/TLS change.
  FushiRemoteGameStreamService get gameStreamService =>
      _gameStreamService ??= (FushiRemoteGameStreamService()
        ..library = _gameStreamLibrary);

  FushiGameStreamHost get gameStreamHost {
    _gameStreamHost ??= FushiGameStreamHost(service: gameStreamService)
      ..addListener(_onGameStreamHostChanged);
    return _gameStreamHost!;
  }

  void _onGameStreamHostChanged() {
    if (_gameStreamService?.session?.state.isTerminal == true) {
      _detachGameStreamTexthooker();
    }
    _syncGameStreamPlayPresence();
    notifyListeners();
  }

  /// While the bound game window streams to a connected receiver the player is
  /// at the receiver and the host keeps the game in the background, so the
  /// foreground-only play timer would count nothing (BUG-3616). Report that
  /// presence to the timer; every teardown path clears it via
  /// [_detachGameStreamTexthooker].
  void _syncGameStreamPlayPresence() {
    final FushiGameStreamHost? host = _gameStreamHost;
    final GameStreamSession? session = _gameStreamService?.session;
    _setGameStreamPlayPresence(
      host != null &&
          host.connected &&
          _gameStreamHwnd != null &&
          session != null &&
          !session.state.isTerminal,
    );
  }

  void _setGameStreamPlayPresence(bool present) {
    if (_gameStreamPlayPresence == present) return;
    _gameStreamPlayPresence = present;
    GalHookSessionController.instance.setRemotePlayPresence(present);
  }

  FushiGameStreamMiningAdapter Function()? _gameStreamMiningFactory;
  GameStreamLibraryHost? _gameStreamLibrary;
  GameStreamStartingCallback? _onGameStreamStarting;

  /// Windows host library for receivers ("launch from library, then stream").
  /// [miningFactory] builds the same Anki adapter the workbench button uses,
  /// so a remotely launched stream mines exactly like a local one.
  ///
  /// [onStreamStarting] runs on every stream start (remote launch and a local
  /// "stream the running game") before the session is opened, so the host can
  /// register the streamed game's lookup language before any receiver lookup
  /// arrives. Receivers never declare it: the looked-up lines come from the
  /// host's game.
  void configureGameStreamLibrary(
    GameStreamLibraryHost? library, {
    FushiGameStreamMiningAdapter Function()? miningFactory,
    GameStreamStartingCallback? onStreamStarting,
  }) {
    _gameStreamLibrary = library;
    _gameStreamMiningFactory = miningFactory;
    _onGameStreamStarting = onStreamStarting;
    _gameStreamService?.library = library;
  }

  /// [GameStreamSessionStarter] for remote launches: installs the mining
  /// adapter, then opens the capture session reserved for the requester.
  Future<GameStreamSession> startLaunchedGameStream({
    required int hwnd,
    required GameStreamVideoSettings settings,
    required String gameId,
    required String gameTitle,
    required String launchId,
  }) async {
    final FushiGameStreamMiningAdapter? mining = _gameStreamMiningFactory
        ?.call();
    if (mining != null) configureGameStreamMining(mining);
    try {
      return await startGameStream(
        hwnd: hwnd,
        settings: settings,
        gameId: gameId,
        gameTitle: gameTitle,
        launchId: launchId,
      );
    } catch (_) {
      configureGameStreamMining(null);
      rethrow;
    }
  }

  Future<GameStreamSession> startGameStream({
    required int hwnd,
    GameStreamVideoSettings settings = const GameStreamVideoSettings(),
    String? gameId,
    String? gameTitle,
    String? launchId,
  }) async {
    final GalHookSessionState hook = GalHookSessionController.instance.state;
    if (!Platform.isWindows ||
        hook.boundWindow?.hwnd != hwnd ||
        !hook.isActive) {
      throw const GameStreamStartException('需要当前运行中的 Windows 游戏会话');
    }
    if (!isRunning) {
      final FushiServerStartOutcome outcome = await start();
      if (outcome is! FushiServerStarted) {
        throw const GameStreamStartException('无法启动 Fushi 互联服务');
      }
    }
    final GalHookSessionState currentHook =
        GalHookSessionController.instance.state;
    if (!currentHook.isActive ||
        currentHook.boundWindow?.hwnd != hwnd ||
        currentHook.sessionStartedAt != hook.sessionStartedAt) {
      _detachGameStreamTexthooker();
      throw const GameStreamStartException('游戏会话已变化，请重新开启串流');
    }
    await _onGameStreamStarting?.call(gameId: gameId);
    _gameStreamHwnd = hwnd;
    _gameStreamHookStartedAt = hook.sessionStartedAt;
    _attachGameStreamTexthooker();
    try {
      final GameStreamSession session = await gameStreamHost.start(
        hwnd: hwnd,
        settings: settings,
        gameId: gameId,
        gameTitle: gameTitle,
        launchId: launchId,
      );
      final GalHookSessionState liveHook =
          GalHookSessionController.instance.state;
      if (!liveHook.isActive ||
          liveHook.boundWindow?.hwnd != hwnd ||
          liveHook.sessionStartedAt != hook.sessionStartedAt ||
          _gameStreamHwnd != hwnd) {
        await stopGameStream(reason: 'game_session_ended');
        throw StateError('游戏会话已结束');
      }
      _publishLatestGameLine();
      return session;
    } catch (_) {
      _detachGameStreamTexthooker();
      rethrow;
    }
  }

  void publishGameStreamText(GameStreamTextEvent event) =>
      gameStreamService.publishText(event);

  /// Installs the app-owned galgame/Anki adapter without making the shared
  /// engine depend on Flutter repositories. Callers should set this before
  /// enabling the host session and clear it when the app-owned adapter is
  /// disposed.
  void configureGameStreamMining(FushiGameStreamMiningAdapter? adapter) {
    if (!identical(_gameStreamMining, adapter)) _gameStreamMining?.clear();
    _gameStreamMining = adapter;
    gameStreamService.onMine = adapter?.handler;
  }

  Future<void> stopGameStream({String reason = 'stopped'}) async {
    await _gameStreamHost?.stop(reason: reason);
    _detachGameStreamTexthooker();
  }

  void _attachGameStreamTexthooker() {
    if (_gameStreamTexthookerAttached) return;
    _gameStreamTexthookerAttached = true;
    TexthookerService.instance.addListener(_publishLatestGameLine);
    GalHookSessionController.instance.addListener(_onGameHookChanged);
  }

  void _onGameHookChanged() {
    final GalHookSessionState hook = GalHookSessionController.instance.state;
    if (hook.boundWindow?.hwnd != _gameStreamHwnd ||
        !hook.isActive ||
        hook.sessionStartedAt != _gameStreamHookStartedAt) {
      unawaited(stopGameStream(reason: 'game_session_ended'));
    }
  }

  void _detachGameStreamTexthooker() {
    if (_gameStreamTexthookerAttached) {
      _gameStreamTexthookerAttached = false;
      TexthookerService.instance.removeListener(_publishLatestGameLine);
      GalHookSessionController.instance.removeListener(_onGameHookChanged);
    }
    _gameStreamHwnd = null;
    _gameStreamHookStartedAt = null;
    _setGameStreamPlayPresence(false);
    _lastPublishedGameLine = null;
    _gameStreamMining?.clear();
    _gameStreamMining = null;
    if (_gameStreamService != null) _gameStreamService!.onMine = null;
  }

  void _publishLatestGameLine() {
    final GameStreamSession? session = _gameStreamService?.session;
    final TexthookerLineEntry? entry = TexthookerService.instance.lastEntry;
    if (session == null ||
        entry == null ||
        session.state.isTerminal ||
        !GalHookSessionController.instance.isLineInCurrentSession(entry) ||
        (entry.id == _lastPublishedGameLine?.id &&
            entry.text == _lastPublishedGameLine?.text &&
            entry.audioResourceId == _lastPublishedGameLine?.audioResourceId)) {
      return;
    }
    _lastPublishedGameLine = entry;
    final GameStreamTextEvent event = GameStreamTextEvent(
      sessionId: session.sessionId,
      lineId: entry.id,
      text: entry.text,
      timestampMs:
          entry.hookTimestampMs ?? entry.receivedAt.millisecondsSinceEpoch,
      thread: entry.textThreadKey ?? entry.textThreadLabel,
      audioResourceId: entry.audioResourceId,
    );
    publishGameStreamText(event);
    final FushiGameStreamMiningAdapter? mining = _gameStreamMining;
    final int? hwnd = _gameStreamHwnd;
    if (mining != null && hwnd != null) {
      unawaited(
        mining
            .captureLine(event, hwnd: hwnd)
            .then<void>(
              (bool captured) {},
              onError: (Object error, StackTrace stack) {
                ErrorLogService.instance.log(
                  'GameStream.captureLine',
                  error,
                  stack,
                );
              },
            ),
      );
    }
  }

  /// BUG-1551：**在飞**的一次 [start]。`isRunning` 只看 [_server]，而 [_server]
  /// 直到 `server.start()` 真绑上端口才赋值——在那之前还隔着读端口/口令、（首次）
  /// 生成 RSA 自签证书、取设备名、迁移旧同步根等好几个 await。启动期
  /// `startIfEnabled()` 与用户进设置页拨开关这两条路径都能在这个窗口里各起一个
  /// [FushiSyncServer] 去绑同一个端口：先到者绑上并写 [_server]，后到者拿
  /// `SyncServerPortInUseException`，catch 里却把**共享**的 [_server] 清成 null
  /// —— host 实际在监听、mDNS 还在广播，UI 却显示已停止，`stop()` 也停不掉
  /// （句柄丢了），端口被自己占死到进程退出。
  ///
  /// 修法是把「同一时刻只允许一次启动编排」变成状态机的一部分：并发调用返回同一个
  /// future，而不是各干各的。
  Future<FushiServerStartOutcome>? _starting;

  // 同一个控制器内每次起停都使已有凭据失效。进程重启后的控制器从新的时刻起算。
  int _hostRevision = DateTime.now().microsecondsSinceEpoch;
  int _stopping = 0;
  int get hostRevision => _hostRevision;

  bool canRestoreHosting(Object? revision, Object? running) =>
      !_disposed &&
      _starting == null &&
      _stopping == 0 &&
      revision == _hostRevision &&
      isRunning == running;

  /// 在飞那次启动**落地**的信号：不论成败都正常完成，只给 [stop] 排序用（它要等启动落地再拆，
  /// 但启动的失败归 [start] 的调用方处理，不该在停机路径上被接住吞掉）。
  Future<void>? _startSettled;
  // Active LAN discovery browsers registered for app-exit teardown. Discovery is
  // owned by the sync-settings page widget (it lives only while that page is
  // open), but its underlying Bonsoir browser posts mDNS events onto the
  // process message pump from an OS DNS callback thread. If those events are
  // still queued when the Flutter engine/messenger is torn down at process exit,
  // the native bonsoir_windows plugin dereferences a null messenger and the
  // process crashes (TODO-036). Registering live browsers here lets the
  // app-exit hook stop them — i.e. DestroyWindow the bonsoir message window and
  // DnsServiceBrowseCancel — BEFORE the engine is destroyed, cutting the event
  // source at its root. A [Set.identity] keys on object identity so the same
  // service registers/unregisters cleanly.
  final Set<LanDiscoveryService> _activeDiscoveries =
      Set<LanDiscoveryService>.identity();
  // One pairing prompt at a time: a peer must not be able to stack approval
  // dialogs on the host by hammering /api/pair.
  bool _pairDialogOpen = false;

  // BUG：当前审批 / 常驻 PIN 弹窗对应的配对会话 id。PIN 跟着会话走（弹窗捕获
  // [FushiPairRequest.pin]），server 的收起回调只在 id 相符时收起本框——别的会话的
  // confirm / 过期不得收起它。null = 无弹窗或 v1 请求（无会话）。
  String? _pairDialogSessionId;

  // TODO-1330 / BUG：pinRequired 会话在 host 点「允许」后，弹窗不关、常驻显示 PIN 等
  // 对方输入；此句柄用于外部（client confirm 到达 / TTL）收起那个常驻弹窗。null=当前
  // 没有常驻 PIN 弹窗。串行化同 _pairDialogOpen，故单值即可。
  VoidCallback? _pendingPairPinDismiss;

  // 收起常驻弹窗后等它彻底 teardown（whenComplete 清共享单值态）的信号，避免新旧弹窗争用
  // _pairDialogSessionId / _pendingPairPinDismiss 单值字段。仅在等待收起旧常驻弹窗期间非 null。
  Completer<void>? _pairDialogClosed;

  // 取代旧弹窗时等它 teardown 的预算。到点仍未 teardown = 异常态，本次配对
  // 按失败收尾（见 [_promptPairApproval]），不拖着悬挂状态往下走。
  static const Duration _pairSupersedeCloseTimeout = Duration(seconds: 2);

  // BUG-987：当前打开的审批弹窗对应的来源标识（[FushiPairRequest.sourceKey]）。用于「同源重试
  // supersede 未决弹窗」——第一次配对被 client 放弃（超时/断网/取消）后，host 那个仍
  // 处于「审批未决」的申请框会驻留至 60s autoDeny，期间同一 client「重新刷新」重发的
  // 配对请求都被 _pairDialogOpen 挡成 declined、看不到新申请框。此字段让 _promptPairApproval
  // 识别「新请求与滞留弹窗同源」并先收起旧框再开新框；不同来源仍保留防叠弹拒绝（防恶意
  // peer 顶掉别人正在审批的框）。按 sourceKey 而非展示地址比：IPv6 同一 /64 内换地址
  // 仍算同源。null=当前无打开的弹窗或来源无法识别。
  String? _pairDialogSourceKey;

  /// BUG-1573：已 [dispose]。[stop] 是异步的，它尾部的 [notifyListeners] 会在
  /// `dispose()` 之后才跑到，撞 [ChangeNotifier] 的「dispose 后不得 notify」断言；
  /// 在飞的 [_start] 同理会在 DB 关闭后继续写库。此标记让两条路径在销毁后各自静默收尾。
  bool _disposed = false;

  bool get isRunning => _server?.isRunning ?? false;
  int? get boundPort => _server?.port;

  /// 最近一次启动失败时的端口占用冲突号；启动成功或主动停止后清回 null。
  /// 让设置页在冷启动自启撞端口后也能直接露出冲突提示与端口输入框，而不必
  /// 用户再次点开关撞墙。
  int? _lastPortConflict;
  int? get lastPortConflict => _lastPortConflict;

  /// 运行中的 host 上，客户端同步根（`<sync-data>/fushi-data`）在本机磁盘的位置；没运行 = null。
  /// host 自己参与同一套资产协议（例如复习同步）时直接读写这块目录，不必经网络绕回自己。
  Directory? get clientSyncRoot {
    final FushiSyncServer? server = _server;
    if (server == null || !server.isRunning) return null;
    return Directory(p.join(server.syncDataDir, kSyncRootFolderName));
  }

  final StreamController<String> _clientSyncWrites =
      StreamController<String>.broadcast();

  /// 已配对设备经互联写入 / 删除了 [clientSyncRoot] 下的文件：路径相对 `<sync-data>`
  /// （`fushi-data/...`）。跨 server 重启持续有效（每次 start 都接到这一条流上）。
  Stream<String> get clientSyncWrites => _clientSyncWrites.stream;

  /// host 自己的复习数据刚发布到本机同步目录：唤醒已配对设备的长轮询（`/api/srs/changes`，设计 §6.3）。
  void notifySrsChanged() => _server?.notifySrsChanged();

  void _onClientWrite(String relativePath) {
    if (_clientSyncWrites.isClosed) return;
    _clientSyncWrites.add(relativePath);
  }

  final StreamController<({String path, String peerName})> _clientUploads =
      StreamController<({String path, String peerName})>.broadcast();

  /// 已配对设备经互联写入（PUT）了同步目录里的文件，且认得出是哪个对端（per-peer token → 配对时它自报的名字，
  /// 去掉品牌前缀）：路径同 [clientSyncWrites]。共享 token 的老设备认不出，不进这条流。
  Stream<({String path, String peerName})> get clientUploads =>
      _clientUploads.stream;

  void _onClientUpload(String relativePath, String? peerToken) {
    if (peerToken == null || _clientUploads.isClosed) return;
    unawaited(() async {
      try {
        final String? reported = await _runtime.peerDeviceNameForToken(
          peerToken,
        );
        if (reported == null) return;
        final String name = interconnectPeerDisplayName(reported);
        if (name.isEmpty || _clientUploads.isClosed) return;
        _clientUploads.add((path: relativePath, peerName: name));
      } catch (e, stack) {
        ErrorLogService.instance.log('FushiServerController.upload', e, stack);
      }
    }());
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  /// 销毁控制器：**自己**负责拆掉全部常驻资源（LAN 发现浏览器 + 广播 + HTTP server），
  /// 而不是要求调用方在 dispose 之前先 `await stop()`。
  ///
  /// BUG-1573：`dispose()` 是同步的，调用方（AppModel.dispose）只能
  /// `unawaited(stop()); dispose();` —— stop 恢复执行时控制器早已 dispose，尾部
  /// notifyListeners 撞断言。顺序不是调用方能修好的，所有权本就在这里：dispose 置
  /// [_disposed]（notify 变 no-op、在飞的 start 自行收尾）后 fire-and-forget 拆卸。
  @override
  void dispose() {
    _disposed = true;
    if (_followingHostingRole) {
      SyncRepository.interconnectEnabledRevision.removeListener(
        _onInterconnectSwitchChanged,
      );
    }
    unawaited(_clientSyncWrites.close());
    unawaited(_clientUploads.close());
    final List<LanDiscoveryService> discoveries = _activeDiscoveries.toList(
      growable: false,
    );
    _activeDiscoveries.clear();
    for (final LanDiscoveryService discovery in discoveries) {
      unawaited(discovery.dispose());
    }
    unawaited(stop());
    super.dispose();
  }

  /// Register a live LAN discovery browser so [shutdownForExit] can stop it
  /// before the Flutter engine is torn down. Idempotent.
  void registerDiscovery(LanDiscoveryService discovery) {
    _activeDiscoveries.add(discovery);
  }

  /// Drop a discovery browser from the exit-teardown set once its owner has
  /// already disposed it (e.g. the sync-settings page closed). Idempotent.
  void unregisterDiscovery(LanDiscoveryService discovery) {
    _activeDiscoveries.remove(discovery);
  }

  /// App-exit teardown: stop every Bonsoir event source still alive (the LAN
  /// broadcast owned here for the whole session, plus any discovery browser the
  /// settings page registered) so no mDNS event is delivered to a torn-down
  /// engine/messenger (TODO-036, Windows null-messenger crash). Must be awaited
  /// on the app-close signal BEFORE the window/engine is destroyed.
  ///
  /// Deliberately does NOT persist `serverEnabled=false`: this is an app exit,
  /// not a user toggle-off, so the next launch restores hosting.
  Future<void> shutdownForExit() async {
    // Snapshot first: dispose() mutates the owner's state, and unregister calls
    // can land mid-iteration.
    final List<LanDiscoveryService> discoveries = _activeDiscoveries.toList(
      growable: false,
    );
    _activeDiscoveries.clear();
    for (final LanDiscoveryService discovery in discoveries) {
      await discovery.dispose();
    }
    await stop();
  }

  /// 进程退出快速变体（TODO-086/BUG-191）：用于即将 `exit(0)` 的快杀路径。
  /// 对每个 Bonsoir 事件源**同步 await 切断 Dart 订阅**（TODO-036 防崩的关键），
  /// 但把原生 method-channel stop 改 fire-and-forget——不再像 [shutdownForExit]
  /// 那样 await 可能不归的原生 stop（根因B：Bonsoir 原生 stop 吃满 3 秒）。
  /// 随后的 exit(0) 进程级终止会回收原生线程，无需等其完成。broadcast 同理。
  Future<void> shutdownForExitFast() async {
    final List<LanDiscoveryService> discoveries = _activeDiscoveries.toList(
      growable: false,
    );
    _activeDiscoveries.clear();
    for (final LanDiscoveryService discovery in discoveries) {
      await discovery.cutEventSourceForExit();
    }
    _broadcast?.cutEventSourceForExit();
    _broadcast = null;
    // HTTP 服务器（shelf）无 mDNS 事件源、不触发 TODO-036；其 close 也可能慢，
    // 同样 fire-and-forget，exit(0) 兜底回收 socket。
    _runtime.abandonForExit();
    unawaited(_gameStreamHost?.stop(reason: 'host_shutdown'));
    _detachGameStreamTexthooker();
    _gameStreamService?.dispose();
    _gameStreamService = null;
    _gameStreamHost?.removeListener(_onGameStreamHostChanged);
    _gameStreamHost?.dispose();
    _gameStreamHost = null;
    notifyListeners();
  }

  SyncRepository get _repo => SyncRepository(_database());

  /// Start the host on launch iff this device holds the hosting role
  /// ([InterconnectRoles.hosting]: interconnect master switch on AND host switch
  /// on — a stale `serverEnabled=true` under a switched-off interconnect no
  /// longer brings the server up, review-interconnect-role-single-source).
  /// Fire-and-forget friendly: any bind failure is reported via the returned
  /// outcome (callers at init just log it).
  ///
  /// From the first call on, the controller also follows the interconnect master
  /// switch ([SyncRepository.interconnectEnabledRevision]): switching it off
  /// stops a running host (the host intent stays persisted, so switching it back
  /// on resumes hosting), switching it on starts the host if the host switch is
  /// on. Both sides read the same derived role.
  Future<FushiServerStartOutcome> startIfEnabled() {
    _followHostingRole();
    return _reconcileHostingRole();
  }

  bool _followingHostingRole = false;

  void _followHostingRole() {
    if (_followingHostingRole || _disposed) return;
    _followingHostingRole = true;
    SyncRepository.interconnectEnabledRevision.addListener(
      _onInterconnectSwitchChanged,
    );
  }

  void _onInterconnectSwitchChanged() {
    if (_disposed) return;
    unawaited(_reconcileAfterSwitchChange());
  }

  /// 只兜业务异常（`on Exception`）：原生库加载失败是 `Error`，不在这里吞掉。
  Future<void> _reconcileAfterSwitchChange() async {
    try {
      final FushiServerStartOutcome outcome = await _reconcileHostingRole();
      final String? failure = switch (outcome) {
        FushiServerStarted() => null,
        FushiServerPortInUse(:final int port) => 'port $port in use',
        FushiServerStartError(:final String message) => message,
      };
      if (failure != null) {
        ErrorLogService.instance.log(
          'FushiSyncServerController.followHostingRole',
          failure,
          StackTrace.current,
        );
      }
    } on Exception catch (e, s) {
      ErrorLogService.instance.log(
        'FushiSyncServerController.followHostingRole',
        e,
        s,
      );
    }
  }

  /// 让主机服务的运行状态跟上互联角色：不当主机就停（不改存着的主机开关），当主机就起。
  /// 同步模块关着时不新拉起（与启动时的模块门一致：会话中途关模块不停已在跑的主机）。
  Future<FushiServerStartOutcome> _reconcileHostingRole() async {
    final InterconnectRoles roles = await loadInterconnectRoles(_repo);
    if (!roles.hosting) {
      if (isRunning || _starting != null) await stop();
      return const FushiServerStarted();
    }
    if (!syncModuleGate.isOpen) return const FushiServerStarted();
    return start();
  }

  /// Bind the server (idempotent while already running) and advertise on the
  /// LAN. Persists `serverEnabled=true` after a successful bind.
  ///
  /// On failure the user's persistent intent (`serverEnabled`) is deliberately
  /// preserved so that a transient port conflict (another process holds the port
  /// at launch) does not permanently erase the user's preference — the next
  /// launch will retry automatically (BUG-160 / HBK-AUDIT-167 revised).
  /// The intent is only cleared when the user explicitly disables hosting via
  /// [stop(persistDisabled: true)].
  Future<FushiServerStartOutcome> start() {
    if (isRunning) {
      return Future<FushiServerStartOutcome>.value(const FushiServerStarted());
    }
    // BUG-1551：已有一次启动在飞就并到它上面，绝不并发起第二个 server 去抢端口。
    final Future<FushiServerStartOutcome>? inFlight = _starting;
    if (inFlight != null) return inFlight;
    _hostRevision++;
    final Future<FushiServerStartOutcome> started = _start();
    final Completer<void> settled = Completer<void>();
    _starting = started;
    _startSettled = settled.future;
    return started.whenComplete(() {
      if (identical(_starting, started)) {
        _starting = null;
        _startSettled = null;
      }
      settled.complete();
    });
  }

  /// BUG-1573：**整段**启动编排都在 try 内。原来只有 `server.start()` 之后那截被罩住，
  /// 前半段（读端口/口令、首次生成 RSA 自签证书、取设备名、迁移旧同步根）任何一步抛出
  /// 都让 `start()` 的 future 以**异常**完成——而两个调用点都只处理
  /// [FushiServerStartOutcome]、都没有 catch：设置页的开关（`await _serverController
  /// .start()`）停在「已开启」且不弹任何提示，app 初始化那条 `.then(...)` 直接变成未捕获
  /// 的 async error。对用户而言前段失败和后段失败是同一件事（没起来），就该映射成同一个
  /// [FushiServerStartError]。
  Future<FushiServerStartOutcome> _start() async {
    FushiSyncServer? server;
    try {
      final FushiServerStartOutcome outcome = await _startOrchestration(
        (FushiSyncServer s) => server = s,
      );
      if (outcome is FushiServerStarted) {
        _lastPortConflict = null;
      } else if (outcome is FushiServerPortInUse) {
        _lastPortConflict = outcome.port;
      }
      return outcome;
    } on SyncServerPortInUseException catch (e) {
      // BUG-1551：只清**自己**这一台。[_server] 是共享句柄，无条件清会把另一条路径
      // 刚绑成功的 host 抹成 null（实际在跑却关不掉）。
      await _rollbackFailedStart(server);
      _lastPortConflict = e.port;
      // Do NOT clear serverEnabled: the bind failure is transient (another
      // process holds the port).  The intent remains true so the next launch
      // retries automatically.
      notifyListeners();
      return FushiServerPortInUse(e.port);
    } on Exception catch (e) {
      // BUG-1551：同上，只清自己。此外这个 catch 罩着 `_startBroadcast`——广播失败
      // 时 socket 已经绑上了，直接把句柄丢掉就是泄漏一个停不掉的监听端口，故先把它
      // 关干净再报错。
      await _rollbackFailedStart(server);
      // Same rationale: a general error at bind time must not permanently erase
      // the user's hosting preference.
      notifyListeners();
      return FushiServerStartError(friendlySyncErrorDetail(e));
    } catch (_) {
      // 原生库加载失败等 Error（BUG-5633）：不是「这次没起来」的业务结果，照样回滚已持有的
      // 资源，然后抛给调用方 / zone 总出口，不折成 [FushiServerStartError]。
      await _rollbackFailedStart(server);
      notifyListeners();
      rethrow;
    }
  }

  /// 失败/中止路径的统一回滚：把这次启动可能已经持有的**两个**资源都收干净。
  ///
  /// - HTTP server：`server.start()` 已绑上端口后，`setServerEnabled` / `_startBroadcast`
  ///   仍可能抛。只把 [_server] 置 null 而不 `stop()`，socket 就还在监听且再无句柄可停，
  ///   此后每次重试恒 `PortInUse` 直到进程退出（BUG-1573 原报告）。
  /// - LAN 广播：[_startBroadcast] 先给 [_broadcast] 赋值再 `await start()`，抛在
  ///   `start()` 里会留下一个从未停过的 Bonsoir 实例；下次成功启动直接覆盖该字段，
  ///   那个实例的 mDNS 事件源就永远挂在进程上（TODO-036 的崩溃源）。
  Future<void> _rollbackFailedStart(FushiSyncServer? server) async {
    if (server != null && identical(_server, server)) {
      // 广播失败时 P2P 隧道可能已挂上：运行时经串行队列卸下（排在在飞的对账之后）
      // 再关 server，否则隧道转发残留到下一次启动（BUG-4396）。
      await _runtime.stop();
    }
    final LanBroadcastService? broadcast = _broadcast;
    if (broadcast != null) {
      _broadcast = null;
      await broadcast.stop();
    }
  }

  /// 启动编排本体。[publish] 在 [FushiSyncServer] 构造出来的那一刻把它交给
  /// [_start]，让失败路径能拿到句柄做回滚（构造之后、绑定成功之前也可能抛）。
  Future<FushiServerStartOutcome> _startOrchestration(
    void Function(FushiSyncServer) publish,
  ) async {
    final SyncRepository repo = _repo;
    final int port = await repo.getServerPort();
    String? token = await repo.getServerPassword();
    if (token == null) {
      token = FushiSyncServer.generateToken();
      await repo.setServerPassword(token);
    }
    // TODO-961 M1: 仅当用户显式开启 TLS 时，加载（必要时生成）自签证书身份并起
    // HTTPS。默认关 → 明文 HTTP 老路径，行为零变化（Never break userspace）。指纹随配对
    // 响应回传供 client TOFU 钉扎。
    FushiHostTransport transport = const FushiHostPlainHttp();
    if (await repo.getServerTlsEnabled()) {
      final InterconnectHostTls tls = await InterconnectHostTls.load(
        dataDir: _syncDataDir(),
      );
      transport = FushiHostHttps(
        securityContext: tls.securityContext,
        fingerprint: tls.fingerprintSha256,
      );
    }
    final String deviceName = await _deviceName();
    // 与 LAN 广播 TXT `id=` 同一个值：client 靠它把本机的多条地址归为一台 host。
    final String hostId = await repo.getOrCreateDeviceId();
    final AppHostServices services = _services;
    final HostJobManager? hostJobs = await services.hostJobsFactory.valueOrNull
        ?.call();
    // 互联 host 的装配：每个服务 / 钩子都在这里明说（接了 / 不适用 / 未接），新增钩子时这里编不过。
    final FushiHostAssembly assembly = FushiHostAssembly(
      remoteLookupService: HostProvided<FushiRemoteLookupService>(
        services.remoteLookupServiceFactory(),
      ),
      miningService: services.miningServiceFactory.map(
        (FushiRemoteMiningService Function() make) => make(),
      ),
      videoRemoteService: services.videoRemoteServiceFactory.map(
        (VideoRemoteService Function() make) => make(),
      ),
      historyService: services.historyServiceFactory.map(
        (FushiRemoteHistoryService Function() make) => make(),
      ),
      library: services.libraryFactory.map(
        (AppLibraryHost library) => library.start(),
      ),
      // 漫画 P3：远程 OCR 任务管理器。上传页图落 <syncDataDir>/manga_ocr_jobs
      // （TTL 自清理）。每次 start 新建管理器，stop 时 server 内部 disposeAll。
      mangaOcrJobs: services.mangaOcrServiceFactory.map(
        _buildMangaOcrJobManager,
      ),
      // 截屏识字（Steam Deck 游戏内识字插件把截图交给这台 host）：同一个 OCR 服务。
      screenOcr: services.mangaOcrServiceFactory.map(_buildScreenOcrHost),
      // 通用任务 / 代下载 / 订阅：与无头 fushi_server 同一份引擎路由，只是实现
      // 挂在 app 自己的管线上（见 app_download_host.dart）。
      hostJobs: services.hostJobsFactory.map(
        (Future<HostJobManager> Function() _) => hostJobs!,
      ),
      downloads: services.downloadsFactory.map(
        (InterconnectHostModule Function() make) => make(),
      ),
      subscriptions: services.subscriptionsFactory.map(
        (InterconnectHostModule Function() make) => make(),
      ),
      torrentEngine: services.torrentEngineFactory.map(
        (PeerTorrentEngineModuleFactory Function() make) => make(),
      ),
      assistant: services.assistantFactory.map(
        (HostAssistantProvider Function() make) => make(),
      ),
      musicLibrary: services.musicLibraryFactory.map(
        (EngineMusicLibraryHost Function() make) => make(),
      ),
      // 引擎按请求实时读的 host 偏好（目前只有「允许为对端转码视频」）：传仓库本体
      // 而不是启动时的快照，用户在设置里改完不必重启互联服务。
      prefs: services.prefsStore.map((PrefStore Function() make) => make()),
      // 游戏串流：会话登记处每次 start 一份；主机本地点了「开始串流」之前里面没有会话，
      // 串流端点如实回「没有会话」。
      gameStreamService: HostProvided<FushiRemoteGameStreamService>(
        gameStreamService,
      ),
      // TODO-1215: bridge dictionary media bytes (gaiji/accent SVG) to the
      // dictionary engine isolate so the browser extension's rewritten <img>
      // GET can fetch them. With no dictionaries loaded it yields null and the
      // endpoint answers 404.
      dictionaryMediaProvider: HostProvided<HostDictionaryMediaProvider>(
        FushiDicts.mediaFile,
      ),
      // 对端弹窗渲染本机查词结果时用本机的词典样式（`/api/lookup/dictionary/styles`）：
      // 引擎快照里的，没装词典时是空表。
      dictionaryStylesProvider: HostProvided<HostDictionaryStylesProvider>(
        () => FushiDicts.dictionaryStyles,
      ),
      extensionPopupAppearance: _kExtensionPopupAppearanceSlot,
      // 本会话 PIN 由 server 生成，经 [FushiPairRequest.pin] 随审批请求交给弹窗显示。
      onPairRequest: HostProvided<HostPairApproval>(_promptPairApproval),
      onPairPinGenerated: _kPinSupplierSlot,
      // TODO-1330 / BUG：client 提交 confirm（已读到 PIN）后收起该会话的常驻 PIN 弹窗。
      onPairSessionResolved: HostProvided<HostPairSessionResolved>(
        _dismissPendingPairPinDialog,
      ),
      // 每次现取仓库：库换代之后读的是当前那条连接（方法 tear-off 会把装配那一刻的连接绑死）。
      lanRequiresPinProvider: HostProvided<HostLanRequiresPin>(
        () => _repo.getLanRequiresPin(),
      ),
      // app 当 host：回环对端算局域网（同机多实例 / 本机联调），PIN 审批是人点的。
      loopbackPeerIsLan: true,
      pinApprovalIsManual: true,
      trustedProxiesProvider: _kTrustedProxiesSlot,
      // TODO-961 M1b: confirm 成功后把 per-peer 凭据落库 + 供给 auth 校验的有效 token
      // 集合。两样都是运行时的（与无头服务端同一份实现）。
      onPeerPaired: HostProvided<HostPeerPaired>(_runtime.persistPairedPeer),
      pairedPeerTokensProvider: _kPairedPeerTokensSlot,
      pairedPeerCredentialsProvider: HostProvided<HostPairedPeerCredentials>(
        _runtime.loadPairedPeerCredentials,
      ),
      // 复习同步：已配对设备写进同步目录后，host 自己的 SRS 同步去抖跟一轮（srs_app_runtime.dart）。
      onClientWrite: HostProvided<HostClientWrite>(_onClientWrite),
      onClientUpload: HostProvided<HostClientUpload>(_onClientUpload),
      // 地址集（docs/specs/2026-09-28-interconnect-remote-reach.md §1）：公网 /
      // 反代地址每次 capabilities 实时读，改完不必重启互联服务。
      hostId: HostProvided<String>(hostId),
      publicUrlsProvider: HostProvided<HostPublicUrls>(
        () => _repo.getInterconnectPublicUrls(),
      ),
      // P2P 隧道挂着时带上 `p2p://` 地址（运行时每次现读）。
      extraAddressesProvider: HostProvided<HostExtraAddresses>(
        _runtime.extraAddresses,
      ),
      videoSubtitleBackfill: services.videoSubtitleBackfill,
      graphicSubtitleTrackExporter: HostProvided<GraphicSubtitleTrackExporter>(
        _graphicSubtitleTrackExporter,
      ),
      // 远程更新本机（反馈 Pp8XPyve0N）：开关 / 平台门在实现里按请求实时判。
      hostSelfUpdater: services.hostSelfUpdater.map(
        (HostSelfUpdater Function() make) => make(),
      ),
      // 限时远程调试（拍板台 Q-VhIhw-1v）：窗口是进程级的（跨互联服务重启存活，用户开一次
      // 管到点），开没开由窗口自己判，端点表据此 404。
      remoteDebug: HostProvided<RemoteDebugHost>(
        AppRemoteDebugService.instance,
      ),
      // 已配对设备跟随本机账户自动登录（开关在实现里按请求实时读）。
      leaderboardLinkHost: services.leaderboardLinkHost.map(
        (InterconnectLeaderboardLinkHost Function() make) => make(),
      ),
      // 来源共享（开关与「我的设备」判据在实现里按请求实时读）。
      sourceShareHost: services.sourceShareHost.map(
        (InterconnectSourceShareHost Function() make) => make(),
      ),
      // 插件中继（开关与「我的设备」判据同来源共享，在实现里按请求实时读）。
      pluginRelayHost: services.pluginRelayHost.flatMap(
        (InterconnectPluginRelayHost? Function() make) => switch (make()) {
          final InterconnectPluginRelayHost relay =>
            HostProvided<InterconnectPluginRelayHost>(relay),
          null => const HostNotApplicable<InterconnectPluginRelayHost>(
            '本机此刻跑不了插件（商店合规门 / 没有原生库）',
          ),
        },
      ),
      // 远程复习库（docs/specs/2026-11-01-srs-remote-review-design.md）。
      srsRemoteStoreProvider: services.srsRemoteStore,
      // 复习同步 v2 的参与状态（BUG-4320）：没确认首次同步前本机不跑本机目录那一轮。
      srsSync2Joined: services.srsSync2Joined,
      // 「互联主机」AI 提供商（反馈 M8KvhMTHVS）：每个请求现取本机 AI 设置。
      aiRelaySettings: services.aiRelaySettings,
      aiRelayClientFactory: _kAiRelayClientFactorySlot,
      modules: const <InterconnectHostModule>[],
    );
    final FushiSyncServer server = FushiSyncServer(
      syncDataDir: _syncDataDir(),
      port: port,
      token: token,
      listenScope: const FushiListenScope.lan(),
      host: assembly,
      transport: transport,
      deviceName: deviceName,
      internals: FushiHostInternals.production(),
    );
    publish(server);
    // Fushi 改名迁移（host 侧）：host 的 WebDAV 根映射到 server.syncDataDir，
    // client 的同步根是其下的 `fushi-data/` 子目录。旧安装磁盘上还留着
    // `hibiki-data/` → 本地整目录 rename（同盘原子，不搬数据）。幂等；失败留痕
    // 降级（client 会新建空新根，下次 host 启动重试），绝不挡 server 启动。
    await migrateLegacySyncRootDirectory(
      syncDataDir: server.syncDataDir,
      onError: (Object e, StackTrace st) => ErrorLogService.instance.log(
        'FushiServerController.migrateLegacySyncRoot',
        e,
        st,
      ),
    );
    // 绑端口（之前先清掉同步根下已无人读取的客户端文件箱，BUG-4991）并按开关挂上 P2P 隧道：
    // 都在运行时里，与无头服务端同一条路径。
    await _runtime.start(server);
    // BUG-1573：dispose 已经发生时，这台刚绑上的 host 已经没有拥有者了——继续往下
    // 写 `serverEnabled=true` 会打到一个可能已经关掉的 DB 上，广播也没人再拆。收干净
    // 后按失败返回（该结果没有消费者：控制器已销毁）。
    if (_disposed) {
      await _runtime.stop();
      return const FushiServerStartError('controller disposed');
    }
    await repo.setServerEnabled(true);
    // Advertise the ACTUAL bound port so peers discover the host even when the
    // requested port was 0/auto or differs from the configured one.
    // TODO-961: TXT 带上 tls 标志，发现方按它优先走 https 探测。
    await _startBroadcast(server.port, tlsEnabled: server.usesTls);
    notifyListeners();
    return const FushiServerStarted();
  }

  /// 漫画 P3：按注入的 OCR 服务工厂构造远程 OCR 任务管理器；未注入返回 null
  /// （server 端点整体关闭）。上传页图落 `<syncDataDir>/manga_ocr_jobs`（TTL
  /// 自清理），每次 [start] 新建、server stop 时其内部 disposeAll。
  ///
  /// 新管理器的串行队列接在上一个管理器的执行体停下之后（`runAfter`）：stop 不等
  /// 执行体停下就返回（BUG-4800），关了立刻再开时旧的整卷 isolate 可能还占着整套
  /// 模型，新任务先起就是两套模型同时在内存。
  MangaOcrHostJobManager _buildMangaOcrJobManager(
    MangaOcrService Function() factory,
  ) {
    final MangaOcrHostJobManager manager = MangaOcrHostJobManager(
      service: factory(),
      modelServices:
          _services.mangaOcrModelServicesFactory.valueOrNull?.call() ??
          const <String, MangaOcrService>{},
      jobRoot: Directory(
        EngineStorageArea.mangaOcrJobs.pathUnder(_syncDataDir()),
      ),
      runAfter: _lastMangaOcrJobs?.whenExecutorsStopped,
    );
    _lastMangaOcrJobs = manager;
    return manager;
  }

  /// 最近一次 [_buildMangaOcrJobManager] 建的管理器（server 停了也留着引用）：
  /// 下一个管理器的队列要等它取消掉的执行体停下。
  MangaOcrHostJobManager? _lastMangaOcrJobs;

  /// 截屏识字 host：与远程漫画 OCR 同一个 OCR 服务工厂；未注入返回 null（端点 404）。
  ScreenOcrHost _buildScreenOcrHost(MangaOcrService Function() factory) {
    return ScreenOcrHost(
      service: factory(),
      workDir: Directory(EngineStorageArea.screenOcr.pathUnder(_syncDataDir())),
      externalEngine: _selectScreenOcrEngine,
    );
  }

  /// 截屏识字跟随本机 OCR 引擎偏好（每次请求现读）：选了 Google Lens 就交给 Lens。
  ScreenOcrExternalEngine? _selectScreenOcrEngine() {
    final PrefStore? prefs = _services.prefsStore.valueOrNull?.call();
    if (prefs is! PreferencesRepository) return null;
    return selectScreenOcrEngine(
      enginePreferenceKey: prefs.mangaOcrEnginePreference,
      lens: () => GoogleLensScreenOcrEngine(
        runner: _screenOcrLens,
        language: prefs.mangaOcrLensLanguage,
        hasConsent: () => hasGoogleLensDisclosure(
          scene: GoogleLensDisclosureScene.gameScreens,
        ),
        requestConsent: _promptScreenOcrLensConsent,
      ),
    );
  }

  /// 一个常驻 Lens 客户端（复用 HTTP 连接）。
  late final GoogleLensMangaOcrService _screenOcrLens =
      GoogleLensMangaOcrService();
  bool _screenOcrConsentOpen = false;

  /// 对端截屏被同意门挡下时在本机弹一次同意框；框开着时不叠第二个。
  void _promptScreenOcrLensConsent() {
    if (_screenOcrConsentOpen) return;
    final BuildContext? ctx = _navigatorKey.currentContext;
    if (ctx == null) return;
    _screenOcrConsentOpen = true;
    unawaited(
      ensureGoogleLensDisclosure(
        ctx,
        scene: GoogleLensDisclosureScene.gameScreens,
      ).whenComplete(() => _screenOcrConsentOpen = false),
    );
  }

  /// Stop the host. [persistDisabled] writes `serverEnabled=false` (the user
  /// toggled it off); an app-exit/transient stop leaves the flag untouched so a
  /// future launch restores hosting.
  Future<void> stop({bool persistDisabled = false}) async {
    _hostRevision++;
    _lastPortConflict = null;
    _stopping++;
    try {
      await _stopHosting(persistDisabled: persistDisabled);
    } finally {
      _stopping--;
    }
  }

  Future<void> _stopHosting({required bool persistDisabled}) async {
    // BUG-1551：先让在飞的那次启动落地，再拆。否则「拨开→立刻拨关」会是：stop 看到
    // `_server == null` 空转并写 serverEnabled=false，随后 start 落地绑上端口并把
    // 意图改写回 true —— 开关显示关闭、host 却在跑并对外广播，下次启动还自动开。
    // 等的是「落地」信号而不是启动 future 本身：启动失败归 [start] 的调用方处理，这里不接它
    // 的异常；下面的拆卸对 null 句柄是幂等的。
    final Future<void>? settling = _startSettled;
    if (settling != null) await settling;
    // BUG-1573：**先摘句柄再 await**，让 stop 对并发调用幂等。dispose 自己会拆一次，
    // 而调用方（AppModel.dispose）还会 `unawaited(stop())` 一次；两次并发拆卸若各自
    // 先 await 再置空，就会各看到同一个非 null 实例、对它重复 stop。
    final LanBroadcastService? broadcast = _broadcast;
    _broadcast = null;
    final FushiSyncServer? server = _server;
    // 运行时的 stop 在第一个 await 之前就摘了句柄；它把隧道卸载排在所有在飞的对账之后再关
    // server——直连 hostStop 会被落在某次 await 里的那次 hostListen 反超，隧道对公网开着却已
    // 没有 host（BUG-4396）。端点留着（client 选路也用它），只停入站。
    final Future<void> stopped = _runtime.stop();
    await broadcast?.stop();
    await stopped;
    if (server != null) await _services.videoRemoteStopped.valueOrNull?.call();
    await _gameStreamHost?.stop(reason: 'host_shutdown');
    _detachGameStreamTexthooker();
    _gameStreamService?.dispose();
    _gameStreamService = null;
    _gameStreamHost?.removeListener(_onGameStreamHostChanged);
    _gameStreamHost?.dispose();
    _gameStreamHost = null;
    if (persistDisabled) await _repo.setServerEnabled(false);
    notifyListeners();
  }

  /// 最近一次 P2P 挂载 / 卸载 / 换中继为什么失败；下一次操作开始时清掉，null = 没失败。
  ///
  /// 失败不影响 host 本身，但必须让用户看得到：设置页把它显示在 P2P 开关下面，
  /// [setP2pEnabled] / [setP2pRelayUrls] 的调用方操作完也读它报一次。原生库 fushi_p2p 加载
  /// 不了（`NativeLibraryUnavailableError`，带库名与试过的每条路径）走的就是这里——那是部署缺陷，
  /// 不能只进日志、界面上开关照常显示已开。
  String? get p2pLastError => _runtime.p2pLastError;

  /// 切换「允许经 P2P 隧道远程连接」（docs/specs/2026-09-28-interconnect-remote-reach.md §5），
  /// host 正在跑时即时生效：写完偏好让运行时对账一次（挂载 / 卸载在它的串行队列里）。
  Future<void> setP2pEnabled(bool enabled) async {
    await _repo.setInterconnectP2pEnabled(enabled);
    await _runtime.reconcileP2p();
    notifyListeners();
  }

  /// 改自建中继：重建端点（NodeId 不变，私钥是持久的），host 在跑时重新挂上。
  Future<void> setP2pRelayUrls(List<String> urls) async {
    await _repo.setInterconnectP2pRelayUrls(urls);
    await _runtime.restartP2pEndpoint();
    notifyListeners();
  }

  /// 扫码配对：签发一次性票据并组装二维码 / 复制链接用的配对链接
  /// （docs/specs/2026-09-28-interconnect-remote-reach.md §4）。host 没在跑 → null。
  /// 重新调用即作废上一张票据（同时只有一张）。
  Future<FushiPairLink?> createPairLink() async {
    final FushiSyncServer? server = _server;
    if (server == null) return null;
    return server.buildPairLink(ticket: server.issuePairTicket());
  }

  /// 二维码窗口关闭：票据立即作废。
  void revokePairTicket() => _server?.revokePairTicket();

  /// Bounce the server so a freshly-persisted token / port takes effect.
  Future<FushiServerStartOutcome> restart() async {
    await stop();
    return start();
  }

  Future<void> _startBroadcast(
    int boundPort, {
    required bool tlsEnabled,
  }) async {
    final SyncRepository repo = _repo;
    final String deviceId = await repo.getOrCreateDeviceId();
    _broadcast = LanBroadcastService(
      deviceName: await _deviceName(),
      deviceId: deviceId,
      port: boundPort,
      tlsEnabled: tlsEnabled,
      // 本控制器自己的测试缝原样透传；生产构造时恒为 null（走默认 Bonsoir）。
      // ignore: invalid_use_of_visible_for_testing_member
      broadcastFactory: _broadcastFactory,
    );
    await _broadcast!.start();
  }

  /// Human-readable advertisement name shown to peers (host `/api/ping` + LAN
  /// broadcast). Sourced from the platform device-info service: the machine
  /// hostname on desktop, the real hardware model on mobile — never Android's
  /// meaningless "localhost" hostname (TODO-1356).
  Future<String> _deviceName() => resolveInterconnectDeviceName(_deviceInfo);

  /// 被标记为「我的设备」的已配对 peer（peerId）。只有它们能跟随本机账户自动登录。
  Future<Set<String>> ownerDevicePeerIds() => _repo.getOwnerDevicePeerIds();

  /// 配对时证明过设备钥匙的 peer（peerId）——只有它们能被标成「我的设备」。
  Future<Set<String>> deviceKeyVerifiedPeerIds() async =>
      (await _repo.getPeerDeviceKeyFingerprints()).keys.toSet();

  /// 在已配对设备列表里标记 / 取消「我的设备」。没证明过设备钥匙的 peer 标不上，
  /// 返回最终是否为「我的设备」。
  Future<bool> setOwnerDevicePeer(String peerId, bool owner) async {
    final bool result = await _repo.setOwnerDevicePeer(peerId, owner);
    notifyListeners();
    return result;
  }

  /// 可以远程永久删除本机复习笔记的「我的设备」（peerId）。
  Future<Set<String>> srsPurgePeerIds() =>
      InterconnectOwnerDeviceStore(_database()).srsPurgePeerIds();

  /// 打开 / 收回一台「我的设备」的远程永久删除授权，返回最终有没有授权。只由设置页的已配对设备列表调：不进操作目录与
  /// `config run`，AI 助手没有入口（拍板 design-srs-remote-purge 选 c）。
  Future<bool> setSrsPurgePeer(String peerId, bool allowed) async {
    final bool result = await InterconnectOwnerDeviceStore(
      _database(),
    ).setSrsPurgePeer(peerId, allowed);
    notifyListeners();
    return result;
  }

  /// 全部已配对设备（供「移除已配对设备」UI 列表）。按配对先后升序。
  Future<List<FushiPairedPeerRow>> pairedPeers() =>
      pairedInterconnectDevices(_database());

  /// TODO-961 M1b: 吊销一台已配对设备（删其 per-peer token 行，连同「我的设备」标记与设备钥匙
  /// 指纹），返回是否真的删了。删后该设备下一次请求即被 401（吊销即时生效）；配对表的**任何**
  /// 变动都由运行时广播，视图不必各自记得手动重拉（BUG-1558）。
  Future<bool> revokePeer(String peerId) => _runtime.revokePeer(peerId);

  /// 测试缝（BUG-1558）：直接驱动 server 的 [FushiSyncServer.onPeerPaired] 落库回调。
  /// 真实路径上它由 `/api/pair/v2/confirm` 成功时触发，单测里不必起一整套 HTTP。
  @visibleForTesting
  Future<void> debugPersistPairedPeer(
    FushiPairedPeerRegistration registration,
  ) => _runtime.persistPairedPeer(registration);

  /// TODO-1330 / BUG：client 提交 confirm 后收起 host 那个常驻显示 PIN 的审批弹窗
  /// （见 [_promptPairApproval]）。作为 server 的 [FushiSyncServer.onPairSessionResolved]
  /// 回调接线；只收起 [sessionId] 对应的弹窗——别的会话的 confirm / 过期不碰它。
  /// 无常驻弹窗时（免 PIN / 已关）为 no-op。
  void _dismissPendingPairPinDialog(String sessionId) {
    if (sessionId != _pairDialogSessionId) return;
    _pendingPairPinDismiss?.call();
  }

  /// 测试缝：等价 server 的 [FushiSyncServer.onPairSessionResolved] 回调。
  @visibleForTesting
  void debugPairSessionResolved(String sessionId) =>
      _dismissPendingPairPinDialog(sessionId);

  /// 测试缝（BUG-708）：直接驱动 host 审批弹窗，等价 server 调 [onPairRequest]。
  /// PIN 由 [FushiPairRequest.pin] 携带。返回值与真实审批一致（true=允许 /
  /// false=拒绝或被叠弹挡下）。
  @visibleForTesting
  Future<bool> debugPromptPairApproval(FushiPairRequest request) =>
      _promptPairApproval(request);

  /// Server callback: a peer POSTed /api/pair. Ask the host user to allow the
  /// token handout via the app-wide navigator so the prompt appears even when
  /// the user is not on the sync page. Resolves false (refuse) on a stacked
  /// request, a missing context, an explicit deny, or a 60s no-answer timeout.
  ///
  /// TODO-1330 / BUG（公网配对 PIN 时序）：把「审批结果」与「弹窗生命周期」解耦。旧
  /// 实现里 host 点「允许」会立刻 pop 弹窗抹掉 PIN，但 client 要等
  /// pair/v2 收到审批结果后才弹 PIN 输入框——于是 client 要输 PIN 时，host 屏上的 PIN
  /// 早没了。现在：点允许即把结果交回 server（[approval] completer，好让 client 拿到
  /// 会话去弹 PIN 框），但对 **pinRequired** 会话**不关窗**，继续常驻显示 PIN，直到
  /// client 提交 confirm（[onPairSessionResolved] → [_dismissPendingPairPinDialog]）、
  /// 用户手动关、或会话 TTL 超时。免 PIN 会话行为不变（无 PIN 可显示，点选即关）。
  Future<bool> _promptPairApproval(FushiPairRequest request) async {
    // 先收起一个应被本次新请求取代的旧弹窗，等它彻底 teardown（whenComplete 清共享单值
    // 态）再开新框。只有**同源**（同 sourceKey）的新请求能取代旧框，无论旧框是：
    //   (a) TODO-1330 / BUG-708：「已允许、常驻显示 PIN 等对方输入」（lingering）——同一
    //       client「取消后重新配对」不被误判为 stacked 而拒绝；
    //   (b) BUG-987：仍「审批未决」——第一次配对被 client 放弃后那个未决框会驻留至 60s
    //       autoDeny，同一 client 重试要能重新弹框。
    // 不同来源的新请求一律不取代（常驻框也不行：它显示的 PIN 正等对方输入，被任意来源
    // 顶掉就等于把别人的 PIN 换上屏），落到 _showPairApprovalDialog 的 _pairDialogOpen
    // 被拒，旧框和它的 PIN 原样保留。
    final bool supersedeStale =
        _pairDialogOpen && _isSamePairSource(request.sourceKey);
    if (supersedeStale) {
      final Completer<void> closed = Completer<void>();
      _pairDialogClosed = closed;
      _pendingPairPinDismiss?.call();
      bool closedInTime = true;
      await closed.future.timeout(
        _pairSupersedeCloseTimeout,
        onTimeout: () => closedInTime = false,
      );
      // 超时兑现：旧弹窗没在预算内 teardown（它的 whenComplete 才是清共享单值态
      // 的唯一地方）。旧实现仍继续往下走：新弹窗的会话 id / 收起句柄会被旧弹窗随后的
      // teardown 清掉，并把这个永不会被完成的
      // [_pairDialogClosed] 留在字段里——下一个要取代的请求会把它覆盖，而旧弹窗
      // 真正 teardown 时又去 complete 别人的 completer。此路径一律按失败收尾：
      // 先把自己的 completer 从共享字段摘掉，再直接拒绝本次配对（client 重试即可，
      // 那时旧弹窗已收），不开新框、不碰共享单值态。
      if (identical(_pairDialogClosed, closed)) _pairDialogClosed = null;
      if (!closedInTime) return false;
    }
    return _showPairApprovalDialog(request);
  }

  /// BUG-987：新配对请求的来源是否与当前打开的审批弹窗同源（同 sourceKey）。用于
  /// 「同源重试取代旧弹窗」。任一来源为空（无法识别来源）时保守判为不同源——不取代，
  /// 避免把两个匿名来源误当同源互相顶掉别人的审批框。
  bool _isSamePairSource(String? incoming) {
    final String? current = _pairDialogSourceKey;
    if (current == null || current.isEmpty) return false;
    if (incoming == null || incoming.isEmpty) return false;
    return current == incoming;
  }

  /// 实际展示 host 审批 / 常驻 PIN 弹窗并返回审批结果（[_promptPairApproval] 处理完
  /// 「收起上一个常驻弹窗」的异步收尾后调用）。本方法内**没有任何 await**——弹窗用
  /// unawaited 打开、结果经 [approval] completer 回传——故其对 [_navigatorKey] 当前
  /// context 的使用不跨异步间隙（避免误用陈旧 BuildContext）。
  Future<bool> _showPairApprovalDialog(FushiPairRequest request) {
    // 仍处于「审批未决」的弹窗才真正占槽——此时拒绝新请求（防恶意 peer 叠弹审批）。
    if (_pairDialogOpen) return Future<bool>.value(false);
    final BuildContext? ctx = _navigatorKey.currentContext;
    if (ctx == null) return Future<bool>.value(false);
    _pairDialogOpen = true;
    // BUG-987：记录本框来源，供同源新请求识别并取代旧框（见 _promptPairApproval）；
    // 记录会话 id，server 只为本会话的 confirm / 过期收起本框。
    _pairDialogSourceKey = request.sourceKey;
    _pairDialogSessionId = request.sessionId;

    final Completer<bool> approval = Completer<bool>();
    // 只有「真的要显示 PIN」的 pinRequired 会话才走常驻分支；免 PIN / 无 PIN 走旧的
    // 「点选即关」行为（无 PIN 可留、留了也没意义）。
    // PIN 读本请求捕获的值（跟着会话走），不读任何共享字段。
    final String? pin = request.pinRequired ? request.pin : null;
    final bool lingerAfterApprove = pin != null;
    Timer? autoDeny;
    Timer? lingerTimeout;
    BuildContext? dialogCtx;
    StateSetter? setDialogState;
    bool approvedPhase = false;
    bool popped = false;

    void popDialog() {
      final BuildContext? dc = dialogCtx;
      if (!popped && dc != null && Navigator.of(dc).canPop()) {
        popped = true;
        Navigator.pop(dc);
      }
    }

    // 外部收起句柄（client confirm 到达 / TTL 超时经此收起常驻 PIN 弹窗）。
    _pendingPairPinDismiss = popDialog;

    void onDeny() {
      if (!approval.isCompleted) approval.complete(false);
      popDialog();
    }

    // 本会话能否授予「我的设备」：client 上报了设备钥匙才有这个选项（server 给的
    // [FushiPairRequest.ownerDeviceGrant]）。旧 client / 没有设备钥匙 = 只有「允许」。
    final FushiPairOwnerDeviceGrant? ownerDeviceGrant =
        request.ownerDeviceGrant;

    void onAllow({required bool ownerDevice}) {
      // 「允许 · 这是我的设备」与「仅互联」都放行配对；前者在**本会话**的 grant 上记下
      // 选择，server 在 confirm 时只有设备钥匙验签通过才落成「我的设备」（见
      // `InterconnectHostRuntime.persistPairedPeer`）。不按 deviceId 记全局账：PIN 错 / 过期 / 被拒时 grant
      // 随会话一起丢弃，碰不到同一 deviceId 的下一次（例如扫码票据）配对。
      if (!approval.isCompleted && ownerDeviceGrant != null) {
        ownerDeviceGrant.granted = ownerDevice;
      }
      // 先把结果交回 server（免得 client 一直等），再决定是否关窗。
      if (!approval.isCompleted) approval.complete(true);
      if (lingerAfterApprove) {
        // 常驻 PIN 阶段：不关窗，转成「等对方输入此 PIN」，直到 confirm / 手动 / TTL。
        approvedPhase = true;
        setDialogState?.call(() {});
        // 安全兜底：对齐 server 会话 TTL（≈90s）到点仍没 confirm 就自动收起，避免
        // host 屏上留一个永不消失的 PIN 弹窗。
        lingerTimeout ??= Timer(kFushiPairSessionTtl, popDialog);
      } else {
        popDialog();
      }
    }

    unawaited(
      showAppDialog<void>(
        context: ctx,
        // 审批 / 常驻 PIN 阶段都统一走按钮，禁止点遮罩误关（PIN 要一直看得见）。
        barrierDismissible: false,
        builder: (BuildContext dCtx) {
          dialogCtx = dCtx;
          // Auto-refuse after 60s so a forgotten prompt never leaks the token and
          // the waiting client gets a deterministic answer. 进入常驻 PIN 阶段
          // （已允许）后失效——那时结果已交回，只等对方输入。
          autoDeny ??= Timer(const Duration(seconds: 60), () {
            if (!approvedPhase) onDeny();
          });
          return StatefulBuilder(
            builder: (BuildContext c, StateSetter setLocal) {
              setDialogState = setLocal;
              final FushiDesignTokens tokens = FushiDesignTokens.of(c);
              final bool waiting = approvedPhase;
              // PIN 只在 host 屏幕显示，绝不过线（client 只回传 HMAC proof）。仅当本会话
              // 真要求 PIN（request.pinRequired）才显示，免 PIN 会话不显示「幽灵 PIN」。
              return FushiDialogFrame(
                maxWidth: 420,
                insetPadding: EdgeInsets.symmetric(
                  horizontal: tokens.spacing.card,
                  vertical: tokens.spacing.card,
                ),
                scrollable: false,
                child: FushiModalSheetFrame(
                  title: t.sync_pair_request_title,
                  scrollable: true,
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
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      // 已允许 → 提示「等对方输入此 PIN」；未决 → 原「设备请求配对」文案。
                      Text(
                        waiting
                            ? t.sync_pair_pin_waiting
                            : t.sync_pair_request_body,
                      ),
                      SizedBox(height: tokens.spacing.gap),
                      Text(
                        _pairRequesterLabel(request),
                        style: Theme.of(c).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      // BUG-4390：app 端回环对端仍算局域网（同机多实例 / 本机联调），
                      // 但本机跑着反代 / 穿透时它可能是外网来的——如实提醒。
                      if (_isLoopbackPairSource(
                        request.remoteAddress,
                      )) ...<Widget>[
                        SizedBox(height: tokens.spacing.gap),
                        Text(
                          t.sync_pair_source_loopback_hint,
                          style: Theme.of(c).textTheme.bodySmall?.copyWith(
                            color: Theme.of(c).colorScheme.error,
                          ),
                        ),
                      ],
                      if (pin != null) ...<Widget>[
                        SizedBox(height: tokens.spacing.gap),
                        Text(t.sync_pair_pin_label),
                        SizedBox(height: tokens.spacing.gap),
                        Text(
                          pin,
                          style: Theme.of(c).textTheme.headlineMedium?.copyWith(
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                            letterSpacing: 4,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ],
                  ),
                  footer: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: tokens.spacing.gap,
                    children: waiting
                        // 常驻 PIN 阶段：只留「关闭」（结果已交回，用户输完后手动收起）。
                        ? <Widget>[
                            adaptiveDialogAction(
                              context: c,
                              isDefaultAction: true,
                              onPressed: popDialog,
                              child: Text(t.dialog_close),
                            ),
                          ]
                        : <Widget>[
                            adaptiveDialogAction(
                              context: c,
                              isDestructiveAction: true,
                              onPressed: onDeny,
                              child: Text(t.sync_pair_deny),
                            ),
                            // 「我的设备」会让这台设备能跟随本机账户自动登录（满权限），
                            // 所以默认动作（回车 / 手柄 A）落在更保守的「仅互联」上。
                            // 只在本会话可授予（client 带设备钥匙）时出现。
                            if (ownerDeviceGrant != null)
                              adaptiveDialogAction(
                                context: c,
                                onPressed: () => onAllow(ownerDevice: true),
                                child: Text(t.sync_pair_allow_owner_device),
                              ),
                            adaptiveDialogAction(
                              context: c,
                              isDefaultAction: true,
                              onPressed: () => onAllow(ownerDevice: false),
                              child: Text(t.sync_pair_allow_interconnect_only),
                            ),
                          ],
                  ),
                ),
              );
            },
          );
        },
      ).whenComplete(() {
        autoDeny?.cancel();
        lingerTimeout?.cancel();
        _pairDialogOpen = false;
        _pairDialogSourceKey = null;
        _pairDialogSessionId = null;
        _pendingPairPinDismiss = null;
        // 若有新配对正等本（常驻）弹窗收起，放行它继续（BUG-708）。
        if (_pairDialogClosed?.isCompleted == false) {
          _pairDialogClosed?.complete();
        }
        _pairDialogClosed = null;
        // 弹窗被系统/其它路径关掉而用户没点过按钮时，兜底判为拒绝。
        if (!approval.isCompleted) approval.complete(false);
      }),
    );

    return approval.future;
  }

  /// 配对来源是否本机回环（BUG-4390）。[remote] 是引擎的展示串：裸地址、
  /// `<地址> (proxied)` / `<地址> (via <代理>)` 或隧道标记，只看第一段地址。
  static bool _isLoopbackPairSource(String? remote) {
    final String first = (remote ?? '').trim().split(' ').first;
    final InternetAddress? addr = InternetAddress.tryParse(
      FushiPairingProtocol.unmapIPv4MappedAddress(first),
    );
    return addr != null && addr.isLoopback;
  }

  /// "<name> · <ip>" when both are known, else whichever is present, else a
  /// generic label so the prompt always names a requester.
  String _pairRequesterLabel(FushiPairRequest request) {
    final String name = request.deviceName?.trim() ?? '';
    final String ip = request.remoteAddress?.trim() ?? '';
    if (name.isNotEmpty && ip.isNotEmpty) return '$name · $ip';
    if (name.isNotEmpty) return name;
    if (ip.isNotEmpty) return ip;
    return t.sync_pair_unknown_device;
  }
}

/// 本进程真实的 P2P 运行时（[appInterconnectP2pRuntime]）。
class _AppInterconnectP2pHostPort implements InterconnectP2pHostPort {
  _AppInterconnectP2pHostPort(this._repo);

  final SyncRepository Function() _repo;

  @override
  Future<bool> ensure() async =>
      (await appInterconnectP2pRuntime(_repo()).ensure()) != null;

  @override
  void hostListen(int port) =>
      currentAppInterconnectP2pRuntime?.current?.hostListen(port);

  @override
  void hostStop() => currentAppInterconnectP2pRuntime?.current?.hostStop();

  @override
  String? hostPeer(int remotePort) =>
      currentAppInterconnectP2pRuntime?.current?.hostPeer(remotePort);

  @override
  List<InterconnectHostAddress> hostAddresses({required bool tls}) =>
      currentAppInterconnectP2pRuntime?.hostAddresses(tls: tls) ??
      const <InterconnectHostAddress>[];

  @override
  Future<void> restart() async => currentAppInterconnectP2pRuntime?.restart();

  /// 端点留着：client 选路也用它。
  @override
  Future<void> release() async {}
}

/// 探测可用的互联监听端口：先从 [preferredStart] 起顺序尝试 [scanCount] 个相邻端口
/// （例如默认 38765 被占时优先挑 38766、38767…），都不空闲再交由系统分配临时空闲口。
Future<int?> findAvailableInterconnectPort({
  required int preferredStart,
  int scanCount = 20,
  InternetAddress? bindAddress,
}) async {
  final InternetAddress address = bindAddress ?? InternetAddress.anyIPv4;
  final int start = preferredStart.clamp(1024, 65535);
  for (int i = 0; i < scanCount; i++) {
    final int candidate = start + i;
    if (candidate > 65535) break;
    try {
      final ServerSocket probe = await ServerSocket.bind(address, candidate);
      final int bound = probe.port;
      await probe.close();
      return bound;
    } on SocketException {
      // 该端口已被占用，继续试下一个。
    }
  }
  try {
    final ServerSocket probe = await ServerSocket.bind(address, 0);
    final int bound = probe.port;
    await probe.close();
    return bound;
  } on SocketException {
    return null;
  }
}
