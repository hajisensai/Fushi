import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart' show MaterialApp;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/models/app_model.dart' show AppModel, appProvider;
import 'package:fushi/src/utils/components/settings_shared.dart'
    show FushiAdjustableSegmented;

/// 打开实验「键盘/手柄焦点导航」总开关，并等树按新开关重建。
///
/// **BUG-1106（本文件所有 Tab 遍历 API 的前置条件）**：开关关闭（默认）时
/// `wrapWithGlobalNavigation` 把裸 Tab / Shift+Tab 中和成 `DoNothingIntent`，
/// 停掉 `WidgetsApp` 内建的焦点遍历——这是用户裁定的正确产品默认（TODO-112）。
/// 集成测试每次跑在全新 GUID 隔离根上（`tool/run_windows_itest.ps1`），偏好恒为
/// 默认值，于是 [FocusDriver.reachAll] / [FocusDriver.focusUntil] /
/// [FocusDriver.focusWidget] 的合成 Tab 一步都走不动，表现为「reached 1 targets」
/// 而不是几十个。
///
/// 所以：**任何 `app.main()` 起真 app 又靠 Tab 遍历的用例，第一次遍历前必须调这里**。
/// 源码扫描守卫 `test/tools/itest_focus_navigation_prerequisite_guard_test.dart`
/// 把这条契约钉死。
Future<AppModel> enableFocusNavigation(WidgetTester tester) async {
  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp).first),
  );
  final AppModel appModel = container.read(appProvider);
  // 偏好落 Drift，初始化没完成时写入会丢；与 readyAppModel 同一等待范式。
  for (int i = 0; i < 120 && !appModel.isInitialised; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  await appModel.prefsRepo.setExperimentalFocusNavigationEnabled(true);
  // 开关翻转后 shortcuts 层重建，等几帧再取焦点目标（有界 pump，禁 pumpAndSettle）。
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  return appModel;
}

/// 用真实焦点系统驱动 UI，只发 in-engine 合成按键（绝不 tester.tap 坐标点击）。
///
/// `sendKeyEvent` 是驱动 Flutter 焦点的唯一可靠方式（见
/// integration_test/gamepad_navigation_test.dart），且不要求 OS 窗口真获得焦点
/// —— 这是桌面离屏/后台运行能成立的根因。
class FocusDriver {
  FocusDriver(this.tester);

  final WidgetTester tester;

  /// 有界 pump：live UI 可能有永不 settle 的动画，禁止 pumpAndSettle。
  static const Duration _settle = Duration(milliseconds: 250);

  FocusNode? get focused => FocusManager.instance.primaryFocus;

  Future<void> _key(LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump(_settle);
  }

  /// 用 Tab 遍历当前页，返回去重后的可达焦点序列（回到起点即停）。
  Future<List<FocusNode>> reachAll({int maxSteps = 80}) async {
    final List<FocusNode> order = <FocusNode>[];
    final Set<FocusNode> seen = <FocusNode>{};
    final FocusNode? start = focused;
    if (start != null) {
      order.add(start);
      seen.add(start);
    }
    for (int i = 0; i < maxSteps; i++) {
      await _key(LogicalKeyboardKey.tab);
      final FocusNode? f = focused;
      if (f == null) continue;
      if (seen.contains(f)) {
        if (order.isNotEmpty && f == order.first) break; // 转回起点 = 遍历完
        continue;
      }
      seen.add(f);
      order.add(f);
    }
    return order;
  }

  /// 反复发 [key] 直到 [reached] 为真或步数耗尽。
  Future<bool> focusUntil(
    bool Function() reached, {
    int maxSteps = 80,
    LogicalKeyboardKey key = LogicalKeyboardKey.tab,
  }) async {
    if (reached()) return true;
    for (int i = 0; i < maxSteps; i++) {
      final FocusNode? before = focused;
      await _key(key);
      if (reached()) return true;
      // macOS 平台事实：文本框聚焦时 Flutter 自带的 _macDisablingTextShortcuts
      // 把 Tab / Shift+Tab 映射为 DoNothingAndStopPropagationTextIntent（对齐
      // 原生 mac 文本框「Tab 不离开输入框」），Tab 遍历会在任何 autofocus /
      // enterText 留焦的输入框上原地卡死。检测到「按了 Tab 焦点没动且焦点在
      // EditableText 内」时用 nextFocus() 按遍历序推进（= 未被吞掉的 Tab 的
      // 语义；纯焦点状态操作，非坐标点击。不能用 unfocus——那会把遍历重置回
      // scope 起点，若首个 tab stop 恰是该输入框就永远乒乓）。
      if (key == LogicalKeyboardKey.tab &&
          defaultTargetPlatform == TargetPlatform.macOS &&
          identical(focused, before) &&
          _insideEditableText(focused)) {
        focused?.nextFocus();
        await tester.pump(_settle);
        if (reached()) return true;
      }
      // macOS native platform views (notably WKWebView) can release their OS
      // focus without restoring a concrete Flutter node. The framework then
      // exposes only the route's FocusScope as primaryFocus, and a synthetic
      // Tab has no leaf from which to resume traversal. Advance that scope by
      // the same semantic next-focus operation so the first real control is
      // reachable again; _focusOwns deliberately never treats the scope itself
      // as success.
      if (key == LogicalKeyboardKey.tab &&
          defaultTargetPlatform == TargetPlatform.macOS &&
          identical(focused, before) &&
          focused is FocusScopeNode) {
        focused?.nextFocus();
        await tester.pump(_settle);
        if (reached()) return true;
      }
    }
    // 步数耗尽：把当前焦点落点打出来，避免「不可达」失败只剩一个 false。
    final FocusNode? f = focused;
    debugPrint(
      '[FocusDriver] focusUntil exhausted $maxSteps steps; '
      'primaryFocus=${f?.debugLabel ?? f?.context?.widget.runtimeType} '
      'scope=${f?.nearestScope?.debugLabel}',
    );
    return false;
  }

  /// 把焦点移到 [target] 子树内（不可达 = 真 bug）。
  Future<bool> focusWidget(Finder target, {int maxSteps = 80}) {
    return focusUntil(() => _focusOwns(target), maxSteps: maxSteps);
  }

  /// 用 Shift+Tab 往回走到 [target] 子树内。
  Future<bool> focusBackTo(Finder target, {int maxSteps = 80}) async {
    for (int i = 0; i < maxSteps; i++) {
      if (_focusOwns(target)) return true;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump(_settle);
    }
    return _focusOwns(target);
  }

  /// Requests a concrete [Focus] node attached to [target].
  ///
  /// This is a fallback for custom app focus targets whose owning node may be
  /// registered after the widget appears. It still keeps the interaction rooted
  /// in focus, without coordinate taps.
  Future<bool> requestFocusInside(
    Finder target, {
    String? debugLabelContains,
  }) async {
    if (target.evaluate().isEmpty) return false;
    final Finder focusFinder = find.descendant(
      of: target,
      matching: find.byType(Focus),
    );
    for (final Element element in focusFinder.evaluate()) {
      final Widget widget = element.widget;
      if (widget is! Focus) continue;
      final FocusNode? node = widget.focusNode;
      if (node == null) continue;
      final String label = node.debugLabel ?? '';
      if (debugLabelContains != null && !label.contains(debugLabelContains)) {
        continue;
      }
      if (await _requestFocusNode(node)) return true;
    }
    for (final Element targetElement in target.evaluate()) {
      bool found = false;
      targetElement.visitAncestorElements((Element ancestor) {
        final Widget widget = ancestor.widget;
        if (widget is! Focus) return true;
        final FocusNode? node = widget.focusNode;
        if (node == null) return true;
        final String label = node.debugLabel ?? '';
        if (debugLabelContains != null && !label.contains(debugLabelContains)) {
          return true;
        }
        node.requestFocus();
        found = true;
        return false;
      });
      if (found) {
        await tester.pump(_settle);
        final String? label = focused?.debugLabel;
        if (debugLabelContains == null ||
            (label?.contains(debugLabelContains) ?? false)) {
          return true;
        }
      }
    }
    return false;
  }

  Future<bool> _requestFocusNode(FocusNode node) async {
    node.requestFocus();
    await tester.pump(_settle);
    return focused == node;
  }

  /// [node] 是否落在某个 [EditableText] 子树内（文本输入焦点）。
  bool _insideEditableText(FocusNode? node) {
    final BuildContext? ctx = node?.context;
    if (ctx == null) return false;
    bool found = false;
    ctx.visitAncestorElements((Element el) {
      if (el.widget is EditableText) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  bool _focusOwns(Finder target) {
    final FocusNode? f = focused;
    if (f == null) return false;
    // 焦点 scope 是容器，不代表任何具体控件被聚焦（例如路由根 ModalScope）。
    // 只有真正落在可聚焦控件上的普通 FocusNode 才算「拥有」某个 target —— 否则
    // scope 是所有 target 的共同祖先，反向子树判定会对全部 target 误报为命中。
    if (f is FocusScopeNode) return false;
    // skipTraversal 节点是键事件 sink / chrome（如 HomePage 包住整页的
    // _keyboardFocusNode），Tab 遍历永远到不了它，它拿着焦点也不代表任何具体
    // 控件被聚焦。不排除的话，autofocus 的整页 sink 会让 focusWidget 对页内
    // 一切 target 立即误报命中（iOS smoke 失败排查中实锤的假阳性来源）。
    if (f.skipTraversal) return false;
    final BuildContext? ctx = f.context;
    if (ctx == null) return false;
    // `.at(i)` / `.first` 型索引 finder 是惰性求值的：页面切换后底层匹配数变少，
    // evaluate 会直接抛 RangeError（Iterable.elementAt 越界）。对 _focusOwns 而言
    // 「越界」和「空匹配」语义相同——当前树里根本没有这个 target——按不匹配返回
    // false（让 focusUntil 继续走 / 耗尽后由调用方的 expect 给出清晰失败理由），
    // 而不是让越界异常直接炸掉整个测试。
    final List<Element> targetElements;
    try {
      targetElements = target.evaluate().toList();
    } on RangeError {
      return false;
    }
    if (targetElements.isEmpty) return false;
    final Element targetEl = targetElements.first;
    if (ctx == targetEl) return true;
    // 正向：焦点 owner 在 target 子树内（target 是可聚焦祖先，焦点落在其内部，
    // 例如 target=TextButton、焦点是它内层的 Focus）。
    bool focusInsideTarget = false;
    ctx.visitAncestorElements((Element el) {
      if (el == targetEl) {
        focusInsideTarget = true;
        return false;
      }
      return true;
    });
    if (focusInsideTarget) return true;
    // 反向：target 在焦点 owner 子树内（焦点挂在可聚焦祖先如 TextButton 的
    // Focus 上，而 target 是更里层的 Text）。此处 scope 已被上面排除，不会误报。
    bool targetInsideFocus = false;
    targetEl.visitAncestorElements((Element el) {
      if (el == ctx) {
        targetInsideFocus = true;
        return false;
      }
      return true;
    });
    return targetInsideFocus;
  }

  /// 激活当前焦点控件（Switch/按钮）。确认键统一用 Enter——App 已把裸空格中和为
  /// DoNothingIntent（焦点确认不走空格，见 global_navigation.dart），手柄 A 同义。
  Future<void> activate() => _key(LogicalKeyboardKey.enter);

  /// Invoke the standard Flutter activation intent for the current focus.
  ///
  /// Use this when a platform test runner cannot synthesize the desired
  /// physical confirm key, but the app has already moved focus to the target
  /// through [focusWidget].
  Future<bool> activateIntent() async {
    final BuildContext? ctx = focused?.context;
    if (ctx == null) return false;
    const ActivateIntent intent = ActivateIntent();
    final Action<ActivateIntent>? action = Actions.maybeFind<ActivateIntent>(
      ctx,
      intent: intent,
    );
    if (action == null || !action.isEnabled(intent)) return false;
    Actions.invoke<ActivateIntent>(ctx, intent);
    await tester.pump(_settle);
    return true;
  }

  /// 对当前焦点控件用方向键加/减 N 步（Slider/Stepper/Segmented）。
  Future<void> adjust({
    required int steps,
    LogicalKeyboardKey up = LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey down = LogicalKeyboardKey.arrowLeft,
  }) async {
    final LogicalKeyboardKey key = steps >= 0 ? up : down;
    for (int i = 0; i < steps.abs(); i++) {
      await _key(key);
    }
  }

  /// 在 [control] 子树里那枚「整排一个焦点停靠点」的分段（`FushiAdjustableSegmented`：
  /// 页头大标题、右上页签分段、库页分区条）上，用左右方向键切到 [value] 那一段。
  ///
  /// 只读公共外壳的 values / selected，不认里面画的是 [Tab]、大字标题还是实色分段。
  Future<bool> selectSegment(
    Finder control,
    Object value, {
    int maxSettleFrames = 8,
  }) async {
    final Finder segmented = find.descendant(
      of: control,
      matching: find.byWidgetPredicate(
        (Widget w) => w is FushiAdjustableSegmented,
      ),
      matchRoot: true,
    );
    FushiAdjustableSegmented<Object> current() =>
        tester.widget<FushiAdjustableSegmented<Object>>(segmented);
    final int target = current().values.indexOf(value);
    if (target < 0) return false;
    // 页头在 Tab 序里排在内容前面，而内容可能是不断续页的信息流：往后走永远绕不回来，
    // 所以先往后试几步，再用 Shift+Tab 往回走（真实键盘用户的同一条路）。
    if (!await focusUntil(() => _focusOwns(segmented), maxSteps: 4) &&
        !await focusBackTo(segmented)) {
      return false;
    }
    await adjust(steps: target - current().values.indexOf(current().selected));
    for (int i = 0; i < maxSettleFrames; i++) {
      if (current().selected == value) return true;
      await tester.pump(_settle);
    }
    return current().selected == value;
  }

  /// 全局返回一层。
  ///
  /// 桌面与 iOS 走 Escape：flutter_test 的 macOS / iOS physical key map 里都
  /// 没有 gameButtonB（simulateKeyDownEvent 直接断言崩溃，iOS 实锤于
  /// feature_flows），而 Escape 退层级是真实生产路径——global_navigation.dart
  /// 的 _handleGlobalEscape 在所有平台无条件挂载（iPad/iPhone 外接键盘同一
  /// 惯例），iOS key map 里有 escape（keyboard_maps.g.dart kIosToPhysicalKey
  /// 0x29）。Android/手柄环境保持 gameButtonB 的手柄返回路径（Android key map
  /// 含 KEYCODE_BUTTON_B=305）。
  Future<void> back() {
    switch (defaultTargetPlatform) {
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
      case TargetPlatform.linux:
      case TargetPlatform.iOS:
        return _key(LogicalKeyboardKey.escape);
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
        return _key(LogicalKeyboardKey.gameButtonB);
    }
  }
}
