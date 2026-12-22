import 'dart:convert';

import 'package:fushi_engine/media/video/discovery/video_discovery_service.dart';
import 'package:fushi_engine/media/video/metadata/bangumi_video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_merge.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const Map<String, Object?> _subject = <String, Object?>{
  'id': 253,
  'type': 2,
  'name': 'カウボーイビバップ',
  'name_cn': '星际牛仔',
  'date': '1998-04-03',
  'platform': 'TV',
  'eps': 26,
  'total_episodes': 31,
  'images': <String, String>{'large': 'https://lain.bgm.tv/pic/cover/l/a.jpg'},
  'infobox': <Object?>[
    <String, Object?>{
      'key': '别名',
      'value': <Object?>[
        <String, String>{'v': 'Cowboy Bebop'},
      ],
    },
  ],
};
const VideoMetadataLookup _lookup = VideoMetadataLookup(
  provider: VideoMetadataProviderKind.bangumi,
  externalId: '253',
  mediaKind: VideoMetadataMediaKind.tv,
);
http.Response _ok(Map<String, Object?> body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

BangumiVideoMetadataProvider _provider(
  http.Response Function(http.Request) reply, {
  bool original = false,
  String language = 'zh-CN',
}) {
  final http.Client client = MockClient((http.Request request) async {
    expect(request.url.host, 'api.bgm.tv');
    expect(request.headers['User-Agent'], contains('hajisensai/Fushi'));
    expect(request.headers.containsKey('authorization'), isFalse);
    return reply(request);
  });
  addTearDown(client.close);
  final BangumiVideoMetadataProvider provider = BangumiVideoMetadataProvider(
    client: client,
    language: language,
    followOriginalLanguage: original,
  );
  addTearDown(provider.close);
  return provider;
}

void main() {
  test(
    'Bangumi selects translations by the requested language subtag, independently of artwork',
    () async {
      for (final String locale in <String>[
        'zh-Hant',
        ' ZH_cn ',
        'ja-JP',
        'zho',
        'en-US',
      ]) {
        final bool translated = locale == 'zh-Hant' || locale == ' ZH_cn ';
        final BangumiVideoMetadataProvider provider = _provider(
          (http.Request _) =>
              _ok(<String, Object?>{..._subject, 'summary': '中文简介'}),
          language: locale,
        );
        final VideoMetadataWork work = (await provider.fetchWork(_lookup))!;
        expect(work.title, translated ? '星际牛仔' : 'カウボーイビバップ', reason: locale);
        final VideoMetadataWork supplement = VideoMetadataWork(
          provider: VideoMetadataProviderKind.tmdb,
          kind: VideoMetadataMediaKind.tv,
          title: 'Cowboy Bebop',
          plot: 'localized',
        );
        expect(
          supplementVideoMetadata(
            work,
            supplement,
            preferredLanguage: locale,
          ).plot,
          translated ? '中文简介' : 'localized',
          reason: locale,
        );
      }
    },
  );
  test('Bangumi can be selected for scraping and download identities only', () {
    expect(
      kDefaultVideoMetadataPrimaryProvider,
      VideoMetadataProviderKind.anidb,
    );
    expect(parseSelectableVideoMetadataProvider('bangumi'), _lookup.provider);
    expect(
      videoMetadataFallbackProvider(_lookup.provider),
      VideoMetadataProviderKind.tmdb,
    );
    expect(
      VideoDiscoveryService.isDiscoverySearchKind(_lookup.provider),
      isFalse,
    );
    expect(
      kHostDownloadMetadataProviders,
      kSelectableVideoMetadataProviders
          .map((VideoMetadataProviderKind kind) => kind.name)
          .toSet(),
    );
  });
  test(
    'search uses v0 animation filter and keeps aliases and episode count',
    () async {
      final BangumiVideoMetadataProvider p = _provider((http.Request req) {
        expect(req.method, 'POST');
        expect(req.url.path, '/v0/search/subjects');
        expect(
          jsonDecode(utf8.decode(req.bodyBytes)),
          containsPair('filter', <String, Object?>{
            'type': <int>[2],
          }),
        );
        return _ok(<String, Object?>{
          'data': <Object?>[
            _subject,
            _subject,
            <String, Object?>{..._subject, 'type': 1},
            <String, Object?>{..._subject, 'platform': '剧场版', 'id': 254},
          ],
        });
      });
      final VideoMetadataWork work = (await p.search(
        const VideoMetadataSearchRequest(
          title: '星际牛仔',
          mediaKind: VideoMetadataMediaKind.tv,
        ),
      )).single;
      expect(work.title, '星际牛仔');
      expect(work.episodeCount, 26);
      expect(work.year, 1998);
      expect(work.aliases, containsAll(<String>['カウボーイビバップ', 'Cowboy Bebop']));
      expect(work.images.single.url, contains('lain.bgm.tv'));
      expect(work.ids.single.type, 'bangumi');
    },
  );
  test(
    'stored subject keeps its provider after default changes, no online re-search',
    () async {
      int count = 0;
      final BangumiVideoMetadataProvider p = _provider((http.Request req) {
        count++;
        expect(req.url.path, '/v0/subjects/253');
        return _ok(_subject);
      }, original: true);
      final VideoMetadataResolution r =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[p]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.anidb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Other'],
              confirmedLookup: _lookup,
            ),
          );
      expect(r.work?.title, 'カウボーイビバップ');
      expect(r.providerKind, _lookup.provider);
      expect((await p.fetchSeasons(_lookup)).single.episodeCount, 26);
      expect(count, 1);
    },
  );
  test(
    'missing subjects differ from malformed identity and non-animation',
    () async {
      expect(
        await _provider((_) => http.Response('', 404)).fetchWork(_lookup),
        isNull,
      );
      expect(
        await _provider(
          (_) => _ok(<String, Object?>{..._subject, 'type': 1}),
        ).fetchWork(_lookup),
        isNull,
      );
      await expectLater(
        _provider(
          (_) => _ok(<String, Object?>{..._subject, 'id': 254}),
        ).fetchWork(_lookup),
        throwsA(isA<VideoMetadataNetworkException>()),
      );
    },
  );
  test(
    'episodes page by real rows and skip mixed subjects, SP, duplicate numbers',
    () async {
      Map<String, Object?> episode(
        int id,
        num sort, {
        int subject = 253,
        int type = 0,
      }) => <String, Object?>{
        'subject_id': subject,
        'type': type,
        'id': id,
        'sort': sort,
        'name': 'Episode',
        'name_cn': '第$sort话',
      };
      final BangumiVideoMetadataProvider p = _provider((http.Request req) {
        expect(req.url.path, '/v0/episodes');
        expect(req.url.queryParameters['type'], '0');
        expect(req.url.queryParameters['subject_id'], '253');
        return _ok(<String, Object?>{
          'total': 7,
          'data': req.url.queryParameters['offset'] == '0'
              ? <Object?>[
                  episode(10, 1),
                  episode(11, 1.5),
                  episode(12, 2, type: 1),
                ]
              : <Object?>[
                  episode(13, 2),
                  episode(14, 3),
                  episode(15, 3),
                  episode(16, 4, subject: 5),
                ],
        });
      });
      final List<VideoMetadataEpisode> result = await p.fetchEpisodes(
        _lookup,
        seasonNumber: 1,
      );
      expect(result.map((VideoMetadataEpisode e) => e.episodeNumber), <int>[
        1,
        2,
      ]);
      expect(result.last.title, '第2话');
      expect(result.last.ids.single.value, '13');
      expect(await p.fetchEpisodes(_lookup, seasonNumber: 2), isEmpty);
    },
  );

  BangumiVideoMetadataProvider numbered(List<(num?, num)> rows) => _provider(
    (http.Request _) => _ok(<String, Object?>{
      'total': rows.length,
      'data': <Object?>[
        for (final (int index, (num? ep, num sort)) in rows.indexed)
          <String, Object?>{
            'subject_id': 253,
            'type': 0,
            'id': 100 + index,
            'ep': ?ep,
            'sort': sort,
            'name': 'Bangumi $sort',
          },
      ],
    }),
  );

  test('a sequel keeps in-subject numbers when sort continues across seasons, '
      'and merges with the TMDB season one to one', () async {
    final BangumiVideoMetadataProvider p = numbered(<(num?, num)>[
      for (int i = 1; i <= 12; i++) (i, i + 25),
    ]);
    final List<VideoMetadataEpisode> episodes = await p.fetchEpisodes(
      _lookup,
      seasonNumber: 1,
    );
    expect(episodes.map((VideoMetadataEpisode e) => e.episodeNumber), <int>[
      for (int i = 1; i <= 12; i++) i,
    ]);
    expect(episodes.map((VideoMetadataEpisode e) => e.absoluteNumber), <int>[
      for (int i = 26; i <= 37; i++) i,
    ]);

    final VideoMetadataWork merged = supplementVideoMetadataWithTmdb(
      remapStandaloneVideoMetadataSeason(
        VideoMetadataWork(
          provider: VideoMetadataProviderKind.bangumi,
          kind: VideoMetadataMediaKind.tv,
          title: 'Sequel',
          seasons: <VideoMetadataSeason>[
            VideoMetadataSeason(
              seasonNumber: 1,
              title: 'Sequel',
              episodes: episodes,
            ),
          ],
        ),
        2,
      ),
      VideoMetadataWork(
        provider: VideoMetadataProviderKind.tmdb,
        kind: VideoMetadataMediaKind.tv,
        title: 'Show',
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 2,
            title: 'Season 2',
            episodes: <VideoMetadataEpisode>[
              for (int i = 1; i <= 12; i++)
                VideoMetadataEpisode(
                  seasonNumber: 2,
                  episodeNumber: i,
                  title: 'TMDB $i',
                  plot: 'plot $i',
                ),
            ],
          ),
        ],
      ),
    );
    final VideoMetadataSeason season = merged.seasons.singleWhere(
      (VideoMetadataSeason s) => s.seasonNumber == 2,
    );
    expect(season.episodes, hasLength(12));
    expect(season.episodes.first.title, 'Bangumi 26');
    expect(season.episodes.first.plot, 'plot 1');
  });

  test('a subject whose sort starts at zero keeps its first episode', () async {
    final List<VideoMetadataEpisode> episodes = await numbered(<(num?, num)>[
      for (int i = 1; i <= 13; i++) (i, i - 1),
    ]).fetchEpisodes(_lookup, seasonNumber: 1);
    expect(episodes.map((VideoMetadataEpisode e) => e.episodeNumber), <int>[
      for (int i = 1; i <= 13; i++) i,
    ]);
    expect(episodes.first.title, 'Bangumi 0');
    expect(episodes.first.absoluteNumber, 0);
  });

  test(
    'sort is only used when ep is absent or zero; fractional rows stay out',
    () async {
      final List<VideoMetadataEpisode> episodes = await numbered(<(num?, num)>[
        (null, 1),
        (0, 2),
        (2.5, 2.5),
        (3, 2.5),
        (3, 3),
        (0, 0),
      ]).fetchEpisodes(_lookup, seasonNumber: 1);
      expect(episodes.map((VideoMetadataEpisode e) => e.episodeNumber), <int>[
        1,
        2,
        3,
      ]);
      expect(episodes.last.title, 'Bangumi 3');
    },
  );
}
