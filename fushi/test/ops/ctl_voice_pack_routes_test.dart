import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/ops/ctl_voice_pack_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;

/// 声音包的操作：'tts.voice-pack.list' / 'tts.voice-pack.add' /
/// 'tts.voice-pack.update' / 'tts.voice-pack.delete'，读写真实的清单文件。
void main() {
  late Directory tmp;
  late IrodoriVoicePackStore store;
  late OpInvoker invoker;
  late bool supported;
  late bool readonly;

  String audio(String name) =>
      (File(p.join(tmp.path, name))..writeAsStringSync('x')).path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('voice_pack_ops');
    store = IrodoriVoicePackStore(File(p.join(tmp.path, 'packs.json')));
    supported = true;
    readonly = false;
    invoker = OpInvoker(
      OpCatalog.build(<CtlRoute>[
        for (final FushiOp op in buildVoicePackOpsFor(
          gates: OpGates.fake(readonly: () => readonly),
          store: () => store,
          supported: () => supported,
        ))
          op.route,
      ], const <OpDescription>[]),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<OpInvocation> invoke(String id, Map<String, Object?> args) =>
      invoker.invoke(id, args, caller: OpCaller.model, captureUndo: true);

  Future<OpUndoStatus> undo(OpInvocation done) async =>
      (await invoker.catalog[done.op.id]!.undo!.revert(
        done.undo!.storagePayload,
      )).status;

  Matcher failure(int status) => throwsA(
    isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
  );

  Future<OpInvocation> add() => invoke('tts.voice-pack.add', <String, Object?>{
    'character': '小鞠',
    'groups': <String, Object?>{
      '说出口': <String>[audio('a.wav'), audio('b.flac')],
      '内心': <String>[audio('c.mp3')],
    },
    'seed': 7,
  });

  test('添加后立刻成为可选的声音；撤销移除', () async {
    final OpInvocation done = await add();
    final IrodoriVoicePack pack = store.load().single;
    expect(pack.character, '小鞠');
    expect(pack.groups.first.name, '说出口');
    expect(pack.groups.first.files, hasLength(2));
    expect(pack.sampling.seed, 7);
    expect(pack.sampling.steps, kIrodoriDefaultSteps);
    expect(
      ttsProductionPresetsFrom(
        presets: const <TtsVoicePreset>[],
        packs: store.load(),
      ).map((TtsVoicePreset v) => v.id),
      <String>['pack:${pack.id}/说出口', 'pack:${pack.id}/内心'],
    );
    expect(await undo(done), OpUndoStatus.done);
    expect(store.load(), isEmpty);
  });

  test('修改只动给出的项；撤销放回，之后又改过就不覆盖', () async {
    await add();
    final String id = store.load().single.id;
    final OpInvocation first = await invoke('tts.voice-pack.update', {
      'id': id,
      'character': '新名',
    });
    expect(store.byId(id)!.character, '新名');
    expect(store.byId(id)!.groups, hasLength(2));
    expect(store.byId(id)!.sampling.seed, 7);
    expect(await undo(first), OpUndoStatus.done);
    expect(store.byId(id)!.character, '小鞠');

    final OpInvocation second = await invoke('tts.voice-pack.update', {
      'id': id,
      'steps': 20,
    });
    store.upsert(store.byId(id)!.copyWith(character: '用户改的'));
    expect(await undo(second), OpUndoStatus.superseded);
    expect(store.byId(id)!.character, '用户改的');
  });

  test('移除只动清单、不删音频；撤销放回', () async {
    await add();
    final IrodoriVoicePack pack = store.load().single;
    final OpInvocation done = await invoke('tts.voice-pack.delete', {
      'id': pack.id,
    });
    expect(store.load(), isEmpty);
    expect(File(pack.groups.first.files.first).existsSync(), isTrue);
    expect(await undo(done), OpUndoStatus.done);
    expect(store.byId(pack.id)!.toJson(), pack.toJson());
  });

  test('参考音频不存在 / 不是音频 / 空组 / 相对路径 → 400，不写清单', () async {
    for (final Object groups in <Object>[
      <String, Object?>{},
      <String, Object?>{'a': <String>[]},
      <String, Object?>{'a': 'x.wav'},
      <String, Object?>{
        'a': <String>[p.join(tmp.path, 'none.wav')],
      },
      <String, Object?>{
        'a': <String>[audio('note.txt')],
      },
      <String, Object?>{
        'a': <String>['rel.wav'],
      },
    ]) {
      await expectLater(
        invoke('tts.voice-pack.add', <String, Object?>{
          'character': 'x',
          'groups': groups,
        }),
        failure(400),
        reason: '$groups',
      );
    }
    expect(store.load(), isEmpty);
  });

  test('adapter 只收 safetensors；能清掉', () async {
    await add();
    final String id = store.load().single.id;
    final Directory lora = Directory(p.join(tmp.path, 'lora'))..createSync();
    File(p.join(lora.path, 'adapter_model.bin')).writeAsStringSync('x');
    Future<OpInvocation> set() =>
        invoke('tts.voice-pack.update', {'id': id, 'adapter': lora.path});
    await expectLater(set(), failure(400));
    File(p.join(lora.path, 'adapter_model.safetensors')).writeAsStringSync('x');
    await set();
    expect(store.byId(id)!.adapterDir, lora.path);
    await invoke('tts.voice-pack.update', {'id': id, 'clearAdapter': true});
    expect(store.byId(id)!.adapterDir, isNull);
  });

  test('模型给的网络共享路径直接拒', () async {
    await expectLater(
      invoke('tts.voice-pack.add', <String, Object?>{
        'character': 'x',
        'groups': <String, Object?>{
          'a': <String>[r'\\host\share\a.wav'],
        },
      }),
      failure(422),
    );
  });

  test('没有这个声音包 404；非桌面端与只读状态拒绝', () async {
    await expectLater(
      invoke('tts.voice-pack.delete', <String, Object?>{'id': 'nope'}),
      failure(404),
    );
    readonly = true;
    await expectLater(add(), failure(422));
    readonly = false;
    supported = false;
    await expectLater(
      invoke('tts.voice-pack.list', const <String, Object?>{}),
      failure(422),
    );
  });
}
