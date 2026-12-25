import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 手动季集指定的写入口：分集行上「按指定绑的」标记只能属于现在这条指定。
void main() {
  late FushiDatabase db;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    for (final String uid in <String>['old', 'new']) {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: uid,
          videoPath: StoredPath.external('/$uid.mkv'),
        ),
      );
    }
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        bookUid: const Value<String?>('old'),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    await db.upsertVideoMetadataSeasons(<VideoMetadataSeasonsCompanion>[
      VideoMetadataSeasonsCompanion.insert(
        workId: workId,
        seasonNumber: 1,
        updatedAt: 1,
      ),
    ]);
    final int seasonId = (await db.getVideoMetadataSeasons(workId)).single.id;
    await db.upsertVideoMetadataEpisodes(<VideoMetadataEpisodesCompanion>[
      for (int e = 1; e <= 6; e++)
        VideoMetadataEpisodesCompanion.insert(
          seasonId: seasonId,
          episodeNumber: e,
          bookUid: Value<String?>(e == 2 ? 'old' : (e == 3 ? 'new' : null)),
          anidbMatchRating: Value<String?>(
            e == 2 || e == 3 ? 'userVerified' : null,
          ),
          updatedAt: 1,
        ),
    ]);
  });
  tearDown(() => db.close());

  Future<List<String?>> ratings(String uid) async => <String?>[
    for (final VideoMetadataEpisodeRow row
        in await db.getVideoMetadataEpisodesByBook(uid))
      row.anidbMatchRating,
  ];

  test('清除指定时同时抹掉标记，绑定留着', () async {
    await db.setVideoEpisodeBindingOverride(
      'old',
      seasonNumber: 1,
      episodeNumber: 2,
    );
    expect(await ratings('old'), <String?>['userVerified']);
    await db.clearVideoEpisodeBindingOverride('old');
    expect(await ratings('old'), <String?>[kReleasedVideoMatchRating]);
  });

  test('迁移到新行：新行上旧指定的标记不会把它改走，时刻照原来的', () async {
    await db.setVideoEpisodeBindingOverride(
      'old',
      seasonNumber: 1,
      episodeNumber: 2,
      updatedAt: 7,
    );
    await db.migrateVideoBookUserState(fromBookUid: 'old', toBookUid: 'new');
    expect(
      await db.settleVideoEpisodePins(<String>['new']),
      <String, (int, int)>{'new': (1, 2)},
    );
    expect(await ratings('new'), <String?>[kReleasedVideoMatchRating]);
    expect((await db.getVideoEpisodeBindingOverride('new'))!.updatedAt, 7);
  });

  test('迁移不覆盖新行已有的指定', () async {
    await db.setVideoEpisodeBindingOverride(
      'old',
      seasonNumber: 1,
      episodeNumber: 2,
    );
    await db.setVideoEpisodeBindingOverride(
      'new',
      seasonNumber: 1,
      episodeNumber: 3,
    );
    await db.migrateVideoBookUserState(fromBookUid: 'old', toBookUid: 'new');
    expect(
      await db.settleVideoEpisodePins(<String>['new']),
      <String, (int, int)>{'new': (1, 3)},
    );
    expect(await ratings('new'), <String?>['userVerified']);
  });

  test('补齐旧版本的指定时交代从哪改到哪', () async {
    await db.setVideoEpisodeBindingOverride(
      'old',
      seasonNumber: 1,
      episodeNumber: 2,
    );
    await db.moveVideoEpisodePins(const <String, (int, int)>{'old': (1, 5)});
    final List<Map<String, VideoEpisodePinMove>> moves =
        <Map<String, VideoEpisodePinMove>>[];
    for (int round = 0; round < 2; round++) {
      expect(
        await db.settleVideoEpisodePins(<String>['old'], onMoved: moves.add),
        <String, (int, int)>{'old': (1, 2)},
      );
    }
    expect(moves, <Map<String, VideoEpisodePinMove>>[
      <String, VideoEpisodePinMove>{'old': (from: (1, 5), to: (1, 2))},
    ]);
  });

  test('只是号码的集名：各语言的「第几集」都算，真有名字的不算', () {
    const List<String> generic = <String>[
      '5', '０５', '#5', '五', 'Episode 5', 'EPISODE 5', 'Episode #1.5', //
      'Ep. 5', 'Ep5', 'Folge 5', 'Épisode 5', 'Episodio 5', 'Episódio 5',
      'Capítulo 5', 'Aflevering 5', 'Avsnitt 5', 'Afsnit 5', 'Jakso 5',
      'Odcinek 5', '5. epizoda', '5. Bölüm', 'Серия 5', 'Эпизод 5',
      'Επεισόδιο 5', 'Tập 5', 'ตอนที่ 5', 'الحلقة ٥', 'एपिसोड ५',
      '第5話', '第５話', '第五話', '第二十一话', '第 5 集', '第5回',
      'エピソード5', 'エピソード 5', '에피소드 5', '5화', '제5회', 'Episode',
    ];
    const List<String> named = <String>[
      '',
      '…',
      'First',
      'Episode 5: The Fall',
      'The Episode',
      '第五話 出会い',
      '三人',
      '一番星',
      '千と千尋',
      '回想',
      '集合',
      '화해',
      '7 Days',
      'Folgen',
      'Third (Remastered)',
      'Epilogue',
      "Noah's 2",
    ];
    for (final String title in generic) {
      expect(isGenericVideoEpisodeTitle(title), isTrue, reason: title);
    }
    for (final String title in named) {
      expect(isGenericVideoEpisodeTitle(title), isFalse, reason: title);
    }
  });

  test('没有自己报告的入口补齐时记一条运行记录，内容一样的不重复记', () async {
    Future<List<VideoSourceScrapeRunRow>> runs() =>
        db.getVideoSourceScrapeRuns();
    await db.setVideoEpisodeBindingOverride(
      'old',
      seasonNumber: 1,
      episodeNumber: 2,
    );
    await db.settleVideoEpisodePins(<String>['old']);
    expect(await runs(), isEmpty);
    for (int round = 0; round < 2; round++) {
      await db.moveVideoEpisodePins(const <String, (int, int)>{'old': (1, 5)});
      await db.settleVideoEpisodePins(<String>['old']);
    }
    final VideoSourceScrapeRunRow run = (await runs()).single;
    expect(run.scope, kVideoEpisodePinNoticeScope);
    expect(run.sourceId, isNull);
    expect(run.status, 'completed');
    expect(
      run.lastError,
      allOf(contains('old'), contains('第 1 季第 5 集'), contains('重新指定一次')),
    );
    expect(await db.hasRunningVideoSourceScrapeRun(), isFalse);
  });

  test('指定说明只留最近的若干条，别的运行记录不动', () async {
    await db.insertVideoSourceScrapeRun(
      VideoSourceScrapeRunsCompanion.insert(
        scope: 'source',
        status: 'completed',
        startedAt: 1,
        updatedAt: 1,
      ),
    );
    for (int i = 0; i < kVideoEpisodePinNoticesKept + 3; i++) {
      await db.recordVideoEpisodePinNotices(<VideoEpisodePinNotice>[
        (work: 'w$i', message: 'm', path: null),
      ]);
    }
    final List<VideoSourceScrapeRunRow> runs = await db
        .getVideoSourceScrapeRuns(limit: 500);
    expect(runs, hasLength(kVideoEpisodePinNoticesKept + 1));
    expect(
      runs.map((VideoSourceScrapeRunRow r) => r.scope),
      contains('source'),
    );
  });

  test('找回那一集：媒体服务器换了条目 id、资料源换了 id 但集名没变，都还是它', () async {
    final int workId = (await db.getVideoMetadataWorkByBook('old'))!.id;
    final VideoMetadataEpisodeRow row =
        (await db.getVideoMetadataEpisodesByBook('old')).single;
    VideoEpisodeRef ref(String provider, String? title) => VideoEpisodeRef(
      workId: workId,
      rowId: row.id,
      season: 1,
      episode: 2,
      ids: <(String, String)>{(provider, 'before')},
      title: title,
    );
    Future<void> now(String provider, String title) async {
      await db.replaceVideoMetadataProviderIdentities(
        episodeId: row.id,
        identities: <VideoMetadataProviderIdentitiesCompanion>[
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'e:$provider',
            episodeId: Value<int?>(row.id),
            provider: provider,
            externalId: 'after',
            updatedAt: 1,
          ),
        ],
      );
      await db.customStatement(
        'UPDATE video_metadata_episodes SET title = ? WHERE id = ?',
        <Object?>[title, row.id],
      );
    }

    await now(kMediaServerEpisodeIdProvider, 'X');
    expect(
      (await db.findVideoEpisode(ref(kMediaServerEpisodeIdProvider, 'Y')))?.key,
      (1, 2),
    );
    await now('tmdb', 'Same');
    expect((await db.findVideoEpisode(ref('tmdb', 'Same')))?.key, (1, 2));
    expect(await db.findVideoEpisode(ref('tmdb', 'Other')), isNull);
    await now('tmdb', 'Episode 2');
    expect(await db.findVideoEpisode(ref('tmdb', 'Episode 2')), isNull);
  });
}
