import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/presence/discord_presence_payload.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/utils/misc/official_links.dart';

/// [buildDiscordActivity]：活动类型、三档详略、三种名字（D8）、封面只用远程 URL、
/// 按钮（主页 / 获取 Fushi + 查看作品）、播放类时间戳、Discord 长度限制。
void main() {
  final DiscordPresenceStrings s = DiscordPresenceStrings(
    neutralName: (PresenceKind k) => 'neutral-${k.name}',
    activityLine: (PresenceKind k) => 'doing-${k.name}',
    chapter: (String c) => 'Ch. $c',
    chapterOf: (int c, int n) => 'Ch. $c of $n',
    volume: (String v) => 'Vol. $v',
    page: (int p) => 'p. $p',
    pageOf: (int p, int n) => 'p. $p/$n',
    seasonEpisode: (int se, int e) => 'S$se · E$e',
    episode: (int e) => 'E$e',
    byArtist: (String a) => 'by $a',
    cardsLeft: (int n) => '$n left',
    appName: 'Fushi',
    buttonProfile: 'My profile',
    buttonGetApp: 'Get Fushi',
    buttonWork: 'View title',
  );
  final DateTime now = DateTime.utc(2026, 11, 28, 12);
  final Uri cover = Uri.parse('https://s4.anilist.co/cover.jpg');

  final PresenceActivity novel = PresenceActivity(
    kind: PresenceKind.book,
    subject: const PresenceBookSubject('bk'),
    title: '銀河鉄道の夜',
    progress: const PresenceReadingProgress(
      chapter: 3,
      chapterCount: 9,
      fraction: 0.34,
    ),
    remoteCoverUrl: cover,
    startedAt: DateTime.utc(2026, 11, 28, 11, 20),
  );

  Map<String, Object?> build(
    PresenceActivity a, [
    DiscordPresenceSettings settings = const DiscordPresenceSettings(),
    DiscordPresenceLinks links = DiscordPresenceLinks.none,
  ]) => buildDiscordActivity(a, settings, s, now: now, links: links);

  final Uri profile = Uri.parse('https://rank.fushi.moe/u/acc1');
  final Uri lbWork = Uri.parse('https://rank.fushi.moe/w/work1');
  final Uri scrapedPage = Uri.parse('https://anidb.net/anime/1');
  final PresenceActivity novelWithPage = PresenceActivity(
    kind: PresenceKind.book,
    subject: const PresenceBookSubject('bk'),
    title: '銀河鉄道の夜',
    remotePageUrl: scrapedPage,
  );

  List<Map<String, Object?>> buttonsOf(Map<String, Object?> json) =>
      (json['buttons'] as List<Object?>? ?? const <Object?>[])
          .cast<Map<String, Object?>>();

  test('defaults: Fushi name, title + progress, remote cover, elapsed', () {
    final Map<String, Object?> json = build(novel);
    expect(json, <String, Object?>{
      'type': 0,
      'details': '銀河鉄道の夜',
      'state': 'Ch. 3 of 9 · 34%',
      'assets': <String, Object?>{
        'large_image': 'https://s4.anilist.co/cover.jpg',
        'large_text': '銀河鉄道の夜',
        'small_image': 'mode_book',
        'small_text': 'Fushi',
      },
      'timestamps': <String, Object?>{
        'start':
            DateTime.utc(2026, 11, 28, 11, 20).millisecondsSinceEpoch ~/ 1000,
      },
      'buttons': <Map<String, Object?>>[
        <String, Object?>{
          'label': 'Get Fushi',
          'url': kOfficialDownloadPageUrl,
        },
      ],
    });
    expect(json.containsKey('name'), isFalse);
  });

  test('activity types: Playing / Listening / Watching', () {
    expect(discordActivityType(PresenceKind.book), 0);
    expect(discordActivityType(PresenceKind.manga), 0);
    expect(discordActivityType(PresenceKind.game), 0);
    expect(discordActivityType(PresenceKind.review), 0);
    expect(discordActivityType(PresenceKind.music), 2);
    expect(discordActivityType(PresenceKind.audiobook), 2);
    expect(discordActivityType(PresenceKind.video), 3);
  });

  test('detail "title": no progress line', () {
    final Map<String, Object?> json = build(
      novel,
      const DiscordPresenceSettings(detail: DiscordPresenceDetail.title),
    );
    expect(json['details'], '銀河鉄道の夜');
    expect(json.containsKey('state'), isFalse);
  });

  test('detail "kind": no title anywhere, no cover', () {
    final Map<String, Object?> json = build(
      novel,
      const DiscordPresenceSettings(detail: DiscordPresenceDetail.kind),
    );
    expect(json['details'], 'doing-book');
    expect(json.containsKey('state'), isFalse);
    final Map<String, Object?> assets = json['assets']! as Map<String, Object?>;
    expect(assets['large_image'], DiscordPresenceAssets.appLogo);
    expect(assets.containsKey('large_text'), isFalse);
    expect(json.toString(), isNot(contains('銀河鉄道の夜')));
  });

  test(
    'name "title": title becomes the name, progress moves up, Fushi stays as the badge',
    () {
      final Map<String, Object?> json = build(
        novel,
        const DiscordPresenceSettings(name: DiscordPresenceName.title),
      );
      expect(json['name'], '銀河鉄道の夜');
      expect(json['status_display_type'], 0);
      expect(json['details'], 'Ch. 3 of 9 · 34%');
      expect(json.containsKey('state'), isFalse);
      final Map<String, Object?> assets =
          json['assets']! as Map<String, Object?>;
      expect(assets['small_image'], 'mode_book');
    },
  );

  test('name "title" with detail "kind" falls back to the neutral name', () {
    final Map<String, Object?> json = build(
      novel,
      const DiscordPresenceSettings(
        name: DiscordPresenceName.title,
        detail: DiscordPresenceDetail.kind,
      ),
    );
    expect(json['name'], 'neutral-book');
    expect(json.toString(), isNot(contains('銀河鉄道の夜')));
  });

  test('name "none": neutral name, no Fushi images or text at all', () {
    final Map<String, Object?> json = build(
      novel,
      const DiscordPresenceSettings(
        name: DiscordPresenceName.none,
        detail: DiscordPresenceDetail.kind,
      ),
    );
    expect(json['name'], 'neutral-book');
    expect(
      json.containsKey('details'),
      isFalse,
      reason: 'name already says it',
    );
    expect(json.containsKey('assets'), isFalse);
    expect(json.toString(), isNot(contains('Fushi')));
    expect(json.toString(), isNot(contains('fushi')));
  });

  test('cover off or missing → app logo, never a local path', () {
    final Map<String, Object?> off = build(
      novel,
      const DiscordPresenceSettings(showCover: false),
    );
    expect(
      (off['assets']! as Map<String, Object?>)['large_image'],
      DiscordPresenceAssets.appLogo,
    );
    final PresenceActivity noCover = PresenceActivity(
      kind: PresenceKind.book,
      subject: const PresenceBookSubject('bk'),
      title: 'T',
    );
    expect(
      (build(noCover)['assets']! as Map<String, Object?>)['large_image'],
      DiscordPresenceAssets.appLogo,
    );
  });

  test('elapsed off → no timestamps for reading', () {
    final Map<String, Object?> json = build(
      novel,
      const DiscordPresenceSettings(showElapsed: false),
    );
    expect(json.containsKey('timestamps'), isFalse);
  });

  test(
    'video: Watching, episode line, start/end from position and duration',
    () {
      final PresenceActivity ep = PresenceActivity(
        kind: PresenceKind.video,
        subject: const PresenceVideoSubject('v1'),
        title: '星の記憶',
        progress: const PresenceEpisodeProgress(
          season: 1,
          episode: 4,
          episodeTitle: '約束の場所',
        ),
        playbackPosition: const Duration(minutes: 9, seconds: 47),
        playbackDuration: const Duration(minutes: 23, seconds: 40),
      );
      final Map<String, Object?> json = build(
        ep,
        const DiscordPresenceSettings(showElapsed: false),
      );
      expect(json['type'], 3);
      expect(json['state'], 'S1 · E4 · 約束の場所');
      final DateTime start = now.subtract(
        const Duration(minutes: 9, seconds: 47),
      );
      expect(json['timestamps'], <String, Object?>{
        'start': start.millisecondsSinceEpoch ~/ 1000,
        'end':
            start
                .add(const Duration(minutes: 23, seconds: 40))
                .millisecondsSinceEpoch ~/
            1000,
      });
    },
  );

  test('music: artist line, album as cover text', () {
    final PresenceActivity track = PresenceActivity(
      kind: PresenceKind.music,
      subject: const PresenceMusicSubject(trackUid: 't'),
      title: '月の光',
      progress: const PresenceTrackProgress(
        artist: 'Example Ensemble',
        album: 'Nocturnes',
      ),
      remoteCoverUrl: cover,
      playbackPosition: Duration.zero,
    );
    final Map<String, Object?> json = build(track);
    expect(json['type'], 2);
    expect(json['state'], 'by Example Ensemble');
    expect(
      (json['assets']! as Map<String, Object?>)['large_text'],
      'Nocturnes',
    );
  });

  test('review (no title): activity line, then language and cards left', () {
    const PresenceActivity review = PresenceActivity(
      kind: PresenceKind.review,
      subject: PresenceReviewSubject(),
      title: '',
      progress: PresenceReviewProgress(language: 'Japanese', cardsLeft: 42),
    );
    final Map<String, Object?> json = build(review);
    expect(json['details'], 'doing-review');
    expect(json['state'], 'Japanese · 42 left');

    final Map<String, Object?> neutral = build(
      review,
      const DiscordPresenceSettings(name: DiscordPresenceName.none),
    );
    expect(neutral['name'], 'neutral-review');
    expect(neutral['details'], 'Japanese · 42 left');
    expect(neutral.containsKey('state'), isFalse);

    final Map<String, Object?> kindOnly = build(
      review,
      const DiscordPresenceSettings(detail: DiscordPresenceDetail.kind),
    );
    expect(kindOnly['details'], 'doing-review');
    expect(kindOnly.containsKey('state'), isFalse);
  });

  test('manga: volume, chapter and page', () {
    final Map<String, Object?> json = build(
      const PresenceActivity(
        kind: PresenceKind.manga,
        subject: PresenceBookSubject('m'),
        title: 'M',
        progress: PresenceMangaProgress(
          volume: '5',
          chapter: '41',
          page: 12,
          pageCount: 30,
        ),
      ),
    );
    expect(json['state'], 'Vol. 5 · Ch. 41 · p. 12/30');
  });

  test(
    'Discord length limits: long text is cut to 128, one-character titles padded to 2',
    () {
      final Map<String, Object?> long = build(
        PresenceActivity(
          kind: PresenceKind.book,
          subject: const PresenceBookSubject('b'),
          title: 'あ' * 200,
        ),
      );
      expect((long['details']! as String).length, 128);
      final Map<String, Object?> short = build(
        const PresenceActivity(
          kind: PresenceKind.book,
          subject: PresenceBookSubject('b'),
          title: '雪',
        ),
      );
      expect((short['details']! as String).length, 2);
    },
  );

  test('settings parse unknown values to defaults', () {
    expect(DiscordPresenceDetail.parse('bogus'), DiscordPresenceDetail.full);
    expect(DiscordPresenceDetail.parse(null), DiscordPresenceDetail.full);
    expect(DiscordPresenceName.parse('bogus'), DiscordPresenceName.fushi);
    expect(DiscordPresenceName.parse('none'), DiscordPresenceName.none);
  });

  group('buttons (D6, 2026-12-14)', () {
    test('leaderboard account: my profile, then the leaderboard work page', () {
      final Map<String, Object?> json = build(
        novelWithPage,
        const DiscordPresenceSettings(),
        DiscordPresenceLinks(profile: profile, leaderboardWork: lbWork),
      );
      expect(buttonsOf(json), <Map<String, Object?>>[
        <String, Object?>{'label': 'My profile', 'url': profile.toString()},
        <String, Object?>{'label': 'View title', 'url': lbWork.toString()},
      ]);
    });

    test('no account: get Fushi; work falls back to the scraped page', () {
      final Map<String, Object?> json = build(novelWithPage);
      expect(buttonsOf(json), <Map<String, Object?>>[
        <String, Object?>{
          'label': 'Get Fushi',
          'url': kOfficialDownloadPageUrl,
        },
        <String, Object?>{'label': 'View title', 'url': scrapedPage.toString()},
      ]);
    });

    test('no work link at all: only the first button', () {
      final Map<String, Object?> json = build(
        novel,
        const DiscordPresenceSettings(),
        DiscordPresenceLinks(profile: profile),
      );
      expect(buttonsOf(json).single['url'], profile.toString());
    });

    test('buttons off: none at all', () {
      final Map<String, Object?> json = build(
        novelWithPage,
        const DiscordPresenceSettings(showButtons: false),
        DiscordPresenceLinks(profile: profile, leaderboardWork: lbWork),
      );
      expect(json.containsKey('buttons'), isFalse);
    });

    test('detail "kind" hides the title, so no work button', () {
      final Map<String, Object?> json = build(
        novelWithPage,
        const DiscordPresenceSettings(detail: DiscordPresenceDetail.kind),
        DiscordPresenceLinks(profile: profile, leaderboardWork: lbWork),
      );
      expect(buttonsOf(json).single['url'], profile.toString());
    });

    test('name "none": no Fushi-hosted link, only the scraped page', () {
      final Map<String, Object?> json = build(
        novelWithPage,
        const DiscordPresenceSettings(name: DiscordPresenceName.none),
        DiscordPresenceLinks(profile: profile, leaderboardWork: lbWork),
      );
      expect(buttonsOf(json), <Map<String, Object?>>[
        <String, Object?>{'label': 'View title', 'url': scrapedPage.toString()},
      ]);
      expect(json.toString(), isNot(contains('fushi')));
    });

    test('Discord limits: long label is cut to 32, over-long url dropped', () {
      final DiscordPresenceStrings long = DiscordPresenceStrings(
        neutralName: s.neutralName,
        activityLine: s.activityLine,
        chapter: s.chapter,
        chapterOf: s.chapterOf,
        volume: s.volume,
        page: s.page,
        pageOf: s.pageOf,
        seasonEpisode: s.seasonEpisode,
        episode: s.episode,
        byArtist: s.byArtist,
        cardsLeft: s.cardsLeft,
        appName: s.appName,
        buttonProfile: 'x' * 40,
        buttonGetApp: s.buttonGetApp,
        buttonWork: s.buttonWork,
      );
      final Map<String, Object?> json = buildDiscordActivity(
        novel,
        const DiscordPresenceSettings(),
        long,
        now: now,
        links: DiscordPresenceLinks(
          profile: profile,
          leaderboardWork: Uri.parse('https://e.com/${'a' * 600}'),
        ),
      );
      final List<Map<String, Object?>> buttons = buttonsOf(json);
      expect(buttons, hasLength(1));
      expect((buttons.single['label']! as String).length, 32);
    });
  });
}
