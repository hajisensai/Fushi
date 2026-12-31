import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/voice_pack_ops.dart';

/// `fushi_cli voice-pack …`：声音包（app 侧见
/// `fushi/lib/src/ops/ctl_voice_pack_routes.dart`）。
const List<CtlCommandGroup> voicePackCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'voice-pack',
    summary: '声音包（用参考音频 / LoRA 做角色声音，有声书与有声漫画用）：列出 / 添加 / 修改 / 移除',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出声音包：参考音频组、声音 id、缺哪些文件',
        op: VoicePackOps.list,
        call: _callList,
      ),
      CtlCommandSpec(
        name: 'add',
        summary: '添加声音包（只登记路径、不复制文件）',
        usage: '<角色名> --group <组名>=<音频文件>',
        configure: _configureFields,
        op: VoicePackOps.add,
        call: _callAdd,
      ),
      CtlCommandSpec(
        name: 'edit',
        summary: '修改声音包，只改给出的项',
        usage: '<id> [选项]',
        configure: _configureEdit,
        op: VoicePackOps.update,
        call: _callEdit,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '从清单里移除声音包，不删音频文件',
        usage: '<id>',
        op: VoicePackOps.delete,
        call: _callRemove,
      ),
    ],
  ),
];

CtlOpCall _callList(CtlCommandContext c) => const CtlOpCall();

void _configureFields(ArgParser parser) => parser
  ..addMultiOption(
    'group',
    splitCommas: false,
    help: '参考音频 <组名>=<文件>；同一组多个文件就重复写，第一组是默认组',
  )
  ..addOption('adapter', help: 'LoRA adapter 目录（含 adapter_model.safetensors）')
  ..addOption('steps', help: '采样步数（缺省 40）')
  ..addOption('cfg-text', help: '文本引导（缺省 3.0）')
  ..addOption('cfg-speaker', help: '说话人引导（缺省 5.0）')
  ..addOption('seed', help: '随机种子（缺省 0）');

void _configureEdit(ArgParser parser) {
  _configureFields(parser);
  parser
    ..addOption('character', help: '新的角色名')
    ..addFlag('no-adapter', negatable: false, help: '不再使用 LoRA');
}

Map<String, List<String>> _groups(List<String> raw) {
  final Map<String, List<String>> groups = <String, List<String>>{};
  for (final String item in raw) {
    final int eq = item.indexOf('=');
    final String name = eq < 0 ? '' : item.substring(0, eq).trim();
    final String file = eq < 0 ? '' : item.substring(eq + 1).trim();
    if (name.isEmpty || file.isEmpty) {
      throw CtlUsageError('--group 要写成 <组名>=<音频文件>，收到「$item」');
    }
    (groups[name] ??= <String>[]).add(ctlAbsolutePath(file));
  }
  return groups;
}

num? _number(CtlCommandContext c, String name, {bool integer = false}) {
  final String? raw = c.option(name);
  if (raw == null) return null;
  final num? value = integer ? int.tryParse(raw) : double.tryParse(raw);
  if (value == null || !value.isFinite || value < 0) {
    throw CtlUsageError('--$name 要是非负${integer ? '整数' : '数字'}，收到「$raw」');
  }
  return value;
}

Map<String, Object?> _fields(CtlCommandContext c) {
  final Map<String, List<String>> groups = _groups(c.multiOption('group'));
  final String? adapter = c.option('adapter');
  return <String, Object?>{
    if (groups.isNotEmpty) VoicePackOps.groups.name: groups,
    if (adapter != null) VoicePackOps.adapter.name: ctlAbsolutePath(adapter),
    VoicePackOps.steps.name: ?_number(c, 'steps', integer: true),
    VoicePackOps.cfgText.name: ?_number(c, 'cfg-text'),
    VoicePackOps.cfgSpeaker.name: ?_number(c, 'cfg-speaker'),
    VoicePackOps.seed.name: ?_number(c, 'seed', integer: true),
  };
}

CtlOpCall _callAdd(CtlCommandContext c) {
  final Map<String, Object?> fields = _fields(c);
  if (!fields.containsKey(VoicePackOps.groups.name)) {
    throw CtlUsageError('至少要给一个 --group <组名>=<音频文件>');
  }
  return CtlOpCall(
    args: <String, Object?>{
      VoicePackOps.character.name: c.positional(0, '角色名').trim(),
      ...fields,
    },
  );
}

Map<String, String> _id(CtlCommandContext c) => <String, String>{
  VoicePackOps.id.name: c.positional(0, 'id').trim(),
};

CtlOpCall _callEdit(CtlCommandContext c) {
  final Map<String, Object?> args = <String, Object?>{
    VoicePackOps.newCharacter.name: ?c.option('character'),
    ..._fields(c),
    if (c.flag('no-adapter')) VoicePackOps.clearAdapter.name: true,
  };
  if (args.isEmpty) throw CtlUsageError('没有给要修改的项');
  return CtlOpCall(pathArgs: _id(c), args: args);
}

CtlOpCall _callRemove(CtlCommandContext c) => CtlOpCall(pathArgs: _id(c));
