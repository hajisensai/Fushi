import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi_core/fushi_core.dart';

VideoBookRow _book(String uid, String path) => VideoBookRow(
  bookUid: uid,
  title: uid,
  videoPath: rootRegistry.toStored(path),
  lastPositionMs: 0,
  currentEpisode: 0,
);

VideoMetadataEpisodeRow _canonicalEpisode({
  required int id,
  required int seasonId,
  required String bookUid,
  required int episodeNumber,
}) => VideoMetadataEpisodeRow(
  id: id,
  seasonId: seasonId,
  bookUid: bookUid,
  episodeNumber: episodeNumber,
  updatedAt: 1,
);

void main() {
  setUp(() => rootRegistry.registerRoots(StorageRootTable.none));

  group('firstMissingCollectionEpisode', () {
    test('0-based 本地文件 [00]..[11] 绑定到规范集号 1..12（总数 12）时不误报缺集', () {
      final List<CollectionEpisodeSlot> slots = <CollectionEpisodeSlot>[
        for (int i = 0; i < 12; i++)
          CollectionEpisodeSlot.local(
            _book(
              'oad-$i',
              '/anime/kiss/kiss×sis OAD [${i.toString().padLeft(2, '0')}].mkv',
            ),
          ),
      ];
      final Map<String, List<VideoMetadataEpisodeRow>> canonical =
          <String, List<VideoMetadataEpisodeRow>>{
            for (int i = 0; i < 12; i++)
              'oad-$i': <VideoMetadataEpisodeRow>[
                _canonicalEpisode(
                  id: i + 1,
                  seasonId: 100,
                  bookUid: 'oad-$i',
                  episodeNumber: i + 1,
                ),
              ],
          };

      expect(
        firstMissingCollectionEpisode(
          slots: slots,
          canonicalEpisodesByUid: canonical,
          canonicalSeasonNumberById: const <int, int>{100: 1},
          scrapedEpisodeCount: 12,
        ),
        isNull,
      );
    });

    test('仅缺第 12 集（[00]..[10] 绑 1..11，总数 12）返回 12；中间缺第 2 集返回 2', () {
      final List<CollectionEpisodeSlot> missingTail = <CollectionEpisodeSlot>[
        for (int i = 0; i < 11; i++)
          CollectionEpisodeSlot.local(
            _book(
              'oad-$i',
              '/anime/kiss/kiss×sis OAD [${i.toString().padLeft(2, '0')}].mkv',
            ),
          ),
      ];
      final Map<String, List<VideoMetadataEpisodeRow>> tailCanonical =
          <String, List<VideoMetadataEpisodeRow>>{
            for (int i = 0; i < 11; i++)
              'oad-$i': <VideoMetadataEpisodeRow>[
                _canonicalEpisode(
                  id: i + 1,
                  seasonId: 100,
                  bookUid: 'oad-$i',
                  episodeNumber: i + 1,
                ),
              ],
          };

      expect(
        firstMissingCollectionEpisode(
          slots: missingTail,
          canonicalEpisodesByUid: tailCanonical,
          canonicalSeasonNumberById: const <int, int>{100: 1},
          scrapedEpisodeCount: 12,
        ),
        12,
      );

      final List<CollectionEpisodeSlot> missingMid = <CollectionEpisodeSlot>[
        CollectionEpisodeSlot.local(_book('oad-0', '/anime/kiss/OAD [00].mkv')),
        CollectionEpisodeSlot.local(_book('oad-2', '/anime/kiss/OAD [02].mkv')),
      ];
      final Map<String, List<VideoMetadataEpisodeRow>> midCanonical =
          <String, List<VideoMetadataEpisodeRow>>{
            'oad-0': <VideoMetadataEpisodeRow>[
              _canonicalEpisode(
                id: 1,
                seasonId: 100,
                bookUid: 'oad-0',
                episodeNumber: 1,
              ),
            ],
            'oad-2': <VideoMetadataEpisodeRow>[
              _canonicalEpisode(
                id: 3,
                seasonId: 100,
                bookUid: 'oad-2',
                episodeNumber: 3,
              ),
            ],
          };

      expect(
        firstMissingCollectionEpisode(
          slots: missingMid,
          canonicalEpisodesByUid: midCanonical,
          canonicalSeasonNumberById: const <int, int>{100: 1},
          scrapedEpisodeCount: 12,
        ),
        2,
      );
    });

    test('仅绑在 Season 0 特典季的成员不计入正片；未绑定槽回落文件名', () {
      final List<CollectionEpisodeSlot> slots = <CollectionEpisodeSlot>[
        CollectionEpisodeSlot.local(_book('ep-1', '/anime/show/Show - 01.mkv')),
        CollectionEpisodeSlot.local(
          _book('sp-1', '/anime/show/Special - 02.mkv'),
        ),
        CollectionEpisodeSlot.local(_book('ep-3', '/anime/show/Show - 03.mkv')),
      ];

      expect(
        firstMissingCollectionEpisode(
          slots: slots,
          canonicalEpisodesByUid: <String, List<VideoMetadataEpisodeRow>>{
            'ep-1': <VideoMetadataEpisodeRow>[
              _canonicalEpisode(
                id: 1,
                seasonId: 100,
                bookUid: 'ep-1',
                episodeNumber: 1,
              ),
            ],
            'sp-1': <VideoMetadataEpisodeRow>[
              _canonicalEpisode(
                id: 2,
                seasonId: 99,
                bookUid: 'sp-1',
                episodeNumber: 1,
              ),
            ],
          },
          canonicalSeasonNumberById: const <int, int>{99: 0, 100: 1},
          scrapedEpisodeCount: 3,
        ),
        2,
      );
    });
  });
}
