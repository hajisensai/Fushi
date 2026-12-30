/// 弹窗内整页「弹窗设置」面板的数据与写入（应用外查词窗、浏览器扩展；口的契约见
/// `lookup_popup_settings_port.dart`）。
///
/// 每一行都从设置索引（`ops/settings_index.dart`）按 id 取：标题、说明、可选值、范围、读写闭包
/// 全是设置页那一行自己的，这里不另存任何值、不另写任何 setter。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/lookup_popup_panel_spec.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_port.dart';
import 'package:fushi/src/lookup/lookup_popup_size_preview.dart'
    show lookupPopupPreviewRect, lookupPopupPreviewSelection;
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/ops/app_op_context.dart';
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/pages/implementations/lookup_popup_settings_route.dart';
import 'package:fushi/src/settings/popup_header_buttons_list.dart'
    show popupHeaderSlotLabel;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;
import 'package:fushi/src/ops/op_context.dart';

/// 把面板的读写登记给弹窗宿主与扩展端点（app 根组件启动时、[registerAppOpContext] 之后调一次）。
void registerLookupPopupSettingsService() {
  registerLookupPopupSettingsHandler((
    Map<String, Object?> request,
    LookupPopupSettingsSurface surface, {
    LookupPopupSurfaceGeometry? geometry,
  }) {
    final OpContext? context = appOpContext;
    if (context == null) return Future<Map<String, Object?>?>.value();
    final SettingsContext settings;
    try {
      settings = settingsIndexContext(
        context.ref,
        focusMainWindow: context.focusMainWindow,
      );
    } on CtlFailure {
      // 主窗口还没好：设置行要界面上下文，读写不了。
      return Future<Map<String, Object?>?>.value();
    }
    return LookupPopupSettingsService(
      context: settings,
      host: lookupPopupPanelHostOf(surface),
      geometry:
          geometry ??
          LookupPopupSurfaceGeometry(uiScale: _scaleOf(request['scale'])),
    ).handle(request);
  });
}

double _scaleOf(Object? raw) =>
    raw is num && raw.isFinite && raw > 0 ? raw.toDouble() : 1;

LookupPopupPanelHost lookupPopupPanelHostOf(
  LookupPopupSettingsSurface surface,
) => switch (surface) {
  LookupPopupSettingsSurface.overlay => const OverlayPopupPanelHost(),
  LookupPopupSettingsSurface.gameCard => const GameCardPopupPanelHost(),
  LookupPopupSettingsSurface.extension => const ExtensionPopupPanelHost(),
};

class LookupPopupSettingsService {
  const LookupPopupSettingsService({
    required this.context,
    required this.host,
    this.geometry = const LookupPopupSurfaceGeometry(),
  });

  final SettingsContext context;
  final LookupPopupPanelHost host;
  final LookupPopupSurfaceGeometry geometry;

  PreferencesRepository get _prefs => context.appModel.prefsRepo;

  Future<Map<String, Object?>?> handle(Map<String, Object?> request) async {
    final Size screen = geometry.screen ?? _screenOf(request['screen']);
    switch (request['op']) {
      case 'read':
        return _panel(await loadSettingsIndex(context), screen);
      case 'write':
        return _write(request, screen);
      case 'preview':
        return <String, Object?>{
          'preview': _dragPreview(
            screen,
            width: _dragExtent(request['width']),
            height: _dragExtent(request['height']),
          ),
        };
      case 'all':
        await context.focusMainWindow?.call();
        if (context.context.mounted) {
          unawaited(pushLookupPopupSettingsPage(context.context));
        }
        return const <String, Object?>{};
      default:
        return null;
    }
  }

  Future<Map<String, Object?>?> _write(
    Map<String, Object?> request,
    Size screen,
  ) async {
    final Object? id = request['id'];
    final Object? value = request['value'];
    if (id is! String || value == null) return null;
    if (id == kPopupPanelButtonZonesId) {
      if (!await _placeButton(value)) return null;
    } else {
      // 面板只写得到它自己画出来的那些行，不是整张设置表的入口。
      if (!_itemIds().contains(id)) return null;
      final Map<String, SettingsIndexEntry> index = await loadSettingsIndex(
        context,
      );
      final SettingsIndexEntry? entry = index[id];
      if (entry == null) return null;
      try {
        await applySettingsIndexValue(entry, context, '$value');
      } on CtlFailure {
        return null;
      }
    }
    // 写入可能换了可见的行（例如关掉折叠后「自动展开」不再出现），整份重读。
    return _panel(await loadSettingsIndex(context), screen);
  }

  Future<bool> _placeButton(Object value) async {
    if (value is! Map) return false;
    final Object? slot = value['slot'];
    final Object? before = value['before'];
    final PopupHeaderButtonTier? tier = PopupHeaderButtonTier.values
        .asNameMap()['${value['tier']}'];
    final PopupHeaderButtonsConfig config = _prefs.popupHeaderButtons;
    if (slot is! String || tier == null || !config.order.contains(slot)) {
      return false;
    }
    await _prefs.setPopupHeaderButtons(
      config.placed(slot, tier, before: before is String ? before : null),
    );
    return true;
  }

  Set<String> _itemIds() => <String>{
    for (final LookupPopupPanelPage page in LookupPopupPanelPage.values)
      ...lookupPopupPanelItemIds(page, host: host, prefs: _prefs),
  };

  Map<String, Object?> _panel(
    Map<String, SettingsIndexEntry> index,
    Size screen,
  ) {
    final (String widthId, String heightId) = host.sizeIds(_prefs);
    return <String, Object?>{
      'title': t.popup_header_button_settings,
      'all': t.popup_settings_panel_all,
      'pages': <Map<String, Object?>>[
        for (final LookupPopupPanelPage page in LookupPopupPanelPage.values)
          <String, Object?>{
            'id': page.name,
            'label': page.label,
            if (page == LookupPopupPanelPage.buttons) 'zones': _zones(),
            'items': <Map<String, Object?>>[
              for (final String id in lookupPopupPanelItemIds(
                page,
                host: host,
                prefs: _prefs,
              ))
                if (index[id] case final SettingsIndexEntry entry
                    when entry.visible)
                  ?_item(entry),
            ],
          },
      ],
      'size': <String, Object?>{'widthId': widthId, 'heightId': heightId},
      'preview': _preview(
        screen,
        Size(_number(index[widthId]), _number(index[heightId])),
      ),
    };
  }

  static double? _dragExtent(Object? raw) =>
      raw is num && raw.isFinite ? raw.toDouble() : null;

  /// 拖右下角途中：[width] / [height] 是想画成的大小（没拖的那一维为 null），换成设置里的数并夹到
  /// 设置行自己的上下限。
  Map<String, Object?> _dragPreview(
    Size screen, {
    required double? width,
    required double? height,
  }) {
    final Map<String, SettingsIndexEntry> index = buildSettingsIndex(context);
    final (String widthId, String heightId) = host.sizeIds(_prefs);
    final Size current = Size(
      _number(index[widthId]),
      _number(index[heightId]),
    );
    final Size wanted = geometry.settingFor(
      current,
      width: width,
      height: height,
    );
    return _preview(
      screen,
      Size(
        width == null
            ? current.width
            : _withinBounds(index[widthId], wanted.width),
        height == null
            ? current.height
            : _withinBounds(index[heightId], wanted.height),
      ),
    );
  }

  double _withinBounds(SettingsIndexEntry? entry, double value) {
    final SettingsItem? item = entry?.item;
    if (item is! SettingsSliderItem) return value;
    final SettingsSliderBounds bounds = item.resolveBounds(context);
    return value.roundToDouble().clamp(bounds.min, bounds.max);
  }

  double _number(SettingsIndexEntry? entry) => switch (entry?.item) {
    final SettingsSliderItem item => item.value(context),
    _ => 0,
  };

  /// 一行的 JSON：控件种类 + 设置页同一份文案与取值。渲染不了的种类回 null（不画）。
  Map<String, Object?>? _item(SettingsIndexEntry entry) {
    final SettingsItem? item = entry.item;
    final Map<String, Object?> base = <String, Object?>{
      'id': entry.key,
      'title': entry.title,
      'hint': ?item?.subtitle,
    };
    switch (item) {
      case SettingsSwitchItem():
        return <String, Object?>{
          ...base,
          'type': 'switch',
          'value': item.value(context),
        };
      case SettingsSegmentedItem<Object>():
        return <String, Object?>{
          ...base,
          'type': 'choice',
          'value': settingsIndexEntryJson(entry, context)['value'],
          'options': <Map<String, String>>[
            for (final SettingsIndexChoice choice in settingsIndexChoices(
              entry,
              context,
            )!)
              <String, String>{'value': choice.token, 'label': choice.label},
          ],
        };
      case SettingsSliderItem():
        final SettingsSliderBounds bounds = item.resolveBounds(context);
        final int steps = math.max(1, item.divisions ?? 100);
        final double step = (bounds.max - bounds.min) / steps;
        return <String, Object?>{
          ...base,
          'type': 'slider',
          'value': item.value(context),
          'min': bounds.min,
          'max': bounds.max,
          'step': step,
          // 拖动途中的读数由页面按档位取，格式仍是设置行自己的。
          'labels': <String>[
            for (int i = 0; i <= steps; i++)
              item.label?.call(bounds.min + step * i) ??
                  (bounds.min + step * i).round().toString(),
          ],
        };
      case SettingsNumberItem():
        return <String, Object?>{
          ...base,
          'type': 'stepper',
          'value': item.value(context),
          'min': ?item.min,
          'max': ?item.max,
          'suffix': ?item.suffixText,
        };
      default:
        return null;
    }
  }

  List<Map<String, Object?>> _zones() {
    final PopupHeaderButtonsConfig config = _prefs.popupHeaderButtons;
    return <Map<String, Object?>>[
      for (final PopupHeaderButtonTier tier in PopupHeaderButtonTier.values)
        <String, Object?>{
          'tier': tier.name,
          'label': lookupPopupPanelZoneLabel(tier),
          'buttons': <Map<String, Object?>>[
            for (final String slot in config.zone(tier))
              <String, Object?>{
                'slot': slot,
                'label': popupHeaderSlotLabel(config, slot),
                'tiers': <String>[
                  for (final PopupHeaderButtonTier t
                      in PopupHeaderButtonsConfig.tiersFor(slot))
                    t.name,
                ],
              },
          ],
        },
    ];
  }

  /// [setting] 是设置里的最大宽高。
  Map<String, Object?> _preview(Size screen, Size setting) {
    final Size card = geometry.cardOf(setting);
    final Rect rect = lookupPopupPreviewRect(
      screen: screen,
      maxWidth: card.width,
      maxHeight: card.height,
      bottomDocked: false,
      verticalWriting: false,
    );
    Map<String, double> box(Rect r) => <String, double>{
      'left': r.left,
      'top': r.top,
      'width': r.width,
      'height': r.height,
    };
    return <String, Object?>{
      'screen': <String, double>{
        'width': screen.width,
        'height': screen.height,
      },
      'maxWidth': setting.width,
      'maxHeight': setting.height,
      'popup': box(rect),
      'word': box(
        lookupPopupPreviewSelection(screen: screen, verticalWriting: false),
      ),
      'caption': t.lookup_popup_size_preview_effective(
        width: rect.width.round(),
        height: rect.height.round(),
      ),
    };
  }

  static Size _screenOf(Object? raw) {
    if (raw is Map) {
      final Object? width = raw['width'];
      final Object? height = raw['height'];
      if (width is num && height is num && width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
    }
    return const Size(1280, 800);
  }
}
