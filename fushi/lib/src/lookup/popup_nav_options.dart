/// 弹窗跳转条（上 / 下一本词典、词条，到顶 / 到底）的选项。应用内弹窗由 Flutter 画在卡片外侧
/// （`lookup/popup_jump/`），没有外侧可用的地方由网页自己画（tools/popup/src/95-jump-bar.js）。
library;

import 'package:fushi_core/fushi_core.dart' show PrefKey, PrefKind, PrefPolicy;

/// 跳转条长什么样。
enum PopupNavDisplay {
  /// 竖条：上下箭头加「词典 2/8」「词条 2/5」。
  bar,

  /// 词典书签：一列词典名，点哪本去哪本。
  tabs,

  /// 不要；快捷键照常。
  off,
}

/// 改版前那一行的两个选项名（收起 / 一直展开）；命令行和脚本里写着它们的照旧能用，都当竖条。
const Map<String, PopupNavDisplay> kPopupNavLegacyDisplayTokens =
    <String, PopupNavDisplay>{
      'folded': PopupNavDisplay.bar,
      'open': PopupNavDisplay.bar,
    };

/// 上下位置那一行的设置 id：在弹窗旁拖跳转条写的就是它（popup.js `NAV_POSITION_SETTING`）。
const String kPopupNavPositionSettingId = 'lookup.popup_nav_position';

/// 大小那一行的设置 id。
const String kPopupNavSizeSettingId = 'lookup.popup_nav_size';

/// 大小的上下限（百分比）；popup.js `NAV_SIZE_MIN` / `NAV_SIZE_MAX` 是同一对数。
const int kPopupNavSizeMin = 70;
const int kPopupNavSizeMax = 200;

/// 跳转条的三组。[wire] 是 popup.js `NAV_GROUPS` 里的名字。
enum PopupNavGroup {
  dictionary('dictionary'),
  entry('entry'),
  end('end');

  const PopupNavGroup(this.wire);

  final String wire;

  /// 这一组要不要。
  PrefKey<bool> get pref => switch (this) {
    PopupNavGroup.dictionary => kPopupNavDictionariesPref,
    PopupNavGroup.entry => kPopupNavEntriesPref,
    PopupNavGroup.end => kPopupNavEndsPref,
  };

  /// 设置页那一行的 id。
  String get settingId => 'lookup.${pref.name}';
}

/// 跳转条画成词典书签，否则是竖条。`popup_nav_buttons`（早先的「显示跳转按钮」）关着就是
/// 「不要」，下面几项都只在它开着时有意义。
const PrefKey<bool> kPopupNavTabsPref = PrefKey<bool>(
  'popup_nav_tabs',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 跳转条放左边（默认右边）。
const PrefKey<bool> kPopupNavLeftPref = PrefKey<bool>(
  'popup_nav_left',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 跳转条的上下位置：0（最上）～ 100（最下）的相对比例，弹窗高矮变了位置跟着走。
const PrefKey<int> kPopupNavPositionPref = PrefKey<int>(
  'popup_nav_position',
  defaultValue: 50,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 跳转条的大小，百分比；触屏的点按区不小于 100% 时的大小。
const PrefKey<int> kPopupNavSizePref = PrefKey<int>(
  'popup_nav_size',
  defaultValue: 100,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

const PrefKey<bool> kPopupNavDictionariesPref = PrefKey<bool>(
  'popup_nav_dictionaries',
  defaultValue: true,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

const PrefKey<bool> kPopupNavEntriesPref = PrefKey<bool>(
  'popup_nav_entries',
  defaultValue: true,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

const PrefKey<bool> kPopupNavEndsPref = PrefKey<bool>(
  'popup_nav_ends',
  defaultValue: true,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);
