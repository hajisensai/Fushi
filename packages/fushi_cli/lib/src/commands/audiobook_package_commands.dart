import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/audiobook_package_ops.dart';

/// `fushi_cli audiobook-package …`：有声书包（`.fushi-audiobook`；app 侧见
/// `fushi/lib/src/ops/ctl_audiobook_package_routes.dart`）。
const List<CtlCommandGroup> audiobookPackageCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'audiobook-package',
    summary: '有声书包（书 + 有声书 + 选角 + 头像，一个文件）：导出 / 查看 / 导入',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'export',
        summary: '把一本书连同它的有声书导出成 .fushi-audiobook（已有同名文件会覆盖）',
        usage: '<key> --out <文件>',
        configure: _configureExport,
        op: AudiobookPackageOps.export,
        call: _callExport,
        render: _renderTask,
      ),
      CtlCommandSpec(
        name: 'show',
        summary: '只读包：对应本机哪本书、会替换什么、缺哪些声音、带了哪些新读法规则',
        usage: '<文件.fushi-audiobook>',
        configure: _configurePlan,
        op: AudiobookPackageOps.plan,
        call: _callPlan,
        render: _renderPlan,
      ),
      CtlCommandSpec(
        name: 'import',
        summary: '导入一个有声书包（可撤销；替换本机已有的有声书 / 选角要 --replace）',
        usage: '<文件.fushi-audiobook>',
        configure: _configureImport,
        op: AudiobookPackageOps.importPackage,
        call: _callImport,
        render: _renderTask,
      ),
      CtlCommandSpec(
        name: 'task',
        summary: '一个导出 / 导入任务的进度与结果',
        usage: '<任务 id>',
        configure: _configureTask,
        op: AudiobookPackageOps.task,
        call: _callTask,
        render: _renderTask,
      ),
      CtlCommandSpec(
        name: 'cancel',
        summary: '取消导出，或还没开始写库的导入',
        usage: '<任务 id>',
        op: AudiobookPackageOps.cancel,
        call: _callCancel,
        render: _renderTask,
      ),
    ],
  ),
];

const String _noWaitHelp = '起了任务就返回（之后用 audiobook-package task 查）';

void _configureExport(ArgParser parser) => parser
  ..addOption('out', abbr: 'o', help: '写到哪个文件（没带扩展名自动补）')
  ..addFlag('no-wait', negatable: false, help: _noWaitHelp);

CtlOpCall _callExport(CtlCommandContext c) {
  final String? out = c.option('out');
  if (out == null || out.trim().isEmpty) {
    throw CtlUsageError('要给 --out <文件>');
  }
  return CtlOpCall(
    args: <String, Object?>{
      AudiobookPackageOps.key.name: c.positional(0, 'key').trim(),
      AudiobookPackageOps.out.name: ctlAbsolutePath(out),
      if (!c.flag('no-wait')) AudiobookPackageOps.wait.name: true,
    },
  );
}

Map<String, Object?> _package(CtlCommandContext c) => <String, Object?>{
  AudiobookPackageOps.file.name: ctlAbsolutePath(
    c.positional(0, '文件.fushi-audiobook'),
  ),
  if (c.flag('as-new')) AudiobookPackageOps.asNew.name: true,
};

void _configurePlan(ArgParser parser) =>
    parser.addFlag('as-new', negatable: false, help: '本机有同名但正文不同的书时，作为另一本新书导入');

CtlOpCall _callPlan(CtlCommandContext c) => CtlOpCall(args: _package(c));

void _configureImport(ArgParser parser) {
  _configurePlan(parser);
  parser
    ..addFlag('replace', negatable: false, help: '同意替换本机这本书已有的有声书 / 选角')
    ..addFlag('add-rules', negatable: false, help: '把包里本机没有的读法规则加进来（对所有书生效）')
    ..addFlag('no-wait', negatable: false, help: _noWaitHelp);
}

CtlOpCall _callImport(CtlCommandContext c) => CtlOpCall(
  args: <String, Object?>{
    ..._package(c),
    if (c.flag('replace')) AudiobookPackageOps.replace.name: true,
    if (c.flag('add-rules')) AudiobookPackageOps.addRules.name: true,
    if (!c.flag('no-wait')) AudiobookPackageOps.wait.name: true,
  },
);

Map<String, String> _taskId(CtlCommandContext c) => <String, String>{
  AudiobookPackageOps.taskId.name: c.positional(0, '任务 id').trim(),
};

void _configureTask(ArgParser parser) =>
    parser.addFlag('wait', negatable: false, help: '等任务结束再返回');

CtlOpCall _callTask(CtlCommandContext c) => CtlOpCall(
  pathArgs: _taskId(c),
  args: <String, Object?>{
    if (c.flag('wait')) AudiobookPackageOps.wait.name: true,
  },
);

CtlOpCall _callCancel(CtlCommandContext c) => CtlOpCall(pathArgs: _taskId(c));

String _renderPlan(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? voices = data['missingVoices'];
  final Object? rules = data['newRules'];
  final int ruleCount = rules is Map
      ? rules.values.whereType<List<Object?>>().fold(
          0,
          (int n, List<Object?> r) => n + r.length,
        )
      : 0;
  return <String>[
    '${data['title']}（${data['lines']} 句，'
        '${data['generated'] == true ? '制作的有声书，能接着改单句' : '导入的有声书'}）',
    switch (data['action']) {
      'useExisting' => '装到本机的「${data['localTitle']}」（${data['key']}）',
      'conflict' => '本机的「${data['localTitle']}」同名但正文不同：要作为新书导入加 --as-new',
      _ => '作为新书导入',
    },
    if (data['needsConfirm'] == true) '会替换它已有的有声书 / 选角（要 --replace）',
    if (data['series'] != null) '系列：${data['series']}',
    if (voices is List && voices.isNotEmpty)
      '本机缺声音：'
          '${voices.map((Object? v) => v is Map ? v['name'] : v).join('、')}',
    if (ruleCount > 0) '带了 $ruleCount 条本机没有的读法规则（要加进来用 --add-rules）',
    if (data['busy'] != null) '现在不能导入：${data['busy']}',
  ].join('\n');
}

const Map<String, String> _statuses = <String, String>{
  'running': '进行中',
  'done': '完成',
  'failed': '失败',
  'cancelled': '已取消',
};

String _renderTask(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? result = data['result'];
  return <String>[
    '${data['kind'] == 'export' ? '导出' : '导入'}'
        '${_statuses['${data['status']}'] ?? data['status']}：${data['taskId']}'
        '${data['progress'] == null ? '' : ' ${data['progress']}%'}',
    if (data['error'] != null) '${data['error']}',
    if (result is Map) ...<String>[
      if (result['path'] != null) '${result['path']}（${result['bytes']} 字节）',
      if (result['path'] == null) '「${result['title']}」${result['key']}',
    ],
  ].join('\n');
}
