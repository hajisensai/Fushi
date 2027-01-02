import 'dart:convert';
import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:path/path.dart' as p;

import '../helpers/engine_storage_sandbox.dart';
import '../helpers/fake_ai_text_completer.dart';
import '../helpers/fake_video_subtitle.dart';
import '../helpers/setting_map_leak.dart';

void main() {
  // 字幕的识别来源登记在引擎数据根下（`speech_subtitle_origin.dart`）。
  useEngineStorageSandbox();

  late FushiDatabase db;
  late Directory tmp;
  late FakeVideoSubtitleSettings settings;
  late MemoryGlossaryStore store;
  late AppVideoSubtitleService service;
  late CtlVideoSubtitleHandlers handlers;
  late bool consented;
  late bool framesPref;
  late bool framesConsented;
  late List<VideoSubtitleSegmenterMode> resolvedModes;
  late List<MossBackendPreference> resolvedBackends;

  setUp(() async {
    // 这一组测的是生成本身；「先找现成的」另有用例。
    subtitleSearchLedger.skipSearch(<String>['a', 'b', 'c']);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('ctl_vsub_');
    settings = FakeVideoSubtitleSettings();
    store = MemoryGlossaryStore();
    consented = false;
    framesPref = true;
    framesConsented = false;
    resolvedModes = <VideoSubtitleSegmenterMode>[];
    resolvedBackends = <MossBackendPreference>[];
    service = AppVideoSubtitleService(
      database: db,
      settings: settings,
      glossaryStore: store,
      jobRegistry: VideoRemoteJobRegistry(),
      jobsRoot: () async => Directory(p.join(tmp.path, 'jobs')),
      probeDurationMs: (String _) async => 60000 * 24,
      mossPort: const ReadyModels(),
      asrModelPort: const ReadyModels(),
      recognizerResolver:
          ({
            required VideoSubtitleSegmenterMode mode,
            MossBackendPreference mossBackend = MossBackendPreference.auto,
            VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
            AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
          }) async {
            resolvedModes.add(mode);
            resolvedBackends.add(mossBackend);
            return VideoSubtitleRecognizerChoice(
              recognizer: FakeVideoRecognizer(),
            );
          },
      completerFactory:
          (AiProviderConfig _, {required Future<void> cancelled}) =>
              (completer: FakeAiCompleter(answerAll), close: () {}),
      // 测试里不起真 ffmpeg。
      frameSource: (String videoPath, int atMs) async => null,
    );
    handlers = CtlVideoSubtitleHandlers(
      service: () => service,
      consented: () => consented,
      acceptConsent: () async {
        consented = true;
        framesConsented = true;
      },
      defaultFrames: () => framesPref,
      framesConsented: () => framesConsented,
      defaultSegmenter: () => VideoSubtitleSegmenterMode.window,
      defaultMossBackend: () => MossBackendPreference.cpu,
      asrSupported: () => true,
      missingChoice: () => null,
    );
    final File video = File(p.join(tmp.path, 'ep01.mkv'))
      ..writeAsBytesSync(List<int>.filled(40, 1));
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('a'),
        title: const Value<String>('K-ON 01'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(video.path)),
      ),
    );
  });
  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  CtlCall post(Map<String, Object?> body) =>
      CtlCall(method: 'POST', path: kCtlVideoSubtitleGenPath, body: body);

  Matcher failure(int status, [String? code]) => throwsA(
    isA<CtlFailure>()
        .having((CtlFailure f) => f.status, 'status', status)
        .having((CtlFailure f) => f.code, 'code', code ?? anything),
  );

  test('没搜过现成字幕就拒绝生成；搜过还要用户选；绕过后放行', () async {
    final CtlCall call = post(<String, Object?>{
      'bookUid': 'a',
      'proofread': false,
    });
    subtitleSearchLedger.undoSkipSearch(<String>['a']);
    await expectLater(
      handlers.generate(call),
      failure(409, kSubtitleSearchRequiredCode),
    );
    subtitleSearchLedger.recordSearch('a', 'ja', SubtitleSearchFinding.none);
    await expectLater(
      handlers.generate(call),
      failure(409, kSubtitleChoiceRequiredCode),
    );
    subtitleSearchLedger.skipSearch(<String>['a']);
    await handlers.generate(call);
  });

  test('拒绝时说清缺哪种语言：搜过别的语言不算', () async {
    subtitleSearchLedger.undoSkipSearch(<String>['b']);
    subtitleSearchLedger.recordSearch('b', 'zh', SubtitleSearchFinding.none);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('b'),
        title: const Value<String>('K-ON 02'),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored(p.join(tmp.path, 'ep01.mkv')),
        ),
      ),
    );
    await expectLater(
      handlers.generate(
        post(<String, Object?>{'bookUid': 'b', 'proofread': false}),
      ),
      throwsA(
        isA<CtlFailure>()
            .having(
              (CtlFailure f) => f.code,
              'code',
              'subtitle_search_required',
            )
            .having(
              (CtlFailure f) => f.details,
              'details',
              allOf(
                containsPair('language', 'ja'),
                containsPair('searchedLanguages', <String>['zh']),
              ),
            ),
      ),
    );
  });

  test('合集里已有字幕、本来就跳过的集不要求先搜；要识别的集照旧', () async {
    final int id = await db.createMediaCollection('season');
    final File second = File(p.join(tmp.path, 'ep02.mkv'))
      ..writeAsBytesSync(List<int>.filled(41, 1));
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('partial-2'),
        title: const Value<String>('K-ON 02'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(second.path)),
      ),
    );
    await db.addToCollection(id, MediaKind.video, 'a');
    await db.addToCollection(id, MediaKind.video, 'partial-2');
    File(
      p.join(tmp.path, 'ep01.ja.srt'),
    ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nあ\n');
    subtitleSearchLedger.undoSkipSearch(<String>['a']);
    Future<Object?> gen([String language = 'ja']) => handlers.generate(
      post(<String, Object?>{
        'collectionId': id,
        'proofread': false,
        'language': language,
        'wait': true,
      }),
    );
    // 第二集还没搜过：只点它的名。
    await expectLater(
      gen(),
      throwsA(
        isA<CtlFailure>()
            .having(
              (CtlFailure f) => f.code,
              'code',
              'subtitle_search_required',
            )
            .having(
              (CtlFailure f) => f.details?['bookUids'],
              'bookUids',
              <String>['partial-2'],
            ),
      ),
    );
    subtitleSearchLedger
      ..recordSearch('partial-2', 'ja', SubtitleSearchFinding.none)
      ..recordAnswer(<String>['partial-2'], SubtitleMissingChoice.recognize);
    final Map<String, Object?> done = (await gen())! as Map<String, Object?>;
    expect(
      <Object?>[
        for (final Object? e
            in (done['result']! as Map<String, Object?>)['episodes']!
                as List<Object?>)
          (e! as Map<String, Object?>)['status'],
      ],
      <String>['skippedExistingSubtitle', 'exported'],
    );
    // 已有的是日语字幕，识别普通话时它不会被跳过，照样要先搜。
    await expectLater(gen('zh'), failure(409, 'subtitle_search_required'));
  });

  test('目标：bookUid / collectionId 恰好一个；不存在 404', () async {
    await expectLater(
      handlers.generate(post(<String, Object?>{})),
      failure(400),
    );
    await expectLater(
      handlers.generate(
        post(<String, Object?>{'bookUid': 'a', 'collectionId': 1}),
      ),
      failure(400),
    );
    await expectLater(
      handlers.generate(
        post(<String, Object?>{'bookUid': 'zzz', 'proofread': false}),
      ),
      failure(404),
    );
  });

  test('合集里上锁的成员不处理：只剩它时当作没有可处理的视频', () async {
    addTearDown(MediaLockSession.instance.resetForTest);
    final int id = await db.createMediaCollection('c');
    await db.addToCollection(id, MediaKind.video, 'a');
    final List<String> seen = <String>[];
    Future<void> resolve() async {
      seen
        ..clear()
        ..addAll(<String>[
          for (final AppVideoSubtitleEpisode e
              in (await service.resolveCollection(
                id,
                hides: (await MediaVisibility.load(db)).hidesVideo,
              )).episodes)
            ?e.bookUid,
        ]);
    }

    await resolve();
    expect(seen, <String>['a']);
    await db.setMediaLocked(TagHostKind.video, 'a', true);
    await resolve();
    expect(seen, isEmpty);
    await expectLater(
      handlers.generate(
        post(<String, Object?>{'collectionId': id, 'proofread': false}),
      ),
      failure(422),
    );
  });

  test('缺省开 AI：没指派提供商 422，不起任务', () async {
    await expectLater(
      handlers.generate(post(<String, Object?>{'bookUid': 'a'})),
      failure(422, 'rejected'),
    );
    expect(service.activeJob, isNull);
  });

  test('有提供商但没同意：422；带 consentAi 写入同意并起任务，wait 返回结果', () async {
    settings.provider = testProvider();
    await expectLater(
      handlers.generate(post(<String, Object?>{'bookUid': 'a'})),
      failure(422, 'rejected'),
    );
    expect(consented, isFalse);
    final Object? data = await handlers.generate(
      post(<String, Object?>{'bookUid': 'a', 'consentAi': true, 'wait': true}),
    );
    expect(consented, isTrue);
    final Map<String, Object?> json = data! as Map<String, Object?>;
    expect(json['status'], 'succeeded');
    expect(json['kind'], 'subtitleGenerate');
    final Map<String, Object?> result = json['result']! as Map<String, Object?>;
    final List<Object?> episodes = result['episodes']! as List<Object?>;
    expect((episodes.single! as Map<String, Object?>)['status'], 'exported');
    expect(resolvedModes, <VideoSubtitleSegmenterMode>[
      VideoSubtitleSegmenterMode.window,
    ], reason: '没给 segmenter 用设置里的值');
    expect(resolvedBackends, <MossBackendPreference>[
      MossBackendPreference.cpu,
    ], reason: '没给 mossBackend 用设置里的值');
  });

  group('画面参考（frames）', () {
    Future<Map<String, Object?>> gen(Map<String, Object?> extra) async =>
        (await handlers.generate(
              post(<String, Object?>{'bookUid': 'a', 'wait': true, ...extra}),
            ))!
            as Map<String, Object?>;

    test('首次同意（consentAi）的说明写明了画面：缺省取「参考画面」偏好，同意即带画面', () async {
      settings.provider = testProvider().copyWith(acceptsImages: true);
      final Map<String, Object?> json = await gen(<String, Object?>{
        'consentAi': true,
      });
      expect(json['frames'], isTrue);
      expect(framesConsented, isTrue);
    });

    test('在旧说明下同意过的用户：缺省不带画面（不打断老脚本）；明说 frames=true 要 consentAi', () async {
      settings.provider = testProvider().copyWith(acceptsImages: true);
      consented = true;
      expect((await gen(const <String, Object?>{}))['frames'], isFalse);
      expect(framesConsented, isFalse);
      await expectLater(
        handlers.generate(
          post(<String, Object?>{'bookUid': 'a', 'frames': true}),
        ),
        failure(422, 'rejected'),
      );
      expect(
        (await gen(<String, Object?>{
          'frames': true,
          'consentAi': true,
        }))['frames'],
        isTrue,
      );
      expect(framesConsented, isTrue);
    });

    test('frames=false、偏好关、提供商收不了图、--no-ai：都不带画面', () async {
      consented = true;
      framesConsented = true;
      settings.provider = testProvider().copyWith(acceptsImages: true);
      expect(
        (await gen(const <String, Object?>{'frames': false}))['frames'],
        isFalse,
      );
      framesPref = false;
      expect((await gen(const <String, Object?>{}))['frames'], isFalse);
      expect(
        (await gen(const <String, Object?>{'frames': true}))['frames'],
        isTrue,
        reason: '显式参数压过偏好',
      );
      framesPref = true;
      settings.provider = testProvider();
      expect(
        (await gen(const <String, Object?>{'frames': true}))['frames'],
        isFalse,
        reason: '提供商没开图片输入',
      );
      settings.provider = testProvider().copyWith(acceptsImages: true);
      expect(
        (await gen(const <String, Object?>{
          'proofread': false,
        })).containsKey('frames'),
        isFalse,
      );
    });
  });

  test('--no-ai：不要提供商也不要同意；segmenter 显式值透传，非法值 400', () async {
    final Object? data = await handlers.generate(
      post(<String, Object?>{
        'bookUid': 'a',
        'proofread': false,
        'segmenter': 'auto',
        'mossBackend': 'vulkan',
        'wait': true,
      }),
    );
    expect((data! as Map<String, Object?>)['status'], 'succeeded');
    expect(resolvedModes, <VideoSubtitleSegmenterMode>[
      VideoSubtitleSegmenterMode.auto,
    ]);
    expect(resolvedBackends, <MossBackendPreference>[
      MossBackendPreference.vulkan,
    ]);
    await expectLater(
      handlers.generate(
        post(<String, Object?>{
          'bookUid': 'a',
          'proofread': false,
          'segmenter': 'magic',
        }),
      ),
      failure(400),
    );
  });

  test('已有任务在跑：409', () async {
    final Object? first = await handlers.generate(
      post(<String, Object?>{'bookUid': 'a', 'proofread': false}),
    );
    expect((first! as Map<String, Object?>)['status'], 'running');
    await expectLater(
      handlers.generate(
        post(<String, Object?>{'bookUid': 'a', 'proofread': false}),
      ),
      failure(409, 'conflict'),
    );
    await service.activeJob?.done;
  });

  test('专名表：GET 读、PUT 整表替换（标 userEdited），重复 / 缺 ja 400', () async {
    final Map<String, Object?> empty =
        await handlers.glossary(
              CtlCall(
                method: 'GET',
                path: kCtlVideoSubtitleGlossaryPath,
                query: const <String, String>{'bookUid': 'a'},
              ),
            )
            as Map<String, Object?>;
    expect(empty['entries'], isEmpty);
    final String workKey = empty['workKey']! as String;

    CtlCall put(List<Object?> entries) => CtlCall(
      method: 'PUT',
      path: kCtlVideoSubtitleGlossaryPath,
      body: <String, Object?>{'bookUid': 'a', 'entries': entries},
    );
    await expectLater(
      handlers.setGlossary(
        put(<Object?>[
          <String, Object?>{'ja': '唯'},
          <String, Object?>{'ja': '唯'},
        ]),
      ),
      failure(400),
    );
    await expectLater(
      handlers.setGlossary(
        put(<Object?>[
          <String, Object?>{'reading': 'ゆい'},
        ]),
      ),
      failure(400),
    );
    final Map<String, Object?> saved =
        await handlers.setGlossary(
              put(<Object?>[
                <String, Object?>{
                  'ja': '唯',
                  'reading': 'ゆい',
                  'kind': '人名',
                  'misrecognitions': <String>['結衣'],
                },
              ]),
            )
            as Map<String, Object?>;
    final List<Object?> entries = saved['entries']! as List<Object?>;
    expect((entries.single! as Map<String, Object?>)['userEdited'], isTrue);
    final SubtitleGlossary stored = store.rows[workKey]!;
    expect(stored.entries.single.misrecognitions, <String>['結衣']);
  });

  test('专名表撤销保留独立生成信息，并拒绝覆盖二次编辑', () async {
    const String key = 'work:1';
    const SubtitleGlossary expected = SubtitleGlossary(
      entries: <SubtitleGlossaryEntry>[
        SubtitleGlossaryEntry(ja: '唯', userEdited: true),
      ],
      userEditedAt: 20,
    );
    const SubtitleGlossary previous = SubtitleGlossary(
      entries: <SubtitleGlossaryEntry>[SubtitleGlossaryEntry(ja: '澪')],
      userEditedAt: 10,
    );
    store.rows[key] = SubtitleGlossary(
      entries: expected.entries,
      userEditedAt: 20,
      generatedAt: 30,
      sourceFingerprint: 'new',
    );
    Future<bool> restore() => service.restoreGlossaryIfCurrent(
      workKey: key,
      language: VideoSubtitleLanguage.japanese,
      expected: expected,
      previous: previous,
    );
    expect(await restore(), isTrue);
    expect(store.rows[key]!.entries.single.ja, '澪');
    expect(store.rows[key]!.entries.single.userEdited, isFalse);
    expect(store.rows[key]!.userEditedAt, 10);
    expect(store.rows[key]!.generatedAt, 30);
    expect(store.rows[key]!.sourceFingerprint, 'new');
    store.rows[key] = SubtitleGlossary(
      entries: expected.entries,
      userEditedAt: 40,
    );
    expect(await restore(), isFalse);
    expect(store.rows[key]!.userEditedAt, 40);
  });

  test('专名表：占位标记放进每个字段，响应与随后读取都不露原词；库里存原词', () async {
    SettingMap.debugOverride = leakSettingMap();
    addTearDown(() => SettingMap.debugOverride = SettingMap.empty);
    await (db.update(
      db.videoBooks,
    )..where(($VideoBooksTable t) => t.bookUid.equals('a'))).write(
      const VideoBooksCompanion(title: Value<String>('あ$kLeakSecret 01')),
    );
    Future<Object?> read() => handlers.glossary(
      const CtlCall(
        method: 'GET',
        path: kCtlVideoSubtitleGlossaryPath,
        query: <String, String>{'bookUid': 'a'},
      ),
    );
    Future<Object?> save(List<Object?> entries) => handlers.setGlossary(
      CtlCall(
        method: 'PUT',
        path: kCtlVideoSubtitleGlossaryPath,
        body: <String, Object?>{'bookUid': 'a', 'entries': entries},
      ),
    );
    final List<String> leaks = <String>[];
    for (final (int i, String text) in kLeakTexts.indexed) {
      for (final String field in <String>[
        'ja',
        'reading',
        'kind',
        'misrecognitions',
        'note',
      ]) {
        final Map<String, Object?> entry = <String, Object?>{
          'ja': '唯',
          field: field == 'misrecognitions' ? <String>[text] : text,
        };
        for (final List<Object?> entries in <List<Object?>>[
          <Object?>[entry],
          <Object?>[entry, entry],
        ]) {
          final String shown = await visibleOf(() => save(entries), jsonEncode);
          final String after = jsonEncode(await read());
          if (leakedIn('$shown$after').isNotEmpty) {
            leaks.add('$field#$i x${entries.length}');
          }
        }
      }
    }
    expect(leaks, isEmpty, reason: leaks.join('\n'));
    // 撤销：操作记录里只有占位标记，落库时还原成原词。
    await save(<Object?>[
      <String, Object?>{'ja': kLeakMarker, 'note': 'あ$kLeakMarker'},
    ]);
    final Map<String, Object?> old = (await read())! as Map<String, Object?>;
    final Map<String, Object?> written =
        (await save(<Object?>[
              <String, Object?>{'ja': '唯', 'reading': kLeakMarker},
            ]))!
            as Map<String, Object?>;
    expect(leakedIn(jsonEncode(<Object?>[old, written])), isEmpty);
    Future<bool> undo() => service.restoreGlossaryIfCurrent(
      workKey: written['workKey']! as String,
      language: VideoSubtitleLanguage.japanese,
      expected: SubtitleGlossary.fromJson(written),
      previous: SubtitleGlossary.fromJson(old),
    );
    SettingMap.debugOverride = SettingMap.empty;
    expect(await undo(), isFalse, reason: '词条删掉后认不出原词，不把占位标记写进库');
    SettingMap.debugOverride = leakSettingMap();
    expect(await undo(), isTrue);
    expect(store.rows.values.single.entries.single.ja, kLeakSecret);
    expect(store.rows.values.single.entries.single.note, 'あ$kLeakSecret');
  });

  test('专名表按 language 分表：zh 读写 `<workKey>:zh`，不碰日语那张；非法值 400', () async {
    CtlCall get(Map<String, String> query) => CtlCall(
      method: 'GET',
      path: kCtlVideoSubtitleGlossaryPath,
      query: query,
    );
    final Map<String, Object?> ja =
        await handlers.glossary(get(const <String, String>{'bookUid': 'a'}))
            as Map<String, Object?>;
    final String workKey = ja['workKey']! as String;
    expect(ja['language'], 'ja');

    final Map<String, Object?> saved =
        await handlers.setGlossary(
              CtlCall(
                method: 'PUT',
                path: kCtlVideoSubtitleGlossaryPath,
                body: <String, Object?>{
                  'bookUid': 'a',
                  'language': 'zh',
                  'entries': <Object?>[
                    <String, Object?>{'ja': '林晓明', 'kind': '人名'},
                  ],
                },
              ),
            )
            as Map<String, Object?>;
    expect(saved['language'], 'zh');
    expect(store.rows['$workKey:zh']!.entries.single.ja, '林晓明');
    expect(store.rows.containsKey(workKey), isFalse, reason: '日语那张没被写');

    final Map<String, Object?> zh =
        await handlers.glossary(
              get(const <String, String>{'bookUid': 'a', 'language': 'zh'}),
            )
            as Map<String, Object?>;
    expect(
      (zh['entries']! as List<Object?>).map(
        (Object? e) => (e! as Map<String, Object?>)['ja'],
      ),
      <String>['林晓明'],
    );
    final Map<String, Object?> jaAgain =
        await handlers.glossary(get(const <String, String>{'bookUid': 'a'}))
            as Map<String, Object?>;
    expect(jaAgain['entries'], isEmpty);

    await expectLater(
      handlers.glossary(
        get(const <String, String>{'bookUid': 'a', 'language': 'yue'}),
      ),
      failure(400),
    );
  });
}
