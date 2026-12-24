/// 资源（torrent）候选的 AI 重排。通用的查询生成、回包解析在
/// `ai/ai_video_search_assistant.dart`；这里只有认识资源候选的那一半。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_video_search_assistant.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';

/// 资源（torrent）重排的上下文。
class AiResourceRankContext {
  const AiResourceRankContext({
    this.media,
    required this.query,
    this.season,
    this.episode,
    this.preferEmbeddedJapaneseSubs = true,
  });

  final VideoMediaReference? media;
  final String query;
  final int? season;
  final int? episode;

  /// 日语沉浸用户偏好内嵌日文字幕的发布。
  final bool preferEmbeddedJapaneseSubs;
}

String buildAiResourceRankSystemPrompt() => aiRankRules('''
You rank torrent releases already fetched for one work. Read each release name and
judge:
- batch/complete-season packs versus single episodes (prefer what matches the
  requested season/episode; a batch is fine when no episode is requested);
- v2/v3 corrected re-releases over the version they replace;
- embedded Japanese subtitles when the user prefers them;
- BDRip/BluRay over WEB-DL over TV rips at the same resolution;
- season and episode numbers that fit the request; other seasons rank last;
- seeders, trusted uploader and size as tie-breakers only.''');

String buildAiResourceRankUserPrompt({
  required List<VideoResourceCandidate> candidates,
  required AiResourceRankContext context,
}) {
  final StringBuffer buffer = StringBuffer();
  writeAiRankMedia(buffer, context.media);
  buffer.writeln('Query: ${jsonEncode(context.query)}');
  if (context.season != null) buffer.writeln('Season: ${context.season}');
  if (context.episode != null) buffer.writeln('Episode: ${context.episode}');
  buffer.writeln(
    'Prefer embedded Japanese subtitles: ${context.preferEmbeddedJapaneseSubs}',
  );
  buffer.writeln('Candidates:');
  for (int i = 0; i < candidates.length; i += 1) {
    final VideoResourceCandidate c = candidates[i];
    buffer.writeln(
      jsonEncode(<String, Object?>{
        'index': i,
        'title': c.title,
        'seeders': c.seeders,
        'size_bytes': c.sizeBytes,
        'resolution': c.resolution ?? '',
        'release_group': c.releaseGroup ?? '',
        'trusted': c.trusted,
        'remake': c.remake,
        'published': aiRankIsoDate(c.publishedAt),
      }),
    );
  }
  return buffer.toString();
}

/// 跑一次资源重排。截断与返回值语义同 [requestAiSubtitleRank]。
Future<AiRankResult> requestAiResourceRank({
  required AiChatClient client,
  required AiProviderConfig provider,
  required List<VideoResourceCandidate> candidates,
  required AiResourceRankContext context,
}) async {
  if (candidates.isEmpty) return AiRankResult.identity(0);
  final List<VideoResourceCandidate> fed = candidates
      .take(kAiRankMaxCandidates)
      .toList(growable: false);
  final String reply = await client.complete(
    provider: provider,
    messages: <AiChatMessage>[
      AiChatMessage.system(buildAiResourceRankSystemPrompt()),
      AiChatMessage.user(
        buildAiResourceRankUserPrompt(candidates: fed, context: context),
      ),
    ],
  );
  return parseAiRankResult(reply, count: candidates.length);
}
