import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';

/// 游戏库仓储守卫：`galgameEntryFromRow` 的合成（纯函数）+ 仓储对 Drift 表的
/// 增删改与聚合读取。真相源自 v54 起是表，不再是偏好 JSON。
void main() {
  GalgameRow row({
    String id = 'g1',
    String name = 'game',
    String? customDataJson,
    int playStatus = 0,
    String? releaseDate,
    String? primarySource,
    String launchArgs = '',
    String upscalingMode = '',
    String japaneseLocaleMode = '',
  }) {
    return GalgameRow(
      id: id,
      name: name,
      exePath: rootRegistry.toStored(r'Z:\g\game.exe'),
      workdir: rootRegistry.toStored(r'Z:\g'),
      launchArgs: launchArgs,
      upscalingMode: upscalingMode,
      japaneseLocaleMode: japaneseLocaleMode,
      addedAt: DateTime(2026).millisecondsSinceEpoch,
      playStatus: playStatus,
      primarySource: primarySource,
      releaseDate: releaseDate,
      customDataJson: customDataJson,
      sortOrder: 0,
    );
  }

  GalgameSourceRow sourceRow(
    GalgameMetadataSource source,
    GalgameMetadataDraft draft, {
    String gameId = 'g1',
  }) {
    return GalgameSourceRow(
      gameId: gameId,
      source: source.key,
      externalId: draft.externalId,
      dataJson: draft.encode(),
      score: draft.score,
      rank: draft.rank,
      fetchedAt: 0,
    );
  }

  group('galgameEntryFromRow（纯函数）', () {
    test('无源无覆盖层时回落本地字段', () {
      final GalgameEntry entry = galgameEntryFromRow(row());
      expect(entry.displayName, 'game');
      expect(entry.playStatus, GalgamePlayStatus.unset);
      expect(entry.tags, isEmpty);
      expect(entry.totalPlaySeconds, 0);
      expect(entry.sessionCount, 0);
      expect(entry.lastPlayedMs, 0);
      expect(entry.hasLocalExe, isTrue);
    });

    test('多源按契约 §2.4 合并：developer 反向优先，标签取并集', () {
      final GalgameEntry entry = galgameEntryFromRow(
        row(),
        sources: <GalgameSourceRow>[
          sourceRow(
            GalgameMetadataSource.bgm,
            const GalgameMetadataDraft(
              name: 'bgm name',
              nameCn: '中文名',
              developer: 'bgm dev',
              tags: <String>['a'],
              score: 8.0,
              rank: 42,
            ),
          ),
          sourceRow(
            GalgameMetadataSource.vndb,
            const GalgameMetadataDraft(
              name: 'vndb name',
              developer: 'vndb dev',
              tags: <String>['b'],
              averageHours: 30,
            ),
          ),
        ],
      );
      expect(entry.displayName, '中文名');
      expect(entry.developer, 'vndb dev');
      expect(entry.tags, <String>['a', 'b']);
      expect(entry.siteScore, 8.0);
      expect(entry.metadata.rank, 42);
      expect(entry.metadata.averageHours, 30);
    });

    test('用户改名压过刮削中文名', () {
      final GalgameEntry entry = galgameEntryFromRow(
        row(customDataJson: const GalgameCustomData(name: '我的名字').encode()),
        sources: <GalgameSourceRow>[
          sourceRow(
            GalgameMetadataSource.bgm,
            const GalgameMetadataDraft(nameCn: '中文名'),
          ),
        ],
      );
      expect(entry.displayName, '我的名字');
    });

    test('未知 source 值被跳过而不是崩', () {
      final GalgameEntry entry = galgameEntryFromRow(
        row(),
        sources: <GalgameSourceRow>[
          const GalgameSourceRow(
            gameId: 'g1',
            source: 'ymgal',
            dataJson: '{"name":"future"}',
            fetchedAt: 0,
          ),
        ],
      );
      expect(entry.metadata.name, isNull);
    });

    test('游玩聚合落到视图字段', () {
      final GalgameEntry entry = galgameEntryFromRow(
        row(),
        playTotals: (7200, 3, 1750000000000),
      );
      expect(entry.totalPlaySeconds, 7200);
      expect(entry.sessionCount, 3);
      expect(entry.lastPlayedMs, 1750000000000);
    });

    test('companion 往返：空覆盖层写 null 而不是 {}', () {
      final GalgameEntry entry = galgameEntryFromRow(row());
      final GalgamesCompanion companion = galgamesCompanionFromEntry(entry);
      expect(companion.customDataJson.value, isNull);
      final GalgameEntry withCustom = entry.copyWith(
        customData: const GalgameCustomData(userRating: 9),
        playStatus: GalgamePlayStatus.playing,
      );
      final GalgamesCompanion companion2 = galgamesCompanionFromEntry(
        withCustom,
      );
      expect(companion2.customDataJson.value, contains('userRating'));
      expect(companion2.playStatus.value, 3);
    });
  });

  group('GalgameRepository（内存 DB）', () {
    late FushiDatabase db;
    late GalgameRepository repo;

    setUp(() {
      // 生产开库在 `_openSqliteWithRecovery` 里 `PRAGMA foreign_keys = ON`；内存测试库
      // 必须自己打开，否则 cascade 断言测的是一个 app 里不存在的行为。
      db = FushiDatabase.forTesting(
        NativeDatabase.memory(
          setup: (rawDb) => rawDb.execute('PRAGMA foreign_keys = ON'),
        ),
      );
      repo = GalgameRepository(db);
    });

    tearDown(() => db.close());

    GalgameEntry newEntry(String id, {String name = 'game'}) => GalgameEntry(
      id: id,
      name: name,
      exePath: 'Z:${id}game.exe',
      workdir: 'Z:$id',
      addedAt: DateTime(2026, 1, int.parse(id.substring(1))),
    );

    test('BUG-5812：本机解析不了的路径列，经模型改别的列整行写回后原样', () async {
      // 来源 999 本机没有登记：三个路径列读出来都是「没有」。
      final StoredPath exe = StoredPath.inSource(999, 'Game/game.exe');
      final StoredPath workdir = StoredPath.inSource(999, 'Game');
      final StoredPath cover = StoredPath.inSource(999, 'Game/cover.png');
      await db.upsertGalgame(
        GalgamesCompanion.insert(
          id: 'g1',
          name: 'game',
          exePath: exe,
          workdir: workdir,
          coverPath: Value<StoredPath?>(cover),
          addedAt: 0,
        ),
      );
      await repo.load();
      expect(repo.byId('g1')!.exePath, isEmpty);
      expect(repo.byId('g1')!.coverPath, isNull);

      Future<void> expectPathsKept() async {
        final GalgameRow row = (await db.getGalgame('g1'))!;
        expect(row.exePath, exe);
        expect(row.workdir, workdir);
        expect(row.coverPath, cover);
      }

      await repo.updateEntry(repo.byId('g1')!.copyWith(name: '改名'));
      expect(repo.byId('g1')!.name, '改名');
      await expectPathsKept();

      await repo.setGames(<GalgameEntry>[
        repo.byId('g1')!.copyWith(launchArgs: '-w'),
      ]);
      await expectPathsKept();

      await repo.addAll(<GalgameEntry>[repo.byId('g1')!]);
      await expectPathsKept();

      // 真改了的列照新值写。
      await repo.updateEntry(repo.byId('g1')!.copyWith(workdir: r'Z:\other'));
      final GalgameRow changed = (await db.getGalgame('g1'))!;
      expect(rootRegistry.tryResolveNullable(changed.workdir), r'Z:\other');
      expect(changed.exePath, exe);
      expect(changed.coverPath, cover);
    });

    test('setGames 整表覆写：缺失 id 视为删除', () async {
      await repo.setGames(<GalgameEntry>[newEntry('g1'), newEntry('g2')]);
      expect(repo.games.map((GalgameEntry g) => g.id), <String>['g1', 'g2']);

      await repo.setGames(<GalgameEntry>[newEntry('g2')]);
      expect(repo.games.map((GalgameEntry g) => g.id), <String>['g2']);
    });

    test(
      'addAll / remove / setPlayStatus / setCustomData / setCoverPath',
      () async {
        await repo.addAll(<GalgameEntry>[newEntry('g1')]);
        expect(repo.byId('g1'), isNotNull);

        await repo.setPlayStatus('g1', GalgamePlayStatus.playing);
        expect(repo.byId('g1')!.playStatus, GalgamePlayStatus.playing);

        await repo.setCustomData(
          'g1',
          const GalgameCustomData(name: '改名', userRating: 8.5),
        );
        expect(repo.byId('g1')!.displayName, '改名');
        expect(repo.byId('g1')!.userRating, 8.5);

        await repo.replaceCover(
          'g1',
          () async =>
              (path: r'Z:\cover.png', origin: GalgameCoverOrigin.exeIcon),
        );
        expect(repo.byId('g1')!.coverPath, r'Z:\cover.png');
        expect(repo.byId('g1')!.coverOrigin, GalgameCoverOrigin.exeIcon);
        // 整行改别的列：封面指针与来源原样留着。
        await repo.updateEntry(repo.byId('g1')!.copyWith(launchArgs: '-w'));
        expect(repo.byId('g1')!.coverPath, r'Z:\cover.png');
        expect(repo.byId('g1')!.coverOrigin, GalgameCoverOrigin.exeIcon);
        // 写盘一步没产出（没找到 / 下载失败）：什么都不写。
        expect(await repo.replaceCover('g1', () async => null), isNull);
        expect(repo.byId('g1')!.coverOrigin, GalgameCoverOrigin.exeIcon);

        await repo.remove('g1');
        expect(repo.games, isEmpty);
      },
    );

    test('setNsfw 写「成人向」覆盖：显式值压过刮削分级，其余覆盖字段不动', () async {
      await repo.addAll(<GalgameEntry>[newEntry('g1')]);
      await repo.setCustomData('g1', const GalgameCustomData(name: '改名'));
      expect(repo.byId('g1')!.isNsfw, isFalse);

      await repo.setNsfw('g1', true);
      expect(repo.byId('g1')!.isNsfw, isTrue);
      expect(repo.byId('g1')!.customData.nsfw, isTrue);
      expect(repo.byId('g1')!.displayName, '改名');

      // 刮削源说是成人向，菜单关掉后仍要真的关掉（覆盖层写显式 false）。
      await repo.saveScrapeResult(
        gameId: 'g1',
        source: GalgameMetadataSource.bgm,
        draft: const GalgameMetadataDraft(name: 'n', nsfw: true),
        primarySource: GalgameMetadataSource.bgm.key,
      );
      await repo.setNsfw('g1', false);
      expect(repo.byId('g1')!.isNsfw, isFalse);
      expect(repo.byId('g1')!.customData.nsfw, isFalse);
      expect(repo.byId('g1')!.displayName, '改名');

      await repo.setNsfw('missing', true); // 不认识的 id：什么都不做、不抛
    });

    test('saveScrapeResult 落源快照 + 回写主显示源与发行日', () async {
      await repo.addAll(<GalgameEntry>[newEntry('g1')]);
      await repo.saveScrapeResult(
        gameId: 'g1',
        source: GalgameMetadataSource.bgm,
        draft: const GalgameMetadataDraft(
          name: 'name',
          nameCn: '中文名',
          releaseDate: '2013-05-24',
          score: 8.1,
          rank: 12,
          externalId: '4885',
        ),
        primarySource: GalgameMetadataSource.bgm.key,
      );
      final GalgameEntry entry = repo.byId('g1')!;
      expect(entry.displayName, '中文名');
      expect(entry.effectiveReleaseDate, '2013-05-24');
      expect(entry.primarySource, 'bgm');
      expect(entry.siteScore, 8.1);

      final List<GalgameSourceRow> sources = await repo.sourcesOf('g1');
      expect(sources.single.externalId, '4885');
      expect(sources.single.rank, 12);

      await repo.removeSource('g1', GalgameMetadataSource.bgm);
      expect(await repo.sourcesOf('g1'), isEmpty);
      // 源没了，展示名回落本地默认名。
      expect(repo.byId('g1')!.displayName, 'game');
    });

    test('会话聚合：总时长 / 次数 / 最后游玩 + 删单条', () async {
      await repo.addAll(<GalgameEntry>[newEntry('g1')]);
      // 日键由 DB 按 endMs 派生（统计日）：两局分别结束在 7/1 与 7/2。
      final int firstEnd = DateTime(2026, 7, 1, 21).millisecondsSinceEpoch;
      final int secondEnd = DateTime(2026, 7, 2, 21).millisecondsSinceEpoch;
      await db.insertGalgameSession(
        gameId: 'g1',
        startMs: firstEnd - 60000,
        endMs: firstEnd,
        durationSeconds: 60,
      );
      final int second = await db.insertGalgameSession(
        gameId: 'g1',
        startMs: secondEnd - 300000,
        endMs: secondEnd,
        durationSeconds: 300,
      );
      await repo.load();
      expect(repo.byId('g1')!.totalPlaySeconds, 360);
      expect(repo.byId('g1')!.sessionCount, 2);
      expect(repo.byId('g1')!.lastPlayedMs, secondEnd);

      final Map<String, int> daily = await repo.dailySeconds(
        'g1',
        fromDateKey: '2026-07-01',
        toDateKey: '2026-07-31',
      );
      expect(daily['2026-07-01'], 60);
      expect(daily['2026-07-02'], 300);

      await repo.deleteSession(second);
      expect(repo.byId('g1')!.totalPlaySeconds, 60);
      expect(repo.byId('g1')!.sessionCount, 1);
    });

    test('remove 删游戏同时清其全部合集引用；移空的合集自删', () async {
      await repo.addAll(<GalgameEntry>[newEntry('g1'), newEntry('g2')]);
      // 混合合集：g1 + g2；另一个合集只有 g1。
      final int mixed = await db.createMediaCollection('mixed');
      await db.addToCollection(mixed, MediaKind.game, 'g1');
      await db.addToCollection(mixed, MediaKind.game, 'g2');
      final int solo = await db.createMediaCollection('solo');
      await db.addToCollection(solo, MediaKind.game, 'g1');

      await repo.remove('g1');

      // 混合合集：g1 引用行消失，成员数从 2 回到 1（不虚高）。
      final List<MediaCollectionItemRow> rest = await db.getCollectionItems(
        mixed,
      );
      expect(
        rest.map((MediaCollectionItemRow m) => m.entryKey).toList(),
        <String>['g2'],
      );
      // 只剩 g1 的合集被清空后自删（与书/视频同语义）。
      expect(await db.getMediaCollectionById(solo), isNull);
    });

    test('setGames 整表覆写删掉的 id 也清合集引用，不留孤儿成员', () async {
      await repo.setGames(<GalgameEntry>[newEntry('g1'), newEntry('g2')]);
      final int c = await db.createMediaCollection('c');
      await db.addToCollection(c, MediaKind.game, 'g1');
      await db.addToCollection(c, MediaKind.game, 'g2');

      await repo.setGames(<GalgameEntry>[newEntry('g2')]);

      expect(
        (await db.getCollectionItems(
          c,
        )).map((MediaCollectionItemRow m) => m.entryKey).toList(),
        <String>['g2'],
      );
      // 全库无任何 g1 孤儿引用。
      expect(
        (await db.getAllCollectionItems()).where(
          (MediaCollectionItemRow m) => m.entryKey == 'g1',
        ),
        isEmpty,
      );
    });

    test('删游戏时源快照经 FK cascade 连带清理，游玩会话保留并快照显示名（v113）', () async {
      await repo.addAll(<GalgameEntry>[newEntry('g1')]);
      await repo.saveScrapeResult(
        gameId: 'g1',
        source: GalgameMetadataSource.vndb,
        draft: const GalgameMetadataDraft(name: 'x', externalId: 'v1'),
        primarySource: GalgameMetadataSource.vndb.key,
      );
      await db.insertGalgameSession(
        gameId: 'g1',
        startMs: 1,
        endMs: 2,
        durationSeconds: 1,
      );
      final String displayName = repo.byId('g1')!.displayName;
      await repo.remove('g1');
      expect(await repo.sourcesOf('g1'), isEmpty);
      final List<GalgameSessionRow> kept = await repo.sessions('g1');
      expect(kept, hasLength(1), reason: '游玩时长是统计：只有「同时删除统计数据」才删');
      expect(kept.single.gameTitle, displayName);
    });
  });
}
