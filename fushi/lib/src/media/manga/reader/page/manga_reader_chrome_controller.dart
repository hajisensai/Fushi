/// 漫画阅读页界面（chrome）的显隐状态（L4 拆漫画页 State 第 6 批）。
///
/// 原先是 `_MangaFushiPageState` 的 `_chromeVisible` / `_chromeFloating` 两个字段、
/// 一台 [ReaderChromeController] 和 `_toggleMangaChrome` / `_applyMangaImmersiveMode`
/// / `_toggleFloatingChrome` / `_onReaderScrollHide` / `_chromeTopInset` /
/// `_chromeBottomInset`。页面监听本对象、变了就重建；界面件本身由
/// `MangaReaderChromeLayer` 画。
library;

import 'dart:io';

import 'package:flutter/services.dart'
    show SystemChrome, SystemUiMode, SystemUiOverlay;
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart'
    show
        MangaScrollHideEffect,
        mangaChromeBarPainted,
        mangaChromeBottomInset,
        mangaChromeTopInset,
        mangaScrollHideEffect;
import 'package:fushi/src/reader/reader_chrome_controller.dart';
import 'package:material_ui/material_ui.dart';

/// 界面可见性（持久显隐 + 悬浮态唤出）与顶栏形态的唯一持有者。
class MangaReaderChromeController extends ChangeNotifier {
  MangaReaderChromeController() {
    _transient.addListener(notifyListeners);
  }

  /// BUG-1888：界面（顶栏 + 左上返回键）是否可见。隐藏态下右上角仍留一个半透明
  /// 「显示界面」按钮——漫画正文是原生 WebView，空白点击手势全在注入的 JS 里且
  /// 已被翻页占用，没有这个按钮的话触屏设备再没有第二条通道能把界面唤回来。
  bool _visible = true;

  /// 顶栏形态偏好快照（打开书时读一次，见 `AppModel.mangaChromeFloating`）：
  /// true = 悬浮（不占布局、默认收起、点页面中央 / 顶边悬停唤出、自动收起）；
  /// false = 固定（常驻、占 `kMangaChromeBarHeight`，正文 WebView 让位）。
  bool _floating = true;

  /// 悬浮态的唤出 / 自动收起状态机（与 EPUB 阅读器共用同一台控制器）。固定态下
  /// 它的 `transientVisible` 无意义，顶栏只看 [_visible]。
  final ReaderChromeController _transient = ReaderChromeController();

  /// 界面是否可见（M 键 / 隐藏界面按钮切换的持久状态）。
  bool get visible => _visible;

  /// 顶栏是否悬浮形态。
  bool get floating => _floating;

  /// 换上开书时解析出的顶栏形态。
  set floating(bool value) {
    if (value == _floating) return;
    _floating = value;
    notifyListeners();
  }

  /// 动作组是否有意义：没有正文（加载失败 / 本章未下载）或界面隐藏时只剩返回键。
  bool actionsEnabled({required bool contentReady}) => contentReady && _visible;

  /// 这一帧顶栏 / 底栏画不画（[mangaChromeBarPainted]）。
  bool barPainted({required bool contentReady}) => mangaChromeBarPainted(
    floating: _floating,
    chromeVisible: _visible,
    transientVisible: _transient.transientVisible,
    contentReady: actionsEnabled(contentReady: contentReady),
  );

  /// 固定态下正文 WebView 顶部让出的高度（0 = 全出血）。所有 JS→Flutter 的
  /// 视口坐标（查词选区 / 右键菜单锚点）都加这个偏移；顶栏自己按同一个
  /// `MediaQuery.padding.top` 画，两边同源。
  double topInset(BuildContext context) => mangaChromeTopInset(
    floating: _floating,
    chromeVisible: _visible,
    statusBarInset: MediaQuery.paddingOf(context).top,
  );

  /// 固定态下正文 WebView 底部让出的高度（0 = 全出血）。与 [topInset] 同源同构。
  /// 只有一页的书没有滑块，但底部悬浮工具栏照画，让位量不变（滑块那一行留空，
  /// 工具栏不跳位）。
  double bottomInset(BuildContext context, {required bool contentReady}) =>
      mangaChromeBottomInset(
        floating: _floating,
        chromeVisible: _visible,
        contentReady: contentReady,
        gestureInset: MediaQuery.paddingOf(context).bottom,
      );

  /// BUG-1888：切换界面可见性（隐藏界面按钮 / 唤回按钮 / 快捷键同一执行体）。
  /// 移动端联动系统栏——隐藏界面即进入沉浸式全屏；桌面的窗口级全屏走全局 F11
  /// （`ShortcutAction.globalToggleFullscreen`），与本页无关，两者可叠加使用。
  void toggleVisible() {
    _visible = !_visible;
    notifyListeners();
    _applyMangaImmersiveMode();
  }

  /// 移动端系统栏跟随界面可见性：隐藏 → immersiveSticky（连状态栏/导航栏一起
  /// 收掉，边缘滑动可临时唤出）；显示 → 回到 edgeToEdge，与 `AppModel.openMedia`
  /// 打开媒体后的常规形态一致。桌面无系统栏概念，直接返回。
  void _applyMangaImmersiveMode() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    SystemChrome.setEnabledSystemUIMode(
      _visible ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
      overlays: _visible ? SystemUiOverlay.values : const <SystemUiOverlay>[],
    );
  }

  /// 悬浮态：正文中央空白点击在「唤出」与「收起」间切换（EPUB 阅读器同款，用户
  /// 2026-09-14 拍板的统一口径：**点击是唯一的开关**，鼠标移动不唤出、唤出后也不
  /// 自动收起，移动端单击同为开 / 关）。固定态 / 界面已隐藏（M 键）时仍是 no-op。
  void toggleFloatingChrome() {
    if (!_floating || !_visible) return;
    if (_transient.transientVisible) {
      _transient.hideTransient();
    } else {
      _transient.showTransient();
    }
  }

  /// 「滚动收起界面」（JS `onMangaReaderHide`）：落点见 [mangaScrollHideEffect]——
  /// 悬浮态只收临时底栏，不碰 M 键的持久隐藏（反馈 Yh8ukM6J_i）。
  void onReaderScrollHide(bool hide) {
    switch (mangaScrollHideEffect(
      floating: _floating,
      chromeVisible: _visible,
      hide: hide,
    )) {
      case MangaScrollHideEffect.none:
        return;
      case MangaScrollHideEffect.hideTransient:
        _transient.hideTransient();
      case MangaScrollHideEffect.togglePersistent:
        toggleVisible();
    }
  }

  @override
  void dispose() {
    _transient
      ..removeListener(notifyListeners)
      ..dispose();
    super.dispose();
  }
}
