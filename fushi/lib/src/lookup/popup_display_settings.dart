import 'dart:convert';

import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// 弹窗显示偏好的唯一登记点。themeKey 是已安装扩展依赖的 wire 键，不能由
/// jsGlobal 推算。改表后跑 node tools/browser-extension/scripts/sync-mirrors.mjs，
/// 它把每项的类型和两个名字导成扩展解码表，Dart 测试校验两侧实际表项。
class PopupSetting<T extends Object> {
  const PopupSetting({
    required this.jsGlobal,
    required this.themeKey,
    required this.read,
  });

  final String jsGlobal;
  final String themeKey;
  final T Function(PreferencesRepository prefs, List<Dictionary> dictionaries)
  read;
}

const List<PopupSetting<Object>> kPopupDisplaySettings = <PopupSetting<Object>>[
  PopupSetting<bool>(
    jsGlobal: 'deduplicatePitchAccents',
    themeKey: '--fushi-dedup-pitch',
    read: _deduplicatePitchAccents,
  ),
  PopupSetting<bool>(
    jsGlobal: 'harmonicFrequency',
    themeKey: '--fushi-harmonic-frequency',
    read: _harmonicFrequency,
  ),
  PopupSetting<bool>(
    jsGlobal: 'showExpressionTags',
    themeKey: '--fushi-expression-tags',
    read: _showExpressionTags,
  ),
  PopupSetting<bool>(
    jsGlobal: 'popupNavButtons',
    themeKey: '--fushi-popup-nav',
    read: _popupNavButtons,
  ),
  PopupSetting<bool>(
    jsGlobal: 'popupNavAlwaysOpen',
    themeKey: '--fushi-popup-nav-open',
    read: _popupNavAlwaysOpen,
  ),
  PopupSetting<bool>(
    jsGlobal: 'popupNavLeft',
    themeKey: '--fushi-popup-nav-left',
    read: _popupNavLeft,
  ),
  PopupSetting<int>(
    jsGlobal: 'popupNavPosition',
    themeKey: '--fushi-popup-nav-position',
    read: _popupNavPosition,
  ),
  PopupSetting<int>(
    jsGlobal: 'popupNavSize',
    themeKey: '--fushi-popup-nav-size',
    read: _popupNavSize,
  ),
  // 下发「不要的组」而不是「要的组」：旧 app 不下发时扩展照旧画全部三组。
  PopupSetting<List<String>>(
    jsGlobal: 'popupNavHiddenGroups',
    themeKey: '--fushi-popup-nav-hidden',
    read: _popupNavHiddenGroups,
  ),
  PopupSetting<bool>(
    jsGlobal: 'popupHeaderOverflowWrap',
    themeKey: '--fushi-popup-head-wrap',
    read: _popupHeaderOverflowWrap,
  ),
  PopupSetting<bool>(
    jsGlobal: 'collapseDictionaries',
    themeKey: '--fushi-collapse-dicts',
    read: _collapseDictionaries,
  ),
  PopupSetting<bool>(
    jsGlobal: 'compactGlossaries',
    themeKey: '--fushi-compact-glossaries',
    read: _compactGlossaries,
  ),
  PopupSetting<int>(
    jsGlobal: 'autoExpandRows',
    themeKey: '--fushi-auto-expand-rows',
    read: _autoExpandRows,
  ),
  PopupSetting<List<String>>(
    jsGlobal: 'collapsedDictionaryNames',
    themeKey: '--fushi-collapsed-dicts',
    read: popupCollapsedNamesIn,
  ),
  PopupSetting<List<String>>(
    jsGlobal: 'expandedDictionaryNames',
    themeKey: '--fushi-expanded-dicts',
    read: popupExpandedNamesIn,
  ),
  PopupSetting<List<String>>(
    jsGlobal: 'kanjiCollapsedDictionaryNames',
    themeKey: '--fushi-kanji-collapsed-dicts',
    read: _kanjiCollapsedNames,
  ),
  PopupSetting<List<String>>(
    jsGlobal: 'kanjiExpandedDictionaryNames',
    themeKey: '--fushi-kanji-expanded-dicts',
    read: _kanjiExpandedNames,
  ),
];

/// 改了只需重排、不用重建词条的几项：打开着的弹窗换这些值时不重渲染（拖跳转按钮不闪）。
const Set<String> kPopupLayoutOnlyGlobals = <String>{
  'popupNavButtons',
  'popupNavAlwaysOpen',
  'popupNavLeft',
  'popupNavPosition',
  'popupNavSize',
  'popupNavHiddenGroups',
};

bool _deduplicatePitchAccents(PreferencesRepository p, List<Dictionary> _) =>
    p.deduplicatePitchAccents;
bool _harmonicFrequency(PreferencesRepository p, List<Dictionary> _) =>
    p.harmonicFrequency;
bool _showExpressionTags(PreferencesRepository p, List<Dictionary> _) =>
    p.showExpressionTags;
bool _popupNavButtons(PreferencesRepository p, List<Dictionary> _) =>
    p.popupNavButtons;
bool _popupNavAlwaysOpen(PreferencesRepository p, List<Dictionary> _) =>
    p.popupNavDisplay == PopupNavDisplay.open;
bool _popupNavLeft(PreferencesRepository p, List<Dictionary> _) =>
    p.popupNavLeft;
int _popupNavPosition(PreferencesRepository p, List<Dictionary> _) =>
    p.popupNavPosition;
int _popupNavSize(PreferencesRepository p, List<Dictionary> _) =>
    p.popupNavSize;
List<String> _popupNavHiddenGroups(
  PreferencesRepository p,
  List<Dictionary> _,
) => <String>[
  for (final PopupNavGroup group in PopupNavGroup.values)
    if (!p.popupNavGroupEnabled(group)) group.wire,
];
bool _popupHeaderOverflowWrap(PreferencesRepository p, List<Dictionary> _) =>
    p.popupHeaderOverflowWrap;
bool _collapseDictionaries(PreferencesRepository p, List<Dictionary> _) =>
    p.collapseDictionaries;
bool _compactGlossaries(PreferencesRepository p, List<Dictionary> _) =>
    p.compactGlossaries;

// 偏好仓库已有「未设 1 行，显式 0..6」的解析，列数换算只在 popup.js 做。
int _autoExpandRows(PreferencesRepository p, List<Dictionary> _) =>
    p.popupAutoExpandDictionaries;

/// 与复习卡面共享逐本折叠、显式展开两张名单。BUG-2158：两者之间还有「继承」。
List<String> popupCollapsedNamesIn(
  PreferencesRepository _,
  List<Dictionary> dictionaries,
) => <String>[
  for (final Dictionary d in dictionaries)
    if (d.isCollapsed(JapaneseLanguage.instance)) d.name,
];

List<String> popupExpandedNamesIn(
  PreferencesRepository _,
  List<Dictionary> dictionaries,
) => <String>[
  for (final Dictionary d in dictionaries)
    if (d.isExplicitlyExpanded(JapaneseLanguage.instance)) d.name,
];

List<String> _kanjiCollapsedNames(
  PreferencesRepository _,
  List<Dictionary> dictionaries,
) => _kanjiCardNamesIn(dictionaries, DictionaryCollapseState.collapsed);
List<String> _kanjiExpandedNames(
  PreferencesRepository _,
  List<Dictionary> dictionaries,
) => _kanjiCardNamesIn(dictionaries, DictionaryCollapseState.expanded);

// 混合词典的汉字部分单记一份（BUG-3573），不复用上面的术语名单。
List<String> _kanjiCardNamesIn(
  List<Dictionary> dictionaries,
  DictionaryCollapseState state,
) => <String>[
  for (final Dictionary d in dictionaries)
    if (d.isInKanjiSection &&
        d.kanjiCardCollapseStateFor(JapaneseLanguage.instance) == state)
      d.name,
];

/// 只读取一次。标量保留原值，名单预编码为 JSON，既能按值比较，也能直接
/// 发给 JS 和 theme。memo 只比较这批值，命中时不组装 JS。
final class PopupDisplaySnapshot {
  PopupDisplaySnapshot.read(
    PreferencesRepository prefs,
    List<Dictionary> dictionaries,
  ) : _entries = List<_DisplayValue>.unmodifiable(
        kPopupDisplaySettings.map((PopupSetting<Object> setting) {
          final Object value = setting.read(prefs, dictionaries);
          return (
            setting: setting,
            value: value is List<String> ? jsonEncode(value) : value,
          );
        }),
      );

  final List<_DisplayValue> _entries;
  Iterable<Object> get memoValues =>
      _entries.map((_DisplayValue entry) => entry.value);

  /// 决定词条长什么样的那几项（去掉 [kPopupLayoutOnlyGlobals]）。
  Iterable<Object> get contentValues => _entries
      .where(
        (_DisplayValue entry) =>
            !kPopupLayoutOnlyGlobals.contains(entry.setting.jsGlobal),
      )
      .map((_DisplayValue entry) => entry.value);

  String get injectionJs => <String>[
    for (final _DisplayValue entry in _entries)
      'window.${entry.setting.jsGlobal} = ${entry.value};',
  ].join('\n    ');

  Map<String, String> get themeVars => <String, String>{
    for (final _DisplayValue entry in _entries)
      entry.setting.themeKey: switch (entry.value) {
        final bool flag => flag ? '1' : '0',
        final Object value => value.toString(),
      },
  };
}

typedef _DisplayValue = ({PopupSetting<Object> setting, Object value});
