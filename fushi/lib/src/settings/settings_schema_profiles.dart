import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/pages/implementations/profile_management_page.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/i18n/strings.g.dart';

SettingsDestination buildProfilesDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.profiles,
    title: t.settings_destination_profile_presets,
    summary: t.settings_profiles_summary,
    icon: FushiIcons.profiles,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'profiles.section.current',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        title: t.profile_label,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'profiles.current',
            cliAction: const SettingsCliAction.unsupported(
              '在命令行用 `fushi_cli profile ls` 查看、`fushi_cli profile use <名或 id>` 切换配置',
            ),
            icon: FushiIcons.person,
            // searchTitle 复用选择器行的既有标题（无新 key），让配置选择进入搜索。
            searchTitle: t.profile_label,
            builder: buildProfilePickerRow,
          ),
        ],
      ),
    ],
    // 平铺：原本「配置管理」是一层独立路由子页，现在把其正文直接接在「配置」快速
    // 选择器下方，点一次设置就能管理 Profile，不再多跳一层。
    body: (_) => const ProfileManagementBody(),
  );
}
