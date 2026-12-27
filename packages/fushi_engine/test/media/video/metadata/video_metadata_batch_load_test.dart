// 作品资料整批装载（perf 1223）：从属表各读一次、人物 / 角色整批共用；语句数与作品数、
// 集数、演职员数无关；批量读口的分组与组内顺序同单条读口。
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_wire.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_work_loader.dart';
import 'package:test/test.dart';

import '../../../support/query_counter.dart';

typedef _Identity = ({String provider, String externalId});

void main() {
  late QueryCounter counter;
  late FushiDatabase db;

  setUp(() async {
    counter = QueryCounter();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    // 造「引用的行已不在」要绕过外键；级联也关掉，好让断言看的是装载自己的取舍。
    await db.customStatement('PRAGMA foreign_keys = OFF');
  });
  tearDown(() => db.close());

  Future<int> put<T extends Table, D>(
    TableInfo<T, D> table,
    Insertable<D> row,
  ) => db.into(table).insert(row);

  Future<int> work(String uid, {String mediaType = 'tv'}) => put(
    db.videoMetadataWorks,
    VideoMetadataWorksCompanion.insert(
      bookUid: Value<String?>(uid),
      mediaType: mediaType,
      title: uid,
      updatedAt: 1,
    ),
  );

  Future<void> identity(
    String provider,
    String externalId, {
    int? workId,
    int? seasonId,
    int? episodeId,
    String? personKey,
    String? characterKey,
    bool primary = false,
  }) => put(
    db.videoMetadataProviderIdentities,
    VideoMetadataProviderIdentitiesCompanion.insert(
      identityKey:
          '$workId/$seasonId/$episodeId/$personKey/$characterKey/$provider',
      workId: Value<int?>(workId),
      seasonId: Value<int?>(seasonId),
      episodeId: Value<int?>(episodeId),
      personKey: Value<String?>(personKey),
      characterKey: Value<String?>(characterKey),
      provider: provider,
      externalId: externalId,
      isPrimary: Value<bool>(primary),
      updatedAt: 1,
    ),
  );

  Future<int> season(int workId, int number) => put(
    db.videoMetadataSeasons,
    VideoMetadataSeasonsCompanion.insert(
      workId: workId,
      seasonNumber: number,
      updatedAt: 1,
    ),
  );

  Future<int> episode(int seasonId, int number, {String? uid}) => put(
    db.videoMetadataEpisodes,
    VideoMetadataEpisodesCompanion.insert(
      seasonId: seasonId,
      episodeNumber: number,
      title: Value<String?>('e$number'),
      bookUid: Value<String?>(uid),
      updatedAt: 1,
    ),
  );

  Future<void> person(String key) => put(
    db.videoMetadataPeople,
    VideoMetadataPeopleCompanion.insert(
      personKey: key,
      name: 'name $key',
      updatedAt: 1,
    ),
  );

  Future<void> character(String key) => put(
    db.videoMetadataCharacters,
    VideoMetadataCharactersCompanion.insert(
      characterKey: key,
      name: 'name $key',
      updatedAt: 1,
    ),
  );

  Future<int> credit(
    String personKey,
    int order, {
    int? workId,
    int? episodeId,
    String? characterKey,
    String kind = 'voice_actor',
    String role = '',
  }) => put(
    db.videoMetadataCredits,
    VideoMetadataCreditsCompanion.insert(
      workId: Value<int?>(workId),
      episodeId: Value<int?>(episodeId),
      personKey: personKey,
      characterKey: Value<String?>(characterKey),
      creditKind: kind,
      roleName: Value<String>(role),
      sortOrder: Value<int>(order),
    ),
  );

  Future<int> image(
    String kind,
    int position, {
    int? workId,
    int? seasonId,
    int? episodeId,
  }) => put(
    db.videoMetadataImages,
    VideoMetadataImagesCompanion.insert(
      workId: Value<int?>(workId),
      seasonId: Value<int?>(seasonId),
      episodeId: Value<int?>(episodeId),
      provider: 'tmdb',
      kind: kind,
      position: Value<int>(position),
      remoteUrl: '$workId/$seasonId/$episodeId/$kind/$position',
      updatedAt: 1,
    ),
  );

  Future<void> term(int workId, String kind, String name, int order) async {
    await db
        .into(db.videoMetadataTerms)
        .insertOnConflictUpdate(
          VideoMetadataTermsCompanion.insert(
            termKey: '$kind:$name',
            kind: kind,
            name: name,
            normalizedName: name,
          ),
        );
    await put(
      db.videoMetadataWorkTerms,
      VideoMetadataWorkTermsCompanion.insert(
        workId: workId,
        termKey: '$kind:$name',
        sortOrder: Value<int>(order),
      ),
    );
  }

  Future<void> extra(int workId, String title, int order) => put(
    db.videoMetadataExtras,
    VideoMetadataExtrasCompanion.insert(
      extraKey: '$workId/$title',
      workId: workId,
      kind: 'trailer',
      sourceKind: 'online',
      title: title,
      remoteUrl: Value<String?>('https://example/$title'),
      sortOrder: Value<int>(order),
      updatedAt: 1,
    ),
  );

  /// 每张从属表都有行、插入顺序故意与应有顺序相反的一部作品。
  Future<int> fullWork(String uid, {int episodes = 2}) async {
    final int id = await work(uid);
    await identity('tmdb', '$uid-tmdb', workId: id);
    await identity('mal', '$uid-mal', workId: id);
    await identity('anidb', '$uid-anidb', workId: id, primary: true);
    await term(id, 'genre', '$uid second', 2);
    await term(id, 'genre', '$uid first', 1);
    await extra(id, 'b', 2);
    await extra(id, 'a', 1);
    await image('cover', 1, workId: id);
    await image('cover', 0, workId: id);
    await image('backdrop', 0, workId: id);
    await credit('shared', 2, workId: id, characterKey: 'hero');
    await credit('own $uid', 1, workId: id, role: 'as $uid');
    await person('own $uid');
    for (final int number in <int>[2, 1]) {
      final int seasonId = await season(id, number);
      await identity('tmdb', '$uid-s$number', seasonId: seasonId);
      await image('cover', 0, seasonId: seasonId);
      for (int e = episodes; e >= 1; e--) {
        final int episodeId = await episode(seasonId, e);
        await identity('tmdb', '$uid-s$number-e$e', episodeId: episodeId);
        await image('thumb', 0, episodeId: episodeId);
        await credit('shared', 1, episodeId: episodeId, kind: 'guest');
      }
    }
    return id;
  }

  Future<List<VideoMetadataWorkRow>> rows() async =>
      (await db.getAllVideoMetadataWorks())..sort(
        (VideoMetadataWorkRow a, VideoMetadataWorkRow b) =>
            a.id.compareTo(b.id),
      );

  Object? wire(VideoMetadataWork? work) =>
      work == null ? null : encodeVideoMetadataWork(work);

  test('整批装载：各子表的顺序、归属与共用人物', () async {
    await person('shared');
    await character('hero');
    await identity('mal', 'p', personKey: 'shared');
    await identity('mal', 'c', characterKey: 'hero');
    await fullWork('A');
    await fullWork('B');

    final List<VideoMetadataWorkLoad> loads = await loadVideoMetadataWorks(
      db,
      await rows(),
    );
    expect(loads.map((VideoMetadataWorkLoad l) => l.row.bookUid), <String>[
      'A',
      'B',
    ]);
    for (final VideoMetadataWorkLoad load in loads) {
      final String uid = load.row.bookUid!;
      final VideoMetadataWork work = load.work!;
      expect(work.provider, VideoMetadataProviderKind.anidb);
      expect(load.lookup!.externalId, '$uid-anidb');
      expect(work.ids.map((VideoMetadataId i) => i.value), <String>[
        '$uid-anidb',
        '$uid-mal',
        '$uid-tmdb',
      ], reason: '主身份在前，其余按 provider');
      expect(work.genres, <String>['$uid first', '$uid second']);
      expect(work.extras.map((VideoMetadataExtra e) => e.title), <String>[
        'a',
        'b',
      ]);
      expect(
        work.images.map(
          (VideoMetadataImage i) => i.url.split('/').skip(3).join('/'),
        ),
        <String>['backdrop/0', 'cover/0', 'cover/1'],
      );
      expect(
        work.credits.map((VideoMetadataCredit c) => c.person.name),
        <String>['name own $uid', 'name shared'],
      );
      expect(work.credits.first.roleName, 'as $uid');
      expect(work.credits.last.roleName, isNull, reason: '空串 = 没有角色名');
      expect(work.credits.last.character!.name, 'name hero');
      expect(work.credits.last.character!.ids.single.value, 'c');
      expect(work.credits.last.person.ids.single.value, 'p');
      expect(work.seasons.map((VideoMetadataSeason s) => s.seasonNumber), <int>[
        1,
        2,
      ]);
      for (final VideoMetadataSeason s in work.seasons) {
        expect(s.title, '', reason: 'DB 可空、模型必填');
        expect(s.ids.single.value, '$uid-s${s.seasonNumber}');
        expect(s.images, hasLength(1));
        expect(
          s.episodes.map((VideoMetadataEpisode e) => e.episodeNumber),
          <int>[1, 2],
        );
        for (final VideoMetadataEpisode e in s.episodes) {
          expect(
            e.ids.single.value,
            '$uid-s${s.seasonNumber}-e${e.episodeNumber}',
          );
          expect(e.seasonNumber, s.seasonNumber);
          expect(e.images, hasLength(1));
          expect(e.credits.single.person.name, 'name shared');
        }
      }
    }
    expect(
      loads.first.work!.credits.last.person,
      same(loads.last.work!.credits.last.person),
      reason: '人物在整批里只建一份模型',
    );
  });

  test('单作品入口与整批逐项相同；没有任何从属行的作品照样装载', () async {
    await person('shared');
    await character('hero');
    await fullWork('A');
    final int bare = await work('bare', mediaType: 'movie');
    await identity('mal', '1', workId: bare, primary: true);
    final List<VideoMetadataWorkRow> all = await rows();
    final List<VideoMetadataWorkLoad> loads = await loadVideoMetadataWorks(
      db,
      all,
    );
    for (int i = 0; i < all.length; i++) {
      expect(
        wire(loads[i].work),
        wire(await loadVideoMetadataWork(db, all[i])),
      );
    }
    final VideoMetadataWork empty = loads.last.work!;
    expect(empty.seasons, isEmpty);
    expect(empty.credits, isEmpty);
    expect(empty.images, isEmpty);
    expect(empty.genres, isEmpty);
    expect(empty.extras, isEmpty);
  });

  test('坏行 / 没有身份 / 引用行已不在，都只影响自己', () async {
    await person('shared');
    await fullWork('A'); // hero 角色行不存在
    final int damaged = await work('damaged', mediaType: 'bogus');
    await identity('mal', '1', workId: damaged, primary: true);
    await work('skeleton'); // 没有身份
    final int orphan = await work('orphan');
    await identity('mal', '2', workId: orphan, primary: true);
    await credit('gone', 1, workId: orphan); // 人物行不存在
    await credit('shared', 2, workId: orphan, kind: 'who knows');
    await credit('shared', 3, workId: orphan);

    final Map<String, VideoMetadataWorkLoad> loads =
        <String, VideoMetadataWorkLoad>{
          for (final VideoMetadataWorkLoad l in await loadVideoMetadataWorks(
            db,
            await rows(),
          ))
            l.row.bookUid!: l,
        };
    expect(loads['A']!.work!.credits.last.person.name, 'name shared');
    expect(loads['A']!.work!.credits.last.character, isNull);
    expect(loads['damaged']!.work, isNull);
    expect(loads['damaged']!.damaged, isA<StateError>());
    expect(loads['skeleton']!.work, isNull);
    expect(loads['skeleton']!.damaged, isNull);
    expect(loads['orphan']!.work!.credits.single.order, 3);
    await expectLater(
      loadVideoMetadataWork(db, loads['damaged']!.row),
      throwsStateError,
      reason: '单作品入口对坏行照旧抛出',
    );
  });

  test('语句数与作品数、集数、演职员数无关；空集不查库', () async {
    await person('shared');
    await character('hero');
    await fullWork('A', episodes: 1);
    counter.reset();
    await loadVideoMetadataWorks(db, await rows());
    final int small = counter.selects.length;

    for (int i = 0; i < 6; i++) {
      await fullWork('W$i', episodes: 12);
    }
    final List<VideoMetadataWorkRow> all = await rows();
    counter.reset();
    await loadVideoMetadataWorks(db, all);
    expect(counter.selects.length, small - 1, reason: '只差上面那条列作品');

    counter.reset();
    expect(
      await loadVideoMetadataWorks(db, const <VideoMetadataWorkRow>[]),
      isEmpty,
    );
    expect(counter.selects, isEmpty);
  });

  test('改了从属行再装载，读到的是新值', () async {
    await person('shared');
    await character('hero');
    await fullWork('A');
    final List<VideoMetadataWorkRow> all = await rows();
    await loadVideoMetadataWorks(db, all);
    await db.customStatement(
      "UPDATE video_metadata_people SET name = 'renamed' "
      "WHERE person_key = 'shared'",
    );
    expect(
      (await loadVideoMetadataWorks(
        db,
        all,
      )).single.work!.credits.last.person.name,
      'renamed',
    );
  });

  test('按 provider 身份整批取作品、整批取季集：同单条读口，语句数固定', () async {
    final List<int> ids = <int>[for (int i = 0; i < 4; i++) await work('w$i')];
    // 同一身份挂在两部作品上：主身份那部赢，与 identityKey 的先后无关。
    await identity('tmdb', 'shared', workId: ids[0]);
    await identity('tmdb', 'shared', workId: ids[1], primary: true);
    // 交叉组合 (anilist, shared) 不存在；别的归属用同一 id 也不算作品。
    await identity('anilist', '7', workId: ids[2]);
    final int s1 = await season(ids[0], 1);
    final int s0 = await season(ids[0], 0);
    await identity('anilist', 'season-only', seasonId: s1);
    await episode(s1, 2);
    await episode(s1, 1);
    await season(ids[1], 1);

    const List<_Identity> keys = <_Identity>[
      (provider: 'tmdb', externalId: 'shared'),
      (provider: 'anilist', externalId: '7'),
      (provider: 'tmdb', externalId: '7'),
      (provider: 'anilist', externalId: 'shared'),
      (provider: 'anilist', externalId: 'season-only'),
    ];
    counter.reset();
    final Map<_Identity, VideoMetadataWorkRow> works = await db
        .getVideoMetadataWorksByProviderIdentities(keys);
    expect(counter.selects, hasLength(2));
    expect(
      works.map(
        (_Identity key, VideoMetadataWorkRow row) =>
            MapEntry<_Identity, int>(key, row.id),
      ),
      <_Identity, int>{
        (provider: 'tmdb', externalId: 'shared'): ids[1],
        (provider: 'anilist', externalId: '7'): ids[2],
      },
    );
    for (final (:String provider, :String externalId) in keys) {
      expect(
        works[(provider: provider, externalId: externalId)],
        await db.getVideoMetadataWorkByProviderIdentity(
          provider: provider,
          externalId: externalId,
        ),
        reason: '$provider/$externalId',
      );
    }

    counter.reset();
    final Map<int, List<VideoMetadataSeasonEpisodes>> seasons = await db
        .getVideoMetadataSeasonsWithEpisodesOfWorks(ids);
    expect(counter.selects, hasLength(2));
    expect(seasons.keys, unorderedEquals(<int>[ids[0], ids[1]]));
    expect(
      seasons[ids[0]]!.map((VideoMetadataSeasonEpisodes s) => s.season.id),
      <int>[s0, s1],
    );
    for (final int id in ids) {
      final List<VideoMetadataSeasonEpisodes> single = await db
          .getVideoMetadataSeasonsWithEpisodes(id);
      final List<VideoMetadataSeasonEpisodes> batch =
          seasons[id] ?? const <VideoMetadataSeasonEpisodes>[];
      expect(
        batch.map((VideoMetadataSeasonEpisodes s) => s.season),
        single.map((VideoMetadataSeasonEpisodes s) => s.season),
      );
      for (int i = 0; i < batch.length; i++) {
        expect(batch[i].episodes, single[i].episodes);
      }
    }

    counter.reset();
    expect(
      await db.getVideoMetadataWorksByProviderIdentities(
        const <_Identity>[],
      ),
      isEmpty,
    );
    expect(
      await db.getVideoMetadataSeasonsWithEpisodesOfWorks(const <int>[]),
      isEmpty,
    );
    expect(counter.selects, isEmpty);
  });

  test('批量读口与单条读口逐项相同，语句数固定', () async {
    final int collectionId = await db.createMediaCollection(
      'C',
      collectionType: 'playlist',
    );
    final List<String> uids = <String>['v3', 'gone', 'v1', 'v2'];
    for (final String uid in uids) {
      if (uid != 'gone') {
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: uid,
            videoPath: rootRegistry.toStored('D:/v/$uid.mkv'),
          ),
        );
      }
      await db.addToCollection(collectionId, MediaKind.video, uid);
    }
    await db.addToCollection(collectionId, MediaKind.epub, 'book');
    final int workId = await work('v1');
    await identity('mal', '1', workId: workId, primary: true);
    for (final int number in <int>[2, 1]) {
      final int seasonId = await season(workId, number);
      await episode(seasonId, 5, uid: 'v1');
      await episode(seasonId, 3, uid: 'v1');
      await episode(seasonId, 4);
    }
    for (final (String kind, int position) in <(String, int)>[
      ('logo', 0),
      ('backdrop', 1),
      ('backdrop', 0),
    ]) {
      await put(
        db.mediaImages,
        MediaImagesCompanion.insert(
          bookUid: const Value<String?>('v1'),
          kind: kind,
          position: Value<int>(position),
          path: rootRegistry.toStored('D:/i/$kind$position.jpg'),
        ),
      );
    }

    counter.reset();
    final List<VideoBookRow> members = await db.getCollectionVideoBooks(
      collectionId,
    );
    expect(counter.selects, hasLength(2));
    expect(members.map((VideoBookRow r) => r.bookUid), <String>[
      'v3',
      'v1',
      'v2',
    ], reason: '合集内顺序；书与没有本机行的成员不在里面');
    expect(await db.getCollectionVideoBooks(collectionId + 1), isEmpty);

    final Map<String, List<VideoMetadataEpisodeRow>> episodes = await db
        .getVideoMetadataEpisodesOfBooks(uids);
    expect(episodes, <String, List<VideoMetadataEpisodeRow>>{
      'v1': await db.getVideoMetadataEpisodesByBook('v1'),
    });
    expect(await db.getMediaImagesForBooks(uids), <String, List<MediaImageRow>>{
      'v1': await db.getMediaImagesForBook('v1'),
    });
    expect(
      await db.getVideoMetadataIdentitiesOfWorks(<int>[workId, workId + 1]),
      <int, List<VideoMetadataProviderIdentityRow>>{
        workId: await db.getVideoMetadataProviderIdentities(workId: workId),
      },
    );

    counter.reset();
    final List<VideoMetadataSeasonEpisodes> seasons = await db
        .getVideoMetadataSeasonsWithEpisodes(workId);
    expect(counter.selects, hasLength(2));
    final List<int> seasonIds = <int>[
      for (final VideoMetadataSeasonEpisodes s in seasons) s.season.id,
    ];
    counter.reset();
    final Map<int, List<VideoMetadataProviderIdentityRow>> seasonIdentities =
        await db.getVideoMetadataIdentitiesOfSeasons(seasonIds);
    expect(counter.selects, hasLength(1));
    for (final int id in seasonIds) {
      expect(
        seasonIdentities[id] ?? const <VideoMetadataProviderIdentityRow>[],
        await db.getVideoMetadataProviderIdentities(seasonId: id),
      );
    }
    final List<int> episodeIds = <int>[
      for (final VideoMetadataSeasonEpisodes s in seasons)
        for (final VideoMetadataEpisodeRow e in s.episodes) e.id,
    ];
    counter.reset();
    final Map<int, List<VideoMetadataProviderIdentityRow>> episodeIdentities =
        await db.getVideoMetadataIdentitiesOfEpisodes(episodeIds);
    expect(counter.selects, hasLength(1));
    for (final int id in episodeIds) {
      expect(
        episodeIdentities[id] ?? const <VideoMetadataProviderIdentityRow>[],
        await db.getVideoMetadataProviderIdentities(episodeId: id),
      );
    }
    expect(
      seasons.map((VideoMetadataSeasonEpisodes s) => s.season),
      await db.getVideoMetadataSeasons(workId),
    );
    for (final VideoMetadataSeasonEpisodes s in seasons) {
      expect(s.episodes, await db.getVideoMetadataEpisodes(s.season.id));
    }

    counter.reset();
    final List<VideoEpisodeSlotRow> bound = await db.getVideoEpisodeSlots(
      boundOnly: true,
    );
    expect(counter.rows, 4, reason: '没有绑文件的分集不搬过来');
    expect(
      counter.selects.single,
      isNot(contains('overview')),
      reason: '窄投影：不搬简介',
    );
    expect(
      bound.map((VideoEpisodeSlotRow e) => (e.bookUid, e.episodeNumber)),
      <(String, int)>[('v1', 3), ('v1', 5), ('v1', 3), ('v1', 5)],
    );
    expect(await db.getVideoEpisodeSlots(boundOnly: false), hasLength(6));

    counter.reset();
    expect(await db.videoBooksByUids(const <String>[]), isEmpty);
    expect(await db.getMediaImagesForBooks(const <String>[]), isEmpty);
    expect(await db.getEpubBooksByUids(const <String>[]), isEmpty);
    expect(await db.getSrtBooksByUids(const <String>[]), isEmpty);
    expect(await db.getMediaCollectionsByIds(const <int>[]), isEmpty);
    expect(counter.selects, isEmpty);
  });

  test('多部作品的季与分集、按资料源身份找作品：语句数与作品数无关', () async {
    final List<int> works = <int>[
      for (int i = 0; i < 5; i++) await work('w$i'),
    ];
    for (final int id in works) {
      await identity('anilist', 'a$id', workId: id);
      for (final int number in <int>[2, 1]) {
        final int s = await season(id, number);
        await episode(s, 2);
        await episode(s, 1);
      }
    }
    // 两部作品都认同一个身份：主身份优先，与单条读口一致。
    await identity('tmdb', 'shared', workId: works[0]);
    await identity('tmdb', 'shared', workId: works[1], primary: true);

    counter.reset();
    final Map<int, List<VideoMetadataSeasonEpisodes>> seasons = await db
        .getVideoMetadataSeasonsWithEpisodesOfWorks(works);
    final Map<({String provider, String externalId}), VideoMetadataWorkRow>
    found = await db.getVideoMetadataWorksByProviderIdentities(
      <({String provider, String externalId})>[
        for (final int id in works) (provider: 'anilist', externalId: 'a$id'),
        (provider: 'tmdb', externalId: 'shared'),
        // 同一个外部 id、别的资料源：不认。
        (provider: 'mal', externalId: 'shared'),
      ],
    );
    expect(counter.selects, hasLength(4));

    expect(seasons.keys, unorderedEquals(works));
    expect(
      seasons[works[3]]!.map(
        (VideoMetadataSeasonEpisodes s) => (
          s.season.seasonNumber,
          s.episodes
              .map((VideoMetadataEpisodeRow e) => e.episodeNumber)
              .join(','),
        ),
      ),
      <(int, String)>[(1, '1,2'), (2, '1,2')],
    );
    expect(found, hasLength(6));
    for (final int id in works) {
      expect(found[(provider: 'anilist', externalId: 'a$id')]!.id, id);
    }
    expect(
      found[(provider: 'tmdb', externalId: 'shared')]!.id,
      (await db.getVideoMetadataWorkByProviderIdentity(
        provider: 'tmdb',
        externalId: 'shared',
      ))!.id,
    );

    counter.reset();
    expect(
      await db.getVideoMetadataSeasonsWithEpisodesOfWorks(const <int>[]),
      isEmpty,
    );
    expect(
      await db.getVideoMetadataWorksByProviderIdentities(
        const <({String provider, String externalId})>[],
      ),
      isEmpty,
    );
    expect(counter.selects, isEmpty);
  });
}
