// BUG-6276：多碟原盘套装（同一套装目录下若干盘根，盘根目录是原样拷出的盘卷标
// `K_ON2_1` … `K_ON2_9`）被拆成一盘一个作品、刮削检索词只有卷标。夹具照真实用户库
// 的目录结构（PT 原盘做种目录）：
//   [BDMV][アニメ] けいおん！/K_ON_BD_01 … （显式卷标 `_BD_01`，另有 BOOKLET 图片目录）
//   [轻音少女_轻音！！][K-ON!!][けいおん！！][BDMV][Vol.1-Vol.9 Fin]/K_ON2_1 … （裸序号）
//   [BDMV][120718] 劇場版なK-ON！あずにゃんにゃん/EIGA_K_ON, EIGA_K_ON_BONUS
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_apply.dart'
    show loadLibraryOrganizeProposals;
import 'package:fushi_engine/media/collections/collection_season_groups.dart'
    show collectionGroupKeysForPaths, discEpisodeOrdinalsOf;
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart';
import 'package:fushi_engine/media/video/bluray/bluray_disc_extras.dart';
import 'package:fushi_engine/media/video/bluray/bluray_library_title.dart';
import 'package:fushi_engine/media/video/bluray/bluray_playlist.dart'
    show BlurayPlaylist;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/disc/disc_library_import.dart';
import 'package:fushi_engine/media/video/disc/disc_release_set.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart'
    show videoScrapeTitleCandidates;
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_archive.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../bluray/bluray_episode_fixture.dart';

const String _season1 = '[BDMV][アニメ] けいおん！';
const String _season2 = '[轻音少女_轻音！！][K-ON!!][けいおん！！][BDMV][Vol.1-Vol.9 Fin]';
const String _movie = '[BDMV][120718] 劇場版なK-ON！あずにゃんにゃん';

void main() {
  group('盘序号：唯一实现', () {
    test('显式卷标见到就剥，裸序号单独标出', () {
      final DiscOrdinalSuffix bd = parseDiscOrdinalSuffix('K_ON_BD_01')!;
      expect((bd.stem, bd.number, bd.explicit), ('K_ON', 1, true));
      final DiscOrdinalSuffix vol = parseDiscOrdinalSuffix('Show Vol.3')!;
      expect((vol.stem, vol.number, vol.explicit), ('Show', 3, true));
      final DiscOrdinalSuffix disc = parseDiscOrdinalSuffix('Show Disc 2')!;
      expect((disc.stem, disc.number, disc.explicit), ('Show', 2, true));
      final DiscOrdinalSuffix bare = parseDiscOrdinalSuffix('K_ON2_1')!;
      expect((bare.stem, bare.number, bare.explicit), ('K_ON2', 1, false));
      final DiscOrdinalSuffix spaced = parseDiscOrdinalSuffix('TWO SHOW 2')!;
      expect(
        (spaced.stem, spaced.number, spaced.explicit),
        ('TWO SHOW', 2, false),
      );
      // 整个名字就是卷标、数字直接贴着文字、四位数字：都不是可剥的盘序号。
      expect(parseDiscOrdinalSuffix('Disc 1'), isNull);
      expect(parseDiscOrdinalSuffix('上巻'), isNull);
      expect(parseDiscOrdinalSuffix('K_ON2'), isNull);
      expect(parseDiscOrdinalSuffix('Gundam 0079'), isNull);
      // stripDiscVolumeMarker 只剥显式卷标，裸序号要旁证。
      expect(stripDiscVolumeMarker('K_ON_BD_07'), 'K_ON');
      expect(stripDiscVolumeMarker('K_ON2_1'), 'K_ON2_1');
      expect(discVolumeNumber('Disc 10'), 10);
      expect(discVolumeNumber('K_ON_BD_07'), 7);
      expect(discVolumeNumber('K_ON2_1'), isNull);
    });

    test('裸序号只在兄弟盘只差这个序号、且有第 1 张时剥', () {
      expect(
        releaseSetStem('K_ON2_1', <String>['K_ON2_2', 'K_ON2_9']),
        'K_ON2',
      );
      expect(releaseSetStem('K_ON2_9', <String>['K_ON2_1']), 'K_ON2');
      // 单独一张、兄弟名字不同、兄弟序号没有第 1 张：都不剥。
      expect(releaseSetStem('AREA 86', const <String>[]), 'AREA 86');
      expect(releaseSetStem('AREA 86', <String>['OTHER 1']), 'AREA 86');
      expect(releaseSetStem('Gundam 83', <String>['Gundam 79']), 'Gundam 83');
      // 显式卷标早在 blurayReleaseStem 里剥过；剩下的名字不再动。
      expect(releaseSetStem('K_ON', <String>['K_ON']), 'K_ON');
    });

    test('盘根路径上的两层片名：跳过介质包装，盘符与卷标目录不算', () {
      final ({String? folder, String? release}) set = discPathTitleNames(
        r'V:\U2\'
        '$_season2'
        r'\K_ON2_1',
      );
      expect(set.folder, 'K_ON2_1');
      expect(set.release, _season2);
      final ({String? folder, String? release}) wrapped = discPathTitleNames(
        '/lib/Show/Show vol.1/BD',
      );
      expect(wrapped.folder, 'Show vol.1');
      expect(wrapped.release, 'Show');
      final ({String? folder, String? release}) generic = discPathTitleNames(
        r'D:\Show\Disc 1',
      );
      expect(generic.folder, isNull);
      expect(generic.release, 'Show');
      expect(discPathTitleNames(r'D:\K_ON2_1').release, isNull);
      expect(isDiscVolumeLabel('K_ON2_1'), isTrue);
      expect(isDiscVolumeLabel('EIGA_K_ON'), isTrue);
      expect(isDiscVolumeLabel('AKIRA'), isFalse);
      expect(isDiscVolumeLabel('Show vol.1'), isFalse);
      expect(isDiscVolumeLabel('DISC_1_2'), isTrue);
      expect(isDiscVolumeLabel('2_3'), isFalse);
    });
  });

  group('套装目录下的盘卷标盘', () {
    late Directory temp;
    late FushiDatabase db;
    late DiscLibraryImporter importer;

    String season2Disc(int n) => p.join(temp.path, _season2, 'K_ON2_$n');
    String season1Disc(int n) =>
        p.join(temp.path, _season1, 'K_ON_BD_${n.toString().padLeft(2, '0')}');

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('fushi-disc-box-set-');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      importer = DiscLibraryImporter(db);
    });

    tearDown(() async {
      await db.close();
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // Windows 上偶发句柄占用；临时目录留给系统清。
      }
    });

    Future<DiscLibraryImportReport> import(List<String> roots) =>
        importer.importBlurayDiscs(
          roots,
          sourceId: null,
          restoreDissolvedGroups: false,
        );

    Future<List<String>> memberPaths(int id) async => <String>[
      for (final MediaCollectionItemRow item in await db.getCollectionItems(id))
        rootRegistry.localPathOrEmpty(
          (await db.getVideoBookByBookUid(item.entryKey))!.videoPath,
        ),
    ];

    void disc(String root, String title, int seconds) {
      writeFixturePlaylist(root, '00001', [('00001', seconds)]);
      final Directory meta = Directory(p.join(root, 'BDMV', 'META', 'DL'))
        ..createSync(recursive: true);
      File(p.join(meta.path, 'bdmt_jpn.xml')).writeAsStringSync(
        '<disclib><di:discinfo><di:title><di:name>$title</di:name></di:title></di:discinfo></disclib>',
      );
    }

    test('存量特典合集只记建议，重复扫描不删除也不重复提议', () async {
      final String main = p.join(temp.path, _movie, 'EIGA_K_ON');
      final String bonus = p.join(temp.path, _movie, 'EIGA_K_ON_BONUS');
      disc(bonus, '映画「けいおん！」特典映像ディスク', 680);
      final int legacy = (await import([bonus])).discs.single.collectionId;
      disc(main, '映画「けいおん！」', 6800);
      await import([main, bonus]);
      await import([bonus, main]);
      expect(await memberPaths(legacy), hasLength(1));
      expect(
        (await loadLibraryOrganizeProposals(db)).single.targetName,
        '映画「けいおん！」特典映像ディスク',
      );
    });

    test('盘目录直接在来源根下不借用来源名', () async {
      final int source = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'bd',
          mediaKind: 'video',
          rootPath: p.join(temp.path, _season2),
          createdAt: 1,
        ),
      );
      final List<String> discs = [season2Disc(1), season2Disc(2)];
      for (final String root in discs) {
        writeEpisodicDisc(root, episodes: 2);
      }
      final DiscLibraryImportReport report = await importer.importBlurayDiscs(
        discs,
        sourceId: source,
        restoreDissolvedGroups: false,
      );
      expect(report.discs.first.name, 'K_ON2');
    });
    test('盘内名延伸且时长短：跨盘挂靠，不另建合集，重扫仍按正片合集写墓碑', () async {
      final String main = p.join(temp.path, _movie, 'EIGA_K_ON');
      final String bonus = p.join(temp.path, _movie, 'EIGA_K_ON_BONUS');
      disc(main, '映画「けいおん！」', 6800);
      disc(bonus, '映画「けいおん！」特典映像ディスク', 680);
      final DiscLibraryImportReport result = await import([bonus, main]);
      expect(result.imported, 1);
      final List<VideoBookRow> rows = await db.allVideoBooks();
      expect(rows, hasLength(2));
      final String extraPath = p.join(bonus, 'BDMV', 'PLAYLIST', '00001.mpls');
      final String parentPath = p.join(main, 'BDMV', 'PLAYLIST', '00001.mpls');
      expect(await memberPaths(result.discs.first.collectionId), [parentPath]);
      expect(await discMemberExtras([extraPath, parentPath]), {
        normalizeVideoPath(extraPath): parentPath,
      });
      expect(await discMemberExtras([extraPath]), isEmpty);
      final String uid = rows
          .singleWhere(
            (VideoBookRow r) =>
                rootRegistry.localPathOrEmpty(r.videoPath) == extraPath,
          )
          .bookUid;
      expect(
        (await planBlurayExtraDeletionTombstones(db, [
          uid,
        ])).single.collectionName,
        result.discs.first.name,
      );
      expect((await import([main, bonus])).imported, 0);
      disc(bonus, '映画「けいおん！」続編', 8000);
      expect(await discMemberExtras([extraPath, parentPath]), isEmpty);
    });

    test('正片盘归档后重扫：特典盘不另建合集，仍挂在正片下；归档标记不动', () async {
      final String main = p.join(temp.path, _movie, 'EIGA_K_ON');
      final String bonus = p.join(temp.path, _movie, 'EIGA_K_ON_BONUS');
      disc(main, '映画「けいおん！」', 6800);
      disc(bonus, '映画「けいおん！」特典映像ディスク', 680);
      await import([bonus, main]);
      final String extraPath = p.join(bonus, 'BDMV', 'PLAYLIST', '00001.mpls');
      final String parentPath = p.join(main, 'BDMV', 'PLAYLIST', '00001.mpls');
      final VideoBookRow mainRow = (await db.allVideoBooks()).singleWhere(
        (VideoBookRow r) =>
            rootRegistry.localPathOrEmpty(r.videoPath) == parentPath,
      );
      expect(
        (await archiveVideoBooks(
          database: db,
          bookUids: <String>[mainRow.bookUid],
        )).archived,
        <String>[mainRow.bookUid],
      );

      final DiscLibraryImportReport again = await import([main, bonus]);
      expect(again.imported, 0);
      expect(again.unreadable, <String>[main]);
      expect(await db.getAllMediaCollections(), hasLength(1));
      expect(await db.allVideoBooks(), hasLength(2));
      expect(
        (await db.getVideoBookByBookUid(mainRow.bookUid))!.archivedAt,
        isNotNull,
      );
      expect(await discMemberExtras([extraPath, parentPath]), {
        normalizeVideoPath(extraPath): parentPath,
      });
    });

    test('K-ON!! 的 K_ON2_1 … K_ON2_10 并成一组，按盘序（自然序）排', () async {
      for (final int n in <int>[1, 2, 3, 10]) {
        writeEpisodicDisc(season2Disc(n), episodes: 2);
      }
      final List<BlurayDisc> read = <BlurayDisc>[
        for (final int n in <int>[10, 2, 1, 3])
          (await readBlurayDisc(season2Disc(n)))!,
      ];
      final BlurayReleaseSet set = planBlurayReleaseSets(read).single;
      expect(set.episodic, isTrue);
      expect(set.name, 'K_ON2');
      expect(set.parentPath, p.normalize(p.join(temp.path, _season2)));
      expect(set.discs.map((BlurayDisc d) => d.rootPath), <String>[
        season2Disc(1),
        season2Disc(2),
        season2Disc(3),
        season2Disc(10),
      ]);
    });

    test('本轮只读到一张：磁盘上的兄弟盘目录作旁证，分组键不变', () async {
      for (final int n in <int>[1, 2, 3]) {
        writeEpisodicDisc(season2Disc(n), episodes: 2);
      }
      // 套装目录里的非盘目录（小册子图片）不算兄弟盘。
      Directory(
        p.join(temp.path, _season2, 'K_ON2_4'),
      ).createSync(recursive: true);
      final List<BlurayDisc> read = <BlurayDisc>[
        (await readBlurayDisc(season2Disc(2)))!,
      ];
      final Map<String, List<String>> siblings = await discFolderNamesByRelease(
        read,
      );
      expect(siblings.values.single..sort(), <String>[
        'K_ON2_1',
        'K_ON2_2',
        'K_ON2_3',
      ]);
      expect(
        planBlurayReleaseSets(
          read,
          discFolderNamesByRelease: siblings,
        ).single.name,
        'K_ON2',
      );
      // 没有旁证时（只凭本轮一张盘）就是修前的样子：单盘一组、名字是卷标。
      expect(planBlurayReleaseSets(read).single.name, 'K_ON2_2');
    });

    test('入库：一个合集、全剧集号跨盘连续；第一季显式卷标照旧并组', () async {
      for (final int n in <int>[1, 2, 3]) {
        writeEpisodicDisc(season2Disc(n), episodes: 3);
        writeEpisodicDisc(season1Disc(n), episodes: 2);
      }
      final Directory booklet = Directory(
        p.join(temp.path, _season1, 'K_ON_BD_01_BOOKLET'),
      )..createSync(recursive: true);
      File(p.join(booklet.path, '01.jpg')).writeAsBytesSync(<int>[0]);

      final DiscLibraryImportReport report = await import(<String>[
        for (final int n in <int>[1, 2, 3]) ...<String>[
          season2Disc(n),
          season1Disc(n),
        ],
      ]);
      final Set<int> collections = <int>{
        for (final DiscLibraryImportedDisc disc in report.discs)
          disc.collectionId,
      };
      expect(collections, hasLength(2));
      expect(report.imported, 2);

      final int season2 = report.discs
          .firstWhere(
            (DiscLibraryImportedDisc d) => d.rootPath == season2Disc(1),
          )
          .collectionId;
      final List<String> members = await memberPaths(season2);
      expect(members, <String>[
        for (final int n in <int>[1, 2, 3])
          for (int i = 1; i <= 3; i++) episodePath(season2Disc(n), i),
      ]);
      // 盘 2 的第 1 段是全剧第 4 集（每盘 3 集）：集号按合集内顺序跨盘连续编。
      expect(discEpisodeOrdinalsOf(members), <int>[1, 2, 3, 4, 5, 6, 7, 8, 9]);
      final MediaCollectionRow row = (await db.getMediaCollectionById(
        season2,
      ))!;
      expect(row.name, 'K-ON!!');

      final int season1 = report.discs
          .firstWhere(
            (DiscLibraryImportedDisc d) => d.rootPath == season1Disc(1),
          )
          .collectionId;
      expect((await db.getMediaCollectionById(season1))!.name, 'けいおん！');
      expect(await memberPaths(season1), hasLength(6));
    });

    test('存量：修前一盘一个的 K_ON2_n 合集被套装合集取代、移空自删', () async {
      writeEpisodicDisc(season2Disc(1), episodes: 2);
      // 只有一张盘在场时没有旁证：照修前的样子一盘一组（合集名就是卷标）。
      final DiscLibraryImportReport before = await import(<String>[
        season2Disc(1),
      ]);
      final int legacy = before.discs.single.collectionId;
      expect((await db.getMediaCollectionById(legacy))!.name, 'K_ON2_1');

      for (final int n in <int>[2, 3]) {
        writeEpisodicDisc(season2Disc(n), episodes: 2);
      }
      final DiscLibraryImportReport after = await import(<String>[
        for (final int n in <int>[1, 2, 3]) season2Disc(n),
      ]);
      final Set<int> ids = <int>{
        for (final DiscLibraryImportedDisc disc in after.discs)
          disc.collectionId,
      };
      expect(ids, hasLength(1));
      final int set = ids.single;
      expect(set, isNot(legacy));
      expect((await db.getMediaCollectionById(set))!.name, 'K-ON!!');
      expect(await memberPaths(set), <String>[
        for (final int n in <int>[1, 2, 3])
          for (int i = 1; i <= 2; i++) episodePath(season2Disc(n), i),
      ]);
      // 修前的单盘合集（导入器建的 rule 合集）成员已移出，移空自删。
      expect(await db.getMediaCollectionById(legacy), isNull);
    });
  });

  // BUG-6422：《ガールズバンドクライ》BD 真盘结构。每卷 `Vol.N/UMXX_108x/BDMV`，没有盘内
  // 标题；第 1 卷只有一集（`00001` = 正片 + 6 秒黑场、`00002` = 正片），第 2 卷起
  // `00001` 两集连播、`00002` 只播其中一集。
  group('卷号目录里套着出厂编号目录、只有部分集另有播放列表', () {
    late Directory temp;
    late FushiDatabase db;
    late DiscLibraryImporter importer;
    late String release;

    String volume(int n) => p.join(release, 'Vol.$n', 'UMXX_${1081 + n}');
    String playlist(int n, String id) =>
        p.join(volume(n), 'BDMV', 'PLAYLIST', '$id.mpls');
    List<String> season(int volumes) => <String>[
      playlist(1, '00001'),
      for (int n = 2; n <= volumes; n++)
        for (int i = 1; i <= 2; i++) episodePath(volume(n), i),
    ];

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('fushi-disc-volume-dir-');
      release = p.join(temp.path, 'ガールズバンドクライ [BDMV] (2024)');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      importer = DiscLibraryImporter(db);
      writeFixturePlaylist(volume(1), '00001', <(String, int)>[
        ('00002', 1422),
        ('00019', 6),
      ]);
      writeFixturePlaylist(volume(1), '00002', <(String, int)>[
        ('00002', 1422),
      ]);
      writeFixturePlaylist(volume(1), '00003', <(String, int)>[('00004', 102)]);
      for (int n = 2; n <= 4; n++) {
        writeFixturePlaylist(volume(n), '00001', <(String, int)>[
          ('00002', 1422),
          ('00004', 1422),
          ('00019', 6),
        ]);
        // 第 4 卷另做的是第 1 集，其余是第 2 集。
        writeFixturePlaylist(volume(n), '00002', <(String, int)>[
          (n == 4 ? '00002' : '00004', 1422),
        ]);
      }
    });

    tearDown(() async {
      await db.close();
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // Windows 上偶发句柄占用；临时目录留给系统清。
      }
    });

    Future<DiscLibraryImportReport> import(List<int> volumes) =>
        importer.importBlurayDiscs(
          <String>[for (final int n in volumes) volume(n)],
          sourceId: null,
          restoreDissolvedGroups: false,
        );

    Future<List<String>> memberPaths(int id) async => <String>[
      for (final MediaCollectionItemRow item in await db.getCollectionItems(id))
        rootRegistry.localPathOrEmpty(
          (await db.getVideoBookByBookUid(item.entryKey))!.videoPath,
        ),
    ];

    test('选标题：连播那条切成两集，单集播放列表是重复；第 1 卷只剩一集', () async {
      final BlurayDisc second = (await readBlurayDisc(volume(2)))!;
      expect(second.titles.map((BlurayTitle t) => t.playlist.id), <String>[
        '00001.p01',
        '00001.p02',
      ]);
      expect(second.extras, isEmpty);
      final BlurayPlaylist single = second.playlists.singleWhere(
        (BlurayPlaylist e) => e.id == '00002',
      );
      expect(second.duplicatedTitle(single)?.title.playlist.id, '00001.p02');

      final BlurayDisc first = (await readBlurayDisc(volume(1)))!;
      expect(first.titles.map((BlurayTitle t) => t.playlist.id), <String>[
        '00001',
      ]);
      expect(first.extras.map((BlurayTitle t) => t.playlist.id), <String>[
        '00003',
      ]);
      expect(isSingleEpisodeVolume(first), isTrue);
    });

    test('盘目录是写着卷号的那层，发布目录是作品目录；已落库的单盘键不变', () {
      expect(discFolderPath(volume(3)), p.join(release, 'Vol.3'));
      expect(discReleaseDirectory(volume(3)), release);
      expect(discDirectoryVolumeOrder(volume(3)), 3);
      expect(discOrganizeKey(volume(3)), 'd:video:disc:vol3/umxx1084');
      // 介质目录（可能是整个片库 `BD/`）下的卷标盘不往上并。
      final String library = p.join(temp.path, 'BD', 'K_ON');
      expect(discFolderPath(library), library);
      expect(
        discPathTitleNames(r'D:\v\Show CD+BD\BD\UMXX_1081').release,
        'Show CD+BD',
      );
    });

    test('入库：全部卷一个合集，名字取作品目录，集号从第 1 卷连续编', () async {
      final DiscLibraryImportReport report = await import(<int>[3, 1, 4, 2]);
      expect(report.imported, 1);
      final MediaCollectionRow row = (await db.getAllMediaCollections()).single;
      expect(row.name, 'ガールズバンドクライ');
      final List<String> members = await memberPaths(row.id);
      expect(members, season(4));
      expect(discEpisodeOrdinalsOf(members), <int>[1, 2, 3, 4, 5, 6, 7]);
      expect(collectionGroupKeysForPaths(members).toSet(), <String>{'s1'});

      // 只读到第 1 卷的那一轮：仍认得它在这个合集里，不另建单盘合集。
      expect((await import(<int>[1])).imported, 0);
      expect(await db.getAllMediaCollections(), hasLength(1));
      expect(await memberPaths(row.id), season(4));
    });

    test('第 1 卷单独先到：按单盘入库；别的卷到了再并进来', () async {
      await import(<int>[1]);
      expect((await db.getAllMediaCollections()).single.name, 'UMXX_1082');
      await import(<int>[1, 2]);
      final MediaCollectionRow row = (await db.getAllMediaCollections()).single;
      expect(await memberPaths(row.id), season(2));
      await import(<int>[1, 2]);
      expect(await db.getAllMediaCollections(), hasLength(1));
    });

    test('别的发布目录里的单集卷、时长对不上的卷不并', () async {
      final String ova = p.join(release, 'Vol.9', 'UMXX_1099');
      writeFixturePlaylist(ova, '00001', <(String, int)>[('00002', 2300)]);
      final String other = p.join(temp.path, 'Other', 'Vol.1', 'ABCD_1');
      writeFixturePlaylist(other, '00001', <(String, int)>[('00002', 1422)]);
      final List<BlurayReleaseSet> sets = planBlurayReleaseSets(<BlurayDisc>[
        for (final String root in <String>[volume(2), ova, other])
          (await readBlurayDisc(root))!,
      ]);
      expect(sets.map((BlurayReleaseSet s) => s.episodic), <bool>[
        true,
        false,
        false,
      ]);
    });

    test('存量：连播行变第 1 集、单集行变对应那一集，进度跟着走，重复行回收', () async {
      Future<void> legacy(
        String uid,
        String path,
        int collection, {
        int positionMs = 0,
      }) async {
        await db.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value<String>(uid),
            title: Value<String>(uid),
            videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
          ),
        );
        if (positionMs > 0) {
          await VideoProgressStore.of(db).putPosition(
            VideoProgressKey(uid),
            positionMs: positionMs,
            at: 1794318869583,
          );
        }
        await db.addToCollection(
          collection,
          MediaKind.video,
          uid,
          userIntent: false,
        );
      }

      final List<int> old = <int>[];
      for (int n = 1; n <= 2; n++) {
        final int id = await db.createMediaCollection(
          'UMXX_${1081 + n}',
          collectionType: 'playlist',
        );
        await db.setMediaCollectionOrganizeState(
          id,
          origin: CollectionOrigin.user,
          organizeKey: discOrganizeKey(volume(n)),
          organizeAliases: const <String>{},
        );
        old.add(id);
        await legacy('video/v$n-1', playlist(n, '00001'), id);
        await legacy(
          'video/v$n-2',
          playlist(n, '00002'),
          id,
          positionMs: n * 100000,
        );
      }

      await import(<int>[1, 2]);
      final MediaCollectionRow row = (await db.getAllMediaCollections())
          .singleWhere((MediaCollectionRow c) => !old.contains(c.id));
      expect(await memberPaths(row.id), season(2));
      // 第 1 卷：两行是同一集，进度并到留下的那行，重复行回收。
      expect(await db.getVideoBookByBookUid('video/v1-2'), isNull);
      expect(
        (await db.getVideoBookByBookUid('video/v1-1'))!.lastPositionMs,
        100000,
      );
      // 第 2 卷：单集行就地变成第 2 集，身份与进度都在。
      final VideoBookRow second = (await db.getVideoBookByBookUid(
        'video/v2-2',
      ))!;
      expect(
        rootRegistry.localPathOrEmpty(second.videoPath),
        episodePath(volume(2), 2),
      );
      expect(second.lastPositionMs, 200000);
      // 用户合集不直接拆，各记一条待确认建议。
      expect(await loadLibraryOrganizeProposals(db), hasLength(2));
    });

    test('连播多带几秒零头仍是连播：不进标题，没看过的存量行回收', () async {
      final String mv = p.join(temp.path, 'MV', 'ABCD_1090');
      writeFixturePlaylist(mv, '00001', <(String, int)>[
        ('00002', 90),
        ('00004', 95),
        ('00006', 200),
        ('00017', 6),
      ]);
      writeFixturePlaylist(mv, '00002', <(String, int)>[('00002', 90)]);
      writeFixturePlaylist(mv, '00003', <(String, int)>[('00004', 95)]);
      writeFixturePlaylist(mv, '00004', <(String, int)>[('00006', 200)]);
      final BlurayDisc disc = (await readBlurayDisc(mv))!;
      expect(disc.titles.map((BlurayTitle t) => t.playlist.id), <String>[
        '00002',
        '00003',
        '00004',
      ]);
      expect(disc.extras, isEmpty);
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('video/playall'),
          title: const Value<String>('ABCD_1090 - 01'),
          videoPath: Value<StoredPath?>(
            rootRegistry.toStored(p.join(mv, 'BDMV', 'PLAYLIST', '00001.mpls')),
          ),
        ),
      );
      await importer.importBlurayDiscs(
        <String>[mv],
        sourceId: null,
        restoreDissolvedGroups: false,
      );
      expect(await db.getVideoBookByBookUid('video/playall'), isNull);
      expect(await db.allVideoBooks(), hasLength(3));
    });

    test('用户删过第 1 卷的合集：并组不把它带回来', () async {
      final int id = (await import(<int>[1])).discs.single.collectionId;
      await db.deleteMediaCollection(id);
      await import(<int>[1, 2]);
      final MediaCollectionRow row = (await db.getAllMediaCollections()).single;
      expect(await memberPaths(row.id), <String>[
        for (int i = 1; i <= 2; i++) episodePath(volume(2), i),
      ]);
    });

    test('原盘菜单播单集播放列表：绑到切出来的那一集，不另建行', () async {
      await import(<int>[2]);
      final int before = (await db.allVideoBooks()).length;
      final BlurayMenuTitleBinding binding =
          (await ensureBlurayMenuTitleInLibrary(db, playlist(2, '00002')))!;
      expect(
        rootRegistry.localPathOrEmpty(binding.row!.videoPath),
        episodePath(volume(2), 2),
      );
      expect(await db.allVideoBooks(), hasLength(before));
    });
  });

  group('刮削检索词：套装目录名', () {
    String member(String release, String disc, String playlist) =>
        r'V:\U2\'
        '$release'
        r'\'
        '$disc'
        r'\BDMV\PLAYLIST\'
        '$playlist';

    test('盘名是卷标（没有盘内标题）时，套装目录的片名排最前', () {
      final List<String> season2 = videoScrapeTitleCandidates(
        workTitle: 'K_ON2',
        parsedSeries: '',
        videoPath: member(_season2, 'K_ON2_1', '00000.p01.mpls'),
      );
      expect(season2.first, 'K-ON!!');
      expect(season2, contains(_season2));

      final List<String> season1 = videoScrapeTitleCandidates(
        workTitle: 'K_ON',
        parsedSeries: '',
        videoPath: member(_season1, 'K_ON_BD_02', '00000.p01.mpls'),
      );
      expect(season1.first, 'けいおん！');
    });

    test('卷号目录 / 介质目录里套着出厂编号目录：取再往上的作品目录名（BUG-6422）', () {
      const String release = 'ガールズバンドクライ [BDMV] (2024)';
      expect(
        videoScrapeTitleCandidates(
          workTitle: 'UMXX_1083',
          parsedSeries: '',
          videoPath: member('$release\\Vol.2', 'UMXX_1083', '00001.p01.mpls'),
        ).first,
        'ガールズバンドクライ',
      );
      expect(
        videoScrapeTitleCandidates(
          workTitle: 'UMXX_1081',
          parsedSeries: '',
          videoPath: member(
            '$release\\棘アリ CD+BD\\BD',
            'UMXX_1081',
            '00001.mpls',
          ),
        ),
        contains('棘アリ CD+BD'),
      );
    });

    test('盘内标题是片名时它在前；卷标盘目录的套装目录名仍进候选', () {
      final List<String> movie = videoScrapeTitleCandidates(
        workTitle: '映画「けいおん！」',
        parsedSeries: '',
        videoPath: member(_movie, 'EIGA_K_ON', '00000.mpls'),
      );
      expect(movie.first, '映画「けいおん！」');
      expect(movie, contains(_movie));
    });

    test('盘目录是有人起的片名时不往上取（上一层可能是片库根）', () {
      final List<String> named = videoScrapeTitleCandidates(
        workTitle: 'Some Show',
        parsedSeries: '',
        videoPath: r'D:\Anime\Some Show\BDMV\PLAYLIST\00001.mpls',
      );
      expect(named, isNot(contains('Anime')));
      expect(named, contains('Some Show'));
    });
  });
}
