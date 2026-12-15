import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';

void main() {
  late String originalEmbeddedKey;
  setUp(() {
    originalEmbeddedKey = OpenSubtitlesConfig.embeddedApiKey;
    OpenSubtitlesConfig.embeddedApiKey = '';
  });
  tearDown(() {
    OpenSubtitlesConfig.embeddedApiKey = originalEmbeddedKey;
  });

  test('embedded application key stays out of configuration exports', () {
    OpenSubtitlesConfig.embeddedApiKey = 'app-test-key';
    final OpenSubtitlesConfig config = OpenSubtitlesConfig(apiKey: '');
    expect(config.effectiveApiKey, 'app-test-key');
    expect(config.toJson()['apiKey'], '');
    expect(config.toJson().toString(), isNot(contains('app-test-key')));
    expect(
      OpenSubtitlesConfig(apiKey: ' user-key ').effectiveApiKey,
      'user-key',
    );
    expect(OpenSubtitlesConfig.fromJson(config.toJson()).apiKey, '');
    expect(
      OpenSubtitlesConfig(apiKey: '', userAgent: 'Hibiki v1').userAgent,
      'FushiPlayer v1',
    );
    expect(
      OpenSubtitlesConfig(apiKey: '', userAgent: 'Custom v2').userAgent,
      'Custom v2',
    );
  });

  test(
    'enabled client sends app key but disabled client sends no requests',
    () async {
      OpenSubtitlesConfig.embeddedApiKey = 'app-test-key';
      int requests = 0;
      final MockClient transport = MockClient((http.Request request) async {
        requests++;
        expect(request.headers['api-key'], 'app-test-key');
        expect(request.headers['user-agent'], 'FushiPlayer v1');
        return http.Response('{"data":[]}', 200);
      });
      final OpenSubtitlesClient enabled = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: ''),
        client: transport,
      );
      await enabled.search(VideoSubtitleSearchRequest(query: 'Test'));
      expect(requests, greaterThan(0));
      final int beforeDisabled = requests;
      final OpenSubtitlesClient disabled = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: '', enabled: false),
        client: transport,
      );
      await disabled.search(VideoSubtitleSearchRequest(query: 'Test'));
      expect(requests, beforeDisabled);
    },
  );

  test('bundled application key never goes to a custom API endpoint', () async {
    OpenSubtitlesConfig.embeddedApiKey = 'app-test-key';
    int requests = 0;
    final OpenSubtitlesConfig config = OpenSubtitlesConfig(
      apiKey: '',
      baseUrl: Uri.parse('https://custom.example/api/v1'),
    );
    final OpenSubtitlesClient client = OpenSubtitlesClient(
      config: config,
      client: MockClient((request) async {
        requests++;
        return http.Response('{"data":[]}', 200);
      }),
    );
    expect(config.effectiveApiKey, isEmpty);
    await client.search(VideoSubtitleSearchRequest(query: 'Test'));
    expect(requests, 0);
    expect(
      OpenSubtitlesConfig(
        apiKey: 'custom-key',
        baseUrl: Uri.parse('https://custom.example/api/v1'),
      ).effectiveApiKey,
      'custom-key',
    );
  });

  test('config codec persists credentials but toString redacts them', () {
    final OpenSubtitlesConfig config = OpenSubtitlesConfig.fromJson(
      <String, Object?>{
        'apiKey': 'api-secret',
        'username': 'user',
        'password': 'password-secret',
      },
    );
    expect(config.toJson()['apiKey'], 'api-secret');
    expect(config.toJson(includeSecrets: false), isNot(contains('apiKey')));
    expect(config.toJson(includeSecrets: false), isNot(contains('password')));
    expect(config.toString(), isNot(contains('api-secret')));
    expect(config.toString(), isNot(contains('password-secret')));
  });

  test('optional login, search and temporary-link download', () async {
    int loginCalls = 0;
    final MockClient httpClient = MockClient((http.Request request) async {
      if (request.url.path.endsWith('/login')) {
        loginCalls++;
        expect(jsonDecode(request.body)['password'], 'password-secret');
        return http.Response(
          jsonEncode(<String, Object?>{
            'token': 'login-token',
            'base_url': 'http://localhost/api/v1',
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/subtitles')) {
        expect(request.headers['api-key'], 'api-secret');
        expect(request.headers['authorization'], 'Bearer login-token');
        expect(request.url.queryParameters['season_number'], '1');
        expect(request.url.queryParameters['episode_number'], '2');
        expect(request.url.queryParameters['parent_tmdb_id'], '123');
        expect(request.url.queryParameters['tmdb_id'], isNull);
        expect(
          request.url.queryParameters['query'],
          isNull,
          reason: 'ID lookup must not be mixed with a title lookup',
        );
        return http.Response(jsonEncode(_searchResponse), 200);
      }
      if (request.url.path.endsWith('/download')) {
        expect(request.headers['authorization'], 'Bearer login-token');
        expect(jsonDecode(request.body)['file_id'], 77);
        return http.Response(
          jsonEncode(<String, Object?>{
            'link': 'http://localhost/temp/subtitle',
            'file_name': 'downloaded.ja.srt',
            'remaining': 4,
          }),
          200,
        );
      }
      if (request.url.path == '/temp/subtitle') {
        expect(request.headers['authorization'], isNull);
        expect(request.headers['api-key'], isNull);
        return http.Response('1\n00:00:00,000 --> 00:00:01,000\nhello\n', 200);
      }
      return http.Response('not found', 404);
    });
    final OpenSubtitlesClient client = OpenSubtitlesClient(
      config: OpenSubtitlesConfig(
        apiKey: 'api-secret',
        username: 'user',
        password: 'password-secret',
        baseUrl: Uri.parse('http://localhost/api/v1'),
      ),
      client: httpClient,
      closesClient: false,
    );

    final ProviderBatchResult<VideoSubtitleCandidate> result = await client
        .search(
          VideoSubtitleSearchRequest(
            media: VideoMediaReference(
              providerId: 'tmdb',
              mediaId: '123',
              mediaKind: VideoMetadataMediaKind.tv,
              discoveryCategory: VideoDiscoveryCategory.tv,
              title: 'Test Show',
              season: 1,
              episode: 2,
              tmdbId: 123,
            ),
            languages: <String>['ja'],
          ),
        );

    expect(result.failures, isEmpty);
    expect(result.items, hasLength(1));
    expect(loginCalls, 1);
    final VideoSubtitleDownload download = await client.download(
      result.items.single,
    );
    expect(download.fileName, 'downloaded.ja.srt');
    expect(utf8.decode(download.bytes), contains('hello'));
    expect(client.quotaRemaining, 4);
  });

  test('maps quota response without exposing response secrets', () async {
    final OpenSubtitlesClient client = OpenSubtitlesClient(
      config: OpenSubtitlesConfig(
        apiKey: 'api-secret',
        baseUrl: Uri.parse('http://localhost/api/v1'),
      ),
      client: MockClient((http.Request request) async {
        return http.Response(
          '{"remaining":0,"token":"response-secret"}',
          429,
          headers: <String, String>{'retry-after': '60'},
        );
      }),
      closesClient: false,
    );

    final ProviderBatchResult<VideoSubtitleCandidate> result = await client
        .search(VideoSubtitleSearchRequest(query: 'Test'));

    expect(
      result.failures.single.kind,
      ExternalProviderFailureKind.quotaExceeded,
    );
    expect(result.failures.single.retryAfter, const Duration(seconds: 60));
    expect(
      result.failures.single.toString(),
      isNot(contains('response-secret')),
    );
  });

  test(
    'temporary file follows a safe redirect without forwarding API auth',
    () async {
      int temporaryRequests = 0;
      final _RoutingStreamClient httpClient = _RoutingStreamClient((
        http.BaseRequest request,
      ) async {
        if (request.url.path.endsWith('/subtitles')) {
          return _jsonStreamedResponse(_searchResponse);
        }
        if (request.url.path.endsWith('/download')) {
          return _jsonStreamedResponse(<String, Object?>{
            'link': 'https://download.example/start?token=temporary-secret',
          });
        }
        temporaryRequests++;
        expect(request.headers['api-key'], isNull);
        expect(request.headers['authorization'], isNull);
        expect(request.headers['cookie'], isNull);
        if (request.url.host == 'download.example') {
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            302,
            headers: const <String, String>{
              'location': 'https://cdn.example/subtitle?sig=cdn-secret',
            },
          );
        }
        expect(request.url.host, 'cdn.example');
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('subtitle')),
          200,
        );
      });
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(
          apiKey: 'api-secret',
          baseUrl: Uri.parse('http://localhost/api/v1'),
        ),
        client: httpClient,
        closesClient: false,
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(VideoSubtitleSearchRequest(query: 'Test'));

      final VideoSubtitleDownload download = await client.download(
        result.items.single,
      );

      expect(utf8.decode(download.bytes), 'subtitle');
      expect(temporaryRequests, 2);
    },
  );

  test(
    'temporary file rejects an unsafe redirect without leaking its query',
    () async {
      int evilRequests = 0;
      final _RoutingStreamClient httpClient = _RoutingStreamClient((
        http.BaseRequest request,
      ) async {
        if (request.url.path.endsWith('/subtitles')) {
          return _jsonStreamedResponse(_searchResponse);
        }
        if (request.url.path.endsWith('/download')) {
          return _jsonStreamedResponse(<String, Object?>{
            'link': 'https://download.example/start?token=temporary-secret',
          });
        }
        if (request.url.host == 'evil.example') {
          evilRequests++;
          fail('an unsafe redirect target must not receive a request');
        }
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          302,
          headers: const <String, String>{
            'location': 'http://evil.example/file?sig=redirect-secret',
          },
        );
      });
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(
          apiKey: 'api-secret',
          baseUrl: Uri.parse('http://localhost/api/v1'),
        ),
        client: httpClient,
        closesClient: false,
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(VideoSubtitleSearchRequest(query: 'Test'));

      Object? failure;
      try {
        await client.download(result.items.single);
        fail('the unsafe redirect must fail');
      } on Object catch (error) {
        failure = error;
      }

      expect(evilRequests, 0);
      expect(failure, isA<ExternalProviderFailure>());
      expect(failure.toString(), isNot(contains('temporary-secret')));
      expect(failure.toString(), isNot(contains('redirect-secret')));
    },
  );

  test('temporary file stops a redirect loop after revisiting a URL', () async {
    int temporaryRequests = 0;
    final _RoutingStreamClient httpClient = _RoutingStreamClient((
      http.BaseRequest request,
    ) async {
      if (request.url.path.endsWith('/subtitles')) {
        return _jsonStreamedResponse(_searchResponse);
      }
      if (request.url.path.endsWith('/download')) {
        return _jsonStreamedResponse(<String, Object?>{
          'link': 'https://download.example/a',
        });
      }
      temporaryRequests++;
      return http.StreamedResponse(
        const Stream<List<int>>.empty(),
        302,
        headers: <String, String>{
          'location': request.url.path == '/a'
              ? 'https://download.example/b'
              : 'https://download.example/a',
        },
      );
    });
    final OpenSubtitlesClient client = OpenSubtitlesClient(
      config: OpenSubtitlesConfig(
        apiKey: 'api-secret',
        baseUrl: Uri.parse('http://localhost/api/v1'),
      ),
      client: httpClient,
      closesClient: false,
    );
    final ProviderBatchResult<VideoSubtitleCandidate> result = await client
        .search(VideoSubtitleSearchRequest(query: 'Test'));

    await expectLater(
      client.download(result.items.single),
      throwsA(
        isA<ExternalProviderFailure>().having(
          (ExternalProviderFailure failure) => failure.kind,
          'kind',
          ExternalProviderFailureKind.invalidResponse,
        ),
      ),
    );
    expect(temporaryRequests, 2);
  });

  test(
    'temporary file is capped while streaming and cancels immediately',
    () async {
      int emittedChunks = 0;
      final Uint8List chunk = Uint8List(1024 * 1024);
      final _RoutingStreamClient httpClient = _RoutingStreamClient((
        http.BaseRequest request,
      ) async {
        if (request.url.path.endsWith('/subtitles')) {
          return _jsonStreamedResponse(_searchResponse);
        }
        if (request.url.path.endsWith('/download')) {
          return _jsonStreamedResponse(<String, Object?>{
            'link': 'https://download.example/subtitle',
          });
        }
        final Stream<List<int>> stream =
            Stream<List<int>>.fromIterable(
              List<List<int>>.filled(66, chunk),
            ).map((List<int> value) {
              emittedChunks++;
              return value;
            });
        return http.StreamedResponse(stream, 200);
      });
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(
          apiKey: 'api-secret',
          baseUrl: Uri.parse('http://localhost/api/v1'),
        ),
        client: httpClient,
        closesClient: false,
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(VideoSubtitleSearchRequest(query: 'Test'));

      await expectLater(
        client.download(result.items.single),
        throwsA(
          isA<ExternalProviderFailure>().having(
            (ExternalProviderFailure failure) => failure.kind,
            'kind',
            ExternalProviderFailureKind.invalidResponse,
          ),
        ),
      );
      expect(
        emittedChunks,
        65,
        reason: 'the 65th MiB crosses the cap; chunk 66 stays unread',
      );
    },
  );

  group('语言码归一（BUG-1846）', () {
    test('大类 zh 展开成 OpenSubtitles 真有的地区码', () {
      // 官方语言表（/infos/languages，105 个码）里没有裸 zh，只有 zh-cn/zh-tw/zh-ca：
      // 原样发过去中文字幕恒定搜不到。
      expect(normalizeOpenSubtitlesLanguages(<String>['zh']), <String>[
        'zh-cn',
        'zh-tw',
      ]);
      expect(normalizeOpenSubtitlesLanguages(<String>['pt']), <String>[
        'pt-br',
        'pt-pt',
      ]);
    });

    test('本来就有裸码的语言原样透传', () {
      expect(normalizeOpenSubtitlesLanguages(<String>['ja']), <String>['ja']);
      expect(normalizeOpenSubtitlesLanguages(<String>['en', 'ko']), <String>[
        'en',
        'ko',
      ]);
    });

    test('未登记的码交给服务端裁决，不在客户端丢弃', () {
      expect(normalizeOpenSubtitlesLanguages(<String>['sv', 'zz-qq']), <String>[
        'sv',
        'zz-qq',
      ]);
    });

    test('去重、去空、小写化，并排序', () {
      // API 对未规范化的 query 会 301 到规范 URL；排好序省掉这次多余往返。
      expect(
        normalizeOpenSubtitlesLanguages(<String>['ZH', ' ja ', '', 'zh', 'ja']),
        <String>['ja', 'zh-cn', 'zh-tw'],
      );
    });

    test('搜索请求真的带上归一后的语言码', () async {
      final List<Map<String, String>> queries = <Map<String, String>>[];
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(
          apiKey: 'api-secret',
          baseUrl: Uri.parse('http://localhost/api/v1'),
        ),
        client: MockClient((http.Request request) async {
          queries.add(request.url.queryParameters);
          return http.Response(
            jsonEncode(<String, Object?>{'data': <Object?>[]}),
            200,
          );
        }),
        closesClient: false,
      );

      await client.search(
        VideoSubtitleSearchRequest(query: '最愛', languages: <String>['zh']),
      );

      expect(
        queries.single['languages'],
        'zh-cn,zh-tw',
        reason: '裸 zh 发过去等于放弃全部中文字幕',
      );
    });
  });

  test(
    'does not issue an unbounded search with only language filters',
    () async {
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(
          apiKey: 'api-secret',
          baseUrl: Uri.parse('http://localhost/api/v1'),
        ),
        client: MockClient((http.Request request) async {
          fail('network must not be called for an unbounded search');
        }),
        closesClient: false,
      );

      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(VideoSubtitleSearchRequest(languages: <String>['ja']));

      expect(
        result.failures.single.kind,
        ExternalProviderFailureKind.unsupported,
      );
    },
  );

  test(
    'falls back in separate hash, IMDb, TMDB, then title requests',
    () async {
      final List<Map<String, String>> queries = <Map<String, String>>[];
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(
          apiKey: 'api-secret',
          baseUrl: Uri.parse('http://localhost/api/v1'),
        ),
        client: MockClient((http.Request request) async {
          queries.add(Map<String, String>.of(request.url.queryParameters));
          return http.Response(
            jsonEncode(queries.length == 4 ? _searchResponse : _emptySearch),
            200,
          );
        }),
        closesClient: false,
      );

      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(
            VideoSubtitleSearchRequest(
              media: VideoMediaReference(
                providerId: 'tmdb',
                mediaId: '123',
                mediaKind: VideoMetadataMediaKind.tv,
                discoveryCategory: VideoDiscoveryCategory.tv,
                title: 'Test Show',
                year: 2024,
                season: 1,
                episode: 2,
                imdbId: 'tt7654321',
                tmdbId: 123,
              ),
              languages: <String>['ja', 'zh'],
              page: 3,
              fingerprint: const LocalVideoFingerprint(
                fileSize: 987654321,
                openSubtitlesMovieHash: 'abcdef0123456789',
              ),
            ),
          );

      expect(result.failures, isEmpty);
      expect(result.items, hasLength(1));
      expect(queries, hasLength(4));
      expect(queries[0], containsPair('moviehash', 'abcdef0123456789'));
      expect(queries[0], containsPair('moviebytesize', '987654321'));
      expect(queries[0], isNot(contains('parent_imdb_id')));
      expect(queries[0], isNot(contains('parent_tmdb_id')));
      expect(queries[0], isNot(contains('query')));

      expect(queries[1], containsPair('parent_imdb_id', '7654321'));
      expect(queries[1], containsPair('season_number', '1'));
      expect(queries[1], containsPair('episode_number', '2'));
      expect(queries[1], isNot(contains('parent_tmdb_id')));
      expect(queries[1], isNot(contains('query')));

      expect(queries[2], containsPair('parent_tmdb_id', '123'));
      expect(queries[2], isNot(contains('parent_imdb_id')));
      expect(queries[2], isNot(contains('query')));

      expect(queries[3], containsPair('query', 'Test Show'));
      expect(queries[3], containsPair('year', '2024'));
      expect(queries[3], containsPair('season_number', '1'));
      expect(queries[3], containsPair('episode_number', '2'));
      expect(queries[3], isNot(contains('parent_imdb_id')));
      expect(queries[3], isNot(contains('parent_tmdb_id')));
      for (final Map<String, String> query in queries) {
        expect(query['page'], '3');
        // BUG-1846：入参仍是 Fushi 的大类码 ja/zh，但发出去必须是 OpenSubtitles
        // 认得的 BCP-47——它的语言表里没有裸 zh。旧断言锁的正是那个缺陷行为。
        expect(query['languages'], 'ja,zh-cn,zh-tw');
      }
    },
  );

  for (final ({
        String name,
        int status,
        String body,
        ExternalProviderFailureKind kind,
      })
      testCase
      in <
        ({
          String name,
          int status,
          String body,
          ExternalProviderFailureKind kind,
        })
      >[
        (
          name: 'authentication',
          status: 401,
          body: '{}',
          kind: ExternalProviderFailureKind.unauthorized,
        ),
        (
          name: 'rate limit',
          status: 429,
          body: '{"remaining":5}',
          kind: ExternalProviderFailureKind.rateLimited,
        ),
        (
          name: 'quota',
          status: 429,
          body: '{"remaining":0}',
          kind: ExternalProviderFailureKind.quotaExceeded,
        ),
      ]) {
    test('${testCase.name} failure stops precise-to-broad fallback', () async {
      int searchCalls = 0;
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(
          apiKey: 'api-secret',
          baseUrl: Uri.parse('http://localhost/api/v1'),
        ),
        client: MockClient((http.Request request) async {
          searchCalls++;
          return http.Response(testCase.body, testCase.status);
        }),
        closesClient: false,
      );

      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(
            VideoSubtitleSearchRequest(
              media: VideoMediaReference(
                providerId: 'tmdb',
                mediaId: '123',
                mediaKind: VideoMetadataMediaKind.movie,
                discoveryCategory: VideoDiscoveryCategory.movie,
                title: 'Test Movie',
                year: 2024,
                imdbId: 'tt7654321',
                tmdbId: 123,
              ),
              fingerprint: const LocalVideoFingerprint(
                fileSize: 1234,
                openSubtitlesMovieHash: 'abcdef0123456789',
              ),
            ),
          );

      expect(searchCalls, 1);
      expect(result.items, isEmpty);
      expect(result.failures.single.kind, testCase.kind);
    });
  }

  group('preferredLanguages 补查（与 SubDL 同类：单页混全部语言）', () {
    String body(int id, String lang, {int? totalPages}) =>
        jsonEncode(<String, Object?>{
          if (totalPages != null) 'total_pages': totalPages,
          'data': <Object?>[
            <String, Object?>{
              'attributes': <String, Object?>{
                'language': lang,
                'files': <Object?>[
                  <String, Object?>{'file_id': id, 'file_name': '$id.srt'},
                ],
              },
            },
          ],
        });

    test('命中档再按想要的语言补查一轮并按 file_id 去重', () async {
      final List<Uri> seen = <Uri>[];
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: 'k'),
        client: MockClient((http.Request request) async {
          seen.add(request.url);
          return http.Response(
            request.url.queryParameters.containsKey('languages')
                ? body(2, 'ja')
                : body(1, 'en'),
            200,
          );
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(
            VideoSubtitleSearchRequest(
              query: 'Test',
              preferredLanguages: const <String>['ja'],
            ),
          );
      expect(result.failures, isEmpty);
      expect(result.items, hasLength(2));
      expect(seen, hasLength(2));
      expect(seen.last.queryParameters['languages'], isNotEmpty);
    });

    test('补查失败不吞：带着结果一起报出去', () async {
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: 'k'),
        client: MockClient((http.Request request) async {
          if (request.url.queryParameters.containsKey('languages')) {
            return http.Response('{}', 500);
          }
          return http.Response(body(1, 'en'), 200);
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(
            VideoSubtitleSearchRequest(
              query: 'Test',
              preferredLanguages: const <String>['ja'],
            ),
          );
      expect(result.items, hasLength(1));
      expect(result.failures, hasLength(1));
      expect(result.isPartial, isTrue);
    });

    test('服务端报了只有一页：全部语言那页已是全集，不补查', () async {
      int calls = 0;
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: 'k'),
        client: MockClient((http.Request request) async {
          calls++;
          return http.Response(body(1, 'en', totalPages: 1), 200);
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(
            VideoSubtitleSearchRequest(
              query: 'Test',
              preferredLanguages: const <String>['ja'],
            ),
          );
      expect(result.items, hasLength(1));
      expect(calls, 1);
    });

    test('服务端报了还有下一页：补查', () async {
      int calls = 0;
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: 'k'),
        client: MockClient((http.Request request) async {
          calls++;
          return http.Response(body(1, 'en', totalPages: 3), 200);
        }),
      );
      await client.search(
        VideoSubtitleSearchRequest(
          query: 'Test',
          preferredLanguages: const <String>['ja'],
        ),
      );
      expect(calls, 2);
    });

    test('网络失败的请求只发一次，不原地重发', () async {
      int calls = 0;
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: 'k'),
        client: MockClient((http.Request request) async {
          calls++;
          throw const HandshakeException('reset');
        }),
      );
      final ProviderBatchResult<VideoSubtitleCandidate> result = await client
          .search(VideoSubtitleSearchRequest(query: 'Test'));
      expect(calls, 1);
      expect(result.failures.single.kind, ExternalProviderFailureKind.network);
      expect(result.failures.single.retryable, isTrue);
    });

    test('硬语言过滤下不补查', () async {
      int calls = 0;
      final OpenSubtitlesClient client = OpenSubtitlesClient(
        config: OpenSubtitlesConfig(apiKey: 'k'),
        client: MockClient((http.Request request) async {
          calls++;
          return http.Response(body(1, 'en'), 200);
        }),
      );
      await client.search(
        VideoSubtitleSearchRequest(
          query: 'Test',
          languages: const <String>['en'],
          preferredLanguages: const <String>['ja'],
        ),
      );
      expect(calls, 1);
    });
  });

  test('B1：解析 upload_date / ai_translated / from_trusted（版本卡信号）', () {
    final List<OpenSubtitlesSearchRecord> records =
        parseOpenSubtitlesSearchResponse(
          jsonEncode(<String, Object?>{
            'data': <Object?>[
              <String, Object?>{
                'attributes': <String, Object?>{
                  'language': 'en',
                  'upload_date': '2026-08-02T03:04:05Z',
                  'ai_translated': true,
                  'from_trusted': true,
                  'files': <Object?>[
                    <String, Object?>{'file_id': 1, 'file_name': 'a.srt'},
                  ],
                },
              },
            ],
          }),
        );
    final OpenSubtitlesSearchRecord record = records.single;
    expect(
      record.uploadedAtMs,
      DateTime.utc(2026, 8, 2, 3, 4, 5).millisecondsSinceEpoch,
    );
    expect(record.aiTranslated, isTrue);
    expect(record.fromTrusted, isTrue);

    final List<OpenSubtitlesSearchRecord> defaults =
        parseOpenSubtitlesSearchResponse(jsonEncode(_searchResponse));
    expect(defaults.single.uploadedAtMs, isNull);
    expect(defaults.single.aiTranslated, isFalse);
    expect(defaults.single.fromTrusted, isFalse);
  });
}

const Map<String, Object?> _emptySearch = <String, Object?>{
  'data': <Object?>[],
};

const Map<String, Object?> _searchResponse = <String, Object?>{
  'data': <Object?>[
    <String, Object?>{
      'attributes': <String, Object?>{
        'language': 'ja',
        'release': 'Test.Show.S01E02',
        'download_count': 12,
        'hearing_impaired': false,
        'fps': 23.976,
        'feature_details': <String, Object?>{
          'season_number': 1,
          'episode_number': 2,
        },
        'files': <Object?>[
          <String, Object?>{
            'file_id': 77,
            'file_name': 'Test.Show.S01E02.ja.srt',
          },
        ],
      },
    },
  ],
};

http.StreamedResponse _jsonStreamedResponse(Object value) {
  final List<int> body = utf8.encode(jsonEncode(value));
  return http.StreamedResponse(
    Stream<List<int>>.value(body),
    200,
    contentLength: body.length,
  );
}

class _RoutingStreamClient extends http.BaseClient {
  _RoutingStreamClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}
