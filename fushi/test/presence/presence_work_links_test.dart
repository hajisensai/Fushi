import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart'
    show galgamePresencePageUrl;
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/presence/discord_presence_payload.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_work_links.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/leaderboard/local_shelf.dart' show LocalShelfKey;

/// 动态按钮的身份反查（书架单位 key）、视频刮削封面 / 条目页、galgame 外链优先级。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  PresenceActivity activity(PresenceKind kind, PresenceSubject subject) =>
      PresenceActivity(kind: kind, subject: subject, title: 't');

  group('DiscordPresenceLinkSource', () {
    final Uri profile = Uri.parse('https://rank.example/u/me');
    Uri? workUrl(String key) => Uri.parse('https://rank.example/w/$key');

    test('书 / 漫画、galgame 直接按书架 key 反查；不上书架的种类没有作品页', () {
      final DiscordPresenceLinkSource source = DiscordPresenceLinkSource(
        profileUrl: () => profile,
        workUrl: workUrl,
        videoUnitKey: (String _) async => fail('非视频不读库'),
      );
      addTearDown(source.dispose);
      expect(
        source.linksFor(
          activity(PresenceKind.book, const PresenceBookSubject('bk')),
        ),
        DiscordPresenceLinks(
          profile: profile,
          leaderboardWork: workUrl(LocalShelfKey.book('bk')),
        ),
      );
      expect(
        source.shelfKeyOf(const PresenceGameSubject('g1', adult: false)),
        LocalShelfKey.game('g1'),
      );
      for (final PresenceSubject s in <PresenceSubject>[
        const PresenceMusicSubject(albumUid: 'a'),
        const PresenceReviewSubject(),
        const PresenceSrtBookSubject('srt'),
      ]) {
        expect(source.shelfKeyOf(s), isNull, reason: '$s');
        expect(
          source.linksFor(activity(PresenceKind.music, s)),
          DiscordPresenceLinks(profile: profile),
        );
      }
    });

    test('视频按书架单位反查：读库查到前为 null，查到后通知并缓存', () async {
      final List<String> asked = <String>[];
      final DiscordPresenceLinkSource source = DiscordPresenceLinkSource(
        profileUrl: () => null,
        workUrl: workUrl,
        videoUnitKey: (String uid) async {
          asked.add(uid);
          return LocalShelfKey.videoCollection(7);
        },
      );
      addTearDown(source.dispose);
      int notified = 0;
      source.addListener(() => notified++);
      final PresenceActivity ep = activity(
        PresenceKind.video,
        const PresenceVideoSubject('ep1'),
      );

      expect(source.linksFor(ep), DiscordPresenceLinks.none);
      expect(source.linksFor(ep), DiscordPresenceLinks.none);
      await pumpEventQueue();
      expect(asked, <String>['ep1'], reason: '同一条在途只查一次');
      expect(notified, 1);
      expect(
        source.linksFor(ep),
        DiscordPresenceLinks(leaderboardWork: workUrl('video:c7')),
      );
      expect(asked, hasLength(1), reason: '查到后走缓存');
    });

    test('排行榜变化：作废视频归属缓存并转发通知；作废前在途的结果丢掉', () async {
      final ValueNotifier<int> leaderboard = ValueNotifier<int>(0);
      final List<Completer<String>> pending = <Completer<String>>[];
      final DiscordPresenceLinkSource source = DiscordPresenceLinkSource(
        profileUrl: () => null,
        workUrl: workUrl,
        videoUnitKey: (String _) {
          final Completer<String> c = Completer<String>();
          pending.add(c);
          return c.future;
        },
        changes: leaderboard,
      );
      addTearDown(source.dispose);
      int notified = 0;
      source.addListener(() => notified++);
      const PresenceVideoSubject ep = PresenceVideoSubject('ep1');

      expect(source.shelfKeyOf(ep), isNull);
      leaderboard.value++;
      expect(notified, 1, reason: '排行榜变化转发给控制器');
      pending.first.complete(LocalShelfKey.videoBook('ep1'));
      await pumpEventQueue();
      expect(notified, 1, reason: '作废前的结果按旧归属算，丢掉');

      expect(source.shelfKeyOf(ep), isNull);
      expect(pending, hasLength(2), reason: '作废后按需重查');
      pending.last.complete(LocalShelfKey.videoCollection(3));
      await pumpEventQueue();
      expect(source.shelfKeyOf(ep), LocalShelfKey.videoCollection(3));

      leaderboard.value++;
      expect(source.shelfKeyOf(ep), isNull, reason: '同步后归属可能变了，重查');
    });
  });

  group('resolveVideoPresenceLinks', () {
    late FushiDatabase db;
    setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<int> movie(String uid) async {
      await db
          .into(db.videoBooks)
          .insert(
            VideoBooksCompanion.insert(
              bookUid: uid,
              title: uid,
              videoPath: rootRegistry.toStored('/v/$uid.mkv'),
            ),
          );
      return db
          .into(db.videoMetadataWorks)
          .insert(
            VideoMetadataWorksCompanion.insert(
              bookUid: Value<String?>(uid),
              mediaType: 'movie',
              title: uid,
              updatedAt: 0,
            ),
          );
    }

    Future<void> image(
      int work,
      String provider,
      String url, {
      String kind = 'cover',
      int position = 0,
    }) => db
        .into(db.videoMetadataImages)
        .insert(
          VideoMetadataImagesCompanion.insert(
            workId: Value<int?>(work),
            provider: provider,
            kind: kind,
            position: Value<int>(position),
            remoteUrl: url,
            updatedAt: 0,
          ),
        );

    test('媒体服务器的海报不出现在动态里，取下一张公开封面', () async {
      final int w = await movie('m1');
      await image(w, 'mediaserver', 'https://nas.home.lan/Items/9/Primary');
      await image(
        w,
        'tmdb',
        'https://image.tmdb.org/t/p/w500/m1.jpg',
        kind: 'poster',
        position: 1,
      );
      final VideoPresenceLinks links = await resolveVideoPresenceLinks(
        db,
        bookUid: 'm1',
      );
      expect(links.cover, Uri.parse('https://image.tmdb.org/t/p/w500/m1.jpg'));
      expect(links.page, isNull);
    });

    test('只有媒体服务器的图：没有封面；条目页取刮削记录的 detailUrl', () async {
      final int w = await movie('m2');
      await image(w, 'mediaserver', 'https://nas.home.lan/Items/2/Primary');
      await db.upsertVideoScrapeMeta(
        VideoScrapeMetaCompanion.insert(
          bookUid: 'm2',
          source: 'tmdb',
          subjectId: '42',
          title: 'm2',
          detailUrl: const Value<String?>(
            'https://www.themoviedb.org/movie/42',
          ),
          scrapedAt: DateTime(2026),
        ),
      );
      final VideoPresenceLinks links = await resolveVideoPresenceLinks(
        db,
        bookUid: 'm2',
      );
      expect(links.cover, isNull);
      expect(links.page, Uri.parse('https://www.themoviedb.org/movie/42'));
    });
  });

  group('galgamePresencePageUrl', () {
    GalgameEntry entry({String? primary}) => GalgameEntry(
      id: 'g',
      name: 'g',
      exePath: r'C:\g\g.exe',
      workdir: r'C:\g',
      addedAt: DateTime(2026),
      primarySource: primary,
    );
    GalgameSourceRow row(String source, String? id) => GalgameSourceRow(
      gameId: 'g',
      source: source,
      externalId: id,
      dataJson: '{}',
      fetchedAt: 0,
    );

    test('主显示源绑了 id 就用它', () {
      expect(
        galgamePresencePageUrl(entry(primary: 'vndb'), <GalgameSourceRow>[
          row('bgm', '123'),
          row('vndb', 'v17'),
        ]),
        Uri.parse('https://vndb.org/v17'),
      );
    });

    test('主源没有 id（或是 mixed）：按 bgm → vndb → dlsite 取第一个绑了的', () {
      expect(
        galgamePresencePageUrl(entry(primary: 'bgm'), <GalgameSourceRow>[
          row('dlsite', 'RJ01014447'),
          row('bgm', '  '),
          row('vndb', 'v17'),
        ]),
        Uri.parse('https://vndb.org/v17'),
      );
      expect(
        galgamePresencePageUrl(entry(primary: 'mixed'), <GalgameSourceRow>[
          row('vndb', null),
          row('bgm', '123'),
        ]),
        Uri.parse('https://bgm.tv/subject/123'),
      );
    });

    test('都没绑 id / 未知源：null', () {
      expect(
        galgamePresencePageUrl(entry(primary: 'bgm'), <GalgameSourceRow>[
          row('bgm', ''),
          row('unknown', 'x'),
        ]),
        isNull,
      );
      expect(
        galgamePresencePageUrl(entry(), const <GalgameSourceRow>[]),
        isNull,
      );
    });
  });
}
