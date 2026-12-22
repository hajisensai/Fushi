import 'dart:async';
import 'dart:convert';

import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:test/test.dart';

import 'tts_test_helpers.dart';

void main() {
  group('TtsPresetStore 落盘', () {
    TtsVoicePreset voice(String id, [String name = '']) =>
        TtsVoicePreset(id: id, providerId: 'edge', name: name);

    test('updatePresets 只换点名的几份：别处新加的留着，已删的不加回来', () async {
      final TtsPresetStore store = TtsPresetStore(MemoryPrefStore());
      await store.savePresets(<TtsVoicePreset>[voice('a'), voice('b')]);
      await store.updatePresets(<TtsVoicePreset>[
        voice('b', 'renamed'),
        voice('gone', 'x'),
      ]);
      expect(
        store.loadPresets().map((TtsVoicePreset p) => '${p.id}:${p.name}'),
        <String>['a:', 'b:renamed'],
      );
    });

    test('同一份偏好的另一个实例写了，这边的 changes 也听得到', () async {
      final MemoryPrefStore prefs = MemoryPrefStore();
      int heard = 0;
      final StreamSubscription<void> sub = TtsPresetStore(
        prefs,
      ).changes.listen((_) => heard++);
      addTearDown(sub.cancel);
      await TtsPresetStore(prefs).savePresets(<TtsVoicePreset>[voice('a')]);
      await TtsPresetStore(prefs).setActivePresetId('a', selected: true);
      await TtsPresetStore(MemoryPrefStore()).savePresets(<TtsVoicePreset>[]);
      await pumpEventQueue();
      expect(heard, 2);
    });
  });

  group('TtsVoicePreset json', () {
    test('round trip keeps params, secrets, revision', () {
      const TtsVoicePreset preset = TtsVoicePreset(
        id: 'p1',
        providerId: 'gpt_sovits',
        name: '声音 A',
        params: <String, String>{'endpoint': 'http://127.0.0.1:9880'},
        secrets: <String, String>{'api_key': 'sk-秘密', 'empty': ''},
        revision: 3,
      );
      final Map<String, Object?> json = preset.toJson();
      final Map<String, Object?> secretsB64 =
          json['secretsB64']! as Map<String, Object?>;
      expect(secretsB64.keys, <String>['api_key']);
      expect(secretsB64['api_key'], base64Encode(utf8.encode('sk-秘密')));
      expect(jsonEncode(json), isNot(contains('sk-')));

      final TtsVoicePreset back = TtsVoicePreset.fromJson(
        jsonDecode(jsonEncode(json)),
      )!;
      expect(back.id, 'p1');
      expect(back.providerId, 'gpt_sovits');
      expect(back.name, '声音 A');
      expect(back.params, preset.params);
      expect(back.secrets, <String, String>{'api_key': 'sk-秘密'});
      expect(back.revision, 3);
    });

    test('speaksLike ignores the name and the group, nothing else', () {
      const TtsVoicePreset preset = TtsVoicePreset(
        id: 'p1',
        providerId: 'edge',
        name: 'Yuki',
        params: <String, String>{'voice': 'a'},
        secrets: <String, String>{'api_key': 'k'},
      );
      expect(
        preset.speaksLike(preset.copyWith(name: 'Yuki 2', group: 'Horimiya')),
        isTrue,
      );
      for (final TtsVoicePreset other in <TtsVoicePreset>[
        preset.copyWith(params: <String, String>{'voice': 'b'}),
        preset.copyWith(secrets: <String, String>{'api_key': 'k2'}),
        preset.copyWith(revision: 1),
        const TtsVoicePreset(
          id: 'p1',
          providerId: 'other',
          name: 'Yuki',
          params: <String, String>{'voice': 'a'},
          secrets: <String, String>{'api_key': 'k'},
        ),
      ]) {
        expect(preset.speaksLike(other), isFalse);
      }
    });

    test('param prefers secrets, then params, then fallback', () {
      const TtsVoicePreset preset = TtsVoicePreset(
        id: 'p',
        providerId: 'x',
        name: '',
        params: <String, String>{'a': 'param', 'b': 'pb'},
        secrets: <String, String>{'a': 'secret'},
      );
      expect(preset.param('a'), 'secret');
      expect(preset.param('b'), 'pb');
      expect(preset.param('c', fallback: 'fb'), 'fb');
      expect(preset.param('c'), '');
    });

    test('fromJson rejects missing id/provider and drops bad base64', () {
      expect(TtsVoicePreset.fromJson('nope'), isNull);
      expect(
        TtsVoicePreset.fromJson(<String, Object?>{'provider': 'x'}),
        isNull,
      );
      expect(
        TtsVoicePreset.fromJson(<String, Object?>{'id': '', 'provider': 'x'}),
        isNull,
      );
      final TtsVoicePreset p = TtsVoicePreset.fromJson(<String, Object?>{
        'id': 'i',
        'provider': 'x',
        'params': <String, Object?>{'ok': 'v', 'bad': 1},
        'secretsB64': <String, Object?>{'k': '%%%not-base64'},
        'revision': 'x',
      })!;
      expect(p.name, '');
      expect(p.params, <String, String>{'ok': 'v'});
      expect(p.secrets, isEmpty);
      expect(p.revision, 0);
    });

    test('copyWith', () {
      const TtsVoicePreset p = TtsVoicePreset(
        id: 'i',
        providerId: 'x',
        name: 'n',
      );
      final TtsVoicePreset q = p.copyWith(revision: 2, name: 'm');
      expect(q.id, 'i');
      expect(q.revision, 2);
      expect(q.name, 'm');
    });
  });

  group('TtsPresetStore', () {
    late MemoryPrefStore prefs;
    late TtsPresetStore store;

    setUp(() {
      prefs = MemoryPrefStore();
      store = TtsPresetStore(prefs);
    });

    test('empty / corrupt storage yields no presets', () {
      expect(store.loadPresets(), isEmpty);
      expect(store.activePreset(), isNull);
      prefs.values[TtsPresetStore.presetsKey] = '{broken';
      expect(store.loadPresets(), isEmpty);
      prefs.values[TtsPresetStore.presetsKey] = '{"a":1}';
      expect(store.loadPresets(), isEmpty);
    });

    test('save/load round trip, secrets stored as base64 only', () async {
      await store.savePresets(const <TtsVoicePreset>[
        TtsVoicePreset(
          id: 'a',
          providerId: 'edge',
          name: 'A',
          secrets: <String, String>{'api_key': 'topsecret'},
        ),
        TtsVoicePreset(id: 'b', providerId: 'azure', name: 'B'),
      ]);
      final String raw = prefs.values[TtsPresetStore.presetsKey] as String;
      expect(raw, isNot(contains('topsecret')));
      final List<TtsVoicePreset> loaded = store.loadPresets();
      expect(loaded.map((TtsVoicePreset p) => p.id), <String>['a', 'b']);
      expect(loaded.first.secrets['api_key'], 'topsecret');
    });

    test('invalid items are skipped', () {
      prefs.values[TtsPresetStore.presetsKey] = jsonEncode(<Object?>[
        <String, Object?>{'id': 'ok', 'provider': 'edge'},
        <String, Object?>{'id': 'noprovider'},
        42,
      ]);
      expect(store.loadPresets().map((TtsVoicePreset p) => p.id), <String>[
        'ok',
      ]);
    });

    test('activePreset falls back to first when unset or deleted', () async {
      await store.savePresets(const <TtsVoicePreset>[
        TtsVoicePreset(id: 'a', providerId: 'edge', name: 'A'),
        TtsVoicePreset(id: 'b', providerId: 'edge', name: 'B'),
      ]);
      expect(store.activePresetId, isNull);
      expect(store.activePreset()!.id, 'a');
      await store.setActivePresetId('b', selected: true);
      expect(store.activePresetId, 'b');
      expect(store.hasSelectedVoice, isTrue);
      expect(store.activePreset()!.id, 'b');
      await store.setActivePresetId('gone', selected: true);
      expect(store.activePreset()!.id, 'a');
      await store.setActivePresetId(null, selected: false);
      expect(store.activePresetId, isNull);
      expect(store.hasSelectedVoice, isFalse);

      // activeSelection + restoreActiveSelection 完整保留「是否手选」标记（BUG-6323）。
      await store.setFallbackPresetId('a');
      final TtsVoiceSelection fallback = store.activeSelection;
      expect(fallback, (id: 'a', selected: false));
      await store.setActivePresetId('b', selected: true);
      expect(store.activeSelection, (id: 'b', selected: true));
      await store.restoreActiveSelection(fallback);
      expect(store.activePresetId, 'a');
      expect(store.hasSelectedVoice, isFalse);
    });

    test('speed defaults to 1.0 and rejects non-positive', () async {
      expect(store.speed, 1.0);
      await store.setSpeed(1.5);
      expect(store.speed, 1.5);
      prefs.values[TtsPresetStore.speedKey] = 0;
      expect(store.speed, 1.0);
      prefs.values[TtsPresetStore.speedKey] = 'fast';
      expect(store.speed, 1.0);
    });
  });

  group('tts_types', () {
    test('TtsAudioFormat.parse', () {
      expect(TtsAudioFormat.parse('wav'), TtsAudioFormat.wav);
      expect(TtsAudioFormat.parse('mp3'), TtsAudioFormat.mp3);
      expect(TtsAudioFormat.parse('ogg'), isNull);
      expect(TtsAudioFormat.parse(null), isNull);
    });

    test('TtsBoundary json round trip and rejection', () {
      const TtsBoundary b = TtsBoundary(
        textOffset: 1,
        textLength: 2,
        offsetMs: 3,
        durationMs: 4,
      );
      final TtsBoundary back = TtsBoundary.fromJson(b.toJson())!;
      expect(
        <int>[back.textOffset, back.textLength, back.offsetMs, back.durationMs],
        <int>[1, 2, 3, 4],
      );
      expect(TtsBoundary.fromJson(<String, Object?>{'o': 1}), isNull);
      expect(TtsBoundary.fromJson(null), isNull);
    });

    test('TtsCancelToken listeners', () {
      final TtsCancelToken token = TtsCancelToken();
      int a = 0, b = 0;
      final void Function() unregisterA = token.onCancel(() => a++);
      token.onCancel(() => b++);
      unregisterA();
      expect(token.throwIfCancelled, returnsNormally);
      token.cancel();
      token.cancel();
      expect(a, 0);
      expect(b, 1);
      expect(
        token.throwIfCancelled,
        throwsA(
          isA<TtsFailure>().having(
            (TtsFailure f) => f.code,
            'code',
            TtsFailureCode.cancelled,
          ),
        ),
      );
      int c = 0;
      token.onCancel(() => c++);
      expect(c, 1);
    });

    test('TtsFailure.toString', () {
      expect(
        const TtsFailure(TtsFailureCode.network).toString(),
        'TtsFailure(network)',
      );
      expect(
        const TtsFailure(TtsFailureCode.serverError, 'HTTP 500').toString(),
        'TtsFailure(serverError: HTTP 500)',
      );
    });
  });
}
