import 'ledger.dart';

/// `fushi_ops_gate_reads` 的账。规则说明见 `lib/src/rules/ops_gate_reads.dart`。
///
/// 控制通道的横切门（模块开关、存储只读、上架合规、平台）只有一个声明处：路由构造时
/// 用 `OpGates`（`fushi/lib/src/ops/op_gates.dart`，不计数）声明，由路由的唯一入口
/// `CtlRoute.invoke` 执行。`lib/src/ops/` 里别处读这几种状态的**每一处**都在这里按
/// 文件、按种类登记处数——确实不是门的读取（设置回显、按可见性过滤列表、把可见性传给
/// 别的子系统去算）才能登记；要拒绝调用只能声明门。多一处少一处都红。
abstract final class OpsGateReads {
  static const String ruleName = 'fushi_ops_gate_reads';

  static const String module = 'module';
  static const String readonly = 'readonly';
  static const String store = 'store';
  static const String platform = 'platform';

  /// 通用偏好读取原语（`getPref` 等），键无论怎么来：判据的底层来源收口在各自的读取面
  /// 之后，处理器里不直读偏好。
  static const String pref = 'pref';

  static const String _opGates = 'fushi/lib/src/ops/op_gates.dart';

  static const List<Allowance> allowances = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/ops/ctl_ai_download_routes.dart',
      module,
      1,
      '在线来源哪些域参与 AI 下载（选后端，不拒绝调用）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_dictionary_routes.dart',
      platform,
      2,
      '回显此刻的制卡后端名（桌面 / iOS / Android 各走哪条，不拒绝调用）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_library_curate_routes.dart',
      module,
      1,
      'AI 模块关着时库管家只跑不用 AI 的那几步',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_library_routes.dart',
      module,
      1,
      '列条目 / 列来源按模块可见性过滤（不拒绝调用）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_media_links_routes.dart',
      module,
      1,
      'AI 模块关着时关联推断只用规则',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_music_import_routes.dart',
      store,
      1,
      '插件运行时判据接进路由声明的门（`MusicImportCtlDeps.pluginRuntime` 的唯一来源）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_online_routes.dart',
      module,
      1,
      '`navigation` 列出首页此刻有哪些页签',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_ai_routes.dart',
      module,
      2,
      '设置回显：AI 模块开没开',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_anki.dart',
      platform,
      12,
      '设置项可见性：哪些 Anki 设置项在本平台出现',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_discovery.dart',
      store,
      2,
      '设置项可见性：外部发现源 / 自建服务器设置在本构建出现',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_downloads.dart',
      module,
      1,
      '设置项可见性（哪些设置项此刻在设置页里）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_misc.dart',
      platform,
      2,
      '回包文案按平台区分（Android 建快捷方式 vs 桌面窗口图标）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_music_effects.dart',
      module,
      1,
      '设置项可见性',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_tracking.dart',
      module,
      1,
      '设置项可见性',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_video_providers.dart',
      module,
      2,
      '设置项可见性',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_body_video_providers.dart',
      store,
      1,
      '设置项可见性：外部发现源',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_model_routes.dart',
      platform,
      4,
      '本机模型推荐按平台 / 显卡（回显，不拒绝调用）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_routes.dart',
      module,
      6,
      '`settings modules`：模块开关本身的读写与回显（含持久化键）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_settings_routes.dart',
      platform,
      7,
      '`settings modules` 回显模块在本平台有没有（4）；快捷键默认值按平台（3）',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_video_routes.dart',
      store,
      1,
      '视频设置回显：外部发现源可不可用',
    ),
    Allowance(
      'fushi/lib/src/ops/settings_flow_ops_dialogs.dart',
      platform,
      2,
      '自定义图标的回包按平台选提示文案（Android 建快捷方式 / 桌面换窗口图标，不拒绝调用）',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/src/ops/'],
    kinds: <String>{module, readonly, store, platform, pref},
    allowances: allowances,
    uncounted: <String, List<String>>{
      module: <String>[_opGates],
      readonly: <String>[_opGates],
      store: <String>[_opGates],
      platform: <String>[_opGates],
      pref: <String>[_opGates],
    },
  );
}
