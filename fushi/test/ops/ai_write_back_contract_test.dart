// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_types.dart';
import 'package:fushi/src/ops/ctl_manga_ocr_routes.dart';
import 'package:fushi/src/ops/ctl_video_player_routes.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_routes.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_media_link_assistant.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_plan.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_service.dart';
import 'package:fushi_engine/media/library_curate/library_curator.dart';
import 'package:fushi_engine/media/links/media_link_inference.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';

import '../helpers/ai_route_test_kit.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 守卫：交给外部 AI 的每一项都告诉它用哪个操作、什么参数写回。操作 id 与参数名写错时
/// 外部 AI 照抄过去只会得到 400，这里按真实的操作声明逐条核对。
void main() {
  final AiWriteBackContract contract = AiWriteBackContract(
    buildAppOpDeclarations().ops,
  );

  const AppVideoSubtitleTarget oneEpisode = AppVideoSubtitleTarget(
    title: 'S',
    work: SubtitleWorkContext(workKey: 'w', title: 'S'),
    bookUid: 'v1',
    episodes: <AppVideoSubtitleEpisode>[
      AppVideoSubtitleEpisode(bookUid: 'v1', videoPath: '/m/1.mkv', title: '1'),
    ],
  );
  const AppVideoSubtitleTarget season = AppVideoSubtitleTarget(
    title: 'S',
    work: SubtitleWorkContext(workKey: 'w', title: 'S'),
    collectionId: 7,
    episodes: <AppVideoSubtitleEpisode>[
      AppVideoSubtitleEpisode(bookUid: 'v1', videoPath: '/m/1.mkv', title: '1'),
      AppVideoSubtitleEpisode(bookUid: 'v1', videoPath: '/m/2.mkv', title: '2'),
      AppVideoSubtitleEpisode(bookUid: 'v2', videoPath: '/m/3.mkv', title: '3'),
    ],
  );
  const LibraryCurateGameUnit game = LibraryCurateGameUnit(
    id: 'g1',
    title: 'G',
  );
  const LibraryCurateBookUnit book = LibraryCurateBookUnit(
    id: 'book:b',
    title: 'B',
    volumes: <LibraryCurateBookVolume>[
      LibraryCurateBookVolume(
        bookKey: 'b',
        title: 'B',
        missingCover: true,
        fileNameTitle: false,
      ),
    ],
  );

  /// 源文件 → 它的每个构造点给出的写回，构造点数与源码里的一致（见最后一条）。
  final Map<String, List<List<List<Map<String, Object?>>> Function()>>
  builders = <String, List<List<List<Map<String, Object?>>> Function()>>{
    'lib/src/ops/ctl_manga_ocr_routes.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            for (final List<int>? chapters in <List<int>?>[
              null,
              <int>[1, 3],
            ])
              mangaOcrAiPendingItem(
                key: 'book:b',
                chapters: chapters,
              ).writeBack,
          ],
        ],
    'lib/src/ops/ctl_video_player_routes.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            graphicSubtitleOcrAiPendingItem(
              jobId: 'j1',
              bookUid: 'video/x',
              source: 'embedded:3',
            ).writeBack,
          ],
        ],
    'lib/src/ops/ctl_video_subtitle_routes.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            subtitleProofreadAiPendingItem(
              target: oneEpisode,
              jobId: 'j1',
              language: VideoSubtitleLanguage.japanese,
              collectionId: null,
            ).writeBack,
            subtitleProofreadAiPendingItem(
              target: season,
              jobId: 'j1',
              language: VideoSubtitleLanguage.japanese,
              collectionId: 7,
            ).writeBack,
          ],
        ],
    'packages/fushi_engine/lib/ai/ai_media_link_assistant.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            AiMediaLinkJudge.askTarget(const <MediaLinkCandidate>[]).writeBack,
          ],
        ],
    'packages/fushi_engine/lib/media/collections/library_organize/library_organize_service.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            for (final CollectionShelfDomain domain
                in CollectionShelfDomain.values)
              LibraryOrganizeService.askTarget(
                domain,
                const OrganizeChunk(
                  entries: <OrganizeEntry>[],
                  collections: <OrganizeCollectionFact>[],
                ),
              ).writeBack,
          ],
        ],
    'packages/fushi_engine/lib/media/library_curate/library_curator.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            LibraryCurator.placementAskTarget(
              'work:1',
              const <String, Map<String, Object?>>{},
            ).writeBack,
          ],
          () => <List<Map<String, Object?>>>[
            LibraryCurator.bookAskTarget(
              book,
              const <Map<String, Object?>>[],
            ).writeBack,
          ],
          () => <List<Map<String, Object?>>>[
            LibraryCurator.gameAskTarget(game).writeBack,
          ],
        ],
    'packages/fushi_engine/lib/media/video/subtitle/video_subtitle_backfill.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            for (final String? language in <String?>[null, 'ja'])
              subtitleBackfillAskTarget(
                SubtitleBackfillTarget(
                  bookUid: 'v1',
                  videoPath: '/m/1.mkv',
                  media: VideoMediaReference(
                    providerId: 'anilist',
                    mediaId: '1',
                    mediaKind: VideoMetadataMediaKind.tv,
                    discoveryCategory: VideoDiscoveryCategory.anime,
                    title: 'S',
                  ),
                  explicitLanguage: language,
                ),
              ).writeBack,
          ],
        ],
    // 视频作品识别；另一处构造点是没有目标时的兜底，只列功能的操作 id，id 由
    // `ai_route_guard_test.dart` 核对。
    'packages/fushi_engine/lib/ai/ai_agent_route.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => <List<Map<String, Object?>>>[
            aiVideoIdentityAskTarget(workId: 'book:v1', title: 'S').writeBack,
          ],
          () => const <List<Map<String, Object?>>>[],
        ],
    // 按宿主过滤写回时的复制，内容来自上面各处；超出上限不留正文的那份没有写回可给。
    'packages/fushi_cli/lib/src/ops/ai_pending.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => const <List<Map<String, Object?>>>[],
          () => const <List<Map<String, Object?>>>[],
        ],
    // 服务端没有写回字幕稿 / 识别文字的操作，写回如实为空，说明里写怎么改文件。
    'packages/fushi_server/lib/src/admin/admin_host_proxy.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => const <List<Map<String, Object?>>>[],
        ],
    'packages/fushi_server/lib/src/commands/ocr_commands.dart':
        <List<List<Map<String, Object?>>> Function()>[
          () => const <List<Map<String, Object?>>>[],
        ],
  };

  builders.forEach((
    String file,
    List<List<List<Map<String, Object?>>> Function()> sites,
  ) {
    test('$file：写回操作与参数照真实声明', () {
      for (final List<List<Map<String, Object?>>> Function() site in sites) {
        for (final List<Map<String, Object?>> writeBack in site()) {
          expect(writeBack, isNotEmpty);
          expect(contract.problems(writeBack), isEmpty);
        }
      }
    });
  });

  test('核对器认得出写错的操作、参数名、缺的必填与不合类型的值', () {
    List<String> problems(String op, Map<String, Object?> args) =>
        contract.problems(<Map<String, Object?>>[
          <String, Object?>{'op': op, 'args': args},
        ]);
    expect(problems('links.nope', const <String, Object?>{}), hasLength(1));
    expect(
      problems('links.accept', <String, Object?>{'endpoint': '<a>'}),
      hasLength(1),
    );
    expect(
      problems('links.accept', <String, Object?>{
        'endpoint': '<a>',
        'other': '<b>',
        'nope': 1,
      }),
      hasLength(1),
    );
    expect(
      problems('video.job.get', <String, Object?>{'id': 'j', 'wait': 'maybe'}),
      hasLength(1),
    );
  });

  test('每个构造点都登记', () {
    final RegExp site = RegExp(
      r'(?<!class )\b(?:AiAskTarget|AiPendingItem)\((?!\{)',
    );
    expect(
      <String, int>{
        for (final SourceFile f in productDartSources())
          if (site.allMatches(f.masked).length case final int n when n > 0)
            f.path.replaceFirst('../', ''): n,
      },
      <String, int>{
        for (final MapEntry<String, List<Object>> e in builders.entries)
          e.key: e.value.length,
      },
    );
  });
}
