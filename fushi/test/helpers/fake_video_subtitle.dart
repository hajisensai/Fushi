/// 视频字幕管线 app 层测试共用的替身（服务 / 面板 / 专名表页 / ctl 路由）。
library;

import 'dart:io';

import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_model_ports.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/ai/web_search.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_pipeline_cancel.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:path/path.dart' as p;

import 'fake_ai_text_completer.dart';

/// 识别器替身：每个视频给 4 句稿。
class FakeVideoRecognizer implements VideoSubtitleRecognizer {
  FakeVideoRecognizer({this.id = 'sliding_mixed'});

  @override
  final String id;
  final List<String> calls = <String>[];

  /// 每次识别收到的音轨（全局流序号；null = 按语言挑）。
  final List<int?> audioStreams = <int?>[];

  @override
  Future<List<SubtitleDraftCue>> recognize({
    required String videoPath,
    required Directory workDir,
    required VideoSubtitleRecognizeProgress onProgress,
    required SubtitleCancelToken cancel,
    int? audioStreamIndex,
  }) async {
    calls.add(p.basename(videoPath));
    audioStreams.add(audioStreamIndex);
    onProgress(0.5, 'half');
    return <SubtitleDraftCue>[
      for (int i = 0; i < 4; i++)
        SubtitleDraftCue(
          startMs: 1000 + i * 3000,
          endMs: 3000 + i * 3000,
          text: <String>['結衣が来た', 'こんにちは', 'ありがとう', 'またね'][i],
        ),
    ];
  }
}

class FakeVideoSubtitleSettings implements AppVideoSubtitleSettings {
  AiProviderConfig? provider;

  @override
  AiProviderConfig? cloudTranscriptionProvider;

  @override
  AiProviderConfig? get proofreadProvider => provider;

  @override
  List<WebKnowledgeSite> get webKnowledgeSites => const <WebKnowledgeSite>[];

  @override
  WebSearchConfig? webSearch;

  /// 按条目记住的「先分离人声」（条目身份 → 开 / 关）。
  final Map<String, bool> vocalSeparation = <String, bool>{};

  @override
  bool? musicVocalSeparation(String scope) => vocalSeparation[scope];

  @override
  Future<void> setMusicVocalSeparation(String scope, bool on) async =>
      vocalSeparation[scope] = on;
}

class MemoryGlossaryStore implements SubtitleGlossaryStore {
  final Map<String, SubtitleGlossary> rows = <String, SubtitleGlossary>{};

  @override
  Future<SubtitleGlossary?> load(String workKey) async => rows[workKey];

  @override
  Future<void> save(String workKey, SubtitleGlossary glossary) async =>
      rows[workKey] = glossary;
}

class ReadyModels implements VideoSubtitleAsrModelPort, VideoSubtitleMossPort {
  const ReadyModels();

  @override
  Future<bool> isReady({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) async => true;

  @override
  Stream<ModelAssetProgress> download({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) => const Stream<ModelAssetProgress>.empty();

  @override
  Stream<ModelAssetProgress>? resumeDownload({
    VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
    AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
  }) => null;

  @override
  Future<VideoSubtitleMossState> status(MossBackendPreference backend) async =>
      const VideoSubtitleMossState(ready: true);

  @override
  Stream<ModelAssetProgress> ensure(MossBackendPreference backend) =>
      const Stream<ModelAssetProgress>.empty();

  @override
  Stream<ModelAssetProgress>? resumeEnsure() => null;

  /// 已就绪：没有要下的东西，不起下载。
  @override
  bool start(MossBackendPreference backend) => false;

  @override
  ModelAssetProgress? progress() => null;

  @override
  String? lastError() => null;

  @override
  Future<int> diskBytes() async => 0;

  @override
  Future<int> delete() async => 0;
}

AiProviderConfig testProvider() => AiProviderConfig(
  id: 'p1',
  presetId: 'openai',
  name: 'Test AI',
  baseUrl: Uri.parse('https://example.invalid/v1'),
  model: 'm1',
);

/// 专名表 / 校对 / 写法统一都按提示词答出合法回复。
String answerAll(String prompt, int call) {
  if (prompt.contains('誤認識されやすい固有名詞の表')) {
    return glossaryReply(<Map<String, Object?>>[
      <String, Object?>{
        'ja': '唯',
        'reading': 'ゆい',
        'kind': '人名',
        'misrecognitions': <String>['結衣'],
      },
    ]);
  }
  final List<int> ids = targetIdsOf(prompt);
  if (ids.isNotEmpty) return replyForIds(prompt, (int id) => '唯が来た');
  final RegExp main = RegExp(r'^id=(\d+) \[[^\]]*\] 主: (.*)$', multiLine: true);
  return <String>[
    for (final RegExpMatch m in main.allMatches(prompt))
      '${m.group(1)!}\t${m.group(2)!}',
    kAiLineReplyEnd,
  ].join('\n');
}
