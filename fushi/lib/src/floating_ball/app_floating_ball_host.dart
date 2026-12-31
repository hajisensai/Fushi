/// 全局悬浮球宿主：挂在 `main.dart` 根 builder 的 Stack 上（导航之上、查词弹窗
/// 宿主之下），任何页面都在。设计见 `docs/specs/2026-09-28-floating-ball.md`。
///
/// 三件事：
///  1. 应用内球（设置 → 悬浮球 → 应用内，默认开）：复用 [ReaderFloatingBall]（同一套
///     停靠 / 拖动 / 展开几何），活动范围是整窗扣掉系统 inset；按钮 = 用户为当前
///     路由所属场景勾选的按钮（页面此刻提供不了的专属按钮跳过）。
///  2. Android 应用外（设置 → 悬浮球 → 应用外，默认关）：按偏好起停原生
///     `FloatingBallService`，并把前后台状态告诉它（前台时原生球隐藏，应用内球
///     开着就由本球接管）。
///  3. 外部查词入口（iOS App Intent / `fushi://lookup` 深链）：排队到 app 初始化
///     完成，再交给应用内查词弹窗；Android 系统球「查词」（打开查词页）、「拍照
///     查词」（开相机）与「立即同步」同样排队。
///  4. 系统球上点「关闭」= 用户关掉了应用外悬浮球：同步关掉设置里的「应用外」开关，
///     两边始终一致（否则下次回到 Fushi 又会按开关把球拉起来）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi/src/models/theme_notifier.dart' show ThemeNotifier;
import 'package:fushi_anki/fushi_anki_core.dart' show MiningRequestOverrides;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/floating_ball/camera_ocr_photo.dart';
import 'package:fushi/src/floating_ball/desktop_system_ball_assets.dart';
import 'package:fushi/src/utils/components/accent_logo_image.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/floating_ball/floating_ball_channel.dart';
import 'package:fushi/src/feedback/feedback_diagnostics.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart';
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi/src/floating_ball/screen_ocr_card_frame.dart';
import 'package:fushi/src/floating_ball/screen_ocr_card_image.dart';
import 'package:fushi/src/floating_ball/screen_ocr_picker.dart';
import 'package:fushi/src/floating_ball/screen_ocr_recognition_cancellation.dart';
import 'package:fushi/src/floating_ball/screen_ocr_text_block.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart'
    show
        OverlayMiningHandler,
        ScreenOcrFramePick,
        screenOcrOverlayMiningHandler;
import 'package:fushi/src/lookup/main_window_excursion.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart'
    show CrossAppAudioSnapshot;
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/global_lookup_render.dart' show OverlayNotice;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ai/agent/ai_agent_ui_context.dart';
import 'package:fushi/src/pages/implementations/ai_agent_page.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/ocr/google_lens_screen_ocr.dart';
import 'package:fushi/src/ocr/local_screen_ocr.dart';
import 'package:fushi/src/ocr/system_ocr_error_text.dart'
    show systemOcrLanguageErrorMessage;
import 'package:fushi/src/ocr/screen_ocr_engine.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi/src/ocr/system_ocr_setup_dialog.dart';
import 'package:fushi/src/platform/mobile/android_picture_in_picture.dart';
import 'package:fushi/src/platform/sensor_housing_edge.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_floating_ball.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart' show ProfileRow, computeWithRoots;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/gallery_image_picker.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/visual_search/visual_search_flow.dart'
    show offerVisualSearchAfterOcr;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';

/// 外部查词请求（App Intent / 深链）。app 未初始化时先存着，宿主就绪后取走。
final ValueNotifier<String?> pendingExternalLookup = ValueNotifier<String?>(
  null,
);

/// Android 系统球「查词」：Fushi 已被拉到前台，等 app 就绪后打开查词页。
final ValueNotifier<bool> pendingOpenLookupPage = ValueNotifier<bool>(false);

/// Android 系统球「拍照查词」：Fushi 已被拉到前台，等 app 就绪后开相机。
final ValueNotifier<bool> pendingCameraOcr = ValueNotifier<bool>(false);

/// 主屏小组件 / 控制中心「剪贴板查词」（`fushi://widget/clipboard_lookup`）：Fushi 已被拉到
/// 前台，等 app 就绪后读剪贴板查词（iOS 读剪贴板只能在前台）。
final ValueNotifier<bool> pendingClipboardLookup = ValueNotifier<bool>(false);

/// Android 系统球「立即同步」：Fushi 已被拉到前台，等 app 就绪后跑一轮同步。
final ValueNotifier<bool> pendingSync = ValueNotifier<bool>(false);

/// 系统球「AI」：Fushi 已被拉到前台，等 app 就绪后打开 AI 浮层（spec §6.4）。
final ValueNotifier<bool> pendingOpenAi = ValueNotifier<bool>(false);

/// Android 系统球「切换配置」：Fushi 已被拉到前台，等 app 就绪后弹出配置选择。
final ValueNotifier<bool> pendingProfileSwitch = ValueNotifier<bool>(false);

/// 截屏 / 拍照识字报「系统 OCR 模型未就绪」：等 app 就绪后弹出模型配置（BUG-2906）。
/// Android 截屏 OCR 在原生服务里识别，报错时原生把 Fushi 拉到前台再经通道置位。
final ValueNotifier<bool> pendingSystemOcrSetup = ValueNotifier<bool>(false);

/// 从应用外交来一个要查的词（iOS App Intent、`fushi://lookup?word=`）。
void deliverExternalLookup(String word) {
  final String trimmed = word.trim();
  if (trimmed.isEmpty) return;
  pendingExternalLookup.value = trimmed;
}

/// 应用内球的活动范围：整窗扣掉系统 inset。
///
/// 左右两侧只扣真正挡住画面的那一侧：Android（`shortEdges`）本就只在刘海侧上报
/// inset；iOS 横屏却左右**对称**上报外壳深度（实测 iPhone 17 Pro 各 61.6），照扣
/// 会让球在没有灵动岛的那一侧也停在离屏幕边一大截的黑边中间、贴不到边。
/// [sensorHousingEdge] 是外壳所在的边（[FloatingBallChannel.sensorHousingEdge]）：
/// 在左 / 右时，对侧的水平 inset 归零；未知时保守地两侧都扣。
///
/// 旋转那一帧新 inset 可能先于新外壳边到达：竖 ↔ 横时旧值是 up / down（两侧照扣）
/// 或 left / right 遇上竖屏（左右 inset 本就为 0），都无害；只有横屏左 ↔ 右翻转
/// 会错侧，那条靠原生在界面方向变化时推送新值（见宿主的 `_sensorHousingEdge`）。
Rect appFloatingBallViewport(
  Size window,
  EdgeInsets viewPadding, {
  AxisDirection? sensorHousingEdge,
}) {
  final EdgeInsets inset = obstructedSafeInsets(viewPadding, sensorHousingEdge);
  return Rect.fromLTRB(
    inset.left,
    inset.top,
    window.width - inset.right,
    window.height - inset.bottom,
  );
}

/// 原生系统球的按钮文案（原生侧不维护多语言）。
Map<String, String> floatingBallNativeLabels() => <String, String>{
  FloatingBallGlobalAction.lookup.storageValue: t.floating_ball_action_lookup,
  FloatingBallGlobalAction.popupLookup.storageValue:
      t.floating_ball_action_popup_lookup,
  FloatingBallGlobalAction.clipboard.storageValue:
      t.floating_ball_action_clipboard,
  FloatingBallGlobalAction.screenOcr.storageValue:
      t.floating_ball_action_screen_ocr,
  FloatingBallGlobalAction.cameraOcr.storageValue:
      t.floating_ball_action_camera_ocr,
  FloatingBallGlobalAction.sync.storageValue: t.sync_now,
  FloatingBallGlobalAction.switchProfile.storageValue:
      t.floating_ball_action_switch_profile,
  FloatingBallGlobalAction.feedback.storageValue: t.feedback_title,
  FloatingBallGlobalAction.ai.storageValue: t.floating_ball_action_ai,
  'open_app': t.floating_ball_action_open_app,
  'close': t.floating_ball_action_close,
  'ball': t.reader_floating_ball,
  'notification': t.floating_ball_notification,
  'ocr_notification': t.floating_ball_ocr_notification,
  'ocr_hint': t.floating_ball_ocr_pick_hint,
  // 选取层顶部提示条尾的 ✕ 关闭（反馈 Z0JMfFZXQ9，原生 ScreenOcrService.LABEL_CLOSE）。
  'ocr_close': t.floating_ball_ocr_close,
  'ocr_no_text': t.floating_ball_ocr_empty,
  'ocr_model_unavailable': t.floating_ball_ocr_model_unavailable,
  'ocr_failed': t.floating_ball_ocr_failed,
  // 截屏确认框的宿主 Activity 被系统静默拦下（vivo「后台弹出界面」等）时的提示
  // （BUG-3603，原生 ScreenCaptureRequestActivity.LABEL_LAUNCH_BLOCKED）。
  'ocr_launch_blocked': t.floating_ball_ocr_launch_blocked,
  // 保持截屏会话时的常驻通知（原生 ScreenOcrService.LABEL_SESSION_*）。
  'ocr_session_notification': t.screen_ocr_session_notification,
  'ocr_session_hint': t.screen_ocr_session_hint,
  'ocr_session_stop': t.screen_ocr_session_stop,
  // 识别中通知上的「取消」（BUG-4790，原生 ScreenOcrService.LABEL_CANCEL）。
  'ocr_cancel': t.cancel,
};

/// 全局按钮的图标：应用内球与原生系统球共用这一张表（FushiIcons 语义图标；
/// Android 原生按码位从 app 自带的 FushiSymbols 字体取字形，桌面由 Dart 画成
/// PNG），两边画出来是同一颗。
IconData floatingBallGlobalActionIcon(FloatingBallGlobalAction action) =>
    switch (action) {
      FloatingBallGlobalAction.lookup => FushiIcons.search,
      FloatingBallGlobalAction.popupLookup => FushiIcons.pictureInPicture,
      FloatingBallGlobalAction.clipboard => FushiIcons.paste,
      FloatingBallGlobalAction.screenOcr => FushiIcons.ocr,
      FloatingBallGlobalAction.cameraOcr => FushiIcons.camera,
      FloatingBallGlobalAction.sync => FushiIcons.sync,
      FloatingBallGlobalAction.switchProfile => FushiIcons.profiles,
      FloatingBallGlobalAction.feedback => FushiIcons.forum,
      FloatingBallGlobalAction.ai => FushiIcons.aiAssistant,
    };

/// 「关闭悬浮球」按钮的图标（应用内 / 应用外同一颗）。
const IconData kFloatingBallCloseIcon = FushiIcons.close;

/// 原生系统球「打开 Fushi」按钮的图标。
const IconData kFloatingBallOpenAppIcon = FushiIcons.openInNew;

/// 原生系统球每颗按钮的图标（与应用内球同一颗 IconData）。
Map<String, IconData> floatingBallNativeIconData() => <String, IconData>{
  for (final FloatingBallGlobalAction action in FloatingBallGlobalAction.values)
    action.storageValue: floatingBallGlobalActionIcon(action),
  'open_app': kFloatingBallOpenAppIcon,
  'close': kFloatingBallCloseIcon,
};

/// 原生系统球的按钮图标（FushiSymbols 码位，Android 用）。常量 IconData 在
/// Dart 里被引用，图标字体按码位裁剪时这些字形才会留下，原生侧才取得到。
Map<String, int> floatingBallNativeIcons() => <String, int>{
  for (final MapEntry<String, IconData> e
      in floatingBallNativeIconData().entries)
    e.key: e.value.codePoint,
};

/// 原生系统球的配色：取当前主题，与应用内球（M3E FAB menu）同源——
/// - `ballContainer` / `onBallContainer`：球本体 FAB（primaryContainer）；
/// - `buttonContainer` / `onButtonContainer`：tonal 小圆钮（secondaryContainer）
///   与图标色；
/// - `outline`：描边，只有墨水屏不透明（此时上面两组都降级成 surface /
///   onSurface，「描边无填色」），其余为全透明（原生不画环）；
/// - `ballOpen` / `onBallOpen`：展开态球变成的关闭钮（primary 底 + onPrimary ×，
///   墨水屏 surface / onSurface）；
/// - `surface` / `onSurface` / `primary`：截屏识字冻结层的行框与提示条沿用。
///
/// 原生侧持久化这张表（Android 存 SharedPreferences），主题一变 Dart 重新下发
/// （配色进起球签名）。
Map<String, int> floatingBallNativeColors(
  ColorScheme colors, {
  bool eink = false,
}) => <String, int>{
  'surface': colors.surface.toARGB32(),
  'onSurface': colors.onSurface.toARGB32(),
  'primary': colors.primary.toARGB32(),
  'ballContainer': (eink ? colors.surface : colors.primaryContainer).toARGB32(),
  'onBallContainer': (eink ? colors.onSurface : colors.onPrimaryContainer)
      .toARGB32(),
  'buttonContainer': (eink ? colors.surface : colors.secondaryContainer)
      .toARGB32(),
  'onButtonContainer': (eink ? colors.onSurface : colors.onSecondaryContainer)
      .toARGB32(),
  'outline': eink ? colors.onSurface.toARGB32() : 0x00000000,
  'ballOpen': (eink ? colors.surface : colors.primary).toARGB32(),
  'onBallOpen': (eink ? colors.onSurface : colors.onPrimary).toARGB32(),
};

/// 展开态球（M3E FAB menu 的关闭钮）上那颗 × 的图标 PNG 键：桌面原生球在
/// iconImages 里按这个键取，着 `onBallOpen` 色（按钮图标是 `onButtonContainer`）。
const String kFloatingBallNativeBallCloseKey = 'ball_close';

/// 应用内球在 [scope] 场景有没有这颗全局按钮。查词模块开关只管应用外球的「打开
/// 查词页」，与应用内无关。
bool floatingBallInAppActionAvailable(
  FloatingBallGlobalAction action, {
  required FloatingBallScope scope,
}) => action.availableIn(
  scope,
  isAndroid: Platform.isAndroid,
  isIOS: Platform.isIOS,
  isDesktop: isDesktopSystemBallPlatform,
  lookupModuleEnabled: true,
  globalLookupSupported: GlobalLookupController.isSupported,
);

/// 本平台有没有应用外悬浮球。
bool get floatingBallSystemBallSupported =>
    FloatingBallScope.systemBallSupported(
      isAndroid: Platform.isAndroid,
      isDesktop: isDesktopSystemBallPlatform,
    );

/// 应用外球上有没有这颗全局按钮（桌面另有一套，「打开查词页」受查词模块开关
/// 约束，见 [FloatingBallGlobalAction.availableIn]）。
bool floatingBallSystemActionAvailable(
  FloatingBallGlobalAction action, {
  required bool lookupModuleEnabled,
}) => action.availableIn(
  FloatingBallScope.system,
  isAndroid: Platform.isAndroid,
  isIOS: Platform.isIOS,
  isDesktop: isDesktopSystemBallPlatform,
  lookupModuleEnabled: lookupModuleEnabled,
  globalLookupSupported: GlobalLookupController.isSupported,
);

/// 桌面系统球动作落到的执行面：全局查词覆盖窗与主窗。宿主只决定「哪颗按钮走
/// 哪条路、参数按什么单位交出去」，测试替换本类来钉住这层分发。
///
/// 收起 / 放回查词卡、记下 / 放回主窗、拉主窗到前台这几样借主窗的原生面继承自
/// [MainWindowExcursionPort]（截屏识字框选截图经 [runMainWindowExcursion] 借主窗）。
class DesktopSystemBallActionTarget extends MainWindowExcursionPort {
  const DesktopSystemBallActionTarget();

  /// 全局查词覆盖窗此刻能不能接查词（平台支持且启动过）。
  bool get overlayLookupAvailable =>
      GlobalLookupController.instance.isAvailable;

  /// 查前台程序当前选中的文字（与全局查词热键同一条路径）。
  Future<void> lookupSelection() => GlobalLookupController.instance
      .triggerSelectionLookup(source: 'floatingBall');

  /// 在覆盖窗里给一句提示，不抢前台；接不了时返回 false
  /// （见 [GlobalLookupController.showNotice]）。
  Future<bool> showNotice(OverlayNotice notice) =>
      GlobalLookupController.instance.showNotice(notice);

  /// 在覆盖窗里查 [text]；参数与 [GlobalLookupController.lookupText] 同义。
  Future<bool> lookupText(
    String text, {
    String sentence = '',
    Rect? anchorScreenRect,
    GlobalLookupPhysicalPlacement? physicalPlacement,
    OverlayMiningHandler? miningHandler,
    Future<CrossAppAudioSnapshot?>? sentenceAudio,
    OverlayExcursionContext? excursion,
  }) => GlobalLookupController.instance.lookupText(
    text,
    sentence: sentence,
    anchorScreenRect: anchorScreenRect,
    physicalPlacement: physicalPlacement,
    miningHandler: miningHandler,
    sentenceAudio: sentenceAudio,
    excursion: excursion,
  );

  /// 在覆盖窗里查一段没有被点字位置的整段文字（剪贴板）：卡片顶部源文本条显示全文、
  /// 点字原地重查；参数与 [GlobalLookupController.lookupWholeText] 同义。
  Future<bool> lookupWholeText(
    String text, {
    GlobalLookupPhysicalPlacement? physicalPlacement,
    Future<CrossAppAudioSnapshot?>? sentenceAudio,
  }) => GlobalLookupController.instance.lookupWholeText(
    text,
    physicalPlacement: physicalPlacement,
    sentenceAudio: sentenceAudio,
  );

  /// 识别一张截图：[engine] 是宿主按截屏识字引擎设置解析出的识别器（本机模型
  /// [LocalScreenOcr] / 设备自带 / [GoogleLensScreenOcr]，见 [resolveScreenOcrEngine]）；
  /// null 时走设备自带（macOS Vision / Windows.Media.Ocr，按屏幕截图识别）。
  /// [language] 见 [PreferencesRepository.screenOcrLanguage]。
  Future<SystemOcrPageResult> recognize(
    Uint8List png, {
    required String language,
    SystemOcrPlatform? engine,
  }) => (engine ?? const MethodChannelSystemOcr(screenText: true)).recognize(
    png,
    language: language,
  );

  /// 本机 OCR 模型此刻能不能识别：截屏识字引擎「跟随全局」时据此在本机模型与设备
  /// 自带之间选（[resolveScreenOcrEngine]）。
  /// [localModel] 只在要问时才建（建它要读 OCR 服务 provider）。
  Future<bool> localModelReady(SystemOcrPlatform Function() localModel) =>
      localModel().isAvailable();

  /// 本设备是否已同意把截屏发给 Google Lens。[scene] 是桌面冻结层
  /// （[GoogleLensDisclosureScene.desktopScreens]）或 Android 悬浮球
  /// （[GoogleLensDisclosureScene.mobileScreens]），两者共用一份同意记录。
  Future<bool> hasLensConsent({required GoogleLensDisclosureScene scene}) =>
      hasGoogleLensDisclosure(scene: scene);

  /// 弹截屏上传 Google Lens 的同意框（在主窗里）；[scene] 决定文案（桌面说显示器、
  /// 手机说屏幕）。
  Future<bool> askLensConsent(
    BuildContext context, {
    required GoogleLensDisclosureScene scene,
  }) => ensureGoogleLensDisclosure(context, scene: scene);
}

/// 最近一次起球闭包（[_AppFloatingBallHostState._syncSystemBall]）的 Future。
/// 测试 await 它来确认闭包真的跑完了再断言，而不是等一段时间碰运气。
@visibleForTesting
Future<void>? debugLatestSystemBallSync;

/// 最近一次「按新的自动恢复选项落定已关闭的球」（关掉对应显示开关）的落盘
/// Future。测试 await 它确认写库真的完成，再断言 / 拆库。
@visibleForTesting
Future<void>? debugLatestClosedBallSettle;

/// 桌面截屏识字此刻开着的冻结层（宿主只有一个，见 [_AppFloatingBallHostState]）。
_DesktopScreenOcrSession? _activeDesktopScreenOcr;

/// 集成测试用：此刻冻结层截的显示器（屏幕物理像素）与识别出的行（截图像素）；
/// 没开冻结层或还在识别时为 null。真机测试据此算出点哪个字。
@visibleForTesting
({Rect screen, List<SystemOcrTextLine> lines})? get debugDesktopScreenOcrState {
  final _DesktopScreenOcrSession? session = _activeDesktopScreenOcr;
  final List<SystemOcrTextLine>? lines = session?.lines;
  if (session == null || lines == null) return null;
  return (screen: session.screen, lines: lines);
}

/// 桌面系统球动作的执行面（测试替换）。
@visibleForTesting
DesktopSystemBallActionTarget desktopSystemBallActionTarget =
    const DesktopSystemBallActionTarget();

/// 应用内球画出来的偏好。本宿主常驻在整个应用上面：别处改设置不该让它重画；
/// 下发给原生系统球的部分由偏好监听（`_onPrefsChanged`）逐项比较。
Object _inAppBallViewOf(PreferencesRepository prefs) {
  return (
    prefs.floatingBallInApp,
    <String>[
      for (final FloatingBallScope scope in FloatingBallScope.values)
        prefs.floatingBallButtons(scope).join(','),
    ].join('|'),
    prefs.floatingBallDock,
    prefs.floatingBallVerticalFraction,
    prefs.floatingBallShowLabels,
    prefs.floatingBallSize,
    prefs.floatingBallIdleOpacity,
  );
}

class AppFloatingBallHost extends ConsumerStatefulWidget {
  const AppFloatingBallHost({super.key});

  @override
  ConsumerState<AppFloatingBallHost> createState() =>
      _AppFloatingBallHostState();
}

class _AppFloatingBallHostState extends ConsumerState<AppFloatingBallHost>
    with WidgetsBindingObserver, StateResourceScope<AppFloatingBallHost> {
  /// 此刻挂着的宿主。原生回调是进程级、只装一次的（[FloatingBallChannel.installHandler]），
  /// 宿主 State 却会重建（例如新手引导结束换掉整棵树）：回调要是直接绑某个 State 的
  /// 方法，重建后就打到已销毁的那个上（`ref` 抛 deactivated widget）。一律经这里
  /// 转给当前那个；一个都没挂时按各回调自己的约定兜底。
  static _AppFloatingBallHostState? _current;

  final FloatingBallSceneRegistry _registry =
      FloatingBallSceneRegistry.instance;

  PreferencesRepository? _prefs;

  /// 截屏识字送给系统 OCR 的语言（跟随默认内容语言，见
  /// [PreferencesRepository.screenOcrLanguage]）；偏好还没接上时用回落值。
  String get _ocrLanguage =>
      _prefs?.screenOcrLanguage ?? kScreenOcrFallbackLanguage;

  /// 上一次下发给原生系统球的配置（模式 + 按钮 + 语言）；相同就不重复下发。
  String? _systemSignature;

  /// 起停决策的代数：每次决定起球 / 停球都 +1。起球闭包每次 await 回来先核对
  /// 自己仍是最新一代，否则放弃——用户在它等图标渲染时关了开关、或主题 / 语言
  /// 连着变两次，旧闭包都不能再把球拉起来 / 用旧配置盖掉新配置。
  int _systemGeneration = 0;

  /// 还在路上的那一代起球请求下发的签名（[_systemPendingGeneration] 记它是哪一
  /// 代）。去重按「在途目标」判：在途期间任何无关偏好写入都会再进
  /// [_syncSystemBall]，签名与在途目标相同就不该再开一代、重渲染图标——否则频繁
  /// 的偏好写入会一直顶掉上一代，迟迟起不了球。代数被别处 +1（停球 / 用户关球 /
  /// dispose）后自动失效，不用逐处清。
  String? _systemPendingSignature;
  int _systemPendingGeneration = -1;

  String? get _systemInFlightSignature =>
      _systemPendingGeneration == _systemGeneration
      ? _systemPendingSignature
      : null;

  /// 自上次停球以来是否已经要求过起球（含还在路上的起球闭包）。停球要看它而
  /// 不是看 [_systemSignature]：签名要等原生回话才落，在那之前关开关也得停。
  bool _systemRequested = false;

  /// 截屏期间把球藏起来，别把自己拍进去。
  bool _capturing = false;

  /// 桌面截屏识字此刻开着的冻结层（null = 没开）。
  _DesktopScreenOcrSession? get _desktopOcr => _activeDesktopScreenOcr;
  set _desktopOcr(_DesktopScreenOcrSession? session) =>
      _activeDesktopScreenOcr = session;

  bool _foreground = true;

  /// 最近一次生命周期（桌面判「在前台」只认 resumed，见
  /// [floatingBallSystemBallYieldsToInApp]）。
  AppLifecycleState _lifecycle = AppLifecycleState.resumed;

  /// Android 画中画中：Fushi 只剩小窗，应用外球不让位。
  bool _inPictureInPicture = false;

  /// 最近一次下发给原生的「让位」值（null = 当前这颗原生球还没下发过）。
  bool? _sentSystemBallYield;

  /// 用户在当前页面点了「关闭悬浮球」；[_dismissedOwner] 是那一页的身份
  /// （[FloatingBallSceneSnapshot.owner]），页面一换就自动恢复。
  bool _dismissed = false;
  Object? _dismissedOwner;

  /// 用户在应用外球上点了关闭、而「自动恢复」含应用外
  /// （[FloatingBallAutoRestore.restoresSystem]）：开关不动，球停到下次回到
  /// Fushi（[didChangeAppLifecycleState] 收到 resumed）再拉起。
  bool _systemBallClosed = false;

  /// 当前主题给原生系统球的配色（build 里按 Theme 刷新；变了就重新下发）。
  Map<String, int> _systemBallColors = const <String, int>{};
  bool _systemBallAnimate = true;

  /// 刘海 / 灵动岛所在的边（只有 iOS 会有值），见 [appFloatingBallViewport]。
  ///
  /// 主路径是原生推送（`sensorHousingEdgeChanged`，iOS 界面方向一变就推）：
  /// 横屏左 ↔ 右翻转 180° 时窗口尺寸与左右对称的安全区都不变，[didChangeMetrics]
  /// 不一定触发，只靠它重查会让球停在灵动岛底下（BUG-2911）。查询只做首次取值
  /// 与尺寸变化时的兜底；两条路的回话按原生发出顺序到达、都是当时的真值，谁后到
  /// 谁准。
  AxisDirection? _sensorHousingEdge;

  void _onSensorHousingEdge(AxisDirection? edge) {
    if (!mounted || edge == _sensorHousingEdge) return;
    // 同步给全应用共享的一份（视频字幕列表侧栏等贴边布局也要按它让位）。
    sensorHousingEdge.value = edge;
    setState(() => _sensorHousingEdge = edge);
  }

  Future<void> _refreshSensorHousingEdge() async =>
      _onSensorHousingEdge(await FloatingBallChannel.sensorHousingEdge());

  @override
  void didChangeMetrics() {
    if (floatingBallSensorHousingEdgeSupported) {
      unawaited(_refreshSensorHousingEdge());
    }
  }

  @override
  void initState() {
    super.initState();
    _current = this;
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    _lifecycle =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    if (Platform.isAndroid) {
      _inPictureInPicture = AndroidPictureInPicture.isActive;
      ownSubscription(
        AndroidPictureInPicture.modeChanges.listen((bool active) {
          _inPictureInPicture = active;
          _pushSystemBallYield();
        }),
      );
    }
    listenTo(_registry, _onSceneChanged);
    listenTo(pendingExternalLookup, _onPendingChanged);
    listenTo(pendingOpenLookupPage, _onPendingChanged);
    listenTo(pendingCameraOcr, _onPendingChanged);
    listenTo(pendingClipboardLookup, _onPendingChanged);
    listenTo(pendingSync, _onPendingChanged);
    listenTo(pendingOpenAi, _onPendingChanged);
    listenTo(pendingProfileSwitch, _onPendingChanged);
    listenTo(pendingSystemOcrSetup, _onPendingChanged);
    listenTo(feedbackWindowCaptureActive, _onFeedbackCaptureChanged);
    // 「图标跟随主题色」开关一变，桌面系统球球面要重画。
    listenTo(appLogoFollowsAccent, _onLogoTintChanged);
    if (Platform.isIOS ||
        Platform.isAndroid ||
        isDesktopSystemBallPlatform ||
        floatingBallSensorHousingEdgeSupported) {
      unawaited(
        FloatingBallChannel.installHandler(
          onLookup: deliverExternalLookup,
          onScreenOcrFinished: () => _current?._onScreenOcrFinished(),
          onOpenLookupPage: () => pendingOpenLookupPage.value = true,
          onOpenCameraOcr: () => pendingCameraOcr.value = true,
          onOpenSync: () => pendingSync.value = true,
          onOpenAi: () => pendingOpenAi.value = true,
          onOpenProfileSwitch: () => pendingProfileSwitch.value = true,
          // 没有宿主时回 null：原生退回「拉起 Fushi 再选」。
          onProfileMenu: () async => _current?._systemBallProfileMenu(),
          onSwitchProfileTo: (int id) async =>
              await _current?._systemBallSwitchProfileTo(id) ??
              t.profile_switch_failed,
          onOpenSystemOcrSetup: () => pendingSystemOcrSetup.value = true,
          // 没有宿主时回 null：原生退回设备自带（ML Kit）。
          onScreenOcrEngine: () async => _current?._androidScreenOcrEngine(),
          onRecognizeScreenOcrFrame:
              (
                Uint8List png,
                String engine, {
                required bool fallback,
                required int flow,
              }) async => _current?._androidRecognizeScreenOcrFrame(
                png,
                engine,
                fallback: fallback,
                flow: flow,
              ),
          onCancelScreenOcrRecognition: (int flow) =>
              _current?._cancelAndroidScreenOcrRecognition(flow),
          onSystemBallClosedByUser: () => _current?._onSystemBallClosedByUser(),
          onSystemBallAction: (String id, Rect? anchor) =>
              _current?._onDesktopSystemBallAction(id, anchor),
          onSystemBallPositionChanged: (String dock, double fraction) =>
              _current?._onDesktopSystemBallMoved(dock, fraction),
          onScreenOcrTap: (Offset point) =>
              _current?._onDesktopScreenOcrTap(point),
          onScreenOcrDismissed: () => _current?._onDesktopScreenOcrDismissed(),
          onSensorHousingEdgeChanged: (AxisDirection? edge) =>
              _current?._onSensorHousingEdge(edge),
        ),
      );
    }
    // 「截屏识字」全局快捷键（反馈 vTpcneuvAm）与应用外球的同名按钮共用这条桌面
    // 截屏 OCR：没有球可锚，截光标所在的显示器（原生 anchor 为空时的约定）。
    if (isDesktopSystemBallPlatform) {
      final GlobalLookupController lookup = GlobalLookupController.instance;
      lookup.screenOcrHandler = _screenOcrFromHotKey;
      onTeardown(() {
        if (lookup.screenOcrHandler == _screenOcrFromHotKey) {
          lookup.screenOcrHandler = null;
        }
      }, slot: #screenOcrHandler);
    }
    // 处理器（同步装上）先于首次查询：查询在路上时原生若推来新方向，两条消息
    // 按发出顺序到达，不会被后到的旧值盖掉，也不会因为还没处理器而丢。
    if (floatingBallSensorHousingEdgeSupported) {
      unawaited(_refreshSensorHousingEdge());
    }
  }

  @override
  void dispose() {
    if (identical(_current, this)) _current = null;
    unawaited(_screenOcrLocal?.dispose());
    _screenOcrLens?.close();
    _prefs?.removeListener(_onPrefsChanged);
    // 还在路上的起球闭包作废。
    _systemGeneration++;
    super.dispose();
  }

  bool get _hasPendingRequest =>
      pendingExternalLookup.value != null ||
      pendingOpenLookupPage.value ||
      pendingCameraOcr.value ||
      pendingClipboardLookup.value ||
      pendingSync.value ||
      pendingOpenAi.value ||
      pendingProfileSwitch.value ||
      pendingSystemOcrSetup.value;

  void _onSceneChanged() {
    final FloatingBallSceneSnapshot? drawn = _drawnScene;
    if (drawn != null &&
        sameFloatingBallSceneSnapshot(drawn, _registry.current)) {
      return;
    }
    if (mounted) setState(() {});
  }

  void _onPendingChanged() {
    // _flush* 在帧后把挂起标记清回 false / null 时不再触发一次多余重建（BUG-5583 / #5589）。
    if (!mounted || !_hasPendingRequest) return;
    setState(() {});
  }

  void _onFeedbackCaptureChanged() {
    if (!mounted ||
        feedbackWindowCaptureActive.value == _drawnFeedbackCaptureActive) {
      return;
    }
    setState(() {});
  }

  /// 上次 build 画的场景快照与反馈截屏隐藏态。
  FloatingBallSceneSnapshot? _drawnScene;
  bool? _drawnFeedbackCaptureActive;

  void _onLogoTintChanged() {
    if (mounted) _syncSystemBall();
  }

  void _onPrefsChanged() {
    _settleClosedBalls();
    _syncSystemBall();
    _pushScreenOcrOptions();
    // 「应用内显示」开关一变，应用外球让不让位跟着变。
    _pushSystemBallYield();
    final PreferencesRepository? prefs = _prefs;
    if (mounted && prefs != null && _inAppBallViewOf(prefs) != _drawnView) {
      setState(() {});
    }
  }

  /// 上次 build 画的 [_inAppBallViewOf]。
  Object? _drawnView;

  /// 「关闭悬浮球」留下的临时关闭态（[_systemBallClosed] / [_dismissed]）只在
  /// 「自动恢复」覆盖那颗球时才成立；选项改成不再恢复它，就按新选项把这次关闭
  /// 落定成关掉对应的显示开关——与在新选项下点关闭的结果一致，开关仍是唯一
  /// 真相源，不留一个「等回到 Fushi 再起」的标记去违背用户刚改的选项。
  ///
  /// setPref 先同步写内存缓存再落盘，所以紧随其后的 [_syncSystemBall] 读到的
  /// 已是关掉的开关，直接走停球分支。
  void _settleClosedBalls() {
    final PreferencesRepository? prefs = _prefs;
    if (prefs == null) return;
    final FloatingBallAutoRestore restore = prefs.floatingBallAutoRestore;
    final List<Future<void>> writes = <Future<void>>[];
    if (_systemBallClosed && !restore.restoresSystem) {
      _systemBallClosed = false;
      if (prefs.floatingBallSystem) {
        writes.add(prefs.setFloatingBallSystem(false));
      }
    }
    if (_dismissed && !restore.restoresInApp) {
      _dismissed = false;
      _dismissedOwner = null;
      if (prefs.floatingBallInApp) {
        writes.add(prefs.setFloatingBallInApp(false));
      }
    }
    if (writes.isEmpty) return;
    final Future<void> settle = Future.wait(writes).then((_) {});
    debugLatestClosedBallSettle = settle;
    unawaited(settle);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    // 回到 Fushi：关掉的应用外球按「自动恢复」重新拉起。桌面主窗失焦只到
    // inactive，所以这里认任何一次 resumed，而不只认后台 → 前台。
    final bool restoreSystem =
        state == AppLifecycleState.resumed && _systemBallClosed;
    if (restoreSystem) {
      _systemBallClosed = false;
      _syncSystemBall(force: true);
    }
    final bool foreground = switch (state) {
      AppLifecycleState.resumed => true,
      AppLifecycleState.paused || AppLifecycleState.hidden => false,
      // 自动恢复和权限重查仍只认 resumed。显隐独立由 _lifecycle 的可见性决定。
      _ => _foreground,
    };
    if (foreground == _foreground) {
      // 桌面失焦、Android 从后台回到可见但未获焦的窗口时，自动恢复条件
      // 没变，系统球的让位条件却可能已经变了。
      _pushSystemBallYield();
      return;
    }
    _foreground = foreground;
    // 从后台回到 Fushi：本页关掉的应用内球也恢复（「不自动恢复」时关闭已经
    // 落成了关掉「应用内显示」，不会走到这里）。
    if (foreground && _dismissed) {
      setState(() {
        _dismissed = false;
        _dismissedOwner = null;
      });
    }
    _pushSystemBallYield();
    // 从「显示在其他应用上层」授权页回来：再试一次起系统球。桌面没有这道权限，
    // 主窗每次拿回焦点都重发一遍（重画图标、收起菜单）只是白做。
    if (foreground && Platform.isAndroid && !restoreSystem) {
      _syncSystemBall(force: true);
    }
  }

  /// 按偏好起停原生系统球（Android 悬浮窗服务 / Windows、macOS 置顶窗口）。
  void _syncSystemBall({bool force = false}) {
    final PreferencesRepository? prefs = _prefs;
    if (prefs == null || !floatingBallSystemBallSupported) return;
    if (!prefs.floatingBallSystem) {
      _systemBallClosed = false;
      _stopSystemBall();
      return;
    }
    // 用户关掉的球等回到 Fushi 再起，期间配置变化不能把它拉起来。
    if (_systemBallClosed) return;
    final bool lookupModuleEnabled = ref
        .read(appProvider)
        .moduleVisibility
        .isEnabled(ModuleId.lookup);
    // 应用外只有全局按钮（原生侧拿不到任何页面的场景按钮）。
    final List<String> actions = <String>[
      for (final String id in prefs.floatingBallButtons(
        FloatingBallScope.system,
      ))
        if (FloatingBallGlobalAction.fromStorage(id)
            case final FloatingBallGlobalAction action
            when (action != FloatingBallGlobalAction.ai || _aiModuleEnabled) &&
                floatingBallSystemActionAvailable(
                  action,
                  lookupModuleEnabled: lookupModuleEnabled,
                ))
          action.storageValue,
    ];
    final Map<String, String> labels = floatingBallNativeLabels();
    final Map<String, int> icons = floatingBallNativeIcons();
    final Map<String, int> colors = _systemBallColors;
    final bool animate = _systemBallAnimate;
    final bool showLabels = prefs.floatingBallShowLabels;
    final bool showOpenApp = prefs.floatingBallSystemOpenApp;
    final String tapAction = prefs.floatingBallTapAction.storageValue;
    final bool tintMascot = appLogoFollowsAccent.value;
    final String ocrLanguage = prefs.screenOcrLanguage;
    // 文案 / 配色 / 吉祥物换色开关 / 动效 / 文字开关 / 「打开 Fushi」开关 / 点球动作 /
    // 截屏识字语言都进签名：切换界面语言、主题、换色开关、默认内容语言，或这些
    // 偏好切换（配色可能完全没变）后原生球也要换——Android 应用外截屏识字用的是
    // 起球时下发的语言。
    final String signature =
        '${actions.join(',')}|${labels.values.join('|')}|'
        '${colors.values.join(',')}|$tintMascot|$animate|$showLabels|'
        '$showOpenApp|$tapAction|$ocrLanguage';
    // 与「在途目标」比（没有在途请求时才是稳态签名）：A→B→A 时最后的 A 与在途
    // 的 B 不同，必须开新一代取代 B；在途期间同签名的重复同步则直接跳过。
    if (!force && signature == (_systemInFlightSignature ?? _systemSignature)) {
      return;
    }
    // 新请求在途时旧签名不再代表稳态：A→B→A 必须让最后的 A 取代 B，
    // 不能因上一次成功下发过 A 就提前返回，留下 B 越过后面的 stale 门。
    _systemSignature = null;
    final int generation = ++_systemGeneration;
    _systemPendingSignature = signature;
    _systemPendingGeneration = generation;
    _systemRequested = true;
    // 起球要 await 原生回话与桌面资源；回来时还是最新一代、开关还开着，才继续。
    // 「用户关过、等回到 Fushi 再起」也算过期：那个标记可能是同时在路上的另一代
    // 读到并落下的，本代已经过了入口那道门。
    bool stale() =>
        generation != _systemGeneration ||
        !prefs.floatingBallSystem ||
        _systemBallClosed;
    final Future<void> run =
        () async {
          // 用户在系统球上点过关闭、而当时主引擎不在（没收到推送）：按「自动恢复」
          // 处理——含应用外时这次起球就是「打开 Fushi 自动恢复」（还在后台则等回到
          // 前台）；否则按开关把球拉起来就违背了用户刚做的事，改为把开关关掉。
          //
          // 这个标记是一次性的（Android 读即清，见 FloatingBallService
          // .takeClosedByUser）：拿到它的那一代就必须处理，不论自己是否已被新一代
          // 取代——过期代丢掉 true，下一代读到的只剩 false，会把球重新拉起来。
          final bool closedByUser =
              await FloatingBallChannel.takeSystemBallClosedByUser();
          if (closedByUser) {
            if (!prefs.floatingBallAutoRestore.restoresSystem) {
              _systemSignature = null;
              if (prefs.floatingBallSystem) {
                await prefs.setFloatingBallSystem(false);
              }
              return;
            }
            if (!_foreground) {
              _systemSignature = null;
              _systemBallClosed = true;
              return;
            }
          }
          // 桌面原生窗口不加载图标字体：图标画成已着色的 PNG、球面带原图、位置由
          // Dart 持久化后交给它。
          final bool desktop = isDesktopSystemBallPlatform;
          final Map<String, Uint8List>? iconImages = desktop
              ? <String, Uint8List>{
                  ...await renderFloatingBallIconPngs(
                    floatingBallNativeIconData(),
                    Color(
                      colors['onButtonContainer'] ??
                          colors['onSurface'] ??
                          0xFF1D1B20,
                    ),
                  ),
                  // 展开态球上的 ×：与按钮图标不同色（onPrimary）。
                  ...await renderFloatingBallIconPngs(const <String, IconData>{
                    kFloatingBallNativeBallCloseKey: kFloatingBallCloseIcon,
                  }, Color(colors['onBallOpen'] ?? 0xFFFFFFFF)),
                }
              : null;
          // 球面 = 主题 primaryContainer 上的吉祥物（主题一变配色进签名、重新合成）。
          final Uint8List? ballImage = desktop
              ? await renderFloatingBallFacePng(
                  Color(colors['ballContainer'] ?? 0xFFEADDFF),
                  // 「图标跟随主题色」开着时吉祥物跟随强调色（ballOpen = primary，
                  // 墨水屏 surface）；关着始终原图。
                  accent: tintMascot
                      ? Color(colors['ballOpen'] ?? 0xFF6750A4)
                      : null,
                )
              : null;
          // 调 start 之前唯一一道门：此前的 await 只产出本地数据（图标、球面），
          // 过期代多做完它们不留任何痕迹，逐个 await 设门只是重复同一个判断。
          if (stale()) return;
          // 先定显隐再起球：原生按它决定新球首帧显不显示（Fushi 在前台起球时不闪
          // 一下）。原生跨起停保留这个值。
          final bool yields = _systemBallYields();
          await FloatingBallChannel.setAppForeground(yields);
          if (stale()) return;
          final bool started = await FloatingBallChannel.startSystemBall(
            actions: actions,
            labels: labels,
            icons: icons,
            colors: colors,
            animate: animate,
            showLabels: showLabels,
            showOpenApp: showOpenApp,
            tapAction: tapAction,
            ocrLanguage: ocrLanguage,
            iconImages: iconImages,
            ballImage: ballImage,
            dock: desktop ? prefs.floatingBallSystemDock : null,
            fraction: desktop ? prefs.floatingBallSystemVerticalFraction : null,
          );
          // 起的过程中被更新的决定取代：结果归新一代处理（关了开关的那一代已经发过
          // stop，消息按序到原生，这颗球不会留下）。签名更不能记：记了之后同样配置
          // 的下一次起球会被当成「已下发」跳过，开关开着却没有球。
          if (stale()) return;
          // 起不来（Android 没权限 / 桌面建窗失败）：不记签名，下次同步再试。
          _systemSignature = started ? signature : null;
          if (started) {
            _sentSystemBallYield = yields;
            // 起球途中前后台 / 开关变过：按此刻的值补发。
            _pushSystemBallYield();
          }
        }().whenComplete(() {
          // 本代收尾（成功 / 失败 / 提前返回）：不再是在途目标。已被新一代取代时
          // 在途目标归新一代，不动。
          if (generation == _systemGeneration) _systemPendingSignature = null;
        });
    debugLatestSystemBallSync = run;
    unawaited(run);
  }

  /// 停原生系统球，并让还在路上的起球闭包作废。
  void _stopSystemBall() {
    if (!_systemRequested) return;
    _systemGeneration++;
    _systemRequested = false;
    _systemSignature = null;
    _sentSystemBallYield = null;
    unawaited(FloatingBallChannel.stopSystemBall());
  }

  /// 应用外球此刻该不该给应用内球让位（见 [floatingBallSystemBallYieldsToInApp]）。
  bool _systemBallYields() => floatingBallSystemBallYieldsToInApp(
    inAppBallEnabled:
        (_prefs?.floatingBallInApp ?? true) && _inAppBallHasButtons,
    lifecycle: _lifecycle,
    desktop: isDesktopSystemBallPlatform,
    inPictureInPicture: _inPictureInPicture,
  );

  /// 当前场景按用户勾选还剩不剩按钮（与开关、可用性一起算；临时隐藏不算）。
  /// 一颗都没有 = 本场景不要应用内球，应用外球不让位（BUG-3687）。
  bool _inAppBallHasButtons = true;

  /// build 里记下本场景有没有按钮；变了等这一帧结束再重新下发让位值。
  void _noteInAppBallHasButtons(bool hasButtons) {
    if (hasButtons == _inAppBallHasButtons) return;
    _inAppBallHasButtons = hasButtons;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pushSystemBallYield();
    });
  }

  /// 原生球在跑、让位值变了才下发（线协议沿用 `setAppForeground`，值的含义是
  /// 「让位」）。原生球没起时不发：起球前会先下发一次。
  void _pushSystemBallYield() {
    if (_systemSignature == null) return;
    final bool yields = _systemBallYields();
    if (yields == _sentSystemBallYield) return;
    _sentSystemBallYield = yields;
    unawaited(FloatingBallChannel.setAppForeground(yields));
  }

  /// 配色与动效独立同步：无障碍开关变化也要让已运行的系统球收到新策略。
  void _syncSystemBallAppearance(
    ColorScheme scheme, {
    required bool eink,
    required bool animate,
  }) {
    final Map<String, int> colors = floatingBallNativeColors(
      scheme,
      eink: eink,
    );
    if (_mapEquals(colors, _systemBallColors) &&
        animate == _systemBallAnimate) {
      return;
    }
    _systemBallColors = colors;
    _systemBallAnimate = animate;
    // build 里触发：等这一帧结束再下发，不在 build 期间改状态。
    if (_prefs != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSystemBall());
    }
  }

  static bool _mapEquals(Map<String, int> a, Map<String, int> b) {
    if (a.length != b.length) return false;
    for (final MapEntry<String, int> e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  void _attachPrefs(PreferencesRepository prefs) {
    if (identical(prefs, _prefs)) return;
    _prefs?.removeListener(_onPrefsChanged);
    _prefs = prefs;
    prefs.addListener(_onPrefsChanged);
    _syncSystemBall(force: true);
    _sentScreenOcrOptions = null;
    _pushScreenOcrOptions();
  }

  /// 上一次下发给 Android 原生的截屏识字选项（保持截屏会话 / 制卡带图）。
  ({bool keepSession, bool cardImage})? _sentScreenOcrOptions;

  /// Android：截屏识字的两个选项由原生在截屏服务里直接读（应用外截屏识字时主引擎
  /// 不一定在），值变了就下发。关掉「保持」时原生立刻停掉常驻会话，关掉「带图」时
  /// 清掉缓存里的定格帧。
  void _pushScreenOcrOptions() {
    if (!Platform.isAndroid) return;
    final PreferencesRepository? prefs = _prefs;
    if (prefs == null) return;
    final ({bool keepSession, bool cardImage}) options = (
      keepSession: prefs.screenOcrKeepCaptureSession,
      cardImage: prefs.screenOcrCardImage,
    );
    if (options == _sentScreenOcrOptions) return;
    _sentScreenOcrOptions = options;
    unawaited(
      FloatingBallChannel.setScreenOcrOptions(
        keepSession: options.keepSession,
        cardImage: options.cardImage,
      ),
    );
  }

  /// 桌面系统球上点了某个动作（原生只画与报事件，动作都在这里执行）。[anchor] 是
  /// 球在屏幕上的矩形（物理像素、左上原点），查词卡锚在球旁边。
  void _onDesktopSystemBallAction(String id, Rect? anchor) {
    unawaited(_runDesktopSystemBallAction(id, anchor));
  }

  /// 桌面应用外球的动作没有结果可给时的提示。用户在别的程序里：优先用覆盖窗原地说，
  /// 覆盖窗接不了才把主窗叫出来——不许静默返回。
  Future<void> _notifyFromDesktopBall(OverlayNotice notice) async {
    final DesktopSystemBallActionTarget target = desktopSystemBallActionTarget;
    if (target.overlayLookupAvailable && await target.showNotice(notice)) {
      return;
    }
    await target.bringMainWindowToFront();
    final String? hint = notice.hint;
    _toast(hint == null ? notice.title : '${notice.title}\n$hint');
  }

  /// 要用覆盖窗的动作（应用外查词 / 截屏识字）遇到覆盖窗没起来：留痕并告诉用户。
  Future<void> _reportOverlayUnavailable(String tag) {
    ErrorLogService.instance.log(
      tag,
      StateError('global lookup overlay is not started'),
      StackTrace.current,
    );
    return _notifyFromDesktopBall(
      OverlayNotice(title: t.lookup_overlay_unavailable),
    );
  }

  Future<void> _runDesktopSystemBallAction(String id, Rect? anchor) async {
    final DesktopSystemBallActionTarget target = desktopSystemBallActionTarget;
    switch (id) {
      case 'lookup':
        // 同「唤起主窗并打开查词页」热键。按钮只在查词模块开着时下发（模块关着
        // 查词页没有入口，见 [FloatingBallGlobalAction.availableIn]）。
        await target.bringMainWindowToFront();
        ref.read(appProvider).requestHomeDictionaryTab(focusSearch: true);
      case 'popup_lookup':
        // 查前台程序当前选中的文字：点球不激活 Fushi，前台还是那个程序。按钮只在
        // 平台支持覆盖窗时下发，而覆盖窗在启动链里按平台能力无条件起（见
        // `startDesktopLookupSurfaces`）；走到 else 是真异常。没选中 / 取词失败的
        // 提示由查词控制器给（各触发源同一条路径）。
        if (target.overlayLookupAvailable) {
          await target.lookupSelection();
        } else {
          await _reportOverlayUnavailable('floating_ball.popup_lookup');
        }
      case 'clipboard':
        final String text;
        try {
          text =
              (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ??
              '';
        } on PlatformException catch (error, stack) {
          ErrorLogService.instance.log('floating_ball.clipboard', error, stack);
          await _notifyFromDesktopBall(
            OverlayNotice(title: t.lookup_selection_failed_clipboard_busy),
          );
          return;
        }
        if (text.isEmpty) {
          await _notifyFromDesktopBall(
            OverlayNotice(title: t.floating_ball_clipboard_empty),
          );
          return;
        }
        if (target.overlayLookupAvailable) {
          // 原生报来的球矩形是屏幕物理像素：走物理像素通道，不能当逻辑像素再乘
          // 主窗 DPR（spec 2026-09-30「原生 → Dart」）。
          //
          // 应用外仍走覆盖窗、不抢前台，并带跨应用句子音频（拍板
          // design-cross-app-audio-desktop）；整段文字走覆盖窗的整句路径（拍板
          // design-clipboard-overlay-whole）：卡片顶部源文本条显示全文，点字原地重查。
          await target.lookupWholeText(
            text,
            physicalPlacement: anchor == null
                ? null
                : GlobalLookupPhysicalPlacement(anchorScreenRect: anchor),
            // 应用外的剪贴板文字：制卡带上查词前其他应用播的最后一句语音。
            sentenceAudio: CrossAppAudioCapture.instance.snapshot(),
          );
        } else {
          // 全局查词没开：退回主窗，与应用内剪贴板同一条整句路径（源文本条显示全文）。
          await target.bringMainWindowToFront();
          _lookupWholeText(text);
        }
      case 'screen_ocr':
        await _desktopScreenOcr(anchor);
      case 'sync':
        // 同步的结果、冲突裁决与重新登录提示都在主窗里给：先把主窗唤到前台。
        await target.bringMainWindowToFront();
        await _manualSync();
      case 'ai':
        // AI 浮层在主窗里：先唤到前台再开（与同步同一语义）。
        await target.bringMainWindowToFront();
        await _openAi(null);
      case 'switch_profile':
        // 用户正在别的程序里：在球旁弹原生配置菜单、原地切，不唤起主窗。
        await _desktopSwitchProfile(anchor);
      case 'open_app':
        await target.bringMainWindowToFront();
    }
  }

  /// 全局快捷键「截屏识字」（`ShortcutAction.globalExternalScreenOcr`）：没有球可锚，
  /// 原生按约定截光标所在的显示器。
  Future<void> _screenOcrFromHotKey() async {
    if (!mounted) return;
    await _desktopScreenOcr(null);
  }

  /// 桌面的截屏识字（应用外球 / 应用内球 / 全局快捷键）：原生截球（没有就按光标）
  /// 所在的显示器并盖上冻结层 → 系统 OCR → 原生画行框 → 点字
  /// （[_onDesktopScreenOcrTap]）用全局查词卡查。按钮只在有全局查词卡时出现（见
  /// [FloatingBallGlobalAction.availableIn]）。
  Future<void> _desktopScreenOcr(Rect? anchor) async {
    final DesktopSystemBallActionTarget target = desktopSystemBallActionTarget;
    if (!target.overlayLookupAvailable) {
      await _reportOverlayUnavailable('floating_ball.screen_ocr');
      return;
    }
    // 上一次的冻结层还开着（原生没关就又点了球）：作废它。
    _desktopOcr = null;
    // 冻结层的行框与提示条跟球同一套主题色（球还没起过时取当前主题）。
    final Map<String, int> colors = _systemBallColors.isEmpty
        ? floatingBallNativeColors(
            Theme.of(context).colorScheme,
            eink: isEinkTheme(context),
          )
        : _systemBallColors;
    // 反馈 Eemf0HOZhj：截屏识字有自己的引擎设置（默认跟随全局 OCR 引擎），截图前就
    // 定下来——Lens 要先问上传同意，同意框在主窗里，不能等冻结层盖上屏幕再问。
    final ScreenOcrEngine engineKind = await _resolveScreenOcrEngine(target);
    if (!mounted) return;
    if (engineKind == ScreenOcrEngine.googleLens &&
        !await target.hasLensConsent(
          scene: GoogleLensDisclosureScene.desktopScreens,
        )) {
      await _askScreenOcrLensConsent(target);
      return;
    }
    // 开着的查词卡会被截进图里，而且它挡着的字点不到。
    await target.dismissLookup();
    // 反馈 6RETmKY1TH：冻结层要抢一次前台（收 Esc），框选截图还要把主窗拉到前台；
    // 趁现在记下主窗摆在哪儿、用户正在用哪个程序，框完放回去。
    final MainWindowPresentation? presentation = await target
        .captureMainWindowPresentation();
    if (!mounted) return;
    // 反馈 Eemf0HOZhj（macOS 4K 屏截屏识字要一分钟以上才出行框）：分段计时记进
    // 诊断日志，下一份反馈能直接看出时间花在截图 / 传图还是识别上。
    final Stopwatch captureClock = Stopwatch()..start();
    final DesktopScreenOcrCapture capture = await _withInAppBallHidden(
      () => FloatingBallChannel.startScreenOcrCapture(
        anchor: anchor,
        labels: <String, String>{
          'recognizing': t.floating_ball_ocr_recognizing,
          'hint': t.floating_ball_ocr_pick_hint,
          'close': t.floating_ball_ocr_close,
        },
        colors: colors,
      ),
    );
    // 原生取帧路径的诊断（HDR 显示器走 scRGB 取帧 / 为什么回落 GDI，BUG-3480）。
    final String? captureDiagnostic = capture.diagnostic;
    if (captureDiagnostic != null) {
      ErrorLogService.instance.logDiagnostic(
        'floating_ball.screen_ocr_capture',
        captureDiagnostic,
      );
    }
    final Uint8List? png = capture.png;
    final Rect? screen = capture.screen;
    if (capture.error == DesktopScreenOcrCapture.cancelled) return;
    if (png == null || screen == null) {
      // 没截到图就没有冻结层可写字：提示只能在主窗里给。
      await target.bringMainWindowToFront();
      _toast(
        capture.error == DesktopScreenOcrCapture.permissionDenied
            ? t.floating_ball_ocr_screen_permission
            : t.floating_ball_ocr_failed,
      );
      return;
    }
    final _DesktopScreenOcrSession session = _DesktopScreenOcrSession(
      screen,
      png,
      presentation,
    );
    _desktopOcr = session;
    final int captureMs = captureClock.elapsedMilliseconds;
    final Stopwatch recognizeClock = Stopwatch()..start();
    String? message;
    List<SystemOcrTextLine> lines = const <SystemOcrTextLine>[];
    final String language = _ocrLanguage;
    try {
      final SystemOcrPageResult result = await target.recognize(
        png,
        language: language,
        engine: _screenOcrRecognizer(engineKind),
      );
      lines = result.lines;
      ErrorLogService.instance.logDiagnostic(
        'floating_ball.screen_ocr_timing',
        'engine=${engineKind.name} '
            'capture=${captureMs}ms recognize=${recognizeClock.elapsedMilliseconds}ms '
            'image=${result.imageWidth}x${result.imageHeight} '
            'png=${png.length}B lines=${result.lines.length}',
      );
      // 反馈 Z9fC87pZrY（Windows 150% 缩放下「识别不出或错位」，BUG-4367）：一次截屏
      // 记一行几何取证——显示器矩形与截图尺寸对不对得上、DPI / HDR / 取帧路径、
      // 送进识别器的实际尺寸、前几行的框。
      ErrorLogService.instance.logDiagnostic(
        'floating_ball.screen_ocr_geometry',
        screenOcrGeometrySummary(capture: capture, result: result),
      );
      if (result.isEmpty) message = t.floating_ball_ocr_empty;
    } on SystemOcrUnavailableException catch (error) {
      message =
          systemOcrLanguageErrorMessage(error.reason, language) ??
          switch (error.reason) {
            // 本机 OCR 模型还没下载（设置里下载）。
            kSystemOcrModelUnavailableReason =>
              t.floating_ball_ocr_model_missing,
            _ => t.floating_ball_ocr_failed,
          };
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('floating_ball.screen_ocr', error, stack);
      message = t.floating_ball_ocr_failed;
    }
    // 识别途中用户已经关掉冻结层（或又点了一次）：结果作废。
    if (!identical(_desktopOcr, session)) return;
    session.lines = lines;
    await FloatingBallChannel.updateScreenOcrOverlay(
      lines: <Rect>[for (final SystemOcrTextLine line in lines) line.rect],
      message: message,
    );
  }

  /// 按截屏识字引擎设置（[PreferencesRepository.screenOcrEngine]，默认跟随全局 OCR
  /// 引擎偏好）解析这次用哪个引擎。只有「跟随全局」落到本机模型类、且平台有设备
  /// 自带可选时才去问本机模型是否就绪。
  Future<ScreenOcrEngine> _resolveScreenOcrEngine(
    DesktopSystemBallActionTarget target,
  ) async {
    final PreferencesRepository? prefs = _prefs;
    final ScreenOcrEngineSetting setting =
        prefs?.screenOcrEngine ?? ScreenOcrEngineSetting.followGlobal;
    final MangaOcrEnginePreference global = MangaOcrEnginePreferenceKey.fromKey(
      prefs?.mangaOcrEnginePreference ?? kDefaultMangaOcrEnginePreference.key,
    );
    final bool systemOcrSupported = screenOcrHasSystemEngine;
    final ScreenOcrEngine? fromGlobal = screenOcrEngineOfGlobal(
      global,
      systemOcrSupported: systemOcrSupported,
    );
    final bool needsReadiness =
        setting == ScreenOcrEngineSetting.followGlobal &&
        systemOcrSupported &&
        (fromGlobal == null || fromGlobal == ScreenOcrEngine.localModel);
    final bool localModelReady =
        needsReadiness && await target.localModelReady(_localScreenOcr);
    return resolveScreenOcrEngine(
      setting: setting,
      global: global,
      systemOcrSupported: systemOcrSupported,
      localModelReady: localModelReady,
    );
  }

  /// Android 截屏 OCR 截到帧后来问这次用哪个引擎（决定 4BBSaB12zj：Android 截屏识字
  /// 也跟随截屏识字引擎设置，默认跟随全局 OCR 引擎）。设备自带（ML Kit）回
  /// `{engine: 'systemOcr'}`，由原生自己识别；本机模型 / Lens 回对应名字，原生再把
  /// 定格帧交回来（[_androidRecognizeScreenOcrFrame]）。Lens 还没同意上传时这次不截：
  /// 回提示文案、让原生把 Fushi 拉到前台，同意框在那里等着，同意后再点一次。
  Future<Map<String, Object?>> _androidScreenOcrEngine() async {
    final DesktopSystemBallActionTarget target = desktopSystemBallActionTarget;
    final ScreenOcrEngine engine = await _resolveScreenOcrEngine(target);
    if (engine == ScreenOcrEngine.googleLens &&
        !await target.hasLensConsent(
          scene: GoogleLensDisclosureScene.mobileScreens,
        )) {
      // 手机上没有「显示器」：同意框用手机文案，同意记录与桌面共用。
      // 宿主挂在 MaterialApp.builder 里、与 Navigator 平级，自己的 context 之上
      // 没有 Navigator，同意框必须用导航器的 context 弹（反馈 zkQylCmcKq）。
      final BuildContext? navigatorContext = _navigatorContext;
      if (navigatorContext != null && navigatorContext.mounted) {
        unawaited(
          target.askLensConsent(
            navigatorContext,
            scene: GoogleLensDisclosureScene.mobileScreens,
          ),
        );
      }
      return <String, Object?>{
        'message': t.floating_ball_ocr_lens_consent_needed,
        'openApp': true,
      };
    }
    return <String, Object?>{'engine': engine.name};
  }

  /// Android 截屏 OCR 的定格帧交给 Dart 侧识别器（本机模型 / Lens）。
  ///
  /// [fallback]：设备自带 OCR（ML Kit）报模型不可用时原生退到本机模型再试一次
  /// （BUG-4508：有的机型 Play 服务报模块就绪、动态模块却加载失败）；本机模型也没
  /// 就绪时回 `{unavailable: true}`，原生照旧弹系统 OCR 模型配置。
  ///
  /// [flow]：原生流程编号。识别期间用户在通知上取消（BUG-4790）时原生按它点名
  /// （[_cancelAndroidScreenOcrRecognition]），这里立刻回 `{cancelled: true}`。
  Future<Map<String, Object?>> _androidRecognizeScreenOcrFrame(
    Uint8List png,
    String engineName, {
    required bool fallback,
    int flow = 0,
  }) async {
    final DesktopSystemBallActionTarget target = desktopSystemBallActionTarget;
    final ScreenOcrEngine? engine = ScreenOcrEngine.values
        .asNameMap()[engineName];
    if (engine == null) {
      return <String, Object?>{'message': t.floating_ball_ocr_failed};
    }
    final ScreenOcrRecognitionCancellation cancellation =
        ScreenOcrRecognitionCancellation(flow);
    _androidScreenOcrCancellation?.cancel();
    _androidScreenOcrCancellation = cancellation;
    final Stopwatch clock = Stopwatch()..start();
    try {
      if (fallback &&
          !await cancellation.guard(target.localModelReady(_localScreenOcr))) {
        return const <String, Object?>{'unavailable': true};
      }
      final SystemOcrPlatform recognizer = _screenOcrRecognizer(engine);
      final GoogleLensMangaOcrService? lens =
          engine == ScreenOcrEngine.googleLens ? _screenOcrLens : null;
      if (lens != null) {
        // 取消就断开这次的 Lens 连接（请求停在半路，不再等 60 秒超时）；下次用
        // Lens 时重新建客户端。
        cancellation.onCancel(() {
          if (identical(_screenOcrLens, lens)) _screenOcrLens = null;
          lens.close();
        });
      }
      final SystemOcrPageResult result = await cancellation.guard(
        target.recognize(png, language: _ocrLanguage, engine: recognizer),
      );
      ErrorLogService.instance.logDiagnostic(
        'floating_ball.screen_ocr_timing',
        'engine=${engine.name} fallback=$fallback '
            'recognize=${clock.elapsedMilliseconds}ms '
            'image=${result.imageWidth}x${result.imageHeight} '
            'png=${png.length}B lines=${result.lines.length}',
      );
      return <String, Object?>{'lines': screenOcrLinesToNative(result.lines)};
    } on ScreenOcrRecognitionCancelledException {
      ErrorLogService.instance.logDiagnostic(
        'floating_ball.screen_ocr_cancelled',
        'engine=${engine.name} fallback=$fallback '
            'after=${clock.elapsedMilliseconds}ms',
      );
      return const <String, Object?>{'cancelled': true};
    } on SystemOcrUnavailableException catch (error) {
      if (fallback) return const <String, Object?>{'unavailable': true};
      return <String, Object?>{
        'message':
            systemOcrLanguageErrorMessage(error.reason, _ocrLanguage) ??
            switch (error.reason) {
              kSystemOcrModelUnavailableReason =>
                t.floating_ball_ocr_model_missing,
              _ => t.floating_ball_ocr_failed,
            },
      };
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('floating_ball.screen_ocr', error, stack);
      return <String, Object?>{'message': t.floating_ball_ocr_failed};
    } finally {
      if (identical(_androidScreenOcrCancellation, cancellation)) {
        _androidScreenOcrCancellation = null;
      }
    }
  }

  /// 正在识别的那次 Android 截屏识字（[_androidRecognizeScreenOcrFrame]）的取消令牌。
  ScreenOcrRecognitionCancellation? _androidScreenOcrCancellation;

  /// 用户在识别中的通知上取消了原生流程 [flow]（BUG-4790）：只取消点名的那一次，
  /// 编号对不上（那次已经回话、或已换成下一次）就不动。
  void _cancelAndroidScreenOcrRecognition(int flow) {
    final ScreenOcrRecognitionCancellation? current =
        _androidScreenOcrCancellation;
    if (current == null || current.flow != flow) return;
    current.cancel();
  }

  /// 解析出的引擎 → 识别器。
  SystemOcrPlatform _screenOcrRecognizer(ScreenOcrEngine engine) =>
      switch (engine) {
        ScreenOcrEngine.localModel => _localScreenOcr(),
        ScreenOcrEngine.systemOcr => const MethodChannelSystemOcr(
          screenText: true,
        ),
        ScreenOcrEngine.googleLens => GoogleLensScreenOcr(
          runner: _screenOcrLens ??= GoogleLensMangaOcrService(),
          lensLanguage: _prefs?.mangaOcrLensLanguage ?? _ocrLanguage,
        ),
      };

  /// 截屏识字的 Lens 客户端：第一次用 Lens 时才建，之后常驻复用 HTTP 连接，宿主
  /// 销毁时关掉（[dispose]）。
  GoogleLensMangaOcrService? _screenOcrLens;

  /// 截屏识字要用 Lens 但本设备还没同意上传：在主窗里问。不管同意与否这次都不截——
  /// 同意框在主窗里、主窗此刻在最前，接着截会把主窗截进去；同意后用户回到要识别的
  /// 画面再点一次。
  Future<void> _askScreenOcrLensConsent(
    DesktopSystemBallActionTarget target,
  ) async {
    await target.bringMainWindowToFront();
    // 宿主与 Navigator 平级（MaterialApp.builder 的 Stack），用导航器的 context 弹。
    final BuildContext? navigatorContext = _navigatorContext;
    if (navigatorContext == null || !navigatorContext.mounted) return;
    await target.askLensConsent(
      navigatorContext,
      scene: GoogleLensDisclosureScene.desktopScreens,
    );
  }

  /// 截屏识字的本机 OCR（[LocalScreenOcr]）。用户换了本机模型时服务实例跟着换
  /// （[mangaOcrServiceProvider] 按模型键重建），识别器随之重建。
  LocalScreenOcr? _screenOcrLocal;
  MangaOcrService? _screenOcrLocalService;

  LocalScreenOcr _localScreenOcr() {
    final MangaOcrService service = ref.read(mangaOcrServiceProvider);
    final LocalScreenOcr? current = _screenOcrLocal;
    if (current != null && identical(service, _screenOcrLocalService)) {
      return current;
    }
    if (current != null) unawaited(current.dispose());
    _screenOcrLocalService = service;
    return _screenOcrLocal = LocalScreenOcr(service);
  }

  /// 冻结层上点了一下（截图像素）：点在字上 → 查从这个字起的后缀，卡锚在这个字
  /// 旁边（物理像素通道）；点在字外 / 识别失败后点任意处 → 退出。识别还没回来时
  /// 的点击不理。
  void _onDesktopScreenOcrTap(Offset point) {
    final _DesktopScreenOcrSession? session = _desktopOcr;
    final List<SystemOcrTextLine>? lines = session?.lines;
    if (session == null || lines == null) return;
    final DesktopSystemBallActionTarget target = desktopSystemBallActionTarget;
    final ScreenOcrHit? hit = screenOcrHitTest(
      lines: lines,
      point: point,
      scale: 1,
    );
    if (hit == null) {
      _desktopOcr = null;
      unawaited(FloatingBallChannel.stopScreenOcr());
      unawaited(target.dismissLookup());
      return;
    }
    final String text = hit.line.text;
    // 反馈 Eemf0HOZhj（macOS 点字查出来总是「ー」）：记下命中的那一行识别原文与
    // 落点，下一份反馈能分清是识别文本错了还是命中 / 查词错了。只记这一行的前
    // 32 个字。
    final String linePreview = text.characters.take(32).toString();
    // 坐标映射前后值（BUG-4367）：截图像素里的字框 → 屏幕物理像素的查词卡锚点。
    final Rect anchorScreenRect = hit.charRect.shift(session.screen.topLeft);
    ErrorLogService.instance.logDiagnostic(
      'floating_ball.screen_ocr_tap',
      'point=(${point.dx.round()},${point.dy.round()}) '
          'line=${_rectSummary(hit.line.rect)} '
          'vertical=${hit.line.isVertical} charIndex=${hit.charIndex} '
          'segments=${hit.line.segments.length} '
          'char=${_rectSummary(hit.charRect)} '
          'anchor=${_rectSummary(anchorScreenRect)} '
          'text="$linePreview"',
    );
    // BUG-4707：查词串从被点字起、跨过 OCR 折行接上同一文本块的后续行（词被折到
    // 下一行时不再在行尾截断）；制卡句子取块里含被点字的整句。
    final ScreenOcrBlockLookup lookup = screenOcrBlockLookupForHit(
      lines: lines,
      hit: hit.line,
      charIndex: hit.charIndex,
    );
    // 拍板 design-cross-app-audio-desktop：点字这一刻钉住游戏刚播的声音。制卡委托与
    // 查词卡的「调整句子音频」面板读同一份（面板拖出的起止才落在委托截的那段上）。
    final Future<CrossAppAudioSnapshot?> sentenceAudio = CrossAppAudioCapture
        .instance
        .snapshot();
    unawaited(
      target.lookupText(
        lookup.text.substring(hit.charIndex),
        sentence: lookup.sentence,
        physicalPlacement: GlobalLookupPhysicalPlacement(
          anchorScreenRect: anchorScreenRect,
        ),
        sentenceAudio: sentenceAudio,
        // 反馈 Gz7z6Y6Mbr：制卡带上截图里所点文字所在的文本块。
        miningHandler: screenOcrOverlayMiningHandler(
          model: ref.read(appProvider),
          cardImage: screenOcrCardImageForHit(
            bytes: session.png,
            lines: lines,
            hit: hit.line,
          ),
          sentenceContext: lookup.sentence,
          sentenceAudio: sentenceAudio,
          pickFrame: (ScreenOcrCardImage source) =>
              _pickDesktopScreenOcrCardFrame(source, session.presentation),
        ),
        // 反馈 uEnwXmBIR0：卡上「编辑例句后制卡」借主窗前先收冻结层（它盖满屏幕、会挡住
        // 主窗），主窗状态与用户前台用冻结层抢前台之前记下的那份。
        excursion: OverlayExcursionContext(
          presentation: session.presentation,
          prepare: () async {
            if (!identical(_desktopOcr, session)) return;
            _desktopOcr = null;
            await FloatingBallChannel.stopScreenOcr();
          },
        ),
      ),
    );
  }

  /// 拍板 EuOLprw_dV（选 b）：桌面截屏识字「制卡时框选截图」。冻结层与查词卡都是盖在
  /// 最上层的原生窗口，框选页在主窗里：先关冻结层、收起查词卡、把主窗拉到前台，再用
  /// 导航器的 context 推框选页（宿主与 Navigator 平级）。截图字节已在 [source] 里，
  /// 关冻结层不丢图。返回 null = 用户放弃 / 主窗不可用，这张卡不制。
  ///
  /// 反馈 6RETmKY1TH：拉前台只是框选那一会儿要用。框选页一返回（制卡、放弃都算）就把
  /// 主窗放回 [presentation] 记下的位置（托盘 / 最小化 / 原样），前台还给截屏识字前
  /// 用户在用的程序，查词卡放回原位、制卡结果照常在卡上说——不再让 Fushi 停在前台。
  /// 卡收不起来时退回关卡，主窗也就留在前台说结果（[ScreenOcrFramePick.reportOutcomeOnHost]）。
  Future<ScreenOcrFramePick?> _pickDesktopScreenOcrCardFrame(
    ScreenOcrCardImage source,
    MainWindowPresentation? presentation,
  ) async {
    _desktopOcr = null;
    await FloatingBallChannel.stopScreenOcr();
    final MainWindowExcursionResult<MiningRequestOverrides> picked =
        await runMainWindowExcursion<MiningRequestOverrides>(
          port: desktopSystemBallActionTarget,
          navigatorContext: () => _navigatorContext,
          presentation: presentation,
          body: (BuildContext context) =>
              pickScreenOcrCardFrame(context, source),
        );
    final MiningRequestOverrides? frame = picked.value;
    if (frame == null) return null;
    return ScreenOcrFramePick(frame, reportOutcomeOnHost: !picked.cardRestored);
  }

  /// 冻结层被 Esc / 右键 / 关闭钮关掉（原生已关层、已恢复球）。
  void _onDesktopScreenOcrDismissed() {
    if (_desktopOcr == null) return;
    _desktopOcr = null;
    unawaited(desktopSystemBallActionTarget.dismissLookup());
  }

  /// 桌面系统球拖动吸附后：落库（位置由 Dart 持久化，下次起球带回去）。
  void _onDesktopSystemBallMoved(String dock, double fraction) {
    unawaited(_prefs?.setFloatingBallSystemPosition(dock, fraction));
  }

  /// 系统球 / 常驻通知上点了关闭：服务已经自己停了，把「应用外」开关同步关掉。
  ///
  /// 「不自动恢复」时连「应用内显示」一起关：Fushi 在前台时系统球让位给应用内球
  /// （BUG-3201），用户眼里两者是同一颗球，选了不恢复却在回到 Fushi 时又看到它，
  /// 违背设置提示「关掉后要在这里重新打开」，与应用内球的「关闭」也不对称。
  void _onSystemBallClosedByUser() {
    unawaited(() async {
      // 清掉原生的持久标记，免得下次启动再处理一遍。
      await FloatingBallChannel.takeSystemBallClosedByUser();
      _systemSignature = null;
      final PreferencesRepository? prefs = _prefs;
      if (prefs == null || !prefs.floatingBallSystem) return;
      // 「自动恢复」含应用外：开关不动，回到 Fushi 再拉起。原生那边球已经收了，
      // 让在路上的起球闭包作废，免得它又把球摆出来。
      if (prefs.floatingBallAutoRestore.restoresSystem) {
        _systemGeneration++;
        _systemBallClosed = true;
        return;
      }
      await prefs.setFloatingBallSystem(false);
      if (!prefs.floatingBallAutoRestore.restoresInApp &&
          prefs.floatingBallInApp) {
        await prefs.setFloatingBallInApp(false);
      }
    }());
  }

  /// 系统球「查词」：app 就绪后切到查词页并聚焦搜索框（与桌面「唤起主窗并打开
  /// 查词页」同一出口 [AppModel.requestHomeDictionaryTab]）。
  void _flushOpenLookupPage(AppModel appModel) {
    if (!pendingOpenLookupPage.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pendingOpenLookupPage.value) return;
      pendingOpenLookupPage.value = false;
      appModel.requestHomeDictionaryTab(focusSearch: true);
    });
  }

  /// 系统球「拍照查词」：app 就绪后开相机（识别要用已初始化的词典查词）。
  void _flushCameraOcr() {
    if (!pendingCameraOcr.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pendingCameraOcr.value) return;
      pendingCameraOcr.value = false;
      unawaited(_cameraOcr());
    });
  }

  /// 小组件「剪贴板查词」：app 就绪后读剪贴板（与球上的剪贴板按钮同一个入口）。
  void _flushClipboardLookup() {
    if (!pendingClipboardLookup.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pendingClipboardLookup.value) return;
      pendingClipboardLookup.value = false;
      unawaited(_clipboardLookup());
    });
  }

  /// 系统球「立即同步」：app 就绪后跑一轮同步（同步要用已初始化的数据库与通道）。
  void _flushSync() {
    if (!pendingSync.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pendingSync.value) return;
      pendingSync.value = false;
      unawaited(_manualSync());
    });
  }

  /// 系统球「AI」：app 就绪后打开 AI 浮层（操作目录要用已初始化的 AppModel）。
  void _flushOpenAi() {
    if (!pendingOpenAi.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pendingOpenAi.value) return;
      pendingOpenAi.value = false;
      unawaited(_openAi(null));
    });
  }

  /// 系统球「切换配置」：app 就绪后弹出配置选择（配置列表要用已初始化的数据库）。
  void _flushProfileSwitch() {
    if (!pendingProfileSwitch.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pendingProfileSwitch.value) return;
      pendingProfileSwitch.value = false;
      unawaited(_switchProfile());
    });
  }

  /// 系统 OCR 模型未就绪：app 就绪后弹出模型配置（查状态 / 立即下载）。
  void _flushSystemOcrSetup() {
    if (!pendingSystemOcrSetup.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!pendingSystemOcrSetup.value) return;
      final BuildContext? ctx = _navigatorContext;
      if (ctx == null) return;
      pendingSystemOcrSetup.value = false;
      unawaited(showSystemOcrSetupDialog(ctx, language: _ocrLanguage));
    });
  }

  /// 外部查词：app 就绪后才交给查词弹窗（弹窗要用已初始化的词典）。
  void _flushExternalLookup() {
    final String? word = pendingExternalLookup.value;
    if (word == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final String? current = pendingExternalLookup.value;
      if (current == null) return;
      pendingExternalLookup.value = null;
      _lookupWholeText(current);
    });
  }

  // ── 全局按钮 ────────────────────────────────────────────────────────

  /// 「AI」模块开着（关掉时球上不出 AI 按钮，spec §6.4）。
  bool get _aiModuleEnabled =>
      ref.read(appProvider).moduleVisibility.isEnabled(ModuleId.ai);

  BuildContext? get _navigatorContext =>
      ref.read(appProvider).navigatorKey.currentContext;

  void _toast(String message) {
    final BuildContext? ctx = _navigatorContext;
    if (ctx == null) return;
    ScaffoldMessenger.maybeOf(
      ctx,
    )?.showSnackBar(FushiSnackBar(content: Text(message)));
  }

  Future<void> _manualLookup() async {
    final BuildContext? ctx = _navigatorContext;
    if (ctx == null) return;
    final String? word = await showAppDialog<String>(
      context: ctx,
      builder: (BuildContext context) => const _ManualLookupDialog(),
    );
    if (word == null || word.trim().isEmpty) return;
    _lookupWholeText(word.trim());
  }

  Future<void> _clipboardLookup() async {
    final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
    final String text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _toast(t.floating_ball_clipboard_empty);
      return;
    }
    _lookupWholeText(text);
  }

  /// 没有「被点字位置」的整段文字（剪贴板、深链、手输）统一的查词入口：交给主窗
  /// 查词页，源文本条显示全文、从头查并可点字重查。
  ///
  /// 不得再用 `FloatingLyricLookupNotifier.requestLookup(text, 0)`：那条路径按下标
  /// 0 分词，只查首词、不显示全文（反馈 fHVNnONskc）；守卫见
  /// `floating_ball_whole_text_lookup_guard_test.dart`。
  void _lookupWholeText(String text) {
    ref.read(appProvider).queueExternalLookup(text);
  }

  /// 立即同步：与设置页「立即同步」同一个入口，重入（已有同步在跑）、三种结果的
  /// 提示、逐通道冲突裁决、鉴权失效登出全由它处理。
  Future<void> _manualSync() async {
    final BuildContext? ctx = _navigatorContext;
    if (ctx == null) return;
    await runManualSyncWithFeedback(
      context: ctx,
      appModel: ref.read(appProvider),
    );
  }

  /// 全部配置与当前激活的那份（切换配置的三个入口共用）。
  Future<({List<ProfileRow> profiles, int activeId})> _profileChoices() async {
    final ProfileRepository repo = ref.read(profileRepositoryProvider);
    return (
      profiles: await repo.getListedProfiles(),
      activeId: await repo.getActiveProfileId(),
    );
  }

  /// 走设置页同一条 [ProfileViewModel.switchProfile]（每份配置各带自己的牌组 /
  /// 笔记类型 / 字段映射等快照，切过去整套生效）。失败记日志并回 false，由入口按
  /// 自己的界面告知用户。
  Future<bool> _applyProfileSwitch(int profileId) async {
    try {
      await ref
          .read(profileViewModelProvider.notifier)
          .switchProfile(profileId);
      return true;
    } catch (error, stack) {
      ErrorLogService.instance.log(
        'floating_ball.switch_profile',
        error,
        stack,
      );
      return false;
    }
  }

  /// 悬停提示 / 无障碍名：「切换配置（当前：<配置名>）」；还在装载 / 没有配置时
  /// 只说「切换配置」。
  ///
  /// 按钮的可见文案（标签胶囊）**始终**是「切换配置」：它说的是按下去做什么。
  /// 把文案换成配置名会让按钮看不出是「切换」，当前配置名只放在这里。
  String _switchProfileTooltip(ProfileUiState state) {
    final ProfileRow? active = state.displayProfile;
    return active == null
        ? t.floating_ball_action_switch_profile
        : t.floating_ball_action_switch_profile_tooltip(name: active.name);
  }

  /// 应用内球（以及主引擎不在时被拉起的 Android 系统球）的切换配置：列出全部
  /// 配置、当前项打勾，点一项即切。点当前项或取消什么也不做。
  Future<void> _switchProfile() async {
    final BuildContext? ctx = _navigatorContext;
    if (ctx == null) return;
    final (:List<ProfileRow> profiles, :int activeId) = await _profileChoices();
    if (!ctx.mounted || profiles.isEmpty) return;
    final int? picked = await showFushiChoiceDialog<int>(
      context: ctx,
      title: t.floating_ball_action_switch_profile,
      icon: FushiIcons.profiles,
      selected: activeId,
      options: <FushiChoiceOption<int>>[
        for (final ProfileRow profile in profiles)
          FushiChoiceOption<int>(value: profile.id, label: profile.name),
      ],
    );
    if (picked == null || picked == activeId) return;
    if (!await _applyProfileSwitch(picked)) {
      _toast(t.profile_switch_failed);
    }
  }

  /// 应用外球的配置菜单项（原生在球旁画成系统菜单，当前项打勾）。
  Future<List<Map<String, Object?>>> _systemBallProfileMenu() async {
    final (:List<ProfileRow> profiles, :int activeId) = await _profileChoices();
    return <Map<String, Object?>>[
      for (final ProfileRow profile in profiles)
        <String, Object?>{
          'id': profile.id,
          'label': profile.name,
          'checked': profile.id == activeId,
        },
    ];
  }

  /// Android 系统球的配置菜单里选了一项：原地切（不拉起 Fushi），回一句给原生
  /// Toast 的话——用户在别的 App 里，看不到主窗的提示。
  Future<String> _systemBallSwitchProfileTo(int profileId) async {
    final (:List<ProfileRow> profiles, :int activeId) = await _profileChoices();
    ProfileRow? target;
    for (final ProfileRow profile in profiles) {
      if (profile.id == profileId) target = profile;
    }
    if (target == null) return t.profile_switch_failed;
    if (profileId != activeId && !await _applyProfileSwitch(profileId)) {
      return t.profile_switch_failed;
    }
    return t.floating_ball_profile_switched(name: target.name);
  }

  /// 桌面应用外球的切换配置：原生在球旁弹系统菜单，选了别的配置就原地切，主窗
  /// 不动、前台还是用户正在用的程序。
  Future<void> _desktopSwitchProfile(Rect? anchor) async {
    final List<Map<String, Object?>> items = await _systemBallProfileMenu();
    if (items.isEmpty) return;
    final int? picked = await FloatingBallChannel.showProfileMenu(
      items: items,
      anchor: anchor,
    );
    if (picked == null) return;
    final bool alreadyActive = items.any(
      (Map<String, Object?> item) =>
          item['id'] == picked && item['checked'] == true,
    );
    if (alreadyActive) return;
    if (!await _applyProfileSwitch(picked)) {
      // 切失败要让人知道：把主窗叫出来给提示（成功时不打扰）。
      await desktopSystemBallActionTarget.bringMainWindowToFront();
      _toast(t.profile_switch_failed);
    }
  }

  /// AI：在当前页上方弹 AI 浮层，带上场景给的上下文（spec §6.4）。没指派提供商时
  /// [openAiAgent] 只引导去设置、不发请求。
  Future<void> _openAi(FloatingBallSceneSnapshot? scene) async {
    final BuildContext? ctx = _navigatorContext;
    if (ctx == null) return;
    await openAiAgent(ctx, uiContext: aiAgentUiContextFromScene(scene));
  }

  /// 反馈：截下当前页面再打开反馈中心。原生窗口快照会拍到球，截图期间球由
  /// [feedbackWindowCaptureActive] 藏掉（见 build）。
  Future<void> _openFeedback() async {
    final BuildContext? ctx = _navigatorContext;
    if (ctx == null) return;
    await openFeedbackCenter(ctx);
  }

  /// Android 截屏 OCR 流程已结束：原生释放流程锁后才把球放回来。
  void _onScreenOcrFinished() {
    if (mounted && _capturing) setState(() => _capturing = false);
  }

  Future<void> _screenOcr() async {
    if (Platform.isAndroid) {
      // 退场动画期间也不能重复触发，第二次被原生拒绝会提前取消首次调用的隐藏态。
      if (_capturing) return;
      // 原生只藏得了原生球：Flutter 球要自己藏，等 screenOcrFinished 再放回来。
      setState(() => _capturing = true);
      final bool started = await FloatingBallChannel.startScreenOcr(
        language: _ocrLanguage,
        labels: floatingBallNativeLabels(),
      );
      if (started) return;
      _onScreenOcrFinished();
      if (!await FloatingBallChannel.canDrawOverlays()) {
        _toast(t.floating_ball_overlay_permission_needed);
        await FloatingBallChannel.requestOverlayPermission();
      } else {
        _toast(t.floating_ball_ocr_failed);
      }
      return;
    }
    if (isDesktopSystemBallPlatform) {
      // 点球时光标就在球上：不带锚点，原生按光标取所在的显示器。
      await _desktopScreenOcr(null);
      return;
    }
    if (Platform.isIOS) await _screenOcrInApp();
  }

  /// 藏掉应用内球（连同展开的按钮列），等它从画面上消失后再跑 [capture]，完了放回。
  /// 截的是屏幕 / 窗口本身，球不藏就会被拍进去，还挡着它底下的字。主窗最小化 / 隐藏
  /// 时引擎不出帧，球本来也不在屏幕上：不等。
  Future<T> _withInAppBallHidden<T>(Future<T> Function() capture) async {
    if (!mounted || !SchedulerBinding.instance.framesEnabled) return capture();
    setState(() => _capturing = true);
    try {
      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;
      return await capture();
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  /// iOS：截自己的窗口 → Vision → 选取页。
  Future<void> _screenOcrInApp() async {
    final Uint8List? bytes = await _withInAppBallHidden(
      FloatingBallChannel.captureScreen,
    );
    if (bytes == null) {
      _toast(t.floating_ball_ocr_failed);
      return;
    }
    await _recognizeAndPick(bytes, fit: ScreenOcrImageFit.window);
  }

  /// 拍照查词（Android / iOS）：系统相机拍一张 → 转正方向 → 系统 OCR → 选取页。
  /// 走系统拍照 intent / UIImagePickerController，Android 不需要 CAMERA 运行时
  /// 权限（manifest 没声明它，见 `AppModel.requestExternalStoragePermissions`）。
  Future<void> _cameraOcr() async {
    final Uint8List? photo;
    try {
      photo = await pickCameraPhotoBytes(maxSide: kCameraOcrMaxSide);
    } on PlatformException catch (error, stack) {
      // iOS 拒绝过相机权限（camera_access_denied）、没有相机等。
      ErrorLogService.instance.log('floating_ball.camera_ocr', error, stack);
      _toast(t.floating_ball_camera_unavailable);
      return;
    }
    if (photo == null) return; // 用户在相机里取消。
    final Uint8List? bytes = await computeWithRoots(
      normalizeCameraOcrPhoto,
      photo,
    );
    if (bytes == null) {
      _toast(t.floating_ball_ocr_failed);
      return;
    }
    await _recognizeAndPick(bytes, fit: ScreenOcrImageFit.contain);
  }

  /// 送检图没认出字：说明原因 [reason]，并给出「裁切后用图片搜索认字」。
  Future<void> _offerVisualSearch(String reason, Uint8List bytes) async {
    final BuildContext? ctx = _navigatorContext;
    if (ctx == null) return;
    await offerVisualSearchAfterOcr(ctx, reason: reason, bytes: bytes);
  }

  /// 送检图 → 系统 OCR → 全屏选取页（点字查词）。截屏与拍照共用。
  Future<void> _recognizeAndPick(
    Uint8List bytes, {
    required ScreenOcrImageFit fit,
  }) async {
    final SystemOcrPageResult result;
    try {
      result = await const MethodChannelSystemOcr().recognize(
        bytes,
        language: _ocrLanguage,
      );
    } on SystemOcrUnavailableException catch (error) {
      final String? languageMessage = systemOcrLanguageErrorMessage(
        error.reason,
        _ocrLanguage,
      );
      if (error.reason == kSystemOcrModelUnavailableReason) {
        // 不只提示「没就绪」：直接带用户去把模型配好（BUG-2906）。
        pendingSystemOcrSetup.value = true;
      } else if (languageMessage != null) {
        _toast(languageMessage);
      } else {
        await _offerVisualSearch(t.floating_ball_ocr_failed, bytes);
      }
      return;
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('floating_ball.screen_ocr', error, stack);
      await _offerVisualSearch(t.floating_ball_ocr_failed, bytes);
      return;
    }
    if (result.isEmpty) {
      await _offerVisualSearch(t.floating_ball_ocr_empty, bytes);
      return;
    }
    final NavigatorState? navigator = ref
        .read(appProvider)
        .navigatorKey
        .currentState;
    if (navigator == null) return;
    // 无过渡：截图与当前画面同形，淡入 / 滑入只会让人以为画面跳了。
    unawaited(
      navigator.push(
        PageRouteBuilder<void>(
          opaque: true,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder:
              (
                BuildContext context,
                Animation<double> animation,
                Animation<double> secondaryAnimation,
              ) => ScreenOcrPickerPage(
                imageBytes: bytes,
                result: result,
                fit: fit,
              ),
        ),
      ),
    );
  }

  /// 应用内球的「关闭悬浮球」，按「自动恢复」（[FloatingBallAutoRestore]）：
  /// 含应用内时只在**这一次页面**里收起，离开这个页面或从后台回到 Fushi 就自动
  /// 恢复（下次再进同一个视频 / 书也照常出现），不动设置里的「应用内显示」——
  /// 用户的原话是「这次不要，之后要」；选了「不自动恢复」则直接关掉「应用内
  /// 显示」，要到设置里重开。
  ReaderHeaderAction _closeInAppAction(
    FloatingBallSceneSnapshot scene,
    PreferencesRepository prefs,
  ) => ReaderHeaderAction(
    key: const ValueKey<String>('floating_ball_action_close'),
    icon: kFloatingBallCloseIcon,
    label: t.floating_ball_action_close,
    onPressed: () {
      if (!prefs.floatingBallAutoRestore.restoresInApp) {
        unawaited(prefs.setFloatingBallInApp(false));
        return;
      }
      setState(() {
        _dismissed = true;
        _dismissedOwner = scene.owner;
      });
    },
  );

  ReaderHeaderAction _globalAction(FloatingBallGlobalAction action) =>
      switch (action) {
        FloatingBallGlobalAction.lookup => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_lookup'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.floating_ball_action_lookup,
          onPressed: () => unawaited(_manualLookup()),
        ),
        FloatingBallGlobalAction.popupLookup => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_popup_lookup'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.floating_ball_action_popup_lookup,
          onPressed: () => unawaited(FloatingBallChannel.openPopupLookup()),
        ),
        FloatingBallGlobalAction.clipboard => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_clipboard'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.floating_ball_action_clipboard,
          onPressed: () => unawaited(_clipboardLookup()),
        ),
        FloatingBallGlobalAction.screenOcr => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_screen_ocr'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.floating_ball_action_screen_ocr,
          onPressed: () => unawaited(_screenOcr()),
        ),
        FloatingBallGlobalAction.cameraOcr => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_camera_ocr'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.floating_ball_action_camera_ocr,
          onPressed: () => unawaited(_cameraOcr()),
        ),
        FloatingBallGlobalAction.sync => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_sync'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.sync_now,
          onPressed: () => unawaited(_manualSync()),
        ),
        FloatingBallGlobalAction.switchProfile => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_switch_profile'),
          icon: floatingBallGlobalActionIcon(action),
          // 文案说动作；当前配置名只进悬停提示（切换后 build 重跑，提示随之更新）。
          label: t.floating_ball_action_switch_profile,
          tooltip: _switchProfileTooltip(ref.watch(profileViewModelProvider)),
          onPressed: () => unawaited(_switchProfile()),
        ),
        FloatingBallGlobalAction.feedback => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_feedback'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.feedback_title,
          onPressed: () => unawaited(_openFeedback()),
        ),
        FloatingBallGlobalAction.ai => ReaderHeaderAction(
          key: const ValueKey<String>('floating_ball_action_ai'),
          icon: floatingBallGlobalActionIcon(action),
          label: t.floating_ball_action_ai,
          onPressed: () => unawaited(_openAi(_registry.current)),
        ),
      };

  /// 勾选的按钮 id → 此刻能显示的动作：全局按钮看平台能力，专属按钮看页面此刻
  /// 有没有提供（例如漫画的整卷 OCR 只在满足条件时提供）。
  ReaderHeaderAction? _resolveButton(
    String id,
    FloatingBallSceneSnapshot scene,
  ) {
    final FloatingBallGlobalAction? global =
        FloatingBallGlobalAction.fromStorage(id);
    if (global == null) return scene.actions[id];
    if (global == FloatingBallGlobalAction.ai && !_aiModuleEnabled) return null;
    return floatingBallInAppActionAvailable(global, scope: scene.scope)
        ? _globalAction(global)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    // 挂在根组件的正常界面里（初始化完成后才建），偏好已装载。
    final AppModel appModel = ref.watch(appProvider.notifier);
    final PreferencesRepository prefs = ref.watch(
      appProvider.select((AppModel m) => m.prefsRepo),
    );
    _drawnView = ref.watch(
      preferencesRepositoryProvider.select(_inAppBallViewOf),
    );
    final bool einkMode = ref.watch(
      themeProvider.select((ThemeNotifier theme) => theme.einkMode),
    );
    // 「AI」按钮随模块开关出没（[_aiModuleEnabled]）。
    ref.watch(
      appProvider.select(
        (AppModel m) => m.moduleVisibility.isEnabled(ModuleId.ai),
      ),
    );
    readWithoutSubscribing('系统球的偏好由 _onPrefsChanged 跟着推给原生侧，这里只补主题变化与首次接线', () {
      _syncSystemBallAppearance(
        Theme.of(context).colorScheme,
        eink: isEinkTheme(context) || einkMode,
        animate: !einkMode && fushiMotionEnabled(context),
      );
      _attachPrefs(prefs);
    });
    _flushExternalLookup();
    _flushOpenLookupPage(appModel);
    _flushCameraOcr();
    _flushClipboardLookup();
    _flushSync();
    _flushOpenAi();
    _flushProfileSwitch();
    _flushSystemOcrSetup();

    final FloatingBallSceneSnapshot scene = _registry.current;
    _drawnScene = scene;
    _drawnFeedbackCaptureActive = feedbackWindowCaptureActive.value;
    // 页面把必需入口托付给了球（阅读器关掉顶栏和底栏）：球必须在，本页不能被
    // 「关闭」——哪怕是之前在这页的弹层上点的关闭（那时场景不是当前，关闭键还在）。
    final bool pinned = scene.pinnedIds.isNotEmpty;
    // 离开了点「关闭」的那一页：恢复。只清字段、不 setState（正在 build）。
    if (_dismissed && (pinned || !identical(scene.owner, _dismissedOwner))) {
      _dismissed = false;
      _dismissedOwner = null;
    }
    final List<ReaderHeaderAction> buttons = <ReaderHeaderAction>[
      for (final String id in scene.pinnedIds)
        if (scene.actions[id] case final ReaderHeaderAction action) action,
      ...prefs
          .floatingBallButtons(scene.scope)
          .where((String id) => !scene.pinnedIds.contains(id))
          .map((String id) => _resolveButton(id, scene))
          .nonNulls,
    ];
    // 勾选的按钮一颗都不剩 = 用户不要这颗球（关闭键不算数）。这与关掉「应用内显示」
    // 同义：应用外球不能再让位，否则这一场景里一颗球都没有（BUG-3687，反馈
    // C-Bm1TZ388「应用外显示、应用内不显示」）。临时不画（场景隐藏 / 关闭 / 截屏中）
    // 不影响这个判断，照样让位。
    _noteInAppBallHasButtons(buttons.isNotEmpty);
    if (!prefs.floatingBallInApp ||
        scene.hidesBall ||
        _capturing ||
        // 反馈截图走原生窗口快照（含 WebView）时球会被一起拍进去，先藏。
        feedbackWindowCaptureActive.value ||
        _dismissed ||
        buttons.isEmpty) {
      return const SizedBox.shrink();
    }
    // 「关闭悬浮球」排最上（离球最远，防误触）；按钮在下、末颗紧贴球。接管中的
    // 页面没有关闭键，固定按钮占最上面那几格。
    final List<ReaderHeaderAction> actions = <ReaderHeaderAction>[
      if (!pinned) _closeInAppAction(scene, prefs),
      ...buttons,
    ];
    final Size window = MediaQuery.sizeOf(context);
    final Rect viewport = appFloatingBallViewport(
      window,
      MediaQuery.viewPaddingOf(context),
      sensorHousingEdge: _sensorHousingEdge,
    );
    // ReaderFloatingBall 返回 Positioned，必须是 Stack 的直接子节点。本宿主挂在
    // 导航之上，没有 Overlay 祖先，球与按钮的 Tooltip 要自带一层；Stack 只在
    // 球 / 按钮上命中，空白处照常穿透到底下页面。
    // 球按页面此刻的主题画（歌词模式的封面取色等），而不是导航之上的根主题。
    final ThemeData? sceneTheme = scene.theme;
    final Widget ball = Overlay.wrap(
      // 指针停在球 / 按钮上（[appFloatingBallPointerInside]）。deferToChild：Stack 只在
      // 球与按钮上命中，空白处既不进入也不挡下层页面的 MouseRegion。
      //
      // opaque 必须保持默认 true：RenderMouseRegion.hitTest 返回的是
      // `super.hitTest(...) && opaque`，false 时球被点中也向上报「没命中」，根 Stack
      // 就接着把同一次按下命中到底下页面——阅读器正文 WebView 把这下当成点空白，
      // 唤出顶栏 / 底栏（BUG-3781）。
      child: MouseRegion(
        hitTestBehavior: HitTestBehavior.deferToChild,
        onEnter: (_) => appFloatingBallPointerInside.value = true,
        onExit: (_) => appFloatingBallPointerInside.value = false,
        child: Stack(
          children: <Widget>[
            ReaderFloatingBall(
              key: const ValueKey<String>('fushi_app_floating_ball'),
              viewport: viewport,
              actions: actions,
              dock: ReaderFloatingBallDock.decode(prefs.floatingBallDock),
              verticalFraction: prefs.floatingBallVerticalFraction,
              animate: !einkMode,
              showLabels: prefs.floatingBallShowLabels,
              ballSize: prefs.floatingBallSize,
              idleOpacity: prefs.floatingBallIdleOpacity,
              onDockChanged: (ReaderFloatingBallDock dock, double fraction) {
                unawaited(prefs.setFloatingBallPosition(dock.id, fraction));
              },
            ),
          ],
        ),
      ),
    );
    // 恒包一层 Theme：有无场景主题时结构一致，球的展开 / 拖动状态不随换页丢失。
    return Theme(data: sceneTheme ?? Theme.of(context), child: ball);
  }
}

class _ManualLookupDialog extends StatefulWidget {
  const _ManualLookupDialog();

  @override
  State<_ManualLookupDialog> createState() => _ManualLookupDialogState();
}

class _ManualLookupDialogState extends State<_ManualLookupDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) {
    final MaterialLocalizations l10n = MaterialLocalizations.of(context);
    return FushiAlertDialog(
      title: Text(t.floating_ball_action_lookup),
      content: FushiTextFieldControl(
        key: const ValueKey<String>('floating_ball_lookup_field'),
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(hintText: t.floating_ball_lookup_hint),
        onSubmitted: (_) => _submit(),
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancelButtonLabel),
        ),
        FushiFilledButton(
          onPressed: _submit,
          child: Text(l10n.searchFieldLabel),
        ),
      ],
    );
  }
}

/// 截屏识字一次识别的几何取证（BUG-4367，一次截屏一行）：显示器矩形（物理像素）、
/// 截图尺寸、两者是否一致（不一致 = 截图与屏幕坐标系对不上）、DPI、HDR 与取帧路径、
/// 送进识别器的实际尺寸与上限、行数、前 [maxBoxes] 行的框与词框数。
@visibleForTesting
String screenOcrGeometrySummary({
  required DesktopScreenOcrCapture capture,
  required SystemOcrPageResult result,
  int maxBoxes = 8,
}) {
  final Rect? screen = capture.screen;
  final bool matches =
      screen != null &&
      screen.width.round() == result.imageWidth &&
      screen.height.round() == result.imageHeight;
  final int? dpi = capture.dpi;
  final int? recognizedWidth = result.recognizedWidth;
  final int? recognizedHeight = result.recognizedHeight;
  final StringBuffer out = StringBuffer()
    ..write('screen=${screen == null ? '-' : _rectSummary(screen)} ')
    ..write('image=${result.imageWidth}x${result.imageHeight} ')
    ..write('screenMatchesImage=$matches ')
    ..write('dpi=${dpi == null ? '-' : '$dpi(${(dpi * 100 / 96).round()}%)'} ')
    ..write('hdr=${capture.hdrMonitor ?? '-'} ')
    ..write('path=${capture.capturePath ?? '-'} ')
    ..write(
      'recognized=${recognizedWidth == null || recognizedHeight == null ? '-' : '${recognizedWidth}x$recognizedHeight'} ',
    )
    ..write('max=${result.maxImageDimension ?? '-'} ')
    ..write('lines=${result.lines.length}');
  final Iterable<SystemOcrTextLine> head = result.lines.take(maxBoxes);
  if (head.isNotEmpty) {
    out
      ..write(' boxes=')
      ..write(
        head
            .map(
              (SystemOcrTextLine line) =>
                  '${_rectSummary(line.rect)}/${line.text.characters.length}c'
                  '/${line.segments.length}w',
            )
            .join(' '),
      );
  }
  return out.toString();
}

/// 桌面截屏识字的一次冻结层：截的是哪块显示器、识别出了哪些行（null = 还在识别）。
/// 诊断日志里的像素框：`[l,t,r,b]` 取整。
String _rectSummary(Rect rect) =>
    '[${rect.left.round()},${rect.top.round()},'
    '${rect.right.round()},${rect.bottom.round()}]';

class _DesktopScreenOcrSession {
  _DesktopScreenOcrSession(this.screen, this.png, this.presentation);

  /// 截屏识字开始前主窗的呈现状态与用户前台（反馈 6RETmKY1TH）：框选截图临时拉起
  /// 主窗后据此放回。null = 平台给不出，框完不动主窗。
  final MainWindowPresentation? presentation;

  /// 那块显示器的屏幕矩形（物理像素、左上原点）；截图像素 + 它的左上 = 屏幕坐标。
  final Rect screen;

  /// 识别用的整屏截图：点字制卡时裁出所点文本块当卡图（反馈 Gz7z6Y6Mbr）。
  final Uint8List png;

  List<SystemOcrTextLine>? lines;
}
