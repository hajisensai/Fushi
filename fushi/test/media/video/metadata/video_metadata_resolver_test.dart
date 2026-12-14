import 'package:test/test.dart';
import 'package:fushi_engine/media/video/metadata/anidb_video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';

void main() {
  group('VideoMetadataResolver strict single-source gate', () {
    test('confirmed binding wins without issuing a search', () async {
      final _FakeProvider provider = _FakeProvider(
        kind: VideoMetadataProviderKind.tmdb,
        works: <String, VideoMetadataWork>{
          '42': _work(id: '42', title: 'Confirmed'),
        },
      );
      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              provider,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.tmdb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Wrong title'],
              confirmedLookup: const VideoMetadataLookup(
                provider: VideoMetadataProviderKind.tmdb,
                externalId: '42',
                mediaKind: VideoMetadataMediaKind.tv,
              ),
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.matched);
      expect(result.method, VideoMetadataResolutionMethod.confirmed);
      expect(result.work?.title, 'Confirmed');
      expect(provider.searchCalls, 0);
    });

    test('explicit provider id wins before title search', () async {
      final _FakeProvider provider = _FakeProvider(
        kind: VideoMetadataProviderKind.tmdb,
        works: <String, VideoMetadataWork>{
          '99': _work(id: '99', title: 'Explicit'),
        },
      );
      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              provider,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.tmdb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Show [tmdbid=99] S01E01'],
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.matched);
      expect(result.method, VideoMetadataResolutionMethod.explicitId);
      expect(result.lookup?.externalId, '99');
      expect(provider.searchCalls, 0);
    });

    // AniDB HTTP 详情不可用：搜索与 fetchWork 都只给标题目录摘要（类型照抄
    // 请求、没有年份）。「劇場版 X～副标题～」剥成 X 后唯一精确命中 X 的 TV
    // 第一季，旧实现直接 matched；没有类型 / 年份证据的摘要只能进待确认。
    test('catalog-only AniDB exact hit is never auto-matched', () async {
      VideoMetadataWork catalogRow(VideoMetadataMediaKind kind) =>
          VideoMetadataWork(
            provider: VideoMetadataProviderKind.anidb,
            kind: kind,
            title: 'Show',
            ids: const <VideoMetadataId>[
              VideoMetadataId(type: 'anidb', value: '10889', isDefault: true),
            ],
            rawPayload: const <String, Object?>{
              AniDbVideoMetadataProvider.catalogOnlyPayloadKey: true,
            },
          );
      final _FakeProvider provider = _FakeProvider(
        kind: VideoMetadataProviderKind.anidb,
        searchResults: <VideoMetadataWork>[
          catalogRow(VideoMetadataMediaKind.movie),
        ],
        works: <String, VideoMetadataWork>{
          '10889': catalogRow(VideoMetadataMediaKind.movie),
        },
      );
      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              provider,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.anidb,
              mediaKind: VideoMetadataMediaKind.movie,
              titleCandidates: const <String>['Show'],
              year: 2016,
            ),
          );

      expect(result.status, isNot(VideoMetadataResolutionStatus.matched));
      expect(
        result.candidates.map((VideoMetadataWork w) => w.title),
        contains('Show'),
        reason: '摘要仍作为候选交给用户确认',
      );
    });

    test(
      'confirmed AniDB identity ignores local year and season heuristics',
      () async {
        final VideoMetadataWork work = _work(
          id: '77',
          title: 'Confirmed Continuation',
          year: 2020,
          provider: VideoMetadataProviderKind.anidb,
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.anidb,
          works: <String, VideoMetadataWork>{'77': work},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.anidb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Different Local Title S03'],
                year: 2024,
                seasonNumber: 3,
                confirmedLookup: const VideoMetadataLookup(
                  provider: VideoMetadataProviderKind.anidb,
                  externalId: '77',
                  mediaKind: VideoMetadataMediaKind.tv,
                ),
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.method, VideoMetadataResolutionMethod.confirmed);
        expect(result.lookup?.externalId, '77');
        expect(provider.searchCalls, 0);
      },
    );

    test(
      'explicit AniDB identity ignores local year and season heuristics',
      () async {
        final VideoMetadataWork work = _work(
          id: '78',
          title: 'Explicit Continuation',
          year: 2020,
          provider: VideoMetadataProviderKind.anidb,
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.anidb,
          works: <String, VideoMetadataWork>{'78': work},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.anidb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Different [anidbid=78] S03'],
                year: 2024,
                seasonNumber: 3,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.method, VideoMetadataResolutionMethod.explicitId);
        expect(result.lookup?.externalId, '78');
        expect(provider.searchCalls, 0);
      },
    );

    // 2026-09-20 起 AniDB 是可选生产主源（且 AniDB → TMDB 成链）：来自任一可选
    // 主源的已确认 / 显式身份一律按那家直取，不再被主源的标题搜索盖掉——
    // 「手动指定的 ID 不得静默换源」。
    test(
      'confirmed id of another selectable provider is honored over the selected '
      'AniDB title search',
      () async {
        final VideoMetadataWork anidbWork = _work(
          id: '7',
          title: 'Canonical Anime',
          provider: VideoMetadataProviderKind.anidb,
        );
        final _FakeProvider anidb = _FakeProvider(
          kind: VideoMetadataProviderKind.anidb,
          searchResults: <VideoMetadataWork>[anidbWork],
          works: <String, VideoMetadataWork>{'7': anidbWork},
        );
        final _FakeProvider tmdb = _FakeProvider(
          kind: VideoMetadataProviderKind.tmdb,
          works: <String, VideoMetadataWork>{
            '42': _work(id: '42', title: 'Wrong canonical identity'),
          },
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                anidb,
                tmdb,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.anidb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Canonical Anime'],
                confirmedLookup: const VideoMetadataLookup(
                  provider: VideoMetadataProviderKind.tmdb,
                  externalId: '42',
                  mediaKind: VideoMetadataMediaKind.tv,
                ),
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.method, VideoMetadataResolutionMethod.confirmed);
        expect(result.providerKind, VideoMetadataProviderKind.tmdb);
        expect(result.lookup?.externalId, '42');
        expect(anidb.searchCalls, 0);
        expect(tmdb.searchCalls, 0);
      },
    );

    test(
      'explicit id of another selectable provider is honored over the selected '
      'AniDB title search',
      () async {
        final VideoMetadataWork anidbWork = _work(
          id: '8',
          title: 'Explicit Hint Anime',
          provider: VideoMetadataProviderKind.anidb,
        );
        final _FakeProvider anidb = _FakeProvider(
          kind: VideoMetadataProviderKind.anidb,
          searchResults: <VideoMetadataWork>[anidbWork],
          works: <String, VideoMetadataWork>{'8': anidbWork},
        );
        final _FakeProvider tmdb = _FakeProvider(
          kind: VideoMetadataProviderKind.tmdb,
          works: <String, VideoMetadataWork>{
            '99': _work(id: '99', title: 'Wrong explicit identity'),
          },
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                anidb,
                tmdb,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.anidb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Explicit Hint Anime'],
                identityHints: const <String>['[tmdbid=99]'],
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.method, VideoMetadataResolutionMethod.explicitId);
        expect(result.providerKind, VideoMetadataProviderKind.tmdb);
        expect(result.lookup?.externalId, '99');
        expect(anidb.searchCalls, 0);
        expect(tmdb.searchCalls, 0);
      },
    );

    test(
      'search requires exact normalized title, type, year and season',
      () async {
        final VideoMetadataWork accepted = _work(
          id: '1',
          title: '無職転生',
          aliases: const <String>['无职转生'],
          year: 2021,
          seasons: <VideoMetadataSeason>[
            VideoMetadataSeason(seasonNumber: 2, title: '第二季'),
          ],
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.tmdb,
          searchResults: <VideoMetadataWork>[
            accepted,
            _work(id: '2', title: '无职转生', year: 2023),
            _work(id: '3', title: '无职转生：外传', year: 2021),
            _work(
              id: '4',
              title: '无职转生',
              year: 2021,
              mediaKind: VideoMetadataMediaKind.movie,
            ),
          ],
          works: <String, VideoMetadataWork>{'1': accepted},
        );
        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['无职转生'],
                year: 2021,
                seasonNumber: 2,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.lookup?.externalId, '1');
        expect(provider.searchCalls, 1);
      },
    );

    test(
      'multiple exact candidates are returned for manual confirmation',
      () async {
        final VideoMetadataWork first = _work(id: '1', title: '86', year: 2021);
        final VideoMetadataWork second = _work(
          id: '2',
          title: '８６',
          year: 2021,
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.tmdb,
          searchResults: <VideoMetadataWork>[first, second],
          works: <String, VideoMetadataWork>{'1': first, '2': second},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['86'],
                year: 2021,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.ambiguous);
        expect(result.candidates, hasLength(2));
      },
    );

    test(
      'detail aliases recover romanized titles omitted by search summary',
      () async {
        final VideoMetadataWork summary = _work(
          id: '77',
          title: '无职转生',
          year: 2021,
        );
        final VideoMetadataWork details = _work(
          id: '77',
          title: '无职转生 ～到了异世界就拿出真本事～',
          aliases: const <String>['Mushoku Tensei: Isekai Ittara Honki Dasu'],
          year: 2021,
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.tmdb,
          searchResults: <VideoMetadataWork>[summary],
          works: <String, VideoMetadataWork>{'77': details},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>[
                  'Mushoku Tensei Isekai Ittara Honki Dasu',
                ],
                year: 2021,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.work?.title, contains('无职转生'));
      },
    );

    test('detail year gates summaries that omit year', () async {
      final VideoMetadataWork matchingSummary = _work(
        id: 'year-match',
        title: 'Year Gate Anime',
      );
      final VideoMetadataWork mismatchingSummary = _work(
        id: 'year-mismatch',
        title: 'Year Gate Anime',
      );
      final VideoMetadataWork matchingDetails = _work(
        id: 'year-match',
        title: 'Year Gate Anime',
        year: 2024,
      );
      // 年份 gate 容差 ±1（见下方 tolerance 用例），差 2 年才算不符。
      final VideoMetadataWork mismatchingDetails = _work(
        id: 'year-mismatch',
        title: 'Year Gate Anime',
        year: 2022,
      );
      final _FakeProvider provider = _FakeProvider(
        kind: VideoMetadataProviderKind.tmdb,
        searchResults: <VideoMetadataWork>[matchingSummary, mismatchingSummary],
        works: <String, VideoMetadataWork>{
          'year-match': matchingDetails,
          'year-mismatch': mismatchingDetails,
        },
      );

      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              provider,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.tmdb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Year Gate Anime'],
              year: 2024,
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.matched);
      expect(result.lookup?.externalId, 'year-match');
      expect(result.work?.year, 2024);
    });

    test('year gate tolerates a one-year offset but rejects two', () async {
      final VideoMetadataWork offByOne = _work(
        id: 'off-by-one',
        title: 'Tolerant Anime',
        year: 2023,
      );
      final VideoMetadataWork offByTwo = _work(
        id: 'off-by-two',
        title: 'Tolerant Anime',
        year: 2022,
      );
      final _FakeProvider provider = _FakeProvider(
        kind: VideoMetadataProviderKind.tmdb,
        searchResults: <VideoMetadataWork>[offByOne, offByTwo],
        works: <String, VideoMetadataWork>{
          'off-by-one': offByOne,
          'off-by-two': offByTwo,
        },
      );

      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              provider,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.tmdb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Tolerant Anime'],
              year: 2024,
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.matched);
      expect(result.lookup?.externalId, 'off-by-one');
      expect(provider.fetchCalls, 1, reason: '差 2 年的候选不该进详情请求');
    });

    test(
      'year-bound search that gates to nothing retries without year',
      () async {
        // provider 侧年份过滤是精确匹配：本地目录写 2024、TMDB 首播 2023 时带年
        // 搜索为空；去年份重搜后 gate 仍按 ±1 放行 2023、拒绝 2021。
        final VideoMetadataWork hit = _work(
          id: 'hit',
          title: 'Plan Anime',
          year: 2023,
        );
        final VideoMetadataWork stale = _work(
          id: 'stale',
          title: 'Plan Anime',
          year: 2021,
        );
        final _YearPlanProvider provider = _YearPlanProvider(
          yearlessResults: <VideoMetadataWork>[stale, hit],
          works: <String, VideoMetadataWork>{'hit': hit, 'stale': stale},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Plan Anime'],
                year: 2024,
              ),
            );

        expect(provider.searchYears, <int?>[2024, null]);
        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.lookup?.externalId, 'hit');
      },
    );

    test(
      'year-bound search retries once per title, not per candidate',
      () async {
        // 带年搜索有结果但全被 type gate 刷掉 → 也算「gate 后为空」，重搜一次；
        // 第二个标题同样走「带年 → 去年」两步，总共 4 次搜索。
        final VideoMetadataWork movie = _work(
          id: 'movie',
          title: 'Two Titles',
          year: 2024,
          mediaKind: VideoMetadataMediaKind.movie,
        );
        final _YearPlanProvider provider = _YearPlanProvider(
          searchResults: <VideoMetadataWork>[movie],
          yearlessResults: const <VideoMetadataWork>[],
          works: <String, VideoMetadataWork>{'movie': movie},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Two Titles', 'Second Title'],
                year: 2024,
              ),
            );

        expect(provider.searchYears, <int?>[2024, null, 2024, null]);
        expect(result.status, VideoMetadataResolutionStatus.notFound);
      },
    );

    test('search without a local year is issued exactly once', () async {
      final _YearPlanProvider provider = _YearPlanProvider(
        searchResults: const <VideoMetadataWork>[],
        yearlessResults: const <VideoMetadataWork>[],
      );

      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              provider,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.tmdb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['No Year Anime'],
            ),
          );

      expect(provider.searchYears, <int?>[null]);
      expect(result.status, VideoMetadataResolutionStatus.notFound);
    });

    test(
      'valid provider candidates are kept for confirmation on title miss',
      () async {
        final VideoMetadataWork candidate = _work(
          id: '88',
          title: '本地化标题',
          year: 2021,
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.tmdb,
          searchResults: <VideoMetadataWork>[candidate],
          works: <String, VideoMetadataWork>{'88': candidate},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Unmatched romanized title'],
                year: 2021,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.ambiguous);
        expect(result.candidates.single.title, '本地化标题');
        expect(result.reason, contains('manual'));
      },
    );

    test(
      'AniDB sequel title uses parsed base title plus season gate',
      () async {
        final VideoMetadataWork sequel = VideoMetadataWork(
          provider: VideoMetadataProviderKind.anidb,
          kind: VideoMetadataMediaKind.tv,
          title: 'Work 2nd Season',
          year: 2024,
          ids: const <VideoMetadataId>[
            VideoMetadataId(type: 'anidb', value: '22'),
          ],
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.anidb,
          searchResults: <VideoMetadataWork>[sequel],
          works: <String, VideoMetadataWork>{'22': sequel},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.anidb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Work S02'],
                year: 2024,
                seasonNumber: 2,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.lookup?.externalId, '22');
      },
    );

    test(
      'AniDB sequel without a season token can match a local second season',
      () async {
        final VideoMetadataWork sequel = _work(
          id: '23',
          title: 'K-ON!!',
          provider: VideoMetadataProviderKind.anidb,
        );
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.anidb,
          searchResults: <VideoMetadataWork>[sequel],
          works: <String, VideoMetadataWork>{'23': sequel},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.anidb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['K-ON!! S02E01'],
                seasonNumber: 2,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.lookup?.externalId, '23');
      },
    );

    test(
      'AniDB catalog prefilter hydrates only title-matching candidates',
      () async {
        final List<VideoMetadataWork> summaries = <VideoMetadataWork>[
          for (int id = 1; id <= 14; id++)
            _work(
              id: '$id',
              title: 'Unrelated catalog result $id',
              provider: VideoMetadataProviderKind.anidb,
            ),
          _work(
            id: '15',
            title: 'Exact Anime',
            provider: VideoMetadataProviderKind.anidb,
          ),
        ];
        final _FakeProvider provider = _FakeProvider(
          kind: VideoMetadataProviderKind.anidb,
          searchResults: summaries,
          works: <String, VideoMetadataWork>{'15': summaries.last},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.anidb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>['Exact Anime'],
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.lookup?.externalId, '15');
        expect(provider.fetchCalls, 1);
      },
    );

    test(
      'BUG-1466 TMDB episode group can satisfy a missing local season',
      () async {
        final VideoMetadataWork reZero = _work(
          id: '65942',
          title: 'Re:Zero kara Hajimeru Isekai Seikatsu',
          seasons: <VideoMetadataSeason>[
            VideoMetadataSeason(
              seasonNumber: 1,
              title: 'Season 1',
              episodeCount: 85,
            ),
          ],
        );
        final _FakeEpisodeGroupProvider provider = _FakeEpisodeGroupProvider(
          searchResults: <VideoMetadataWork>[reZero],
          works: <String, VideoMetadataWork>{'65942': reZero},
        );

        final VideoMetadataResolution result =
            await VideoMetadataResolver(
              registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
                provider,
              ]),
            ).resolve(
              VideoMetadataResolveRequest(
                selectedProvider: VideoMetadataProviderKind.tmdb,
                mediaKind: VideoMetadataMediaKind.tv,
                titleCandidates: const <String>[
                  'Re Zero kara Hajimeru Isekai Seikatsu',
                ],
                seasonNumber: 3,
                episodeCount: 16,
              ),
            );

        expect(result.status, VideoMetadataResolutionStatus.matched);
        expect(result.lookup?.externalId, '65942');
        expect(result.lookup?.episodeGroupId, 'seasons');
        expect(provider.requestedSeason, 3);
        expect(provider.requestedEpisodeCount, 16);
      },
    );

    group('providerUnavailable 区分临时故障与没配置', () {
      Future<VideoMetadataResolution> resolveConfirmed(
        List<VideoMetadataProvider> providers,
      ) =>
          VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(providers),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.mal,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Show'],
              confirmedLookup: const VideoMetadataLookup(
                provider: VideoMetadataProviderKind.mal,
                externalId: '63337',
                mediaKind: VideoMetadataMediaKind.tv,
              ),
            ),
          );

      test('已确认身份的源回 504 → 临时故障', () async {
        final VideoMetadataResolution result =
            await resolveConfirmed(<VideoMetadataProvider>[
              _FakeProvider(
                kind: VideoMetadataProviderKind.mal,
                fetchError: const VideoMetadataNetworkException(
                  'MAL anime/63337/full HTTP 504',
                  statusCode: 504,
                ),
              ),
            ]);
        expect(
          result.status,
          VideoMetadataResolutionStatus.providerUnavailable,
        );
        expect(result.transient, isTrue);
      });

      test('4xx 不是临时故障', () async {
        final VideoMetadataResolution result =
            await resolveConfirmed(<VideoMetadataProvider>[
              _FakeProvider(
                kind: VideoMetadataProviderKind.mal,
                fetchError: const VideoMetadataNetworkException(
                  'MAL anime/63337/full HTTP 404',
                  statusCode: 404,
                ),
              ),
            ]);
        expect(
          result.status,
          VideoMetadataResolutionStatus.providerUnavailable,
        );
        expect(result.transient, isFalse);
      });

      test('没配置不是临时故障（重试也不会变）', () async {
        final VideoMetadataResolution result = await resolveConfirmed(
          const <VideoMetadataProvider>[],
        );
        expect(
          result.status,
          VideoMetadataResolutionStatus.providerUnavailable,
        );
        expect(result.transient, isFalse);
      });
    });

    // 标题搜索链没有候选时的结论只由**配置好的源**决定：没配置的可选资料源没被
    // 问到，不算出错。服务端默认不带 TMDB key，旧口径下主源查无的作品一律被记成
    // 「资料源不可用」，一部都没认出来的补刮任务于是是 failed。
    // `searchedWithoutResult` 是查无后让 AI 出搜索词的唯一判据（BUG-2829）。
    group('搜索链没有候选时的结论：没配置的源没有发言权', () {
      Future<VideoMetadataResolution> resolveChain(
        List<VideoMetadataProvider> providers, {
        VideoMetadataProviderKind selected = VideoMetadataProviderKind.anidb,
        VideoMetadataProviderKind fallback = VideoMetadataProviderKind.tmdb,
      }) =>
          VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(providers),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: selected,
              fallbackProvider: fallback,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Show'],
            ),
          );

      test('主源查无 + 备用源没配置（registry 里没有）→ 查无', () async {
        final VideoMetadataResolution result = await resolveChain(
          <VideoMetadataProvider>[
            _FakeProvider(kind: VideoMetadataProviderKind.anidb),
          ],
        );
        expect(result.status, VideoMetadataResolutionStatus.notFound);
        expect(result.searchedWithoutResult, isTrue);
        expect(result.transient, isFalse);
        expect(result.providerKind, VideoMetadataProviderKind.anidb);
        expect(
          result.reason,
          contains('tmdb: tmdb is not configured'),
          reason: '没问到哪一家仍留在诊断串里',
        );
      });

      test('主源查无 + 备用源在 registry 里但没配置 → 查无，且不向它发请求', () async {
        final _FakeProvider tmdb = _FakeProvider(
          kind: VideoMetadataProviderKind.tmdb,
          available: false,
        );
        final VideoMetadataResolution result = await resolveChain(
          <VideoMetadataProvider>[
            _FakeProvider(kind: VideoMetadataProviderKind.anidb),
            tmdb,
          ],
        );
        expect(result.status, VideoMetadataResolutionStatus.notFound);
        expect(result.searchedWithoutResult, isTrue);
        expect(tmdb.searchCalls, 0);
      });

      test('主源没配置 + 备用源查无 → 查无（判据与链上位置无关）', () async {
        final VideoMetadataResolution result = await resolveChain(
          <VideoMetadataProvider>[
            _FakeProvider(kind: VideoMetadataProviderKind.mal),
          ],
          selected: VideoMetadataProviderKind.tmdb,
          fallback: VideoMetadataProviderKind.mal,
        );
        expect(result.status, VideoMetadataResolutionStatus.notFound);
        expect(result.searchedWithoutResult, isTrue);
        expect(result.providerKind, VideoMetadataProviderKind.mal);
      });

      test('两家都查无 → 查无', () async {
        final VideoMetadataResolution result =
            await resolveChain(<VideoMetadataProvider>[
              _FakeProvider(kind: VideoMetadataProviderKind.anidb),
              _FakeProvider(kind: VideoMetadataProviderKind.tmdb),
            ]);
        expect(result.status, VideoMetadataResolutionStatus.notFound);
        expect(result.searchedWithoutResult, isTrue);
      });

      test('主源查无 + 备用源鉴权失败（非临时）→ 资料源不可用：没搜成，不算查无', () async {
        final VideoMetadataResolution result =
            await resolveChain(<VideoMetadataProvider>[
              _FakeProvider(kind: VideoMetadataProviderKind.anidb),
              _FakeProvider(
                kind: VideoMetadataProviderKind.tmdb,
                searchError: const VideoMetadataNetworkException(
                  'TMDB search HTTP 401',
                  statusCode: 401,
                ),
              ),
            ]);
        expect(
          result.status,
          VideoMetadataResolutionStatus.providerUnavailable,
        );
        expect(result.transient, isFalse);
        expect(result.searchedWithoutResult, isFalse);
      });

      test('主源查无 + 备用源临时故障（503）→ 资料源不可用且标临时', () async {
        final VideoMetadataResolution result =
            await resolveChain(<VideoMetadataProvider>[
              _FakeProvider(kind: VideoMetadataProviderKind.anidb),
              _FakeProvider(
                kind: VideoMetadataProviderKind.tmdb,
                searchError: const VideoMetadataNetworkException(
                  'TMDB search HTTP 503',
                  statusCode: 503,
                ),
              ),
            ]);
        expect(
          result.status,
          VideoMetadataResolutionStatus.providerUnavailable,
        );
        expect(result.transient, isTrue);
        expect(result.searchedWithoutResult, isFalse);
      });

      test('主源请求失败 + 备用源没配置 → 资料源不可用（唯一问到的那家没答上来）', () async {
        final VideoMetadataResolution result =
            await resolveChain(<VideoMetadataProvider>[
              _FakeProvider(
                kind: VideoMetadataProviderKind.anidb,
                searchError: const VideoMetadataNetworkException(
                  'AniDB HTTP 401',
                  statusCode: 401,
                ),
              ),
            ]);
        expect(
          result.status,
          VideoMetadataResolutionStatus.providerUnavailable,
        );
        expect(result.searchedWithoutResult, isFalse);
      });

      test('一家都没配置 → 资料源不可用：根本没搜过', () async {
        final VideoMetadataResolution result = await resolveChain(
          const <VideoMetadataProvider>[],
        );
        expect(
          result.status,
          VideoMetadataResolutionStatus.providerUnavailable,
        );
        expect(result.transient, isFalse);
        expect(result.searchedWithoutResult, isFalse);
        expect(result.reason, contains('anidb is not configured'));
        expect(result.reason, contains('tmdb is not configured'));
      });

      // 「当时问过哪些源」不另记：生产装配里一家源配没配置只取决于配置快照，而
      // 配置快照的指纹就是补刮账本的作废判据（VideoScrapeSweepLedger.ensureLoaded）。
      // 所以后来配上 TMDB key，之前只有主源答过「查无」的作品会被重新认领。
      test('生产装配：TMDB 配没配置只取决于 key，key 变了配置指纹就变', () {
        const VideoSourceScrapeGlobalConfig without =
            VideoSourceScrapeGlobalConfig();
        const VideoSourceScrapeGlobalConfig withKey =
            VideoSourceScrapeGlobalConfig(tmdbApiKey: 'test-key');
        bool available(
          VideoSourceScrapeGlobalConfig config,
          VideoMetadataProviderKind kind,
        ) {
          final VideoMetadataProviderRegistry registry =
              VideoMetadataProviderRegistry.production(config);
          addTearDown(registry.close);
          return registry.provider(kind)!.isAvailable;
        }

        expect(available(without, VideoMetadataProviderKind.tmdb), isFalse);
        expect(available(withKey, VideoMetadataProviderKind.tmdb), isTrue);
        for (final VideoMetadataProviderKind kind
            in <VideoMetadataProviderKind>[
              VideoMetadataProviderKind.anidb,
              VideoMetadataProviderKind.mal,
            ]) {
          expect(available(without, kind), isTrue);
          expect(available(withKey, kind), isTrue);
        }
        expect(without.runtimeFingerprint, isNot(withKey.runtimeFingerprint));
      });
    });

    test('unconfigured selected provider fails before network', () async {
      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(
              const <VideoMetadataProvider>[],
            ),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.anidb,
              mediaKind: VideoMetadataMediaKind.movie,
              titleCandidates: const <String>['Movie'],
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.providerUnavailable);
    });

    test('AniDB 主源不可用时 fail closed，不把 TMDB 提升为主源', () async {
      final _FakeProvider anidb = _FakeProvider(
        kind: VideoMetadataProviderKind.anidb,
        available: false,
      );
      final VideoMetadataWork tmdbWork = _work(
        id: '7',
        title: 'Canonical Show',
      );
      final _FakeProvider tmdb = _FakeProvider(
        kind: VideoMetadataProviderKind.tmdb,
        searchResults: <VideoMetadataWork>[tmdbWork],
        works: <String, VideoMetadataWork>{'7': tmdbWork},
      );

      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              anidb,
              tmdb,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.anidb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Canonical Show'],
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.providerUnavailable);
      expect(anidb.searchCalls, 0, reason: '不可用的主源一次网络请求都不该发');
      expect(tmdb.searchCalls, 0, reason: '补充源不得接管规范身份');
    });

    test('主源可用时不碰其它源（单主源语义不变）', () async {
      final VideoMetadataWork primaryWork = _work(
        id: '1',
        title: 'Primary Show',
        provider: VideoMetadataProviderKind.anidb,
      );
      final VideoMetadataWork otherWork = _work(
        id: '2',
        title: 'Primary Show',
        provider: VideoMetadataProviderKind.tmdb,
      );
      final _FakeProvider anidb = _FakeProvider(
        kind: VideoMetadataProviderKind.anidb,
        searchResults: <VideoMetadataWork>[primaryWork],
        works: <String, VideoMetadataWork>{'1': primaryWork},
      );
      final _FakeProvider tmdb = _FakeProvider(
        kind: VideoMetadataProviderKind.tmdb,
        searchResults: <VideoMetadataWork>[otherWork],
        works: <String, VideoMetadataWork>{'2': otherWork},
      );

      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              anidb,
              tmdb,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.anidb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Primary Show'],
            ),
          );

      expect(result.providerKind, VideoMetadataProviderKind.anidb);
      expect(tmdb.searchCalls, 0);
    });

    test('绑定的 AniDB 主源不可用时不降级到其它源', () async {
      final _FakeProvider anidb = _FakeProvider(
        kind: VideoMetadataProviderKind.anidb,
        available: false,
        works: <String, VideoMetadataWork>{
          '42': _work(id: '42', title: 'Bound'),
        },
      );
      final VideoMetadataWork otherWork = _work(id: '9', title: 'Bound');
      final _FakeProvider tmdb = _FakeProvider(
        kind: VideoMetadataProviderKind.tmdb,
        searchResults: <VideoMetadataWork>[otherWork],
        works: <String, VideoMetadataWork>{'9': otherWork},
      );

      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              anidb,
              tmdb,
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.anidb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Bound'],
              confirmedLookup: const VideoMetadataLookup(
                provider: VideoMetadataProviderKind.anidb,
                externalId: '42',
                mediaKind: VideoMetadataMediaKind.tv,
              ),
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.providerUnavailable);
      expect(tmdb.searchCalls, 0);
    });

    test('单源不可用时报告具体来源', () async {
      final VideoMetadataResolution result =
          await VideoMetadataResolver(
            registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
              _FakeProvider(
                kind: VideoMetadataProviderKind.tmdb,
                available: false,
              ),
            ]),
          ).resolve(
            VideoMetadataResolveRequest(
              selectedProvider: VideoMetadataProviderKind.tmdb,
              mediaKind: VideoMetadataMediaKind.tv,
              titleCandidates: const <String>['Anything'],
            ),
          );

      expect(result.status, VideoMetadataResolutionStatus.providerUnavailable);
      expect(result.reason, contains('tmdb is not configured'));
      expect(result.providerKind, VideoMetadataProviderKind.tmdb);
    });
  });

  test('parseExplicitVideoMetadataIds recognizes supported URLs and tokens', () {
    final List<VideoMetadataLookup> values =
        parseExplicitVideoMetadataIds(const <String>[
          'https://anidb.net/anime/17617',
          'https://www.themoviedb.org/tv/1399-game-of-thrones',
          'bgm.tv/subject/253',
          'https://anilist.co/anime/11061/HUNTERHUNTER-2011/',
          '[doubanid=1292052]',
          '{[tmdbid=777;type=tv;g=5f8f42adf5c6b90036f0f123]}',
          '86',
        ], fallbackMediaKind: VideoMetadataMediaKind.tv);

    expect(
      values
          .map(
            (VideoMetadataLookup value) =>
                '${value.provider.name}:${value.externalId}:${value.mediaKind.name}',
          )
          .toList(),
      <String>[
        'anidb:17617:tv',
        'tmdb:1399:tv',
        'bangumi:253:tv',
        'anilist:11061:tv',
        'douban:1292052:tv',
        'tmdb:777:tv',
      ],
    );
    expect(values.last.episodeGroupId, '5f8f42adf5c6b90036f0f123');
  });
}

VideoMetadataWork _work({
  required String id,
  required String title,
  List<String> aliases = const <String>[],
  int? year,
  VideoMetadataMediaKind mediaKind = VideoMetadataMediaKind.tv,
  List<VideoMetadataSeason> seasons = const <VideoMetadataSeason>[],
  VideoMetadataProviderKind provider = VideoMetadataProviderKind.tmdb,
}) => VideoMetadataWork(
  provider: provider,
  kind: mediaKind,
  title: title,
  aliases: aliases,
  year: year,
  ids: <VideoMetadataId>[
    VideoMetadataId(type: provider.name, value: id, isDefault: true),
  ],
  seasons: seasons,
);

class _FakeProvider implements VideoMetadataProvider {
  _FakeProvider({
    required this.kind,
    this.searchResults = const <VideoMetadataWork>[],
    this.works = const <String, VideoMetadataWork>{},
    this.available = true,
    this.fetchError,
    this.searchError,
  });

  final VideoMetadataProviderKind kind;
  final List<VideoMetadataWork> searchResults;
  final Map<String, VideoMetadataWork> works;
  final bool available;

  /// 非 null 时 [fetchWork] 抛它（模拟资料源网络故障）。
  final Exception? fetchError;

  /// 非 null 时 [search] 抛它。
  final Exception? searchError;
  int searchCalls = 0;
  int fetchCalls = 0;

  @override
  VideoMetadataProviderKind get providerKind => kind;

  @override
  bool get isAvailable => available;

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async {
    searchCalls++;
    final Exception? error = searchError;
    if (error != null) throw error;
    return searchResults;
  }

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async {
    fetchCalls++;
    final Exception? error = fetchError;
    if (error != null) throw error;
    return works[lookup.externalId];
  }

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(
    VideoMetadataLookup lookup,
  ) async => works[lookup.externalId]?.seasons ?? const <VideoMetadataSeason>[];

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async => const <VideoMetadataEpisode>[];

  @override
  void close() {}
}

/// 记录每次搜索收到的 `year`；带年搜索返回 [searchResults]，去年份重搜返回
/// [yearlessResults]，用来钉住「带年 → 去年」计划表。
class _YearPlanProvider extends _FakeProvider {
  _YearPlanProvider({
    super.searchResults,
    required this.yearlessResults,
    super.works,
  }) : super(kind: VideoMetadataProviderKind.tmdb);

  final List<VideoMetadataWork> yearlessResults;
  final List<int?> searchYears = <int?>[];

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async {
    searchYears.add(request.year);
    searchCalls++;
    return request.year == null ? yearlessResults : searchResults;
  }
}

class _FakeEpisodeGroupProvider extends _FakeProvider
    implements VideoMetadataEpisodeGroupProvider {
  _FakeEpisodeGroupProvider({
    required super.searchResults,
    required super.works,
  }) : super(kind: VideoMetadataProviderKind.tmdb);

  int? requestedSeason;
  int? requestedEpisodeCount;

  @override
  Future<List<VideoMetadataEpisodeGroupSummary>> listEpisodeGroups(
    VideoMetadataLookup lookup,
  ) async => const <VideoMetadataEpisodeGroupSummary>[];

  @override
  Future<VideoMetadataLookup?> resolveEpisodeGroup(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
    int? episodeCount,
  }) async {
    requestedSeason = seasonNumber;
    requestedEpisodeCount = episodeCount;
    return VideoMetadataLookup(
      provider: lookup.provider,
      externalId: lookup.externalId,
      mediaKind: lookup.mediaKind,
      episodeGroupId: 'seasons',
    );
  }
}
