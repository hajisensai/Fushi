/// 悬浮球的平台通道 `app.fushi.reader/floating_ball`（契约见
/// `docs/specs/2026-09-28-floating-ball.md`）。
///
/// Android：原生系统悬浮球服务 + MediaProjection 截屏 OCR；iOS：截自己的窗口 +
/// App Intent 查词入口；Windows / macOS / Linux（X11）：原生置顶窗口画的应用外悬浮球（只画与报
/// 事件，动作由 Dart 执行，契约见 `docs/specs/2026-09-30-desktop-system-floating-ball.md`）。
/// 其它平台原生侧没有实现，这里一律按「没有」处理，不抛错。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show AxisDirection;
import 'package:flutter/services.dart';
import 'package:fushi/src/floating_ball/screen_ocr_text_block.dart'
    show screenOcrTextBlockOf;
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/channel_constants.dart';

/// 测试缝，与 `debugDesktopSystemBallPlatformOverride` 同形：「原生会不会上报传感器
/// 外壳（刘海 / 灵动岛）在哪条边」与外壳边 → 视口 / 推送回调这些 Dart 逻辑正交。
/// 不覆盖的话覆盖它的宿主测试只能在 iOS 上跑，桌面与 Linux CI 恒跳过。
@visibleForTesting
bool? debugSensorHousingEdgePlatformOverride;

/// 只有 iOS 上报外壳边：它横屏的左右安全区对称，Dart 自己分不出被挡的是哪一侧。
bool get floatingBallSensorHousingEdgeSupported =>
    debugSensorHousingEdgePlatformOverride ?? Platform.isIOS;

class FloatingBallChannel {
  FloatingBallChannel._();

  static const MethodChannel channel = FushiChannels.floatingBall;

  static Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error, stack) {
      ErrorLogService.instance.log('floating_ball.$method', error, stack);
      return null;
    }
  }

  // ── Android ──────────────────────────────────────────────────────────

  static Future<bool> canDrawOverlays() async =>
      await _invoke<bool>('canDrawOverlays') ?? false;

  static Future<void> requestOverlayPermission() =>
      _invoke<void>('requestOverlayPermission');

  /// 启动系统悬浮球；没有悬浮窗权限时返回 false。[labels] 是按钮文案（原生侧
  /// 不维护多语言），键为动作 id 加 `open_app` / `close` / `notification` / `ball`。
  /// [icons] 是按钮 id → Material Icons 码位、[colors] 是 `surface` / `onSurface` /
  /// `primary` 的 ARGB：原生球据此画得和应用内球一样（BUG-2793）。
  ///
  /// 桌面额外要：[iconImages]（按钮 id → 已着色的图标 PNG，原生不加载字体）、
  /// [ballImage]（球面 PNG）、初始位置 [dock] / [fraction]（位置由 Dart 持久化）。
  /// [animate] 由宿主统一按墨水屏 / 系统减弱动画判定；Windows 原生球消费，
  /// 尚未接入的原生端忽略这个可选字段并保留自身的动画策略。
  static Future<bool> startSystemBall({
    required List<String> actions,
    required Map<String, String> labels,
    required Map<String, int> icons,
    required Map<String, int> colors,
    required String ocrLanguage,
    bool animate = true,
    bool showLabels = true,
    bool showOpenApp = true,
    String tapAction = '',
    Map<String, Uint8List>? iconImages,
    Uint8List? ballImage,
    String? dock,
    double? fraction,
  }) async =>
      await _invoke<bool>('startSystemBall', <String, Object?>{
        'actions': actions,
        'labels': labels,
        'icons': icons,
        'colors': colors,
        'ocrLanguage': ocrLanguage,
        'animate': animate,
        'showLabels': showLabels,
        // 菜单里有没有「打开 Fushi」：Android / Windows / macOS 原生球都认。
        'showOpenApp': showOpenApp,
        // 只有 Android 原生球消费（点球直接执行该动作、长按展开）；桌面端忽略。
        'tapAction': tapAction,
        if (iconImages != null) 'iconImages': iconImages,
        if (ballImage != null) 'ballImage': ballImage,
        if (dock != null) 'dock': dock,
        if (fraction != null) 'fraction': fraction,
      }) ??
      false;

  static Future<void> stopSystemBall() => _invoke<void>('stopSystemBall');

  static Future<bool> isSystemBallRunning() async =>
      await _invoke<bool>('isSystemBallRunning') ?? false;

  /// 原生球让位（true = 隐藏，由应用内的 Flutter 球接管）还是露面（false）。
  /// 线协议名与参数名沿用历史的 `setAppForeground` / `foreground`，但值已不是裸
  /// 「Fushi 在前台」：宿主把「应用内悬浮球开着」「Android 画中画」折了进去（见
  /// `floatingBallSystemBallYieldsToInApp`）。原生跨起停保留这个值，宿主在
  /// `startSystemBall` 之前先下发，新球首帧就按它决定显不显示。
  static Future<void> setAppForeground(bool foreground) => _invoke<void>(
    'setAppForeground',
    <String, Object?>{'foreground': foreground},
  );

  /// 走原生截屏 OCR 流程（系统同意框 → 截一帧 → 识别 → 点字查词）。返回流程
  /// 是否已启动；false 多半是缺悬浮窗权限。
  static Future<bool> startScreenOcr({
    required String language,
    required Map<String, String> labels,
  }) async =>
      await _invoke<bool>('startScreenOcr', <String, Object?>{
        'language': language,
        'labels': labels,
      }) ??
      false;

  /// Android：截屏识字的两个用户选项（原生 `ScreenOcrOptions`）。[keepSession] =
  /// 保持截屏会话（之后不再弹系统确认框），[cardImage] = 制卡带图（把定格帧写进缓存
  /// 给查词窗裁卡图）。
  static Future<void> setScreenOcrOptions({
    required bool keepSession,
    required bool cardImage,
  }) => _invoke<void>('setScreenOcrOptions', <String, Object?>{
    'keepSession': keepSession,
    'cardImage': cardImage,
  });

  /// 「应用外查词」：弹出独立查词窗（与系统「处理文本」、截屏识字同一个
  /// `PopupDictFlutterActivity`），只有搜索栏。
  static Future<void> openPopupLookup() => _invoke<void>('openPopupLookup');

  /// 取走（并清掉）原生系统球「查词」排队的「打开查词页」请求。主引擎不在时原生
  /// 只能先把 Fushi 拉起来，请求留在这里等 Dart 就绪后来取。
  static Future<bool> takePendingOpenLookupPage() async =>
      await _invoke<bool>('takePendingOpenLookupPage') ?? false;

  /// 取走（并清掉）原生系统球「拍照查词」排队的「开相机」请求（同
  /// [takePendingOpenLookupPage]：主引擎不在时原生先把 Fushi 拉起来再排队）。
  static Future<bool> takePendingCameraOcr() async =>
      await _invoke<bool>('takePendingCameraOcr') ?? false;

  /// 取走（并清掉）原生系统球「立即同步」排队的请求（同
  /// [takePendingOpenLookupPage]：主引擎不在时原生先把 Fushi 拉起来再排队）。
  static Future<bool> takePendingSync() async =>
      await _invoke<bool>('takePendingSync') ?? false;

  /// 同 [takePendingSync]，排的是 Android 系统球「AI」（Fushi 已被拉到前台，
  /// app 就绪后打开 AI 浮层）。
  static Future<bool> takePendingOpenAi() async =>
      await _invoke<bool>('takePendingOpenAi') ?? false;

  /// 取走（并清掉）原生系统球「切换配置」排队的请求（同
  /// [takePendingOpenLookupPage]：主引擎不在时原生先把 Fushi 拉起来再排队）。
  static Future<bool> takePendingProfileSwitch() async =>
      await _invoke<bool>('takePendingProfileSwitch') ?? false;

  /// 取走（并清掉）截屏 OCR 报「模型未就绪」后排队的「打开系统 OCR 配置」请求
  /// （同 [takePendingOpenLookupPage]，BUG-2906）。
  static Future<bool> takePendingSystemOcrSetup() async =>
      await _invoke<bool>('takePendingSystemOcrSetup') ?? false;

  /// 取走（并清掉）「用户在系统球上点了关闭」标记。它落在原生偏好里：关闭时主
  /// 引擎可能不在，Dart 下次起来还要据此把「应用外」开关关掉，而不是把球又拉起来。
  static Future<bool> takeSystemBallClosedByUser() async =>
      await _invoke<bool>('takeSystemBallClosedByUser') ?? false;

  // ── 桌面（Windows / macOS）截屏识字 ────────────────────────────────

  /// 截球所在的那块显示器并立刻盖上冻结层（契约见
  /// `docs/specs/2026-09-30-desktop-system-floating-ball.md`「截屏识字」）。
  /// [anchor] 是球的屏幕矩形（物理像素、左上原点），null 取光标所在显示器。
  /// [labels] 键 `recognizing` / `hint` / `close`；[colors] 同 [startSystemBall]。
  /// 原生没实现 / 通道出错时返回 `capture_failed`。
  static Future<DesktopScreenOcrCapture> startScreenOcrCapture({
    required Rect? anchor,
    required Map<String, String> labels,
    required Map<String, int> colors,
  }) async {
    final Map<Object?, Object?>? raw = await _invoke<Map<Object?, Object?>>(
      'startScreenOcrCapture',
      <String, Object?>{
        'anchor': anchor == null
            ? null
            : <double>[anchor.left, anchor.top, anchor.right, anchor.bottom],
        'labels': labels,
        'colors': colors,
      },
    );
    return DesktopScreenOcrCapture.fromWire(raw);
  }

  /// 桌面应用外球「切换配置」：在球旁弹原生配置菜单（不唤起主窗）。[items] 每项
  /// `{id, label, checked}`；[anchor] 同 `systemBallAction` 报来的球矩形（屏幕物理
  /// 像素、左上原点），原样回传。返回选中的配置 id；关掉菜单 / 原生没有该方法 → null。
  static Future<int?> showProfileMenu({
    required List<Map<String, Object?>> items,
    required Rect? anchor,
  }) => _invoke<int>('showProfileMenu', <String, Object?>{
    'items': items,
    'anchor': anchor == null
        ? null
        : <double>[anchor.left, anchor.top, anchor.right, anchor.bottom],
  });

  /// 在冻结层上画识别出的行框（截图像素坐标）；[message] 非空时替换顶部提示
  /// （失败 / 没识别到字），null 时显示「点文字查词」。
  static Future<void> updateScreenOcrOverlay({
    List<Rect> lines = const <Rect>[],
    String? message,
  }) => _invoke<void>('updateScreenOcrOverlay', <String, Object?>{
    'lines': <List<double>>[
      for (final Rect r in lines) <double>[r.left, r.top, r.right, r.bottom],
    ],
    'message': message,
  });

  /// 关冻结层、恢复球（Dart 主动关，原生不回调 `screenOcrDismissed`）。
  static Future<void> stopScreenOcr() => _invoke<void>('stopScreenOcr');

  /// 此刻用户正在用的前台窗口 / app（Windows HWND、macOS pid）；前台就是 Fushi 自己
  /// 或平台没有这条方法时为 null。截屏识字开始时记下，框选截图临时拉起主窗后经
  /// `GlobalLookupChannel.restoreAfterCapture` 的 `returnForeground` 把前台还给它
  /// （反馈 6RETmKY1TH）。
  static Future<int?> foregroundAppToken() =>
      _invoke<int>('foregroundAppToken');

  // ── iOS ─────────────────────────────────────────────────────────────

  /// 截 app 自己的窗口，返回物理像素 PNG；失败返回 null。iOS 用于截屏 OCR；
  /// Android（PixelCopy，API 26+）也实现了同名方法，供反馈截图直接经 [channel]
  /// 调用（`captureFeedbackScreenshot`，它要自己区分失败原因并回退）。
  static Future<Uint8List?> captureScreen() =>
      _invoke<Uint8List>('captureScreen');

  /// 刘海 / 灵动岛此刻在屏幕的哪条边（按界面方向换算）；不知道时 null。
  /// 只用于首次取值（及尺寸变化时的兜底）：界面方向一变，原生主动推
  /// `sensorHousingEdgeChanged`（见 [installHandler]）。
  static Future<AxisDirection?> sensorHousingEdge() async {
    if (!floatingBallSensorHousingEdgeSupported) return null;
    return sensorHousingEdgeFromWire(
      await _invoke<Object>('sensorHousingEdge'),
    );
  }

  /// 原生的外壳边字符串（查询回话与推送同一套）→ [AxisDirection]；
  /// 未知值 / null 一律当「不知道」（视口两侧都避让）。
  @visibleForTesting
  static AxisDirection? sensorHousingEdgeFromWire(Object? raw) => switch (raw) {
    'left' => AxisDirection.left,
    'top' => AxisDirection.up,
    'right' => AxisDirection.right,
    'bottom' => AxisDirection.down,
    _ => null,
  };

  // ── 原生 → Dart ─────────────────────────────────────────────────────

  static bool _handlerInstalled = false;

  /// 装原生回调：
  ///  - `lookupFromIntent {word}`（iOS App Intent「在 Fushi 中查词」）→ [onLookup]；
  ///  - `screenOcrFinished`（Android 截屏 OCR 已截到帧或已放弃）→ [onScreenOcrFinished]；
  ///  - `openLookupPage`（Android 系统球「查词」，Fushi 已被拉到前台）→ [onOpenLookupPage]；
  ///  - `openCameraOcr`（Android 系统球「拍照查词」，Fushi 已被拉到前台）→ [onOpenCameraOcr]；
  ///  - `openSync`（Android 系统球「立即同步」，Fushi 已被拉到前台）→ [onOpenSync]；
  ///  - `openAi`（Android 系统球「AI」，Fushi 已被拉到前台）→ [onOpenAi]；
  ///  - `openProfileSwitch`（Android 系统球「切换配置」，Fushi 已被拉到前台）→
  ///    [onOpenProfileSwitch]；
  ///  - `getProfileMenu`（Android 系统球「切换配置」要在球旁弹配置菜单）→
  ///    [onProfileMenu]，回 `[{id, label, checked}]`；
  ///  - `switchProfileTo {id}`（在那个菜单里选了一项）→ [onSwitchProfileTo]，回给
  ///    原生 Toast 的一句话（成功 / 失败）；
  ///  - `openSystemOcrSetup`（Android 截屏 OCR 报模型未就绪，Fushi 已被拉到前台）→
  ///    [onOpenSystemOcrSetup]；
  ///  - `screenOcrEngine`（Android 截屏 OCR 截到帧，问这次用哪个引擎）→
  ///    [onScreenOcrEngine]，回 `{engine}` 或 `{message, openApp}`（见
  ///    `ScreenOcrService.recognize`）；
  ///  - `recognizeScreenOcrFrame {png, engine, fallback, flow}`（Android 截屏 OCR 把
  ///    定格帧交给 Dart 侧的本机模型 / Lens 识别）→ [onRecognizeScreenOcrFrame]，回
  ///    `{lines}`（[screenOcrLinesToNative]）/ `{message}` / `{unavailable: true}` /
  ///    `{cancelled: true}`；
  ///  - `cancelScreenOcrRecognition {flow}`（用户在识别中的通知上取消了那次流程，
  ///    BUG-4790）→ [onCancelScreenOcrRecognition]；
  ///  - `systemBallClosedByUser`（系统球 / 常驻通知上点了关闭）→
  ///    [onSystemBallClosedByUser]；
  ///  - `systemBallAction {id, anchor}`（桌面系统球上点了某个动作；anchor 是球在
  ///    屏幕上的矩形，物理像素、左上原点）→ [onSystemBallAction]；
  ///  - `systemBallPositionChanged {dock, fraction}`（桌面系统球拖动吸附后）→
  ///    [onSystemBallPositionChanged]；
  ///  - `screenOcrTap {x, y}`（桌面冻结层上点了一下，截图像素坐标）→
  ///    [onScreenOcrTap]；
  ///  - `screenOcrDismissed`（桌面冻结层被 Esc / 右键 / 关闭钮关掉）→
  ///    [onScreenOcrDismissed]；
  ///  - `sensorHousingEdgeChanged 'left'|'top'|'right'|'bottom'|null`（iOS 界面方向
  ///    变了，含横屏左 ↔ 右翻转——那种翻转窗口尺寸与对称安全区都不变，宿主的
  ///    didChangeMetrics 不一定触发，只能靠原生推）→ [onSensorHousingEdgeChanged]。
  ///
  /// 必须先装 handler、再取冷启动时排队的那个词：iOS 原生侧把这次 take 当作
  /// 「Dart 已就绪」的信号，之后才会直接推送。Android 同理：主引擎不在时原生只
  /// 能排队，装好 handler 后再把排着的「打开查词页」「开相机」「同步」取走。
  static Future<void> installHandler({
    required void Function(String word) onLookup,
    required void Function() onScreenOcrFinished,
    void Function()? onOpenLookupPage,
    void Function()? onOpenCameraOcr,
    void Function()? onOpenSync,
    void Function()? onOpenAi,
    void Function()? onOpenProfileSwitch,
    Future<List<Map<String, Object?>>?> Function()? onProfileMenu,
    Future<String> Function(int id)? onSwitchProfileTo,
    void Function()? onOpenSystemOcrSetup,
    Future<Map<String, Object?>?> Function()? onScreenOcrEngine,
    Future<Map<String, Object?>?> Function(
      Uint8List png,
      String engine, {
      required bool fallback,
      required int flow,
    })?
    onRecognizeScreenOcrFrame,
    void Function(int flow)? onCancelScreenOcrRecognition,
    void Function()? onSystemBallClosedByUser,
    void Function(String id, Rect? anchor)? onSystemBallAction,
    void Function(String dock, double fraction)? onSystemBallPositionChanged,
    void Function(Offset point)? onScreenOcrTap,
    void Function()? onScreenOcrDismissed,
    void Function(AxisDirection? edge)? onSensorHousingEdgeChanged,
  }) async {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    channel.setMethodCallHandler((MethodCall call) async {
      switch (call.method) {
        case 'lookupFromIntent':
          final Object? args = call.arguments;
          final Object? word = args is Map ? args['word'] : null;
          if (word is String && word.trim().isNotEmpty) onLookup(word.trim());
        case 'screenOcrFinished':
          onScreenOcrFinished();
        case 'openLookupPage':
          onOpenLookupPage?.call();
        case 'openCameraOcr':
          onOpenCameraOcr?.call();
        case 'openSync':
          onOpenSync?.call();
        case 'openAi':
          onOpenAi?.call();
        case 'openProfileSwitch':
          onOpenProfileSwitch?.call();
        case 'getProfileMenu':
          return await onProfileMenu?.call();
        case 'switchProfileTo':
          final Object? args = call.arguments;
          final Object? id = args is Map ? args['id'] : null;
          if (id is int) return await onSwitchProfileTo?.call(id);
        case 'openSystemOcrSetup':
          onOpenSystemOcrSetup?.call();
        case 'screenOcrEngine':
          return await onScreenOcrEngine?.call();
        case 'recognizeScreenOcrFrame':
          final Object? args = call.arguments;
          if (args is! Map) break;
          final Object? png = args['png'];
          final Object? engine = args['engine'];
          if (png is Uint8List && engine is String) {
            final Object? flow = args['flow'];
            return await onRecognizeScreenOcrFrame?.call(
              png,
              engine,
              fallback: args['fallback'] == true,
              flow: flow is int ? flow : 0,
            );
          }
        case 'cancelScreenOcrRecognition':
          final Object? args = call.arguments;
          final Object? flow = args is Map ? args['flow'] : null;
          if (flow is int) onCancelScreenOcrRecognition?.call(flow);
        case 'systemBallClosedByUser':
          onSystemBallClosedByUser?.call();
        case 'systemBallAction':
          final Object? args = call.arguments;
          if (args is! Map) break;
          final Object? id = args['id'];
          if (id is String) onSystemBallAction?.call(id, _rect(args['anchor']));
        case 'systemBallPositionChanged':
          final Object? args = call.arguments;
          if (args is! Map) break;
          final Object? dock = args['dock'];
          final Object? fraction = args['fraction'];
          if (dock is String && fraction is num) {
            onSystemBallPositionChanged?.call(dock, fraction.toDouble());
          }
        case 'screenOcrTap':
          final Object? args = call.arguments;
          if (args is! Map) break;
          final Object? x = args['x'];
          final Object? y = args['y'];
          if (x is num && y is num) {
            onScreenOcrTap?.call(Offset(x.toDouble(), y.toDouble()));
          }
        case 'screenOcrDismissed':
          onScreenOcrDismissed?.call();
        case 'sensorHousingEdgeChanged':
          onSensorHousingEdgeChanged?.call(
            sensorHousingEdgeFromWire(call.arguments),
          );
      }
      return null;
    });
    if (Platform.isAndroid) {
      if (await takePendingOpenLookupPage()) onOpenLookupPage?.call();
      if (await takePendingCameraOcr()) onOpenCameraOcr?.call();
      if (await takePendingSync()) onOpenSync?.call();
      if (await takePendingOpenAi()) onOpenAi?.call();
      if (await takePendingProfileSwitch()) onOpenProfileSwitch?.call();
      if (await takePendingSystemOcrSetup()) onOpenSystemOcrSetup?.call();
      return;
    }
    if (!Platform.isIOS) return;
    final String? pending = await _invoke<String>('takePendingIntentLookup');
    if (pending != null && pending.trim().isNotEmpty) {
      onLookup(pending.trim());
    }
  }

  /// `[left, top, right, bottom]` → Rect；形状不对返回 null。
  static Rect? _rect(Object? raw) {
    if (raw is! List || raw.length != 4) return null;
    final List<double> v = <double>[
      for (final Object? n in raw)
        if (n is num) n.toDouble(),
    ];
    if (v.length != 4) return null;
    return Rect.fromLTRB(v[0], v[1], v[2], v[3]);
  }

  @visibleForTesting
  static void debugResetHandler() {
    _handlerInstalled = false;
    channel.setMethodCallHandler(null);
  }
}

/// Android 截屏 OCR：Dart 侧识别出的行 → 原生选取层要的形状（决定 4BBSaB12zj）。
///
/// 每行 `{text, rect: [l, t, r, b], vertical, segments: [[start, length, l, t, r, b]…],
/// blockText, blockOffset, blockRect: [l, t, r, b]}`，坐标是定格帧的像素（与屏幕物理
/// 像素 1:1，见 `ScreenOcrService`），取整交出去；`segments` 是行内逐字 / 逐词框
/// （[SystemOcrTextLine.segments]），原生据此建字框，空表时原生按行框等分。无面积的行
/// 与词框丢掉。
///
/// `blockText` / `blockOffset` / `blockRect`：这行所在文本块（[screenOcrTextBlockOf]，
/// 与桌面冻结层、iOS 选取页同一条聚合规则）的全文、本行在其中的偏移、块包围盒
/// （BUG-5494）。本机模型 / Google Lens 只给行框，不带块时查词窗没有续文，词在 OCR
/// 折行处被截断；块只在留下的行里聚合。
List<Map<String, Object?>> screenOcrLinesToNative(
  List<SystemOcrTextLine> lines,
) {
  List<int> box(Rect r) => <int>[
    r.left.round(),
    r.top.round(),
    r.right.round(),
    r.bottom.round(),
  ];
  final List<SystemOcrTextLine> kept = <SystemOcrTextLine>[
    for (final SystemOcrTextLine line in lines)
      if (line.text.isNotEmpty &&
          line.rect.right.round() > line.rect.left.round() &&
          line.rect.bottom.round() > line.rect.top.round())
        line,
  ];
  final List<Map<String, Object?>> out = <Map<String, Object?>>[];
  for (int i = 0; i < kept.length; i++) {
    final SystemOcrTextLine line = kept[i];
    final ({String text, int offset, Rect rect}) block = screenOcrTextBlockOf(
      lines: kept,
      hitIndex: i,
    );
    out.add(<String, Object?>{
      'text': line.text,
      'rect': box(line.rect),
      'vertical': line.isVertical,
      'segments': <List<int>>[
        for (final SystemOcrTextSegment s in line.segments)
          if (s.length > 0 &&
              s.end <= line.text.length &&
              s.rect.width >= 1 &&
              s.rect.height >= 1)
            <int>[s.start, s.length, ...box(s.rect)],
      ],
      'blockText': block.text,
      'blockOffset': block.offset,
      'blockRect': box(block.rect),
    });
  }
  return out;
}

/// [FloatingBallChannel.startScreenOcrCapture] 的结果：成功带截图 PNG 与那块显示器
/// 的屏幕矩形（物理像素、左上原点），失败带 [error]。
class DesktopScreenOcrCapture {
  const DesktopScreenOcrCapture.success({
    required Uint8List this.png,
    required Rect this.screen,
    this.diagnostic,
    this.dpi,
    this.hdrMonitor,
    this.capturePath,
  }) : error = null;

  const DesktopScreenOcrCapture.failure(String this.error, {this.diagnostic})
    : png = null,
      screen = null,
      dpi = null,
      hdrMonitor = null,
      capturePath = null;

  /// 原生回话 → 结果；形状不对一律当截屏失败。
  factory DesktopScreenOcrCapture.fromWire(Map<Object?, Object?>? raw) {
    if (raw == null) {
      return const DesktopScreenOcrCapture.failure(captureFailed);
    }
    final Object? rawDiagnostic = raw['diagnostic'];
    final String? diagnostic =
        rawDiagnostic is String && rawDiagnostic.isNotEmpty
        ? rawDiagnostic
        : null;
    final Object? error = raw['error'];
    if (error is String && error.isNotEmpty) {
      return DesktopScreenOcrCapture.failure(error, diagnostic: diagnostic);
    }
    final Object? png = raw['png'];
    final Rect? screen = FloatingBallChannel._rect(raw['screen']);
    if (png is! Uint8List || png.isEmpty || screen == null || screen.isEmpty) {
      return DesktopScreenOcrCapture.failure(
        captureFailed,
        diagnostic: diagnostic,
      );
    }
    final Object? dpi = raw['dpi'];
    final Object? hdrMonitor = raw['hdrMonitor'];
    final Object? capturePath = raw['capturePath'];
    return DesktopScreenOcrCapture.success(
      png: png,
      screen: screen,
      diagnostic: diagnostic,
      dpi: dpi is num && dpi > 0 ? dpi.toInt() : null,
      hdrMonitor: hdrMonitor is bool ? hdrMonitor : null,
      capturePath: capturePath is String && capturePath.isNotEmpty
          ? capturePath
          : null,
    );
  }

  /// 没有屏幕录制权限（macOS）：原生已弹系统授权请求。
  static const String permissionDenied = 'permission_denied';

  static const String captureFailed = 'capture_failed';

  /// 截图途中被作废（Linux 的 portal 截图是异步的：期间又点了一次、关了冻结层或
  /// 关了球）。不是失败，宿主静默收场。
  static const String cancelled = 'cancelled';

  final Uint8List? png;
  final Rect? screen;
  final String? error;

  /// 原生取帧路径的诊断（Windows：HDR 显示器走了 DXGI scRGB 取帧，或为什么回落
  /// GDI）；普通 SDR 截屏为 null。只进诊断日志，不影响流程。
  final String? diagnostic;

  /// 取证字段（BUG-4367，Windows 报，其它平台为 null）：被截显示器的 DPI（96 =
  /// 100%）、是否开着 HDR、这帧走的取帧路径（`gdi` / `dxgi`）。只进诊断日志。
  final int? dpi;
  final bool? hdrMonitor;
  final String? capturePath;
}
