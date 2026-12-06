import 'dart:io' show Platform;

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_platform.dart';

import 'package:fushi/src/anki/ankimobile_repository.dart';
import 'package:fushi/src/media/music/apple_music/apple_music_bridge.dart';
import 'package:fushi/src/anki/sync_client/anki_sync_client_repository.dart';
import 'package:fushi/src/anki/sync_client/anki_sync_host.dart';
import 'package:fushi_engine/anki_sync/anki_sync_session.dart';
import 'package:fushi/src/platform/android/android_directory_service.dart';
import 'package:fushi/src/platform/android/android_lifecycle_service.dart';
import 'package:fushi/src/platform/android/android_clipboard_service.dart';
import 'package:fushi/src/platform/android/android_permission_service.dart';
import 'package:fushi/src/platform/android/android_device_info_service.dart';
import 'package:fushi/src/platform/desktop/desktop_directory_service.dart';
import 'package:fushi/src/platform/desktop/desktop_lifecycle_service.dart';
import 'package:fushi/src/platform/desktop/desktop_clipboard_service.dart';
import 'package:fushi/src/platform/desktop/desktop_permission_service.dart';
import 'package:fushi/src/platform/desktop/desktop_device_info_service.dart';
import 'package:fushi/src/platform/ios/ios_directory_service.dart';
import 'package:fushi/src/platform/ios/ios_lifecycle_service.dart';
import 'package:fushi/src/platform/ios/ios_clipboard_service.dart';
import 'package:fushi/src/platform/ios/ios_permission_service.dart';
import 'package:fushi/src/platform/ios/ios_device_info_service.dart';
import 'package:fushi/src/platform/host_platform.dart';

/// Anki 后端工厂：[settingsStore] 非 null 时新实例读写它而不是进程级装配点
/// （`BaseAnkiRepository.defaultSettingsStore`）。反馈 biLEesNqWb：浏览器扩展所选的
/// 非激活配置用只读设置视图建仓库，同一后端、按那个配置的牌组 / 字段映射制卡。
typedef AnkiRepositoryFactory =
    BaseAnkiRepository Function({AnkiSettingsStore? settingsStore});

/// Holds all platform-specific service implementations.
///
/// Created once in `main()` before `runApp()` and passed to [AppModel] as a
/// constructor parameter. This avoids the need for `AppModel` to know which
/// platform it runs on or to hold a `Ref`.
class PlatformServices {
  final PlatformDirectoryService directory;
  final PlatformLifecycleService lifecycle;
  final PlatformClipboardService clipboard;
  final PlatformPermissionService permission;
  final PlatformDeviceInfoService deviceInfo;
  final AnkiRepositoryFactory _createDefaultAnkiRepository;
  final AnkiRepositoryFactory? _createMobileAnkiConnectRepository;

  /// 本平台的原生 Anki 后端是否受限、因而提供「改用 AnkiConnect」这条路
  /// （Android 的 AnkiDroid / iOS 的 AnkiMobile 都是）。桌面本来就走 AnkiConnect，
  /// 没有这条支路。
  final bool _isMobile;
  bool _useAnkiConnectOnMobile = false;

  /// 「Anki 同步客户端」会话（全 app 一份）；null = 本机没有 `fushi-anki-sync`。
  final AnkiSyncSession? Function() _ankiSyncSession;
  bool _useAnkiSyncClient = false;

  /// Typed reference to the Android clipboard impl, when running on Android.
  /// Holding the concrete type here (rather than an `is`/`as` downcast in
  /// [init]) makes the SDK-version dependency explicit and turns an impl
  /// rename/swap into a compile error instead of a silent no-op (HBK-AUDIT-134).
  final AndroidClipboardService? _androidClipboard;

  /// 本进程跑在 Windows 上吗。
  ///
  /// 收在这里而不是让调用方各自读 `Platform.isWindows`：本类的职责（见类注释）就是
  /// 「让 [AppModel] 不必知道自己跑在哪个平台」，而模块可用性判据
  /// （[ModuleId.availableOn]，galgame 只做 Windows 端）此前绕过本类直读
  /// `dart:io`，于是 widget 测试没有任何缝去声明「这条用例讲的是 Windows」——
  /// 表现为一批仪表盘游戏用例在 Windows 本机全绿、在 Linux CI 上必红。
  /// 默认值仍取真实平台，生产行为不变。
  final bool isWindows;

  /// 本进程跑在桌面端吗（Windows / macOS / Linux）。同上，默认取真实平台。
  final bool isDesktop;

  /// 本进程跑在 iOS 上吗。同上，默认取真实平台。
  ///
  /// 单列一个字段而不是让调用方写 `!isDesktop && !isAndroid`：iOS 在
  /// [ModuleId.availableOn] 里承载的是 App Store 合规边界
  /// （[StoreRestrictedCapability]），与「移动端」这个技术分类不是一回事——
  /// Android 同为移动端却不受任何一条商店限制约束。
  final bool isIOS;

  /// 本进程跑在 Android 上吗。同上，默认取真实平台。
  ///
  /// 目前没有模块按它区分（串流接收端已覆盖全部平台）；保留它让模块判据始终
  /// 拿到完整的平台元组。
  final bool isAndroid;

  /// 本平台有没有 audio_service 的系统媒体会话实现（Android / iOS / macOS：通知、
  /// 锁屏、Now Playing 控制）。默认取真实平台。
  ///
  /// 收在这里同 [isWindows]：音乐会话据此决定要不要起 `AudioService.init`，而那一步
  /// 会连带构造 `DefaultCacheManager`、在后台调 path_provider。此前判据是
  /// `MusicSession` 里直读 `Platform` 的静态量，widget 测试没有缝，macOS 宿主上一放音乐
  /// 就真去起系统媒体会话，测试绑定里没有插件实现 → 未捕获的 MissingPluginException
  /// （Windows / Linux 宿主上判据为 false，同一用例不红）。
  final bool hasSystemMediaSession;

  /// 本平台的 Apple Music（MusicKit）桥工厂；没有能整曲播放的 MusicKit 播放器回 null。默认取
  /// 真实平台（[createAppleMusicBridge]）。
  ///
  /// 收在这里同 [hasSystemMediaSession]：原生桥一建好就订阅 `apple_music/events` 事件通道，
  /// 此前账号直接调按 `Platform` 选桥的顶层函数，widget 测试没有缝，macOS 14+ 宿主上一起
  /// 播放器就真去订阅原生通道，测试绑定里没有插件实现 → 未捕获的 MissingPluginException
  /// （Windows / Linux 宿主选的是网页桥 / null，同一用例不红）。
  final AppleMusicBridge? Function() appleMusicBridgeFactory;

  PlatformServices({
    required this.directory,
    required this.lifecycle,
    required this.clipboard,
    required this.permission,
    required this.deviceInfo,
    required AnkiRepositoryFactory createAnkiRepository,
    AnkiRepositoryFactory? createMobileAnkiConnectRepository,
    bool isMobile = false,
    AndroidClipboardService? androidClipboard,
    bool? isWindows,
    bool? isDesktop,
    bool? isIOS,
    bool? isAndroid,
    bool? hasSystemMediaSession,
    AppleMusicBridge? Function()? appleMusicBridgeFactory,
    AnkiSyncSession? Function()? ankiSyncSession,
  }) : _ankiSyncSession = ankiSyncSession ?? (() => sharedAnkiSyncSession),
       isWindows = isWindows ?? hostPlatform.isWindows,
       isDesktop = isDesktop ?? hostPlatform.isDesktop,
       isIOS = isIOS ?? hostPlatform.isIOS,
       isAndroid = isAndroid ?? hostPlatform.isAndroid,
       hasSystemMediaSession =
           hasSystemMediaSession ??
           (hostPlatform.isMobile || hostPlatform.isMacOS),
       appleMusicBridgeFactory =
           appleMusicBridgeFactory ?? createAppleMusicBridge,
       _createDefaultAnkiRepository = createAnkiRepository,
       _createMobileAnkiConnectRepository = createMobileAnkiConnectRepository,
       _isMobile = isMobile,
       _androidClipboard = androidClipboard,
       assert(
         !isMobile || createMobileAnkiConnectRepository != null,
         'Mobile requires an AnkiConnect repository factory.',
       );

  /// Creates the active Anki backend. 移动端保留各自的原生后端（AnkiDroid /
  /// AnkiMobile）作为升级安全的默认值，但可显式改用一台可达的 AnkiConnect。
  ///
  /// [settingsStore]：见 [AnkiRepositoryFactory]。后端**选择**（同步客户端 / 移动端
  /// AnkiConnect）是设备设置，不随它变。
  BaseAnkiRepository createAnkiRepository({AnkiSettingsStore? settingsStore}) {
    if (_useAnkiSyncClient) {
      return AnkiSyncClientRepository(
        session: _ankiSyncSession(),
        settingsStore: settingsStore,
      );
    }
    if (_isMobile && _useAnkiConnectOnMobile) {
      return _createMobileAnkiConnectRepository!(settingsStore: settingsStore);
    }
    return _createDefaultAnkiRepository(settingsStore: settingsStore);
  }

  bool get useAnkiConnectOnMobile => _isMobile && _useAnkiConnectOnMobile;

  /// 本平台是否提供「改用 AnkiConnect」这个选项（设置页据此显示开关）。
  bool get offersMobileAnkiConnectChoice => _isMobile;

  /// 本机带了 `fushi-anki-sync`，可以用「Anki 同步客户端」后端（设置页据此显示）。
  bool get offersAnkiSyncClient => _ankiSyncSession() != null;

  AnkiSyncSession? get ankiSyncSession => _ankiSyncSession();

  bool get useAnkiSyncClient => _useAnkiSyncClient;

  /// 运行时后端选择。本机没有 helper 时恒为 false：存储里记着 true 也不会把
  /// 制卡路由到一个起不来的后端（换到没带 helper 的设备上恢复备份就是这种情况）。
  void setUseAnkiSyncClient(bool value) {
    _useAnkiSyncClient = value && offersAnkiSyncClient;
  }

  /// 运行时后端选择。判据只有 [AnkiSettings.ankiConnectUsableOnMobile] 一份——
  /// 这里不再自己写一遍 `value && apiKey.isNotEmpty`，否则与 UI 门控、启动期修复
  /// 三处迟早漂开（BUG-1608）。
  void setUseAnkiConnectOnMobile(bool value, {String apiKey = ''}) {
    if (!_isMobile) return;
    _useAnkiConnectOnMobile = AnkiSettings(
      useAnkiConnectOnMobile: value,
      ankiConnectApiKey: apiKey,
    ).ankiConnectUsableOnMobile;
  }

  /// Cross-service wiring that requires async initialisation.
  ///
  /// Must be called once during app startup (e.g. in [AppModel.initialise])
  /// after all services are constructed.
  Future<void> init() async {
    await _androidClipboard?.init();
    await restoreAnkiBackendSelection();
  }

  /// 按持久化的 Anki 设置重新选后端（同步客户端 / 移动端 AnkiConnect）。
  ///
  /// 启动时由 [init] 调一次；常驻的 `:popup` 进程 / 悬浮词典在发现主 app 改过偏好
  /// （跨进程 prefs_version 变了）时再调，否则主 app 切了后端，应用外制卡仍走旧后端。
  /// 幂等：只读设置；唯一的写是下面那条存量坏状态修复，修过一次就不再命中。
  Future<void> restoreAnkiBackendSelection() async {
    final AnkiSettings settings = await _createDefaultAnkiRepository()
        .loadSettings();
    setUseAnkiSyncClient(settings.useAnkiSyncClient);
    if (_isMobile) {
      setUseAnkiConnectOnMobile(
        settings.useAnkiConnectOnMobile,
        apiKey: settings.ankiConnectApiKey,
      );
      // 存量坏状态修复：开关记着 true 但 key 空（BUG-1608 之前的版本允许出现这种
      // 组合）。把存储对齐到运行时事实——运行时已经回落原生后端了，存储再声称
      // 「开着」只会让设置页显示一个不生效的开关。
      //
      // 这条**只**为老数据兜底：BUG-1608 之后，清空 key 的那一刻设置页就会立即
      // 关掉开关并明确告知用户，正常路径不再产生这种组合，所以这里静默改写不会
      // 再在用户眼皮底下发生。
      if (settings.useAnkiConnectOnMobile && !_useAnkiConnectOnMobile) {
        await _createDefaultAnkiRepository().updateSettings(
          (AnkiSettings current) =>
              current.copyWith(useAnkiConnectOnMobile: false),
        );
      }
    }
  }

  /// Constructs the correct service bundle for the current platform.
  factory PlatformServices.forCurrentPlatform() {
    if (Platform.isAndroid) {
      final AndroidDeviceInfoService deviceInfo = AndroidDeviceInfoService();
      final AndroidClipboardService clipboard = AndroidClipboardService(
        deviceInfo,
      );
      return PlatformServices(
        directory: AndroidDirectoryService(),
        lifecycle: AndroidLifecycleService(),
        clipboard: clipboard,
        permission: AndroidPermissionService(deviceInfo),
        deviceInfo: deviceInfo,
        createAnkiRepository: AnkiRepository.new,
        createMobileAnkiConnectRepository: AnkiConnectRepository.new,
        isMobile: true,
        androidClipboard: clipboard,
      );
    }
    if (Platform.isIOS) {
      return PlatformServices(
        directory: IosDirectoryService(),
        lifecycle: IosLifecycleService(),
        clipboard: IosClipboardService(),
        permission: IosPermissionService(),
        deviceInfo: IosDeviceInfoService(),
        // AnkiMobile 仍是默认（装了 Anki 的 iPhone 上开箱即用，升级安全）。
        // AnkiConnect 走纯 HTTP，iOS 上与 Android 一样可用——指向局域网里那台跑着
        // Anki 桌面版的机器即可。接上它，iOS 才第一次拥有 Lapis 样式客制化等
        // 「要改已存在 note type」的能力（AnkiMobile 只有加卡的 URL scheme）。
        createAnkiRepository: AnkiMobileRepository.new,
        createMobileAnkiConnectRepository: AnkiConnectRepository.new,
        isMobile: true,
      );
    }
    return PlatformServices(
      directory: DesktopDirectoryService(),
      lifecycle: DesktopLifecycleService(),
      clipboard: DesktopClipboardService(),
      permission: DesktopPermissionService(),
      deviceInfo: DesktopDeviceInfoService(),
      createAnkiRepository: AnkiConnectRepository.new,
    );
  }
}
