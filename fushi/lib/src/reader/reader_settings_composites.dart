/// 阅读设置面板里「几项并成一行」的构建（登记表见 `reader_settings_ia.dart`）。
///
/// 只改展示：读写、可见性都走成员项自己的声明，合成的行不另存状态。页面无关、外观
/// 由 `settings_shared.dart` 与 chip 公共件按设计系统给出。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

bool Function(SettingsContext) _anyVisible(Iterable<SettingsItem> items) =>
    (SettingsContext c) => items.any((SettingsItem item) => item.isVisible(c));

/// [item] 在面板里再加一个显示条件；行本身仍由设置渲染器画。
SettingsItem readerSettingsNarrowed(
  SettingsItem item, {
  required SettingsVisibility onlyWhen,
}) => SettingsCustomItem(
  id: item.id,
  title: item.title,
  visible: (SettingsContext c) => item.isVisible(c) && onlyWhen(c),
  builder: (SettingsContext c) => resolveSettingsRenderer(c.context)
      .buildSectionRows(
        settingsContext: c,
        section: SettingsSection(items: <SettingsItem>[item]),
        showIcons: false,
      )
      .single,
);

/// 几个步进项并成一块两列网格，[members] 是（项，格内短标签）。
SettingsItem readerSettingsStepperGrid({
  required String id,
  required List<(SettingsStepperItem, String)> members,
}) => SettingsCustomItem(
  id: id,
  visible: _anyVisible(<SettingsItem>[
    for (final (SettingsStepperItem item, _) in members) item,
  ]),
  builder: (SettingsContext c) => AdaptiveSettingsStepperGridRow(
    cells: <SettingsStepperCell>[
      for (final (SettingsStepperItem item, String label) in members)
        if (item.isVisible(c))
          SettingsStepperCell(
            id: item.id,
            label: label,
            semanticLabel: item.title,
            value: item.value(c),
            step: item.step,
            min: item.min,
            max: item.max,
            format: item.format,
            onChanged: (double value) async {
              await item.onChanged(c, value);
              c.refresh();
            },
          ),
    ],
  ),
);

/// 几个开关并成一行多选，[members] 是（开关，chip 文字）；当前不适用的开关不出 chip。
SettingsItem readerSettingsMultiChoice({
  required String id,
  required String title,
  required List<(SettingsSwitchItem, String)> members,
}) => SettingsCustomItem(
  id: id,
  title: title,
  visible: _anyVisible(<SettingsItem>[
    for (final (SettingsSwitchItem item, _) in members) item,
  ]),
  builder: (SettingsContext c) {
    final double gap = FushiDesignTokens.of(c.context).spacing.gap;
    return AdaptiveSettingsRow(
      title: title,
      controlBelow: true,
      trailing: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final (SettingsSwitchItem item, String label) in members)
              if (item.isVisible(c))
                FushiFilterChip(
                  key: ValueKey<String>('$id.${item.id}'),
                  label: Text(label),
                  tooltip: item.title,
                  selected: item.value(c),
                  onSelected: item.isEnabled(c)
                      ? (bool next) async {
                          final FutureOr<void> pending = item.onChanged(
                            c,
                            next,
                          );
                          c.refresh();
                          await pending;
                          c.refresh();
                        }
                      : null,
                ),
          ],
        ),
      ),
    );
  },
);
