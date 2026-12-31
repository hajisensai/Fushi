/// 声音包（一个角色的参考音频组 + 可选 LoRA + 采样参数）的操作声明。实现在 app
/// `fushi/lib/src/ops/ctl_voice_pack_routes.dart`（与「声音包」页同一份清单），CLI 命令在
/// `commands/voice_pack_commands.dart`。
///
/// 声音包只登记本机路径，不复制也不删除音频与 adapter，所以增 / 改 / 删都只动清单、
/// 都能撤销（[OpRisk.write]）。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class VoicePackOps {
  static const String root = '/api/admin/tts/voice-packs';

  static const OpParam id = OpParam.entityRef(
    'id',
    description: 'Voice pack id from tts.voice-pack.list.',
    required: true,
    inPath: true,
  );

  static const String _characterText = 'Character name shown in voice lists.';

  static const OpParam character = OpParam.string(
    'character',
    description: _characterText,
    required: true,
  );

  static const OpParam newCharacter = OpParam.string(
    'character',
    description: _characterText,
  );

  static const String _groupsText =
      'Reference audio: object of group name -> list of absolute audio file '
      'paths in the order given to the model (several short clean clips, about '
      '30 seconds in total). The first group is the default.';

  static const OpParam groups = OpParam.readPath(
    'groups',
    description: _groupsText,
    required: true,
    type: OpParamType.object,
  );

  static const OpParam newGroups = OpParam.readPath(
    'groups',
    description: '$_groupsText Replaces all existing groups.',
    type: OpParamType.object,
  );

  static const OpParam adapter = OpParam.readPath(
    'adapter',
    description:
        'Absolute path of an Irodori v4-Large LoRA adapter folder (contains '
        'adapter_model.safetensors). Omit to use the base model with the '
        'reference audio only.',
  );

  static const OpParam clearAdapter = OpParam.boolean(
    'clearAdapter',
    description: 'Stop using a LoRA adapter.',
  );

  static const OpParam steps = OpParam.integer(
    'steps',
    description: 'Sampling steps (default 40).',
    min: 1,
  );

  static const OpParam cfgText = OpParam.number(
    'cfgText',
    description: 'Text guidance (default 3.0).',
  );

  static const OpParam cfgSpeaker = OpParam.number(
    'cfgSpeaker',
    description: 'Speaker guidance (default 5.0).',
  );

  static const OpParam seed = OpParam.integer(
    'seed',
    description: 'Default random seed (default 0).',
    min: 0,
  );

  static const OpSpec list = OpSpec(
    id: 'tts.voice-pack.list',
    method: 'GET',
    pattern: root,
    summary:
        'List voice packs: character, reference audio groups, LoRA adapter, '
        'sampling, the voice ids they add to the audiobook / manga voice lists '
        'and any missing files.',
  );

  static const OpSpec add = OpSpec(
    id: 'tts.voice-pack.add',
    method: 'POST',
    pattern: root,
    summary:
        'Add a voice pack from local reference audio (optionally with a LoRA '
        'adapter). Each group becomes a voice for audiobook and manga renders. '
        'Files are referenced in place, not copied: they must stay where they '
        'are. Undo removes the pack.',
    risk: OpRisk.write,
    params: <OpParam>[
      character,
      groups,
      adapter,
      steps,
      cfgText,
      cfgSpeaker,
      seed,
    ],
  );

  static const OpSpec update = OpSpec(
    id: 'tts.voice-pack.update',
    method: 'PUT',
    pattern: '$root/:id',
    summary:
        'Change a voice pack; only the given fields change. Undo restores the '
        'previous version.',
    risk: OpRisk.write,
    params: <OpParam>[
      id,
      newCharacter,
      newGroups,
      adapter,
      clearAdapter,
      steps,
      cfgText,
      cfgSpeaker,
      seed,
    ],
  );

  static const OpSpec delete = OpSpec(
    id: 'tts.voice-pack.delete',
    method: 'DELETE',
    pattern: '$root/:id',
    summary:
        'Remove a voice pack from the list. Its audio and adapter files are '
        'not deleted. Undo puts it back.',
    risk: OpRisk.write,
    params: <OpParam>[id],
  );
}
