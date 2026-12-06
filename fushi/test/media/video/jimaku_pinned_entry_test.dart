import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show VideoSubtitlePinProvider;
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:fushi_engine/media/video/jimaku_subtitle_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// 拍板台 `design-b3-n1-jimaku-pin`（选 a）：字幕搜索请求带「钉选条目」时，registry
/// 只问被钉的来源，Jimaku 按条目 id 直取（`/entries/<id>`）、不按作品身份 / 标题模糊搜，
/// 再按请求的季集号（来自包内真实文件名）对位。
void main() {
  const VideoSubtitlePinnedEntry pinned = VideoSubtitlePinnedEntry(
    provider: VideoSubtitlePinProvider.jimaku,
    entryId: '777',
  );

  VideoSubtitleSearchRequest request({
    VideoSubtitlePinnedEntry? pinnedEntry,
    int? episode = 3,
  }) => VideoSubtitleSearchRequest(
    media: VideoMediaReference(
      providerId: 'anilist',
      mediaId: '1',
      mediaKind: VideoMetadataMediaKind.tv,
      discoveryCategory: VideoDiscoveryCategory.anime,
      title: 'Auto Picked Wrong Season',
      season: 2,
      anilistId: 1,
    ),
    season: 2,
    episode: episode,
    languages: const <String>['ja'],
    pinnedEntry: pinnedEntry,
  );

  http.Response json(Object body, {int status = 200}) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: <String, String>{'content-type': 'application/json'},
  );

  group('JimakuVideoSubtitleProvider with a pinned entry', () {
    test(
      'fetches the pinned entry by id and never searches by title',
      () async {
        final List<String> paths = <String>[];
        final MockClient client = MockClient((http.Request req) async {
          paths.add(req.url.path);
          if (req.url.path == '/api/entries/777') {
            return json(<String, Object?>{
              'id': 777,
              'name': 'Show 2nd Season',
              // 条目没挂 AniList id：不钉选时季号只能从名字猜，钉选 = 用户认定它就是这部。
              'flags': <String, Object?>{'anime': true, 'movie': false},
            });
          }
          if (req.url.path == '/api/entries/777/files') {
            return json(<Object?>[
              <String, Object?>{
                'url': 'https://jimaku.cc/entry/777/download/Show - 03.ja.srt',
                'name': 'Show - 03.ja.srt',
                'size': 10,
              },
              <String, Object?>{
                'url': 'https://jimaku.cc/entry/777/download/Show - 01.ja.srt',
                'name': 'Show - 01.ja.srt',
                'size': 10,
              },
            ]);
          }
          return http.Response('unexpected ${req.url}', 500);
        });
        final JimakuVideoSubtitleProvider provider =
            JimakuVideoSubtitleProvider(
              client: JimakuClient(apiKey: 'k', client: client),
              closesClient: true,
            );
        addTearDown(provider.close);

        final ProviderBatchResult<VideoSubtitleCandidate> result =
            await provider.search(request(pinnedEntry: pinned));

        expect(result.failures, isEmpty);
        expect(paths, isNot(contains('/api/entries/search')));
        expect(paths.first, '/api/entries/777');
        final VideoSubtitleCandidate candidate = result.items.single;
        expect(candidate.collectionId, '777');
        expect(candidate.fileName, 'Show - 03.ja.srt');
        expect(candidate.episode, 3);
        expect(candidate.season, 2, reason: '钉选的条目即用户确认的身份，请求季号就是它的季号');
      },
    );

    test('a pinned entry that no longer exists is reported, not replaced by a '
        'title search', () async {
      final List<String> paths = <String>[];
      final MockClient client = MockClient((http.Request req) async {
        paths.add(req.url.path);
        if (req.url.path == '/api/entries/777') {
          return json(<String, Object?>{'error': 'not found'}, status: 404);
        }
        return http.Response('unexpected ${req.url}', 500);
      });
      final JimakuVideoSubtitleProvider provider = JimakuVideoSubtitleProvider(
        client: JimakuClient(apiKey: 'k', client: client),
        closesClient: true,
      );
      addTearDown(provider.close);

      final ProviderBatchResult<VideoSubtitleCandidate> result = await provider
          .search(request(pinnedEntry: pinned));

      expect(result.items, isEmpty);
      expect(result.failures.single.kind, ExternalProviderFailureKind.notFound);
      expect(paths, <String>['/api/entries/777']);
    });

    test(
      'an HTTP failure fetching the pinned entry surfaces as a failure',
      () async {
        final MockClient client = MockClient(
          (http.Request req) async => json(<String, Object?>{}, status: 429),
        );
        final JimakuVideoSubtitleProvider provider =
            JimakuVideoSubtitleProvider(
              client: JimakuClient(apiKey: 'k', client: client),
              closesClient: true,
            );
        addTearDown(provider.close);

        final ProviderBatchResult<VideoSubtitleCandidate> result =
            await provider.search(request(pinnedEntry: pinned));

        expect(result.items, isEmpty);
        expect(
          result.failures.single.kind,
          ExternalProviderFailureKind.rateLimited,
        );
      },
    );
  });

  group('VideoSubtitleRegistry with a pinned entry', () {
    test('asks only the pinned source', () async {
      final _RecordingProvider jimaku = _RecordingProvider('jimaku');
      final _RecordingProvider openSubtitles = _RecordingProvider(
        'opensubtitles',
      );
      final VideoSubtitleRegistry registry = VideoSubtitleRegistry(
        <VideoSubtitleProvider>[jimaku, openSubtitles],
      );
      final VideoSubtitleSearchRequest pinnedRequest = request(
        pinnedEntry: pinned,
      );

      final ProviderBatchResult<VideoSubtitleCandidate> result = await registry
          .search(pinnedRequest);

      expect(jimaku.requests, hasLength(1));
      expect(openSubtitles.requests, isEmpty);
      expect(
        registry.describeEmptySearch(result, request: pinnedRequest),
        'jimaku: no match',
        reason: '没问过的来源不报「no match」',
      );

      await registry.search(request());
      expect(jimaku.requests, hasLength(2));
      expect(openSubtitles.requests, hasLength(1));
    });

    test('a pinned source that is not configured fails instead of falling '
        'back to the other sources', () async {
      final _RecordingProvider openSubtitles = _RecordingProvider(
        'opensubtitles',
      );
      final VideoSubtitleRegistry registry = VideoSubtitleRegistry(
        <VideoSubtitleProvider>[openSubtitles],
      );

      final ProviderBatchResult<VideoSubtitleCandidate> result = await registry
          .search(request(pinnedEntry: pinned));

      expect(openSubtitles.requests, isEmpty);
      expect(result.items, isEmpty);
      expect(result.failures.single.providerId, 'jimaku');
      expect(
        result.failures.single.kind,
        ExternalProviderFailureKind.unsupported,
      );
    });
  });
}

class _RecordingProvider implements VideoSubtitleProvider {
  _RecordingProvider(this.id);

  @override
  final String id;

  final List<VideoSubtitleSearchRequest> requests =
      <VideoSubtitleSearchRequest>[];

  @override
  int get priority => 0;

  @override
  bool get allowsFreeProbeDownload => false;

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async {
    requests.add(request);
    return ProviderBatchResult<VideoSubtitleCandidate>.success(
      const <VideoSubtitleCandidate>[],
    );
  }

  @override
  Future<VideoSubtitleDownload> download(VideoSubtitleCandidate candidate) =>
      throw UnsupportedError('not used');

  @override
  void close() {}
}
