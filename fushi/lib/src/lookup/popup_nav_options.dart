/// 弹窗跳转按钮（tools/popup/src/95-jump-bar.js）的两组选项。
library;

import 'package:fushi_core/fushi_core.dart' show PrefKey, PrefKind, PrefPolicy;

/// 跳转按钮怎么出现。
enum PopupNavDisplay {
  /// 平时是边缘的小把手，点开才展开。
  folded,

  /// 一直展开，正文让出它的宽。
  open,

  /// 不要按钮；快捷键照常。
  off,
}

/// 上下位置那一行的设置 id：在弹窗里拖把手写的就是它（popup.js `NAV_POSITION_SETTING`）。
const String kPopupNavPositionSettingId = 'lookup.popup_nav_position';

/// 大小那一行的设置 id。
const String kPopupNavSizeSettingId = 'lookup.popup_nav_size';

/// 大小的上下限（百分比）；popup.js `NAV_SIZE_MIN` / `NAV_SIZE_MAX` 是同一对数。
const int kPopupNavSizeMin = 70;
const int kPopupNavSizeMax = 200;

/// 跳转按钮的三组。[wire] 是 popup.js `NAV_GROUPS` 里的名字。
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

/// 跳转按钮一直展开，否则收成边缘的小把手。`popup_nav_buttons`（早先的「显示跳转按钮」）关着就是
/// 「不要」，下面几项都只在它开着时有意义。
const PrefKey<bool> kPopupNavAlwaysOpenPref = PrefKey<bool>(
  'popup_nav_always_open',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 跳转按钮放左边（默认右边）。
const PrefKey<bool> kPopupNavLeftPref = PrefKey<bool>(
  'popup_nav_left',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 跳转按钮的上下位置：0（最上）～ 100（最下）的相对比例，弹窗高矮变了位置跟着走。
const PrefKey<int> kPopupNavPositionPref = PrefKey<int>(
  'popup_nav_position',
  defaultValue: 50,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 跳转按钮的大小，百分比：100 = 把手 24×48、展开的按钮 36（触屏 48）。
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
