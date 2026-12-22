import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/pages/implementations/changelog_page.dart';
import 'package:fushi/src/pages/implementations/crash_dump_page.dart';
import 'package:fushi/src/pages/implementations/debug_log_page.dart';
import 'package:fushi/src/pages/implementations/error_log_page.dart';
import 'package:fushi/src/pages/implementations/free_software_statement_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/onboarding_wizard_page.dart';
import 'package:fushi/src/pages/implementations/shortcut_settings_page.dart';
import 'package:fushi/src/pages/implementations/statistics_center_page.dart';
import 'package:fushi/src/diagnostics/jank_black_box.dart';
import 'package:fushi/src/pages/implementations/status_monitor_page.dart';
import 'package:fushi/src/feedback/crash_report.dart';
import 'package:fushi/src/feedback/feedback_reply_alerts.dart';
import 'package:fushi/src/feedback/feedback_reply_pref.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kReviewAppBadgePref, updateFeedEnabledPref;
import 'package:fushi/src/platform/home_widgets/home_widget_channel.dart';
import 'package:fushi/src/platform/home_widgets/review_badge.dart';
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_common.dart'
    show openFeedbackCenter, openFeedbackWithLogs;
import 'package:fushi/src/pages/implementations/leaderboard/leaderboard_tab.dart'
    show LeaderboardPage;
import 'package:fushi/src/pages/implementations/updates_center_open.dart'
    show openUpdatesCenter;
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/diagnostics/video_diag_export.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/stats/study_diag_export.dart';
import 'package:fushi/src/sync/sync_http.dart';
import 'package:fushi/src/updates/app_update_check.dart';
import 'package:fushi/src/updates/app_update_cli.dart'
    show checkAppUpdateForCli;
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/usage_heartbeat.dart';
import 'package:fushi_engine/updates/release_model.dart'
    show canonicalReleaseVersion, releaseVersionBase;
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi/src/utils/misc/build_version.dart';
import 'package:fushi/src/utils/misc/crash_dump_locator.dart';
import 'package:fushi/src/utils/misc/log_exporter.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/debug_log_service.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/official_links.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi/src/utils/net/github_mirrors.dart'
    show kGitHubMirrorPrefixes;
import 'package:fushi_engine/utils/net/app_proxy.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/platform/desktop/desktop_tray.dart';

/// 「首页入口」：首页模块关掉后，首页浮动工具栏上那四个入口的落脚处。
///
/// 首页工具栏（`home_dashboard_page.dart` 的 `_buildFloatingToolbar`）是更新中心、
/// 统计中心、排行榜、反馈四个页面的常驻入口，其中统计中心与排行榜**只有**这一处
/// 入口。2026-10-09 首页可关（[ModuleId.home]）之后，关掉首页不能把它们一起关成
/// 不可达——所以首页关着时这里出现对应的行，打开的是同一个页面、同一个函数。
/// 首页开着时整段隐藏（不在设置里多一份重复入口，也不进搜索）。
///
/// 反馈不在这里：它在「关于」分区（`system.section.about`）常驻一行 `system.feedback`，首页开关
/// 都可见（反馈 45e1P7jN98 / cqx_Fv6kUY）。这里再放一行，首页关着时同一页会出现
/// 两个反馈入口。
SettingsSection _homeShortcutsSection() {
  return SettingsSection(
    id: 'system.section.home_shortcuts',
    presentation: SettingsSectionPresentation.alwaysExpanded,
    title: t.settings_section_home_shortcuts,
    footer: t.settings_system_home_shortcuts_footer,
    visible: (SettingsContext c) =>
        !c.appModel.moduleVisibility.isEnabled(ModuleId.home),
    items: <SettingsItem>[
      SettingsNavigationItem(
        id: 'system.home_shortcut_updates',
        title: t.updates_center_title,
        icon: FushiIcons.notifications,
        onTap: (SettingsContext c) =>
            openUpdatesCenter(c.context, c.appModel.appUpdates.feed),
      ),
      SettingsNavigationItem(
        id: 'system.home_shortcut_statistics',
        title: t.stat_center_title,
        icon: FushiIcons.barChart,
        onTap: (SettingsContext c) =>
            pushSettingsPage(c, (_) => const StatisticsCenterPage()),
      ),
      SettingsNavigationItem(
        id: 'system.home_shortcut_leaderboard',
        title: t.leaderboard_title,
        icon: FushiIcons.trophy,
        onTap: (SettingsContext c) =>
            pushSettingsPage(c, (_) => const LeaderboardPage()),
      ),
    ],
  );
}

/// 启动页下拉的「默认」项 token（底栏第一个可见页）。其余项的 token 是
/// [ModuleId.name]——只是设置行 / ctl 的取值，持久化走 [ModuleId.prefKey]
/// （见 `PreferencesRepository.setStartupModule`）。
const String _kStartupModuleDefault = 'default';

/// 启动页可选项：默认 + 有底栏 tab 的模块，按用户排的底栏顺序。[visibility] 为
/// null 时给静态全集（仅供恢复默认的标签格式化），否则只列此刻可见的模块——
/// 被关掉 / 本平台不存在的模块选不了（反馈 #PwEC1evz1E）。
List<SettingsSegmentOption<String>> _startupModuleOptions(
  ModuleVisibility? visibility,
) => <SettingsSegmentOption<String>>[
  SettingsSegmentOption<String>(
    value: _kStartupModuleDefault,
    label: t.startup_module_default,
  ),
  for (final ModuleId module in visibility?.ordered ?? ModuleId.values)
    if (homeTabOfModule(module) case final HomeTab tab
        when visibility == null || visibility.isEnabled(module))
      SettingsSegmentOption<String>(
        value: module.name,
        label: homeNavItemFor(tab).label,
      ),
];

/// 当前生效的启动页 token：所选模块此刻不可见时显示默认，与启动时的实际落点
/// （`homeInitialTab` 回退到第一个可见页）一致。
String _startupModuleToken(AppModel appModel) {
  final ModuleId? module = appModel.prefsRepo.startupModule;
  if (module == null ||
      homeTabOfModule(module) == null ||
      !appModel.moduleVisibility.isEnabled(module)) {
    return _kStartupModuleDefault;
  }
  return module.name;
}

ModuleId? _startupModuleOfToken(String token) {
  for (final ModuleId module in ModuleId.values) {
    if (module.name == token) return module;
  }
  return null;
}

/// 更新下载来源下拉的选项：自动 / Cloudflare / GitHub，加上 [mirrorPrefixes] 里每个镜像。
List<SettingsSegmentOption<String>> _updateDownloadSourceOptions(
  List<String> mirrorPrefixes,
) {
  return <SettingsSegmentOption<String>>[
    for (final String value in <String>[
      updateDownloadSourceAutomatic,
      updateDownloadSourceCloudflare,
      updateDownloadSourceGitHub,
      for (final String prefix in mirrorPrefixes)
        updateDownloadSourceForProxy(prefix),
    ])
      SettingsSegmentOption<String>(
        value: value,
        label: updateDownloadSourceLabel(value),
        tooltip: updateDownloadSourceLabel(value),
      ),
  ];
}

/// 下拉此刻该显示的来源：存的是某个镜像、而用户已关掉 GitHub 加速镜像时，下载计划
/// 本就按「自动」的顺序走（所选镜像解析不出候选），这里如实显示「自动」。偏好原值
/// 不改，重新打开镜像后用户的选择还在。
String _effectiveUpdateDownloadSource(String stored) {
  if (!stored.startsWith(updateDownloadSourceProxyPrefix)) return stored;
  final String prefix = stored.substring(
    updateDownloadSourceProxyPrefix.length,
  );
  return updateCheckProxyPrefixes.contains(prefix)
      ? stored
      : updateDownloadSourceAutomatic;
}

SettingsDestination buildSystemDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.system,
    title: t.settings_destination_system_about,
    summary: t.settings_destination_system_summary,
    icon: FushiIcons.system,
    // 本页只留「应用本身」的事：更新、通知、后台任务、网络、隐私、诊断、关于。
    // 语言 / 快捷键 / 小内存等日常偏好归「通用」，启动页归「导航与首页」，
    // 内置浏览器是独立一级分类——它们以顶层 builder 从本文件导出。
    sections: <SettingsSection>[
      _homeShortcutsSection(),
      SettingsSection(
        id: 'system.section.updates',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_system_section_app_update,
        // 更新分区在所有平台可见（至少能「检查→打开发布页」）；自动安装开关
        // 仅在支持应用内安装的平台显示（platformSupportsInAppInstall，见
        // platform_updater.dart 单一真相源）。
        visible: (_) => platformSupportsUpdateCheck(),
        items: <SettingsItem>[
          SettingsSegmentedItem<String>(
            id: 'system.update_channel',
            title: t.settings_section_update_channel,
            subtitle: t.settings_system_update_channel_hint,
            icon: Icons.system_update_alt_outlined,
            controlBelow: true,
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'stable',
                label: t.update_channel_stable,
                icon: FushiIcons.verified,
                tooltip: t.update_channel_stable,
              ),
              SettingsSegmentOption<String>(
                value: 'beta',
                label: t.update_channel_beta,
                icon: Icons.science_outlined,
                tooltip: t.update_channel_beta,
              ),
              SettingsSegmentOption<String>(
                value: 'debug',
                label: t.update_channel_debug,
                icon: Icons.bug_report_outlined,
                tooltip: t.update_channel_debug,
              ),
            ],
            selected: _selectedUpdateChannel,
            onChanged: setUpdateChannel,
          ),
          SettingsSegmentedItem<String>(
            id: 'system.update_download_source',
            title: t.update_download_source_preference,
            subtitle: t.update_download_source_preference_hint,
            icon: FushiIcons.cloudDownload,
            dropdown: true,
            // 标签走 updateDownloadSourceLabel 这一份真相源：下载遮罩的「本次没用上
            // 所选来源」通告要说出同一个名字，两处各写一套迟早对不上。
            // 静态值域列全部镜像（恢复默认的标签格式化按它查）；此刻可选的只列
            // [updateCheckProxyPrefixes]——用户关掉 GitHub 加速镜像时它为空，下拉里
            // 不再出现镜像项。
            options: _updateDownloadSourceOptions(kGitHubMirrorPrefixes),
            optionsBuilder: (_) =>
                _updateDownloadSourceOptions(updateCheckProxyPrefixes),
            selected: (SettingsContext c) => _effectiveUpdateDownloadSource(
              c.appModel.prefsRepo.updateDownloadSource,
            ),
            onChanged: (SettingsContext c, String value) async {
              await c.appModel.prefsRepo.setUpdateDownloadSource(value);
              c.refresh();
            },
          ),
          // TODO-898：手动「立即检查更新」。分区已被 platformSupportsUpdateCheck()
          // 网关，按钮全平台可见（不能自装的平台仍可「检查→打开发布页」）。
          SettingsActionItem(
            id: 'system.check_update_now',
            title: t.settings_check_update_now,
            icon: Icons.system_update_outlined,
            // 检查不弹对话框、只回结果；下载 / 安装是后面两步：
            // `fushi_cli update download` / `update install --yes`（见 app_update_cli.dart）。
            cli: SettingsCliAction(
              run: (SettingsContext c, Map<String, String> _) =>
                  checkAppUpdateForCli(c.appModel),
            ),
            onTap: _checkUpdateNow,
          ),
          // TODO-1310：应用内查看更新日志。推 ChangelogPage，在线拉本仓库 GitHub
          // releases 列表并用 Markdown 渲染各版本说明；customProxy 透传设置里现有的
          // 更新代理项，与「立即检查更新」同源。
          SettingsNavigationItem(
            id: 'system.view_changelog',
            title: t.settings_view_changelog,
            icon: Icons.history_outlined,
            onTap: (SettingsContext settingsContext) async {
              await pushSettingsPage(
                settingsContext,
                (_) => ChangelogPage(
                  customProxy:
                      settingsContext.appModel.prefsRepo.updateCustomProxy,
                ),
              );
            },
          ),
          SettingsSwitchItem(
            id: 'system.update_never_remind',
            title: t.update_never_remind,
            subtitle: t.settings_system_update_never_remind_hint,
            icon: Icons.notifications_off_outlined,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.updateNeverRemind,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setUpdateNeverRemind(
                value,
              );
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'system.update_auto_install',
            title: t.update_auto_install,
            subtitle: t.settings_system_update_auto_install_hint,
            icon: Icons.download_done_outlined,
            visible: (_) => platformSupportsInAppInstall(),
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.updateAutoInstall,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setUpdateAutoInstall(
                value,
              );
              settingsContext.refresh();
            },
          ),
        ],
      ),
      // v101 统一更新提醒。四个域各一个开关 + 系统通知总开关。
      //
      // 各域开关**不经 `AppUpdatesHost.feed`**，直接读写类型化键
      // [updateFeedEnabledPref]（登记在 `kUpdateFeedEnabledPrefs`）：读写这些键
      // 只有这一个入口，service 也只按同一把键读，不另开读写方法；走 service
      // 等于给纯偏好项挂上整条 DB 依赖。
      // **例外是「系统通知」总开关**：它的显示值要合并系统权限状态、打开时要
      // 申请权限，这两件事只有 service 知道（BUG-2498）。所以渲染系统页的
      // widget 测试必须 `wireDatabaseForTesting`——`AppUpdatesHost.feed` 首次访问
      // 会解引用数据库。
      SettingsSection(
        id: 'system.section.update_notifications',
        title: t.updates_notify_section,
        items: <SettingsItem>[
          // 按枚举穷举派生：新增更新域漏了开关会编译失败，不会静默少一行。
          // 展示顺序显式给（[_updateNotifyOrder]），不随枚举的追加顺序漂：
          // 枚举只能往末尾追加（分组通知 id 用 index），「应用新版」要排最后。
          for (final UpdateFeedKind kind in _updateNotifyKindsInDisplayOrder)
            if (_updateNotifyToggle(kind) case (
              final String title,
              final String hint,
              final IconData icon,
            ))
              SettingsSwitchItem(
                id: 'system.updates.${kind.dbValue}',
                title: title,
                subtitle: hint,
                icon: icon,
                value: (SettingsContext settingsContext) => settingsContext
                    .appModel
                    .prefsRepo
                    .get(updateFeedEnabledPref(kind)),
                onChanged: (SettingsContext settingsContext, bool value) async {
                  await settingsContext.appModel.prefsRepo.set(
                    updateFeedEnabledPref(kind),
                    value,
                  );
                  settingsContext.refresh();
                },
              ),
          // 显示值 = 偏好开 && 系统已授权；打开 = 唯一会弹系统权限框的地方
          // （BUG-2498：启动期不再申请，申请只跟着用户这一下）。
          SettingsSwitchItem(
            id: 'system.updates.system_notifications',
            title: t.updates_system_notifications,
            subtitle: t.updates_system_notifications_hint,
            icon: Icons.notifications_active_outlined,
            value: (SettingsContext settingsContext) => settingsContext
                .appModel
                .appUpdates
                .feed
                .systemNotificationsActive,
            onChanged: (SettingsContext settingsContext, bool value) async {
              final UpdateFeedService feed =
                  settingsContext.appModel.appUpdates.feed;
              if (value) {
                await feed.enableSystemNotifications();
              } else {
                await feed.disableSystemNotifications();
              }
              settingsContext.refresh();
            },
          ),
          SettingsSwitchItem(
            id: 'system.review_app_badge',
            requiresModules: reviewBadgeModules,
            applicability: reviewBadgeApplicability,
            title: t.srs_review_app_badge,
            subtitle: t.srs_review_app_badge_hint,
            icon: FushiIcons.notifications,
            defaultValue: false,
            value: (SettingsContext c) => effectiveReviewBadge(
              SettingApplicabilityInputs(
                modules: c.appModel.moduleVisibility,
                prefs: c.prefs,
              ),
              c.prefs.get(kReviewAppBadgePref),
            ),
            onChanged: (SettingsContext c, bool value) async {
              final PreferencesRepository prefs = c.prefs;
              // 用户确认权限期间可能已关掉复习模块，不让晚到的授权重新打开它。
              bool available() => effectiveReviewBadge(
                SettingApplicabilityInputs(
                  modules: c.appModel.moduleVisibility,
                  prefs: prefs,
                ),
                true,
              );
              if (!available()) return;
              final bool allowed =
                  value && await HomeWidgetChannel().requestReviewBadge();
              if (!available()) return;
              await prefs.set(kReviewAppBadgePref, allowed);
              c.refresh();
            },
          ),
          // 开发者回复了我提交的反馈：移动端后台检查 / 桌面运行中定时检查 → 系统通知。
          // 关 = 撤掉后台任务（应用内提示与红点照常）。开的时候若系统还没授权就顺手
          // 申请——这是用户的显式动作，与上一行同口径（BUG-2498）。
          SettingsSwitchItem(
            id: 'system.updates.feedback_replies',
            title: t.feedback_reply_notify_setting,
            subtitle: t.feedback_reply_notify_setting_hint,
            icon: FushiIcons.forum,
            value: (SettingsContext settingsContext) =>
                feedbackReplyNotificationsEnabled(
                  settingsContext.appModel.prefsRepo,
                ),
            onChanged: (SettingsContext settingsContext, bool value) async {
              final FeedbackReplyAlerts alerts = settingsContext.ref.read(
                feedbackReplyAlertsProvider,
              );
              await alerts.setEnabled(value);
              if (value && await alerts.systemNotifier.ensureReady()) {
                // 刚授权的话，iOS 远程推送此刻才登记得上（未授权时 sync 不登记）。
                if (await alerts.systemNotifier.requestPermission()) {
                  await alerts.syncPush();
                }
              }
              settingsContext.refresh();
            },
          ),
        ],
      ),
      // 「后台任务」：不打扰用户、自己在后台跑的维护动作。与上面的提醒分开——
      // 关提醒不停补集 / 更新，关这里也不影响提醒。
      SettingsSection(
        id: 'system.section.background_tasks',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_system_section_background,
        items: <SettingsItem>[
          // Windows：关闭按钮 / Alt+F4 收进托盘继续运行（默认关 = 关闭即退出）。
          // 托盘图标始终在，菜单里有「退出 Fushi」；安装器的关闭不受影响。
          SettingsSwitchItem(
            id: 'system.desktop_close_to_tray',
            title: t.desktop_tray_close_to_tray,
            subtitle: t.desktop_tray_close_to_tray_hint,
            icon: FushiIcons.close,
            defaultValue: false,
            visible: (_) => hostPlatform.isWindows,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.desktopCloseToTray,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setDesktopCloseToTray(
                value,
              );
              DesktopTray.instance.setCloseToTray(value);
              settingsContext.refresh();
            },
          ),
          // 媒体库在线作品自动补新集（默认开）：与上面的「番剧新集提醒」分开——
          // 关提醒不停补集，关这里不影响订阅下载的提醒。
          SettingsSwitchItem(
            id: 'system.updates.video_library_auto_update',
            title: t.updates_video_library_auto_update,
            subtitle: t.updates_video_library_auto_update_hint,
            icon: FushiIcons.libraryAdd,
            defaultValue: true,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.videoLibraryAutoUpdate,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setVideoLibraryAutoUpdate(value);
              settingsContext.refresh();
            },
          ),
          // 扩展后台自动更新（默认关）：启动时把签名未变的漫画 / 视频扩展装成
          // 仓库新版；碰过在线源的进程里推迟到下次启动。只在有 Mihon 宿主且
          // 合规允许在线源的平台出现。
          SettingsSwitchItem(
            id: 'system.updates.extension_auto_update',
            title: t.updates_extension_auto_update,
            subtitle: t.updates_extension_auto_update_hint,
            icon: FushiIcons.sync,
            defaultValue: false,
            visible: (_) =>
                OnlineSourceKind.manga.isAvailable ||
                OnlineSourceKind.anime.isAvailable,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.mihonExtensionAutoUpdate,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo
                  .setMihonExtensionAutoUpdate(value);
              settingsContext.refresh();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'system.section.network',
        presentation: SettingsSectionPresentation.collapsed,
        title: t.section_network,
        items: <SettingsItem>[
          // 全应用唯一的代理项：自动 = env > 系统代理 > 直连；直连 = 明确禁用；
          // 手动 = 下方地址与可选认证。持久化地址键 `update_custom_proxy` 是历史遗留，
          // 冻结不改；旧安装若已有地址且还没有模式键，会自动投影成手动模式。
          SettingsSegmentedItem<String>(
            id: 'system.network_proxy_mode',
            title: t.network_proxy_mode_label,
            subtitle: t.settings_system_proxy_mode_hint,
            icon: FushiIcons.server,
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: kProxyModeAuto,
                label: t.network_proxy_mode_auto,
                icon: Icons.sync_outlined,
                tooltip: t.network_proxy_mode_auto_hint,
              ),
              SettingsSegmentOption<String>(
                value: kProxyModeDirect,
                label: t.network_proxy_mode_direct,
                icon: Icons.link_off_outlined,
                tooltip: t.network_proxy_mode_direct_hint,
              ),
              SettingsSegmentOption<String>(
                value: kProxyModeManual,
                label: t.network_proxy_mode_manual,
                icon: FushiIcons.settings,
                tooltip: t.network_proxy_mode_manual_hint,
              ),
            ],
            selected: (SettingsContext c) =>
                c.appModel.prefsRepo.networkProxyMode,
            onChanged: (SettingsContext c, String value) async {
              await c.appModel.setNetworkProxyMode(value);
              resetSyncHttpClient();
              c.refresh();
            },
          ),
          SettingsTextItem(
            id: 'system.network_proxy',
            title: t.network_proxy_label,
            subtitle: t.network_proxy_address_hint,
            icon: FushiIcons.server,
            placeholder: t.network_proxy_hint,
            keyboardType: TextInputType.url,
            visible: (SettingsContext c) =>
                c.appModel.prefsRepo.networkProxyMode == kProxyModeManual,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.updateCustomProxy,
            onChanged: (SettingsContext settingsContext, String value) async {
              final String trimmed = value.trim();
              await settingsContext.appModel.setUpdateCustomProxy(trimmed);
              // 云同步的共享 client 在首次使用时就把代理解析结果固化进 findProxy 了，
              // 不丢弃它，用户改完代理仍走旧出口——那等于这条设置对同步不生效
              // （BUG-1348）。更新检查每次新建 client，不受影响。
              resetSyncHttpClient();
              // 非空且无法归一成合法 host:port → 提示（仍保存原串，运行时忽略）。
              if (trimmed.isNotEmpty &&
                  normalizeUserProxyHostPort(trimmed) == null) {
                final BuildContext ctx = settingsContext.context;
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  FushiSnackBar(content: Text(t.network_proxy_invalid)),
                );
              }
            },
          ),
          SettingsTextItem(
            id: 'system.network_proxy_username',
            title: t.network_proxy_username,
            // 认证的作用面必须说清：凭据是 dart:io `HttpClient.authenticateProxy`
            // 的 407 应答，只覆盖 app 自己发的 HTTP 出站。内置 torrent 引擎的 C ABI
            // （`ht_apply_proxy`）只接 type/host/port，libtorrent 的
            // `settings_pack::proxy_username/password` 根本没被导出，凭据到不了
            // P2P 那一侧；不写出来用户会以为「开了 P2P 走代理」就连上了。
            subtitle: t.network_proxy_credentials_scope_hint,
            icon: FushiIcons.person,
            visible: (SettingsContext c) =>
                c.appModel.prefsRepo.networkProxyMode == kProxyModeManual,
            value: (SettingsContext c) =>
                c.appModel.prefsRepo.networkProxyUsername,
            onChanged: (SettingsContext c, String value) async {
              await c.appModel.prefsRepo.setNetworkProxyUsername(value.trim());
              resetSyncHttpClient();
            },
          ),
          SettingsTextItem(
            id: 'system.network_proxy_password',
            title: t.network_proxy_password,
            icon: Icons.password_outlined,
            secret: true,
            visible: (SettingsContext c) =>
                c.appModel.prefsRepo.networkProxyMode == kProxyModeManual,
            value: (SettingsContext c) =>
                c.appModel.prefsRepo.networkProxyPassword,
            onChanged: (SettingsContext c, String value) async {
              await c.appModel.prefsRepo.setNetworkProxyPassword(value);
              resetSyncHttpClient();
            },
          ),
          // GitHub 加速镜像（ghproxy 等第三方反代）是直连失败后的兜底，不是代理出口，
          // 但同属「请求从哪儿走」，放在网络分区。默认开（中国网络的更新 / 词典下载靠
          // 它）；关掉只剩直连与 jsDelivr——安全软件拦截镜像域名、或不愿请求经第三方
          // 代理的用户用（拍板台 0E-r9q489Y）。读取端是请求时现读的闭包，不必重建 client。
          SettingsSwitchItem(
            id: 'system.network_github_mirrors',
            title: t.network_github_mirrors_label,
            subtitle: t.network_github_mirrors_hint,
            icon: FushiIcons.cloudDownload,
            defaultValue: true,
            value: (SettingsContext c) =>
                c.appModel.prefsRepo.gitHubMirrorsEnabled,
            onChanged: (SettingsContext c, bool value) async {
              await c.appModel.prefsRepo.setGitHubMirrorsEnabled(value);
              c.refresh();
            },
          ),
          // P2P（torrent）传输单独列出：**默认直连**，用户明确改档才跟上面的
          // 全局出口。三档：direct 直连；proxy 全代理（可能降速，且不少代理
          // 服务商禁止 BT 流量：限速/警告/封号）；mixed 混合——tracker 经代理、
          // DHT 与 peer 直连，节点获取范围最大，但真实 IP 暴露给 DHT/peer/
          // tracker（连通性工具，非隐私工具）。副标题就是警告。只对内置引擎
          // 生效；外接 qBittorrent 的代理在它自己的 WebUI 里配，这里不越权改
          // 用户的 qB 设置。
          SettingsSegmentedItem<String>(
            id: 'system.network_proxy_p2p',
            title: t.network_proxy_p2p_label,
            subtitle: t.network_proxy_p2p_warning,
            icon: Icons.swap_vert_outlined,
            options: <SettingsSegmentOption<String>>[
              SettingsSegmentOption<String>(
                value: 'direct',
                label: t.network_proxy_p2p_mode_direct,
                icon: Icons.link_off_outlined,
              ),
              SettingsSegmentOption<String>(
                value: 'proxy',
                label: t.network_proxy_p2p_mode_proxy,
                icon: FushiIcons.server,
              ),
              SettingsSegmentOption<String>(
                value: 'mixed',
                label: t.network_proxy_p2p_mode_mixed,
                icon: Icons.alt_route_outlined,
              ),
            ],
            selected: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.p2pProxyMode,
            onChanged: (SettingsContext settingsContext, String value) async {
              await settingsContext.appModel.setP2pProxyMode(value);
              settingsContext.refresh();
            },
          ),
        ],
      ),
      // 「隐私」：会让数据离开这台设备的开关集中放一处。
      SettingsSection(
        id: 'system.section.privacy',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_system_section_privacy,
        items: <SettingsItem>[
          // 安装统计心跳（updates/usage_heartbeat.dart）：iOS 不发，开关也不出现。
          SettingsSwitchItem(
            id: 'system.usage_stats_enabled',
            title: t.usage_stats_enabled,
            subtitle: t.settings_system_usage_stats_hint,
            icon: Icons.query_stats_outlined,
            visible: _usageStatsVisible,
            value: (SettingsContext settingsContext) =>
                settingsContext.appModel.prefsRepo.usageStatsEnabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await settingsContext.appModel.prefsRepo.setUsageStatsEnabled(
                value,
              );
              settingsContext.refresh();
            },
          ),
          // 开关上只放一句短说明；完整的字段清单（原开关描述）点开对话框看。
          SettingsNavigationItem(
            id: 'system.usage_stats_fields',
            title: t.settings_system_usage_stats_fields,
            icon: FushiIcons.info,
            visible: _usageStatsVisible,
            onTap: _showUsageStatsFieldsDialog,
          ),
          // 闪退报告（feedback/crash_report.dart）：默认关；打开 = 以后闪退后下次启动
          // 不再询问、直接把日志发给开发者。开关存在错误日志目录的状态文件里（启动即
          // 闪退时数据库还没开也要读得到），不进 Profile、不进备份。
          SettingsSwitchItem(
            id: 'system.updates.crash_report_auto_send',
            title: t.feedback_crash_auto_send_setting,
            subtitle: t.feedback_crash_auto_send_setting_hint,
            icon: FushiIcons.error,
            value: (SettingsContext settingsContext) =>
                CrashReporter.instance.autoSend,
            onChanged: (SettingsContext settingsContext, bool value) async {
              CrashReporter.instance.setAutoSend(value);
              settingsContext.refresh();
            },
          ),
        ],
      ),
      SettingsSection(
        id: 'system.section.diagnostics',
        presentation: SettingsSectionPresentation.collapsed,
        title: t.settings_destination_diagnostics,
        // 错误 / 调试日志的实时条数与「调试日志」行的显隐：本分组自己订阅两个日志
        // 服务。此前由宿主页整页 setState，调试日志开着时每条 debugPrint 都把整页
        // 设置行重建一遍。
        liveListenable: (_) => Listenable.merge(<Listenable>[
          ErrorLogService.instance,
          DebugLogService.instance,
        ]),
        items: <SettingsItem>[
          // 标题里的实时条数走 titleBuilder（渲染时求值）。写成构造期插值会把整棵
          // schema 变成「每次 setState 都得重建才能刷新计数」的状态载体——那正是
          // 全量重建的成因之一（见 settings_destination.dart 的 titleBuilder 注释）。
          SettingsNavigationItem(
            id: 'diagnostics.error_log',
            title: t.error_log_label(n: 0),
            titleBuilder: (_) =>
                t.error_log_label(n: ErrorLogService.instance.entries.length),
            icon: Icons.report_problem_outlined,
            builder: (_) =>
                const ErrorLogPage(sendWithFeedback: openFeedbackWithLogs),
          ),
          // TODO-607 P0-3：崩溃转储（native minidump）。仅 Windows 显示——native
          // 端只在 Windows runner 经 SetUnhandledExceptionFilter 写 .dmp，移动端无此
          // 机制（仿 wgc_capture_log 的 isWindows 门控）。让纯 native 闪退（嵌套查词
          // 把进程带崩等，错误日志里看不到）有可上传的二进制证据。
          SettingsNavigationItem(
            id: 'diagnostics.crash_dumps',
            // 同上走 titleBuilder——这一行的计数还要同步扫目录，构造期算等于每次
            // setState 都做一次磁盘 IO。
            title: t.crash_dump_label(n: 0),
            titleBuilder: (_) => t.crash_dump_label(
              n: CrashDumpLocator.listCurrentPlatformDumps().length,
            ),
            icon: Icons.bug_report_outlined,
            visible: (_) => hostPlatform.isWindows,
            builder: (_) => const CrashDumpPage(),
          ),
          // 用户 2026-11-16：「加一个状态检测，在 app 内看 CPU 占用、内存占用，检测卡顿」。
          // 页面打开 / 悬浮小窗开着时才采样，见 status_monitor.dart。
          SettingsNavigationItem(
            id: 'diagnostics.status_monitor',
            title: t.settings_status_monitor_title,
            subtitle: t.settings_status_monitor_hint,
            icon: FushiIcons.speed,
            builder: (_) => const StatusMonitorPage(),
          ),
          // 用户 2026-11-29：卡顿黑匣子（默认开）——常驻记录卡顿与卡顿前的操作，随反馈附带。
          // 见 jank_black_box.dart。
          SettingsSwitchItem(
            id: 'diagnostics.jank_black_box',
            title: t.settings_jank_black_box_title,
            subtitle: t.settings_jank_black_box_hint,
            icon: FushiIcons.history,
            value: (_) => JankBlackBox.instance.enabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await JankBlackBox.instance.setEnabled(value);
              settingsContext.refresh();
            },
          ),
          // 深度归因（默认关，用户拍板）：记慢任务 / 慢帧的起点调用点，有 CPU 开销。
          SettingsSwitchItem(
            id: 'diagnostics.jank_deep_attribution',
            title: t.settings_jank_deep_attribution_title,
            subtitle: t.settings_jank_deep_attribution_hint,
            icon: FushiIcons.manageSearch,
            visible: (_) => JankBlackBox.instance.enabled,
            value: (_) => JankBlackBox.instance.deepAttribution,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await JankBlackBox.instance.setDeepAttribution(value);
              settingsContext.refresh();
            },
          ),
          SettingsNavigationItem(
            id: 'diagnostics.debug_log',
            title: t.debug_log_title(count: 0),
            titleBuilder: (_) => t.debug_log_title(
              count: DebugLogService.instance.entries.length,
            ),
            icon: Icons.terminal_outlined,
            visible: (_) =>
                DebugLogService.instance.enabled ||
                DebugLogService.instance.entries.isNotEmpty,
            builder: (_) =>
                const DebugLogPage(sendWithFeedback: openFeedbackWithLogs),
          ),
          SettingsSwitchItem(
            id: 'diagnostics.debug_log_enabled',
            title: t.debug_log_toggle,
            subtitle: t.settings_system_debug_log_hint,
            icon: Icons.rule_outlined,
            value: (_) => DebugLogService.instance.enabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await DebugLogService.instance.setEnabled(value);
              settingsContext.refresh();
            },
          ),
          // 用户 2026-09-12：导出统计诊断日志排查阅读速度异常。正文 = 头信息 +
          // 最近会话快照（字/时一列）+ StudyClock / 阅读器账本 / 有声书恢复流水；
          // 桌面弹保存对话框、移动端走系统分享（saveLogToFile 内部分流）。
          SettingsActionItem(
            id: 'diagnostics.study_diag_export',
            title: t.settings_study_diag_export,
            subtitle: t.settings_study_diag_export_hint,
            icon: Icons.save_alt_outlined,
            cli: SettingsCliAction(
              params: _kDiagExportParams,
              run: (SettingsContext c, Map<String, String> args) async =>
                  _writeDiagExport(args, await _buildStudyDiagLog(c.appModel)),
            ),
            onTap: _exportStudyDiagLog,
          ),
          // 用户 2026-09-22：「视频模块加入日志用于分析视频为什么卡顿、查词为什么
          // 卡」。与统计诊断流水（永远开着、密度低）不同，这套是 mpv 级别的详尽日志
          // ——每秒一行帧耗时汇总 + 每秒一行 libmpv 属性快照 + libmpv 自己的 verbose
          // log-file，常开会白白吃 IO，所以默认关闭、复现期才打开。
          SettingsSwitchItem(
            id: 'diagnostics.video_diag_log_enabled',
            title: t.settings_video_diag_toggle,
            subtitle: t.settings_video_diag_toggle_hint,
            icon: Icons.videocam_outlined,
            value: (_) => VideoDiagLog.instance.enabled,
            onChanged: (SettingsContext settingsContext, bool value) async {
              await VideoDiagLog.instance.setEnabled(value);
              settingsContext.refresh();
            },
          ),
          SettingsActionItem(
            id: 'diagnostics.video_diag_export',
            title: t.settings_video_diag_export,
            subtitle: t.settings_video_diag_export_hint,
            icon: Icons.save_alt_outlined,
            // 开关关着也留着导出：复现完先关掉再导出是很自然的顺序，此时流水仍在
            // （[VideoDiagLog.setEnabled] 只停止记录、不清空）。
            cli: SettingsCliAction(
              params: _kDiagExportParams,
              run: (SettingsContext c, Map<String, String> args) async =>
                  _writeDiagExport(args, await _buildVideoDiagLog(c.appModel)),
            ),
            onTap: _exportVideoDiagLog,
          ),
        ],
      ),
      SettingsSection(
        id: 'system.section.about',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.settings_system_section_about,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'system.app_version',
            icon: FushiIcons.info,
            builder: _buildRuntimeAppVersionRow,
          ),
          // 反馈（反馈 45e1P7jN98 / cqx_Fv6kUY）：关于区常驻入口，与首页工具栏、
          // 悬浮球的反馈按钮是同一个函数（openFeedbackCenter）。那两处都可以在
          // 设置里关掉，这一行不随任何模块开关显隐，保证反馈中心永远可达。
          SettingsNavigationItem(
            id: 'system.feedback',
            title: t.feedback_title,
            icon: FushiIcons.forum,
            // 从设置里点开时截到的是设置页，没有意义；不预截图。
            onTap: (SettingsContext c) =>
                openFeedbackCenter(c.context, captureScreen: false),
          ),
          // 官网。与宽屏侧栏左上角的 app 图标是同一个入口（openOfficialWebsite），
          // URL 只存在 official_links.dart 一处。
          SettingsActionItem(
            id: 'system.website',
            title: t.options_website,
            icon: Icons.language_outlined,
            cli: const SettingsCliAction.tap(),
            onTap: (_) async {
              await openOfficialWebsite();
            },
          ),
          SettingsActionItem(
            id: 'system.github',
            title: t.options_github,
            icon: Icons.public_outlined,
            cli: const SettingsCliAction.tap(),
            onTap: (_) async {
              await launchUrl(
                Uri.parse('https://github.com/hajisensai/fushi'),
                mode: LaunchMode.externalApplication,
              );
            },
          ),
          SettingsActionItem(
            id: 'system.github_sponsors',
            title: t.options_github_sponsors,
            // App Store 3.1.1：iOS 不放外部打赏入口（判据见 store_compliance.dart）。
            visible: (_) =>
                StoreRestrictedCapability.externalDonation.isAvailable,
            icon: FushiIcons.favorite,
            cli: const SettingsCliAction.tap(),
            onTap: (_) async {
              await launchUrl(
                Uri.parse(kGitHubSponsorsUrl),
                mode: LaunchMode.externalApplication,
              );
            },
          ),
          SettingsActionItem(
            id: 'system.ko_fi',
            title: t.options_ko_fi,
            // App Store 3.1.1：iOS 不放外部打赏入口（判据见 store_compliance.dart）。
            visible: (_) =>
                StoreRestrictedCapability.externalDonation.isAvailable,
            icon: FushiIcons.favorite,
            cli: const SettingsCliAction.tap(),
            onTap: (_) async {
              await launchUrl(
                Uri.parse(kKoFiUrl),
                mode: LaunchMode.externalApplication,
              );
            },
          ),
          // 全仓此前没有任何入口能打开依赖许可清单；用框架自带的 LicensePage，
          // 它读 LicenseRegistry（含 pub 依赖与 assets 里登记的许可）。
          SettingsNavigationItem(
            id: 'system.open_source_licenses',
            title: t.settings_system_open_source_licenses,
            subtitle: t.settings_system_open_source_licenses_hint,
            icon: FushiIcons.code,
            onTap: (SettingsContext c) => pushSettingsPage(
              c,
              (_) => LicensePage(
                applicationName: 'Fushi',
                applicationVersion: formatAppVersionDisplay(
                  c.appModel.packageInfo,
                  runningCodeVersion: fushiRunningCodeVersion,
                ),
              ),
            ),
          ),
          // 免费与开源声明：GPLv3、官方版本永久免费、付费了怎么办、官方渠道与条款链接。
          SettingsNavigationItem(
            id: 'system.free_software_statement',
            title: t.settings_system_free_software_statement,
            subtitle: t.settings_system_free_software_statement_hint,
            icon: FushiIcons.verified,
            onTap: (SettingsContext c) =>
                pushSettingsPage(c, (_) => const FreeSoftwareStatementPage()),
          ),
          // TMDB 署名 —— **合约义务，不是可选的致谢**。
          //
          // 视频封面/元数据刮削使用 TMDB API（内置 key，见 tmdb_default_key.dart），
          // 其 Terms of Use 第 3 节要求应用内显著位置展示 TMDB 标识与下面这句原文
          // 免责声明。声明句**刻意不翻译**：TMDB 要求逐字展示该英文原句，17 种语言
          // 都用同一份。文案照抄条款当前版本（2023-10-20）的括号占位句，应用场景取
          // "application"：`This application uses TMDB and the TMDB APIs but is not
          // endorsed, certified, or otherwise approved by TMDB.` —— 旧措辞
          // "not endorsed or certified" 少了 "or otherwise approved"，不是原句。
          //
          // logo 部分见 [_buildTmdbAttributionRow]：条款同时要求展示 TMDB 标识，
          // 原图已逐字节入库（assets/attribution/tmdb/，provenance 见该目录
          // README.md）。文字与 logo 是**一对合约义务**——删 about_tmdb_attribution
          // 前不要先删 logo，反之亦然；要走一起走（连同内置 key 一并移除时）。
          SettingsCustomItem(
            id: 'system.tmdb_attribution',
            searchTitle: 'TMDB',
            // 免责声明正文同时挂在 schema 上：custom 行的正文由 builder 自绘
            //（settings_schema_widgets 的 switch 只调 builder，不读 title/
            // subtitle/icon），所以这里的 subtitle 是**纯搜索元数据、零渲染影响**
            // ——filterSettingsEntries 的 haystack 取 `item.subtitle`，不挂就只剩
            // searchTitle 'TMDB' 可搜，用户搜声明正文里的词（endorsed / certified
            // / approved）搜不到这一行。同款用法见 settings_search 里
            // bodySearchEntries 的合成项。
            subtitle: t.about_tmdb_attribution,
            icon: FushiIcons.video,
            builder: _buildTmdbAttributionRow,
          ),
          // MangaBaka 署名：书 / 漫画的系列资料与每卷封面来自 MangaBaka（CC BY-NC-SA
          // 4.0），许可要求可见署名并链接来源。展示 MangaBaka 图的地方（刮削弹窗、
          // 合集刮削结果、书的编辑页）另有就地署名；这里是常驻的总署名。
          SettingsActionItem(
            id: 'system.mangabaka_attribution',
            title: 'MangaBaka',
            subtitle: t.about_mangabaka_attribution,
            icon: FushiIcons.books,
            cli: const SettingsCliAction.tap(),
            onTap: (_) async {
              await launchUrl(
                Uri.parse('https://mangabaka.org/'),
                mode: LaunchMode.externalApplication,
              );
            },
          ),
        ],
      ),
    ],
  );
}

/// 安装统计心跳（updates/usage_heartbeat.dart）只在发心跳的平台出现；它原本住在
/// 「更新」分区、受该分区的 [platformSupportsUpdateCheck] 门控，挪进「隐私」后
/// 两个条件一起下放到行上（开关与「查看字段」行共用）。
bool _usageStatsVisible(SettingsContext _) =>
    platformSupportsUpdateCheck() && platformSendsUsageHeartbeat();

/// 「查看发送的具体字段」：开关描述只留一句短的，完整的字段清单在这里。
Future<void> _showUsageStatsFieldsDialog(SettingsContext settingsContext) =>
    showSettingsDialog(
      settingsContext,
      (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(t.usage_stats_enabled),
        content: Text(t.usage_stats_enabled_hint),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(t.dialog_close),
          ),
        ],
      ),
    );

/// 「通用 › 键盘与手柄」的快捷键入口。
SettingsItem buildKeyboardShortcutsItem() {
  return SettingsNavigationItem(
    id: 'system.keyboard_shortcuts',
    title: t.settings_general_shortcuts_title,
    subtitle: t.settings_general_shortcuts_hint,
    // 「实验性」后缀已摘除（用户决策）：改键/冲突重分配/可视化键盘与
    // 手柄图/三通道实时录键均已齐备，页面不再是实验功能。
    icon: FushiIcons.keyboard,
    onTap: (SettingsContext settingsContext) async {
      await pushSettingsPage(
        settingsContext,
        (_) => const ShortcutSettingsPage(),
      );
    },
  );
}

/// 「通用 › 键盘与手柄」的焦点导航开关。
SettingsItem buildFocusNavigationItem() {
  return SettingsSwitchItem(
    id: 'system.focus_navigation',
    title: t.focus_navigation_enabled,
    subtitle: t.focus_navigation_enabled_hint,
    icon: Icons.gamepad_outlined,
    value: (SettingsContext settingsContext) =>
        settingsContext.appModel.prefsRepo.experimentalFocusNavigationEnabled,
    onChanged: (SettingsContext settingsContext, bool value) async {
      await settingsContext.appModel.prefsRepo
          .setExperimentalFocusNavigationEnabled(value);
      settingsContext.refresh();
    },
  );
}

/// 「通用 › 性能与上手」的小内存模式。
SettingsItem buildLowMemoryModeItem() {
  return SettingsSwitchItem(
    id: 'system.low_memory_mode',
    title: t.low_memory_mode,
    subtitle: t.low_memory_mode_hint,
    icon: Icons.memory_outlined,
    value: (SettingsContext settingsContext) =>
        settingsContext.appModel.prefsRepo.lowMemoryMode,
    onChanged: (SettingsContext settingsContext, bool value) async {
      await settingsContext.appModel.setLowMemoryMode(value);
      settingsContext.refresh();
    },
  );
}

/// 「通用 › 性能与上手」的新手引导重开入口。
SettingsItem buildOnboardingWizardItem() {
  // 新手引导重开入口（首启由 HomePage 自动弹一次）；引导本身只跳转
  // 既有配置页面，不写任何功能开关。
  return SettingsNavigationItem(
    id: 'system.onboarding_wizard',
    title: t.onboarding_reopen,
    subtitle: t.settings_general_onboarding_hint,
    icon: FushiIcons.flag,
    onTap: (SettingsContext settingsContext) async {
      await pushSettingsPage(
        settingsContext,
        (_) => const OnboardingWizardPage(),
      );
    },
  );
}

/// 「导航与首页 › 启动与底栏」的启动页。
SettingsItem buildStartupPageItem() {
  // 启动页（反馈 #PwEC1evz1E）：取代旧开关「启动时打开查词」，可选任一此刻
  // 可见、有底栏 tab 的模块（选项随功能模块开关与排序实时变化）。所选模块
  // 被关掉时这里显示「底栏第一个页面」，与启动时的实际落点（homeInitialTab）
  // 一致；重新打开该模块后用户原先的选择照旧生效。
  // item id 沿用旧开关的 'appearance.startup_default_dictionary_tab'（设置
  // 搜索锚点，历史命名，非持久化 key）；持久化见 ModuleId.startupPrefKey。
  return SettingsSegmentedItem<String>(
    id: 'appearance.startup_default_dictionary_tab',
    title: t.startup_module,
    subtitle: t.startup_module_hint,
    icon: FushiIcons.home,
    dropdown: true,
    defaultValue: _kStartupModuleDefault,
    options: _startupModuleOptions(null),
    optionsBuilder: (SettingsContext settingsContext) =>
        _startupModuleOptions(settingsContext.appModel.moduleVisibility),
    selected: (SettingsContext settingsContext) =>
        _startupModuleToken(settingsContext.appModel),
    onChanged: (SettingsContext settingsContext, String token) async {
      await settingsContext.appModel.prefsRepo.setStartupModule(
        _startupModuleOfToken(token),
      );
      settingsContext.refresh();
    },
  );
}

/// 诊断导出在控制通道上的参数：CLI 给目标文件（代替保存对话框 / 系统分享）。
const List<SettingsCliParam> _kDiagExportParams = <SettingsCliParam>[
  SettingsCliParam('value', help: '导出到的文件（绝对路径）', path: true),
  SettingsCliParam('overwrite', help: 'true = 目标已存在时覆盖', required: false),
];

/// 控制通道导出：写到给定路径；已存在且没要求覆盖时拒绝。
Future<Object?> _writeDiagExport(Map<String, String> args, String log) async {
  final File file = File(args['value']!);
  if (file.existsSync() && args['overwrite'] != 'true') {
    throw ArgumentError('${file.path} 已存在；覆盖请加 --arg overwrite=true');
  }
  await file.parent.create(recursive: true);
  await file.writeAsString(log);
  return <String, Object?>{'path': file.path, 'bytes': await file.length()};
}

Future<String> _buildStudyDiagLog(AppModel appModel) => buildStudyDiagExport(
  appModel.database,
  appVersion: resolveCurrentAppVersion(appModel.packageInfo.version),
  readingIdleTimeoutMinutes: appModel.prefsRepo.readingIdleTimeoutMinutes,
  statDayResetHour: appModel.prefsRepo.statDayResetHour,
);

Future<String> _buildVideoDiagLog(AppModel appModel) =>
    buildVideoDiagExportFromDisk(
      appVersion: resolveCurrentAppVersion(appModel.packageInfo.version),
      lowMemoryMode: appModel.prefsRepo.lowMemoryMode,
    );

/// 设置 › 诊断 › 导出统计诊断日志（正文见 [buildStudyDiagExport]）。
Future<void> _exportStudyDiagLog(SettingsContext settingsContext) async {
  final String log = await _buildStudyDiagLog(settingsContext.appModel);
  if (!settingsContext.context.mounted) return;
  await saveLogToFile(
    context: settingsContext.context,
    log: log,
    fileName: 'fushi_study_diag_log.txt',
    subject: t.study_diag_share_subject,
  );
}

/// 设置 › 诊断 › 导出视频诊断日志（正文见 [buildVideoDiagExportFromDisk]）。
/// 三段：头信息（含小内存模式 / 热槽状态）+ 统一时间轴 + libmpv 原始日志尾部。
Future<void> _exportVideoDiagLog(SettingsContext settingsContext) async {
  final String log = await _buildVideoDiagLog(settingsContext.appModel);
  if (!settingsContext.context.mounted) return;
  await saveLogToFile(
    context: settingsContext.context,
    log: log,
    fileName: 'fushi_video_diag_log.txt',
    subject: t.video_diag_share_subject,
  );
}

/// 手动「立即检查更新」：编排在 [checkAppUpdateNow]（与更新中心的 app 新版本
/// 条目共用同一条应用内下载安装链路）。
Future<void> _checkUpdateNow(SettingsContext settingsContext) =>
    checkAppUpdateNow(settingsContext.context, settingsContext.appModel);

String _selectedUpdateChannel(SettingsContext settingsContext) {
  if (settingsContext.appModel.prefsRepo.updateDebugChannel) return 'debug';
  if (settingsContext.appModel.prefsRepo.updateBetaChannel) return 'beta';
  return 'stable';
}

/// TMDB 官方标识（`Primary short (blue)`）在包内的路径。
///
/// 这张 PNG 由 themoviedb.org/about/logos-attribution 下发的**矢量原图**栅格化而来；
/// 原图 `assets/attribution/tmdb/blue_square_1.svg` 逐字节入库存证（sha256 即 TMDB
/// 直链文件名里那串摘要）。之所以不直接渲染 SVG：Flutter 唯一现实的 SVG 方案
/// `flutter_svg` 不支持 CSS，而 TMDB 原图把唯一填充写在 `<style>` 类里，解析后渐变
/// 全丢、整个标识渲染成纯黑——那本身就是「改色」。栅格化只做尺寸映射，未改色 /
/// 改比例 / 翻转 / 旋转 / 裁剪。来源、哈希、配方与守卫见同目录 README.md 与
/// `test/settings/tmdb_attribution_test.dart`。
@visibleForTesting
const String kTmdbLogoAsset = 'assets/attribution/tmdb/logo_tmdb.png';

/// logo 展示高度（dp）；宽度见 [_kTmdbLogoWidth]（24 × 190.24/81.52 ≈ 56.0）。
///
/// 条款要求展示 TMDB 标识，但它**不得比本应用自己的标识更显眼**。这条义务的实测
/// 依据（数字均可按下列位置复核）：
///
/// - 同一行左侧的图标徽标是 30dp：`_SettingsIcon` 在 Material 下走
///   `FushiBadge(size: 18, padding: EdgeInsets.all(6))`，18+6*2 = 30
///   （`utils/components/settings_shared.dart`）。24dp 与之同量级。
/// - 应用自身图标在 Flutter widget 树里有两个真渲染点。设置 › 外观 › 应用图标的
///   预设瓦片（`miscellaneous_settings_page.dart` 的 `_AppIconTile`）中，
///   `SizedBox.square(72)` 扣掉 `FushiCard` 描边的 1dp 内缩与 `gap/2 = 4` 的
///   双侧 padding，图片实得 62×62dp；宽屏主导航 rail 的品牌位直接显示经过圆角
///   裁切的 64×64dp 图片。取较大的 64dp 作比较，TMDB 标识 24dp 高 = 其 37.5%；
///   面积 24×56.0 ≈ 1344dp²，是其 4096dp² 的 32.8%——
///   两个维度都更小，满足条款的 "less prominent"。
/// - 除上述预设瓦片和宽屏 rail 外应用图标不再重复绘制：首页 dashboard、
///   loading/splash 都不传图；窄屏底栏也没有品牌位。
///
/// 所以旧注释那句「远小于应用自身 logo 的**任何**展示尺寸」结论对、依据错：可比
/// 的最大展示尺寸现在是 64×64dp。调整本值前请重跑上述核对——这段是「不得更显眼」
/// 的唯一书面依据，守卫只能钉住上限（≤32dp），钉不住依据本身。
const double _kTmdbLogoHeight = 24;

/// 原图 viewBox 是 `0 0 190.24 81.52`；宽度按该比例算死，配合 [BoxFit.contain]
/// 保证任何主题/文字缩放下都不会被拉伸变形（改比例同样是条款禁止项）。
const double _kTmdbLogoWidth = _kTmdbLogoHeight * 190.24 / 81.52;

/// TMDB 署名行：官方标识 + 条款原句免责声明，点击跳官网。
///
/// 用 [SettingsCustomItem] 而不是 [SettingsActionItem]，只因为 schema 的 `icon`
/// 槽是 `IconData`、放不下一张图；行本体仍是共享的 [AdaptiveSettingsRow]，
/// 焦点/密度/折叠行为与其它设置行完全一致。
Widget _buildTmdbAttributionRow(SettingsContext settingsContext) {
  return AdaptiveSettingsRow(
    title: 'TMDB',
    subtitle: t.about_tmdb_attribution,
    icon: FushiIcons.video,
    showIcon: true,
    trailing: SizedBox(
      height: _kTmdbLogoHeight,
      width: _kTmdbLogoWidth,
      child: Image.asset(
        kTmdbLogoAsset,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'TMDB',
      ),
    ),
    onTap: () async => launchUrl(
      Uri.parse('https://www.themoviedb.org/'),
      mode: LaunchMode.externalApplication,
    ),
  );
}

Widget _buildRuntimeAppVersionRow(SettingsContext settingsContext) {
  final packageInfo = settingsContext.appModel.packageInfo;
  return AdaptiveSettingsRow(
    title: t.app_version,
    subtitle: formatAppVersionDisplay(
      packageInfo,
      runningCodeVersion: fushiRunningCodeVersion,
    ),
    icon: FushiIcons.info,
    showIcon: true,
  );
}

/// 版本展示文案。versionName 是 semver（含 `-debug.5613` 等预发布段），
/// buildNumber 是 Android versionCode（如 `1000561300`），两者语义不同：
/// 绝不能用 semver 的 `+` build-metadata 把 versionCode 拼进 versionName，
/// 否则会渲染出畸形的 `0.11.1-debug.5613+1000561300`。用括号并列展示。
///
/// [runningCodeVersion] 是编译进 `app.so` 的构建版本（见 `build_version.dart`），
/// [PackageInfo.version] 则来自 exe / Info.plist / manifest 的版本资源。两者是
/// **两个文件**：Inno 的回滚保留被覆盖的文件、只删本次新建的文件，所以「新 exe +
/// 旧 app.so」这种半更新态完全可能落地（BUG-1786 现场），而版本资源照样报新版本。
///
/// 不一致时并排显示 exe 那个值——关于页是用户唯一能自查这件事的地方。
@visibleForTesting
String formatAppVersionDisplay(
  PackageInfo packageInfo, {
  String? runningCodeVersion,
}) {
  final String executableVersion = packageInfo.version;
  final String shown = runningCodeVersion ?? executableVersion;
  final String display = '$shown (${packageInfo.buildNumber})';
  if (runningCodeVersion == null) return display;
  if (_isSameBuildVersion(runningCodeVersion, executableVersion)) {
    return display;
  }
  return '$display ≠ exe $executableVersion';
}

/// [codeVersion]（`app.so` 里的构建版本）与 [executableVersion]（exe / Info.plist /
/// manifest 的版本资源）是否来自同一次构建。
///
/// **不对称**：原生版本资源是代码版本的一种**有损渲染**——在版本字段只收数字段的
/// 平台上（Apple：`CFBundleShortVersionString` 至多三段非负整数），`release-desktop.yml`
/// 给 `--build-name` 传的是剥掉预发布段的 `apple_build_version_name`，而
/// `--dart-define=FUSHI_BUILD_VERSION` 注入的仍是完整版本名（守卫
/// `test/build/build_version_define_guard_test.dart` 同时钉死这两条）。所以两侧
/// **故意解耦**：iOS 上同一次构建就是 `2.2.1-beta.30` 的代码配 `2.2.1` 的 Info.plist。
///
/// 判据因此是「逐字相等 **或** 版本资源等于代码版本剥掉预发布段后的值」：
///
/// - Windows 半更新态 exe `2.2.1-debug.12216` / 代码 `2.2.1-debug.12215`：剥段得
///   `2.2.1` ≠ exe ⇒ 照常告警（BUG-1786 现场，基版本相同、只差序号一位，只比基
///   版本的实现会对唯一需要它的输入闭眼）。
/// - Apple 预发布包 exe `2.2.1` / 代码 `2.2.1-beta.30`：剥段后相等 ⇒ 静默。
///
/// **已知残留假阴性**：Windows「正式版 exe `2.2.1` + 同 base 预发布 app.so」的跨通道
/// 半更新态会被这条判据静默。这是有意的取舍——它与 Apple 的正常态在字符串层面完全
/// 同形，分开只能靠平台特例分支；换来的是 Apple 端不再常驻一个恒为真的「你的安装
/// 坏了」告警。真出这种跨通道半更新态时，更新检查侧（[resolveCurrentAppVersion] 吃
/// 代码版本）仍会照常提示新版本，用户不会被困住。
bool _isSameBuildVersion(String codeVersion, String executableVersion) {
  final String code = canonicalReleaseVersion(codeVersion);
  final String executable = canonicalReleaseVersion(executableVersion);
  if (code == executable) return true;
  // 原生版本字段只收数字段的平台上，版本资源里落地的是基版本段。
  return executable == releaseVersionBase(code);
}

/// 更新提醒开关的展示顺序（[UpdateFeedKind] 穷举）：内容域在前，扩展域其次，
/// 「应用新版」最后。
int _updateNotifyOrder(UpdateFeedKind kind) => switch (kind) {
  UpdateFeedKind.videoEpisode => 0,
  UpdateFeedKind.mangaChapter => 1,
  UpdateFeedKind.mangaExtension => 2,
  UpdateFeedKind.animeExtension => 3,
  UpdateFeedKind.novelExtension => 4,
  UpdateFeedKind.appRelease => 5,
};

final List<UpdateFeedKind> _updateNotifyKindsInDisplayOrder =
    List<UpdateFeedKind>.of(UpdateFeedKind.values)..sort(
      (UpdateFeedKind a, UpdateFeedKind b) =>
          _updateNotifyOrder(a).compareTo(_updateNotifyOrder(b)),
    );

/// 更新提醒开关一行的文案与图标（[UpdateFeedKind] 穷举）。
(String, String, IconData) _updateNotifyToggle(UpdateFeedKind kind) =>
    switch (kind) {
      UpdateFeedKind.videoEpisode => (
        t.updates_notify_video_episode,
        t.updates_notify_video_episode_hint,
        FushiIcons.video,
      ),
      UpdateFeedKind.mangaChapter => (
        t.updates_notify_manga_chapter,
        t.updates_notify_manga_chapter_hint,
        FushiIcons.manga,
      ),
      UpdateFeedKind.mangaExtension => (
        t.updates_notify_manga_extension,
        t.updates_notify_manga_extension_hint,
        FushiIcons.browserExtension,
      ),
      UpdateFeedKind.animeExtension => (
        t.updates_notify_anime_extension,
        t.updates_notify_anime_extension_hint,
        FushiIcons.browserExtension,
      ),
      UpdateFeedKind.novelExtension => (
        t.updates_notify_novel_extension,
        t.updates_notify_novel_extension_hint,
        FushiIcons.browserExtension,
      ),
      UpdateFeedKind.appRelease => (
        t.updates_notify_app_release,
        t.updates_notify_app_release_hint,
        Icons.system_update_outlined,
      ),
    };
