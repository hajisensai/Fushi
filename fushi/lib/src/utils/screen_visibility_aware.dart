import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 「本页此刻真在屏幕上吗」：祖先 [TickerMode] 的通知器。
///
/// 框架在两种情况下把它关掉，正好是「本页不在用户眼前」的全部情形：
/// - 所在路由被一个不透明路由完全盖住（[Overlay] 给被盖住的条目挂
///   `TickerMode(enabled: false)`；对话框 / 弹层不算，底下的页面还看得见）；
/// - 保活 tab 没被选中（`HomePage` 用 `Offstage` + `TickerMode` 藏未选中的 tab）。
///
/// 看不见的页面照常收得到数据信号，那时重查 + 整页重建用户一帧都看不到，却实打实占着
/// UI isolate（BUG-4895）：只记脏，[onScreenVisibilityChanged] 报看得见了再补。
///
/// 走 [TickerMode.getValuesNotifier] 而不是 `TickerMode.of`：后者建立依赖，每次开关都让
/// 整页重建一遍；这里只要信号。
mixin ScreenVisibilityAware<T extends StatefulWidget>
    on State<T>, StateResourceScope<T> {
  ValueListenable<TickerModeData>? _tickerMode;
  bool _onScreen = true;

  /// 本页此刻在不在屏幕上。
  @protected
  bool get isOnScreen => _onScreen;

  /// [isOnScreen] 变了（初值当 true：挂上时就看不见也会报一次 false）。可能在祖先构建期内
  /// 同步调用，里面不能直接 setState。
  @protected
  void onScreenVisibilityChanged({required bool visible});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachTickerMode();
  }

  @override
  void activate() {
    super.activate();
    // 被挪到树上别处：祖先 TickerMode 可能换了一个。
    _attachTickerMode();
  }

  @override
  void dispose() {
    _tickerMode = null;
    super.dispose();
  }

  void _attachTickerMode() {
    final ValueListenable<TickerModeData> notifier =
        TickerMode.getValuesNotifier(context);
    if (identical(notifier, _tickerMode)) return;
    _tickerMode = notifier;
    listenTo(notifier, _onTickerModeChanged, slot: #tickerMode);
    _onTickerModeChanged();
  }

  void _onTickerModeChanged() {
    final bool visible = _tickerMode?.value.enabled ?? true;
    if (visible == _onScreen) return;
    _onScreen = visible;
    onScreenVisibilityChanged(visible: visible);
  }
}
