import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/subdl_client.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';

const String _searchBody = '''
{
  "status": true,
  "results": [
    {"sd_id": 1300025, "type": "tv", "name": "Game of Thrones",
     "imdb_id": "tt0944947", "tmdb_id": 1399,
     "first_air_date": "2011-04-17T00:00:00.000Z", "year": 2011}
  ],
  "subtitles": [
    {"release_name": "Game.of.Thrones.S01E01.720p.BluRay",
     "name": "SUBDL.com::_got_english_1.zip", "lang": "english",
     "author": "someone", "url": "/subtitle/1-11.zip",
     "subtitlePage": "/s/info/a", "season": 1, "episode": 1,
     "language": "EN", "hi": true, "comment": "", "releases": [],
     "episode_from": null, "episode_end": 0, "full_season": false},
    {"release_name": "Game.of.Thrones.S01.Complete", "lang": "chinese bg code",
     "url": "/subtitle/1-12.zip", "season": 1, "episode": 0,
     "language": "ZH_BG", "hi": 0, "episode_from": 1, "episode_end": 10,
     "full_season": true, "fps": "23.976"},
    {"release_name": "Game.of.Thrones.S01E02", "url": "/subtitle/1-13.zip",
     "season": 1, "episode": 2, "language": "EN", "hi": false}
  ]
}
''';

/// 同一页，但服务端报还有下一页：全部语言这一页没装下全部条目。
final String _truncatedSearchBody = _searchBody.replaceFirst(
  '"status": true,',
  '"status": true, "totalPages": 2,',
);

Uint8List _zip(Map<String, String> entries) {
  final Archive archive = Archive();
  entries.forEach((String name, String content) {
    final List<int> bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

VideoMediaReference _media({
  VideoMetadataMediaKind kind = VideoMetadataMediaKind.tv,
  String? imdbId,
  int? tmdbId,
  int? year,
}) => VideoMediaReference(
  providerId: 'tmdb',
  mediaId: '1399',
  mediaKind: kind,
  discoveryCategory: VideoDiscoveryCategory.tv,
  title: 'Game of Thrones',
  imdbId: imdbId,
  tmdbId: tmdbId,
  year: year,
);

void main() {
  group('language mapping', () {
    test('expands zh/pt families and upper-cases the rest', () {
      expect(
        normalizeSubdlLanguages(<String>['zh', 'ja', ' en ', 'ja']),
        <String>['EN', 'JA', 'ZH', 'ZH_BG'],
      );
      expect(normalizeSubdlLanguages(<String>['pt']), <String>['BR_PT', 'PT']);
      expect(normalizeSubdlLanguages(<String>[]), isEmpty);
    });

    test('maps response codes back to Fushi family codes', () {
      expect(subdlLanguageToHibiki('EN'), 'en');
      expect(subdlLanguageToHibiki('ZH_BG'), 'zh');
      expect(subdlLanguageToHibiki('BR_PT'), 'pt');
      expect(subdlLanguageToHibiki('EN_DE'), 'en');
      expect(subdlLanguageToHibiki(''), 'und');
      expect(subdlLanguageToHibiki(null), 'und');
    });

    test('film name strips characters the API rejects', () {
      expect(
        sanitizeSubdlFilmName("Bob's  [Burgers] / \"S1\""),
        'Bob s Burgers S1',
      );
    });
  });

  group('parseSubdlSearchResponse', () {
    test('reads work, subtitles, zero-as-null and hi in both shapes', () {
      final SubdlSearchPage page = parseSubdlSearchResponse(_searchBody);
      expect(page.work?.sdId, 1300025);
      expect(page.work?.name, 'Game of Thrones');
      expect(page.subtitles, hasLength(3));
      final SubdlSubtitleRecord single = page.subtitles.first;
      expect(single.url, '/subtitle/1-11.zip');
      expect(single.language, 'en');
      expect(single.episode, 1);
      expect(single.hearingImpaired, isTrue);
      expect(single.episodeEnd, isNull, reason: '0 归 null');
      final SubdlSubtitleRecord pack = page.subtitles[1];
      expect(pack.language, 'zh');
      expect(pack.episode, isNull);
      expect(pack.isMultiEpisodePack, isTrue);
      expect(pack.coversEpisode(7), isTrue);
      expect(pack.coversEpisode(11), isFalse);
      expect(pack.fps, closeTo(23.976, 0.001));
      expect(pack.hearingImpaired, isFalse);
    });

    test('季包同时标首集与范围时，范围优先；显式整季没有范围时也不按首集过滤', () {
      final SubdlSubtitleRecord pack = parseSubdlSearchResponse(
        _searchBody.replaceFirst('"episode": 0', '"episode": 1'),
      ).subtitles[1];
      expect(pack.episode, 1);
      expect(pack.coversEpisode(2), isTrue);
      expect(pack.coversEpisode(10), isTrue);
      expect(pack.coversEpisode(11), isFalse);
      const SubdlSubtitleRecord full = SubdlSubtitleRecord(
        url: '/subtitle/full.zip',
        releaseName: 'Complete',
        language: 'en',
        episode: 1,
        fullSeason: true,
      );
      expect(full.coversEpisode(2), isTrue);
    });

    test('status:false surfaces as SubdlApiException with not-found flag', () {
      expect(
        () => parseSubdlSearchResponse(
          '{"status":false,"error":"Can\'t find any subtitles"}',
        ),
        throwsA(
          isA<SubdlApiException>().having(
            (SubdlApiException e) => e.isNotFound,
            'isNotFound',
            true,
          ),
        ),
      );
      expect(
        () => parseSubdlSearchResponse(
          '{"status":false,"statusCode":403,"error":"not_authorized"}',
        ),
        throwsA(
          isA<SubdlApiException>()
              .having(
                (SubdlApiException e) => e.isNotFound,
                'isNotFound',
                false,
              )
              .having((SubdlApiException e) => e.statusCode, 'statusCode', 403),
        ),
      );
      expect(() => parseSubdlSearchResponse('[]'), throwsFormatException);
    });
  });

  group('buildSubdlSearchQueries', () {
    test('tiers imdb → tmdb → film name with shared filters', () {
      final List<Map<String, String>> queries = buildSubdlSearchQueries(
        VideoSubtitleSearchRequest(
          media: _media(imdbId: '0944947', tmdbId: 1399, year: 2011),
          languages: const <String>['en', 'zh'],
          season: 1,
          episode: 3,
          page: 2,
        ),
      );
      expect(queries, hasLength(3));
      expect(queries[0]['imdb_id'], 'tt0944947', reason: '补 tt 前缀');
      expect(queries[0]['type'], 'tv');
      expect(queries[0]['season_number'], '1');
      expect(queries[0]['episode_number'], '3');
      expect(queries[0]['languages'], 'EN,ZH,ZH_BG');
      expect(queries[0]['subs_per_page'], '30');
      expect(queries[0]['page'], '2');
      expect(queries[0].containsKey('film_name'), isFalse);
      expect(queries[1]['tmdb_id'], '1399');
      expect(queries[1].containsKey('imdb_id'), isFalse);
      expect(queries[2]['film_name'], 'Game of Thrones');
      expect(queries[2]['year'], '2011');
    });

    test('movie kind sends type=movie; bare query sends no type', () {
      expect(
        buildSubdlSearchQueries(
          VideoSubtitleSearchRequest(
            media: _media(kind: VideoMetadataMediaKind.movie, imdbId: 'tt1'),
          ),
        ).first['type'],
        'movie',
      );
      final List<Map<String, String>> bare = buildSubdlSearchQueries(
        VideoSubtitleSearchRequest(query: 'Dune'),
      );
      expect(bare, hasLength(1));
      expect(bare.first['film_name'], 'Dune');
      expect(bare.first.containsKey('type'), isFalse);
      expect(bare.first.containsKey('page'), isFalse);
      expect(buildSubdlSearchQueries(VideoSubtitleSearchRequest()), isEmpty);
    });
  });

  group('SubdlClient.search', () {
    test(
      'sends api key as query and stops at the first tier with results',
      () async {
        final List<Uri> seen = <Uri>[];
        final SubdlClient client = SubdlClient(
          apiKey: ' secret ',
          client: MockClient((http.Request request) async {
            seen.add(request.url);
            expect(request.headers['user-agent'], isNot(contains('Hibiki')));
            expect(request.headers.containsKey('api-key'), isFalse);
            return http.Response(_searchBody, 200);
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt0944947', tmdbId: 1399),
                episode: 1,
              ),
            );
        expect(result.failures, isEmpty);
        expect(seen, hasLength(1), reason: 'imdb 命中后不再打 tmdb / 片名');
        expect(seen.single.host, 'api.subdl.com');
        expect(seen.single.path, '/api/v1/subtitles');
        expect(seen.single.queryParameters['api_key'], 'secret');
        expect(seen.single.queryParameters['imdb_id'], 'tt0944947');
        // 第 1 集：单集 E01 与整季包留下，E02 被剔除。
        final List<VideoSubtitleCandidate> items = result.items.toList();
        expect(items.map((VideoSubtitleCandidate c) => c.remoteId), <String>[
          '/subtitle/1-11.zip',
          '/subtitle/1-12.zip',
        ]);
        expect(items.first.providerId, 'subdl');
        expect(items.first.language, 'en');
        expect(items.first.hearingImpaired, isTrue);
        expect(items.first.collectionId, '1300025');
        expect(items.first.collectionLabel, 'Game of Thrones');
        expect(items.first.releaseName, 'Game.of.Thrones.S01E01.720p.BluRay');
        expect(items[1].language, 'zh');
        expect(items[1].season, 1);
      },
    );

    test(
      'falls through tiers on not-found and returns empty at the end',
      () async {
        int calls = 0;
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            calls++;
            return http.Response(
              '{"status":false,"error":"Can\'t find any subtitles"}',
              200,
            );
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt1', tmdbId: 2),
              ),
            );
        expect(result.failures, isEmpty);
        expect(result.items, isEmpty);
        expect(calls, 3);
      },
    );

    test('missing key never sends a request', () async {
      int calls = 0;
      final SubdlClient client = SubdlClient(
        apiKey: '  ',
        client: MockClient((http.Request request) async {
          calls++;
          return http.Response(_searchBody, 200);
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(VideoSubtitleSearchRequest(query: 'x'));
      expect(
        result.failures.single.kind,
        ExternalProviderFailureKind.unauthorized,
      );
      expect(calls, 0);
    });

    test(
      'HTTP 403 / 429 map to redacted failures and never fall through',
      () async {
        int calls = 0;
        Future<ExternalProviderFailure?> run(http.Response response) async {
          calls = 0;
          final SubdlClient client = SubdlClient(
            apiKey: 'k',
            client: MockClient((http.Request request) async {
              calls++;
              return response;
            }),
          );
          final ProviderBatchResult<VideoSubtitleCandidate> result =
              await client.search(
                VideoSubtitleSearchRequest(
                  media: _media(imdbId: 'tt1', tmdbId: 2),
                ),
              );
          return result.failures.singleOrNull;
        }

        final ExternalProviderFailure? unauthorized = await run(
          http.Response(
            '{"status":false,"statusCode":403,"error":"not_authorized"}',
            403,
          ),
        );
        expect(unauthorized?.kind, ExternalProviderFailureKind.unauthorized);
        expect(calls, 1, reason: '鉴权失败不得被片名兜底掩盖');
        expect(unauthorized?.message, isNot(contains('k=')));

        final ExternalProviderFailure? quota = await run(
          http.Response(
            '{"status":false,"error":"daily_limit"}',
            429,
            headers: <String, String>{'retry-after': '120'},
          ),
        );
        expect(quota?.kind, ExternalProviderFailureKind.quotaExceeded);
        expect(quota?.retryAfter, const Duration(seconds: 120));

        final ExternalProviderFailure? rate = await run(
          http.Response('{"status":false,"error":"rate_limit"}', 429),
        );
        expect(rate?.kind, ExternalProviderFailureKind.rateLimited);
        expect(rate?.retryable, isTrue);

        final ExternalProviderFailure? invalid = await run(
          http.Response('<html>', 200),
        );
        expect(invalid?.kind, ExternalProviderFailureKind.invalidResponse);
      },
    );

    test(
      'a network failure on one tier falls through to the next tier',
      () async {
        // 真实故障：IMDb 档 TLS 握手失败（HandshakeException 不经 IOClient 包装）
        // 时，此前整次搜索直接报「provider request failed」，片名档没机会查。
        final List<Uri> seen = <Uri>[];
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            seen.add(request.url);
            if (request.url.queryParameters.containsKey('imdb_id')) {
              throw const HandshakeException('connection reset');
            }
            return http.Response(_searchBody, 200);
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt0944947', tmdbId: 1399),
                episode: 1,
              ),
            );
        expect(result.failures, isEmpty);
        expect(result.items, hasLength(2));
        expect(seen, hasLength(2), reason: 'IMDb 档只发一次，失败就换 TMDB');
        expect(seen.last.queryParameters['tmdb_id'], '1399');
      },
    );

    test(
      'every tier failing on the network reports a network failure',
      () async {
        int calls = 0;
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            calls++;
            if (calls.isOdd) throw const HandshakeException('reset');
            throw const SocketException('unreachable');
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt1', tmdbId: 2),
                query: 'Some Show',
              ),
            );
        expect(calls, 3, reason: '三档各发一次，网络失败不原地重发');
        expect(result.items, isEmpty);
        expect(
          result.failures.single.kind,
          ExternalProviderFailureKind.network,
        );
        expect(result.failures.single.retryable, isTrue);
      },
    );

    test(
      'preferred languages get their own query merged ahead of all languages',
      () async {
        // 全部语言的第一页没装下全部条目、里面没有日语；按日语另查才拿得到。
        const String jaBody = '''
{"status": true,
 "results": [{"sd_id": 1300025, "type": "tv", "name": "Game of Thrones"}],
 "subtitles": [
   {"release_name": "GoT.S01E01.ja", "url": "/subtitle/9-1.zip",
    "season": 1, "episode": 1, "language": "JA"},
   {"release_name": "Game.of.Thrones.S01E01.720p.BluRay",
    "url": "/subtitle/1-11.zip", "season": 1, "episode": 1,
    "language": "EN"}
 ]}
''';
        final List<Uri> seen = <Uri>[];
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            seen.add(request.url);
            return http.Response(
              request.url.queryParameters['languages'] == 'JA'
                  ? jaBody
                  : _truncatedSearchBody,
              200,
            );
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt0944947'),
                episode: 1,
                preferredLanguages: const <String>['ja'],
              ),
            );
        expect(result.failures, isEmpty);
        expect(seen.map((Uri u) => u.queryParameters['languages']), <String?>[
          null,
          'JA',
        ], reason: '先查全部语言，页截断了才补查首选语言');
        expect(
          result.items.map((VideoSubtitleCandidate c) => c.remoteId),
          <String>[
            '/subtitle/9-1.zip',
            '/subtitle/1-11.zip',
            '/subtitle/1-12.zip',
          ],
          reason: '首选语言在前，两轮重复的同一条只留一次',
        );
      },
    );

    test(
      'preferred-language request failing while all-language succeeds is reported, not swallowed',
      () async {
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            if (request.url.queryParameters['languages'] == 'JA') {
              return http.Response('{}', 500);
            }
            return http.Response(_truncatedSearchBody, 200);
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt0944947'),
                episode: 1,
                preferredLanguages: const <String>['ja'],
              ),
            );
        expect(result.items, isNotEmpty);
        expect(result.failures, hasLength(1));
        expect(result.isPartial, isTrue);
      },
    );

    test('a network failure is reported after a single request', () async {
      // 握手失败出在链路上，客户端修不了：只发一次、原样报出去（retryable），
      // 不原地重发把失败藏起来、把额度翻倍。
      int calls = 0;
      final SubdlClient client = SubdlClient(
        apiKey: 'k',
        client: MockClient((http.Request request) async {
          calls++;
          throw const HandshakeException('reset');
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(
            VideoSubtitleSearchRequest(
              media: _media(imdbId: 'tt0944947'),
              episode: 1,
            ),
          );
      expect(calls, 2, reason: 'IMDb 档 + 片名档各一次，都不原地重发');
      expect(result.items, isEmpty);
      expect(result.failures.single.kind, ExternalProviderFailureKind.network);
      expect(result.failures.single.retryable, isTrue);
    });

    test('timeouts are reported after a single request per tier', () async {
      int calls = 0;
      final SubdlClient client = SubdlClient(
        apiKey: 'k',
        requestTimeout: const Duration(milliseconds: 20),
        client: MockClient((http.Request request) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return http.Response(_searchBody, 200);
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(VideoSubtitleSearchRequest(media: _media(imdbId: 'tt1')));
      expect(calls, 2, reason: 'IMDb 档 + 片名档各一次');
      expect(result.failures.single.kind, ExternalProviderFailureKind.timeout);
    });

    test(
      'a page holding every entry needs no preferred-language request',
      () async {
        // 页没截断：全部语言那一页已含首选语言的全部条目，补查只是白花额度。
        final List<Uri> seen = <Uri>[];
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            seen.add(request.url);
            return http.Response(_searchBody, 200);
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt0944947'),
                preferredLanguages: const <String>['ja'],
              ),
            );
        expect(seen, hasLength(1));
        expect(seen.single.queryParameters.containsKey('languages'), isFalse);
        expect(result.items, isNotEmpty);
        expect(result.failures, isEmpty);
      },
    );

    test(
      'a tier without results costs one request even with preferred languages',
      () async {
        final List<Uri> seen = <Uri>[];
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            seen.add(request.url);
            return http.Response(
              '{"status": false, "error": "can\'t find movie or tv"}',
              200,
            );
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt1', tmdbId: 2),
                query: 'Some Show',
                preferredLanguages: const <String>['ja'],
              ),
            );
        expect(seen, hasLength(3), reason: 'IMDb / TMDB / 片名各一次');
        expect(result.items, isEmpty);
        expect(result.failures, isEmpty);
      },
    );

    test('the two requests of a tier never overlap on the wire', () async {
      // 并行会在冷连接池上同时开两条连接、各握手一次；串行复用同一条长连接。
      int inFlight = 0;
      int maxInFlight = 0;
      final SubdlClient client = SubdlClient(
        apiKey: 'k',
        client: MockClient((http.Request request) async {
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          inFlight--;
          return http.Response(_truncatedSearchBody, 200);
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(
            VideoSubtitleSearchRequest(
              media: _media(imdbId: 'tt0944947'),
              preferredLanguages: const <String>['ja'],
            ),
          );
      expect(maxInFlight, 1);
      expect(result.items, isNotEmpty);
    });

    test(
      'a rate-limited preferred-language request keeps the results already found',
      () async {
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            if (request.url.queryParameters['languages'] == 'JA') {
              return http.Response('{}', 429);
            }
            return http.Response(_truncatedSearchBody, 200);
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt0944947'),
                preferredLanguages: const <String>['ja'],
              ),
            );
        expect(result.items, isNotEmpty);
        expect(
          result.failures.single.kind,
          ExternalProviderFailureKind.rateLimited,
        );
        expect(result.isPartial, isTrue);
      },
    );

    test('isSubtitleSearchPageTruncated', () {
      expect(
        isSubtitleSearchPageTruncated(returned: 30, page: 1, pageSize: 30),
        isTrue,
        reason: '装满了',
      );
      expect(
        isSubtitleSearchPageTruncated(
          returned: 30,
          page: 1,
          totalPages: 1,
          pageSize: 30,
        ),
        isTrue,
        reason: '装满时不靠总页数下「没截断」的结论',
      );
      expect(
        isSubtitleSearchPageTruncated(returned: 3, page: 1, pageSize: 30),
        isFalse,
      );
      expect(
        isSubtitleSearchPageTruncated(
          returned: 3,
          page: 1,
          totalPages: 2,
          pageSize: 30,
        ),
        isTrue,
      );
      expect(
        isSubtitleSearchPageTruncated(returned: 3, page: 2, totalPages: 2),
        isFalse,
      );
      expect(
        isSubtitleSearchPageTruncated(returned: 3, page: 1),
        isTrue,
        reason: '什么都不知道时证明不了全在这一页',
      );
    });

    test(
      'preferred languages are ignored under a hard language filter',
      () async {
        final List<Uri> seen = <Uri>[];
        final SubdlClient client = SubdlClient(
          apiKey: 'k',
          client: MockClient((http.Request request) async {
            seen.add(request.url);
            return http.Response(_searchBody, 200);
          }),
        );
        await client.search(
          VideoSubtitleSearchRequest(
            media: _media(imdbId: 'tt0944947'),
            languages: const <String>['en'],
            preferredLanguages: const <String>['ja'],
          ),
        );
        expect(seen, hasLength(1));
        expect(seen.single.queryParameters['languages'], 'EN');
      },
    );
  });

  group('extractSubdlSubtitles / pickSubdlSubtitle', () {
    test('unzips text subtitles and skips AppleDouble / non-text entries', () {
      final List<SubdlExtractedSubtitle> files = extractSubdlSubtitles(
        _zip(<String, String>{
          '__MACOSX/._a.srt': 'junk',
          'sub/._b.srt': 'junk',
          'readme.txt': 'notes',
          'Show.S01E01.srt': '1\n00:00:00,000 --> 00:00:01,000\nhi\n',
          'Show.S01E02.ass': '[Script Info]',
        }),
        fallbackFileName: 'x.srt',
      );
      expect(files.map((SubdlExtractedSubtitle f) => f.fileName), <String>[
        'Show.S01E01.srt',
        'Show.S01E02.ass',
      ]);
      expect(utf8.decode(files.first.bytes), contains('hi'));
    });

    test('raw subtitle body passes through with the fallback name', () {
      final List<SubdlExtractedSubtitle> files = extractSubdlSubtitles(
        Uint8List.fromList(utf8.encode('1\n00:00:00,000 --> 00:00:01,000\n')),
        fallbackFileName: 'release.srt',
      );
      expect(files.single.fileName, 'release.srt');
    });

    test('RAR disguised as zip is reported as unsupported, not saved', () {
      expect(
        () => extractSubdlSubtitles(
          Uint8List.fromList(<int>[0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]),
          fallbackFileName: 'x.srt',
        ),
        throwsA(
          isA<ExternalProviderFailure>().having(
            (ExternalProviderFailure f) => f.kind,
            'kind',
            ExternalProviderFailureKind.unsupported,
          ),
        ),
      );
    });

    test('picks the wanted episode from a season pack', () {
      final List<SubdlExtractedSubtitle> files = <SubdlExtractedSubtitle>[
        for (int i = 1; i <= 3; i++)
          SubdlExtractedSubtitle(
            fileName: 'Show.S01E0$i.srt',
            bytes: Uint8List(0),
          ),
      ];
      expect(pickSubdlSubtitle(files, episode: 2)?.fileName, 'Show.S01E02.srt');
      expect(
        pickSubdlSubtitle(files, episode: 9)?.fileName,
        'Show.S01E01.srt',
        reason: '匹配不到退回第一个',
      );
      expect(
        pickSubdlSubtitle(files, episode: 9, multiEpisodePack: true),
        isNull,
      );
      expect(pickSubdlSubtitle(files)?.fileName, 'Show.S01E01.srt');
      expect(pickSubdlSubtitle(const <SubdlExtractedSubtitle>[]), isNull);
    });
  });

  group('SubdlClient.download', () {
    test(
      'fetches the zip anonymously from dl.subdl.com and unpacks it',
      () async {
        final List<http.BaseRequest> seen = <http.BaseRequest>[];
        final SubdlClient client = SubdlClient(
          apiKey: 'secret',
          client: MockClient((http.Request request) async {
            seen.add(request);
            if (request.url.host == 'api.subdl.com') {
              return http.Response(
                _searchBody.replaceFirst('"episode": 0', '"episode": 1'),
                200,
              );
            }
            expect(
              request.url.toString(),
              'https://dl.subdl.com/subtitle/1-12.zip',
            );
            expect(request.url.queryParameters.containsKey('api_key'), isFalse);
            expect(request.headers.containsKey('cookie'), isFalse);
            return http.Response.bytes(
              _zip(<String, String>{
                'GoT.S01E01.srt': 'ep1',
                'GoT.S01E02.srt': 'ep2',
              }),
              200,
              headers: <String, String>{'content-type': 'application/zip'},
            );
          }),
        );
        final ProviderBatchResult<VideoSubtitleCandidate> result = await client
            .search(
              VideoSubtitleSearchRequest(
                media: _media(imdbId: 'tt0944947'),
                episode: 2,
              ),
            );
        // 第 2 集：E02 单集 + 整季包；挑整季包验证包内按集号选文件。
        final VideoSubtitleCandidate pack = result.items.firstWhere(
          (VideoSubtitleCandidate c) => c.remoteId.endsWith('12.zip'),
        );
        expect(pack.isArchivePack, isTrue);
        expect(pack.episode, isNull);
        final VideoSubtitleDownload download = await client.download(pack);
        expect(download.archiveEntries, hasLength(2));
        expect(download.fileName, 'GoT.S01E02.srt');
        expect(utf8.decode(download.bytes), 'ep2');
        expect(download.language, 'zh');
        expect(seen, hasLength(2));
      },
    );

    test('rejects candidates from other providers', () async {
      final SubdlClient client = SubdlClient(
        apiKey: 'k',
        client: MockClient((_) async => http.Response('', 500)),
      );
      expect(
        () => client.download(_ForeignCandidate()),
        throwsA(
          isA<ExternalProviderFailure>().having(
            (ExternalProviderFailure f) => f.kind,
            'kind',
            ExternalProviderFailureKind.unsupported,
          ),
        ),
      );
    });

    test('download does not spend probe budget', () {
      expect(
        SubdlClient(
          apiKey: 'k',
          client: MockClient((_) async => http.Response('', 500)),
        ).allowsFreeProbeDownload,
        isFalse,
      );
    });
  });
}

class _ForeignCandidate extends VideoSubtitleCandidate {
  _ForeignCandidate()
    : super(
        providerId: 'other',
        remoteId: '1',
        fileName: 'a.srt',
        language: 'en',
        providerPriority: 1,
      );
}
