// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotate_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_tasks.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/reader/manga_stream_ocr_types.dart';
import 'package:fushi/src/media/video/graphic_subtitle_ocr.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_runtime.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_video_identity_assistant.dart';
import 'package:fushi_engine/ai/ai_video_search_assistant.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/media/video/bitmap_subtitle/bitmap_subtitle_cue.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/manga_ocr_volume_runner.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/ai_route_e2e_kit.dart';
import '../helpers/ai_route_test_kit.dart';
import '../helpers/fake_video_subtitle.dart';
import '../helpers/memory_prefs.dart';

/// 每个声明了会用到 AI 的操作各跑一遍：没选过、选外部 AI 都是零请求，选 API 才发。
///
/// 路由、处理器、AI 选择的核对、`AiChatClient` 都是真的，只在 TCP 上换成本机假服务器数请求
/// （`ai_route_e2e_kit.dart`）。换掉的只有测试机跑不了的东西，逐条写在各自的
/// [_Case.substitute]。
///
/// 每次跑都在 `AiChatClient` 的出口记下（操作，功能），与操作的声明比对：实际用到的都声明
/// 了，声明的都真的用到——不靠手写的对照表。

/// 一个操作怎么跑。
class _Case {
  const _Case({
    required this.setUp,
    this.consent = const <String, Object?>{},
    this.settle,
    this.substitute,
  });

  /// 备好会走到「问 AI」那一步的数据，返回调用参数。
  final Future<Map<String, Object?>> Function(AiRouteE2eEnv env) setUp;

  /// 「会发送什么」的同意：选 API 时照旧要给，选外部 AI 时不需要。
  final Map<String, Object?> consent;

  /// 等后台那部分跑完（处理器排上任务就返回的那些）。
  final Future<void> Function(AiRouteE2eEnv env)? settle;

  /// 换掉了哪一段真实实现、为什么。null = 全真。
  final String? substitute;
}

Future<String> _book(AiRouteE2eEnv env, String key, {String? author}) =>
    env.db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: '/m/$key',
        extractDir: rootRegistry.toStored('/m/$key'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        author: Value<String?>(author),
        format: const Value<String>('epub'),
      ),
    );

Future<File> _video(AiRouteE2eEnv env, String uid, String title) async {
  final File file = File(p.join(env.dir.path, 'videos', '$title.mkv'));
  await file.create(recursive: true);
  await file.writeAsBytes(List<int>.filled(40, 1));
  await env.db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: uid,
      title: title,
      videoPath: rootRegistry.toStored(file.path),
    ),
  );
  return file;
}

/// 一卷两页的漫画；[recognized] = 已有识别文字（配音标注要）。
Future<Map<String, Object?>> _manga(
  AiRouteE2eEnv env, {
  required bool recognized,
}) async {
  mangaAudioVolumeGate = SoleMangaAudioVolumeGate();
  final Directory volume = Directory(p.join(env.dir.path, 'vol'));
  await Directory(p.join(volume.path, 'images')).create(recursive: true);
  for (int i = 0; i < 2; i++) {
    await File(
      p.join(volume.path, 'images', 'p$i.png'),
    ).writeAsBytes(img.encodePng(img.Image(width: 100, height: 200)));
  }
  await File(p.join(volume.path, 'manga.json')).writeAsString(
    jsonEncode(<String, Object?>{
      if (recognized)
        'ocr': <String, Object?>{
          'engine': 'test',
          'engine_signature': 'sig',
          'schema_version': 1,
        },
      'pages': <Object?>[
        for (int i = 0; i < 2; i++)
          <String, Object?>{
            'url': 'images/p$i.png',
            'width': 100,
            'height': 200,
            'blocks': <Object?>[
              if (recognized)
                <String, Object?>{
                  'box': <int>[0, 0, 40, 90],
                  'vertical': true,
                  'font_size': 12,
                  'lines': <String>['おはよう'],
                },
            ],
          },
      ],
    }),
  );
  await env.db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: 'vol-1',
      title: '第1巻',
      epubPath: 'manga.json',
      extractDir: rootRegistry.toStored(volume.path),
      chapterCount: 2,
      chaptersJson: '[]',
      importedAt: 1,
      format: const Value<String>('manga'),
    ),
  );
  return <String, Object?>{'key': 'book:vol-1'};
}

/// 一本没有封面和作者的书，Bangumi 给出两条都对不上书名的候选：规则认不了，要问。
Future<void> _ambiguousBook(AiRouteE2eEnv env) async {
  await _book(env, '星の本');
  env.net.web['/v0/search/subjects'] = <String, Object?>{
    'data': <Object?>[
      for (final int id in <int>[1, 2])
        <String, Object?>{
          'id': id,
          'name': '星の本 別版$id',
          'name_cn': '',
          'date': '2010-01-01',
          'images': <String, Object?>{'large': 'https://img.invalid/$id.jpg'},
        },
    ],
  };
}

Future<void> _game(AiRouteE2eEnv env, String id, String name) => env.db
    .into(env.db.galgames)
    .insert(
      GalgamesCompanion.insert(
        id: id,
        name: name,
        exePath: rootRegistry.toStored('/g/$id.exe'),
        workdir: rootRegistry.toStored('/g'),
        addedAt: 0,
      ),
    );

/// 同名的书与游戏：标题一样、没有共同的外部 id，是不是同一作品要问。
Future<void> _sameTitlePair(AiRouteE2eEnv env) async {
  await _book(env, '夏の終わり');
  await _game(env, 'g1', '夏の終わり');
}

/// 名字里带作品名和「サウンドトラック」的专辑。
Future<void> _soundtrack(AiRouteE2eEnv env) async {
  await _video(env, 'video/sakura', 'サクラノ詩');
  await _game(env, 'g1', 'サクラノ詩');
  await env.db
      .into(env.db.musicAlbums)
      .insert(
        MusicAlbumsCompanion.insert(
          albumUid: 'a1',
          title: 'サクラノ詩 オリジナルサウンドトラック',
          addedAt: 1,
          updatedAt: 1,
        ),
      );
  await env.db
      .into(env.db.musicTracks)
      .insert(
        MusicTracksCompanion.insert(
          trackUid: 't1',
          path: rootRegistry.toStored('/m/t1.flac'),
          title: 't1',
          albumUid: const Value<String?>('a1'),
          fileMtimeAt: 1,
          fileSize: 1,
          addedAt: 1,
        ),
      );
}

/// 一个视频来源，里面一部资料源给出两条同名作品的剧。[identified] = 已有主源身份。
Future<int> _scrapeSource(AiRouteE2eEnv env, {bool identified = false}) async {
  final String root = p.join(env.dir.path, 'Library');
  final int sourceId = await env.db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: 'Source',
      mediaKind: 'video',
      rootPath: root,
      createdAt: 1,
    ),
  );
  final File file = File(p.join(root, 'Show', 'Show S01E01.mkv'));
  await file.create(recursive: true);
  await file.writeAsBytes(<int>[0]);
  await env.db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: 'v1',
      title: 'Show S01E01',
      videoPath: rootRegistry.toStored(file.path),
      sourceId: Value<int?>(sourceId),
    ),
  );
  if (identified) await _identity(env, 'v1');
  final VideoScrapeRuntime runtime = VideoScrapeRuntime(
    database: () => env.db,
    readConfig: () => const VideoSourceScrapeGlobalConfig(),
    createAiIdentityAdvisor: () => PreferencesAiVideoIdentityAdvisor(env.prefs),
    isAutoBackfillEnabled: () => false,
    createCoordinator:
        (
          VideoSourceScrapeGlobalConfig config,
          AiVideoIdentityAdvisor advisor,
        ) => VideoSourceScrapeCoordinator(
          database: env.db,
          config: config,
          primaryProvider: VideoMetadataProviderKind.tmdb,
          registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
            _TwoShows(),
          ]),
          aiIdentityAdvisor: advisor,
        ),
  );
  env.model.videoScrapeRuntime = runtime;
  env.onDispose(runtime.shutdown);
  return sourceId;
}

Future<void> _identity(AiRouteE2eEnv env, String uid) async {
  final int workId = await env.db.upsertVideoMetadataWork(
    VideoMetadataWorksCompanion.insert(
      bookUid: Value<String?>(uid),
      mediaType: 'tv',
      title: 'Show',
      year: const Value<int?>(2018),
      updatedAt: 1,
    ),
  );
  await env.db.replaceVideoMetadataProviderIdentities(
    workId: workId,
    identities: <VideoMetadataProviderIdentitiesCompanion>[
      VideoMetadataProviderIdentitiesCompanion.insert(
        identityKey: 'work:$uid:tmdb',
        workId: Value<int?>(workId),
        provider: 'tmdb',
        externalId: '1',
        isPrimary: const Value<bool>(true),
        updatedAt: 1,
      ),
    ],
  );
}

VideoSubtitleBackfillService _twoSubtitleBackfill(AiRouteE2eEnv env) =>
    VideoSubtitleBackfillService(
      registry: VideoSubtitleRegistry(<VideoSubtitleProvider>[_TwoSubtitles()]),
      aiReorder: aiSubtitleBackfillReorder(
        resolveProvider: () =>
            resolveVideoSearchAiProvider(env.model.prefsRepo),
      ),
    );

/// 识别任务归 app 级的注册表，操作一返回就不再有人等它：识别完之后大模型还在逐页重读，
/// 边读边写库。拆环境（关库、拆 Provider）之前等它们真正收尾。
void _ocrJobsFinishBeforeDispose(AiRouteE2eEnv env) {
  final MangaOcrJobRegistry registry = env.container.read(
    mangaOcrJobRegistryProvider,
  );
  final Set<MangaOcrRunningJob> jobs = <MangaOcrRunningJob>{};
  final StreamSubscription<void> started = registry.changes.listen(
    (_) => jobs.addAll(registry.all),
  );
  env.onDispose(() async {
    for (final MangaOcrRunningJob job in jobs) {
      await job.whenStopped;
      // 观察者流等重读也做完才关。
      await job.events.drain<void>();
    }
    await started.cancel();
  });
}

final Map<String, _Case> _cases = <String, _Case>{
  'library.organize.run': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _book(env, 'a');
      await _book(env, 'b');
      return <String, Object?>{'domain': 'books'};
    },
    consent: const <String, Object?>{'yes': true},
  ),
  'library.collection.sort': _Case(
    setUp: (AiRouteE2eEnv env) async {
      final int id = await env.db.createMediaCollection(
        'Show',
        collectionType: 'playlist',
      );
      for (final String key in <String>['a', 'b']) {
        await _book(env, key);
        await env.db.addToCollection(
          id,
          MediaKind.epub,
          (await env.db.resolveEpubBookUid(key))!,
        );
      }
      return <String, Object?>{'id': id, 'by': 'ai', 'dryRun': true};
    },
  ),
  'tts.manga.annotate': _Case(
    setUp: (AiRouteE2eEnv env) async {
      env.onDispose(() async {
        for (final MangaAnnotateTask task in mangaAnnotateTasksFor(
          env.model,
        ).running.toList()) {
          await task.finished;
        }
      });
      return _manga(env, recognized: true);
    },
    consent: const <String, Object?>{'consentUpload': true},
  ),
  'tts.studio.cast.annotate': _Case(
    setUp: (AiRouteE2eEnv env) async {
      env.onDispose(
        () async =>
            ttsCastAnnotateTasksFor(env.model).runningFor(_novelKey)?.finished,
      );
      return _novel(env);
    },
    consent: const <String, Object?>{'consentUpload': true},
  ),
  'library.ocr.start': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await env.prefs.setMangaOcrAiMode(MangaAiOcrMode.all.storageKey);
      _ocrJobsFinishBeforeDispose(env);
      return <String, Object?>{
        ...await _manga(env, recognized: false),
        'engine': MangaOcrEngineId.localOnnx.wireName,
      };
    },
    settle: (AiRouteE2eEnv env) async {
      final File json = File(p.join(env.dir.path, 'vol', 'manga.json'));
      await env.until(
        () =>
            env.container.read(mangaOcrJobRegistryProvider).running('vol-1') ==
                null &&
            json.readAsStringSync().contains('てすと'),
        what: '识别写进 manga.json',
      );
    },
    substitute: '本机识别模型：测试机没有模型文件，换成每页回一块文字的识别服务',
  ),
  'video.player.subtitle.ocr': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await env.prefs.setMangaOcrAiMode(MangaAiOcrMode.all.storageKey);
      final _OcrPlayer player = _OcrPlayer(env);
      videoPlaybackRemotes.register(player);
      env.onDispose(() => videoPlaybackRemotes.unregister(player));
      return <String, Object?>{
        'source': 'embedded:3',
        'confirm': true,
        'wait': true,
      };
    },
    substitute:
        '整轨识别的执行体在视频播放页里，要 mpv 播放器和 ffmpeg 抽轨才能起；这里用播放页的'
        '遥控面替身，识别会话与大模型重读的构造仍是页面用的那两个',
  ),
  'video.subtitle.generate': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _video(env, 'a', 'K-ON 01');
      // 「先找现成的字幕、再问用户」在问 AI 之前，这里不测它：当用户说过不用先找。
      subtitleSearchLedger.skipSearch(<String>['a']);
      env.onDispose(() => subtitleSearchLedger.undoSkipSearch(<String>['a']));
      final AppVideoSubtitleService service = AppVideoSubtitleService(
        database: env.db,
        settings: PrefsVideoSubtitleSettings(env.prefs),
        jobRegistry: VideoRemoteJobRegistry(),
        jobsRoot: () async => Directory(p.join(env.dir.path, 'jobs')),
        probeDurationMs: (String _) async => 60000 * 24,
        mossPort: const ReadyModels(),
        asrModelPort: const ReadyModels(),
        recognizerResolver:
            ({
              required VideoSubtitleSegmenterMode mode,
              MossBackendPreference mossBackend = MossBackendPreference.auto,
              VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
              AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
            }) async => VideoSubtitleRecognizerChoice(
              recognizer: FakeVideoRecognizer(),
            ),
        frameSource: (String videoPath, int atMs) async => null,
      );
      AppVideoSubtitleService.debugSetShared(service);
      env.onDispose(() async {
        final AppVideoSubtitleJob? job = service.activeJob;
        if (job != null) {
          job.cancel();
          await job.done;
        }
        AppVideoSubtitleService.debugSetShared(null);
      });
      return <String, Object?>{
        'bookUid': 'a',
        'otherSubtitles': false,
        'wait': true,
      };
    },
    consent: const <String, Object?>{'consentAi': true},
    substitute: '语音识别模型与 ffmpeg 抽帧：测试机没有，换成固定四句的识别器',
  ),
  'video.subtitle.fetch': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _video(env, 'video/movie', 'Movie');
      await _identity(env, 'video/movie');
      env.subtitleBackfill = _twoSubtitleBackfill(env);
      return <String, Object?>{'bookUid': 'video/movie', 'language': 'ja'};
    },
    substitute: '在线字幕来源：要用户的 key，换成固定给两条候选的来源',
  ),
  'video.subtitle.fill': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _video(env, 'video/movie', 'Movie');
      await _identity(env, 'video/movie');
      env.subtitleBackfill = _twoSubtitleBackfill(env);
      return <String, Object?>{
        'language': 'ja',
        'bookUids': <String>['video/movie'],
        'generate': false,
        'ocr': false,
        'wait': true,
      };
    },
    substitute: '在线字幕来源：要用户的 key，换成固定给两条候选的来源',
  ),
  'links.infer': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _sameTitlePair(env);
      return <String, Object?>{'endpoint': 'book:夏の終わり'};
    },
  ),
  'library.curate.run': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _ambiguousBook(env);
      await _sameTitlePair(env);
      return <String, Object?>{};
    },
    consent: const <String, Object?>{'yes': true},
  ),
  'library.curate.scrape.retry': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _ambiguousBook(env);
      return <String, Object?>{'stage': 'books', 'ref': 'book:星の本'};
    },
    consent: const <String, Object?>{'yes': true},
  ),
  'library.curate.links.infer': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _sameTitlePair(env);
      return <String, Object?>{
        'items': <String>['book:夏の終わり'],
        'trigger': 'manual',
      };
    },
  ),
  'library.curate.links.music': _Case(
    setUp: (AiRouteE2eEnv env) async {
      await _soundtrack(env);
      return <String, Object?>{'trigger': 'manual'};
    },
  ),
  'video.scrape.start': _Case(
    setUp: (AiRouteE2eEnv env) async => <String, Object?>{
      'target': '${await _scrapeSource(env)}',
      'wait': true,
    },
    substitute: '资料源：要用户的 key，换成给两部同名作品的来源',
  ),
  'downloads.ai-session.start': _Case(
    setUp: (AiRouteE2eEnv env) async => <String, Object?>{
      'domain': 'game',
      'text': 'サクラノ詩',
      'wait': 20,
    },
  ),
  'ai.agent.ask': _Case(
    setUp: (AiRouteE2eEnv env) async => <String, Object?>{'text': '你好'},
  ),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  declareMemoryMediaSourceDb();
  final ({List<CtlRoute> routes, List<FushiOp> ops}) declared =
      buildAppOpDeclarations();
  final AiWriteBackContract contract = AiWriteBackContract(declared.ops);
  final Map<String, OpAiGate> gates = <String, OpAiGate>{
    for (final CtlRoute route in declared.routes)
      if (route.aiGate case final OpAiGate gate) gate.op: gate,
  };

  test('声明了会用到 AI 的操作都在表里', () {
    expect(_cases.keys.toSet(), gates.keys.toSet());
  });

  Matcher fails(String code) =>
      throwsA(isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', code));

  /// 这一次跑里外部 AI 走到「要问 AI」的每一处：从最里层到最外层的操作，与功能键。
  final List<({List<String?> ops, String? feature})> reached =
      <({List<String?> ops, String? feature})>[];
  setUp(() {
    reached.clear();
    debugOnExternalAiRequest = (AiCallContext context, AiFeature? feature) =>
        reached.add((
          ops: context.opChain.toList(),
          feature: feature?.storageKey,
        ));
  });
  tearDown(() => debugOnExternalAiRequest = null);

  Set<String> featuresOf(String op) => <String>{
    for (final OpAiUse use in gates[op]?.uses ?? const <OpAiUse>[]) use.feature,
  };

  /// 实际用到的功能，沿途每个操作都声明了；声明的也都用到了。[handedOver]：整件事一开始就
  /// 交给外部 AI 的那些（识别不装重读、字幕不校对）不会走到出口，看它交出去的是哪项功能。
  void matchesDeclaration(
    String op, {
    Iterable<Object?> handedOver = const <Object?>[],
  }) {
    for (final ({List<String?> ops, String? feature}) hit in reached) {
      expect(hit.ops.last, op, reason: '$hit');
      for (final String? each in hit.ops) {
        if (each == null || !gates.containsKey(each) && each != op) continue;
        expect(featuresOf(each), contains(hit.feature), reason: '$hit');
      }
    }
    expect(
      <Object?>{for (final hit in reached) hit.feature, ...handedOver},
      featuresOf(op),
      reason: '$op 声明的功能与真正用到的',
    );
  }

  /// 真实 IO 都在 `runAsync` 里；界面只有识别要用的导航壳。
  void run(String name, Future<void> Function(AiRouteE2eEnv env) body) {
    testWidgets(name, (WidgetTester tester) async {
      final AiRouteE2eEnv env = (await tester.runAsync(
        () => AiRouteE2eEnv.create(ocr: _OneBlockOcr()),
      ))!;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: env.container,
          child: MaterialApp(
            navigatorKey: env.model.navigatorKey,
            home: const SizedBox(),
          ),
        ),
      );
      Object? failure;
      StackTrace? stack;
      await tester.runAsync(() async {
        try {
          await body(env);
        } on Object catch (e, s) {
          failure = e;
          stack = s;
        }
      });
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(env.dispose);
      await tester.pump(const Duration(seconds: 10));
      if (failure != null) Error.throwWithStackTrace(failure!, stack!);
    });
  }

  for (final MapEntry<String, _Case> entry in _cases.entries) {
    final String op = entry.key;
    final _Case c = entry.value;
    final bool primary = gates[op]?.uses.first.role == OpAiRole.primary;
    group(op, () {
      run('没选过：不放行，零请求', (AiRouteE2eEnv env) async {
        final Map<String, Object?> args = await c.setUp(env);
        await expectLater(
          env.call(op, <String, Object?>{...args, ...c.consent}),
          fails(kAiRouteRequiredCode),
        );
        expect(env.net.aiRequests, 0);
      });

      run('选外部 AI：零请求', (AiRouteE2eEnv env) async {
        final Map<String, Object?> args = <String, Object?>{
          ...await c.setUp(env),
          'aiRoute': 'agent',
        };
        if (primary) {
          await expectLater(env.call(op, args), fails(kAiRouteAgentCode));
        } else {
          final Map<String, Object?> result = await env.call(op, args);
          await c.settle?.call(env);
          final List<Map<String, Object?>> pending = <Map<String, Object?>>[
            for (final Object? item
                in result[kAiPendingKey] as List<Object?>? ?? const <Object?>[])
              item! as Map<String, Object?>,
          ];
          expect(
            pending,
            isNotEmpty,
            reason: '${jsonEncode(result)}；收到过的请求 ${env.net.paths}',
          );
          for (final Map<String, Object?> item in pending) {
            expect(
              contract.problems(<Map<String, Object?>>[
                for (final Object? step in item['writeBack']! as List<Object?>)
                  step! as Map<String, Object?>,
              ]),
              isEmpty,
              reason: jsonEncode(item),
            );
          }
          matchesDeclaration(
            op,
            handedOver: <Object?>[
              for (final Map<String, Object?> item in pending) item['feature'],
            ],
          );
        }
        expect(env.net.aiRequests, 0);
      });

      run('选 API：照常发请求', (AiRouteE2eEnv env) async {
        final Map<String, Object?> args = await c.setUp(env);
        try {
          await env.call(op, <String, Object?>{
            ...args,
            ...c.consent,
            'aiRoute': 'api',
          });
        } on CtlFailure catch (e) {
          // 假回复不合格、任务因此失败都行，这里只看请求真的发出去了。
          expect(e.code, isNot(startsWith('ai_route')), reason: e.message);
          if (env.net.aiRequests == 0) rethrow;
        }
        await env.until(() => env.net.aiRequests > 0, what: '$op 发出 AI 请求');
        await env.until(
          () => <String?>{
            for (final hit in reached) hit.feature,
          }.containsAll(featuresOf(op)),
          what: '$op 声明的功能都用到（已用到 $reached）',
        );
        matchesDeclaration(op);
      });
    });
  }

  group('选了 API 不等于同意发送：照旧单独问', () {
    void needsConsent(
      String op, {
      required String param,
      Map<String, Object?> extra = const <String, Object?>{},
    }) => run('$op 还要 $param', (AiRouteE2eEnv env) async {
      final Map<String, Object?> args = <String, Object?>{
        ...await _cases[op]!.setUp(env),
        ...extra,
      };
      // 用户在设置里定过「全部用 API」。
      await env.prefs.setAiAgentRoutes(
        const AiAgentRoutes().withFallback(AiRoute.api),
      );
      await expectLater(
        env.call(op, args),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 422)
              .having((CtlFailure f) => f.code, 'code', 'rejected')
              .having(
                (CtlFailure f) => (f.message ?? '').replaceAllMapped(
                  RegExp(r'--([a-z]+)-([a-z])([a-z]+)'),
                  (Match m) => '${m[1]}${m[2]!.toUpperCase()}${m[3]}',
                ),
                'message',
                contains(param),
              ),
        ),
      );
      expect(env.net.aiRequests, 0);
    });

    needsConsent('tts.manga.annotate', param: 'consentUpload');
    needsConsent('video.subtitle.generate', param: 'consentAi');
    needsConsent(
      'library.ocr.start',
      param: 'consentUpload',
      extra: <String, Object?>{'engine': MangaOcrEngineId.googleLens.wireName},
    );
  });

  group('tts.studio.cast.annotate', () {
    run('问的时候给出预计请求数与外部 AI 要用的操作', (AiRouteE2eEnv env) async {
      await expectLater(
        env.call('tts.studio.cast.annotate', await _novel(env)),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => jsonEncode(f.details),
            'details',
            allOf(
              // 一章、两遍各一块。
              contains('"estimatedRequests":2'),
              contains('tts.studio.cast.lines.set'),
              isNot(contains('agentUnavailable')),
            ),
          ),
        ),
      );
    });

    run('选了 API 还要单独同意发送正文（consentUpload）', (AiRouteE2eEnv env) async {
      await expectLater(
        env.call('tts.studio.cast.annotate', <String, Object?>{
          ...await _novel(env),
          'aiRoute': 'api',
        }),
        fails('consent_required'),
      );
      expect(env.net.aiRequests, 0);
    });

    run('要以后都用 API，用户在 app 里没同意：不记住、不执行', (AiRouteE2eEnv env) async {
      final Map<String, Object?> novel = await _novel(env);
      final NavigatorState navigator = env.model.navigatorKey.currentState!;
      for (final String scope in <String>['feature', 'all']) {
        final Future<void> refused = expectLater(
          env.call('tts.studio.cast.annotate', <String, Object?>{
            ...novel,
            'consentUpload': true,
            'aiRoute': 'api',
            'aiRouteScope': scope,
          }),
          fails(kAiRouteNotConfirmedCode),
        );
        await env.until(navigator.canPop, what: '弹出确认');
        navigator.pop(false);
        await refused;
        expect(env.prefs.aiAgentRoutes.isEmpty, isTrue);
      }
      expect(env.net.aiRequests, 0);
    });

    run('选外部 AI：读句子、自己标、写回，全程零请求', (AiRouteE2eEnv env) async {
      final Map<String, Object?> args = await _novel(env);
      await expectLater(
        env.call('tts.studio.cast.annotate', <String, Object?>{
          ...args,
          'aiRoute': 'agent',
        }),
        fails(kAiRouteAgentCode),
      );
      final Map<String, Object?> page = await env.call(
        'tts.studio.cast.lines',
        <String, Object?>{...args, 'section': 0, 'all': true},
      );
      final Map<String, Object?> done = await env.call(
        'tts.studio.cast.lines.set',
        <String, Object?>{
          ...args,
          'annotation': true,
          'characters': <Object?>[
            <String, Object?>{'op': 'add', 'name': 'スバル'},
          ],
          'lines': <Object?>[
            for (final Object? raw in page['lines']! as List<Object?>)
              if (raw! as Map<Object?, Object?>
                  case final Map<Object?, Object?> line
                  when line['dialogue'] == true)
                <String, Object?>{
                  'line': line['lineId'],
                  'rev': line['rev'],
                  'speaker': 'スバル',
                  'confidence': 0.9,
                },
          ],
          'finishedSections': <String>['0'],
        },
      );
      expect(done['set'], 1);
      expect(done['finishedSections'], <int>[0]);
      final Map<String, Object?> cast = await env.call('tts.studio.cast', args);
      expect(cast['pendingSections'], isEmpty);
      expect(env.net.aiRequests, 0);
    });
  });

  group('video.scrape.start：用不到 AI 就不问', () {
    run('作品已有身份：直接刮，不问', (AiRouteE2eEnv env) async {
      await _scrapeSource(env, identified: true);
      try {
        await env.call('video.scrape.start', <String, Object?>{
          'target': 'book:v1',
          'wait': true,
        });
      } on CtlFailure catch (e) {
        expect(e.code, isNot(startsWith('ai_route')), reason: e.message);
      }
      expect(env.net.aiRequests, 0);
    });

    run('作品还没有身份：要问', (AiRouteE2eEnv env) async {
      await _scrapeSource(env);
      await expectLater(
        env.call('video.scrape.start', <String, Object?>{'target': 'book:v1'}),
        fails(kAiRouteRequiredCode),
      );
    });

    run('目标不存在：报真正的原因，不先问', (AiRouteE2eEnv env) async {
      await _scrapeSource(env);
      await expectLater(
        env.call('video.scrape.start', <String, Object?>{'target': 'book:no'}),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.code,
            'code',
            isNot(startsWith('ai_route')),
          ),
        ),
      );
    });
  });
}

const String _novelKey = 'novel';

/// 一本解包好的 EPUB：一章，一句叙述、一句台词。
Future<Map<String, Object?>> _novel(AiRouteE2eEnv env) async {
  final Directory root = Directory(p.join(env.dir.path, _novelKey));
  for (final MapEntry<String, String> file in const <String, String>{
    'META-INF/container.xml':
        '<?xml version="1.0"?>'
        '<container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
        '<rootfile full-path="content.opf" '
        'media-type="application/oebps-package+xml"/>'
        '</rootfiles></container>',
    'content.opf':
        '<?xml version="1.0"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:title>Novel</dc:title></metadata><manifest>'
        '<item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="c1"/></spine></package>',
    'c1.xhtml':
        '<?xml version="1.0"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>1</title>'
        '</head><body><p>スバルは振り向いた。</p><p>「誰だ？」</p></body></html>',
  }.entries) {
    final File f = File(p.join(root.path, file.key));
    await f.create(recursive: true);
    await f.writeAsString(file.value);
  }
  await env.db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: _novelKey,
      title: 'Novel',
      epubPath: root.path,
      extractDir: rootRegistry.toStored(root.path),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: 1,
      format: const Value<String>('epub'),
    ),
  );
  return <String, Object?>{'key': 'book:$_novelKey'};
}

/// 每页回一块文字的本机识别服务；逐页缓存与整卷产物走真的 [MangaOcrVolume]。
class _OneBlockOcr implements MangaOcrService, MangaOcrEngineSignatureSource {
  static const String _signature = 'e2e-1';

  @override
  Future<String> resolveEngineSignature() async => _signature;

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => const MangaOcrModelStatus(
    detectorReady: true,
    recognizerReady: true,
    diskBytes: 1,
    totalBytes: 1,
  );

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() =>
      const Stream<MangaOcrDownloadEvent>.empty();

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) async* {
    final MangaOcrVolume volume = MangaOcrVolume.open(
      engine: MangaOcrEngineId.localOnnx,
      imageDirPath: imageDirPath,
      engineSignature: _signature,
    );
    final int total = volume.pages.length;
    for (int i = 0; i < total; i++) {
      await volume.store.fill(
        i,
        () async => OcrPageResult(
          pageIndex: i,
          imageWidth: 100,
          imageHeight: 200,
          blocks: const <OcrBlock>[
            OcrBlock(
              box: OcrRect(left: 0, top: 0, right: 40, bottom: 90),
              vertical: true,
              lines: <String>['てすと'],
            ),
          ],
        ),
      );
      yield MangaOcrVolumeEvent.page(
        pagesDone: i + 1,
        pagesTotal: total,
        pageIndex: i,
      );
    }
    yield MangaOcrVolumeEvent.finished(
      pagesTotal: total,
      mangaJsonPath: (await volume.completeFromCache())!.mangaJsonPath,
    );
  }
}

MokuroImage _page(String url) => MokuroImage(
  url: url,
  size: const MokuroSize(100, 200),
  blocks: <MokuroBlock>[
    MokuroBlock(
      rectangle: const MokuroRect.fromLTRB(0, 0, 40, 40),
      isVertical: true,
      fontSize: 12,
      zIndex: 0,
      lines: const <String>['てすと'],
    ),
  ],
);

/// 视频页的遥控面：整轨识别用页面同一个识别会话与重读构造跑一条位图。
class _OcrPlayer implements VideoPlaybackRemote, VideoPlayerRemoteControl {
  _OcrPlayer(this._env);

  final AiRouteE2eEnv _env;

  @override
  String get activeBookUid => 'video/movie';

  @override
  VideoPlaybackSnapshot? snapshot() => const VideoPlaybackSnapshot(
    title: 'Movie',
    bookUid: 'video/movie',
    positionMs: 0,
    durationMs: 1000,
    playing: false,
    speed: 1,
    cue: null,
    volume: 40,
  );

  @override
  Future<VideoRemoteSubtitleState> subtitleState() async =>
      const VideoRemoteSubtitleState(
        tracks: <VideoRemoteSubtitleTrack>[
          VideoRemoteSubtitleTrack(
            source: 'embedded:3',
            label: 'PGS',
            kind: VideoRemoteSubtitleKind.graphic,
            primary: false,
            secondary: false,
            ocrAvailable: true,
          ),
        ],
        primarySource: null,
        secondarySource: null,
        remote: false,
        asrAvailable: false,
        alignAvailable: false,
      );

  @override
  Future<VideoRemoteJob> startSubtitleOcr(
    String source, {
    bool? consentLlm,
    bool consentUpload = false,
  }) async {
    final VideoRemoteJob job = videoRemoteJobs.start(
      kind: VideoRemoteJobKind.subtitleOcr,
      bookUid: activeBookUid,
    );
    unawaited(_recognize(job));
    return job;
  }

  Future<void> _recognize(VideoRemoteJob job) async {
    final GraphicSubtitleOcrSession session = GraphicSubtitleOcrSession(
      prepare: (String _) async {
        final MangaAiOcrRefiner? refiner = createMangaAiOcrRefiner(_env.model);
        return MangaStreamOcrReady(
          MangaOcrEngineId.localOnnx,
          _OneLine(),
          ai: refiner == null
              ? null
              : MangaStreamAiRefinement(refiner: refiner),
        );
      },
    );
    final String? text = await session.recognizeSubtitleImage(
      BitmapSubtitleImage(rgba: Uint8List(64 * 32 * 4), width: 64, height: 32),
    );
    await session.drainSubtitleRefinements();
    await session.close();
    job.succeed(<String, Object?>{'lines': text == null ? 0 : 1});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}

class _OneLine implements MangaStreamPageRecognizer {
  @override
  Future<MokuroImage> recognize(File pageFile) async => _page('x');

  @override
  Future<MokuroImage> recognizePixels(
    OcrRgbaImage image, {
    required String url,
  }) async => _page(url);

  @override
  Future<void> close() async {}
}

/// 两部同名、别的都分不出来的剧。
class _TwoShows implements VideoMetadataProvider {
  static final List<VideoMetadataWork> _works = <VideoMetadataWork>[
    for (final String id in <String>['1', '2'])
      VideoMetadataWork(
        provider: VideoMetadataProviderKind.tmdb,
        kind: VideoMetadataMediaKind.tv,
        title: 'Show',
        plot: 'plot $id',
        ids: <VideoMetadataId>[
          VideoMetadataId(type: 'tmdb', value: id, isDefault: true),
        ],
      ),
  ];

  @override
  VideoMetadataProviderKind get providerKind => VideoMetadataProviderKind.tmdb;

  @override
  bool get isAvailable => true;

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async => request.mediaKind == VideoMetadataMediaKind.tv
      ? _works
      : const <VideoMetadataWork>[];

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async =>
      _works
          .where(
            (VideoMetadataWork w) => w.ids.first.value == lookup.externalId,
          )
          .firstOrNull;

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(
    VideoMetadataLookup lookup,
  ) async => const <VideoMetadataSeason>[];

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async => const <VideoMetadataEpisode>[];

  @override
  void close() {}
}

class _Subtitle extends VideoSubtitleCandidate {
  _Subtitle(String id)
    : super(
        providerId: 'fake',
        remoteId: id,
        fileName: 'Show.$id.ja.srt',
        language: 'ja',
        providerPriority: 0,
      );
}

class _TwoSubtitles implements VideoSubtitleProvider {
  @override
  bool get allowsFreeProbeDownload => false;

  @override
  String get id => 'fake';

  @override
  int get priority => 0;

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async => ProviderBatchResult<VideoSubtitleCandidate>.success(
    <VideoSubtitleCandidate>[_Subtitle('1'), _Subtitle('2')],
  );

  @override
  Future<VideoSubtitleDownload> download(
    VideoSubtitleCandidate candidate,
  ) async => VideoSubtitleDownload(
    bytes: Uint8List.fromList(
      utf8.encode('1\n00:00:01,000 --> 00:00:02,000\nこんにちは\n'),
    ),
    fileName: 'movie.ja.srt',
    language: 'ja',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}
