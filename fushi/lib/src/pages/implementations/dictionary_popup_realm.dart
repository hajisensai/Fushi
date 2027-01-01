import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 查词弹窗栈 controller（`DictionaryPopupController`）眼里的「一层弹窗 WebView」：
/// 只有弹窗动作（键盘 / 手柄 / 鼠标 / 滚轮经分派计划落到弹窗上）要用的几个窄能力。
///
/// 依赖方向：controller 是纯逻辑对象，只持 `GlobalKey<DictionaryPopupRealmState>`，
/// 不 import 具体 WebView（`dictionary_popup_webview.dart` 读 AppModel、在大 import
/// 环里）；具体的 `DictionaryPopupWebViewState` 继承本类实现这些方法。宿主要用
/// WebView 的其余能力时经 `dictionary_popup_webview.dart` 里的 `webViewState`
/// 扩展把键窄化回具体类型。本文件是叶子：只依赖 Flutter 与 riverpod，不得 import `package:fushi`
/// （守卫 `test/build/import_cycle_guard_test.dart`）。
abstract class DictionaryPopupRealmState<W extends ConsumerStatefulWidget>
    extends ConsumerState<W> {
  @override
  void initState() {
    super.initState();
    final Key? key = widget.key;
    if (key is GlobalKey<DictionaryPopupRealmState>) _mountedRealms[key] = this;
  }

  @override
  void dispose() {
    final Key? key = widget.key;
    // 同一把键换了 widget 类型时，新页面先登记、旧页面后销毁：只撤自己的。
    if (key is GlobalKey<DictionaryPopupRealmState> &&
        identical(_mountedRealms[key], this)) {
      _mountedRealms[key] = null;
    }
    super.dispose();
  }

  /// 词条焦点前后移；返回 JS 侧状态串（`'blocked'` 表示未移动）。
  Future<String> focusEntryMove(bool forward);

  /// 对首个可见词条制卡。
  Future<void> mineFirstVisibleEntry();

  /// 播放首个可见词条的音频。
  Future<void> playFirstVisibleAudio();

  /// 弹窗正文按逻辑像素滚动 [dy]。
  Future<void> scrollContentBy(double dy);

  /// 经 popup.js 统一执行体 `fushiPopupRunAction` 执行一个弹窗动作（`next` / `prev` /
  /// `mine` / `audio` / `toc` / `find` / `dictprev` / `dictnext` / `top` / `bottom`，Dart 侧登记源 `popupScopeJsActionIds`）；返回是否
  /// 真的执行了。目录菜单 / 搜索条开着时上 / 下一个词条改走菜单移动 / 跳命中，就靠这一处。
  Future<bool> runPopupAction(String actionId);

  /// 页面里还有点了制卡、内容没送出来的请求时非 null，送完时完成。这期间拆掉这一层，
  /// 那张卡就没了（`DictionaryPopupController` 停驻到它完成）。
  Future<void>? get undeliveredMines => null;

  /// 开 / 关总目录。
  void toggleTableOfContents();

  /// 打开内容内搜索，并把键盘焦点交进弹窗（搜索框在网页里）。
  Future<void> openFind();
}

/// 挂着的页面，由页面自己在 [State.initState] / [State.dispose] 登记与撤销。
final Expando<DictionaryPopupRealmState> _mountedRealms =
    Expando<DictionaryPopupRealmState>('mounted popup realms');

/// 键背后此刻挂着的页面；没有则为 null。弹窗栈 controller 只从这里取页面，不走
/// [GlobalKey.currentState]：那个要先有 `WidgetsBinding`，纯逻辑对象就离不开 widget 树了。
extension DictionaryPopupMountedRealm on GlobalKey<DictionaryPopupRealmState> {
  DictionaryPopupRealmState? get mountedRealm => _mountedRealms[this];
}
