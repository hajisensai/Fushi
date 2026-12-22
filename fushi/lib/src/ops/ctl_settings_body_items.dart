import 'package:fushi/src/restricted/downloads_ops_feature.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/ops/ctl_settings_body_anki.dart';
import 'package:fushi/src/ops/ctl_settings_body_anki_sync.dart';
import 'package:fushi/src/ops/ctl_settings_body_music_effects.dart';
import 'package:fushi/src/ops/ctl_settings_body_video_providers.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';

/// **待迁移的旧形态，只减不增**（架构重构 O3，BUG-5664；棘轮
/// `test/settings/settings_single_declaration_ratchet_test.dart`）。
///
/// 走 `SettingsDestination.body` 逃生口的设置页（Anki 设置页、下载、追踪…）的
/// 设置项不在 schema 的 item 树里（正文是自绘 widget），于是在这里为控制通道
/// 另声明一遍——页面上改一个选项，这份不会跟着改，设置搜索与伴屏也看不见它们。
///
/// 迁移目标：正文里的行写成 schema 行（设置页、搜索、控制通道、伴屏同源）；
/// 对话框 / 独立编辑页 / 数据视图里的操作登记成拥有者行 / 分类的流程入口
/// （`settings_flow_ops.dart`）。
/// 每迁完一页删掉对应的 `ctl_settings_body_<页>.dart`，全部迁完删掉本类。
class CtlBodyPage {
  const CtlBodyPage({
    required this.breadcrumb,
    required this.items,
    this.visible,
    this.requiresModules = const <ModuleId>[],
  });

  /// 索引里的分区路径（`config ls` 的 section 列），如「制卡 › Anki」。
  final String breadcrumb;
  final List<SettingsItem> items;

  /// 整页在当前平台 / 模块下是否可用；null = 恒可用。
  final bool Function(SettingsContext context)? visible;

  /// 整页属于哪些模块的功能（全开着才可用），与 schema 行的
  /// [SettingsItem.requiresModules] 同一判据（[settingModulesEnabled]）。
  final List<ModuleId> requiresModules;

  /// 整页此刻是否可用：模块归属 + 纯展示的 [visible]。
  bool isVisible(SettingsContext context) =>
      settingModulesEnabled(requiresModules, context) &&
      (visible?.call(context) ?? true);
}

/// 全部逃生口页面的控制通道条目。每个页面一个 `ctl_settings_body_<页>.dart`，
/// 在这里汇总一行。
List<CtlBodyPage> buildCtlBodyPages() => <CtlBodyPage>[
  ...buildCtlAnkiBodyPages(),
  ...buildCtlAnkiSyncBodyPages(),
  ...?downloadsOpsFeature.orNull?.settingsBodyPages(),
  ...buildCtlVideoProvidersBodyPages(),
  ...buildCtlMusicEffectsBodyPages(),
];
