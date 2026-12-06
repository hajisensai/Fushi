// 发布载荷形态（batch6 N5）：持久值编解码、整理计划认形态、旧计划认形态、并列作品行判据。
import 'package:fushi_core/fushi_core.dart' show VideoDownloadJobFileRow;
import 'package:fushi_engine/media/video/download/release_payload.dart';
import 'package:fushi_engine/media/video/download/video_download_disc_payload.dart'
    show DownloadDiscFormat;
import 'package:fushi_engine/media/video/download/video_download_organizer.dart';
import 'package:test/test.dart';

VideoOrganizationFilePlan _file(
  int index,
  String target, {
  int? episode,
  bool siblingWork = false,
  VideoOrganizationDiscPlan? disc,
}) => VideoOrganizationFilePlan(
  backendFileIndex: index,
  originalRelativePath: 'src/$index',
  targetRelativePath: target,
  finalLocalPath: '/lib/$target',
  seasonNumber: episode == null ? null : 1,
  episodeNumber: episode,
  siblingWork: siblingWork,
  disc: disc,
);

VideoOrganizationPlan _plan(
  VideoOrganizationKind kind,
  List<VideoOrganizationFilePlan> files, {
  List<VideoOrganizationDiscPlan> discs = const <VideoOrganizationDiscPlan>[],
}) => VideoOrganizationPlan(
  remoteSourceRoot: '/lib',
  kind: kind,
  files: files,
  discs: discs,
);

const VideoOrganizationDiscPlan _disc = VideoOrganizationDiscPlan(
  format: DownloadDiscFormat.bluray,
  originalRootRelativePath: 'BD',
  targetRootRelativePath: 'Work (2020)/BD',
  finalLocalRootPath: '/lib/Work (2020)/BD',
);

VideoDownloadJobFileRow _row({required String kind, int? episode}) =>
    VideoDownloadJobFileRow(
      id: 1,
      jobId: 'job',
      originalRelativePath: 'a.mkv',
      currentRelativePath: 'a.mkv',
      kind: kind,
      episode: episode,
      selected: true,
      status: 'organized',
      createdAt: 0,
      updatedAt: 0,
    );

void main() {
  test('持久值逐字节冻结、可往返；认不出的值是 null', () {
    const List<ReleasePayload> all = <ReleasePayload>[
      LooseReleasePayload(),
      DiscReleasePayload(),
      SiblingWorksReleasePayload(),
      CollectionPackReleasePayload(),
    ];
    expect(all.map((ReleasePayload p) => p.stored), <String>[
      'loose',
      'disc',
      'siblingWorks',
      'collectionPack',
    ]);
    for (final ReleasePayload payload in all) {
      expect(ReleasePayload.parse(payload.stored), payload);
    }
    expect(ReleasePayload.parse(null), isNull);
    expect(ReleasePayload.parse('library'), isNull);
  });

  test('整理计划认形态：原盘 / 并列作品 / 多部电影 / 散装', () {
    expect(
      ReleasePayload.ofPlan(
        _plan(
          VideoOrganizationKind.movie,
          <VideoOrganizationFilePlan>[
            _file(0, 'Work (2020)/BD/BDMV/PLAYLIST/00001.mpls', disc: _disc),
          ],
          discs: <VideoOrganizationDiscPlan>[_disc],
        ),
      ),
      const DiscReleasePayload(),
    );
    expect(
      ReleasePayload.ofPlan(
        _plan(VideoOrganizationKind.episodic, <VideoOrganizationFilePlan>[
          _file(0, 'Show/Season 01/Show - S01E01.mkv', episode: 1),
          _file(1, 'Show/Sequel/Sequel [01].mkv', siblingWork: true),
        ]),
      ),
      const SiblingWorksReleasePayload(),
    );
    expect(
      ReleasePayload.ofPlan(
        _plan(VideoOrganizationKind.movie, <VideoOrganizationFilePlan>[
          _file(0, 'Movie (2020)/Movie (2020).mkv'),
          _file(1, 'Movie (2020)/Movie 2.mkv'),
        ]),
      ),
      const CollectionPackReleasePayload(),
    );
    // 特典不算正片：一部正片 + 一个 Extras 视频仍是散装。
    expect(
      ReleasePayload.ofPlan(
        _plan(VideoOrganizationKind.movie, <VideoOrganizationFilePlan>[
          _file(0, 'Movie (2020)/Movie (2020).mkv'),
          _file(1, 'Movie (2020)/Extras/NCOP.mkv'),
        ]),
      ),
      const LooseReleasePayload(),
    );
    // 散装视频 + 原盘：有散装视频要建条目，不是「只有原盘」。
    expect(
      ReleasePayload.ofPlan(
        _plan(
          VideoOrganizationKind.episodic,
          <VideoOrganizationFilePlan>[
            _file(0, 'Show/Season 01/Show - S01E01.mkv', episode: 1),
            _file(1, 'Work (2020)/BD/BDMV/PLAYLIST/00001.mpls', disc: _disc),
          ],
          discs: <VideoOrganizationDiscPlan>[_disc],
        ),
      ),
      const LooseReleasePayload(),
    );
  });

  test('旧计划按视频个数认形态', () {
    expect(
      ReleasePayload.ofLegacyVideoCount(movie: true, videoCount: 2),
      const CollectionPackReleasePayload(),
    );
    expect(
      ReleasePayload.ofLegacyVideoCount(movie: true, videoCount: 1),
      const LooseReleasePayload(),
    );
    expect(
      ReleasePayload.ofLegacyVideoCount(movie: false, videoCount: 5),
      const LooseReleasePayload(),
    );
  });

  test('并列作品行只在 siblingWorks 载荷里成立', () {
    final VideoDownloadJobFileRow noEpisode = _row(kind: 'video');
    expect(const SiblingWorksReleasePayload().isSiblingWork(noEpisode), isTrue);
    expect(
      const SiblingWorksReleasePayload().isSiblingWork(
        _row(kind: 'video', episode: 3),
      ),
      isFalse,
    );
    expect(
      const SiblingWorksReleasePayload().isSiblingWork(_row(kind: 'extra')),
      isFalse,
    );
    expect(const LooseReleasePayload().isSiblingWork(noEpisode), isFalse);
    expect(const DiscReleasePayload().hasLooseVideos, isFalse);
    expect(const CollectionPackReleasePayload().hasLooseVideos, isTrue);
  });
}
