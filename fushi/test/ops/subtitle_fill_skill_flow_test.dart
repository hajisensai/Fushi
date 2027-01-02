// 应用内「补字幕」技能从搜索、问用户到识别用的是同一种语言：走真实的操作装配与
// 「先找现成的，再识别」账本，只把字幕来源与语音识别换成替身。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/agent/ai_agent_skills.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:path/path.dart' as p;

import '../helpers/ai_route_e2e_kit.dart';
import '../helpers/fake_video_subtitle.dart';

/// 正常应答、什么都没有的来源。
class _NoSubtitles implements VideoSubtitleProvider {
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
    const <VideoSubtitleCandidate>[],
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}

/// 技能的每一步都打到真实操作上。
class _RealOps implements AgentSkillContext {
  _RealOps(this.env);

  final AiRouteE2eEnv env;
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];

  Map<String, Object?>? argsOf(String id) => <Map<String, Object?>>[
    for (final (String op, Map<String, Object?> args) in calls)
      if (op == id) args,
  ].firstOrNull;

  @override
  bool get cancelled => false;

  @override
  void beginLongTask({required Iterable<String> tools, int? maxToolCalls}) {}

  @override
  Future<String?> askChoice(String _, List<AgentChoiceOption> _) async => null;

  @override
  Future<AgentToolResult> call(
    String toolId,
    Map<String, Object?> args, {
    bool userChoseThisStep = false,
  }) async {
    calls.add((toolId, args));
    try {
      return AgentToolResult.ok(
        await env.call(toolId, <String, Object?>{
          ...args,
          // 校对要单独同意发送文本，与这里测的语言无关。
          if (toolId == 'video.subtitle.generate') 'proofread': false,
        }),
      );
    } on CtlFailure catch (e) {
      return AgentToolResult.error(e.code, e.message, e.details);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AiRouteE2eEnv env;
  late List<VideoSubtitleLanguage> recognized;
  int serial = 0;
  late String uid;

  setUp(() async {
    env = await AiRouteE2eEnv.create();
    // 账本是进程里唯一的一份：每条用例用自己的视频。
    uid = 'skill-flow-${serial++}';
    recognized = <VideoSubtitleLanguage>[];
    final File video = File(p.join(env.dir.path, 'videos', 'Show.mkv'));
    await video.create(recursive: true);
    await video.writeAsBytes(List<int>.filled(40, 1));
    await env.db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: 'Show',
        videoPath: rootRegistry.toStored(video.path),
      ),
    );
    final int workId = await env.db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        bookUid: Value<String?>(uid),
        mediaType: 'movie',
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
          }) async {
            recognized.add(language);
            return VideoSubtitleRecognizerChoice(
              recognizer: FakeVideoRecognizer(),
            );
          },
      frameSource: (String _, int _) async => null,
    );
    AppVideoSubtitleService.debugSetShared(service);
    env.onDispose(() async {
      await service.activeJob?.done;
      AppVideoSubtitleService.debugSetShared(null);
    });
    await env.prefs.setAiAgentRoutes(
      const AiAgentRoutes().withFallback(AiRoute.api),
    );
    // 用户固定选了「识别」：确实搜过、确实没有时不弹窗。
    await env.prefs.set(kSubtitleMissingChoicePref, 'recognize');
  });
  tearDown(() => env.dispose());

  /// 全局字幕语言是 [preferred]，技能不带语言参数。
  Future<(Map<String, Object?>, _RealOps)> fill(String preferred) async {
    env.subtitleBackfill = VideoSubtitleBackfillService(
      registry: VideoSubtitleRegistry(<VideoSubtitleProvider>[_NoSubtitles()]),
      preferredLanguages: <String>[preferred],
    );
    final _RealOps ops = _RealOps(env);
    final Object? summary = await SubtitleFillSkill().run(
      ops,
      <String, Object?>{
        'bookUids': <String>[uid],
      },
    );
    return (summary! as Map<String, Object?>, ops);
  }

  test('字幕语言设成中文：按中文搜、按中文识别，不会被当成没搜过', () async {
    final (Map<String, Object?> summary, _RealOps ops) = await fill('zh');
    expect(summary['noSubtitle'], isEmpty, reason: '$summary');
    expect(summary['generatingWithAsr'], <String>[uid]);
    expect(ops.argsOf('video.subtitle.generate')!['language'], 'zh');
    await env.until(() => recognized.isNotEmpty, what: '开始识别');
    expect(recognized, <VideoSubtitleLanguage>[VideoSubtitleLanguage.mandarin]);
  });

  test('识别不了的语言：不问用户、不生成，如实说明', () async {
    final (Map<String, Object?> summary, _RealOps ops) = await fill('en');
    expect(summary['noSubtitle'], <String>[uid]);
    expect(
      (summary['reasons']! as Map<String, Object?>)[uid],
      contains('cannot make en subtitles'),
    );
    expect(ops.argsOf('video.subtitle.choice.ask'), isNull);
    expect(ops.argsOf('video.subtitle.generate'), isNull);
  });
}
