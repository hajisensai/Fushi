import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_tab.dart';

/// 单独 pump 一个顶层 tab 页（`BaseModuleTabPageState` 子类，如 `HomeVideoPage`）时，
/// 把共享的 [homeShellTabNotifier] 切到它的 [tab]，本用例结束还原。
///
/// 这些页按 `isShownToUser` 决定后台到达的数据变更是立即落还是攒到露出来再落
/// （BUG-4895：被盖住时不在 UI isolate 上白算）：`shellTab` 非 null 时要求本 tab 是
/// 当前 shell tab。[homeShellTabNotifier] 默认是 [HomeTab.home]——不切过去，被测页
/// 在测试里永远「不在眼前」，首帧之后的库写入一条都不上墙。产品里这些页只挂在
/// 自己的 tab 下，所以这是夹具要补的前提，不是产品行为。
///
/// 在 `setUp` 或用例体里、pump 页面之前调用。
void showShellTabForTest(HomeTab tab) {
  final HomeTab before = homeShellTabNotifier.value;
  homeShellTabNotifier.value = tab;
  addTearDown(() => homeShellTabNotifier.value = before);
}
