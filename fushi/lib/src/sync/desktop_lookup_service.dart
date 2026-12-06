import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:characters/characters.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'package:fushi/src/lookup/advanced_mining_handoff.dart';
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/platform/desktop/linux_window_activation_channel.dart';
import 'package:fushi/src/utils/misc/lookup_input_limits.dart';
import 'package:fushi/src/utils/misc/ruby_markup.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';
import 'package:fushi/src/sync/desktop_foreground_guard.dart';
import 'package:fushi/src/platform/host_platform.dart';

class DesktopLookupRequest {
  const DesktopLookupRequest({
    required this.text,
    this.capturedContext,
    this.advancedMining,
  });

  /// 纯基准文本：注音标记已在 [DesktopLookupService.triggerLookup] 剥掉
  /// （主窗词典页只显示 / 查询基准文本，不渲染注音）。
  final String text;

  /// 应用外热键查词「抓取上下文」切出的当前句与前后句（拍板台 rf--UcsGta）：
  /// 查词页结果区的例句与高级制卡句子分区读它。其它来源（深链 / 扩展 / 悬浮字幕）
  /// 为 null。
  final CapturedSentenceContext? capturedContext;

  /// 应用外查词覆盖窗点「高级制卡」转交过来的词条（拍板台 rf--UcsGta-overlay）：
  /// 查词页渲染完这次结果后为它打开高级制卡对话框。其它来源为 null。
  final AdvancedMiningHandoff? advancedMining;
}

/// 主窗被临时拉到前台之前摆在哪儿（[MainWindowPresentation.placement]）。
enum MainWindowPlacement {
  /// 在屏上（可见且未最小化；在不在前台另看 [MainWindowPresentation.foregroundApp]）。
  onScreen,

  /// 最小化在任务栏 / Dock。
  minimized,

  /// 收进托盘（窗口隐藏）。
  hidden,
}

/// 临时把主窗拉到前台之前的呈现状态（反馈 6RETmKY1TH）：主窗摆在哪儿 + 当时用户
/// 在用的前台窗口 / app。流程结束后据此放回，免得 Fushi 一直停在前台。
@immutable
class MainWindowPresentation {
  const MainWindowPresentation({required this.placement, this.foregroundApp});

  final MainWindowPlacement placement;

  /// 当时的前台窗口（Windows HWND）/ app（macOS pid）；null = 前台就是 Fushi 自己
  /// （或平台给不出），结束后不交还前台。
  final int? foregroundApp;
}

/// 桌面显式查词排队器。单例 ChangeNotifier。
///
/// 来源只有用户的显式意图：`fushi://lookup` 深链 / 浏览器扩展 / 桌面悬浮字幕点词。
/// 它们把待查词排进 [pendingRequest] 并通知；消费侧（[HomeDictionaryPage]）在挂载
/// 或收到通知时取走并搜索，需要时再调 [bringPendingLookupToFront] 唤主窗。
///
/// 这里不直接唤主窗前台：只有词典页实际消费 [pendingText] 并开始搜索时，
/// 才由 UI 调用 [bringPendingLookupToFront]。
class DesktopLookupService extends ChangeNotifier {
  DesktopLookupService._();
  static final DesktopLookupService instance = DesktopLookupService._();

  /// 读 [hostPlatform]：设置项目录导出器要按出包平台各走一遍设置索引。
  static bool get isDesktop => hostPlatform.isDesktop;

  DesktopLookupRequest? _pendingRequest;
  DesktopLookupRequest? get pendingRequest => _pendingRequest;
  String? get pendingText => _pendingRequest?.text;

  /// 显式查词入口（TODO-376）：把一段文本送进查词管线与出口
  /// （[pendingText] → 词典页消费 → [bringPendingLookupToFront]）。
  ///
  /// 注意：本方法只负责**排队**待查词（设 [pendingText] + 通知）；唤前台、切到查词
  /// tab、实际搜索都由消费侧（[bringPendingLookupToFront] + HomeDictionaryPage
  /// 挂载消费）负责。返回是否真的排进了一次查词（剥注音 / 截断后为空则不排）。
  bool triggerLookup(
    String text, {
    CapturedSentenceContext? capturedContext,
    AdvancedMiningHandoff? advancedMining,
  }) {
    // 注音标记在这里剥（悬浮字幕行可能带 `<rふる>震</r>` 标记），且必须**先于**
    // 下面的截断：先截断会把标记拦腰切断，解析器认不出就只能把半截标记当正文留下。
    final String base = parseRubyMarkup(text).text;
    // BUG-442：所有来源在排队前先按同一码点上限截断（用 characters 不切碎代理对 /
    // 字素簇），避免超长串一路流到逐字渲染的 SourceLookupTextPanel 把主 isolate 撑爆。
    final String trimmed = _capLookupInput(base).trim();
    if (trimmed.isEmpty) return false;
    _pendingRequest = DesktopLookupRequest(
      text: trimmed,
      capturedContext: capturedContext,
      advancedMining: advancedMining,
    );
    notifyListeners();
    return true;
  }

  /// BUG-442：把查词输入截断到 [kMaxLookupInputChars] 个码点（字素簇），防止超长
  /// 文本一路流到逐字建 widget 的 [SourceLookupTextPanel] 触发主 isolate OOM。
  String _capLookupInput(String raw) {
    final Characters chars = raw.characters;
    if (chars.length <= kMaxLookupInputChars) return raw;
    debugPrint(
      '[desktop-lookup] input ${chars.length} chars exceeds '
      '$kMaxLookupInputChars; truncating for lookup.',
    );
    return chars.take(kMaxLookupInputChars).toString();
  }

  void clearPending() {
    _pendingRequest = null;
    notifyListeners();
  }

  @visibleForTesting
  void debugReset() {
    _pendingRequest = null;
  }

  /// TODO-341：在桌面词典页里复制文本会让 Windows 任务栏的 Fushi 图标高亮
  /// （图标闪烁/请求注意），用户得点一下 app 才能消掉。
  ///
  /// 根因：`window_manager` 的 `show()`/`focus()` 在 Windows 上都调
  /// `SetForegroundWindow`（见 window_manager-0.5.1/windows/window_manager.cpp
  /// `Show()`/`Focus()`）。`SetForegroundWindow` 对一个**本就在前台**的窗口调用
  /// 时，会被系统的前台锁定规则拒绝并退化为「闪烁该窗口的任务栏按钮以提醒用户」
  /// （MSDN 明文）——即任务栏高亮。
  ///
  /// 修法（消除特殊情况，而非按来源打补丁）：「把待查词带到前台」对一个**已经
  /// 在前台**的窗口本就无事可做——唤前台无用、且 `SetForegroundWindow` 还会触发
  /// 任务栏 flash。所以已前台时整个调用 no-op。窗口不在前台时 `isFocused()` 为
  /// false，照常唤起。
  Future<void> bringPendingLookupToFront() => bringMainWindowToFront();

  static final Object _activationTokenKey = Object();

  /// Runs [body] with a Wayland activation [token] in scope: a
  /// [bringMainWindowToFront] anywhere inside it (across awaits) raises the
  /// window with that token. The app-outside hotkey path uses it for the token
  /// the GlobalShortcuts portal sends with `Activated`; scoped to the one
  /// activation instead of a field, so a stale token can never leak into a
  /// later, unrelated raise. A null token just runs [body].
  static Future<T> runWithActivationToken<T>(
    String? token,
    Future<T> Function() body,
  ) {
    if (token == null || token.isEmpty) return body();
    return runZoned(
      body,
      zoneValues: <Object?, Object?>{_activationTokenKey: token},
    );
  }

  /// The activation token [runWithActivationToken] put in scope, if any.
  @visibleForTesting
  static String? get activationTokenInScope {
    final Object? token = Zone.current[_activationTokenKey];
    return token is String ? token : null;
  }

  /// 统一的桌面主窗口显式唤起出口。Hook 台词浮窗的“打开捕获工作台”等非查词
  /// 场景也必须经过这里，复用 Windows 前台归属判断和任务栏闪烁清理。
  Future<void> bringMainWindowToFront() async {
    if (!isDesktop) return;
    if (DesktopForegroundGuard.isHiddenWindowsRunner) return;
    // 已在前台无需（也不该）做任何唤起动作：对前台窗口调 SetForegroundWindow
    // 会被 Windows 前台锁定退化成任务栏 flash（TODO-341）。
    // TODO-615：前台判据抖动时此守卫可能漏判，导致先前误触的任务栏 flash 仍残留；
    // 已前台路径 early-return 前主动 clear 一次，把残留高亮幂等熄灭（FLASHW_STOP
    // 对没有 flash 的窗口是 no-op）。
    // 进程级前台判据只说明「前台属于 Fushi 进程」，不说明主窗看得见：主窗「关闭到
    // 托盘」（SW_HIDE）后，托盘菜单 / 剪贴板查词面板等同进程窗口拿着前台时判据照样
    // 为真——此时更要 show，否则主窗永远藏着。最小化同理：IsWindowVisible 对最小化
    // 窗口也为真，得另看最小化，否则主窗一直缩在任务栏里。
    if (await _isFushiForeground() && await _isMainWindowOnScreen()) {
      await WindowCaptionChannel.clearTaskbarFlash();
      return;
    }
    try {
      // 查词页「返回上一级」最小化过主窗（[minimizeMainWindow]）之后再按热键回来：
      // Windows 的 focus() 自带「已最小化则 Restore」，macOS 的 makeKeyAndOrderFront
      // **不会** deminiaturize——显式还原一次，两端同一条路径，Windows 上幂等。
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.show();
      // Wayland: a plain focus request is refused (the window at most demands
      // attention); a token from the user's action lets the compositor raise it.
      final String? token = activationTokenInScope;
      final bool presented =
          hostPlatform.isLinux &&
          token != null &&
          await LinuxWindowActivationChannel.present(token);
      if (!presented) await windowManager.focus();
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    // TODO-615：show/focus 在某些 Windows 版本上仍可能把任务栏按钮置成请求注意态
    // （即便窗口此刻确实被唤到前台）。唤前台路径尾部统一 clear 一次。
    await WindowCaptionChannel.clearTaskbarFlash();
  }

  /// 记下主窗此刻摆在哪儿（在屏 / 最小化 / 收进托盘），连同调用方给的用户前台
  /// [foregroundApp]，供临时把主窗拉到前台的流程结束后经
  /// [settleMainWindowPresentation] 放回去（反馈 6RETmKY1TH：截屏识字「制卡时
  /// 框选截图」）。非桌面 / 隐藏 runner / 插件缺席时返回 null（无从放回）。
  Future<MainWindowPresentation?> captureMainWindowPresentation({
    int? foregroundApp,
  }) async {
    if (!isDesktop) return null;
    if (DesktopForegroundGuard.isHiddenWindowsRunner) return null;
    try {
      final MainWindowPlacement placement = !await windowManager.isVisible()
          ? MainWindowPlacement.hidden
          : await windowManager.isMinimized()
          ? MainWindowPlacement.minimized
          : MainWindowPlacement.onScreen;
      return MainWindowPresentation(
        placement: placement,
        foregroundApp: foregroundApp,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      // 同 [_isWindowFocused]：通道答 null 时隐式 bool 转换抛 TypeError。
      return null;
    }
  }

  /// 把主窗放回 [presentation] 记下的位置：原来收进托盘就再藏起来、原来最小化就再
  /// 最小化、原来在屏就不动（前台交还由调用方随查词卡一起做，见
  /// `GlobalLookupChannel.restoreAfterCapture` 的 `returnForeground`）。
  Future<void> settleMainWindowPresentation(
    MainWindowPresentation presentation,
  ) async {
    if (!isDesktop) return;
    if (DesktopForegroundGuard.isHiddenWindowsRunner) return;
    try {
      switch (presentation.placement) {
        case MainWindowPlacement.hidden:
          await windowManager.hide();
        case MainWindowPlacement.minimized:
          await windowManager.minimize();
        case MainWindowPlacement.onScreen:
          break;
      }
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  /// [bringMainWindowToFront] 的反向出口：把主窗**最小化**，让 OS 把前台交还给
  /// Z 序里下一个窗口——即用户按热键之前正在用的那个程序。
  ///
  /// 查词页「返回上一级」（默认 Esc）最小化主窗的执行体
  /// （[AppModel.lookupPageEscapeMinimizesWindow]）。用最小化而不是 hide：hide 会让
  /// 窗口从任务栏消失，用户找不回来（只剩热键 / 托盘一条路）；最小化仍留任务栏按钮。
  /// 返回本次是否真的发出了最小化（非桌面 / 隐藏 runner / 插件缺席都返回 false，
  /// 调用方据此决定要不要认领这次按键）。
  Future<bool> minimizeMainWindow() async {
    if (!isDesktop) return false;
    if (DesktopForegroundGuard.isHiddenWindowsRunner) return false;
    try {
      await windowManager.minimize();
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
    return true;
  }

  /// 判断 Fushi 是否已经占据前台。Windows 上不能只信
  /// [windowManager.isFocused]：词典 WebView/原生子窗口拿焦点时，插件可能报告
  /// 主窗未聚焦，但 `GetForegroundWindow` 仍属于当前 Fushi 进程。此时继续
  /// show/focus 主窗会触发任务栏请求注意态。
  Future<bool> _isFushiForeground() async {
    if (DesktopForegroundGuard.isForegroundOwnedByCurrentProcess()) {
      return true;
    }
    if (DesktopForegroundGuard.isForegroundOwnedByFushiAppFamily()) {
      return true;
    }
    return _isWindowFocused();
  }

  /// 主窗确实摆在屏幕上（可见且未最小化）。查不到时按「在屏上」处理，保持
  /// 防任务栏闪烁的旧行为。
  Future<bool> _isMainWindowOnScreen() async {
    try {
      return await windowManager.isVisible() &&
          !await windowManager.isMinimized();
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    } on TypeError {
      // 同 [_isWindowFocused]：通道答 null 时隐式 bool 转换抛 TypeError。
      return true;
    }
  }

  /// 查询主窗口是否已在前台。插件缺失（widget 测试）或平台调用失败时保守返回
  /// false，让 [bringPendingLookupToFront] 退回到「照常唤前台」行为，
  /// 不因一次瞬态查询失败而漏掉真正需要的唤起。
  Future<bool> _isWindowFocused() async {
    try {
      return await windowManager.isFocused();
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      // window_manager.isFocused() does `return await invokeMethod(...)` typed
      // as Future<bool>; a host/channel that yields null (e.g. an incomplete
      // mock or a misbehaving platform impl) makes that implicit bool cast throw
      // a TypeError. Per this method's contract, any inability to determine the
      // focus state conservatively returns false so bringPendingLookupToFront
      // falls back to the "bring to front as usual" path instead of letting the
      // error escape the unawaited call into the global zone.
      return false;
    }
  }
}
