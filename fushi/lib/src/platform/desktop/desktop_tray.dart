import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Color, IconData;

import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_platform/fushi_channels.dart';

/// 托盘面板里一项动作画成什么样、排在哪一块（原生侧 `TrayPanelWindow::Role`）。
enum DesktopTrayRole {
  /// 顶部一行：app 图标 + 「显示 Fushi」+ 今日待复习数。
  header,

  /// 查词三件套的大按钮。
  tool,

  /// 各库页的一行图标。
  nav,

  /// 底部一行：设置、退出。
  footer,
}

/// 托盘面板里的一项动作。
///
/// 顺序 = 面板里的展示顺序：显示窗口 ｜ 查词三件套 ｜ 各库页 ｜ 设置、退出。
/// 「继续」那几行不是固定动作，走 [DesktopTrayPanelContent]。
enum DesktopTrayEntry {
  /// 显示主窗口（单击托盘图标做的也是它）。
  show(role: DesktopTrayRole.header, revealWindow: true),

  /// 打开查词页并聚焦搜索框（与全局「打开查词页」热键同一条路径）。
  lookup(
    role: DesktopTrayRole.tool,
    icon: FushiIcons.lookup,
    revealWindow: true,
    homeTab: HomeTab.dictionaries,
    module: ModuleId.lookup,
  ),

  /// 查剪贴板里的文字：弹应用外查词窗，**不**把主窗口带出来。
  clipboardLookup(
    role: DesktopTrayRole.tool,
    icon: FushiIcons.paste,
    revealWindow: false,
  ),

  /// 截屏识字（与「截屏识字」全局热键 / 应用外悬浮球按钮同一条路径）。
  screenOcr(
    role: DesktopTrayRole.tool,
    icon: FushiIcons.ocr,
    revealWindow: false,
  ),

  books(
    role: DesktopTrayRole.nav,
    icon: FushiIcons.books,
    revealWindow: true,
    homeTab: HomeTab.books,
    module: ModuleId.books,
  ),
  manga(
    role: DesktopTrayRole.nav,
    icon: FushiIcons.manga,
    revealWindow: true,
    homeTab: HomeTab.manga,
    module: ModuleId.manga,
  ),
  video(
    role: DesktopTrayRole.nav,
    icon: FushiIcons.video,
    revealWindow: true,
    homeTab: HomeTab.video,
    module: ModuleId.video,
  ),
  music(
    role: DesktopTrayRole.nav,
    icon: FushiIcons.music,
    revealWindow: true,
    homeTab: HomeTab.music,
    module: ModuleId.music,
  ),
  srs(
    role: DesktopTrayRole.nav,
    icon: FushiIcons.repeat,
    revealWindow: true,
    homeTab: HomeTab.srs,
    module: ModuleId.srs,
  ),

  settings(
    role: DesktopTrayRole.footer,
    icon: FushiIcons.settings,
    revealWindow: true,
    homeTab: HomeTab.settings,
  ),

  /// 退出 Fushi（走与关窗口同一条落盘退出链）。
  exit(
    role: DesktopTrayRole.footer,
    icon: FushiIcons.logout,
    revealWindow: false,
  );

  const DesktopTrayEntry({
    required this.role,
    required this.revealWindow,
    this.icon,
    this.homeTab,
    this.module,
  });

  final DesktopTrayRole role;

  /// 原生侧按码位从 app 的图标字体里画。在 Dart 里引用常量，字体裁剪才会留下字形。
  final IconData? icon;

  /// 点了要先把主窗口带回前台。原生侧在菜单命令返回的同一调用栈里做（托盘交互
  /// 刚给了本进程前台权），不等 Dart 绕一圈。
  final bool revealWindow;

  /// 落到哪个首页 tab；null = 不是导航项。
  final HomeTab? homeTab;

  /// 门控模块：用户在「功能模块」里关掉它，菜单里就不出现。
  final ModuleId? module;

  /// 通道上的 id（原生侧原样回传）。
  String get id => name;

  static DesktopTrayEntry? tryParse(Object? id) {
    for (final DesktopTrayEntry entry in values) {
      if (entry.id == id) return entry;
    }
    return null;
  }
}

/// 面板上的一项：动作 + 当前界面语言的文案。
@immutable
class DesktopTrayMenuItem {
  const DesktopTrayMenuItem(this.entry, this.label);

  final DesktopTrayEntry entry;
  final String label;

  Map<String, Object> toWire() => <String, Object>{
    'id': entry.id,
    'label': label,
    'role': entry.role.name,
    'icon': entry.icon?.codePoint ?? 0,
    'revealWindow': entry.revealWindow,
  };

  @override
  bool operator ==(Object other) =>
      other is DesktopTrayMenuItem &&
      other.entry == entry &&
      other.label == label;

  @override
  int get hashCode => Object.hash(entry, label);
}

/// 按模块开关与能力拼出面板上的固定动作。纯函数，便于测试。
///
/// - 模块被关掉的导航项不出现（与长按图标快捷方式同口径）。
/// - [screenOcrAvailable]：截屏识字的执行体（常驻悬浮球宿主）装上了才给这一项。
/// - [clipboardLookupAvailable]：应用外查词窗可用才给剪贴板查词。
List<DesktopTrayMenuItem> buildDesktopTrayMenu({
  required bool Function(ModuleId module) isModuleEnabled,
  required String Function(DesktopTrayEntry entry) labelOf,
  required bool screenOcrAvailable,
  required bool clipboardLookupAvailable,
}) => <DesktopTrayMenuItem>[
  for (final DesktopTrayEntry entry in DesktopTrayEntry.values)
    if ((entry.module == null || isModuleEnabled(entry.module!)) &&
        (entry != DesktopTrayEntry.screenOcr || screenOcrAvailable) &&
        (entry != DesktopTrayEntry.clipboardLookup || clipboardLookupAvailable))
      DesktopTrayMenuItem(entry, labelOf(entry)),
];

/// 「继续」里的一行。
@immutable
class DesktopTrayContinueItem {
  const DesktopTrayContinueItem({
    required this.link,
    required this.title,
    required this.meta,
    required this.icon,
    this.progress,
    this.coverKey = '',
    this.cover,
  });

  /// `fushi://widget/continue?...`，点了原样从 [DesktopTray.attach] 的
  /// `onContinue` 回来。
  final String link;
  final String title;

  /// 「漫画 · 42%」。
  final String meta;

  /// 没有封面时画它。
  final IconData icon;

  /// 0..1；null = 不知道，不画进度条。
  final double? progress;

  /// 封面的身份（路径 + 修改时间），去重用。
  final String coverKey;

  /// 已缩小的 PNG。
  final Uint8List? cover;

  Map<String, Object> toWire() => <String, Object>{
    'link': link,
    'title': title,
    'meta': meta,
    'icon': icon.codePoint,
    'progress': ?progress,
    'cover': ?cover,
  };

  String get _signature =>
      <Object?>[link, title, meta, progress, coverKey].join('\u0001');
}

/// 面板的配色与动效（`TrayPanelWindow::Style`），由当前主题算出来。
@immutable
class DesktopTrayPanelStyle {
  const DesktopTrayPanelStyle({
    required this.surface,
    required this.tile,
    required this.hover,
    required this.ink,
    required this.sub,
    required this.accent,
    required this.line,
    required this.eink,
    required this.open,
    required this.hoverFade,
  });

  final Color surface;
  final Color tile;
  final Color hover;
  final Color ink;
  final Color sub;
  final Color accent;
  final Color line;

  /// 墨水屏：描边代替底色与投影。
  final bool eink;
  final Duration open;
  final Duration hoverFade;

  Map<String, Object> toWire() => <String, Object>{
    'surface': surface.toARGB32(),
    'tile': tile.toARGB32(),
    'hover': hover.toARGB32(),
    'ink': ink.toARGB32(),
    'sub': sub.toARGB32(),
    'accent': accent.toARGB32(),
    'line': line.toARGB32(),
    'eink': eink,
    'openMs': open.inMilliseconds,
    'hoverMs': hoverFade.inMilliseconds,
  };
}

/// 面板里会随使用变化的那一半：配色、快捷键、待复习数、「继续」。光标移到托盘图标
/// 上或面板打开时刷新（[DesktopTray.attach] 的 `onPanelRefresh`）。
@immutable
class DesktopTrayPanelContent {
  const DesktopTrayPanelContent({
    required this.style,
    this.subtitle = '',
    this.continueLabel = '',
    this.continues = const <DesktopTrayContinueItem>[],
    this.hints = const <DesktopTrayEntry, String>{},
  });

  final DesktopTrayPanelStyle style;

  /// 「显示 Fushi」下面的小字；空 = 不画。
  final String subtitle;
  final String continueLabel;
  final List<DesktopTrayContinueItem> continues;

  /// 动作 → 快捷键文字（当前绑定，没绑的不在里面）。
  final Map<DesktopTrayEntry, String> hints;

  Map<String, Object> toWire() => <String, Object>{
    'style': style.toWire(),
    'subtitle': subtitle,
    'continueLabel': continueLabel,
    'continues': <Map<String, Object>>[
      for (final DesktopTrayContinueItem item in continues) item.toWire(),
    ],
    'hints': <String, String>{
      for (final MapEntry<DesktopTrayEntry, String> e in hints.entries)
        e.key.id: e.value,
    },
  };

  String get signature => <Object>[
    style.toWire(),
    subtitle,
    continueLabel,
    for (final DesktopTrayContinueItem item in continues) item._signature,
    hints,
  ].join('\u0002');
}

/// 主窗口的系统托盘图标（Windows 通知区域）。
///
/// 原生侧（`windows/runner/tray_icon.cpp` + `flutter_window.cpp` 的
/// `app.fushi/tray`）只管 Win32：挂图标、画右键面板（`tray_panel_window.cpp`）、拦
/// 「关闭到托盘」的 SC_CLOSE；面板内容、语言、配色、开关都由这里推过去。
///
/// 关闭到托盘只拦**用户的关闭手势**（标题栏关闭按钮、Alt+F4、任务栏「关闭窗口」，
/// 都是 SC_CLOSE），安装器 / taskkill 的裸 WM_CLOSE 照旧走落盘退出链。
///
/// 只有 Windows：macOS 有 Dock 常驻，Linux 托盘要额外的 AppIndicator 运行库。
class DesktopTray {
  @visibleForTesting
  DesktopTray({required this.platformSupported, MethodChannel? channel})
    : _channel = channel ?? FushiChannels.tray;

  static final DesktopTray instance = DesktopTray(
    platformSupported: hostPlatform.isWindows,
  );

  final MethodChannel _channel;
  final bool platformSupported;

  void Function(DesktopTrayEntry entry)? _onEntry;
  VoidCallback? _onHiddenToTray;
  VoidCallback? _onActivate;
  void Function(String link)? _onContinue;
  VoidCallback? _onPanelRefresh;
  String? _lastPanelSignature;
  String? _lastSignature;
  List<DesktopTrayMenuItem>? _items;
  String _tooltip = 'Fushi';
  bool _closeToTray = false;
  bool _askBeforeClose = false;
  VoidCallback? _onCloseRequested;
  bool _userCloseGesture = false;

  /// 紧接着到来的 close 事件是不是用户的关闭手势（读一次即清）。Windows 上裸 WM_CLOSE
  /// （安装器 / taskkill）没有这个标记，不得拦。
  bool takeUserCloseGesture() {
    final bool value = _userCloseGesture;
    _userCloseGesture = false;
    return value;
  }

  Future<bool> hideToTray() async {
    if (!platformSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('hideToTray') ?? false;
    } on PlatformException catch (error) {
      debugPrint('[Fushi] hide to tray failed: $error');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 根 widget 挂载时装上回调。原生回调只在这之后才有意义，所以通道处理器也在
  /// 这里装。
  void attach({
    required void Function(DesktopTrayEntry entry) onEntry,
    required VoidCallback onHiddenToTray,
    VoidCallback? onActivate,
    VoidCallback? onCloseRequested,
    void Function(String link)? onContinue,
    VoidCallback? onPanelRefresh,
  }) {
    if (!platformSupported) return;
    _onEntry = onEntry;
    _onHiddenToTray = onHiddenToTray;
    _onActivate = onActivate;
    _onCloseRequested = onCloseRequested;
    _onContinue = onContinue;
    _onPanelRefresh = onPanelRefresh;
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  void detach() {
    if (!platformSupported) return;
    _onEntry = null;
    _onHiddenToTray = null;
    _onActivate = null;
    _onCloseRequested = null;
    _onContinue = null;
    _onPanelRefresh = null;
    _channel.setMethodCallHandler(null);
  }

  @visibleForTesting
  Future<Object?> handleNativeCallForTest(MethodCall call) =>
      _handleNativeCall(call);

  Future<Object?> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onMenuItem':
        final DesktopTrayEntry? entry = DesktopTrayEntry.tryParse(
          call.arguments,
        );
        if (entry != null) _onEntry?.call(entry);
      case 'onContinue':
        final Object? link = call.arguments;
        if (link is String && link.isNotEmpty) _onContinue?.call(link);
      case 'onPanelRefresh':
        _onPanelRefresh?.call();
      case 'onCloseRequested':
        _onCloseRequested?.call();
      case 'onUserCloseGesture':
        _userCloseGesture = true;
      case 'onActivate':
        _onActivate?.call();
      case 'onHiddenToTray':
        _onHiddenToTray?.call();
    }
    return null;
  }

  /// 把菜单 / 提示 / 关闭到托盘开关推给原生侧。根 build 每次重建都会调，按签名
  /// 去重，只有内容真的变了才过一次通道。
  void sync({
    required List<DesktopTrayMenuItem> items,
    required String tooltip,
    required bool closeToTray,
    bool askBeforeClose = false,
  }) {
    if (!platformSupported) return;
    _askBeforeClose = askBeforeClose && _onCloseRequested != null;
    _items = items;
    _tooltip = tooltip;
    _closeToTray = closeToTray;
    _push();
  }

  /// 设置页切「关闭时最小化到托盘」：立刻生效，不等根 widget 下一次重建。
  void setCloseToTray(bool closeToTray) {
    if (!platformSupported) return;
    _askBeforeClose = false;
    _closeToTray = closeToTray;
    _push();
  }

  void _push() {
    final List<DesktopTrayMenuItem>? items = _items;
    // 菜单还没拼出来（app 未初始化完）就不挂图标：此时关闭照旧退出。
    if (items == null) return;
    final String signature = <String>[
      _tooltip,
      '$_closeToTray',
      '$_askBeforeClose',
      for (final DesktopTrayMenuItem item in items)
        '${item.entry.id}=${item.label}',
    ].join('\n');
    if (signature == _lastSignature) return;
    _lastSignature = signature;
    unawaited(_configure(items, tooltip: _tooltip, closeToTray: _closeToTray));
  }

  Future<void> _configure(
    List<DesktopTrayMenuItem> items, {
    required String tooltip,
    required bool closeToTray,
  }) async {
    try {
      await _channel.invokeMethod<bool>('configure', <String, Object>{
        'visible': true,
        'tooltip': tooltip,
        'closeToTray': closeToTray,
        if (_askBeforeClose) 'askBeforeClose': true,
        'items': <Map<String, Object>>[
          for (final DesktopTrayMenuItem item in items) item.toWire(),
        ],
      });
    } on PlatformException catch (e) {
      // 下次重建再试一次，而不是永远卡在「以为发过了」。
      _lastSignature = null;
      debugPrint('[Fushi] tray configure failed: $e');
    } on MissingPluginException {
      _lastSignature = null;
    }
  }

  /// 推面板里会变的那一半。同内容不重发：面板可能正开着，重发会让它白重排一次。
  Future<void> setPanelContent(DesktopTrayPanelContent content) async {
    if (!platformSupported) return;
    final String signature = content.signature;
    if (signature == _lastPanelSignature) return;
    _lastPanelSignature = signature;
    try {
      final bool applied =
          await _channel.invokeMethod<bool>(
            'setPanelContent',
            content.toWire(),
          ) ??
          false;
      // 托盘还没挂上：下次照发。
      if (!applied) _lastPanelSignature = null;
    } on PlatformException catch (e) {
      _lastPanelSignature = null;
      debugPrint('[Fushi] tray panel update failed: $e');
    } on MissingPluginException {
      _lastPanelSignature = null;
    }
  }

  /// 退出链开始、隐藏主窗之前调：原生侧摘掉「藏在托盘」标记并停止拦截关闭。
  /// 否则从托盘菜单退出时主窗仍带着托盘标记，第二实例会把它当成「在托盘里照常
  /// 运行」，把文件转交给一个马上就退出的进程。
  Future<void> notifyExiting() async {
    if (!platformSupported) return;
    try {
      await _channel.invokeMethod<void>('exiting');
    } on PlatformException catch (e) {
      debugPrint('[Fushi] tray exiting notify failed: $e');
    } on MissingPluginException {
      return;
    }
  }

  /// 托盘气泡（Windows 10/11 显示成系统通知）。
  Future<void> showNotification({
    required String title,
    required String body,
  }) async {
    if (!platformSupported) return;
    try {
      await _channel.invokeMethod<void>('showNotification', <String, String>{
        'title': title,
        'body': body,
      });
    } on PlatformException catch (e) {
      debugPrint('[Fushi] tray notification failed: $e');
    } on MissingPluginException {
      return;
    }
  }
}
