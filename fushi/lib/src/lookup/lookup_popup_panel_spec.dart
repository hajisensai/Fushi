/// 「弹窗设置」面板放哪些设置行。面板不自己存任何东西：每一行都是设置页里的同一个
/// [SettingsItem]（按 id 取），Flutter 面板与弹窗内整页面板（popup.js）共用这张表。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show PopupHeaderButtonTier;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;

/// 面板的四页，顺序即页签顺序。
enum LookupPopupPanelPage {
  buttons,
  jump,
  layout,
  size;

  String get label => switch (this) {
    LookupPopupPanelPage.buttons => t.popup_settings_panel_buttons,
    LookupPopupPanelPage.jump => t.popup_settings_panel_jump,
    LookupPopupPanelPage.layout => t.popup_settings_panel_layout,
    LookupPopupPanelPage.size => t.popup_settings_panel_size,
  };
}

/// 词头按钮的三档排布在面板里用拖动分区画，写入也不是单值；桥上用这个 id 指它。
const String kPopupPanelButtonZonesId = 'card_creation.popup_buttons.list';

/// 按钮页三区的标题。
String lookupPopupPanelZoneLabel(PopupHeaderButtonTier tier) => switch (tier) {
  PopupHeaderButtonTier.pinned => t.popup_settings_panel_pinned,
  PopupHeaderButtonTier.more => t.popup_settings_panel_more,
  PopupHeaderButtonTier.hidden => t.popup_settings_panel_hidden,
};

/// 面板所在的弹窗宿主：决定宽高读写哪一组偏好、有没有底部停靠。
sealed class LookupPopupPanelHost {
  const LookupPopupPanelHost();

  /// 最大宽 / 最大高两行的 id。
  (String, String) sizeIds(PreferencesRepository prefs) =>
      const ('lookup.popup_max_width', 'lookup.popup_max_height');

  /// 底部停靠那一行；null = 这个弹窗停靠不了。
  String? get dockedId => null;

  /// 弹窗的「内容缩放」是否作用在这里。
  bool get hasUiScale => true;
}

/// 应用内弹窗。[module] = 弹窗所在媒体模块；null = 查词页等没有模块的宿主。
class AppPopupPanelHost extends LookupPopupPanelHost {
  const AppPopupPanelHost({this.module});

  final ModuleId? module;

  @override
  String get dockedId =>
      PreferencesRepository.kPopupBottomDockedModules.contains(module)
      ? 'lookup.popup_bottom_docked.${module!.name}'
      : 'lookup.popup_bottom_docked';
}

/// 桌面应用外查词窗。
class OverlayPopupPanelHost extends LookupPopupPanelHost {
  const OverlayPopupPanelHost();

  @override
  (String, String) sizeIds(PreferencesRepository prefs) =>
      prefs.overlayLookupIndependentSize
      ? const (
          'lookup.overlay_lookup_max_width',
          'lookup.overlay_lookup_max_height',
        )
      : super.sizeIds(prefs);
}

/// 游戏画面里的查词卡。
class GameCardPopupPanelHost extends LookupPopupPanelHost {
  const GameCardPopupPanelHost();

  @override
  (String, String) sizeIds(PreferencesRepository prefs) =>
      prefs.galCardLookupIndependentSize
      ? const (
          'game.gal_card_lookup_max_width',
          'game.gal_card_lookup_max_height',
        )
      : super.sizeIds(prefs);
}

/// 浏览器扩展的弹窗。
class ExtensionPopupPanelHost extends LookupPopupPanelHost {
  const ExtensionPopupPanelHost();

  @override
  (String, String) sizeIds(PreferencesRepository prefs) =>
      prefs.extensionPopupIndependentSize
      ? const (
          'lookup.extension_popup_max_width',
          'lookup.extension_popup_max_height',
        )
      : super.sizeIds(prefs);

  @override
  bool get hasUiScale => false;
}

/// [page] 上的设置行 id，顺序即显示顺序。按钮三区（[kPopupPanelButtonZonesId]）与「大小」页的
/// 缩小图由面板自己画，不在返回值里。
List<String> lookupPopupPanelItemIds(
  LookupPopupPanelPage page, {
  required LookupPopupPanelHost host,
  required PreferencesRepository prefs,
}) {
  switch (page) {
    case LookupPopupPanelPage.buttons:
      return const <String>['card_creation.popup_buttons.overflow'];
    case LookupPopupPanelPage.jump:
      return <String>[
        'lookup.popup_nav_buttons',
        'lookup.popup_nav_left',
        kPopupNavSizeSettingId,
        kPopupNavPositionSettingId,
        for (final PopupNavGroup group in PopupNavGroup.values) group.settingId,
      ];
    case LookupPopupPanelPage.layout:
      return const <String>[
        'lookup.popup_dictionary_columns',
        'lookup.dictionary_font_size',
        'lookup.collapse_dictionaries',
        'lookup.popup_auto_expand_dictionaries',
        'lookup.harmonic_frequency',
      ];
    case LookupPopupPanelPage.size:
      final (String width, String height) = host.sizeIds(prefs);
      return <String>[
        width,
        height,
        if (host.hasUiScale) 'lookup.popup_ui_scale',
        ?host.dockedId,
      ];
  }
}
