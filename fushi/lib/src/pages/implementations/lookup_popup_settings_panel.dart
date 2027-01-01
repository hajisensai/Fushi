import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/lookup_popup_panel_spec.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_anchor.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/settings/lookup_popup_preview_row.dart';
import 'package:fushi/src/settings/popup_header_button_zones.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveSegmentedButton;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiDividerControl;
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 应用内的「弹窗设置」面板：按钮 / 跳转 / 排版 / 大小四页，最底下一行通往全部查词设置。
///
/// 每一行都是设置页里的同一个 [SettingsItem]（[lookupPopupPanelItemIds] 按 id 取），由同一套设置
/// 渲染器画；读写、文案、范围全是那一行自己的。打开着的弹窗自己订阅偏好跟着变，面板只在偏好变时
/// 通知宿主重算弹窗盒子（[onChanged]）。三套外观由公共组件与渲染器决定，这里不分支。
class LookupPopupSettingsPanel extends ConsumerStatefulWidget {
  const LookupPopupSettingsPanel({
    required this.host,
    required this.placement,
    required this.onClose,
    required this.onOpenAll,
    required this.onChanged,
    super.key,
  });

  final AppPopupPanelHost host;
  final LookupPopupPanelPlacement placement;
  final VoidCallback onClose;
  final VoidCallback onOpenAll;
  final VoidCallback onChanged;

  @override
  ConsumerState<LookupPopupSettingsPanel> createState() =>
      _LookupPopupSettingsPanelState();
}

class _LookupPopupSettingsPanelState
    extends ConsumerState<LookupPopupSettingsPanel>
    with SettingsContextHost<LookupPopupSettingsPanel> {
  LookupPopupPanelPage _page = LookupPopupPanelPage.buttons;
  Map<String, SettingsIndexEntry>? _index;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final Map<String, SettingsIndexEntry> index = await loadSettingsIndex(
      createSettingsContext(ref: ref),
    );
    if (mounted) setState(() => _index = index);
  }

  List<SettingsItem> _items(SettingsContext settingsContext) => <SettingsItem>[
    for (final String id in lookupPopupPanelItemIds(
      _page,
      host: widget.host,
      prefs: settingsContext.prefs,
    ))
      // 可见性现判：关掉一项（例如不要跳转按钮）会带走它下面几行。
      if (_index?[id]?.item case final SettingsItem item
          when item.isVisible(settingsContext))
        item,
  ];

  @override
  Widget build(BuildContext context) {
    // 设置行、拖把手、设置页都可能改偏好：面板与弹窗盒子跟着同一个通知走。
    ref
      ..watch(preferencesRepositoryProvider)
      ..listen(preferencesRepositoryProvider, (_, _) => widget.onChanged());
    final SettingsContext settingsContext = createSettingsContext(ref: ref);
    final bool full = widget.placement == LookupPopupPanelPlacement.full;
    final bool over = widget.placement == LookupPopupPanelPlacement.over;
    // 缩小图只在调大小时出现，不在每一页常驻（2027-01-01 用户）。
    final bool preview = _page == LookupPopupPanelPage.size;
    final List<SettingsItem> items = _items(settingsContext);
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: t.popup_header_button_settings,
      child: FushiPopupSurface(
        key: const ValueKey<String>('lookup_popup_settings_panel'),
        elevation: 3,
        borderRadius: full
            ? BorderRadius.zero
            : const BorderRadius.all(Radius.circular(20)),
        child: FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildHeader(context, full: full),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: FushiAdjustableSegmented<LookupPopupPanelPage>(
                  values: LookupPopupPanelPage.values,
                  selected: _page,
                  onChanged: (LookupPopupPanelPage page) =>
                      setState(() => _page = page),
                  child: adaptiveSegmentedButton<LookupPopupPanelPage>(
                    context: context,
                    segments: <ButtonSegment<LookupPopupPanelPage>>[
                      for (final LookupPopupPanelPage page
                          in LookupPopupPanelPage.values)
                        ButtonSegment<LookupPopupPanelPage>(
                          value: page,
                          label: Text(page.label),
                        ),
                    ],
                    selected: <LookupPopupPanelPage>{_page},
                    onSelectionChanged: (Set<LookupPopupPanelPage> value) =>
                        setState(() => _page = value.single),
                  ),
                ),
              ),
              // 弹窗被盖住时只有这张图看得到大小的结果，不跟着设置行滚走；整页打开时地方小，
              // 让它随内容滚。
              if (over && preview)
                buildLookupPopupPreview(
                  settingsContext,
                  module: widget.host.module,
                  maxFrameHeight: 120,
                ),
              Flexible(
                child: SingleChildScrollView(
                  key: ValueKey<LookupPopupPanelPage>(_page),
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: FushiEntranceScope(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (!over && preview)
                          buildLookupPopupPreview(
                            settingsContext,
                            module: widget.host.module,
                            maxFrameHeight: full ? 120 : 180,
                          ),
                        if (_page == LookupPopupPanelPage.buttons)
                          PopupHeaderButtonZones(
                            prefs: settingsContext.prefs,
                            onChanged: settingsContext.refresh,
                          ),
                        if (items.isNotEmpty)
                          resolveSettingsRenderer(context).buildDetailContent(
                            settingsContext: settingsContext,
                            destination: SettingsDestination(
                              id: SettingsDestinationId.lookup,
                              title: _page.label,
                              icon: FushiIcons.settings,
                              sections: <SettingsSection>[
                                SettingsSection(
                                  id: 'lookup_popup_panel.${_page.name}',
                                  presentation: SettingsSectionPresentation
                                      .alwaysExpanded,
                                  items: items,
                                ),
                              ],
                            ),
                            shrinkWrap: true,
                            insetHorizontally: false,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const FushiDividerControl(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: AdaptiveSettingsNavigationRow(
                  key: const ValueKey<String>('lookup_popup_settings_all'),
                  title: t.popup_settings_panel_all,
                  onTap: widget.onOpenAll,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, {required bool full}) {
    final Widget title = Expanded(
      child: Text(
        t.popup_header_button_settings,
        style: Theme.of(context).textTheme.titleMedium,
      ),
    );
    final Widget button = FushiIconButton(
      key: const ValueKey<String>('lookup_popup_settings_close'),
      icon: full ? FushiIcons.back : FushiIcons.close,
      tooltip: full ? t.back : t.dialog_close,
      isWideTapArea: true,
      onTap: widget.onClose,
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(full ? 4 : 16, 8, 8, 4),
      child: Row(
        children: full
            ? <Widget>[button, const SizedBox(width: 4), title]
            : <Widget>[title, button],
      ),
    );
  }
}
