import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart'
    show kIrodoriVoiceAudioExtensions;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 声音包的操作实现（声明见 [VoicePackOps]）：与「声音包」页读写同一份清单
/// （[irodoriVoicePackStoreFor]）。清单只记路径，增 / 改 / 删都能撤销。
List<FushiOp> buildVoicePackOps(OpContext context) => buildVoicePackOpsFor(
  gates: context.gates,
  store: () => irodoriVoicePackStoreFor(context.appModel),
  supported: () => irodoriVoicePacksSupported,
);

/// 依赖可注入的本体（测试换成临时清单）。
List<FushiOp> buildVoicePackOpsFor({
  required OpGates gates,
  required IrodoriVoicePackStore Function() store,
  required bool Function() supported,
}) {
  final _VoicePackCtl ctl = _VoicePackCtl(store);
  final OpGate module = gates.anyModule(const <ModuleId>[
    ModuleId.books,
    ModuleId.manga,
  ], '书架与漫画模块都已在设置里关闭');
  OpAvailability available() {
    final OpAvailability now = module();
    if (!now.isAvailable || supported()) return now;
    return const OpAvailability.unavailable(
      'platform_unsupported',
      'voice packs need the desktop app',
      '声音包只在桌面端可用',
    );
  }

  return <FushiOp>[
    VoicePackOps.list.bind(availability: available, handler: ctl.list),
    VoicePackOps.add.bind(
      availability: available,
      availabilityFor: gates.writes,
      handler: ctl.add,
      undo: ctl.undo,
    ),
    VoicePackOps.update.bind(
      availability: available,
      availabilityFor: gates.writes,
      handler: ctl.update,
      undo: ctl.undo,
    ),
    VoicePackOps.delete.bind(
      availability: available,
      availabilityFor: gates.writes,
      handler: ctl.delete,
      undo: ctl.undo,
    ),
  ];
}

class _VoicePackCtl {
  _VoicePackCtl(this._store);

  final IrodoriVoicePackStore Function() _store;

  Map<String, Object?> _json(IrodoriVoicePack pack) => <String, Object?>{
    ...pack.toJson(),
    'voices': <String>[
      for (final IrodoriPackVoiceId id in pack.voiceIds) id.wire,
    ],
    'missingFiles': pack.missingFiles(),
  };

  Future<Object?> list(OpArgs args) async => <String, Object?>{
    'packs': <Object?>[
      for (final IrodoriVoicePack pack in _store().load()) _json(pack),
    ],
  };

  Future<Object?> add(OpArgs args) async => _saved(
    IrodoriVoicePack(
      id: IrodoriVoicePackStore.newId(),
      character: args.requiredText(VoicePackOps.character),
      groups: _groups(args, VoicePackOps.groups)!,
      adapterDir: _adapter(args),
      sampling: _sampling(args, const IrodoriSampling()),
    ),
  );

  Future<Object?> update(OpArgs args) async {
    final IrodoriVoicePack old = _require(args);
    final bool clear = args.boolean(VoicePackOps.clearAdapter) ?? false;
    final String? adapter = _adapter(args);
    if (clear && adapter != null) {
      throw const CtlFailure.badRequest('adapter 与 clearAdapter 不能同时给');
    }
    return _saved(
      old.copyWith(
        character: args.text(VoicePackOps.newCharacter),
        groups: _groups(args, VoicePackOps.newGroups),
        adapterDir: adapter,
        clearAdapter: clear,
        sampling: _sampling(args, old.sampling),
      ),
    );
  }

  Future<Object?> delete(OpArgs args) async {
    final IrodoriVoicePack pack = _require(args);
    _store().remove(pack.id);
    return <String, Object?>{'removed': pack.id};
  }

  Map<String, Object?> _saved(IrodoriVoicePack pack) => <String, Object?>{
    'pack': _json(_store().upsert(pack)),
  };

  IrodoriVoicePack _require(OpArgs args) {
    final String id = args.requiredText(VoicePackOps.id);
    return _store().byId(id) ?? (throw CtlFailure.notFound('没有声音包「$id」'));
  }

  /// 三个写操作共用：记前后两份（没有 = null），撤销时清单里还是「后」那份才放回「前」。
  late final OpUndo undo = opCustomUndo(
    ownedFields: const <String>{'pack'},
    capture: (CtlCall call) async => <String, Object?>{
      'old': _stored(call.params[VoicePackOps.id.name]),
    },
    payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) {
      final Object? pack = result is Map ? result['pack'] : null;
      final Object? id = pack is Map
          ? pack['id']
          : call.params[VoicePackOps.id.name];
      return <String, Object?>{
        'id': id,
        'old': before['old'],
        'new': _stored(id as String?),
      };
    },
    describe: (Map<String, Object?> payload) {
      final Object? pack = payload['new'] ?? payload['old'];
      return 'voice pack ${pack is Map ? pack['character'] : payload['id']}';
    },
    restore: ConditionalRestore((
      Map<String, Object?> payload,
      Set<String> fields,
    ) async {
      final Object? id = payload['id'];
      if (id is! String ||
          jsonEncode(_stored(id)) != jsonEncode(payload['new'])) {
        return const OpUndoOutcome.superseded();
      }
      final IrodoriVoicePack? old = IrodoriVoicePack.fromJson(payload['old']);
      if (old == null) {
        _store().remove(id);
      } else {
        _store().upsert(old);
      }
      return const OpUndoOutcome.done();
    }),
  );

  Map<String, Object?>? _stored(String? id) =>
      id == null ? null : _store().byId(id)?.toJson();

  /// 参考音频组：每个文件都要在、扩展名是模型认的（与页面的文件选择器同一份清单）。
  List<IrodoriRefGroup>? _groups(OpArgs args, OpParam param) {
    final Map<String, Object?>? raw = args.object(param);
    if (raw == null) return null;
    final List<IrodoriRefGroup> groups = <IrodoriRefGroup>[];
    for (final MapEntry<String, Object?> e in raw.entries) {
      final String name = e.key.trim();
      final Object? files = e.value;
      if (name.isEmpty ||
          files is! List ||
          files.isEmpty ||
          files.any((Object? f) => f is! String)) {
        throw const CtlFailure.badRequest(
          'groups 要写成 {"组名": ["音频文件绝对路径", …]}，每组至少一个文件',
        );
      }
      if (groups.any((IrodoriRefGroup g) => g.name == name)) {
        throw CtlFailure.badRequest('参考音频组「$name」重复');
      }
      for (final String file in files.cast<String>()) {
        _checkPath(args, file);
        final String ext = p.extension(file).replaceFirst('.', '');
        if (!kIrodoriVoiceAudioExtensions.contains(ext.toLowerCase())) {
          throw CtlFailure.badRequest(
            '参考音频只收 ${kIrodoriVoiceAudioExtensions.join(' / ')}：$file',
          );
        }
        if (!File(file).existsSync()) {
          throw CtlFailure.badRequest('找不到参考音频：$file');
        }
      }
      groups.add(IrodoriRefGroup(name: name, files: files.cast<String>()));
    }
    if (groups.isEmpty) throw const CtlFailure.badRequest('至少要有一组参考音频');
    return groups;
  }

  /// adapter 目录。只收 safetensors：`adapter_model.bin` 是 pickle，加载时能执行代码，
  /// 那种只能由用户在页面上自己选。
  String? _adapter(OpArgs args) {
    final String? dir = args.text(VoicePackOps.adapter);
    if (dir == null) return null;
    _checkPath(args, dir);
    if (!File(p.join(dir, 'adapter_model.safetensors')).existsSync()) {
      throw CtlFailure.badRequest('目录里没有 adapter_model.safetensors：$dir');
    }
    return dir;
  }

  void _checkPath(OpArgs args, String path) {
    if (args.fromModel) {
      final CtlFailure? refused = networkShareNotForModel(path);
      if (refused != null) throw refused;
    }
    if (!p.isAbsolute(path)) throw CtlFailure.badRequest('要给绝对路径：$path');
  }

  IrodoriSampling _sampling(OpArgs args, IrodoriSampling base) {
    double guidance(OpParam param, double fallback) {
      final double value = args.number(param)?.toDouble() ?? fallback;
      if (!value.isFinite || value < 0) {
        throw CtlFailure.badRequest('${param.name} 不能是负数');
      }
      return value;
    }

    return IrodoriSampling(
      steps: args.integer(VoicePackOps.steps) ?? base.steps,
      cfgText: guidance(VoicePackOps.cfgText, base.cfgText),
      cfgSpeaker: guidance(VoicePackOps.cfgSpeaker, base.cfgSpeaker),
      seed: args.integer(VoicePackOps.seed) ?? base.seed,
    );
  }
}
