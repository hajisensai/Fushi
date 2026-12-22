// 笔记编辑器「用 TTS 生成」按语言指定的声音：声音与合成语言用同一个判定（PR #5478 复审）。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_editors.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('日语文字用给日语指定的声音，不用通用声音', () async {
    final Directory tmp = Directory.systemTemp.createTempSync('srs_speech_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const MethodChannel paths = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (MethodCall call) async => tmp.path);

    final MemoryHost host = await openMemoryHost();
    final DictionaryRepository dictionaries = DictionaryRepository(host.db);
    await dictionaries.loadFromDb();
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(host.db, dictionaryRepository: dictionaries);
    wireMemoryHost(app, host);

    // 通用「不使用」= 编辑器按系统语音念；日语指定的是一份已删除的预设：选中它就报
    // 「声音不存在」，不碰任何真实引擎。
    await setMiningTtsFallbackVoice(
      host.prefs,
      const MiningTtsFallbackVoice.none(),
    );
    await setTtsLanguageVoice(
      host.prefs,
      'ja',
      const MiningTtsFallbackVoice.preset('deleted'),
    );

    final List<Object> errors = <Object>[];
    final WordAudioFailureReporter saved = WordAudioFailureReporter.instance;
    WordAudioFailureReporter.instance = WordAudioFailureReporter(
      log: (String tag, Object error, StackTrace stack) => errors.add(error),
      notify: (_) {},
    );
    addTearDown(() => WordAudioFailureReporter.instance = saved);

    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
    );
    addTearDown(container.dispose);
    final SrsPickedMedia? media = await container
        .read(srsFieldMediaSourceProvider)
        .synthesizeSpeech!('にほんご', TtsVoiceUse.word);

    expect(media, isNull);
    expect(
      (errors.single as WordAudioUnavailable).reason,
      t.models_tts_fallback_voice_missing,
    );
  });
}
