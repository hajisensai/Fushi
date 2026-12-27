import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show PopupHeaderButton;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;

/// 弹窗内原地跳转历史的接线。宿主只在本层**发生过**原地跳转
/// （[DictionaryPopupEntry.hasNavigationHistory]）时传入。「后退」画在词头左边、只在能后退时
/// 出现；「前进」收在「⋯」里、只在能前进时出现。
class DictionaryPopupHistoryNav {
  const DictionaryPopupHistoryNav({
    required this.canGoBack,
    required this.canGoForward,
    required this.onBack,
    required this.onForward,
  });

  final bool canGoBack;
  final bool canGoForward;
  final VoidCallback onBack;
  final VoidCallback onForward;
}

/// 宿主动作的图标：[jsName] 是 popup.js 图标表里的名字（各设计系统各有一份字形），[icon] 给
/// 没有网页词头时的 Flutter 兜底条用。
enum DictionaryPopupHostGlyph {
  sentenceFavorite('sentFav', FushiIcons.bookmark),
  sentenceFavorited('sentFaved', FushiIcons.bookmark, filled: true),
  replay('replay', FushiIcons.replay),
  play('play', FushiIcons.play),
  pause('pause', FushiIcons.pause),
  playFrom('playFrom', FushiIcons.playCircle),
  miningTarget('deck', FushiIcons.ankiCard);

  const DictionaryPopupHostGlyph(
    this.jsName,
    this._symbol, {
    this.filled = false,
  });

  final String jsName;
  final IconData _symbol;
  final bool filled;

  IconData get icon => FushiIcons.resolve(_symbol, filled: filled);
}

/// 宿主放进词头行 / 「⋯」的一个动作。摆在哪一档由用户的按钮排布定，宿主只声明有什么、此刻
/// 什么状态、点了做什么；宿主做不到的动作就不声明，弹窗里也就没有这颗按钮。
class DictionaryPopupHostAction {
  const DictionaryPopupHostAction({
    required this.slot,
    required this.glyph,
    required this.label,
    required this.onTap,
    this.active = false,
    this.enabled = true,
  });

  final PopupHeaderButton slot;
  final DictionaryPopupHostGlyph glyph;
  final String label;

  /// 处在「已开」状态（如当前句已收藏）。
  final bool active;

  /// 此刻能不能点；不能点的画成灰的，位置不变。
  final bool enabled;

  final VoidCallback onTap;

  Map<String, Object?> toJson() => <String, Object?>{
    'slot': slot.wire,
    'icon': glyph.jsName,
    'label': label,
    if (active) 'active': true,
    'enabled': enabled,
  };
}

/// 宿主交给弹窗顶上那一行的全部控件：关闭、返回 / 历史、弹窗设置与宿主动作。
///
/// 有网页词条头时由它画（popup.js `fushiSetHostChrome`），没有时由
/// [DictionaryPopupFallbackBar] 画——两处读的是同一份声明。
class PopupChromeBridge {
  const PopupChromeBridge({
    required this.onClose,
    required this.onBack,
    required this.history,
    required this.onOpenSettings,
    required this.actionsOf,
    required this.actionsListenable,
    required this.miningTargetSwitch,
  });

  final VoidCallback? onClose;

  /// 关掉这一层回到父层；历史里还有能退的页时先退历史（[goBack]）。
  final VoidCallback? onBack;
  final DictionaryPopupHistoryNav? history;

  /// 打开查词弹窗的设置页；宿主到不了设置页时为 null，菜单里不画那一行。
  final VoidCallback? onOpenSettings;

  /// 此刻的宿主动作；[actionsListenable] 通知后重新取。
  final List<DictionaryPopupHostAction> Function()? actionsOf;
  final Listenable? actionsListenable;

  /// 给不给「切换牌组」（菜单由弹窗自己弹，见 `DictionaryPopupWebViewState`）。
  final bool miningTargetSwitch;

  List<DictionaryPopupHostAction> get actions =>
      actionsOf?.call() ?? const <DictionaryPopupHostAction>[];

  bool get canGoBack => (history?.canGoBack ?? false) || onBack != null;
  bool get canGoForward => history?.canGoForward ?? false;

  /// 一样都给不出：不画、也不接桥。
  bool get isEmpty =>
      onClose == null &&
      onBack == null &&
      history == null &&
      onOpenSettings == null &&
      actionsOf == null &&
      !miningTargetSwitch;

  void goBack() {
    final DictionaryPopupHistoryNav? nav = history;
    if (nav != null && nav.canGoBack) {
      nav.onBack();
    } else {
      onBack?.call();
    }
  }

  /// `fushiSetHostChrome` 的实参；[extra] 是弹窗自己补的动作（切换牌组）。
  Map<String, Object?> toJson({
    List<DictionaryPopupHostAction> extra = const <DictionaryPopupHostAction>[],
  }) => <String, Object?>{
    'close': onClose != null,
    'back': canGoBack,
    'forward': canGoForward,
    'settings': onOpenSettings != null,
    'actions': <Map<String, Object?>>[
      for (final DictionaryPopupHostAction action in actions) action.toJson(),
      for (final DictionaryPopupHostAction action in extra) action.toJson(),
    ],
  };

  /// 执行网页回传的动作名（popup.js `popupHostAction`）。认不出 / 此刻不可用返回 false。
  bool run(
    String name, {
    List<DictionaryPopupHostAction> extra = const <DictionaryPopupHostAction>[],
  }) {
    switch (name) {
      case 'close' when onClose != null:
        onClose!();
        return true;
      case 'back' when canGoBack:
        goBack();
        return true;
      case 'forward' when canGoForward:
        history!.onForward();
        return true;
      case 'settings' when onOpenSettings != null:
        onOpenSettings!();
        return true;
    }
    for (final DictionaryPopupHostAction action in <DictionaryPopupHostAction>[
      ...actions,
      ...extra,
    ]) {
      if (action.slot.wire != name) continue;
      if (action.enabled) action.onTap();
      return action.enabled;
    }
    return false;
  }
}

/// 弹窗界面元素随正文一起缩放的系数。与正文 CSS zoom 同一个公式
/// （`DictionaryPopupWebViewState.popupContentZoom`：界面大小 × 词典字号/16），夹到
/// [0.8, 1.5]。弹窗处在界面缩放中和器之下（净缩放 1），界面大小只能由这里乘进来。
/// 反馈 2jGkpD-iD6：[appUiScale] 传的是弹窗生效缩放 `PopupDictionaryEntry.popupUiScale`（界面大小 ×
/// 弹窗缩放系数），与正文 zoom 同源。
double dictionaryPopupTopBarScale({
  required double appUiScale,
  required double dictionaryFontSize,
}) {
  final double raw = appUiScale * dictionaryFontSize / 16.0;
  if (!raw.isFinite || raw <= 0) return 1.0;
  return raw.clamp(0.8, 1.5).toDouble();
}

/// 词头行的高度（未乘缩放），与 popup.css 的 `--fushi-head-height` 一致。
const double kDictionaryPopupHeadHeight = 48;

/// 没有网页词条头的状态（搜索中 / 查无结果 / 轻量排版引擎）顶上的一条：返回、宿主动作、关闭。
/// 有词条时这些控件都在网页的词头行里，本条不出现。
class DictionaryPopupFallbackBar extends StatelessWidget {
  const DictionaryPopupFallbackBar({
    required this.chrome,
    required this.mobile,
    this.scale = 1,
    this.onZoom,
    super.key,
  });

  final PopupChromeBridge chrome;

  /// 触屏命中区 44，桌面 36。
  final bool mobile;

  /// 随正文一起缩放（[dictionaryPopupTopBarScale]），与网页词头行同高。
  final double scale;

  /// 调正文字号；只有画着正文却没有网页词头的轻量排版引擎给。
  final void Function({required bool zoomIn})? onZoom;

  static const double _iconSize = 20;

  @override
  Widget build(BuildContext context) {
    final Listenable? listenable = chrome.actionsListenable;
    return SizedBox(
      height: kDictionaryPopupHeadHeight * scale,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) =>
            FittedBox(
              fit: BoxFit.fitWidth,
              child: SizedBox(
                width: constraints.maxWidth / scale,
                height: kDictionaryPopupHeadHeight,
                child: listenable == null
                    ? _buildRow(context)
                    : ListenableBuilder(
                        listenable: listenable,
                        builder: (BuildContext context, _) =>
                            _buildRow(context),
                      ),
              ),
            ),
      ),
    );
  }

  Widget _button({
    required String name,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool enabled = true,
    bool selected = false,
  }) {
    final double extent = mobile ? 44 : 36;
    return FushiIconButton(
      key: ValueKey<String>('popup-fallback-$name'),
      icon: icon,
      size: _iconSize,
      tooltip: label,
      constraints: BoxConstraints.tightFor(width: extent, height: extent),
      padding: EdgeInsets.zero,
      enabled: enabled,
      selected: selected ? true : null,
      onTap: onTap,
    );
  }

  String _zoomLabel(String label) =>
      mobile ? label : '$label\n${t.dictionary_font_size_zoom_hint}';

  Widget _buildRow(BuildContext context) {
    final void Function({required bool zoomIn})? zoom = onZoom;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: <Widget>[
          if (chrome.canGoBack)
            _button(
              name: 'back',
              icon: FushiIcons.back,
              label: t.popup_history_back,
              onTap: chrome.goBack,
            ),
          if (chrome.canGoForward)
            _button(
              name: 'forward',
              icon: FushiIcons.forward,
              label: t.popup_history_forward,
              onTap: chrome.history!.onForward,
            ),
          Expanded(
            // 窄弹窗放不下时横向滚动，返回与关闭始终在两端。
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: HorizontalDragScrollable(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (zoom != null) ...<Widget>[
                        _button(
                          name: 'zoom-out',
                          icon: FushiIcons.textDecrease,
                          label: _zoomLabel(t.popup_font_size_decrease),
                          onTap: () => zoom(zoomIn: false),
                        ),
                        _button(
                          name: 'zoom-in',
                          icon: FushiIcons.textIncrease,
                          label: _zoomLabel(t.popup_font_size_increase),
                          onTap: () => zoom(zoomIn: true),
                        ),
                      ],
                      for (final DictionaryPopupHostAction action
                          in chrome.actions)
                        _button(
                          name: action.slot.wire,
                          icon: action.glyph.icon,
                          label: action.label,
                          enabled: action.enabled,
                          selected: action.active,
                          onTap: action.onTap,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (chrome.onClose != null)
            _button(
              name: 'close',
              icon: FushiIcons.close,
              label: t.dialog_close,
              onTap: chrome.onClose!,
            ),
        ],
      ),
    );
  }
}
