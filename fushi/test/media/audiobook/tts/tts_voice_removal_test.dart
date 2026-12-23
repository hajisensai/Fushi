import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/lookup/gal_line_tts.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_removal.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/gpt_sovits_tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../helpers/engine_storage_sandbox.dart';
import '../../../helpers/memory_pref_store.dart';
import '../../../helpers/pump_real_until.dart';

/// 删除朗读声音：确认前写清哪些地方在用、删了会怎样；删完能原样撤销（清单位置、分组、
/// 凭据、默认声音、作品表、参考音频）。

TtsVoicePreset _voice(String id, {String group = ''}) => TtsVoicePreset(
  id: id,
  providerId: EdgeTtsDescriptor.providerId,
  name: 'Voice $id',
  params: const <String, String>{
    EdgeTtsDescriptor.voiceKey: EdgeTtsDescriptor.defaultVoice,
  },
  secrets: <String, String>{'token': 'secret-$id'},
  group: group,
);

String _encoded(TtsPresetStore store) => jsonEncode(<Object?>[
  for (final TtsVoicePreset v in store.loadPresets()) v.toJson(),
]);

/// 默认声音的写库可以卡住（[activeGate]），模拟撤销途中防抖定时器到点。
class _GatedPrefs extends MemoryPrefStore {
  Completer<void>? activeGate;

  @override
  Future<void> setPref(String key, dynamic value) async {
    await super.setPref(key, value);
    if (key == TtsPresetStore.activePresetKey) await activeGate?.future;
  }
}

/// [TtsServices.of] 是单例，一个测试文件只有一份。
final _GatedPrefs _pagePrefs = _GatedPrefs();

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('引用与撤销', () {
    late Directory root;
    late MemoryPrefStore prefs;
    late TtsPresetStore store;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('fushi-voice-removal-');
      addTearDown(() => root.delete(recursive: true));
      prefs = MemoryPrefStore();
      store = TtsPresetStore(prefs);
      await store.savePresets(<TtsVoicePreset>[
        for (final String id in <String>['a', 'b', 'c', 'd'])
          _voice(id, group: id == 'b' ? 'Horimiya' : ''),
      ]);
    });

    test('没人用的声音：没有任何引用，确认框只说能撤销', () async {
      final TtsVoiceUsage usage = await findTtsVoiceUsage(prefs, <String>{
        'd',
      }, castDir: Directory(p.join(root.path, 'missing')));
      expect(usage.toJson(), <String, Object?>{
        'readAloud': false,
        'works': 0,
        'wordAudio': false,
        'sentenceAudio': false,
        'gameLines': false,
        'productions': 0,
      });
      expect(
        ttsVoiceDeleteMessage(usage),
        t.audiobook_tts_voice_delete_undo_hint,
      );
    });

    test('每一处点名都查得到：默认、作品、词语 / 例句（含按语言）、游戏、配音表', () async {
      await store.setActivePresetId('b', selected: true);
      await store.saveMediaVoices(
        TtsMediaVoices(
          books: <String, String>{'book': 'b', 'other': 'a'},
          series: <String, Map<String, String>>{
            'collection:1': <String, String>{'ja': 'b', 'zh': 'a'},
          },
        ),
      );
      await setTtsLanguageVoice(
        prefs,
        'ja',
        const MiningTtsFallbackVoice.preset('b'),
        use: TtsVoiceUse.sentence,
      );
      await prefs.setPref(
        kGalLineTtsSettingsPrefKey,
        const GalLineTtsSettings().withGameVoice('game', 'b').encode(),
      );
      void cast(String name, String voice) => File(
        p.join(root.path, name),
      ).writeAsStringSync(jsonEncode(<String, Object?>{'voice': voice}));
      cast('1.json', 'b');
      cast('2.manga-script.json', 'b');
      cast('3.series-cast.json', 'a');
      cast('1.voicing.json', 'b');
      cast('2.manga-annotate.json', 'b');

      final TtsVoiceUsage usage = await findTtsVoiceUsage(prefs, <String>{
        'b',
      }, castDir: root);
      expect(usage.toJson(), <String, Object?>{
        'readAloud': true,
        'works': 2,
        'wordAudio': false,
        'sentenceAudio': true,
        'gameLines': true,
        'productions': 2,
      });
      expect(
        ttsVoiceDeleteMessage(usage, nextVoice: 'Voice a').split('\n'),
        <String>[
          t.audiobook_tts_voice_delete_read_aloud(name: 'Voice a'),
          t.audiobook_tts_voice_delete_works(n: 2),
          t.audiobook_tts_voice_delete_sentence_audio,
          t.audiobook_tts_voice_delete_game_lines,
          t.audiobook_tts_voice_delete_productions(n: 2),
          t.audiobook_tts_voice_delete_undo_hint,
        ],
      );
      expect(
        ttsVoiceDeleteMessage(usage),
        startsWith(t.audiobook_tts_voice_delete_read_aloud_none),
      );
    });

    test('撤销：清单位置 / 分组 / 凭据、默认声音与是否手选、作品表都回到原样', () async {
      await store.setActivePresetId('b', selected: true);
      await store.saveMediaVoices(
        TtsMediaVoices(
          books: <String, String>{'book': 'b', 'other': 'a'},
          series: <String, Map<String, String>>{
            'collection:1': <String, String>{'ja': 'd'},
          },
        ),
      );
      final String presets = _encoded(store);
      final Map<String, Object?> media = store.loadMediaVoices().toJson();

      final TtsVoiceRemoval removal = await removeTtsVoices(
        store,
        <String>{'b', 'd'},
        referenceDir: root,
        flushCommitsToDisk: () async {},
      );
      expect(store.loadPresets().map((TtsVoicePreset v) => v.id), <String>[
        'a',
        'c',
      ]);
      expect(removal.activeId, 'a');
      expect(store.activeSelection, (id: 'a', selected: false));
      expect(store.loadMediaVoices().books, <String, String>{'other': 'a'});
      expect(store.loadMediaVoices().series, isEmpty);

      await removal.restore(store);
      expect(_encoded(store), presets);
      expect(store.activeSelection, (id: 'b', selected: true));
      expect(store.loadMediaVoices().toJson(), media);
    });

    test('默认声音没存过：删掉第一份后报的接替者就是朗读实际会用的下一份', () async {
      final TtsVoiceRemoval removal = await removeTtsVoices(
        store,
        <String>{'a'},
        referenceDir: root,
        flushCommitsToDisk: () async {},
      );
      expect(removal.activeId, 'b');
      expect(store.activePreset()?.id, 'b');
    });

    test('删除之后用户另选的默认声音、另给书选的声音，撤销不盖掉', () async {
      await store.setActivePresetId('b', selected: true);
      await store.saveMediaVoices(
        TtsMediaVoices(books: <String, String>{'book': 'b'}),
      );
      final TtsVoiceRemoval removal = await removeTtsVoices(
        store,
        <String>{'b'},
        referenceDir: root,
        flushCommitsToDisk: () async {},
      );
      await store.setActivePresetId('c', selected: true);
      await store.saveMediaVoices(
        TtsMediaVoices(books: <String, String>{'book': 'c'}),
      );
      await removal.restore(store);
      expect(store.loadPresets(), hasLength(4));
      expect(store.activePresetId, 'c');
      expect(store.loadMediaVoices().books, <String, String>{'book': 'c'});
    });

    test('参考音频副本：几份共用时一起删才删，撤销写回原内容', () async {
      final File audio = File(p.join(root.path, 'ref.wav'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      TtsVoicePreset clone(String id) => TtsVoicePreset(
        id: id,
        providerId: GptSovitsTtsDescriptor.providerId,
        name: id,
        params: <String, String>{
          GptSovitsTtsDescriptor.refAudioKey: audio.path,
        },
      );
      await store.savePresets(<TtsVoicePreset>[clone('x'), clone('y')]);
      await removeTtsVoices(
        store,
        <String>{'x'},
        referenceDir: root,
        flushCommitsToDisk: () async {},
      );
      expect(audio.existsSync(), isTrue);

      await store.savePresets(<TtsVoicePreset>[clone('x'), clone('y')]);
      int flushes = 0;
      final TtsVoiceRemoval removal = await removeTtsVoices(
        store,
        <String>{'x', 'y'},
        referenceDir: root,
        flushCommitsToDisk: () async {
          flushes++;
          // 落盘时声音已经从库里删掉、音频还在：断电停在哪一步都不会缺文件。
          expect(store.loadPresets(), isEmpty);
          expect(audio.existsSync(), isTrue);
        },
      );
      expect(flushes, 1);
      expect(audio.existsSync(), isFalse);
      await removal.restore(store);
      expect(audio.readAsBytesSync(), <int>[1, 2, 3]);
    });
  });

  group('朗读声音页', () {
    useEngineStorageSandbox();

    testWidgets('删除被引用的声音：确认框写后果，删完点「撤销」列表恢复', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(480, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final TtsServices services = TtsServices.of(_pagePrefs);
      final TtsPresetStore store = services.store;
      await store.savePresets(<TtsVoicePreset>[_voice('a'), _voice('b')]);
      await store.setActivePresetId('b', selected: true);
      await tester.runAsync(() async {
        final Directory cast = await enginePaths.areaDirectory(
          EngineStorageArea.ttsCast,
        );
        await cast.create(recursive: true);
        await File(p.join(cast.path, 'x.json')).writeAsString('{"voice":"b"}');
      });
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(home: TtsVoiceSettingsPage(services: services)),
        ),
      );

      // 删除途中有真实文件 IO 与 isolate：交替放真实时间与推帧，直到界面到位。
      Future<void> until(Finder finder) async {
        await pumpRealUntil(
          tester,
          () => finder.evaluate().isNotEmpty,
          what: '$finder',
          pumpStep: const Duration(milliseconds: 50),
        );
        expect(finder, findsOne);
        await tester.pump(const Duration(milliseconds: 600));
      }

      Finder key(String value) => find.byKey(ValueKey<String>(value));
      await until(key('tts-voice-delete-b'));
      await tester.tap(key('tts-voice-delete-b'));
      await until(
        find.textContaining(
          t.audiobook_tts_voice_delete_read_aloud(name: 'Voice a'),
        ),
      );
      expect(
        find.textContaining(t.audiobook_tts_voice_delete_productions(n: 1)),
        findsOne,
      );
      expect(store.loadPresets(), hasLength(2), reason: '还没确认，什么都不删');

      await tester.tap(find.text(t.audiobook_tts_voice_delete).last);
      await until(find.text(t.audiobook_tts_voice_deleted_count(n: 1)));
      expect(key('tts-voice-b'), findsNothing);
      expect(store.activePresetId, 'a');

      await tester.tap(find.text(t.undo));
      await until(key('tts-voice-b'));
      expect(store.activeSelection, (id: 'b', selected: true));

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('改着别的声音时撤销：编辑在撤销途中落盘，放回来的声音不丢', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final TtsServices services = TtsServices.of(_pagePrefs);
      final TtsPresetStore store = services.store;
      await store.savePresets(<TtsVoicePreset>[_voice('a'), _voice('b')]);
      await store.setActivePresetId('b', selected: true);
      late TtsVoiceRemoval removal;
      await tester.runAsync(() async {
        removal = await services.removeVoices(<String>{'b'});
      });
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(home: TtsVoiceSettingsPage(services: services)),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey<String>('tts-voice-name')),
          matching: find.byType(EditableText),
        ),
        'Renamed',
      );

      _pagePrefs.activeGate = Completer<void>();
      final Future<void> undo = removal.restore(store);
      // 清单已经写回，默认声音还没写完：防抖在这里到点。
      await tester.pump(const Duration(seconds: 1));
      _pagePrefs.activeGate!.complete();
      _pagePrefs.activeGate = null;
      await undo;
      await tester.pump(const Duration(seconds: 1));

      expect(
        store.loadPresets().map((TtsVoicePreset v) => '${v.id}:${v.name}'),
        <String>['a:Renamed', 'b:Voice b'],
      );
      expect(store.loadPresets().last.secrets, <String, String>{
        'token': 'secret-b',
      });
      expect(
        find.byKey(const ValueKey<String>('tts-voice-b')),
        findsOne,
        reason: '列表也跟上',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
