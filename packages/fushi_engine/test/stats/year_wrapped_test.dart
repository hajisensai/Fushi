import 'dart:convert';
import 'dart:io' show ZLibDecoder;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:fushi_engine/stats/year_wrapped.dart';
import 'package:test/test.dart';

StatFact _fact(
  String date, {
  String kind = 'book',
  String key = 'k1',
  String title = '吾輩は猫である',
  String format = 'epub',
  int hour = 21,
  int ms = 0,
  int chars = 0,
  int pages = 0,
}) => StatFact(
  mediaKind: kind,
  mediaKey: key,
  title: title,
  format: format,
  dateKey: date,
  hour: hour,
  ms: ms,
  chars: chars,
  pages: pages,
  lastActiveMs: 0,
);

StudySession _session(
  DateTime start,
  int ms, {
  String kind = 'book',
  String key = 'k1',
  String title = '吾輩は猫である',
}) => StudySession(
  mediaKind: kind,
  mediaKey: key,
  title: title,
  format: 'epub',
  deviceId: 'd',
  startAt: start.millisecondsSinceEpoch,
  endAt: start.millisecondsSinceEpoch + ms,
  durationMs: ms,
  chars: 0,
  pages: 0,
  segmentUids: const <String>[],
);

MinedSentenceRow _mined(
  int id,
  String date,
  String expr, {
  String title = '吾輩は猫である',
  String? bookKey = 'k1',
  String source = 'book',
}) => MinedSentenceRow(
  id: id,
  expression: expr,
  reading: 'よみ',
  glossary: '',
  sentence: '',
  source: source,
  documentTitle: title,
  bookKey: bookKey,
  dateKey: date,
  createdAt: id,
);

FavoriteSentenceRow _favorite(
  String id,
  String date,
  String text, {
  String title = '吾輩は猫である',
  String? bookKey = 'k1',
  String source = 'book',
}) => FavoriteSentenceRow(
  id: id,
  sentence: text,
  bookTitle: title,
  createdAtUs: 0,
  source: source,
  bookKey: bookKey,
  dateKey: date,
);

const int _min = 60000;

Map<String, Object?> _build(
  StatFacts facts, {
  Set<String> privateKeys = const <String>{},
  List<MinedSentenceRow> mined = const <MinedSentenceRow>[],
  List<FavoriteSentenceRow> favorites = const <FavoriteSentenceRow>[],
  YearWrappedReviews? reviews,
  YearWrappedLeaderboard? leaderboard,
}) => buildYearWrapped(
  facts: facts,
  sessions: facts.sessions,
  year: 2026,
  resetHour: 4,
  isPrivate: (ActivityMediaKind kind, String key) => privateKeys.contains(key),
  mined: mined,
  favoriteSentences: favorites,
  profileName: '',
  reviews: reviews,
  leaderboard: leaderboard,
);

void main() {
  test('按年汇总时长 / 字数 / 每日分钟 / 小时 / 分类，隔年的只进 prev', () {
    final StatFacts facts = StatFacts(
      daily: <StatFact>[
        _fact('2025-12-31', ms: 90 * _min, chars: 9000),
        _fact('2026-01-01', ms: 61 * _min, chars: 6000),
        _fact(
          '2026-01-01',
          kind: 'video',
          key: 'v1',
          title: '星降る町',
          format: '',
          ms: 30 * _min,
        ),
        _fact('2026-03-02', ms: 10 * 1000, chars: 50),
        _fact(
          '2026-07-10',
          ms: 0,
          chars: 0,
          pages: 3,
          format: 'manga',
          key: 'm1',
          title: '放課後',
        ),
        _fact(
          '2026-12-31',
          kind: 'review',
          key: 'srs',
          title: '',
          format: '',
          ms: 5 * _min,
        ),
      ],
      hourly: <StatFact>[
        _fact('2026-01-01', hour: 21, ms: 61 * _min),
        _fact('2026-01-01', hour: 7, ms: 30 * _min),
        _fact('2025-12-31', hour: 7, ms: 90 * _min),
      ],
      segments: const <StudySegmentRow>[],
      legacyActivity: const <ActivityEventRow>[],
      epubRows: const <EpubBookMeta>[],
    );
    final Map<String, Object?> p = _build(facts);

    expect(p['v'], kYearWrappedVersion);
    expect(p['years'], <int>[2026, 2025]);
    expect(p['tot'], <int>[(61 + 30 + 5) * _min + 10000, 6050, 3]);
    expect(p['prev'], 90 * _min);
    final List<int> days = p['d']! as List<int>;
    expect(days.length, 365);
    expect(days[0], 91);
    expect(days[60], 1, reason: '10 秒向上取整成 1 分钟');
    expect(days[190], 1, reason: '只翻了页、没有时长的一天也算活跃');
    expect(days[364], 5);
    expect(days[1], 0);
    final List<int> hours = p['h']! as List<int>;
    expect(hours[21], 61);
    expect(hours[7], 30, reason: '上一年的小时不计入');
    final List<List<Object>> cats = (p['c']! as List<Object?>)
        .cast<List<Object>>();
    expect(cats.map((List<Object> c) => c[0]), <String>[
      'novel',
      'video',
      'review',
    ]);
    final List<List<Object>> top = (p['top']! as List<Object?>)
        .cast<List<Object>>();
    expect(top.first, <Object>['novel', '吾輩は猫である', 61 * _min + 10000, 6050]);
    expect(
      top.any((List<Object> w) => w[0] == 'review'),
      isFalse,
      reason: '复习不是作品',
    );
    expect(p['sp'], <int>[6050, 61 * _min + 10000, 0, 0]);
  });

  test('私密作品计入总量但标题不出现在载荷里', () {
    final StatFacts facts = StatFacts(
      daily: <StatFact>[
        _fact(
          '2026-02-01',
          key: 'secret',
          title: '秘密の本',
          ms: 120 * _min,
          chars: 1,
        ),
        _fact('2026-02-01', ms: 10 * _min, chars: 1),
      ],
      hourly: const <StatFact>[],
      segments: const <StudySegmentRow>[],
      legacyActivity: const <ActivityEventRow>[],
      epubRows: const <EpubBookMeta>[],
      sessions: <StudySession>[
        _session(
          DateTime(2026, 2, 1, 21),
          120 * _min,
          key: 'secret',
          title: '秘密の本',
        ),
      ],
    );
    final Map<String, Object?> p = _build(
      facts,
      privateKeys: <String>{'secret'},
      mined: <MinedSentenceRow>[
        _mined(1, '2026-02-01', '内緒', title: '秘密の本', bookKey: 'secret'),
        _mined(2, '2026-02-02', '猫'),
      ],
      favorites: <FavoriteSentenceRow>[
        _favorite(
          'a',
          '2026-02-01',
          'これは秘密の本の一番いい一文です。',
          title: '秘密の本',
          bookKey: 'secret',
        ),
      ],
    );
    expect((p['tot']! as List<int>)[0], 130 * _min);
    expect(jsonEncode(p), isNot(contains('秘密の本')));
    expect(p['ls'], <Object>['novel', '', 120 * _min, '2026-02-01']);
    expect(p['fc'], <String>[
      '内緒',
      'よみ',
      '2026-02-01',
      '',
    ], reason: '第一张卡留词、去出处');
    expect(p['tm'], <Object>['吾輩は猫である', 1]);
    expect(p.containsKey('q'), isFalse);
    expect(p['fs'], 1);
  });

  test('书域的每种出处来源（有声书 / 歌词模式 / 漫画）都按 bookKey 判私密', () {
    final StatFacts facts = StatFacts(
      daily: <StatFact>[_fact('2026-03-01', ms: _min)],
      hourly: const <StatFact>[],
      segments: const <StudySegmentRow>[],
      legacyActivity: const <ActivityEventRow>[],
      epubRows: const <EpubBookMeta>[],
    );
    for (final String source in <String>['audiobook', 'lyrics', 'manga']) {
      final Map<String, Object?> p = _build(
        facts,
        privateKeys: <String>{'secret'},
        mined: <MinedSentenceRow>[
          _mined(
            1,
            '2026-03-01',
            '内緒',
            title: '秘密の本',
            bookKey: 'secret',
            source: source,
          ),
        ],
        favorites: <FavoriteSentenceRow>[
          _favorite(
            'a',
            '2026-03-01',
            'これは秘密の本の一番いい一文です。',
            title: '秘密の本',
            bookKey: 'secret',
            source: source,
          ),
        ],
      );
      expect(jsonEncode(p), isNot(contains('秘密の本')), reason: source);
      expect(p.containsKey('q'), isFalse, reason: source);
      expect(p.containsKey('tm'), isFalse, reason: source);
    }
  });

  test('凌晨的会话按统计日重置整点落到前一天', () {
    final StatFacts facts = StatFacts(
      daily: <StatFact>[_fact('2025-12-31', ms: _min)],
      hourly: const <StatFact>[],
      segments: const <StudySegmentRow>[],
      legacyActivity: const <ActivityEventRow>[],
      epubRows: const <EpubBookMeta>[],
      sessions: <StudySession>[_session(DateTime(2026, 1, 1, 2), 50 * _min)],
    );
    expect(_build(facts).containsKey('ls'), isFalse);
  });

  test('计数面、收藏句挑选、复习合计与编码往返', () {
    final StatFacts facts = StatFacts(
      daily: <StatFact>[_fact('2026-05-05', ms: _min)],
      hourly: const <StatFact>[],
      segments: const <StudySegmentRow>[],
      legacyActivity: const <ActivityEventRow>[],
      epubRows: const <EpubBookMeta>[],
      counters: StatCounterFacts(
        lookupCounters: const <LookupMiningCounterRow>[
          LookupMiningCounterRow(
            id: 1,
            bookKey: '',
            title: '',
            sourceType: 'book',
            dateKey: '2026-05-05',
            lookupCount: 40,
            mineCount: 0,
          ),
          LookupMiningCounterRow(
            id: 2,
            bookKey: '',
            title: '',
            sourceType: 'book',
            dateKey: '2025-05-05',
            lookupCount: 99,
            mineCount: 0,
          ),
        ],
        mining: const <MiningStatisticRow>[
          MiningStatisticRow(
            id: 1,
            sourceType: 'book',
            dateKey: '2026-05-05',
            count: 7,
          ),
        ],
      ),
    );
    final Map<String, Object?> p = _build(
      facts,
      favorites: <FavoriteSentenceRow>[
        _favorite('a', '2026-05-05', '短い'),
        _favorite('b', '2026-05-06', '吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。'),
        _favorite('c', '2025-05-06', '去年の一文'),
      ],
      reviews: (count: 300, ms: 3600000, correct: 240, rated: 290),
    );
    expect(p['lk'], 40);
    expect(p['cd'], 7);
    expect(p['fs'], 2);
    expect((p['q']! as List<String>).first, startsWith('吾輩は猫である。'));
    expect(p['rv'], <int>[300, 3600000, 240, 290]);
    expect(
      _build(
        facts,
        reviews: (count: 0, ms: 0, correct: 0, rated: 0),
      ).containsKey('rv'),
      isFalse,
    );

    final String encoded = encodeYearWrapped(p);
    expect(encoded, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
    final String padded = encoded.padRight((encoded.length + 3) ~/ 4 * 4, '=');
    final Object? decoded = jsonDecode(
      utf8.decode(ZLibDecoder(raw: true).convert(base64Url.decode(padded))),
    );
    expect(decoded, jsonDecode(jsonEncode(p)));
  });

  test('登录了排行榜才带 lb：[id, 昵称, 编号, 头像地址, 主页地址]', () {
    final StatFacts facts = StatFacts(
      daily: <StatFact>[_fact('2026-05-05', ms: _min)],
      hourly: const <StatFact>[],
      segments: const <StudySegmentRow>[],
      legacyActivity: const <ActivityEventRow>[],
      epubRows: const <EpubBookMeta>[],
    );
    expect(_build(facts).containsKey('lb'), isFalse);
    final Map<String, Object?> p = _build(
      facts,
      leaderboard: (
        id: 'acc1',
        nickname: 'ふし',
        discriminator: 42,
        avatarUrl: 'https://rank.fushi.moe/img/a/acc1-1.jpg',
        profileUrl: 'https://rank.fushi.moe/u/acc1',
      ),
    );
    expect(p['lb'], <Object>[
      'acc1',
      'ふし',
      42,
      'https://rank.fushi.moe/img/a/acc1-1.jpg',
      'https://rank.fushi.moe/u/acc1',
    ]);
  });
}
