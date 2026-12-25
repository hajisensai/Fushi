/// 发布标题末尾的裸数字（`Babylon 5 - 01` / `Show 2 - 01`）在下载侧的不变量（BUG-6452）。
///
/// 逐格摆出一种库内情形，跑一次真实的订阅检查，再把该下的那几集交给整理器排位置，断言：
/// 不重复下载已有的、不漏下没有的、不移错。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_media_reference_codec.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:test/test.dart';

import 'release_number_placement.dart';

const int _nowAt = 1000;
const String _site = 'site-nyaa';
const String _provider = 'nyaa:$_site';
const String _externalId = 'work-1';
const int _releases = 4;

/// 数字是什么：作品名的一部分，资料里单独一季的续作，还是资料把它并进第 1 季的续作。
enum _Number { name, sequel, merged }

enum _Titles {
  /// 正名就写着。
  main,

  /// 正名写着，别名里还列着续作的叫法。
  mainWithSequelAlias,

  /// 正名是别的语言，别名只有一种叫法。
  foreign,

  /// 正名是别的语言，别名里 `X` 与 `X 2` 都有。
  foreignBothAliases,
}

enum _Library {
  empty,

  /// 按发布原名放着第 1、2 集，已经刮好。
  ownName,

  /// 明写着第 N 季的第 1～4 集。
  real,

  /// 旧版本下好的第 1、2 集，数字当季号改了名；任务记录还在。
  legacyJob,

  /// 同上，任务记录删了，订阅条目还记着发布标题。
  legacyItem,

  /// 同上，什么记录都没有。
  legacyNone,

  /// 旧版本误放的第 1、2 集（有任务记录），另有真的第 N 季第 3、4 集。
  legacyJobAndReal,
}

/// 第 4 集另有一份已经刮到对的位置。
enum _Fourth {
  none,

  /// 按发布原名放着。
  ownName,

  /// 在旧版本建的 `Season 0N/` 里、名字也是旧版本改的。
  legacyDirectory,
}

typedef _Cell = ({
  _Number number,
  _Titles titles,
  _Library library,
  _Fourth fourth,
  int? requested,
});

String _keyOf(_Cell c) =>
    '${c.number.name}|${c.titles.name}|${c.library.name}'
    '${c.fourth == _Fourth.none ? '' : '+${c.fourth.name}'}|${c.requested ?? '未写季'}';

final List<_Cell> _cells = <_Cell>[
  for (final _Number number in _Number.values)
    for (final _Titles titles in _Titles.values)
      if (number != _Number.name ||
          titles == _Titles.main ||
          titles == _Titles.foreign)
        for (final _Library library in _Library.values)
          for (final _Fourth fourth in _Fourth.values)
            if (fourth == _Fourth.none || library != _Library.real)
              for (final int? requested in <int?>[
                null,
                1,
                number == _Number.name ? 5 : 2,
              ])
                (
                  number: number,
                  titles: titles,
                  library: library,
                  fourth: fourth,
                  requested: requested,
                ),
];

/// 现有数据分不出来的情形：旧版本误放的文件没有任何记录，与真的第 N 季一模一样。按真的第 N 季
/// 算，那几集会再下一遍（待拍板，见 BUG-6452）。
bool _undecidable(_Cell c) =>
    c.number == _Number.name &&
    c.library == _Library.legacyNone &&
    c.fourth != _Fourth.legacyDirectory &&
    c.requested != 5;

class _World {
  _World(this.cell);

  final _Cell cell;

  bool get isName => cell.number == _Number.name;
  int get n => isName ? 5 : 2;
  String get base => isName ? 'Babylon' : 'Show';
  String get numbered => '$base $n';
  String get folder => title;

  String get title => switch (cell.titles) {
    _Titles.main || _Titles.mainWithSequelAlias => isName ? numbered : base,
    _ => '某部作品',
  };

  List<String> get aliases => switch (cell.titles) {
    _Titles.main => const <String>[],
    _Titles.mainWithSequelAlias => <String>[base, numbered],
    _Titles.foreign => <String>[if (isName) numbered else base],
    _Titles.foreignBothAliases => <String>[base, numbered],
  };

  String releaseName(int e) => '[SubsPlease] $numbered - 0$e [1080p]';

  /// 发布里第 [e] 集在资料里的位置。
  (int, int) truth(int e) => switch (cell.number) {
    _Number.name => (1, e),
    _Number.sequel => (2, e),
    _Number.merged => (1, 12 + e),
  };

  /// 明写第 N 季第 [e] 集在资料里的位置。
  (int, int) explicit(int e) =>
      cell.number == _Number.merged ? (1, 12 + e) : (n, e);

  bool get legacy => switch (cell.library) {
    _Library.legacyJob ||
    _Library.legacyItem ||
    _Library.legacyNone ||
    _Library.legacyJobAndReal => true,
    _ => false,
  };

  bool get hasJobs =>
      cell.library == _Library.legacyJob ||
      cell.library == _Library.legacyJobAndReal;

  String legacyPath(int e) => '$folder/Season 0$n/$folder - S0${n}E0$e.mkv';

  /// 库内文件 → 刮到的位置。
  Map<String, (int, int)> get files => <String, (int, int)>{
    if (!isName)
      for (int e = 1; e <= 12; e++)
        '$folder/[SubsPlease] $base - ${'$e'.padLeft(2, '0')} [1080p].mkv': (
          1,
          e,
        ),
    if (cell.library == _Library.ownName)
      for (int e = 1; e <= 2; e++) '$folder/${releaseName(e)}.mkv': truth(e),
    if (cell.library == _Library.real)
      for (int e = 1; e <= _releases; e++)
        '$folder/$numbered/$numbered S0${n}E0$e.mkv': explicit(e),
    if (legacy)
      for (int e = 1; e <= 2; e++) legacyPath(e): explicit(e),
    if (cell.library == _Library.legacyJobAndReal)
      for (int e = 3; e <= _releases; e++)
        '$folder/$numbered S0${n}E0$e.mkv': explicit(e),
    if (cell.fourth == _Fourth.ownName)
      '$folder/${releaseName(4)}.mkv': truth(4),
    if (cell.fourth == _Fourth.legacyDirectory) legacyPath(4): truth(4),
  };

  bool owned(int e) =>
      (cell.library == _Library.ownName && e <= 2) ||
      (legacy && e <= 2) ||
      (cell.fourth != _Fourth.none && e == 4) ||
      // 明写第 N 季的只有在数字真是季号、或用户要的就是第 N 季时才是同一集。
      ((cell.library == _Library.real ||
              (cell.library == _Library.legacyJobAndReal && e > 2)) &&
          (!isName || cell.requested == n));

  /// 要第 1 季时，资料并进第 1 季的续作也要；库里什么都说明不了它并没并时只能当成别的季。
  bool get wanted =>
      cell.requested != 1 ||
      switch (cell.number) {
        _Number.name => true,
        _Number.sequel => false,
        _Number.merged =>
          cell.library != _Library.empty || cell.fourth != _Fourth.none,
      };

  Set<int> get expected => <int>{
    if (wanted)
      for (int e = 1; e <= _releases; e++)
        if (!owned(e)) e,
  };

  Set<int> get expectedSeasons => switch (cell.number) {
    // 用户要的就是第 5 季：按第 5 季放；已有同名文件在第 1 季的跟着它。
    _Number.name => cell.requested == n ? <int>{1, n} : <int>{1},
    // 发布组按第 2 季编号，放进第 2 季目录，刮削再按资料绑。
    _ => <int>{2},
  };
}

class _Result {
  _Result(this.world, this.downloaded, this.placed);

  final _World world;
  final Set<int> downloaded;
  final Set<int> placed;

  Set<int> get duplicate => downloaded.difference(world.expected);
  Set<int> get missed => world.expected.difference(downloaded);
  bool get misplaced => !world.expectedSeasons.containsAll(placed);

  @override
  String toString() =>
      '重复下载 ${duplicate.toList()} 漏下 ${missed.toList()} '
      '放到第 ${placed.toList()} 季${misplaced ? '（错）' : ''}';
}

class _Candidate extends VideoResourceCandidate {
  _Candidate(String title)
    : super(
        providerId: 'nyaa',
        providerInstanceId: _site,
        releaseGroup: 'SubsPlease',
        resolution: '1080p',
        remoteId: title,
        title: title,
        providerPriority: 1,
        infoHash: title.codeUnits
            .map((int c) => c.toRadixString(16))
            .join()
            .padLeft(80, '0')
            .substring(40),
        trusted: true,
        seeders: 1,
      );
}

class _Provider implements VideoResourceProvider {
  _Provider(this.titles);

  final List<String> titles;

  @override
  String get id => _provider;

  @override
  int get priority => 1;

  @override
  Set<VideoDiscoveryCategory> get categories =>
      const <VideoDiscoveryCategory>{};

  @override
  Future<ProviderBatchResult<VideoResourceCandidate>> search(
    VideoResourceSearchRequest request,
  ) async => ProviderBatchResult<VideoResourceCandidate>.success(
    <VideoResourceCandidate>[
      for (final String title in titles) _Candidate(title),
    ],
  );

  @override
  Future<TorrentAddPayload> resolve(VideoResourceCandidate candidate) async =>
      throw UnimplementedError();

  @override
  void close() {}
}

Future<void> _addWork(FushiDatabase db, _World world, int sourceId) async {
  final Map<String, (int, int)> files = world.files;
  if (files.isEmpty) return;
  final int collectionId = await db.createMediaCollection(
    world.title,
    collectionType: 'playlist',
  );
  final int workId = await db.upsertVideoMetadataWork(
    VideoMetadataWorksCompanion.insert(
      collectionId: Value<int?>(collectionId),
      mediaType: 'tv',
      title: world.title,
      updatedAt: _nowAt,
    ),
  );
  await db.replaceVideoMetadataProviderIdentities(
    workId: workId,
    identities: <VideoMetadataProviderIdentitiesCompanion>[
      VideoMetadataProviderIdentitiesCompanion.insert(
        identityKey: 'work:$workId:anilist',
        provider: 'anilist',
        externalId: _externalId,
        isPrimary: const Value<bool>(true),
        updatedAt: _nowAt,
      ),
    ],
  );
  await db.replaceVideoMetadataSeasons(workId, <VideoMetadataSeasonsCompanion>[
    for (final int season in <int>{
      for (final (int season, _) in files.values) season,
    })
      VideoMetadataSeasonsCompanion.insert(
        workId: workId,
        seasonNumber: season,
        updatedAt: _nowAt,
      ),
  ]);
  for (final String file in files.keys) {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(file),
        title: Value<String>(file),
        videoPath: Value<StoredPath?>(rootRegistry.toStored('/v/$file')),
        sourceId: Value<int?>(sourceId),
      ),
    );
    await db.addToCollection(collectionId, MediaKind.video, file);
  }
  for (final VideoMetadataSeasonRow season in await db.getVideoMetadataSeasons(
    workId,
  )) {
    await db.replaceVideoMetadataEpisodes(
      season.id,
      <VideoMetadataEpisodesCompanion>[
        for (final MapEntry<String, (int, int)> file in files.entries)
          if (file.value.$1 == season.seasonNumber)
            VideoMetadataEpisodesCompanion.insert(
              seasonId: season.id,
              bookUid: Value<String?>(file.key),
              episodeNumber: file.value.$2,
              updatedAt: _nowAt,
            ),
      ],
    );
  }
}

Future<void> _addSubscription(
  FushiDatabase db,
  _World world,
  int sourceId, {
  required String id,
  required int? season,
  required bool due,
}) => db.upsertVideoDownloadSubscription(
  VideoDownloadSubscriptionsCompanion.insert(
    subscriptionId: id,
    resourceProvider: _provider,
    metadataProvider: const Value<String?>('anilist'),
    externalId: const Value<String?>(_externalId),
    mediaKind: 'tv',
    discoveryCategory: const Value<String?>('anime'),
    title: world.title,
    season: Value<int?>(season),
    identityJson: Value<String?>(
      encodeVideoMediaReference(
        VideoMediaReference(
          providerId: 'anilist',
          mediaId: _externalId,
          mediaKind: VideoMetadataMediaKind.tv,
          discoveryCategory: VideoDiscoveryCategory.anime,
          title: world.title,
          aliases: world.aliases,
        ),
      ),
    ),
    searchQuery: world.numbered,
    filterJson: Value<String>(
      jsonEncode(<String, Object?>{
        'strict': true,
        'releaseGroup': 'SubsPlease',
        'resolution': '1080p',
        'trustedOnly': true,
      }),
    ),
    backendKind: 'embedded',
    backendProfileId: const Value<String?>('embedded'),
    fingerprint: 'fp',
    category: const Value<String?>('fushi-video'),
    targetSourceId: Value<int?>(sourceId),
    enabled: Value<bool>(due),
    createdAt: _nowAt,
    updatedAt: _nowAt,
    nextCheckAt: Value<int?>(due ? _nowAt : null),
  ),
);

Future<void> _addLegacyRecords(
  FushiDatabase db,
  _World world,
  int sourceId,
) async {
  if (world.hasJobs) {
    for (int e = 1; e <= 2; e++) {
      await db.upsertVideoDownloadJob(
        VideoDownloadJobsCompanion.insert(
          jobId: 'legacy-$e',
          resourceProvider: 'other',
          selectedResourceId: 'legacy-$e',
          metadataProvider: const Value<String?>('anilist'),
          externalId: const Value<String?>(_externalId),
          mediaKind: 'tv',
          title: world.title,
          season: Value<int?>(world.n),
          backendKind: 'embedded',
          fingerprint: 'fp',
          targetSourceId: Value<int?>(sourceId),
          lifecycle: const Value<String>('completed'),
          createdAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
      await db.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: 'legacy-$e',
          originalRelativePath: '${world.releaseName(e)}.mkv',
          currentRelativePath: world.legacyPath(e),
          targetRelativePath: Value<String?>(world.legacyPath(e)),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStored('/v/${world.legacyPath(e)}'),
          ),
          season: Value<int?>(world.n),
          episode: Value<int?>(e),
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          createdAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
    }
  }
  if (world.cell.library == _Library.legacyItem) {
    await _addSubscription(
      db,
      world,
      sourceId,
      id: 'old',
      season: null,
      due: false,
    );
    for (int e = 1; e <= 2; e++) {
      await db.upsertVideoDownloadSubscriptionItem(
        VideoDownloadSubscriptionItemsCompanion.insert(
          subscriptionId: 'old',
          logicalItemKey: 'S0${world.n}E0$e',
          resourceProvider: _provider,
          selectedResourceId: 'legacy-$e',
          title: world.releaseName(e),
          season: Value<int?>(world.n),
          episode: Value<int?>(e),
          status: const Value<String>(
            VideoDownloadSubscriptionItemStatus.queued,
          ),
          discoveredAt: _nowAt,
          updatedAt: _nowAt,
        ),
      );
    }
  }
}

Future<_Result> _run(_Cell cell) async {
  final _World world = _World(cell);
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  final List<VideoDownloadEnqueueRequest> requests =
      <VideoDownloadEnqueueRequest>[];
  final VideoDownloadSubscriptionService service =
      VideoDownloadSubscriptionService(
        database: db,
        resourceRegistry: VideoResourceRegistry(<VideoResourceProvider>[
          _Provider(<String>[
            for (int e = 1; e <= _releases; e++) world.releaseName(e),
          ]),
        ]),
        enqueue: (VideoDownloadEnqueueRequest request) async {
          requests.add(request);
          final String id = 'job-${requests.length}';
          await db.upsertVideoDownloadJob(
            VideoDownloadJobsCompanion.insert(
              jobId: id,
              resourceProvider: _provider,
              selectedResourceId: request.resource.remoteId,
              metadataProvider: const Value<String?>('anilist'),
              externalId: const Value<String?>(_externalId),
              mediaKind: 'tv',
              title: request.media.title,
              season: Value<int?>(request.media.season),
              backendKind: 'embedded',
              fingerprint: 'fp',
              targetSourceId: Value<int?>(request.targetSourceId),
              createdAt: _nowAt,
              updatedAt: _nowAt,
            ),
          );
          return id;
        },
        workerId: 'w',
        now: () => DateTime.fromMillisecondsSinceEpoch(_nowAt),
      );
  try {
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'v',
        mediaKind: 'video',
        rootPath: '/v',
        createdAt: _nowAt,
      ),
    );
    await _addWork(db, world, sourceId);
    await _addLegacyRecords(db, world, sourceId);
    await _addSubscription(
      db,
      world,
      sourceId,
      id: 'sub',
      season: cell.requested,
      due: true,
    );
    await service.checkNow();
    final String? error = (await db.getVideoDownloadSubscription(
      'sub',
    ))!.lastError;
    if (error != null) fail(error);
    final Set<int> placed = <int>{};
    for (final VideoDownloadEnqueueRequest request in requests) {
      placed.add(
        await placedSeason(
          db,
          provider: 'anilist',
          externalId: _externalId,
          title: world.title,
          aliases: world.aliases,
          season: request.media.season,
          file: '${request.resource.title}.mkv',
        ),
      );
    }
    return _Result(world, <int>{
      for (final VideoDownloadEnqueueRequest request in requests)
        for (int e = 1; e <= _releases; e++)
          if (request.resource.title == world.releaseName(e)) e,
    }, placed);
  } finally {
    await service.dispose();
    await db.close();
  }
}

void main() {
  final String? dump = Platform.environment['RELEASE_MATRIX_DUMP'];
  group('发布标题末尾裸数字：不重下、不漏下、不移错', () {
    for (final _Cell cell in _cells) {
      test(_keyOf(cell), () async {
        final _Result result = await _run(cell);
        if (dump != null) {
          File(dump).writeAsStringSync(
            '${_keyOf(cell)}\t${result.duplicate.isEmpty ? 1 : 0}'
            '${result.missed.isEmpty ? 1 : 0}${result.misplaced ? 0 : 1}'
            '\t$result\n',
            mode: FileMode.append,
          );
          return;
        }
        if (_undecidable(cell)) {
          expect(result.duplicate, <int>{1, 2}, reason: '$result');
        } else {
          expect(result.duplicate, isEmpty, reason: '$result');
        }
        expect(result.missed, isEmpty, reason: '$result');
        expect(result.misplaced, isFalse, reason: '$result');
      });
    }
  });
}
