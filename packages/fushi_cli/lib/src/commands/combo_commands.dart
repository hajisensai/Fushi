import 'dart:convert';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/profile_combo_ops.dart';

/// `fushi_cli combo …`：组合设置（拍板台 design-combo-node-split；app 侧实现见
/// `fushi/lib/src/ops/ctl_profile_combo_routes.dart`）。组合本身的增删改名、绑定仍在 `profile` 组。
const List<CtlCommandGroup> comboCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'combo',
    summary: '组合设置：逐项继承 / 单独设置、作品的最终生效值',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'show',
        summary: '一份组合的设置树：每一项继承还是单独设置、能不能拆、生效值',
        usage: '<profile-id>',
        op: ProfileComboOps.show,
        call: _callProfileOnly,
        render: _renderCombo,
      ),
      CtlCommandSpec(
        name: 'split',
        summary: '在组合上单独设置一项（叶子或子组），复制此刻的生效值',
        usage: '<profile-id> <节点>',
        op: ProfileComboOps.split,
        call: _callProfileNode,
        render: _renderCombo,
      ),
      CtlCommandSpec(
        name: 'restore',
        summary: '让组合上的一项恢复继承默认组合',
        usage: '<profile-id> <节点>',
        op: ProfileComboOps.restore,
        call: _callProfileNode,
        render: _renderCombo,
      ),
      CtlCommandSpec(
        name: 'work',
        summary: '一部作品的最终生效值：每一项的值与来自哪一层 / 哪份组合',
        usage: '<作品键>',
        op: ProfileComboOps.workShow,
        call: _callWorkOnly,
        render: _renderWork,
      ),
      CtlCommandSpec(
        name: 'work-split',
        summary: '只对这部作品单独设置一项（首次会建「仅此作品」的匿名组合）',
        usage: '<作品键> <节点>',
        op: ProfileComboOps.workSplit,
        call: _callWorkNode,
        render: _renderWork,
      ),
      CtlCommandSpec(
        name: 'work-restore',
        summary: '让这部作品的一项恢复继承（全部恢复后匿名组合撤掉）',
        usage: '<作品键> <节点>',
        op: ProfileComboOps.workRestore,
        call: _callWorkNode,
        render: _renderWork,
      ),
    ],
  ),
];

CtlOpCall _callProfileOnly(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{
    ProfileComboOps.profileId.name: c.positional(0, 'profile-id'),
  },
);

CtlOpCall _callProfileNode(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{
    ProfileComboOps.profileId.name: c.positional(0, 'profile-id'),
  },
  args: <String, Object?>{ProfileComboOps.node.name: c.positional(1, '节点')},
);

CtlOpCall _callWorkOnly(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{ProfileComboOps.book.name: c.positional(0, '作品键')},
);

CtlOpCall _callWorkNode(CtlCommandContext c) => CtlOpCall(
  pathArgs: <String, String>{ProfileComboOps.book.name: c.positional(0, '作品键')},
  args: <String, Object?>{ProfileComboOps.node.name: c.positional(1, '节点')},
);

/// 直接显示接口已脱敏的生效值。用单行 JSON 区分空映射、空字符串和带换行的值。
String _renderValues(Object? values) =>
    values is Map ? '  ${jsonEncode(values)}' : '';

String _renderCombo(Object? data) {
  if (data is! Map || data['leaves'] is! List) return renderCtlJson(data);
  return <String>[
    '${data['name']}（id ${data['id']}）'
        '${data['default'] == true ? ' · 默认组合' : ''}'
        '${data['active'] == true ? ' · 正在使用' : ''}'
        '${data['ownSrsLibrary'] == true ? ' · 独立复习库' : ''}',
    for (final Object? leaf in data['leaves'] as List)
      if (leaf is Map)
        '  ${leaf['node']}  ${_stateLabel(leaf['state'])}'
            '${leaf['splittable'] == false && data['default'] != true ? '（不能单独设置）' : ''}'
            '${_renderValues(leaf['values'])}',
  ].join('\n');
}

String _stateLabel(Object? state) => switch (state) {
  'split' => '单独设置',
  'inherited' => '继承',
  'default' => '默认',
  _ => '$state',
};

String _renderWork(Object? data) {
  if (data is! Map || data['leaves'] is! List) return renderCtlJson(data);
  return <String>[
    if (data['workOnly'] == true) '作品层：仅此作品（匿名组合）',
    if (data['editable'] == false && data['workProfileId'] != null)
      '作品绑的是普通组合，只能在组合上改',
    for (final Object? leaf in data['leaves'] as List)
      if (leaf is Map && leaf['source'] is Map)
        '  ${leaf['node']}  ← ${(leaf['source'] as Map)['layer']}'
            '「${(leaf['source'] as Map)['profile'] ?? ''}」'
            '${_renderValues(leaf['values'])}',
  ].join('\n');
}
