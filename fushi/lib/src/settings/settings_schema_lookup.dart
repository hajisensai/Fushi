import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/models/local_audio_display_name.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_dialog_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_settings_dialog_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/local_audio_sources_dialog.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart'
    show
        kLookupPopupDefaultHeight,
        kLookupPopupDefaultWidth,
        kLookupPopupMaxHeight,
        kLookupPopupMaxWidth,
        kLookupPopupMinHeight,
        kLookupPopupMinWidth;
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/settings/lookup_popup_preview_row.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/lookup/popup_ui_scale.dart';
import 'package:fushi/src/lookup/lookup_ime_channel.dart';
import 'package:fushi/src/lookup/selection_capture_ffi.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kLearningAudioDuckOthersPref;
import 'package:fushi/src/reader/reader_settings.dart' show FontTarget;
import 'package:fushi/src/settings/audio_sources_cli.dart'
    show listAudioSourcesForCli;
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/content_language_cli.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show Dictionary, DictionaryType, FushiDicts;
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/sync/interconnect_dictionary_lookup_section.dart'
    show remoteDictionaryServersSummary;
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show openInterconnectPairingPage;
import 'package:fushi/src/sync/texthooker_ws_client.dart';
import 'package:fushi/src/sync/texthooker_ws_client_manager.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/learning_audio_ducking.dart'
    show learningAudioDuckingApplicability;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/lookup/hover_lookup_modifier.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

void _showSettingsSnackBar(SettingsContext settingsContext, String message) {
  final BuildContext ctx = settingsContext.context;
  if (!ctx.mounted) return;
  ScaffoldMessenger.of(ctx).showSnackBar(FushiSnackBar(content: Text(message)));
}

/// 「制卡后行为」在单个模块里的单选（拍板台 8ldy3d8XFA，见 [AfterMiningPopupAction]）。
/// 小说那行进书内快捷设置，视频那行进播放器快捷设置；查词那行兜住所有不属于其余
/// 模块的查词宿主，恒显示。制卡模块关掉时整组隐藏（没有制卡就没有「制卡后」）。
SettingsSegmentedItem<AfterMiningPopupAction> _afterMiningPopupItem(
  ModuleId module,
) {
  // 图标取各模块底栏 tab 的同一真值（homeNavItemFor）。
  final ({String id, String title, IconData icon}) identity = switch (module) {
    ModuleId.books => (
      id: 'books',
      title: t.lookup_after_mining_books,
      icon: homeNavItemFor(HomeTab.books).icon,
    ),
    ModuleId.manga => (
      id: 'manga',
      title: t.lookup_after_mining_manga,
      icon: homeNavItemFor(HomeTab.manga).icon,
    ),
    ModuleId.video => (
      id: 'video',
      title: t.lookup_after_mining_video,
      icon: homeNavItemFor(HomeTab.video).icon,
    ),
    ModuleId.music => (
      id: 'music',
      title: t.lookup_after_mining_music,
      icon: homeNavItemFor(HomeTab.music).icon,
    ),
    ModuleId.games => (
      id: 'games',
      title: t.lookup_after_mining_games,
      icon: homeNavItemFor(HomeTab.games).icon,
    ),
    ModuleId.lookup => (
      id: 'lookup',
      title: t.lookup_after_mining_lookup,
      icon: homeNavItemFor(HomeTab.dictionaries).icon,
    ),
    _ => throw StateError('$module 没有「制卡后行为」那一行'),
  };
  final List<AfterMiningPopupAction> actions = afterMiningPopupOptions(module);
  return SettingsSegmentedItem<AfterMiningPopupAction>(
    id: 'lookup.after_mining_popup.${identity.id}',
    title: identity.title,
    subtitle: afterMiningPopupModuleHasPlayback(module)
        ? t.lookup_after_mining_hint_playback
        : t.lookup_after_mining_hint,
    icon: identity.icon,
    dropdown: true,
    reader: module == ModuleId.books
        ? const ReaderPlacement(group: ReaderGroup.lookup, order: 25)
        : null,
    video: module == ModuleId.video
        ? const VideoPlacement(group: VideoGroup.controls, order: 40)
        : null,
    // 制卡模块关着就不会制卡（制卡入口的总闸读同一个模块开关），所在模块关着它的页面也打不开。
    requiresModules: <ModuleId>[
      ModuleId.cardCreation,
      if (module != ModuleId.lookup) module,
    ],
    options: <SettingsSegmentOption<AfterMiningPopupAction>>[
      for (final AfterMiningPopupAction action in actions)
        SettingsSegmentOption<AfterMiningPopupAction>(
          value: action,
          label: switch (action) {
            AfterMiningPopupAction.keepOpen => t.lookup_after_mining_keep_open,
            AfterMiningPopupAction.close => t.lookup_after_mining_close,
            AfterMiningPopupAction.closeAndResume =>
              t.lookup_after_mining_close_resume,
          },
        ),
    ],
    selected: (SettingsContext settingsContext) =>
        settingsContext.readerSource.afterMiningPopupAction(module),
    onChanged:
        (SettingsContext settingsContext, AfterMiningPopupAction value) async {
          await settingsContext.readerSource.setAfterMiningPopupAction(
            module,
            value,
          );
          notifyReaderSettingsChanged(settingsContext);
        },
    defaultValueBuilder: (SettingsContext settingsContext) =>
        settingsContext.readerSource.afterMiningPopupDefaultFor(module),
    // 恢复默认 = 删掉本模块的选择、回到跟旧开关推出的默认走，不把此刻的默认钉成
    // 手选（BUG-5276）。
    storedChoice: SettingsStoredChoice(
      isStored: (SettingsContext settingsContext) =>
          settingsContext.readerSource.hasStoredAfterMiningPopupAction(module),
      clear: (SettingsContext settingsContext) async {
        await settingsContext.readerSource.clearAfterMiningPopupAction(module);
        notifyReaderSettingsChanged(settingsContext);
      },
    ),
  );
}

/// 「底部停靠」在单个媒体模块里是否启用的子开关（[AppModel.popupBottomDockedIn]）。
SettingsSwitchItem _popupBottomDockedModuleSwitch(ModuleId module) {
  // 图标取各模块底栏 tab 的同一真值（homeNavItemFor）。
  final ({String title, IconData icon}) identity = switch (module) {
    ModuleId.books => (
      title: t.popup_bottom_docked_books,
      icon: homeNavItemFor(HomeTab.books).icon,
    ),
    ModuleId.manga => (
      title: t.popup_bottom_docked_manga,
      icon: homeNavItemFor(HomeTab.manga).icon,
    ),
    ModuleId.video => (
      title: t.popup_bottom_docked_video,
      icon: homeNavItemFor(HomeTab.video).icon,
    ),
    ModuleId.games => (
      title: t.popup_bottom_docked_games,
      icon: homeNavItemFor(HomeTab.games).icon,
    ),
    _ => throw StateError('$module 没有底部停靠细分开关'),
  };
  return SettingsSwitchItem(
    id: 'lookup.popup_bottom_docked.${module.name}',
    title: identity.title,
    // 停靠是什么只在第一条（小说）上说一次；小说这一条同时投影进书内快捷设置，
    // 那里只有它一条。
    subtitle: module == ModuleId.books ? t.popup_bottom_docked_hint : null,
    icon: identity.icon,
    reader: module == ModuleId.books
        ? const ReaderPlacement(group: ReaderGroup.lookup, order: 3)
        : null,
    // 每个模块一个独立开关，始终可见（BUG-4713：不再挂在总开关之下）；模块在本
    // 平台不存在或被用户在功能模块里关掉时不出——判据走 [AppModel.moduleVisibility]。
    requiresModules: <ModuleId>[module],
    value: (SettingsContext settingsContext) =>
        settingsContext.appModel.prefsRepo.popupBottomDockedIn(module),
    onChanged: (SettingsContext settingsContext, bool value) async {
      await settingsContext.appModel.prefsRepo.setPopupBottomDockedIn(
        module,
        value,
      );
      settingsContext.refresh();
    },
    defaultValue: false,
  );
}

/// 「查词弹窗」子页：弹窗盒子本身的尺寸、停靠位置、滚动方式与关闭手势。原来是
/// 查词页末尾一个十九项的折叠分区，用户找不到；拆成四个小分区放进子页后，外层只
/// 留一行入口。app 外查词窗与防截屏只在桌面有，归页面顶层的「应用外查词」。
SettingsDestination buildLookupPopupDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.lookup,
    title: t.settings_lookup_popup_title,
    icon: FushiIcons.pictureInPicture,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'lookup.section.popup_size',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_lookup_section_popup_size,
        items: <SettingsItem>[
          SettingsSliderItem(
            id: 'lookup.popup_max_width',
            titleReadout: true,
            // TODO-1352: 放宽查词弹窗最大宽度的强制上限（1000→2000），让宽屏 / 4K 下
            // 弹窗能拉到接近占满（实际宽度仍由 resolvePopupRect 按当前屏宽 clamp，
            // 绝不会超出屏幕）。divisions 保持 10px 步进（1750/175）。
            title: t.popup_max_width,
            icon: Icons.open_in_full_outlined,
            // 用户 2026-10-05：小说阅读设置的查词里要能调宽高。真值仍是这一份全局
            // 偏好（与弹窗右下角拖拽把手、漫画 / 视频弹窗同源），只是投影进书内面板，
            // 不另立小说专属键——否则拖把手该写哪份就分叉了。
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 1),
            min: kLookupPopupMinWidth,
            max: kLookupPopupMaxWidth,
            divisions: 175,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupMaxWidth,
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setPopupMaxWidth(value);
              settingsContext.refresh();
            },
            defaultValue: kLookupPopupDefaultWidth,
          ),
          SettingsSliderItem(
            id: 'lookup.popup_max_height',
            titleReadout: true,
            // TODO-1352 后续：放宽最大高度上限（800→1600），配合高分屏 / 精细调整；
            // 实际高度仍由 resolvePopupRect 按当前屏高 clamp，绝不会超出屏幕。
            // 步进保持 10px（1400/140）。
            title: t.popup_max_height,
            icon: Icons.height_outlined,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 2),
            min: kLookupPopupMinHeight,
            max: kLookupPopupMaxHeight,
            divisions: 140,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupMaxHeight,
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setPopupMaxHeight(value);
              settingsContext.refresh();
            },
            defaultValue: kLookupPopupDefaultHeight,
          ),
          // 宽高滑杆写的是「上限」，实际尺寸还要按当前屏幕 / 停靠 / 竖排夹一次：
          // 预览用宿主同一个 resolvePopupRect 画出小说里弹窗的真实落点与尺寸。
          SettingsCustomItem(
            id: kLookupPopupPreviewItemId,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 0),
            builder: (SettingsContext settingsContext) =>
                buildLookupPopupPreview(
                  settingsContext,
                  module: ModuleId.books,
                  sharedHint: true,
                ),
          ),
          // 弹窗尺寸精细化：浏览器扩展弹窗独立尺寸开关 + 仅在开启时展示的宽/高滑杆。
          // 关闭时跟随 app 内最大宽高（extensionPopupEffectiveSize 解析，经 theme 下发）。
          SettingsSwitchItem(
            id: 'lookup.extension_popup_independent_size',
            title: t.extension_popup_independent_size,
            subtitle: t.extension_popup_independent_size_hint,
            icon: Icons.extension_outlined,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .extensionPopupIndependentSize,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setExtensionPopupIndependentSize(value);
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          SettingsSliderItem(
            id: 'lookup.extension_popup_max_width',
            titleReadout: true,
            title: t.extension_popup_max_width,
            icon: Icons.open_in_full_outlined,
            min: 250,
            max: 2000,
            divisions: 175,
            visibleParentId: 'lookup.extension_popup_independent_size',
            visible: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .extensionPopupIndependentSize,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.extensionPopupMaxWidth,
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setExtensionPopupMaxWidth(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: kLookupPopupDefaultWidth,
          ),
          SettingsSliderItem(
            id: 'lookup.extension_popup_max_height',
            titleReadout: true,
            title: t.extension_popup_max_height,
            icon: Icons.height_outlined,
            min: 200,
            max: 1600,
            divisions: 140,
            visibleParentId: 'lookup.extension_popup_independent_size',
            visible: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .extensionPopupIndependentSize,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.extensionPopupMaxHeight,
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setExtensionPopupMaxHeight(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: kLookupPopupDefaultHeight,
          ),
        ],
      ),
      SettingsSection(
        id: 'lookup.section.popup_position',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_lookup_section_popup_position,
        items: <SettingsItem>[
          // 底部停靠按模块各自勾选：不是所有场景都要停靠（例如只在视频里固定弹窗）。
          for (final ModuleId module
              in PreferencesRepository.kPopupBottomDockedModules)
            _popupBottomDockedModuleSwitch(module),
          // 不属于四个媒体模块的宿主（查词页 / 外部弹窗 / 悬浮歌词）。
          SettingsSwitchItem(
            id: 'lookup.popup_bottom_docked',
            title: t.popup_bottom_docked_other,
            icon: Icons.vertical_align_bottom_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupBottomDocked,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setPopupBottomDocked(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
        ],
      ),
      _popupNavSection(),
      SettingsSection(
        id: 'lookup.section.popup_scroll',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_lookup_section_popup_scroll,
        items: <SettingsItem>[
          // BUG-1026: 查词弹窗滚轮速度倍率。默认 1.0（与改前一致），0.5–5.0。倍率乘进
          // popup.js 的 wheel factor，一处存储驱动 in-app 三种弹窗 + 浏览器扩展弹窗。
          SettingsSliderItem(
            id: 'lookup.popup_wheel_speed',
            title: t.popup_wheel_speed,
            subtitle: t.popup_wheel_speed_hint,
            icon: Icons.mouse_outlined,
            min: 0.5,
            max: 5.0,
            divisions: 9,
            titleReadout: true,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupWheelSpeed,
            label: (double value) => '${value.toStringAsFixed(1)}×',
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setPopupWheelSpeed(value);
              settingsContext.refresh();
            },
            defaultValue: 1.0,
          ),
          // 墨水屏「瞬时滚动」+ 两个步长旋钮。同时经 ReaderPlacement 出现在阅读器快捷
          // 设置的查词段（墨水屏用户是在书里查词时才发现步长不合手，不该为此退出阅读器
          // 去翻全局设置）。步长只在开关开启时展示；滚轮 / 触摸各一个（默认值本就不同，
          // 见 PreferencesRepository.popupInstantScrollWheelStep 的注释）。
          SettingsSwitchItem(
            id: 'lookup.popup_instant_scroll',
            title: t.popup_instant_scroll,
            subtitle: t.popup_instant_scroll_hint,
            icon: Icons.animation_outlined,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 17),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupInstantScroll,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setPopupInstantScroll(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          SettingsSliderItem(
            id: 'lookup.popup_instant_scroll_wheel_step',
            title: t.popup_instant_scroll_wheel_step,
            subtitle: t.popup_instant_scroll_wheel_step_hint,
            icon: Icons.mouse_outlined,
            min: PreferencesRepository.kPopupInstantScrollStepMin,
            max: PreferencesRepository.kPopupInstantScrollStepMax,
            divisions: 18,
            titleReadout: true,
            // 拖动只跟手预览、松手提交一次：逐 tick 写穿会每帧写库并重建整个
            // 阅读设置面板（Android 上压着正文平台视图拖动掉帧）。
            commitOnRelease: true,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 18),
            visibleParentId: 'lookup.popup_instant_scroll',
            visible: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupInstantScroll,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupInstantScrollWheelStep,
            label: (double value) => '${(value * 100).round()}%',
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setPopupInstantScrollWheelStep(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue:
                PreferencesRepository.kPopupInstantScrollWheelStepDefault,
          ),
          SettingsSliderItem(
            id: 'lookup.popup_instant_scroll_touch_step',
            title: t.popup_instant_scroll_touch_step,
            subtitle: t.popup_instant_scroll_touch_step_hint,
            icon: Icons.touch_app_outlined,
            min: PreferencesRepository.kPopupInstantScrollStepMin,
            max: PreferencesRepository.kPopupInstantScrollStepMax,
            divisions: 18,
            titleReadout: true,
            // 拖动只跟手预览、松手提交一次：逐 tick 写穿会每帧写库并重建整个
            // 阅读设置面板（Android 上压着正文平台视图拖动掉帧）。
            commitOnRelease: true,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 19),
            visibleParentId: 'lookup.popup_instant_scroll',
            visible: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupInstantScroll,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupInstantScrollTouchStep,
            label: (double value) => '${(value * 100).round()}%',
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setPopupInstantScrollTouchStep(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue:
                PreferencesRepository.kPopupInstantScrollTouchStepDefault,
          ),
        ],
      ),
      SettingsSection(
        id: 'lookup.section.popup_close',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_lookup_section_popup_close,
        items: <SettingsItem>[
          // TODO-436/407②/716：是否允许"水平滑动关闭查词弹窗"。这是查词弹窗窗口的
          // 关闭手势，归「查词弹窗 › 关闭」；同时经 ReaderPlacement 出现在阅读器快捷
          // 设置的查词段。开启后既驱动弹窗顶栏滑动关闭（[SwipeDismissWrapper]），也让
          // 桌面在弹窗正文区（全屏 barrier）水平拖过阈关一层（TODO-716，对齐手机手势）。
          // Windows/Linux 默认关闭（鼠标框选正文与滑动手势同形易误触），其余平台默认
          // 开启；任何平台均可用弹窗顶栏的 X 关闭。
          SettingsSwitchItem(
            id: 'reading_controls.enable_swipe_to_close',
            title: t.enable_swipe_to_close,
            subtitle: t.settings_lookup_swipe_to_close_hint,
            icon: Icons.swipe_left_outlined,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 13),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.enableSwipeToClose,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.readerSource.setEnableSwipeToClose(value);
              notifyReaderSettingsChanged(settingsContext);
            },
          ),
          // TODO-625：滑动关闭的灵敏度阈值，与上面的"允许水平滑动关闭查词弹窗"开关
          // 配套，同属查词弹窗手势行为（ReaderGroup.lookup，紧邻开关），与开关相邻摆放。
          // id/偏好 key 沿用 'reading_controls.' 前缀作向后兼容（持久化无关展示分类）。
          SettingsSliderItem(
            id: 'reading_controls.dismiss_swipe_sensitivity',
            title: t.dismiss_swipe_sensitivity,
            icon: Icons.swipe_down_outlined,
            min: 0.1,
            max: 1,
            divisions: 9,
            // 与弹窗启用滑动同一判据：鼠标半边与触摸半边任一开着就在用这个灵敏度。
            // 桌面未设过时鼠标半边默认关、触摸半边默认开（BUG-2770），只看前者会让
            // Windows 触屏机能横滑关弹窗、却找不到灵敏度。
            visibleParentId: 'reading_controls.enable_swipe_to_close',
            visible: (SettingsContext settingsContext) =>
                settingsContext.readerSource.enableSwipeToClose ||
                settingsContext.readerSource.enableTouchSwipeToClose,
            // 拖动只跟手预览、松手提交一次：逐 tick 写穿会每帧写库 + 推正文
            // WebView 重注样式 / 重建阅读器页，Android 上压着平台视图拖动掉帧。
            commitOnRelease: true,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 14),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.dismissSwipeSensitivity,
            label: (double value) => value.toStringAsFixed(1),
            onChanged: (SettingsContext settingsContext, double value) async {
              await settingsContext.readerSource.setDismissSwipeSensitivity(
                value,
              );
              notifyReaderSettingsChanged(settingsContext);
            },
            defaultValue: 0.6,
          ),
          // 用户诉求（2026-09-23）：滚动模式下查词后继续滚动正文（横排/竖排都算）
          // 即关闭弹窗，并做成开关。只在滚动（连续）模式生效，故仅该模式可见
          // （与 page_columns 只在翻页模式可见同理）。默认开启。
          SettingsSwitchItem(
            id: 'reading_controls.dismiss_popup_on_scroll',
            title: t.reader_popup_scroll_dismiss,
            subtitle: t.reader_popup_scroll_dismiss_hint,
            icon: Icons.swap_vert_outlined,
            visible: (SettingsContext settingsContext) =>
                settingsContext.readerSource.readerViewMode ==
                ReaderViewMode.continuous,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 20),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.dismissPopupOnScroll,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.readerSource.setDismissPopupOnScroll(value);
              notifyReaderSettingsChanged(settingsContext);
            },
            defaultValue: true,
          ),
          // 拍板台 8ldy3d8XFA（取代用户建议 q16Apecgbg 的全局开关）：「制卡后行为」
          // 按模块各一行。阅读那行进阅读器面板，视频那行进视频面板。
          for (final ModuleId module in kAfterMiningPopupModules)
            _afterMiningPopupItem(module),
        ],
      ),
    ],
  );
}

SettingsDestination buildLookupDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.lookup,
    title: t.settings_destination_lookup,
    summary: t.settings_lookup_summary,
    // 图标与底栏 / 侧栏同一真值（homeNavItemFor），不在设置里另写一份。
    icon: homeNavItemFor(HomeTab.dictionaries).icon,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'lookup.section.dictionaries',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_lookup_section_dictionaries,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'lookup.dictionaries',
            title: t.dictionaries,
            subtitle: t.settings_lookup_dictionaries_hint,
            icon: Icons.auto_stories_outlined,
            onTap: (SettingsContext settingsContext) async {
              await pushSettingsPage(
                settingsContext,
                (_) => const DictionaryDialogPage(),
              );
              settingsContext.refresh();
            },
          ),
          SettingsActionItem(
            id: 'lookup.custom_css',
            title: t.dict_style_title,
            subtitle: t.settings_lookup_custom_css_hint,
            icon: Icons.palette_outlined,
            // CLI：读 / 写手写 CSS（全局或某本词典），与编辑对话框保存同一组 setter。
            // 可视化规则编辑器是交互式编辑，CLI 只管手写 CSS。
            cli: SettingsCliAction(
              params: const <SettingsCliParam>[
                SettingsCliParam(
                  'value',
                  help: '要写入的 CSS 全文（不给 = 只读当前值；空串 = 清空）',
                  required: false,
                ),
                SettingsCliParam(
                  'dictionary',
                  help: '词典名（不给 = 全局 CSS）',
                  required: false,
                ),
              ],
              run: (SettingsContext c, Map<String, String> args) async {
                final String? dictionary = args['dictionary']?.trim();
                final bool global = dictionary == null || dictionary.isEmpty;
                final String? css = args['value'];
                if (css != null) {
                  if (global) {
                    await c.appModel.prefsRepo.setGlobalDictCSS(css);
                  } else {
                    await c.appModel.prefsRepo.setCustomCSSForDict(
                      dictionary,
                      css,
                    );
                  }
                }
                return <String, Object?>{
                  'dictionary': global ? null : dictionary,
                  'css': global
                      ? c.appModel.prefsRepo.globalDictCSS
                      : c.appModel.prefsRepo.getCustomCSSForDict(dictionary),
                  'written': css != null,
                };
              },
            ),
            onTap: (SettingsContext settingsContext) {
              return showSettingsDialog(
                settingsContext,
                (_) => const DictCssEditorDialog(),
              );
            },
          ),
          // 词典样式统一（默认关，用户 10-09）：导入词典自带的标签底色 / 强调字色 / 边框色按语义
          // 换成当前 ColorScheme（M3E），换强调色、切明暗都跟随；关掉退回词典原样式。
          // popup.js 读 window.__fushiDictUnifiedStyle（popup_settings_injection 注入）。
          SettingsSwitchItem(
            id: 'lookup.dictionary_unified_style',
            title: t.lookup_dictionary_unified_style,
            subtitle: t.lookup_dictionary_unified_style_hint,
            icon: FushiIcons.appearance,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.dictionaryUnifiedStyle,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.appModel.prefsRepo.setDictionaryUnifiedStyle(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          // 中文查词简体 ↔ 繁體双向互查（查 这个 也出 這個 的词条）。开发者要求默认关：只查
          // 原文字形。始终显示：瘦客户端本机没有中文词典也要能开（开关随远端查词发给 host）。
          SettingsSwitchItem(
            id: 'lookup.chinese_script_variants',
            title: t.lookup_chinese_script_variants,
            subtitle: t.lookup_chinese_script_variants_hint,
            icon: FushiIcons.language,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.lookupChineseScriptVariants,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setLookupChineseScriptVariants(value);
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          // 远端词典查询抽成共享 builder：查词分类与 Fushi 互联分类都引用（它直连
          // 互联对端的词典，逻辑上属互联，故互联分类也提供入口）。
          buildRemoteDictionaryLookupItem(),
        ],
      ),
      // 词典翻阅（spec 2026-12-10-mdx-browse-mode §7.4，设计稿 ④-②）。默认收起。
      if (kDictBrowseFeatureEnabled) _lookupDictBrowseSection(),
      // 查词页自己的输入与结果行为，与「在正文里怎么触发查词」分开。默认收起。
      _lookupPageSection(),
      _lookupTriggerSection(),
      SettingsSection(
        id: 'lookup.section.content',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_section_lookup_content,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'lookup.collapse_dictionaries',
            title: t.collapse_dictionaries,
            subtitle: t.settings_lookup_collapse_dictionaries_hint,
            icon: Icons.unfold_less_outlined,
            // 词条密度三件套（折叠 / 自动展开行数 / 紧凑释义）也投影进小说快捷设置：
            // 手机上弹窗调小后，内容密度是同一个取舍，不该退出阅读器去翻全局设置。
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 22),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.collapseDictionaries,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.appModel.prefsRepo.setCollapseDictionaries(value);
              settingsContext.refresh();
            },
            defaultValue: true,
          ),
          // TODO-845: how many leading *rows* of dictionary blocks the popup
          // auto-expands even when "collapse dictionaries" is on. The unit is
          // rows so the expanded region always fills whole top rows of the
          // --dict-columns masonry (popup.js autoExpandCount = rows × effective
          // columns) instead of fighting it with a column-blind block count.
          // int preference surfaced through a double slider; min/max (0..6)
          // match the repository clamp.
          // 仅当「折叠词典显示」开启时才有意义（折叠关闭时所有词典本就展开，「自动展开
          // 前 N 本」无从谈起）；据此对齐用户预期，仅折叠开启时才显示本项。
          SettingsSliderItem(
            id: 'lookup.popup_auto_expand_dictionaries',
            title: t.popup_auto_expand_dictionaries,
            subtitle: t.popup_auto_expand_dictionaries_hint,
            icon: Icons.unfold_more_outlined,
            visibleParentId: 'lookup.collapse_dictionaries',
            visible: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.collapseDictionaries,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 23),
            min: 0,
            max: 6,
            divisions: 6,
            titleReadout: true,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .popupDictionary
                .popupAutoExpandDictionaries
                .toDouble(),
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setPopupAutoExpandDictionaries(
                value.round(),
              );
              settingsContext.refresh();
            },
            defaultValue: 1,
          ),
          // TODO-776: dictionaries-per-row grid (experimental). int preference
          // surfaced through a double slider, so value/onChanged bridge int↔double.
          SettingsSliderItem(
            id: 'lookup.popup_dictionary_columns',
            // 语义收敛：列数一直是「自动填充、封顶用户值」（effective = min(用户值,
            // 视口可容)），文案随之改为「词典最多列数（自动填充）」，不改底层算法。
            title: t.popup_dictionary_max_columns,
            subtitle: t.popup_dictionary_max_columns_hint,
            icon: Icons.view_column_outlined,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 4),
            min: 1,
            max: 4,
            divisions: 3,
            titleReadout: true,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .popupDictionary
                .popupDictionaryColumns
                .toDouble(),
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setPopupDictionaryColumns(
                value.round(),
              );
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'lookup.show_expression_tags',
            title: t.show_expression_tags,
            subtitle: t.settings_lookup_expression_tags_hint,
            icon: Icons.sell_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.showExpressionTags,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.appModel.prefsRepo.setShowExpressionTags(value);
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          SettingsSwitchItem(
            id: 'lookup.deduplicate_pitch_accents',
            title: t.deduplicate_pitch_accents,
            subtitle: t.settings_lookup_dedup_pitch_hint,
            icon: Icons.filter_alt_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.deduplicatePitchAccents,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.appModel.prefsRepo.setDeduplicatePitchAccents(
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: true,
          ),
          SettingsSwitchItem(
            id: 'lookup.harmonic_frequency',
            title: t.harmonic_frequency,
            subtitle: t.settings_lookup_harmonic_frequency_hint,
            icon: Icons.bar_chart_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.harmonicFrequency,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.appModel.prefsRepo.setHarmonicFrequency(value);
              settingsContext.refresh();
            },
            defaultValue: true,
          ),
          // 对齐 Hoshi Reader Android 的 "Compact Glossaries"。popup.js 的
          // createDictionaryBlock 一直按 window.compactGlossaries 产出紧凑释义 CSS，
          // 但此前没有任何偏好写入那个全局（恒 undefined = 恒关）；这里补上开关。
          SettingsSwitchItem(
            id: 'lookup.compact_glossaries',
            title: t.popup_compact_glossaries,
            subtitle: t.popup_compact_glossaries_hint,
            icon: Icons.compress,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 24),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.compactGlossaries,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.appModel.prefsRepo.setCompactGlossaries(value);
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          // 词典字体原本只能去「外观 · 字体库」里给某款字体勾「词典」用途，词典设置
          // 里找不到入口。这里以词典作用域打开同一个字体库：新加的字体挂到词典、
          // 预览区默认显示词典样张。
          SettingsNavigationItem(
            id: 'lookup.dictionary_font',
            title: t.settings_lookup_dictionary_font_title,
            subtitle: t.lookup_dictionary_font_hint,
            icon: Icons.font_download_outlined,
            onTap: (SettingsContext settingsContext) async {
              await pushSettingsPage(
                settingsContext,
                (_) => const CustomFontsPage(target: FontTarget.dictionary),
              );
              settingsContext.refresh();
            },
          ),
          SettingsNumberItem(
            id: 'lookup.dictionary_font_size',
            title: t.dictionary_font_size,
            // TODO-1353: 提示 Ctrl+滚轮可在查词弹窗内直接缩放（改的就是这个词典
            // 字号，持久化）。
            subtitle: t.dictionary_font_size_zoom_hint,
            icon: Icons.format_size,
            // 弹窗字号与弹窗宽高是同一个取舍（字大了就要更宽的窗），在小说快捷设置
            // 里紧跟尺寸行。
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 5),
            min: 0,
            suffixText: t.unit_pixels,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.dictionaryFontSize,
            resetValue: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.defaultDictionaryFontSize,
            onChanged: (SettingsContext settingsContext, num value) {
              settingsContext.appModel.prefsRepo.setDictionaryFontSize(
                value.toDouble(),
              );
              settingsContext.refresh();
            },
          ),
          // 反馈 2jGkpD-iD6：查词弹窗独立缩放，乘在「界面大小」之上，只缩放弹窗内容
          // （WebView zoom）与弹窗顶栏按钮，不改弹窗盒子尺寸。取值单点
          // AppModel.popupUiScale，所有弹窗宿主共用。schema 项由 MD3 / Apple 两套设置
          // 渲染器共同渲染。松手才提交，免拖动时逐帧写库 + 已开弹窗逐帧重注入。
          SettingsSliderItem(
            id: 'lookup.popup_ui_scale',
            title: t.lookup_popup_ui_scale,
            subtitle: t.lookup_popup_ui_scale_hint,
            icon: FushiIcons.zoomIn,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 6),
            min: kPopupUiScaleMin,
            max: kPopupUiScaleMax,
            divisions: kPopupUiScaleDivisions,
            label: (double value) => '${(value * 100).round()}%',
            titleReadout: true,
            commitOnRelease: true,
            defaultValue: kPopupUiScaleDefault,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.popupUiScale,
            onChanged: (SettingsContext settingsContext, double value) async {
              await settingsContext.appModel.prefsRepo.setPopupUiScale(value);
              settingsContext.refresh();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'lookup.section.audio',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_lookup_section_audio,
        items: <SettingsItem>[
          // 「管理音频来源」抽成共享 builder：查词分类与 Fushi 互联分类都引用同一份
          // 定义（互联音频源 fushiRemote 就在该对话框里管，故互联分类也提供入口）。
          buildManageAudioSourcesItem(),
          SettingsSwitchItem(
            id: 'lookup.auto_read_on_lookup',
            title: t.auto_read_on_lookup,
            subtitle: t.settings_lookup_auto_read_hint,
            icon: Icons.record_voice_over_outlined,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 10),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.autoReadOnLookup,
            onChanged: (SettingsContext settingsContext, bool value) {
              settingsContext.readerSource.toggleAutoReadOnLookup();
              notifyReaderSettingsChanged(settingsContext);
            },
            defaultValue: true,
          ),
          SettingsSliderItem(
            id: 'lookup.audio_volume',
            title: t.lookup_audio_volume,
            subtitle: t.settings_lookup_audio_volume_hint,
            icon: Icons.volume_up_outlined,
            // 拖动只跟手预览、松手提交一次：逐 tick 写穿会每帧写库 + 推正文
            // WebView 重注样式 / 重建阅读器页，Android 上压着平台视图拖动掉帧。
            commitOnRelease: true,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 11),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.lookupAudioVolume.toDouble(),
            min: 0,
            max: 100,
            // 与有声书音量行（AudiobookVolumeSlider）同款粒度契约：拖动 1% 一档
            // （0–100% 共 100 档），键盘 / 手柄左右键 5% 一步（step 与档位解
            // 耦——按键也走 1% 的话 0–100% 要按 100 下），标题带实时百分比读数。
            divisions: 100,
            step: 5,
            titleReadout: true,
            label: (double value) => '${value.round()}%',
            onChanged: (SettingsContext settingsContext, double value) async {
              await settingsContext.readerSource.setLookupAudioVolume(value);
              notifyReaderSettingsChanged(settingsContext);
            },
            defaultValue: 100,
          ),
          SettingsSwitchItem(
            id: 'lookup.audio_duck_others',
            applicability: learningAudioDuckingApplicability,
            title: t.lookup_audio_duck_others,
            subtitle: t.lookup_audio_duck_others_hint,
            icon: Icons.volume_down_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.prefs.get(kLearningAudioDuckOthersPref),
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.prefs.set(
                kLearningAudioDuckOthersPref,
                value,
              );
              settingsContext.refresh();
            },
            defaultValue: false,
          ),
          SettingsSwitchItem(
            id: 'lookup.pause_on_lookup',
            title: t.pause_on_lookup,
            subtitle: t.settings_lookup_pause_on_lookup_hint,
            icon: Icons.pause_circle_outline,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 12),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.pauseOnLookup,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.readerSource.setPauseOnLookup(value: value);
              notifyReaderSettingsChanged(settingsContext);
            },
            defaultValue: true,
          ),
          // 查词暂停后关弹窗从被查词那句的句首重播（而非原地续播）；只在「查词时暂停」
          // 开着时有意义，关掉暂停就隐藏。
          SettingsSwitchItem(
            id: 'lookup.restart_sentence_after_lookup',
            title: t.lookup_resume_restart_sentence,
            subtitle: t.lookup_resume_restart_sentence_hint,
            icon: FushiIcons.replay,
            visibleParentId: 'lookup.pause_on_lookup',
            visible: (SettingsContext settingsContext) =>
                settingsContext.readerSource.pauseOnLookup,
            reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 16),
            value: (SettingsContext settingsContext) =>
                settingsContext.readerSource.restartSentenceAfterLookup,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.readerSource.setRestartSentenceAfterLookup(
                value: value,
              );
              notifyReaderSettingsChanged(settingsContext);
            },
            defaultValue: false,
          ),
        ],
      ),
      SettingsSection(
        id: 'lookup.section.popup',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_lookup_section_popup,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'lookup.popup.open',
            title: t.settings_lookup_popup_title,
            subtitle: t.settings_lookup_popup_summary,
            icon: FushiIcons.pictureInPicture,
            child: buildLookupPopupDestination,
          ),
        ],
      ),
      // 应用外查词（全局热键 / 悬浮窗）只有桌面端有：抓取上下文、辅助功能授权、
      // app 外查词窗尺寸与防截屏都只作用于那个独立窗口，集中放一处。默认收起。
      _lookupOutsideAppSection(),
      // 文本钩子：接收 Textractor / mpv / agent 推来的文本并查词。
      SettingsSection(
        id: 'lookup.section.integrations',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_section_lookup_integrations,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'lookup.texthooker',
            title: t.texthooker_enabled,
            subtitle: t.texthooker_enabled_hint,
            icon: Icons.sensors_outlined,
            defaultValue: false,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.texthookerEnabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setTexthookerEnabled(
                value,
              );
              if (value) {
                TexthookerWsClientManager.instance.start(
                  settingsContext.appModel.prefsRepo.texthookerUrls,
                );
              } else {
                await TexthookerWsClientManager.instance.stop();
              }
              settingsContext.refresh();
            },
          ),
          // 要连的端点。此前只能用写死的三个默认端口，LunaTranslator 这类把 WS 输出挂在
          // 路径上的服务端（/api/ws/text/origin）根本连不上，诊断页只会一直「重连」。
          SettingsTextItem(
            id: 'lookup.texthooker_urls',
            title: t.texthooker_urls,
            subtitle: t.texthooker_urls_hint,
            icon: FushiIcons.link,
            visibleParentId: 'lookup.texthooker',
            visible: (SettingsContext settingsContext) =>
                settingsContext.prefs.texthookerEnabled,
            placeholder: TexthookerWsClient.defaultUrls.join(', '),
            keyboardType: TextInputType.url,
            debounce: const Duration(milliseconds: 800),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.texthookerUrls.join(', '),
            resetValue: (SettingsContext settingsContext) =>
                TexthookerWsClient.defaultUrls.join(', '),
            onChanged: (SettingsContext settingsContext, String value) async {
              final List<String> urls = parseTexthookerEndpointInput(value);
              await settingsContext.appModel.prefsRepo.setTexthookerUrls(urls);
              // 开着时按新列表重连；关着时只落盘，下次打开开关自然用新列表。
              if (settingsContext.appModel.prefsRepo.texthookerEnabled) {
                await TexthookerWsClientManager.instance.restart(urls);
              }
              settingsContext.refresh();
            },
          ),
          // 窗口超分**故意不在这里**（BUG-1191）。它是每局游戏才有意义的东西，藏在
          // 「设置 → 查词」里既不好找，也逼着还没启动过任何游戏的用户去决定一个看不见
          // 效果的开关。现在改成第一次真要超分的那一刻当场问
          // （`magpie_upscaling_prompt.dart`），事后在捕获工作台「更多」菜单里改。
          // 加回设置项前请先想清楚它凭什么值得占一个全局条目。
        ],
      ),
    ],
  );
}

SettingsSection _lookupDictBrowseSection() => SettingsSection(
  id: 'lookup.section.dict_browse',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.dict_browse_settings_section,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_lookupDictBrowseSection(), c),
  items: <SettingsItem>[
    SettingsSegmentedItem<DictionaryPageMode>(
      id: 'lookup.dict_browse_open_mode',
      title: t.dict_browse_open_mode_title,
      subtitle: t.dict_browse_open_mode_hint,
      icon: FushiIcons.books,
      options: <SettingsSegmentOption<DictionaryPageMode>>[
        SettingsSegmentOption<DictionaryPageMode>(
          value: DictionaryPageMode.lookup,
          label: t.dict_browse_mode_lookup,
        ),
        SettingsSegmentOption<DictionaryPageMode>(
          value: DictionaryPageMode.browse,
          label: t.dict_browse_mode_browse,
        ),
      ],
      selected: (SettingsContext c) => c.prefs.dictBrowseOpenMode,
      onChanged: (SettingsContext c, DictionaryPageMode value) async {
        await c.prefs.setDictBrowseOpenMode(value);
        c.refresh();
      },
      defaultValue: DictionaryPageMode.lookup,
    ),
    SettingsSegmentedItem<String>(
      id: 'lookup.dict_browse_default_dictionary',
      dropdown: true,
      title: t.dict_browse_default_dictionary,
      icon: FushiIcons.dictionary,
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: '',
          label: t.dict_browse_default_dictionary_auto,
        ),
      ],
      optionsBuilder: (SettingsContext c) => <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: '',
          label: t.dict_browse_default_dictionary_auto,
        ),
        for (final Dictionary d
            in c.ref.read(dictionaryRepositoryProvider).dictionaries)
          // 本机导入都以 formatKey 'yomichan' 落库，认不出 MDX；列出全部
          // 词条词典，选了不能翻阅的就退回「按词典顺序的第一本」。
          if (d.type == DictionaryType.term)
            SettingsSegmentOption<String>(
              value: d.name,
              label: d.effectiveDisplayName,
            ),
      ],
      selected: (SettingsContext c) => c.prefs.dictBrowseDefaultDictionary,
      onChanged: (SettingsContext c, String value) async {
        await c.prefs.setDictBrowseDefaultDictionary(value);
        c.refresh();
      },
      defaultValue: '',
    ),
  ],
);

SettingsSection _lookupPageSection() => SettingsSection(
  id: 'lookup.section.lookup_page',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_lookup_section_lookup_page,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_lookupPageSection(), c),
  items: <SettingsItem>[
    SettingsSwitchItem(
      id: 'lookup.auto_search',
      title: t.auto_search,
      subtitle: t.settings_lookup_auto_search_hint,
      icon: Icons.manage_search_outlined,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.autoSearchEnabled,
      onChanged: (SettingsContext settingsContext, bool value) {
        settingsContext.appModel.prefsRepo.setAutoSearchEnabled(value);
        settingsContext.refresh();
      },
      defaultValue: true,
    ),
    // 一等数字项：负值经 min:0 夹取（旧散装字段把负值回退成默认值——语义
    // 收敛为「非负」，正常正值写穿完全一致）。解析失败不写（新数字项契约）。
    SettingsNumberItem(
      id: 'lookup.auto_search_debounce_delay',
      title: t.auto_search_debounce_delay,
      subtitle: t.settings_lookup_debounce_hint,
      icon: Icons.timer_outlined,
      visibleParentId: 'lookup.auto_search',
      visible: (SettingsContext settingsContext) =>
          settingsContext.prefs.autoSearchEnabled,
      integer: true,
      min: 0,
      suffixText: t.unit_milliseconds,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.searchDebounceDelay,
      resetValue: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.defaultSearchDebounceDelay,
      onChanged: (SettingsContext settingsContext, num value) {
        settingsContext.appModel.prefsRepo.setSearchDebounceDelay(
          value.toInt(),
        );
        settingsContext.refresh();
      },
    ),
    // 反馈 cczhbM7ZOI：进入查词页 / 清空查询时自动弹键盘（BUG-2687 的有意行为）。
    // 默认开（原行为）；关掉后只有点搜索框才聚焦 / 弹键盘。桌面上同一判据管
    // 「自动聚焦」，所以不按平台隐藏。
    SettingsSwitchItem(
      id: 'lookup.page_auto_show_keyboard',
      title: t.lookup_page_auto_show_keyboard,
      subtitle: t.lookup_page_auto_show_keyboard_hint,
      icon: FushiIcons.keyboard,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.lookupPageAutoShowKeyboard,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo.setLookupPageAutoShowKeyboard(
          value,
        );
        settingsContext.refresh();
      },
      defaultValue: true,
    ),
    // 反馈 3D-JH966Kr：查词页结果顶部下拉 = 清空查询回到历史。默认开（原行为），
    // 往上翻结果顶到头被甩回历史的用户可以关掉。
    SettingsSwitchItem(
      id: 'lookup.page_pull_to_clear',
      title: t.lookup_page_pull_to_clear,
      subtitle: t.lookup_page_pull_to_clear_hint,
      icon: FushiIcons.arrowDown,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.lookupPagePullToClear,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo.setLookupPagePullToClear(
          value,
        );
        settingsContext.refresh();
      },
      defaultValue: true,
    ),
    SettingsNumberItem(
      id: 'lookup.maximum_terms',
      title: t.maximum_terms,
      subtitle: t.settings_lookup_maximum_terms_hint,
      icon: Icons.format_list_numbered_outlined,
      integer: true,
      min: 0,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.maximumTerms,
      resetValue: (SettingsContext settingsContext) =>
          settingsContext.appModel.defaultMaximumDictionaryTermsInResult,
      onChanged: (SettingsContext settingsContext, num value) {
        // 不清查词缓存：条数上限本来就在缓存键里（buildSearchCacheKey /
        // buildFfiLookupCacheKey），新值查的是新键，旧键的结果由 LRU 自然淘汰。
        settingsContext.appModel.prefsRepo.setMaximumTerms(value.toInt());
        settingsContext.refresh();
      },
    ),
    // 词典扫描窗口（反馈 ezCjUoU2QM）：查词、整词高亮长度、分词共用一个值
    // （FushiDicts.scanLength 经偏好读取）。改窗口不清任何缓存：查词结果缓存、
    // 弹窗缓存、引擎 isolate 的原始结果缓存、分词缓存的键全都带窗口
    // （scanLengthCacheSuffix / TokenizationService 的键），新窗口查的是新键，
    // 旧窗口的条目由 LRU 自然淘汰。
    SettingsNumberItem(
      id: 'lookup.scan_length',
      title: t.settings_lookup_scan_length_title,
      subtitle: t.settings_lookup_scan_length_hint,
      icon: Icons.straighten_outlined,
      integer: true,
      min: FushiDicts.minScanLength,
      max: FushiDicts.maxScanLength,
      // 显示当前查词语言下的生效值；恢复默认 = 清掉手动设置、回到按语言的
      // 出厂值（英语 32、其余 16），不写死一个数。
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.lookupScanLengthFor(null),
      resetValue: (SettingsContext settingsContext) =>
          FushiDicts.defaultScanLengthFor(
            settingsContext.appModel.effectiveLookupLanguage(),
          ),
      onReset: (SettingsContext settingsContext) async {
        await settingsContext.appModel.prefsRepo.clearLookupScanLength();
      },
      onChanged: (SettingsContext settingsContext, num value) async {
        await settingsContext.appModel.prefsRepo.setLookupScanLength(
          value.toInt(),
        );
        settingsContext.refresh();
      },
    ),
    // 查词输入框希望输入法切到哪种语言。默认未设置 = 不碰用户的系统输入法
    // 状态（桌面端切输入法是改系统全局状态，会漏到别的 app，不该默认开）。
    //
    // 这**不是**「查词的目标语言」：查词流水线语言无关，`targetLanguage` 那个
    // 假抽象已删且有守卫钉着（见 preferences_repository 的 lookupImeLanguage）。
    //
    // 语言选项复用内容语言那份（`kContentLanguageOptions`）——用户要认的是
    // 「哪国语言」，和给书/词典指定语言是同一件事，没必要两套清单。
    SettingsNavigationItem(
      id: 'lookup.ime_language',
      title: t.settings_lookup_ime_language_title,
      // 当前值只能进 titleBuilder（渲染期求值）——塞进 title 会被设置页缓存
      // 成陈旧文案，`settings_schema_cache_test.dart` 钉着这条。
      titleBuilder: (SettingsContext settingsContext) {
        final String current =
            settingsContext.appModel.prefsRepo.lookupImeLanguage;
        final String label = current.isEmpty
            ? t.settings_lookup_ime_language_unset
            : contentLanguageLabelOf(current);
        return '${t.settings_lookup_ime_language_title} · $label';
      },
      subtitle: t.settings_lookup_ime_language_hint,
      icon: Icons.keyboard_alt_outlined,
      onTap: (SettingsContext settingsContext) async {
        final String current =
            settingsContext.appModel.prefsRepo.lookupImeLanguage;
        await showContentLanguagePicker(
          context: settingsContext.context,
          title: t.settings_lookup_ime_language_title,
          description: t.settings_lookup_ime_language_description,
          current: current.isEmpty ? null : current,
          autoDetected: '',
          autoLabel: t.settings_lookup_ime_language_unset,
          onSelected: (String? tag) async {
            await _setLookupImeLanguage(settingsContext, tag ?? '');
            // 选了系统里没装的输入法时说一声。否则用户设完发现「没反应」，
            // 而真正的原因（系统里根本没这个输入法）他无从知道——我们又不该
            // 替他往系统里装一个。
            if (tag == null) return;
            if (await LookupImeChannel.isLanguageAvailable(tag)) return;
            if (!settingsContext.context.mounted) return;
            _showSettingsSnackBar(
              settingsContext,
              t.settings_lookup_ime_language_unavailable,
            );
          },
        );
      },
      cliValue: SettingsCliValue.coded(
        codec: ctlContentLanguageCodec,
        read: (SettingsContext c) =>
            c.ref.read(preferencesRepositoryProvider).lookupImeLanguage,
        write: _setLookupImeLanguage,
      ),
    ),
  ],
);

/// 弹窗外侧的跳转条：上 / 下一本词典、词条，到顶 / 到底（反馈 MDu3nqGVHc）。只有一个词条且
/// 内容放得下时本来就不出现；选「不要」时其余几行收起。
SettingsSection _popupNavSection() {
  bool shown(SettingsContext c) =>
      c.prefs.popupNavDisplay != PopupNavDisplay.off;
  SettingsSwitchItem group(PopupNavGroup group, String title, IconData icon) =>
      SettingsSwitchItem(
        id: group.settingId,
        title: title,
        icon: icon,
        visibleParentId: 'lookup.popup_nav_buttons',
        visible: shown,
        value: (SettingsContext c) => c.prefs.popupNavGroupEnabled(group),
        onChanged: (SettingsContext c, bool value) async {
          await c.prefs.setPopupNavGroupEnabled(group, value);
          c.refresh();
        },
        defaultValue: true,
      );
  return SettingsSection(
    id: 'lookup.section.popup_nav',
    presentation: SettingsSectionPresentation.alwaysExpanded,
    title: t.settings_lookup_section_popup_nav,
    items: <SettingsItem>[
      SettingsSegmentedItem<PopupNavDisplay>(
        id: 'lookup.popup_nav_buttons',
        title: t.popup_nav_buttons,
        subtitle: t.popup_nav_buttons_hint,
        icon: FushiIcons.swapVert,
        reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 8),
        options: <SettingsSegmentOption<PopupNavDisplay>>[
          SettingsSegmentOption<PopupNavDisplay>(
            value: PopupNavDisplay.bar,
            label: t.popup_nav_display_bar,
          ),
          SettingsSegmentOption<PopupNavDisplay>(
            value: PopupNavDisplay.tabs,
            label: t.popup_nav_display_tabs,
          ),
          SettingsSegmentOption<PopupNavDisplay>(
            value: PopupNavDisplay.off,
            label: t.popup_nav_display_off,
          ),
        ],
        selected: (SettingsContext c) => c.prefs.popupNavDisplay,
        // 这一行原来是开关：命令行 / 脚本里按 true / false 写的照旧能用。
        fromSwitch: (bool shown) =>
            shown ? PopupNavDisplay.bar : PopupNavDisplay.off,
        legacyTokens: kPopupNavLegacyDisplayTokens,
        onChanged: (SettingsContext c, PopupNavDisplay value) async {
          await c.prefs.setPopupNavDisplay(value);
          c.refresh();
        },
        defaultValue: PopupNavDisplay.bar,
      ),
      SettingsSegmentedItem<bool>(
        id: 'lookup.popup_nav_left',
        title: t.popup_nav_side,
        icon: FushiIcons.sidebar,
        reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 9),
        visibleParentId: 'lookup.popup_nav_buttons',
        visible: shown,
        options: <SettingsSegmentOption<bool>>[
          SettingsSegmentOption<bool>(
            value: true,
            label: t.popup_nav_side_left,
          ),
          SettingsSegmentOption<bool>(
            value: false,
            label: t.popup_nav_side_right,
          ),
        ],
        selected: (SettingsContext c) => c.prefs.popupNavLeft,
        onChanged: (SettingsContext c, bool value) async {
          await c.prefs.setPopupNavLeft(value);
          c.refresh();
        },
        defaultValue: false,
      ),
      SettingsSliderItem(
        id: kPopupNavSizeSettingId,
        title: t.popup_nav_size,
        subtitle: t.popup_nav_size_hint,
        icon: FushiIcons.zoomIn,
        reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 27),
        visibleParentId: 'lookup.popup_nav_buttons',
        visible: shown,
        min: kPopupNavSizeMin.toDouble(),
        max: kPopupNavSizeMax.toDouble(),
        divisions: (kPopupNavSizeMax - kPopupNavSizeMin) ~/ 10,
        titleReadout: true,
        value: (SettingsContext c) => c.prefs.popupNavSize.toDouble(),
        label: (double value) => '${value.round()}%',
        onChanged: (SettingsContext c, double value) async {
          await c.prefs.setPopupNavSize(value.round());
          c.refresh();
        },
        defaultValue: kPopupNavSizePref.defaultValue.toDouble(),
      ),
      // 在弹窗旁按住跳转条上下拖改的也是它；这里给键盘与触屏一个不用拖的办法。
      SettingsSliderItem(
        id: kPopupNavPositionSettingId,
        title: t.popup_nav_position,
        subtitle: t.popup_nav_position_hint,
        icon: FushiIcons.alignCenterVertical,
        visibleParentId: 'lookup.popup_nav_buttons',
        visible: shown,
        min: 0,
        max: 100,
        divisions: 20,
        titleReadout: true,
        value: (SettingsContext c) => c.prefs.popupNavPosition.toDouble(),
        label: (double value) => '${value.round()}%',
        onChanged: (SettingsContext c, double value) async {
          await c.prefs.setPopupNavPosition(value.round());
          c.refresh();
        },
        defaultValue: kPopupNavPositionPref.defaultValue.toDouble(),
      ),
      group(
        PopupNavGroup.dictionary,
        t.popup_nav_group_dictionary,
        FushiIcons.dictionary,
      ),
      group(PopupNavGroup.entry, t.popup_nav_group_entry, FushiIcons.listView),
      group(PopupNavGroup.end, t.popup_nav_group_end, FushiIcons.swapVert),
    ],
  );
}

SettingsSection _lookupTriggerSection() => SettingsSection(
  id: 'lookup.section.trigger',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_lookup_section_hover,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_lookupTriggerSection(), c),
  items: <SettingsItem>[
    // TODO-861②（移植 Hoshi `07b5c09`）：扫描非日文文本。关闭后选区/查词遇非
    // 日文码点即停（不吃相邻拉丁词/数字）。默认 true = 现状，向后兼容。开着的
    // 阅读器经 notifyReaderSettingsChanged → updateLive 热更新
    // window.scanNonJapaneseText（BUG-2471），不必重进章节。
    SettingsSwitchItem(
      id: 'lookup.scan_non_japanese',
      title: t.scan_non_japanese_text,
      subtitle: t.scan_non_japanese_text_hint,
      icon: Icons.language_outlined,
      // 已经 live 推到开着的阅读器（见上），读小说时遇到夹杂英文的段落就近切。
      reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 21),
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.scanNonJapaneseText,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo.setScanNonJapaneseText(value);
        notifyReaderSettingsChanged(settingsContext);
      },
      defaultValue: true,
    ),
    // TODO-756b：“鼠标悬停即自动查词”。开启后无需按住 Shift，鼠标悬停在字幕/正文
    // 字符上即查词（与 TODO-756a 的 Shift-悬停同链路）；关闭退回 756a 的 Shift+悬停。
    // 悬停是桌面鼠标行为、移动端无 OS hover，故仅桌面显示（DesktopLookupService.isDesktop）。
    SettingsSwitchItem(
      id: 'lookup.hover_auto_lookup',
      title: t.hover_auto_lookup,
      subtitle: t.hover_auto_lookup_hint,
      icon: Icons.ads_click_outlined,
      visible: (SettingsContext settingsContext) =>
          DesktopLookupService.isDesktop,
      reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 15),
      value: (SettingsContext settingsContext) =>
          settingsContext.readerSource.hoverAutoLookup,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.readerSource.setHoverAutoLookup(value: value);
        // galgame Hook 台词浮窗是独立 native 窗口，读不到 Dart 侧偏好：不 live
        // 推一次，用户得关掉浮窗重开才生效（阅读器 / 视频页由
        // notifyReaderSettingsChanged 覆盖，浮窗不在那条链路上）。
        await GalHookTextOverlayController.instance
            .applyHoverAutoLookupFromPreferences();
        notifyReaderSettingsChanged(settingsContext);
      },
      defaultValue: false,
    ),
    // 悬停查词按住哪个键（浏览器扩展 / Yomitan 同款可选）。与上面的「悬停即查词」
    // 并存：那个开着就不用按键。
    SettingsSegmentedItem<String>(
      id: 'lookup.hover_lookup_modifier',
      dropdown: true,
      title: t.hover_lookup_modifier,
      subtitle: t.hover_lookup_modifier_hint,
      icon: FushiIcons.keyboard,
      visible: (SettingsContext settingsContext) =>
          DesktopLookupService.isDesktop,
      reader: const ReaderPlacement(group: ReaderGroup.lookup, order: 26),
      options: <SettingsSegmentOption<String>>[
        for (final HoverLookupModifier m in HoverLookupModifier.values)
          SettingsSegmentOption<String>(value: m.storageKey, label: m.label),
      ],
      selected: (SettingsContext settingsContext) =>
          settingsContext.readerSource.hoverLookupModifier.storageKey,
      onChanged: (SettingsContext settingsContext, String value) async {
        await settingsContext.readerSource.setHoverLookupModifier(
          HoverLookupModifier.fromStorage(value),
        );
        notifyReaderSettingsChanged(settingsContext);
      },
      defaultValue: HoverLookupModifier.shift.storageKey,
    ),
    // 悬停查词的收尾动作：鼠标离开字幕与查词浮层即自动关浮层 + 恢复播放，免去
    // 「再点一下空白」。只作用于悬停发起的查词会话（点击查词不受影响），故与上面
    // 的悬停开关同组、同走桌面门控（移动端无 OS hover，这条永远不会触发）。
    SettingsSwitchItem(
      id: 'lookup.resume_on_lookup_leave',
      title: t.lookup_hover_leave_resume,
      subtitle: t.lookup_hover_leave_resume_hint,
      icon: Icons.play_circle_outline,
      visible: (SettingsContext settingsContext) =>
          DesktopLookupService.isDesktop,
      // 不投影进阅读器快捷设置（无 ReaderPlacement）：这条只管视频页悬停查词的
      // 收尾，阅读器正文没有「继续播放」可言。
      value: (SettingsContext settingsContext) =>
          settingsContext.readerSource.resumeOnLookupLeave,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.readerSource.setResumeOnLookupLeave(value: value);
        notifyReaderSettingsChanged(settingsContext);
      },
      defaultValue: true,
    ),
  ],
);

SettingsSection _lookupOutsideAppSection() => SettingsSection(
  id: 'lookup.section.outside_app',
  presentation: SettingsSectionPresentation.collapsed,
  title: t.settings_lookup_section_outside_app,
  footer: t.settings_lookup_outside_app_footer,
  summaryBuilder: (SettingsContext c) =>
      settingsSectionModifiedSummary(_lookupOutsideAppSection(), c),
  items: <SettingsItem>[
    // TODO-1030 M0：全局查词（应用外）抓取选中文本周围上下文句。开启后按热键
    // 查词时，除选中词外还经 UI Automation 读取前台应用选区前后各约 600 字，裁出
    // 当前句在弹窗展示（Yomitan {sentence} 风格）。隐私敏感——读前台应用文本，
    // 默认关闭；关闭时只用剪贴板拿到的纯选中串（现状）。三个桌面端都有对应能力
    // （Windows UIA / macOS AX / Linux AT-SPI），故仅桌面
    // （DesktopLookupService.isDesktop）显示。
    SettingsSwitchItem(
      id: 'lookup.global_context_capture',
      title: t.global_context_capture,
      subtitle: t.global_context_capture_hint,
      icon: Icons.short_text_outlined,
      visible: (SettingsContext settingsContext) =>
          DesktopLookupService.isDesktop,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.globalContextCaptureEnabled,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo.setGlobalContextCaptureEnabled(
          value,
        );
        settingsContext.refresh();
      },
      defaultValue: false,
    ),
    // macOS：读取 / 复制其它应用的选区（AX 读选区、合成 ⌘C）都要「辅助功能」
    // 授权；未授权时旧行为会退化为只查当前剪贴板文本。设置页和第一次
    // 明确触发全局查词时会弹系统授权提示，应用启动时不主动打扰用户。
    SettingsActionItem(
      id: 'lookup.accessibility_permission',
      title: t.lookup_accessibility_permission_request,
      subtitle: t.lookup_accessibility_permission_hint,
      icon: Icons.accessibility_new_outlined,
      visible: (SettingsContext settingsContext) =>
          SelectionCapture.needsAccessibilityTrust,
      cli: SettingsCliAction(
        run: (SettingsContext c, Map<String, String> args) async =>
            <String, Object?>{
              'trusted': await SelectionCapture.requestAccessibilityTrust(),
            },
      ),
      onTap: (SettingsContext settingsContext) async {
        final bool trusted = await SelectionCapture.requestAccessibilityTrust();
        _showSettingsSnackBar(
          settingsContext,
          trusted
              ? t.lookup_accessibility_permission_granted
              : t.lookup_accessibility_permission_missing,
        );
      },
    ),
    // 弹窗尺寸精细化：app 外覆盖查词窗独立尺寸开关 + 仅在开启时展示的宽/高滑杆。
    // 关闭时跟随上面的 app 内最大宽高（overlayLookupEffectiveSize 解析）。
    SettingsSwitchItem(
      id: 'lookup.overlay_lookup_independent_size',
      title: t.overlay_lookup_independent_size,
      subtitle: t.overlay_lookup_independent_size_hint,
      icon: Icons.open_in_new_outlined,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.overlayLookupIndependentSize,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo
            .setOverlayLookupIndependentSize(value);
        settingsContext.refresh();
      },
      defaultValue: false,
    ),
    SettingsSliderItem(
      id: 'lookup.overlay_lookup_max_width',
      titleReadout: true,
      title: t.overlay_lookup_max_width,
      icon: Icons.open_in_full_outlined,
      min: 250,
      max: 2000,
      divisions: 175,
      visibleParentId: 'lookup.overlay_lookup_independent_size',
      visible: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.overlayLookupIndependentSize,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.overlayLookupMaxWidth,
      label: (double value) => value.round().toString(),
      onChanged: (SettingsContext settingsContext, double value) {
        settingsContext.appModel.prefsRepo.setOverlayLookupMaxWidth(value);
        settingsContext.refresh();
      },
      defaultValue: kLookupPopupDefaultWidth,
    ),
    SettingsSliderItem(
      id: 'lookup.overlay_lookup_max_height',
      titleReadout: true,
      title: t.overlay_lookup_max_height,
      icon: Icons.height_outlined,
      min: 200,
      max: 1600,
      divisions: 140,
      visibleParentId: 'lookup.overlay_lookup_independent_size',
      visible: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.overlayLookupIndependentSize,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.overlayLookupMaxHeight,
      label: (double value) => value.round().toString(),
      onChanged: (SettingsContext settingsContext, double value) {
        settingsContext.appModel.prefsRepo.setOverlayLookupMaxHeight(value);
        settingsContext.refresh();
      },
      defaultValue: kLookupPopupDefaultHeight,
    ),
    // 防截屏（用户诉求）：桌面查词浮窗经 native
    // SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE) 从截图/录屏/串流中
    // 排除。默认关（用户要求，2026-07）。Windows / macOS 有，X11 没有（canBlockCapture）。
    // 写穿 pref（存储键沿用历史名 clipboard_panel_block_capture）后经
    // GlobalLookupController.applyBlockCapture 即时重应用到覆盖窗；native 侧
    // 记值并在窗口重建后自动重加，不新起并行机制。
    SettingsSwitchItem(
      id: 'lookup.block_capture',
      title: t.lookup_block_capture,
      subtitle: t.lookup_block_capture_hint,
      icon: Icons.shield_outlined,
      visible: (SettingsContext settingsContext) =>
          GlobalLookupController.canBlockCapture,
      value: (SettingsContext settingsContext) =>
          settingsContext.appModel.prefsRepo.lookupBlockCapture,
      onChanged: (SettingsContext settingsContext, bool value) async {
        await settingsContext.appModel.prefsRepo.setLookupBlockCapture(value);
        await GlobalLookupController.instance.applyBlockCapture(value);
        settingsContext.refresh();
      },
      defaultValue: false,
    ),
  ],
);

/// 「管理音频来源」配置项。查词分类与 Fushi 互联分类共享同一份定义（单一真相源）：
/// 音频来源对话框统管远端(含互联 fushiRemote)/本地音频源，逻辑上与互联相关，故两处
/// 都用同一入口。id 沿用 `lookup.` 前缀（历史命名，非持久化 key，两处同 id 无冲突——
/// 覆盖遍历按 `<destId>/<title>` 去重，action 型行不产生持久化断言）。
SettingsItem buildManageAudioSourcesItem() {
  return SettingsActionItem(
    id: 'lookup.audio_sources',
    title: t.manage_audio_sources,
    subtitle: t.settings_lookup_audio_sources_hint,
    icon: Icons.volume_up_outlined,
    // 对话框的主视图 = 当前来源列表；增删改 / 启停 / 排序走
    // `config items lookup.audio_sources.items`，重置 / 本地子来源见
    // ops/settings_flow_ops_dialogs.dart（同一套 audio_sources_cli.dart）。
    cli: SettingsCliAction(
      run: (SettingsContext c, Map<String, String> _) async =>
          <String, Object?>{'sources': listAudioSourcesForCli(c.appModel)},
    ),
    onTap: (SettingsContext settingsContext) {
      return showAudioSourcesManagerDialog(
        context: settingsContext.context,
        appModel: settingsContext.appModel,
        onLocalSourcesEdited: settingsContext.refresh,
      );
    },
  );
}

/// 打开「管理音频来源」对话框的共享编排入口：设置项（查词/互联两分类）与新手引导
/// 共用同一份实现（单一真相源）。不依赖 [SettingsContext]，任何持有 [BuildContext]
/// 的调用点都能用；[onLocalSourcesEdited] 在「编辑本地子来源」对话框关闭后回调
/// （设置页用它触发 schema 刷新，向导不需要可不传）。
Future<void> showAudioSourcesManagerDialog({
  required BuildContext context,
  required AppModel appModel,
  VoidCallback? onLocalSourcesEdited,
}) {
  final LocalAudioManager localAudio = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(localAudioProvider);
  final Map<String, List<LocalAudioSourcePref>> replacementPrefs =
      <String, List<LocalAudioSourcePref>>{};
  Future<AudioSourceConfig?> pickLocalDb(bool reference) async {
    // BUG-1667：本地音频库曾是全 app 唯一还在用裸 `FilePicker.pickFiles()`
    // 的大文件导入入口，偏偏承载体积最大的文件（Yomitan 本地音频服务器的
    // android.db 常见 1~6 GB）。安卓上 file_picker 会先把整份文件同步复制进
    // app cache 再返回缓存路径，随后 `importFile` 又复制一份进库目录 →
    // 峰值需要 **2 倍库体积的内部存储**，6 GB 的库要 12 GB，且全程只有一个
    // 转圈、无进度无取消，多数手机直接失败或看起来永久卡死 = 「安卓上用
    // android.db 配本地音频怎么都跑不通」。视频/书/有声书/漫画/字幕/制卡音频
    // 早已统一走 [pickRealFilePathDetailed]（安卓 SAF 解析真实路径、零复制），
    // 这条是最后的漏网。
    final PickedFilePath? picked;
    try {
      picked = await pickRealFilePathDetailed(
        context: context,
        appModel: appModel,
      );
    } on PickedFileWithoutPathException catch (e) {
      // BUG-446：平台交回了条目却没给可用 path（只回 bytes）**不是取消**，
      // 是失败。记完整诊断（含条目数）后显式抛出，交给上层弹可见反馈——
      // 静默返回会让用户以为自己没选中，真因全丢。
      ErrorLogService.instance.log(
        'AudioSourcesDialog.pickLocalDb',
        'unexpected file selection: count=${e.count}, pathNull=true',
      );
      throw Exception(
        'picked audio db has no file path (platform '
        'returned bytes without a path)',
      );
    }
    // 用户取消选择：返回 null，正常无声返回（不是失败）。
    if (picked == null) return null;
    // 引用只在**事实上拿到用户真实路径**时才成立（BUG-1667）。安卓未授予
    // 全文件访问时降级回 file_picker，拿到的是 app cache 临时副本——引用它
    // 等于引用一个清缓存就消失的文件，必须落回复制，并告诉用户为什么。
    final bool canReference = picked.isRealPath;
    if (reference && !canReference && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.local_audio_reference_unavailable)),
      );
    }
    final LocalAudioDbEntry entry = await localAudio.importFile(
      picked.path,
      displayName: await suggestLocalAudioDisplayName(picked.path),
      reference: reference && canReference,
    );
    return AudioSourceConfig.localAudio(
      label: entry.displayName,
      path: entry.path,
      enabled: true,
    );
  }

  return showAppDialog(
    context: context,
    builder: (_) => AudioSourcesDialog(
      sources: List<AudioSourceConfig>.from(appModel.audioSourceConfigs),
      // 本地音频源是跨设备同步的共享池（__local_audio__）：移除一个源默认传播删除
      // （syncEverywhere），接收设备仍会逐条确认后才删本地，用户控制在接收端保留。
      // 列表编辑式 UX 无单条删除确认时机，故不在源端逐条弹选择。
      onSave: (List<AudioSourceConfig> next) => appModel.setAudioSourceConfigs(
        next,
        sourcesByPath: replacementPrefs,
        scope: DeleteScope.syncEverywhere,
      ),
      isLocalDbAvailable: localAudio.isAvailable,
      onPickLocalDb: pickLocalDb,
      onReplaceLocalDb: (String oldPath) async {
        final AudioSourceConfig? replacement = await pickLocalDb(false);
        if (replacement != null) {
          replacementPrefs[replacement.path!] = localAudio.sourcesFor(oldPath);
        }
        return replacement;
      },
      onEditLocalSources: (String path) async {
        await showAppDialog(
          context: context,
          builder: (_) => LocalAudioSourcesDialog(
            dbPath: path,
            savedPrefs: localAudio.sourcesFor(path),
            listSources: () => localAudio.listSources(path),
            onApply: (List<LocalAudioSourcePref> prefs) =>
                appModel.setLocalAudioDbSources(path, prefs),
          ),
        );
        onLocalSourcesEdited?.call();
      },
    ),
  );
}

/// 「词典服务器」：远端词典查词由每台已配对服务器自己的「用这台服务器查词典」开关
/// 决定（用户拍板 2026-11-09 删掉了重复的全局「远程查词」开关，总闸是派生值
/// `AppModel.remoteLookupEnabled`）。这里只剩一行指路：副标题报在用的服务器，点进
/// 「互联 › 配对与设备」去拨开关（[openInterconnectPairingPage]）。
///
/// id 沿用 `lookup.remote_lookup`（非持久化 key）：互联分类「相关设置」那行靠它定位
/// 到本行。导航行不进控制通道的设置索引（`ctl_settings_routes` 只收值 / 动作 /
/// 状态行），本行本来也没有值可读写。互联模块被关掉时互联分类整条不渲染，本行随之
/// 隐藏（点进去的页会立刻退回）。
SettingsItem buildRemoteDictionaryLookupItem() {
  return SettingsNavigationItem(
    id: 'lookup.remote_lookup',
    title: t.lookup_dictionary_servers,
    subtitleBuilder: (SettingsContext settingsContext) =>
        remoteDictionaryServersSummary(
          settingsContext.appModel.pairedFushiClientUrls,
        ),
    icon: Icons.hub_outlined,
    showIcon: true,
    requiresModules: const <ModuleId>[ModuleId.sync],
    onTap: (SettingsContext settingsContext) async {
      await openInterconnectPairingPage(settingsContext);
      await settingsContext.appModel.refreshPairedFushiClientUrls();
      settingsContext.refresh();
    },
  );
}

/// 查词输入法语言的唯一写入（[tag] 空串 = 未设置）：选择器与控制通道（`config
/// set lookup.ime_language`）都调它。原生查词界面（Android 悬浮 / 弹窗词典的
/// EditText）读的是这份持久化值，它们可能在任何 Flutter 查词页面打开之前就被
/// 拉起，所以同步持久化给原生侧。
Future<void> _setLookupImeLanguage(
  SettingsContext settingsContext,
  String tag,
) async {
  await settingsContext.ref
      .read(preferencesRepositoryProvider)
      .setLookupImeLanguage(tag);
  await LookupImeChannel.persistForNativeSurfaces(tag.isEmpty ? null : tag);
  settingsContext.refresh();
}
