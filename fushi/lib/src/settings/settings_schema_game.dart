import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'package:fushi/src/lookup/gal_ingame_lookup_controller.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart'
    show kLookupPopupDefaultHeight, kLookupPopupDefaultWidth;
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/lookup/gal_hook_overlay_palette.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_hook_text_style_presets.dart';
import 'package:fushi/src/lookup/gal_hook_text_style_presets_page.dart';
import 'package:fushi/src/lookup/gal_line_tts.dart';
import 'package:fushi/src/lookup/gal_line_tts_settings_page.dart';
import 'package:fushi/src/lookup/gal_line_tts_voice_overrides_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/game_shared.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/overlay_color_setting_item.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/playback_speed.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/platform/host_platform.dart';

/// 「游戏」一级设置分类（审计 K / Phase 3.12：游戏域此前没有任何 destination，
/// 游戏库 / 捕获工作台 / 兼容性诊断从设置主页既不可达也不可搜）。
///
/// 三条导航项直达 games 顶层 tab 的对应子区：不 push 第二份页面实例（捕获工作台
/// 持有 Hook 会话，[TexthookerPage] 由 [HomeGamePage] 的 IndexedStack 保态），
/// 而是复用既有跳转真相源——`homeShellTabNotifier` 切 tab + `gameSectionNotifier`
/// 选子区（与原生 Hook 浮窗 `openWorkbench` / 首页 dashboard 卡片同一条路径）。
///
/// 门控：与 games 顶层 tab 完全一致——同一个 `ModuleId.games`。Windows-only 的平台
/// 判据（galgame 引擎-hook 注入）已收进 `ModuleId.availableOn`，与用户在设置 → 外观
/// → 功能模块里的意愿一并合成为 `moduleVisibility`；此处不再另判平台，否则又是一份
/// 会漂移的抄件。非 Windows 平台、或用户关掉游戏模块时，整个分类不可见、不进搜索索引。
///
/// 浏览器扩展页不属于游戏域（它是 Fushi API 的桌面扩展安装助手），其搜索入口登记在
/// 「本机服务」分类（settings_schema_local_services 的 `local_services.browser_extension`），
/// 不在此处。
/// 台词 TTS 设置项拿控制器的唯一入口：先接上偏好来源（浮窗可能没启动，见
/// [GalHookTextOverlayController.attachLineTtsPreferences]）。
GalHookTextOverlayController _lineTtsController(
  SettingsContext settingsContext,
) =>
    GalHookTextOverlayController.instance
      ..attachLineTtsPreferences(settingsContext.appModel.prefsRepo);

SettingsDestination buildGameDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.game,
    title: t.nav_game,
    summary: t.settings_destination_game_summary,
    // 图标与底栏 / 侧栏同一真值（homeNavItemFor），不在设置里另写一份。
    icon: homeNavItemFor(HomeTab.games).icon,
    // 本分类的三条导航项与全部配置都属于本机 galgame 库（hook / 捕获工作台 /
    // 兼容性诊断）；非 Windows 的 games 模块是串流接收端，这里一条都用不上。
    // games 模块的门由 id 派生（[SettingsDestination.isVisible]），这里只叠形态。
    visible: (SettingsContext c) =>
        c.appModel.gamesModuleForm == GamesModuleForm.localLibrary,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'game.section.library',
        title: t.settings_game_library_section_title,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'game.library',
            title: t.game_library,
            subtitle: t.settings_game_library_nav_subtitle,
            icon: FushiIcons.game,
            showIcon: true,
            onTap: (SettingsContext settingsContext) {
              homeShellTabNotifier.value = HomeTab.games;
              gameSectionNotifier.value = GameSection.library;
            },
          ),
          SettingsNavigationItem(
            id: 'game.capture_workspace',
            title: t.game_capture_workbench,
            subtitle: t.settings_game_capture_workbench_subtitle,
            icon: FushiIcons.audio,
            showIcon: true,
            onTap: (SettingsContext settingsContext) {
              homeShellTabNotifier.value = HomeTab.games;
              gameSectionNotifier.value = GameSection.monitor;
            },
          ),
          SettingsNavigationItem(
            id: 'game.diagnostics',
            title: t.game_diagnostics,
            subtitle: t.settings_game_diagnostics_subtitle,
            icon: FushiIcons.hub,
            showIcon: true,
            onTap: (SettingsContext settingsContext) {
              homeShellTabNotifier.value = HomeTab.games;
              gameSectionNotifier.value = GameSection.diagnostics;
            },
          ),
        ],
      ),
      // 要用户自备凭据的资料源：默认关；开关开着且凭据填全才参与「刮削资料」，否则游戏名
      // 不会发出去。凭据只存本机（偏好登记成凭据）。其余资料源不需要凭据，没有设置项。
      SettingsSection(
        id: 'game.section.metadata_sources',
        title: t.settings_game_metadata_sources_section_title,
        footer: t.settings_game_metadata_sources_footer,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'game.galgame_igdb_enabled',
            title: t.game_metadata_igdb_enabled,
            subtitle: t.game_metadata_igdb_enabled_hint,
            icon: FushiIcons.cloud,
            defaultValue: false,
            value: (SettingsContext c) => c.prefs.galgameIgdbEnabled,
            onChanged: (SettingsContext c, bool v) async {
              await c.prefs.setGalgameIgdbEnabled(v);
              c.refresh();
            },
          ),
          SettingsTextItem(
            id: 'game.galgame_igdb_client_id',
            title: t.game_metadata_igdb_client_id,
            subtitle: t.game_metadata_igdb_client_id_hint,
            icon: FushiIcons.key,
            secret: true,
            value: (SettingsContext c) => c.prefs.galgameIgdbClientId,
            onChanged: (SettingsContext c, String v) =>
                c.prefs.setGalgameIgdbClientId(v),
          ),
          SettingsTextItem(
            id: 'game.galgame_igdb_client_secret',
            title: t.game_metadata_igdb_client_secret,
            subtitle: t.game_metadata_igdb_client_secret_hint,
            icon: FushiIcons.key,
            secret: true,
            value: (SettingsContext c) => c.prefs.galgameIgdbClientSecret,
            onChanged: (SettingsContext c, String v) =>
                c.prefs.setGalgameIgdbClientSecret(v),
          ),
          SettingsSwitchItem(
            id: 'game.galgame_steamgriddb_enabled',
            title: t.game_metadata_steamgriddb_enabled,
            subtitle: t.game_metadata_steamgriddb_enabled_hint,
            icon: FushiIcons.cloud,
            defaultValue: false,
            value: (SettingsContext c) => c.prefs.galgameSteamGridDbEnabled,
            onChanged: (SettingsContext c, bool v) async {
              await c.prefs.setGalgameSteamGridDbEnabled(v);
              c.refresh();
            },
          ),
          SettingsTextItem(
            id: 'game.galgame_steamgriddb_api_key',
            title: t.game_metadata_steamgriddb_api_key,
            subtitle: t.game_metadata_steamgriddb_api_key_hint,
            icon: FushiIcons.key,
            secret: true,
            value: (SettingsContext c) => c.prefs.galgameSteamGridDbApiKey,
            onChanged: (SettingsContext c, String v) =>
                c.prefs.setGalgameSteamGridDbApiKey(v),
          ),
        ],
      ),
      // 游戏内查词属于**游戏**域，不是查词域：它改变的是「这一局游戏里点字会发生
      // 什么」，与阅读器/视频/剪贴板那几路查词共用引擎但不共用触发面。放在查词分类
      // 里，用户要在游戏跑着的时候去另一个分类翻开关，找不到是必然的。
      SettingsSection(
        id: 'game.section.ingame_lookup_card',
        title: t.settings_game_ingame_lookup_card_section_title,
        // 准入是 hook **异步**报上来的：本分组自己订阅它（副标题原因与「复制
        // 哈希」行的显隐随之刷新），开着设置页启动游戏也能看到。
        liveListenable: (_) => GalIngameLookupController.instance.admission,
        items: <SettingsItem>[
          // 游戏内查词：命中的字直接在**游戏渲染树内部**弹出词典卡片
          // （不抢焦点、不 alt-tab、跟随全屏与窗口变换）。传感器按引擎逐个做，
          // 不是所有引擎都有——本局能不能用由 hook 报上来的准入状态说了算。
          SettingsSwitchItem(
            id: 'game.ingame_lookup',
            title: t.gal_hook_ingame_lookup,
            subtitle: t.gal_hook_ingame_lookup_hint,
            // 准入把本局挡住时副标题换成原因；其余状态（含 unknown）回落静态说明。
            //
            // 🔴 **不置灰**，哪怕本局明确用不了。这个开关是**全局偏好**（用户意图），
            // 准入是**当前这一局的能力**，两者正交。拿后者去禁用前者会造出一个很蠢的
            // 状态：默认值是 true，所以"引擎不支持"时用户看到的是一个被锁死在 ON 上、
            // 想关也关不掉的开关——而他此刻最可能想做的恰恰是把它关掉。能力信息属于
            // 副标题，不属于可交互性。
            subtitleBuilder: (_) => _ingameLookupBlockedReason(),
            icon: FushiIcons.lookup,
            defaultValue: PreferencesRepository.galIngameLookupEnabledDefault,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galIngameLookupEnabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setGalIngameLookupEnabled(value);
              // 与台词浮窗字号同款纪律：写完 pref 立刻推给编排器，否则开关只落了盘，
              // 本局游戏里不生效（要退出重进一局）。
              await GalHookTextOverlayController.instance
                  .applyIngameLookupEnabledFromPreferences();
              settingsContext.refresh();
            },
          ),
          // 被挡住时唯一能推进事情的信息：当前游戏 exe 的 SHA-256。用户把它报回来，
          // 我们才知道该给哪个版本加白名单。摘要优先取注入侧上报的；Leaf / SGRE 那
          // 类「probe 本身就是 hash 门」的 adapter 在不匹配时压根不参与汇总、没人填
          // 得了那个字段，此时由 runner 兜底自己算（见 voice_hook_reader.cpp）。
          SettingsActionItem(
            id: 'game.ingame_lookup_exe_hash',
            title: t.gal_hook_ingame_lookup_exe_hash_copy,
            subtitleBuilder: (_) =>
                _ingameLookupExeSha256() ??
                t.gal_hook_ingame_lookup_exe_hash_unavailable,
            icon: FushiIcons.fingerprint,
            // 只在真被挡住时出现——平时多一行"复制哈希"是纯噪音。所在分组订阅准入
            // notifier（liveListenable），所以开着页面启动游戏也会把这一行刷出来。
            visible: (_) => hostPlatform.isWindows && _isIngameLookupBlocked(),
            // CLI 直接回报哈希（不经剪贴板）。
            cli: SettingsCliAction(
              run: (SettingsContext c, Map<String, String> args) async {
                final String? sha = _ingameLookupExeSha256();
                if (sha == null) {
                  throw StateError(
                    t.gal_hook_ingame_lookup_exe_hash_unavailable,
                  );
                }
                return <String, Object?>{'sha256': sha};
              },
            ),
            onTap: (SettingsContext settingsContext) async {
              final String? sha = _ingameLookupExeSha256();
              if (sha == null) return;
              await Clipboard.setData(ClipboardData(text: sha));
              _showGameSettingsSnackBar(
                settingsContext,
                t.gal_hook_ingame_lookup_exe_hash_copied,
              );
            },
          ),
          // 游戏内查词卡的尺寸三件套（独立尺寸开关 + 仅在开启时展示的宽/高滑杆）。
          // 关闭时跟随 app 内最大宽高（galCardLookupEffectiveSize 解析）。
          // 与覆盖查词窗（settings_schema_lookup 的 overlay_lookup_*）分开：卡片贴在
          // 游戏客户区里、要避开正文，浮窗浮在整块桌面上，两者合适尺寸本就不同；共用
          // 一组键时只能二选一（游戏内过小 / 浮窗过大）。
          //
          // 归属：与 #938 把整个 gal_hook_overlay section 从 settings_schema_lookup.dart
          // 移进本文件同一条理由——这三项只对 galgame 直连覆盖窗（Windows-only 的
          // 引擎 hook 注入）有意义，留在查词分类里会让 Android/iOS/macOS/Linux 用户在
          // 「查词 → 弹窗窗口」分区和设置搜索里都看到一个永远不生效的 galgame 设置项。
          // 这里是 destination 级 + item 级双重 Platform.isWindows 门。
          SettingsSwitchItem(
            id: 'game.gal_card_lookup_independent_size',
            title: t.gal_card_lookup_independent_size,
            subtitle: t.gal_card_lookup_independent_size_hint,
            icon: FushiIcons.dashboardCustomize,
            // 与 PreferencesRepository.galCardLookupIndependentSize 的读取默认一致。
            defaultValue: false,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galCardLookupIndependentSize,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setGalCardLookupIndependentSize(value);
              settingsContext.refresh();
            },
          ),
          SettingsSliderItem(
            id: 'game.gal_card_lookup_max_width',
            titleReadout: true,
            title: t.gal_card_lookup_max_width,
            icon: FushiIcons.swap,
            // 读取默认 = PreferencesRepository.defaultPopupMaxWidth。
            defaultValue: kLookupPopupDefaultWidth,
            min: 250,
            max: 2000,
            divisions: 175,
            visible: (SettingsContext settingsContext) =>
                hostPlatform.isWindows &&
                settingsContext.appModel.prefsRepo.galCardLookupIndependentSize,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galCardLookupMaxWidth,
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setGalCardLookupMaxWidth(
                value,
              );
              settingsContext.refresh();
            },
          ),
          SettingsSliderItem(
            id: 'game.gal_card_lookup_max_height',
            titleReadout: true,
            title: t.gal_card_lookup_max_height,
            icon: Icons.height_outlined,
            // 读取默认 = PreferencesRepository.defaultPopupMaxHeight。
            defaultValue: kLookupPopupDefaultHeight,
            min: 200,
            max: 1600,
            divisions: 140,
            visible: (SettingsContext settingsContext) =>
                hostPlatform.isWindows &&
                settingsContext.appModel.prefsRepo.galCardLookupIndependentSize,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galCardLookupMaxHeight,
            label: (double value) => value.round().toString(),
            onChanged: (SettingsContext settingsContext, double value) {
              settingsContext.appModel.prefsRepo.setGalCardLookupMaxHeight(
                value,
              );
              settingsContext.refresh();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'game.section.overlay_interaction',
        title: t.settings_game_overlay_interaction_section_title,
        items: <SettingsItem>[
          // ── hook 台词浮窗的交互四件套 ───────────────────────────────────
          // 都走 live setter：设置页一改，正在开着的浮窗立刻跟上，不必退出这一局
          // 游戏再重开（与字号 applyFontSizeFromPreferences 同款纪律）。
          SettingsSwitchItem(
            id: 'game.gal_hook_click_lookup',
            title: t.gal_hook_click_lookup,
            subtitle: t.gal_hook_click_lookup_hint,
            icon: FushiIcons.touch,
            defaultValue: PreferencesRepository.galHookClickLookupDefault,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookClickLookup,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setGalHookClickLookup(
                value,
              );
              await GalHookTextOverlayChannel.setClickLookupEnabled(value);
              settingsContext.refresh();
            },
          ),
          SettingsSegmentedItem<int>(
            id: 'game.gal_hook_lookup_trigger',
            title: t.gal_hook_lookup_trigger,
            subtitle: t.gal_hook_lookup_trigger_hint,
            icon: FushiIcons.mouse,
            defaultValue: PreferencesRepository.galHookLookupTriggerDefault,
            dropdown: true,
            visible: (_) => hostPlatform.isWindows,
            options: <SettingsSegmentOption<int>>[
              SettingsSegmentOption<int>(
                value: 0,
                label: t.gal_hook_lookup_trigger_left,
              ),
              SettingsSegmentOption<int>(
                value: 1,
                label: t.gal_hook_lookup_trigger_middle,
              ),
              SettingsSegmentOption<int>(
                value: 2,
                label: t.gal_hook_lookup_trigger_side,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookLookupTrigger,
            onChanged: (SettingsContext settingsContext, int value) async {
              await settingsContext.appModel.prefsRepo.setGalHookLookupTrigger(
                value,
              );
              await GalHookTextOverlayChannel.setLookupTrigger(value);
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'game.gal_hook_passthrough_blocks_mouse',
            title: t.gal_hook_passthrough_blocks_mouse,
            subtitle: t.gal_hook_passthrough_blocks_mouse_hint,
            icon: Icons.ads_click_outlined,
            defaultValue:
                PreferencesRepository.galHookPassThroughBlocksMouseDefault,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .prefsRepo
                .galHookPassThroughBlocksMouse,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setGalHookPassThroughBlocksMouse(value);
              await GalHookTextOverlayChannel.setPassThroughBlocksMouse(value);
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'game.gal_hook_toolbar_auto_hide',
            title: t.gal_hook_toolbar_auto_hide,
            subtitle: t.gal_hook_toolbar_auto_hide_hint,
            icon: FushiIcons.visibilityOff,
            defaultValue: PreferencesRepository.galHookToolbarAutoHideDefault,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookToolbarAutoHide,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setGalHookToolbarAutoHide(value);
              await GalHookTextOverlayChannel.setToolbarAutoHide(value);
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'game.gal_hook_toolbar_labels',
            title: t.gal_hook_toolbar_labels,
            subtitle: t.gal_hook_toolbar_labels_hint,
            icon: FushiIcons.title,
            defaultValue: PreferencesRepository.galHookToolbarLabelsDefault,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookToolbarLabels,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setGalHookToolbarLabels(
                value,
              );
              await GalHookTextOverlayChannel.setToolbarLabels(value);
              settingsContext.refresh();
            },
          ),
          // 一句台词被引擎分多次吐出来时折成一条（用户报的 Zato 症状：一段台词
          // 分多次点击显示，工作台里第二句出现两次、字数被重复统计）。这是文本
          // **采集**行为，跟浮窗样式无关，但它只作用于台词浮窗里的行，所以归在浮窗交互。
          SettingsSwitchItem(
            id: 'game.fold_progressive_lines',
            title: t.gal_hook_fold_progressive_lines,
            subtitle: t.gal_hook_fold_progressive_lines_hint,
            icon: Icons.merge_type,
            defaultValue:
                PreferencesRepository.galHookFoldProgressiveLinesDefault,
            // 与兄弟项 game.ingame_lookup 同门：折叠只对引擎 hook 行生效，而
            // engineHook 行只由 Windows-only 的 GalHookSessionController 产出。
            // 在其他平台露出来只会让用户对着一个永远不生效的开关。
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookFoldProgressiveLines,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setGalHookFoldProgressiveLines(value);
              settingsContext.refresh();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'game.section.overlay_text',
        title: t.settings_section_gal_hook_overlay,
        visible: (_) => hostPlatform.isWindows,
        items: <SettingsItem>[
          // 样式方案（拍板台 OX0GaMWn7M）：下面这些样式项存成几套、按游戏记住。排在
          // 分组最前——换方案会把下面每一项都换掉。
          SettingsNavigationItem(
            id: 'game.gal_hook_text_style_presets',
            title: t.gal_hook_style_presets_title,
            subtitle: t.gal_hook_style_presets_hint,
            subtitleBuilder: (SettingsContext settingsContext) {
              // 浮窗没启动（游戏模块启动后才打开 / 启动链失败）时方案簿照样从这里读写。
              GalHookTextOverlayController.instance
                  .attachStylePresetPreferences(settingsContext.prefs);
              return galHookStylePresetsSummary(
                GalHookTextOverlayController.instance.stylePresetBook,
              );
            },
            icon: FushiIcons.appearance,
            showIcon: true,
            onTap: (SettingsContext settingsContext) async {
              GalHookTextOverlayController.instance
                  .attachStylePresetPreferences(settingsContext.prefs);
              await pushSettingsPage(
                settingsContext,
                (_) => GalHookTextStylePresetsPage(
                  controller: GalHookTextOverlayController.instance,
                  liveStyle: () =>
                      GalHookTextStyle.readFrom(settingsContext.prefs),
                ),
              );
              settingsContext.refresh();
            },
          ),
          SettingsNavigationItem(
            id: 'game.gal_hook_text_font',
            title: t.gal_hook_text_font,
            subtitle: t.gal_hook_text_font_hint,
            icon: FushiIcons.font,
            showIcon: true,
            onTap: (SettingsContext settingsContext) async {
              await pushSettingsPage(
                settingsContext,
                (_) => const CustomFontsPage(target: FontTarget.gameLookup),
              );
              await GalHookTextOverlayController.instance
                  .applyFontFromSettings();
              settingsContext.refresh();
            },
          ),
          SettingsStepperItem(
            id: 'game.gal_hook_text_font_size',
            title: t.gal_hook_text_font_size,
            subtitle: t.gal_hook_text_font_size_hint,
            icon: FushiIcons.fontSize,
            defaultValue: PreferencesRepository.galHookTextFontSizeDefault,
            min: PreferencesRepository.galHookTextFontSizeMin,
            max: PreferencesRepository.galHookTextFontSizeMax,
            step: 1,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookTextFontSize,
            format: (double value) => '${value.round()} px',
            onChanged: (SettingsContext settingsContext, double value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.appModel.prefsRepo
                      .setGalHookTextFontSize(value),
                ),
          ),
          SettingsSliderItem(
            id: 'game.gal_hook_text_letter_spacing',
            title: t.gal_hook_text_letter_spacing,
            subtitle: t.gal_hook_text_letter_spacing_hint,
            icon: Icons.space_bar,
            defaultValue: PreferencesRepository.galHookTextLetterSpacingDefault,
            min: PreferencesRepository.galHookTextLetterSpacingMin,
            max: PreferencesRepository.galHookTextLetterSpacingMax,
            divisions: 28,
            step: 0.5,
            titleReadout: true,
            label: (double value) => '${value.toStringAsFixed(1)} px',
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookTextLetterSpacing,
            onChanged: (SettingsContext settingsContext, double value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.appModel.prefsRepo
                      .setGalHookTextLetterSpacing(value),
                ),
          ),
          SettingsSliderItem(
            id: 'game.gal_hook_text_line_height',
            title: t.gal_hook_text_line_height,
            subtitle: t.gal_hook_text_line_height_hint,
            icon: Icons.format_line_spacing,
            defaultValue: PreferencesRepository.galHookTextLineHeightDefault,
            min: PreferencesRepository.galHookTextLineHeightMin,
            max: PreferencesRepository.galHookTextLineHeightMax,
            divisions: 24,
            step: 0.05,
            titleReadout: true,
            label: (double value) => '${value.toStringAsFixed(2)}×',
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookTextLineHeight,
            onChanged: (SettingsContext settingsContext, double value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.appModel.prefsRepo
                      .setGalHookTextLineHeight(value),
                ),
          ),
          // 续行缩进（拍板台 OX0GaMWn7M-ask1）：盖住游戏原字幕时对齐「第二行起缩进
          // 一个字」的游戏。单位是字（全角字宽 + 字距），0.5 一档以覆盖半角空格。
          // 常驻显示、不随对齐方式隐藏：说明里写明只在靠左对齐时生效，藏起来反而
          // 找不到。
          SettingsSliderItem(
            id: 'game.gal_hook_text_continuation_indent',
            title: t.gal_hook_text_continuation_indent,
            subtitle: t.gal_hook_text_continuation_indent_hint,
            subtitleBuilder: (SettingsContext settingsContext) =>
                _galHookTextVertical(settingsContext)
                ? t.gal_hook_text_continuation_indent_vertical_hint
                : null,
            icon: FushiIcons.indent,
            defaultValue:
                PreferencesRepository.galHookTextContinuationIndentDefault,
            min: PreferencesRepository.galHookTextContinuationIndentMin,
            max: PreferencesRepository.galHookTextContinuationIndentMax,
            divisions: 16,
            step: 0.5,
            titleReadout: true,
            label: (double value) => t.gal_hook_text_continuation_indent_value(
              value: value.toStringAsFixed(1),
            ),
            value: (SettingsContext settingsContext) =>
                settingsContext.prefs.galHookTextContinuationIndent,
            onChanged: (SettingsContext settingsContext, double value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.prefs.setGalHookTextContinuationIndent(
                    value,
                  ),
                ),
          ),
          SettingsSwitchItem(
            id: 'game.gal_hook_text_bold',
            title: t.gal_hook_text_bold,
            subtitle: t.gal_hook_text_bold_hint,
            icon: Icons.format_bold,
            // 与 PreferencesRepository.galHookTextBold 的读取默认一致。
            defaultValue: true,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookTextBold,
            onChanged: (SettingsContext settingsContext, bool value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.appModel.prefsRepo.setGalHookTextBold(
                    value,
                  ),
                ),
          ),
          // 文字方向（反馈 HnEEvaQ-VJ）：只改浮窗怎么画。竖排时下面两项对齐按逻辑轴
          // 生效（列内顶端 / 列靠右），标签跟着换。
          SettingsSegmentedItem<String>(
            id: 'game.gal_hook_text_direction',
            title: t.gal_hook_text_direction,
            subtitle: t.gal_hook_text_direction_hint,
            icon: FushiIcons.textVertical,
            defaultValue: PreferencesRepository.galHookTextDirectionHorizontal,
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: PreferencesRepository.galHookTextDirectionHorizontal,
                label: t.gal_hook_text_direction_horizontal,
              ),
              SettingsSegmentOption<String>(
                value: PreferencesRepository.galHookTextDirectionVerticalRl,
                label: t.gal_hook_text_direction_vertical,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.prefs.galHookTextDirection,
            onChanged: (SettingsContext settingsContext, String value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.prefs.setGalHookTextDirection(value),
                ),
          ),
          SettingsSegmentedItem<String>(
            id: 'game.gal_hook_text_alignment',
            title: t.gal_hook_text_alignment,
            icon: Icons.format_align_center,
            defaultValue: 'center',
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'center',
                label: t.gal_hook_text_alignment_center,
              ),
              SettingsSegmentOption<String>(
                value: 'left',
                label: t.gal_hook_text_alignment_left,
              ),
            ],
            optionsBuilder: (SettingsContext settingsContext) =>
                <SettingsSegmentOption<String>>[
                  SettingsSegmentOption<String>(
                    value: 'center',
                    label: t.gal_hook_text_alignment_center,
                  ),
                  SettingsSegmentOption<String>(
                    value: 'left',
                    label: _galHookTextVertical(settingsContext)
                        ? t.gal_hook_text_vertical_alignment_top
                        : t.gal_hook_text_alignment_left,
                  ),
                ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookTextAlignment,
            onChanged: (SettingsContext settingsContext, String value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.appModel.prefsRepo
                      .setGalHookTextAlignment(value),
                ),
          ),
          // BUG-1890：垂直对齐单列一项，不与水平对齐合成三选一——两者是正交的两个
          // 轴，合并会造出「选了顶部就没法同时左对齐」这种假互斥。
          SettingsSegmentedItem<String>(
            id: 'game.gal_hook_text_vertical_alignment',
            title: t.gal_hook_text_vertical_alignment,
            titleBuilder: (SettingsContext settingsContext) =>
                _galHookTextVertical(settingsContext)
                ? t.gal_hook_text_column_alignment
                : t.gal_hook_text_vertical_alignment,
            icon: Icons.vertical_align_center,
            defaultValue: 'center',
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'center',
                label: t.gal_hook_text_vertical_alignment_center,
              ),
              SettingsSegmentOption<String>(
                value: 'top',
                label: t.gal_hook_text_vertical_alignment_top,
              ),
            ],
            optionsBuilder: (SettingsContext settingsContext) =>
                <SettingsSegmentOption<String>>[
                  SettingsSegmentOption<String>(
                    value: 'center',
                    label: t.gal_hook_text_vertical_alignment_center,
                  ),
                  SettingsSegmentOption<String>(
                    value: 'top',
                    label: _galHookTextVertical(settingsContext)
                        ? t.gal_hook_text_column_alignment_right
                        : t.gal_hook_text_vertical_alignment_top,
                  ),
                ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.galHookTextVerticalAlignment,
            onChanged: (SettingsContext settingsContext, String value) =>
                _commitGalHookAppearance(
                  settingsContext,
                  () => settingsContext.appModel.prefsRepo
                      .setGalHookTextVerticalAlignment(value),
                ),
          ),
        ],
      ),
      SettingsSection(
        id: 'game.section.overlay_window',
        title: t.gal_hook_overlay_legibility_section,
        visible: (_) => hostPlatform.isWindows,
        collapsedByDefault: true,
        items: <SettingsItem>[
          _galHookColorItem(
            id: 'game.gal_hook_text_color',
            title: t.gal_hook_text_color,
            icon: Icons.format_color_text,
            defaultColor: PreferencesRepository.galHookTextColorDefault,
            value: (SettingsContext context) =>
                context.appModel.prefsRepo.galHookTextColor,
            onChanged: (SettingsContext context, int value) =>
                context.appModel.prefsRepo.setGalHookTextColor(value),
            themedColor: (GalHookCaptionColors themed) => themed.text,
          ),
          _galHookColorItem(
            id: 'game.gal_hook_text_background_color',
            title: t.gal_hook_text_background_color,
            icon: Icons.format_color_fill,
            defaultColor:
                PreferencesRepository.galHookTextBackgroundColorDefault,
            value: (SettingsContext context) =>
                context.appModel.prefsRepo.galHookTextBackgroundColor,
            onChanged: (SettingsContext context, int value) =>
                context.appModel.prefsRepo.setGalHookTextBackgroundColor(value),
            themedColor: (GalHookCaptionColors themed) => themed.background,
          ),
          SettingsSliderItem(
            id: 'game.gal_hook_text_background_opacity',
            title: t.gal_hook_text_background_opacity,
            subtitle: t.gal_hook_text_background_opacity_hint,
            icon: Icons.opacity,
            defaultValue:
                PreferencesRepository.galHookTextBackgroundOpacityDefault,
            min: 0,
            max: 1,
            divisions: 20,
            step: 0.05,
            titleReadout: true,
            label: (double value) => '${(value * 100).round()}%',
            value: (SettingsContext context) =>
                context.appModel.prefsRepo.galHookTextBackgroundOpacity,
            onChanged: (SettingsContext context, double value) =>
                _commitGalHookAppearance(
                  context,
                  () => context.appModel.prefsRepo
                      .setGalHookTextBackgroundOpacity(value),
                ),
          ),
          _galHookColorItem(
            id: 'game.gal_hook_text_outline_color',
            title: t.gal_hook_text_outline_color,
            icon: Icons.border_color_outlined,
            defaultColor: PreferencesRepository.galHookTextOutlineColorDefault,
            enableAlpha: true,
            value: (SettingsContext context) =>
                context.appModel.prefsRepo.galHookTextOutlineColor,
            onChanged: (SettingsContext context, int value) =>
                context.appModel.prefsRepo.setGalHookTextOutlineColor(value),
            themedColor: (GalHookCaptionColors themed) => themed.outline,
          ),
          SettingsSliderItem(
            id: 'game.gal_hook_text_outline_width',
            title: t.gal_hook_text_outline_width,
            subtitle: t.gal_hook_text_outline_width_hint,
            icon: Icons.line_weight,
            defaultValue: PreferencesRepository.galHookTextOutlineWidthDefault,
            min: PreferencesRepository.galHookTextOutlineWidthMin,
            max: PreferencesRepository.galHookTextOutlineWidthMax,
            divisions: 24,
            step: 0.25,
            titleReadout: true,
            label: (double value) => '${value.toStringAsFixed(2)} px',
            value: (SettingsContext context) =>
                context.appModel.prefsRepo.galHookTextOutlineWidth,
            onChanged: (SettingsContext context, double value) =>
                _commitGalHookAppearance(
                  context,
                  () => context.appModel.prefsRepo.setGalHookTextOutlineWidth(
                    value,
                  ),
                ),
          ),
          SettingsSliderItem(
            id: 'game.gal_hook_text_padding',
            title: t.gal_hook_text_padding,
            subtitle: t.gal_hook_text_padding_hint,
            icon: Icons.padding,
            defaultValue: PreferencesRepository.galHookTextPaddingDefault,
            min: PreferencesRepository.galHookTextPaddingMin,
            max: PreferencesRepository.galHookTextPaddingMax,
            divisions: 40,
            step: 2,
            titleReadout: true,
            label: (double value) => '${value.round()} px',
            value: (SettingsContext context) =>
                context.appModel.prefsRepo.galHookTextPadding,
            onChanged: (SettingsContext context, double value) =>
                _commitGalHookAppearance(
                  context,
                  () => context.appModel.prefsRepo.setGalHookTextPadding(value),
                ),
          ),
          SettingsSliderItem(
            id: 'game.gal_hook_text_corner_radius',
            title: t.gal_hook_text_corner_radius,
            subtitle: t.gal_hook_text_corner_radius_hint,
            icon: Icons.rounded_corner,
            defaultValue: PreferencesRepository.galHookTextCornerRadiusDefault,
            min: PreferencesRepository.galHookTextCornerRadiusMin,
            max: PreferencesRepository.galHookTextCornerRadiusMax,
            divisions: 40,
            step: 1,
            titleReadout: true,
            label: (double value) => '${value.round()} px',
            value: (SettingsContext context) =>
                context.appModel.prefsRepo.galHookTextCornerRadius,
            onChanged: (SettingsContext context, double value) =>
                _commitGalHookAppearance(
                  context,
                  () => context.appModel.prefsRepo.setGalHookTextCornerRadius(
                    value,
                  ),
                ),
          ),
        ],
      ),
      // 台词朗读（TTS）放在页尾：先设置抓词与浮窗，再设置朗读。给没有配音的旁白 / 主角补声音。浮窗工具条上有「朗读」与
      // 「自动朗读」两颗键，这里是它们的全部配置；规则 / 语音修正在子页里。
      SettingsSection(
        id: 'game.section.line_tts',
        title: t.gal_line_tts_section,
        liveListenable: _lineTtsController,
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'game.gal_line_tts_auto',
            title: t.gal_line_tts_auto,
            subtitle: t.gal_line_tts_auto_hint,
            icon: FushiIcons.volumeUp,
            defaultValue: false,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) => _lineTtsController(
              settingsContext,
            ).lineTtsSettings.autoPlayEnabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              final GalHookTextOverlayController c = _lineTtsController(
                settingsContext,
              );
              await c.setLineTtsSettings(
                c.lineTtsSettings.copyWith(autoPlayEnabled: value),
              );
              settingsContext.refresh();
            },
          ),
          SettingsSegmentedItem<GalLineTtsAutoPlay>(
            id: 'game.gal_line_tts_scope',
            title: t.gal_line_tts_scope,
            subtitle: t.gal_line_tts_scope_hint,
            icon: FushiIcons.filterList,
            visible: (_) => hostPlatform.isWindows,
            defaultValue: GalLineTtsAutoPlay.unvoicedOnly,
            options: <SettingsSegmentOption<GalLineTtsAutoPlay>>[
              SettingsSegmentOption<GalLineTtsAutoPlay>(
                value: GalLineTtsAutoPlay.unvoicedOnly,
                label: t.gal_line_tts_scope_unvoiced,
              ),
              SettingsSegmentOption<GalLineTtsAutoPlay>(
                value: GalLineTtsAutoPlay.all,
                label: t.gal_line_tts_scope_all,
              ),
            ],
            selected: (SettingsContext settingsContext) {
              final GalLineTtsAutoPlay mode = _lineTtsController(
                settingsContext,
              ).lineTtsSettings.autoPlay;
              return mode == GalLineTtsAutoPlay.off
                  ? GalLineTtsAutoPlay.unvoicedOnly
                  : mode;
            },
            onChanged:
                (SettingsContext settingsContext, GalLineTtsAutoPlay v) async {
                  final GalHookTextOverlayController c = _lineTtsController(
                    settingsContext,
                  );
                  await c.setLineTtsSettings(
                    c.lineTtsSettings.copyWith(autoPlay: v),
                  );
                  settingsContext.refresh();
                },
          ),
          SettingsNavigationItem(
            id: 'game.gal_line_tts_voice',
            title: t.gal_line_tts_voice,
            icon: FushiIcons.voice,
            showIcon: true,
            visible: (_) => hostPlatform.isWindows,
            subtitleBuilder: (SettingsContext settingsContext) =>
                galLineTtsVoiceLabel(
                  TtsServices.of(settingsContext.appModel.prefsRepo),
                  _lineTtsController(settingsContext).lineTtsSettings.presetId,
                ),
            onTap: (SettingsContext settingsContext) async {
              final GalHookTextOverlayController c = _lineTtsController(
                settingsContext,
              );
              final ({String? presetId})? picked =
                  await showGalLineTtsVoicePicker(
                    settingsContext.context,
                    TtsServices.of(settingsContext.appModel.prefsRepo),
                    current: c.lineTtsSettings.presetId,
                  );
              if (picked == null) return;
              await c.setLineTtsSettings(
                picked.presetId == null
                    ? c.lineTtsSettings.copyWith(clearPresetId: true)
                    : c.lineTtsSettings.copyWith(presetId: picked.presetId),
              );
              settingsContext.refresh();
            },
          ),
          // 按语言 / 按游戏覆盖上面的默认声音（同时玩日语和中文游戏时自动换）。
          SettingsNavigationItem(
            id: 'game.gal_line_tts_voice_overrides',
            title: t.gal_line_tts_voice_overrides,
            icon: FushiIcons.language,
            showIcon: true,
            visible: (_) => hostPlatform.isWindows,
            subtitleBuilder: (SettingsContext settingsContext) =>
                galLineTtsVoiceOverridesSummary(
                  _lineTtsController(settingsContext).lineTtsSettings,
                ),
            onTap: (SettingsContext settingsContext) async {
              _lineTtsController(settingsContext);
              await openGalLineTtsVoiceOverridesPage(
                settingsContext.context,
                TtsServices.of(settingsContext.appModel.prefsRepo),
                settingsContext.appModel.galgameRepo,
              );
              settingsContext.refresh();
            },
          ),
          SettingsSliderItem(
            id: 'game.gal_line_tts_volume',
            title: t.gal_line_tts_volume,
            icon: FushiIcons.volumeUp,
            visible: (_) => hostPlatform.isWindows,
            divisions: 20,
            defaultValue: 1.0,
            titleReadout: true,
            commitOnRelease: true,
            label: (double v) => '${(v * 100).round()}%',
            value: (SettingsContext settingsContext) =>
                _lineTtsController(settingsContext).lineTtsSettings.volume,
            onChanged: (SettingsContext settingsContext, double v) async {
              final GalHookTextOverlayController c = _lineTtsController(
                settingsContext,
              );
              await c.setLineTtsSettings(c.lineTtsSettings.copyWith(volume: v));
              settingsContext.refresh();
            },
          ),
          SettingsSliderItem(
            id: 'game.gal_line_tts_speed',
            title: t.gal_line_tts_speed,
            icon: FushiIcons.speed,
            visible: (_) => hostPlatform.isWindows,
            min: kGalLineTtsSpeedMin,
            max: kGalLineTtsSpeedMax,
            divisions: kPlaybackSpeedDivisions,
            step: kPlaybackSpeedStep,
            defaultValue: 1.0,
            titleReadout: true,
            commitOnRelease: true,
            label: (double v) => '${v.toStringAsFixed(2)}x',
            value: (SettingsContext settingsContext) =>
                _lineTtsController(settingsContext).lineTtsSettings.speed,
            onChanged: (SettingsContext settingsContext, double v) async {
              final GalHookTextOverlayController c = _lineTtsController(
                settingsContext,
              );
              await c.setLineTtsSettings(
                c.lineTtsSettings.copyWith(speed: snapPlaybackSpeed(v)),
              );
              settingsContext.refresh();
            },
          ),
          SettingsNavigationItem(
            id: 'game.gal_line_tts_rules',
            title: t.gal_line_tts_rules,
            subtitle: t.gal_line_tts_rules_hint,
            icon: FushiIcons.filterList,
            showIcon: true,
            visible: (_) => hostPlatform.isWindows,
            onTap: (SettingsContext settingsContext) async {
              _lineTtsController(settingsContext);
              await openGalLineTtsRulesPage(
                settingsContext.context,
                TtsServices.of(settingsContext.appModel.prefsRepo),
              );
              settingsContext.refresh();
            },
          ),
        ],
      ),
    ],
  );
}

/// 台词浮窗此刻是不是竖排：对齐 / 续行缩进几行的说法按它换。
bool _galHookTextVertical(SettingsContext context) =>
    context.prefs.galHookTextDirection ==
    PreferencesRepository.galHookTextDirectionVerticalRl;

Future<void> _commitGalHookAppearance(
  SettingsContext context,
  Future<void> Function() write,
) async {
  await write();
  await GalHookTextOverlayController.instance.applyAppearanceFromPreferences();
  context.refresh();
}

SettingsCustomItem _galHookColorItem({
  required String id,
  required String title,
  required IconData icon,
  required int defaultColor,
  required int Function(SettingsContext context) value,
  required Future<void> Function(SettingsContext context, int value) onChanged,
  required int Function(GalHookCaptionColors themed) themedColor,
  bool enableAlpha = false,
}) {
  // 跟随判据与台词窗下发同一个函数（galHookCaptionColorFollowsTheme / 主题配对
  // 色），历史默认值即「跟随主题」。行与取色框是与有声书悬浮字幕共用的组件。
  return overlayColorSettingItem(
    id: id,
    title: title,
    icon: icon,
    followThemeValue: defaultColor,
    followsTheme: (int stored) =>
        galHookCaptionColorFollowsTheme(stored, defaultColor),
    value: value,
    themedColor: (ThemeData theme) =>
        themedColor(galHookThemeCaptionColors(theme)),
    commit: (SettingsContext context, int color) =>
        _commitGalHookAppearance(context, () => onChanged(context, color)),
    enableAlpha: enableAlpha,
  );
}

/// 本局游戏的查词准入快照。非 Windows 上恒为 [GalLookupAdmission.unknown]
/// （runner 只在 Windows 推这条事件），因此下面两个判据在别的平台恒为"没挡住"。
GalLookupAdmission _ingameLookupAdmission() =>
    GalIngameLookupController.instance.admission.value;

/// 准入是否把本局的游戏内查词整个挡在门外。判据的唯一真值在
/// [GalLookupAdmissionState.blocksLookup]——尤其 unknown（"还不知道"）不算挡住。
bool _isIngameLookupBlocked() => _ingameLookupAdmission().state.blocksLookup;

/// 开关**副标题**上的原因文案；没被挡住时返回 null（回落静态 hint）。
/// 开关本身不置灰，理由见上面构造处。
String? _ingameLookupBlockedReason() {
  switch (_ingameLookupAdmission().state) {
    case GalLookupAdmissionState.engineUnsupported:
      return t.gal_hook_ingame_lookup_engine_unsupported;
    case GalLookupAdmissionState.identityRejected:
      return t.gal_hook_ingame_lookup_version_unsupported;
    case GalLookupAdmissionState.unknown:
    case GalLookupAdmissionState.identityAccepted:
    case GalLookupAdmissionState.sensorInstalled:
      return null;
  }
}

/// 当前游戏主 exe 的 SHA-256；算不出来（拿不到路径 / 权限不足）时为 null。
/// **绝不**在这里编一个占位串——用户会把它当真值报回来。
String? _ingameLookupExeSha256() {
  final String sha = _ingameLookupAdmission().executableSha256;
  return sha.isEmpty ? null : sha;
}

/// 轻量提示条（与 settings_schema_video.dart 的 `_showVideoSettingsSnackBar` 同款）。
void _showGameSettingsSnackBar(
  SettingsContext settingsContext,
  String message,
) {
  final BuildContext ctx = settingsContext.context;
  if (!ctx.mounted) return;
  ScaffoldMessenger.of(ctx).showSnackBar(FushiSnackBar(content: Text(message)));
}
