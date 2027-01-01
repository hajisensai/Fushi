import 'dart:convert';

import 'package:fushi/src/media/downloads/widget_download_live_state.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/platform/widget_links.dart';
import 'package:fushi/src/platform/widget_progress.dart';
import 'package:fushi/src/platform/widget_snapshot.dart';
import 'package:fushi/src/platform/widget_snapshot_labels.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/stats/study_goals.dart' show studyGoalCompactText;
import 'package:fushi_engine/media/torrent/torrent_backend.dart'
    show TorrentPhase;
import 'package:fushi_engine/stats/study_goal_language.dart'
    show StudyGoalUnitChoice;
import 'package:fushi_platform/fushi_channels.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsDayContext;

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

/// 周日起一周的历法（「周从哪天开始」= 周日的配置）。
const StatCalendar _kSundayCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.sunday,
);

/// Android 桌面小组件快照：纯构建函数的 JSON 形状 / 夹取 / 模块门控 / 空态 / 目标 /
/// provider 隔离 / 词汇，以及发布器的签名去重（与原生侧 `WidgetSnapshot.kt` 的解析
/// 契约对齐，契约文档 docs/agent/android-widgets.md）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String today = '2026-10-23'; // 周五
  final WidgetSnapshotLabels labels = WidgetSnapshotLabels(<String, String>{
    for (final String key in kWidgetLabelKeys) key: 'L:$key',
  });

  String time(int ms) => '${ms ~/ 60000}m';
  String chars(int n) => '$n chars';
  String count(int n) => '#$n';
  String age(int epochMs) => 'age:$epochMs';
  String weekday(String key) => 'wd:${key.substring(8)}';

  WidgetMediaInput item(
    String id, {
    WidgetMediaKind kind = WidgetMediaKind.book,
    int recentAt = 0,
    double progress = 0.5,
    String cover = '',
    String subtitle = '',
    String title = 'T',
  }) => WidgetMediaInput(
    kind: kind,
    id: id,
    title: title,
    subtitle: subtitle,
    progress: progress,
    coverPath: cover,
    recentAt: recentAt,
  );

  Map<String, Object?> build({
    List<WidgetMediaInput> media = const <WidgetMediaInput>[],
    WidgetModulesInput modules = const WidgetModulesInput(),
    WidgetImmersionInput immersion = const WidgetImmersionInput(),
    WidgetGoalsInput goals = const WidgetGoalsInput(calendar: _kCal),
    WidgetSrsInput srs = const WidgetSrsInput(provider: WidgetSrsProvider.anki),
    List<WidgetVocabInput> vocab = const <WidgetVocabInput>[],
    WidgetNowPlayingInput? nowPlaying,
    String day = today,
    int generatedAt = 1000,
    WidgetImmersionInput? goalImmersion,
    bool hideTitles = false,
    bool hideDefinitions = false,
    bool hideProfile = false,
    String profileName = 'Default',
    bool multiProfile = false,
    int? activeProfileId,
    List<WidgetProfileInput> otherProfiles = const <WidgetProfileInput>[],
    WidgetDownloadsInput downloads = const WidgetDownloadsInput(),
    WidgetOnDeckInput onDeck = const WidgetOnDeckInput(),
    int? nextDayAt,
  }) => buildWidgetSnapshot(
    day: day,
    generatedAt: generatedAt,
    labels: labels,
    modules: modules,
    media: media,
    immersion: immersion,
    goalImmersion: goalImmersion ?? immersion,
    goals: goals,
    srs: srs,
    vocab: vocab,
    nowPlaying: nowPlaying,
    formatTime: time,
    formatChars: chars,
    formatCount: count,
    formatAge: age,
    weekdayLabel: weekday,
    formatTimeLeft: (int ms) => '~${ms ~/ 60000}m left',
    formatEta: (int ms) =>
        (short: '${ms ~/ 60000}m', long: '~${ms ~/ 60000} min'),
    downloads: downloads,
    onDeck: onDeck,
    categoryLabels: <WidgetImmersionCategory, String>{
      for (final WidgetImmersionCategory c in WidgetImmersionCategory.values)
        c: 'C:${c.wire}',
    },
    profileName: profileName,
    multiProfile: multiProfile,
    activeProfileId: activeProfileId,
    otherProfiles: otherProfiles,
    hideTitles: hideTitles,
    hideDefinitions: hideDefinitions,
    hideProfile: hideProfile,
    nextDayAt: nextDayAt,
  );

  /// 一条目标记录（测试用 id = metric wire，除非另给）。
  StudyGoal sg(
    StudyGoalId metric,
    int target, {
    StudyGoalPeriod period = StudyGoalPeriod.daily,
    String? language,
    Set<int> days = const <int>{},
    String? id,
  }) => StudyGoal(
    id: id ?? metric.wire,
    metric: metric,
    period: period,
    target: target,
    language: language,
    activeWeekdays: days,
  );

  /// 目标输入；标签 = `G:<metric>[_<period>][@<lang>][ (rest)]`，看得出调用方拿到的
  /// 是哪条记录、是否休息日。
  WidgetGoalsInput gi(
    List<StudyGoal> goals, {
    Map<String, WidgetImmersionInput> languageImmersion =
        const <String, WidgetImmersionInput>{},
    Map<String, int> minedByDay = const <String, int>{},
    String Function(int words)? formatWords,
    StatCalendar calendar = _kCal,
  }) => WidgetGoalsInput(
    goals: goals,
    languageImmersion: languageImmersion,
    minedByDay: minedByDay,
    formatWords: formatWords,
    labelOf: (StudyGoal g, {required bool restDay}) =>
        'G:${g.metric.wire}'
        '${g.period == StudyGoalPeriod.daily ? '' : '_${g.period.wire}'}'
        '${g.language == null ? '' : '@${g.language}'}'
        '${restDay ? ' (rest)' : ''}',
    calendar: calendar,
  );

  List<Map<String, Object?>> listOf(Object? v) =>
      (v! as List<Object?>).cast<Map<String, Object?>>();
  Map<String, Object?> mapOf(Object? v) => v! as Map<String, Object?>;
  List<Map<String, Object?>> shelfOf(Map<String, Object?> s) =>
      listOf(s['shelf']);

  /// 一天的沉浸毫秒。
  Map<WidgetImmersionCategory, int> day(
    int reading, [
    int listening = 0,
    int watching = 0,
    int games = 0,
  ]) => <WidgetImmersionCategory, int>{
    WidgetImmersionCategory.reading: reading * 60000,
    WidgetImmersionCategory.listening: listening * 60000,
    WidgetImmersionCategory.watching: watching * 60000,
    WidgetImmersionCategory.games: games * 60000,
  };

  group('buildWidgetSnapshot shape', () {
    test('has the exact v2 JSON shape the native side parses', () {
      final Map<String, Object?> s = build(
        media: <WidgetMediaInput>[
          item(
            'b1',
            title: '  Title  ',
            subtitle: ' Author ',
            progress: 0.25,
            cover: '/data/cover.jpg',
            recentAt: 10,
          ),
        ],
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            today: day(30, 0, 12),
          },
          charsByDay: const <String, int>{today: 12400},
          activeDays: const <String>{today},
        ),
        goals: gi(<StudyGoal>[sg(StudyGoalId.chars, 24800)]),
        multiProfile: true,
      );
      // 能原样过 JSON（通道里发的就是 jsonEncode）。
      final Map<String, dynamic> json =
          jsonDecode(jsonEncode(s)) as Map<String, dynamic>;
      expect(json['v'], 2);
      expect(json['day'], today);
      expect(json['generatedAt'], 1000);
      expect(json['profile'], <String, Object?>{
        'id': null,
        'name': 'Default',
        'multi': true,
      });
      // No active profile id: no profile list (nothing to pin to).
      expect(json['profiles'], isEmpty);
      expect(json['privacy'], <String, bool>{
        'hideTitles': false,
        'hideDefinitions': false,
        'hideProfile': false,
      });
      expect((json['labels'] as Map<String, dynamic>).keys.toSet(), <String>{
        ...kWidgetLabelKeys,
      });
      expect(json['modules'], <String, bool>{
        'books': true,
        'manga': true,
        'video': true,
        'lookup': true,
        'srs': true,
        'music': true,
        'games': true,
      });
      final Map<String, dynamic> cont =
          json['continue'] as Map<String, dynamic>;
      expect(cont, <String, Object?>{
        'kind': 'book',
        'id': 'b1',
        'title': 'Title',
        'subtitle': 'Author',
        'progress': 0.25,
        'cover': '/data/cover.jpg',
        'position': '25%',
        'lastActive': 'age:10',
        'remaining': '',
        'link': 'fushi://widget/continue?kind=book&id=b1',
      });
      expect(
        (json['today'] as Map<String, dynamic>).keys,
        containsAll(<String>[
          'time',
          'chars',
          'goal',
          'streak',
          'totalMs',
          'categories',
          'goalMs',
          'goalTime',
          'goalFrac',
        ]),
      );
      expect(
        (json['week'] as Map<String, dynamic>).keys,
        containsAll(<String>[
          'minutes',
          'days',
          'time',
          'chars',
          'prevTime',
          'deltaPct',
          'reviews',
          'goalDays',
        ]),
      );
      expect(
        (json['month'] as Map<String, dynamic>).keys,
        containsAll(<String>[
          'minutes',
          'reviews',
          'time',
          'activeDays',
          'firstWeekday',
          'weekStart',
        ]),
      );
      expect(
        (json['streak'] as Map<String, dynamic>).keys,
        containsAll(<String>[
          'current',
          'longest',
          'srsCurrent',
          'srsLongest',
          'week',
        ]),
      );
      expect(json['goals'], isA<List<Object?>>());
      expect(json['vocab'], isA<List<Object?>>());
    });

    test('is deterministic: same inputs give identical JSON', () {
      Map<String, Object?> make() => build(
        media: <WidgetMediaInput>[item('a', recentAt: 1), item('b')],
        vocab: <WidgetVocabInput>[
          const WidgetVocabInput(term: 'x', createdAt: 1, origin: 'mined'),
        ],
      );
      expect(jsonEncode(make()), jsonEncode(make()));
    });

    test('empty everything: zeros, empty lists, null delta, no throw', () {
      final Map<String, Object?> s = build();
      expect(s['continue'], isNull);
      expect(shelfOf(s), isEmpty);
      expect(s['goals'], isEmpty);
      expect(s['vocab'], isEmpty);
      final Map<String, Object?> t = mapOf(s['today']);
      expect(t['totalMs'], 0);
      expect(t['goalMs'], 0);
      expect(t['goalTime'], '');
      expect(t['goalFrac'], 0);
      expect(t['goal'], 0);
      final Map<String, Object?> w = mapOf(s['week']);
      expect(w['minutes'], List<int>.filled(7, 0));
      expect(w['deltaPct'], isNull);
      expect(w['goalDays'], isNull);
      expect(w['reviews'], isNull);
      final Map<String, Object?> m = mapOf(s['month']);
      expect(m['minutes'], List<int>.filled(35, 0));
      expect(m['reviews'], isNull);
      expect(m['activeDays'], 0);
      final Map<String, Object?> st = mapOf(s['streak']);
      expect(st['current'], 0);
      expect(st['longest'], 0);
      expect(st['week'], List<bool>.filled(7, false));
    });
  });

  group('media shelf', () {
    test('continue is the most recent item; shelf is capped at 4', () {
      final Map<String, Object?> s = build(
        media: <WidgetMediaInput>[
          item('old', recentAt: 1),
          item('newest', kind: WidgetMediaKind.video, recentAt: 99),
          item('mid', recentAt: 50),
          item('m2', kind: WidgetMediaKind.manga, recentAt: 40),
          item('m3', recentAt: 30),
          item('m4', recentAt: 20),
        ],
      );
      expect(mapOf(s['continue'])['id'], 'newest');
      expect(shelfOf(s).map((Map<String, Object?> e) => e['id']), <String>[
        'newest',
        'mid',
        'm2',
        'm3',
      ]);
    });

    test('ties keep input order; missing recentAt gives empty lastActive', () {
      final Map<String, Object?> s = build(
        media: <WidgetMediaInput>[item('a'), item('b'), item('c')],
      );
      expect(shelfOf(s).map((Map<String, Object?> e) => e['id']), <String>[
        'a',
        'b',
        'c',
      ]);
      expect(shelfOf(s).first['lastActive'], '');
    });

    test('progress is clamped, NaN becomes 0, position hides at 0', () {
      final Map<String, Object?> s = build(
        media: <WidgetMediaInput>[
          item('hi', progress: 7, recentAt: 4),
          item('lo', progress: -1, recentAt: 3),
          item('nan', progress: double.nan, recentAt: 2),
          item('half', progress: 0.456, recentAt: 1),
        ],
      );
      final List<Map<String, Object?>> shelf = shelfOf(s);
      expect(shelf[0]['progress'], 1);
      expect(shelf[0]['position'], '100%');
      expect(shelf[1]['progress'], 0);
      expect(shelf[1]['position'], '');
      expect(shelf[2]['progress'], 0);
      expect(shelf[3]['position'], '46%');
    });

    test('a disabled module drops its items before continue / shelf', () {
      final List<WidgetMediaInput> media = <WidgetMediaInput>[
        item('manga', kind: WidgetMediaKind.manga, recentAt: 9),
        item('video', kind: WidgetMediaKind.video, recentAt: 8),
        item('book', recentAt: 1),
      ];
      final Map<String, Object?> s = build(
        media: media,
        modules: const WidgetModulesInput(manga: false, video: false),
      );
      expect(mapOf(s['continue'])['id'], 'book');
      expect(shelfOf(s), hasLength(1));
      expect(mapOf(s['modules'])['manga'], false);
      expect(
        build(
          media: media,
          modules: const WidgetModulesInput(books: false),
        )['continue'],
        isNotNull,
      );
    });

    test('items without an id are skipped; titles pass through untouched', () {
      final Map<String, Object?> s = build(
        media: <WidgetMediaInput>[
          item('', recentAt: 9),
          item('rtl', title: 'كتاب القراءة', subtitle: '著者', recentAt: 1),
        ],
      );
      expect(shelfOf(s), hasLength(1));
      expect(shelfOf(s).single['title'], 'كتاب القراءة');
      expect(shelfOf(s).single['subtitle'], '著者');
    });
  });

  group('immersion', () {
    test('categories keep a fixed order, links and per-category time', () {
      final Map<String, Object?> s = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            today: day(10, 20, 30, 40),
          },
        ),
      );
      final List<Map<String, Object?>> cats = listOf(
        mapOf(s['today'])['categories'],
      );
      expect(cats.map((Map<String, Object?> c) => c['id']), <String>[
        'reading',
        'listening',
        'watching',
        'games',
      ]);
      expect(cats.map((Map<String, Object?> c) => c['time']), <String>[
        '10m',
        '20m',
        '30m',
        '40m',
      ]);
      expect(cats.map((Map<String, Object?> c) => c['link']), <String>[
        'fushi://widget/tab/books',
        'fushi://widget/tab/music',
        'fushi://widget/tab/video',
        'fushi://widget/tab/games',
      ]);
      expect(mapOf(s['today'])['totalMs'], 100 * 60000);
      // 每个链接都能被 WidgetLink 解析回对应 tab。
      for (final Map<String, Object?> c in cats) {
        expect(WidgetLink.tryParse(c['link']! as String), isA<WidgetTabLink>());
      }
    });

    test(
      'mediaKind mapping: reading=book, listening=music, review ignored',
      () {
        expect(
          WidgetImmersionCategory.fromMediaKind('book'),
          WidgetImmersionCategory.reading,
        );
        expect(
          WidgetImmersionCategory.fromMediaKind('music'),
          WidgetImmersionCategory.listening,
        );
        expect(
          WidgetImmersionCategory.fromMediaKind('video'),
          WidgetImmersionCategory.watching,
        );
        expect(
          WidgetImmersionCategory.fromMediaKind('game'),
          WidgetImmersionCategory.games,
        );
        expect(WidgetImmersionCategory.fromMediaKind('review'), isNull);
        expect(WidgetImmersionCategory.fromMediaKind('???'), isNull);
      },
    );

    test('week / month arrays are oldest to today, with weekday labels', () {
      final Map<String, Object?> s = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            '2026-10-23': day(5),
            '2026-10-22': day(3, 0, 1),
            '2026-10-17': day(7),
            '2026-10-16': day(60), // 周窗口之外（上周窗口内），月内
            '2026-09-19': day(11), // 月窗口第一天
            '2026-09-18': day(99), // 月窗口之外
          },
        ),
      );
      final Map<String, Object?> w = mapOf(s['week']);
      expect(w['minutes'], <int>[7, 0, 0, 0, 0, 4, 5]);
      expect(w['days'], <String>[
        'wd:17',
        'wd:18',
        'wd:19',
        'wd:20',
        'wd:21',
        'wd:22',
        'wd:23',
      ]);
      expect(w['time'], '16m');
      final Map<String, Object?> m = mapOf(s['month']);
      final List<int> minutes = (m['minutes']! as List<Object?>).cast<int>();
      expect(minutes, hasLength(35));
      expect(minutes.first, 11);
      expect(minutes.last, 5);
      expect(minutes[34 - 7], 60);
      expect(m['time'], '${11 + 60 + 7 + 4 + 5}m');
      expect(m['firstWeekday'], 6, reason: '2026-09-19 is a Saturday');
      expect(m['weekStart'], DateTime.monday);
    });

    test('month / heatmap carry the week start setting for native grids', () {
      final Map<String, Object?> s = build(
        goals: gi(const <StudyGoal>[], calendar: _kSundayCal),
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            '2026-10-23': day(5),
          },
        ),
      );
      expect(mapOf(s['month'])['weekStart'], DateTime.sunday);
      expect(mapOf(s['heatmap'])['weekStart'], DateTime.sunday);
      // firstWeekday 仍是第一格的 ISO 星期，不随周起始日变。
      expect(mapOf(s['month'])['firstWeekday'], 6);
    });

    test('week-over-week: null without previous data, signed percent else', () {
      final Map<String, Object?> none = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{today: day(10)},
        ),
      );
      expect(mapOf(none['week'])['deltaPct'], isNull);
      expect(mapOf(none['week'])['prevTime'], '0m');

      final Map<String, Object?> up = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            today: day(118),
            '2026-10-16': day(50), // 上周窗口 = 10-10 .. 10-16
            '2026-10-10': day(50),
          },
        ),
      );
      expect(mapOf(up['week'])['deltaPct'], 18);
      expect(mapOf(up['week'])['prevTime'], '100m');

      final Map<String, Object?> down = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            today: day(50),
            '2026-10-12': day(100),
          },
        ),
      );
      expect(mapOf(down['week'])['deltaPct'], -50);
    });

    test('negative milliseconds never leak out', () {
      final Map<String, Object?> s = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            today: <WidgetImmersionCategory, int>{
              WidgetImmersionCategory.reading: -5000,
            },
          },
          charsByDay: const <String, int>{today: -3},
        ),
      );
      expect(mapOf(s['today'])['totalMs'], 0);
      expect(mapOf(s['today'])['chars'], '0 chars');
    });

    test('month rolls over a year boundary with key arithmetic', () {
      final Map<String, Object?> s = build(day: '2027-01-03');
      expect(mapOf(s['week'])['days'], <String>[
        'wd:28',
        'wd:29',
        'wd:30',
        'wd:31',
        'wd:01',
        'wd:02',
        'wd:03',
      ]);
    });
  });

  group('streaks', () {
    test('computeLongestStreak', () {
      expect(computeLongestStreak(<String>{}), 0);
      expect(computeLongestStreak(<String>{'2026-10-23'}), 1);
      expect(
        computeLongestStreak(<String>{
          '2026-10-01',
          '2026-10-02',
          '2026-10-04',
          '2026-10-05',
          '2026-10-06',
          '2026-10-08',
        }),
        3,
      );
      // 跨月 / 跨年连续。
      expect(
        computeLongestStreak(<String>{
          '2026-12-30',
          '2026-12-31',
          '2027-01-01',
          '2027-01-02',
        }),
        4,
      );
    });

    test('computeCurrentStreak: today optional, gap resets', () {
      expect(computeCurrentStreak(<String>{}, today), 0);
      expect(
        computeCurrentStreak(<String>{'2026-10-23', '2026-10-22'}, today),
        2,
      );
      // 今天还没学，从昨天起算。
      expect(
        computeCurrentStreak(<String>{'2026-10-22', '2026-10-21'}, today),
        2,
      );
      // 昨天也断了。
      expect(computeCurrentStreak(<String>{'2026-10-21'}, today), 0);
    });

    test('snapshot carries current, longest and the active week', () {
      final Map<String, Object?> s = build(
        immersion: const WidgetImmersionInput(
          activeDays: <String>{
            '2026-10-23',
            '2026-10-22',
            '2026-10-20',
            '2026-08-01',
            '2026-08-02',
            '2026-08-03',
            '2026-08-04',
          },
        ),
      );
      final Map<String, Object?> st = mapOf(s['streak']);
      expect(st['current'], 2);
      expect(st['longest'], 4);
      expect(st['week'], <bool>[false, false, false, true, false, true, true]);
      expect(mapOf(s['today'])['streak'], 2);
      expect(mapOf(s['month'])['activeDays'], 3);
    });
  });

  group('goals', () {
    test(
      'books completed uses full-year progress, profile counts and January rollover',
      () {
        LocaleSettings.setLocale(AppLocale.en);
        WidgetGoalsInput input(int count) => WidgetGoalsInput(
          calendar: _kCal,
          goals: <StudyGoal>[
            sg(
              StudyGoalId.booksCompleted,
              30,
              period: StudyGoalPeriod.yearly,
              language: 'ja',
            ),
          ],
          booksByDay: {
            'ja': {'2026-01-02': count},
          },
          compactOf: (StudyGoalProgress g) =>
              studyGoalCompactText(g, unitChoice: StudyGoalUnitChoice.auto),
        );
        final Map<String, Object?> s = build(
          day: '2026-12-31',
          nextDayAt: 2000,
          goals: input(7),
          multiProfile: true,
          activeProfileId: 1,
          otherProfiles: <WidgetProfileInput>[
            WidgetProfileInput(
              id: 2,
              name: 'Other',
              day: '2026-12-31',
              goals: input(2),
              srs: const WidgetSrsInput(provider: WidgetSrsProvider.anki),
            ),
          ],
        );
        final Map<String, Object?> g = listOf(s['goals']).single;
        expect(g['id'], 'booksCompleted');
        expect(g['caption'], 'Books completed · Year');
        expect(g['period'], 'yearly');
        expect(g['compact'], '7 / 30');
        expect(g['pct'], 23);
        expect(g['status'], contains('23 books left'));
        expect(g['splits'], false);
        expect(g['todayShare'], '');
        expect(g['paceText'], isNotEmpty);
        expect(
          listOf(mapOf(s['rollover'])['goals']).single['compact'],
          '0 / 30',
        );
        final Map<String, Object?> other = mapOf(
          listOf(s['profiles'])[1]['blocks'],
        );
        expect(listOf(other['goals']).single['compact'], '2 / 30');
      },
    );

    test(
      'one entry per record, in record order, with frac / done / format',
      () {
        final Map<String, Object?> s = build(
          immersion: WidgetImmersionInput(
            msByDay: <String, Map<WidgetImmersionCategory, int>>{
              today: day(30, 5, 25),
            },
            charsByDay: const <String, int>{today: 2000},
          ),
          goals: gi(
            <StudyGoal>[
              sg(StudyGoalId.total, 120),
              sg(StudyGoalId.reading, 30),
              sg(StudyGoalId.watching, 50),
              sg(StudyGoalId.mined, 4),
              sg(StudyGoalId.chars, 1000),
            ],
            minedByDay: const <String, int>{today: 1},
          ),
        );
        final List<Map<String, Object?>> goals = listOf(s['goals']);
        expect(goals.map((Map<String, Object?> g) => g['id']), <String>[
          'total',
          'reading',
          'watching',
          'mined',
          'chars',
        ]);
        final Map<String, Object?> total = goals[0];
        expect(total['label'], 'G:total');
        expect(total['value'], '60m');
        expect(total['target'], '120m');
        expect(total['frac'], 0.5);
        expect(total['done'], false);
        expect(goals[1]['done'], true, reason: '30 of 30 minutes');
        expect(goals[1]['frac'], 1);
        expect(goals[2]['frac'], 0.5);
        expect(goals[3]['value'], '#1');
        expect(goals[3]['target'], '#4');
        expect(goals[3]['frac'], 0.25);
        expect(goals[4]['frac'], 1, reason: 'clamped');
        expect(goals[4]['value'], '2000 chars');
      },
    );

    test('several records of the same metric each get their own entry', () {
      final Map<String, Object?> s = build(
        immersion: const WidgetImmersionInput(
          charsByDay: <String, int>{today: 3000},
        ),
        goals: gi(
          <StudyGoal>[
            sg(StudyGoalId.chars, 6000, id: 'a'),
            sg(StudyGoalId.chars, 1000, id: 'b', language: 'ja'),
          ],
          languageImmersion: const <String, WidgetImmersionInput>{
            'ja': WidgetImmersionInput(charsByDay: <String, int>{today: 800}),
          },
        ),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals.map((Map<String, Object?> g) => g['label']), <String>[
        'G:chars',
        'G:chars@ja',
      ]);
      expect(goals[0]['value'], '3000 chars');
      expect(goals[1]['value'], '800 chars');
      expect(goals[1]['frac'], 0.8);
    });

    test('v2 fields: period, state, floored pct; compact falls back to the '
        'snapshot formatters without compactOf', () {
      final Map<String, Object?> s = build(
        immersion: const WidgetImmersionInput(
          charsByDay: <String, int>{today: 998},
        ),
        goals: gi(
          <StudyGoal>[
            sg(StudyGoalId.chars, 1000),
            sg(StudyGoalId.mined, 4, period: StudyGoalPeriod.weekly),
            sg(StudyGoalId.reading, 30, days: <int>{DateTime.monday}),
          ],
          minedByDay: const <String, int>{today: 6},
        ),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals[0]['period'], 'daily');
      expect(goals[0]['state'], 'inProgress');
      expect(goals[0]['pct'], 99, reason: '99.8% must not read 100%');
      expect(goals[0]['done'], false);
      expect(goals[0]['compact'], '998 chars / 1000 chars');
      expect(goals[0]['caption'], '');
      expect(goals[1]['period'], 'weekly');
      expect(goals[1]['state'], 'exceeded');
      expect(goals[1]['pct'], 100);
      expect(goals[1]['compact'], '#6 / #4');
      // 2026-10-23 是周五，只在周一生效 → 休息日，没开始。
      expect(goals[2]['state'], 'restDay');
      expect(goals[2]['pct'], 0);
    });

    test('compactOf (study_goals.dart) fills the separate text fields', () {
      LocaleSettings.setLocale(AppLocale.en);
      final Map<String, Object?> s = build(
        immersion: const WidgetImmersionInput(
          charsByDay: <String, int>{today: 14800},
        ),
        goals: WidgetGoalsInput(
          goals: <StudyGoal>[
            sg(StudyGoalId.chars, 5000, language: 'ja'),
            sg(StudyGoalId.chars, 4000, period: StudyGoalPeriod.monthly),
          ],
          languageImmersion: const <String, WidgetImmersionInput>{
            'ja': WidgetImmersionInput(charsByDay: <String, int>{today: 14800}),
          },
          compactOf: (StudyGoalProgress g) => studyGoalCompactText(
            g,
            unitChoice: StudyGoalUnitChoice.auto,
            languageTag: 'en',
          ),
          calendar: _kCal,
        ),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals[0]['language'], '日本語');
      expect(goals[0]['metric'], 'Characters');
      expect(goals[0]['caption'], 'Characters');
      expect(goals[0]['compact'], '14.8K / 5K');
      expect(goals[0]['valueShort'], '14.8K');
      expect(goals[0]['targetShort'], '5K');
      expect(goals[0]['status'], '+9.8K');
      expect(goals[0]['state'], 'exceeded');
      expect(goals[1]['language'], 'All languages');
      expect(goals[1]['periodLabel'], 'Month');
      expect(goals[1]['caption'], 'Characters · Month');
      expect(goals[1]['compact'], '14.8K / 4K');
    });

    test('widget entries = computeStudyGoals (same numbers as home): mixed '
        'periods, same metric twice, all-language aggregation', () {
      final WidgetImmersionInput immersion = WidgetImmersionInput(
        msByDay: <String, Map<WidgetImmersionCategory, int>>{
          '2026-10-19': day(20),
          today: day(10, 15),
        },
        charsByDay: const <String, int>{'2026-10-01': 700, today: 300},
      );
      final WidgetGoalsInput input = gi(
        <StudyGoal>[
          sg(StudyGoalId.total, 20, id: 'a'),
          sg(StudyGoalId.total, 60, id: 'b', period: StudyGoalPeriod.weekly),
          sg(StudyGoalId.chars, 900, id: 'c', period: StudyGoalPeriod.monthly),
          sg(StudyGoalId.chars, 200, id: 'd', language: 'zh'),
          sg(StudyGoalId.reading, 5, id: 'e', language: 'xx-unknown'),
        ],
        languageImmersion: const <String, WidgetImmersionInput>{
          'zh': WidgetImmersionInput(charsByDay: <String, int>{today: 250}),
        },
      );
      final List<Map<String, Object?>> goals = listOf(
        build(immersion: immersion, goals: input)['goals'],
      );
      final List<StudyGoalProgress> app = computeStudyGoals(
        goals: input,
        immersion: immersion,
        day: today,
        reviewsByDay: null,
      );
      expect(goals.length, app.length);
      for (int i = 0; i < app.length; i++) {
        expect(goals[i]['frac'], app[i].fraction, reason: 'entry $i');
        expect(goals[i]['state'], app[i].state.wire, reason: 'entry $i');
        expect(goals[i]['pct'], app[i].percent, reason: 'entry $i');
      }
      // 全部语言：今日 25 分 ≥ 20；本周（周一起）45 分 < 60；本月字数 1000 ≥ 900。
      expect(
        <Object?>[for (final Map<String, Object?> g in goals) g['state']],
        <String>[
          'exceeded',
          'inProgress',
          'exceeded',
          'exceeded',
          'notStarted',
        ],
      );
    });

    test('DST transition and month boundary: windows are calendar keys', () {
      // 2026-11-01（周日）美国夏令时结束；窗口只按统计日 key 算，与宿主时区无关。
      const String monday = '2026-11-02';
      final Map<String, Object?> s = build(
        day: monday,
        immersion: const WidgetImmersionInput(
          charsByDay: <String, int>{
            '2026-10-31': 5000,
            '2026-11-01': 100,
            monday: 200,
          },
        ),
        goals: gi(<StudyGoal>[
          sg(StudyGoalId.chars, 1000, id: 'w', period: StudyGoalPeriod.weekly),
          sg(StudyGoalId.chars, 1000, id: 'm', period: StudyGoalPeriod.monthly),
        ], calendar: _kSundayCal),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals[0]['value'], '300 chars', reason: 'Sun 11-01 + Mon 11-02');
      expect(goals[1]['value'], '300 chars', reason: 'October not counted');
    });

    group('studyGoalDailySeries / studyGoalDailyShare (home Today bars)', () {
      // 2026-11-18（周三）起 3 天。
      const List<String> keys = <String>[
        '2026-11-16',
        '2026-11-17',
        '2026-11-18',
      ];
      final WidgetImmersionInput all = WidgetImmersionInput(
        msByDay: <String, Map<WidgetImmersionCategory, int>>{
          '2026-11-16': day(10, 0, 20),
          '2026-11-18': day(5, 0, 40),
        },
        charsByDay: const <String, int>{'2026-11-16': 900, '2026-11-17': 300},
      );

      test('per-day amount of the goal metric, even for a weekly goal', () {
        final StudyGoal watching = sg(
          StudyGoalId.watching,
          600,
          period: StudyGoalPeriod.weekly,
        );
        expect(
          studyGoalDailySeries(
            goal: watching,
            goals: gi(<StudyGoal>[watching]),
            immersion: all,
            dayKeys: keys,
            reviewsByDay: null,
          ),
          <int>[20 * 60000, 0, 40 * 60000],
        );
      });

      test(
        'language goals use that language only; counts for mined / reviews',
        () {
          final StudyGoal zh = sg(StudyGoalId.chars, 4000, language: 'zh');
          final StudyGoal mined = sg(StudyGoalId.mined, 5);
          final StudyGoal reviews = sg(StudyGoalId.reviews, 100);
          final WidgetGoalsInput input = gi(
            <StudyGoal>[zh, mined, reviews],
            languageImmersion: const <String, WidgetImmersionInput>{
              'zh': WidgetImmersionInput(
                charsByDay: <String, int>{'2026-11-17': 120},
              ),
            },
            minedByDay: const <String, int>{'2026-11-18': 3},
          );
          List<int> series(StudyGoal g, [Map<String, int>? reviewsByDay]) =>
              studyGoalDailySeries(
                goal: g,
                goals: input,
                immersion: all,
                dayKeys: keys,
                reviewsByDay: reviewsByDay,
              );
          expect(series(zh), <int>[0, 120, 0]);
          expect(series(mined), <int>[0, 0, 3]);
          expect(series(reviews), <int>[0, 0, 0]);
          expect(series(reviews, const <String, int>{'2026-11-16': 50}), <int>[
            50,
            0,
            0,
          ]);
        },
      );

      test(
        'daily share: daily = target, weekly / 7, monthly / days in month',
        () {
          expect(
            studyGoalDailyShare(sg(StudyGoalId.chars, 7000), '2026-11-18'),
            7000,
          );
          expect(
            studyGoalDailyShare(
              sg(StudyGoalId.total, 70, period: StudyGoalPeriod.weekly),
              '2026-11-18',
            ),
            10 * 60000,
          );
          expect(
            studyGoalDailyShare(
              sg(StudyGoalId.chars, 3000, period: StudyGoalPeriod.monthly),
              '2026-11-18',
            ),
            100,
            reason: 'November has 30 days',
          );
        },
      );
    });

    group('today rings (Android Today widget) come from the records', () {
      test('time ring = daily all-languages total record', () {
        final Map<String, Object?> s = build(
          immersion: WidgetImmersionInput(
            msByDay: <String, Map<WidgetImmersionCategory, int>>{
              today: day(30, 0, 30),
            },
          ),
          goals: gi(<StudyGoal>[
            // 语言限定 / 非每日的时长目标都不驱动「今日」环。
            sg(StudyGoalId.total, 10, id: 'ja', language: 'ja'),
            sg(StudyGoalId.total, 600, id: 'w', period: StudyGoalPeriod.weekly),
            sg(StudyGoalId.total, 120, id: 'day'),
          ]),
        );
        final Map<String, Object?> t = mapOf(s['today']);
        expect(t['goalMs'], 120 * 60000);
        expect(t['goalTime'], '120m');
        expect(t['goalFrac'], 0.5);
        expect(mapOf(s['week'])['goalDays'], 0);
      });

      test('no daily all-languages total record: no time ring', () {
        final Map<String, Object?> t = mapOf(
          build(
            immersion: WidgetImmersionInput(
              msByDay: <String, Map<WidgetImmersionCategory, int>>{
                today: day(30),
              },
            ),
            goals: gi(<StudyGoal>[
              sg(StudyGoalId.total, 30, language: 'ja'),
              sg(StudyGoalId.reading, 30),
            ]),
          )['today'],
        );
        expect(t['goalMs'], 0);
        expect(t['goalTime'], '');
        expect(t['goalFrac'], 0);
      });

      test('chars ring prefers the daily all-languages chars record', () {
        final Map<String, Object?> s = build(
          immersion: const WidgetImmersionInput(
            charsByDay: <String, int>{today: 2000},
          ),
          goals: gi(
            <StudyGoal>[
              sg(StudyGoalId.chars, 1000, id: 'ja', language: 'ja'),
              sg(
                StudyGoalId.chars,
                2000,
                id: 'w',
                period: StudyGoalPeriod.weekly,
              ),
              sg(StudyGoalId.chars, 8000, id: 'all'),
            ],
            languageImmersion: const <String, WidgetImmersionInput>{
              'ja': WidgetImmersionInput(
                charsByDay: <String, int>{today: 1000},
              ),
            },
          ),
        );
        expect(mapOf(s['today'])['goal'], 0.25);
      });

      test('falls back to the first daily chars record of any language', () {
        final Map<String, Object?> s = build(
          immersion: const WidgetImmersionInput(
            charsByDay: <String, int>{today: 5000},
          ),
          goals: gi(
            <StudyGoal>[
              sg(
                StudyGoalId.chars,
                100,
                id: 'm',
                period: StudyGoalPeriod.monthly,
              ),
              sg(StudyGoalId.chars, 4000, id: 'ja', language: 'ja'),
              sg(StudyGoalId.chars, 100, id: 'zh', language: 'zh'),
            ],
            languageImmersion: const <String, WidgetImmersionInput>{
              'ja': WidgetImmersionInput(
                charsByDay: <String, int>{today: 1000},
              ),
            },
          ),
        );
        expect(mapOf(s['today'])['goal'], 0.25);
      });

      test('only weekly / monthly chars records: no chars ring', () {
        final Map<String, Object?> s = build(
          immersion: const WidgetImmersionInput(
            charsByDay: <String, int>{today: 5000},
          ),
          goals: gi(<StudyGoal>[
            sg(StudyGoalId.chars, 6000, period: StudyGoalPeriod.weekly),
          ]),
        );
        expect(mapOf(s['today'])['goal'], 0);
        // 「今日字数」本身不受目标影响。
        expect(mapOf(s['today'])['chars'], '5000 chars');
      });
    });

    test('word unit: words formatter and language-filtered numerator', () {
      // 英语目标按词；分子取该语言过滤后的沉浸量，今日字数仍是全部。
      final Map<String, Object?> s = build(
        immersion: const WidgetImmersionInput(
          charsByDay: <String, int>{today: 5000},
        ),
        goals: gi(
          <StudyGoal>[sg(StudyGoalId.chars, 2000, language: 'en')],
          languageImmersion: const <String, WidgetImmersionInput>{
            'en': WidgetImmersionInput(charsByDay: <String, int>{today: 500}),
          },
          formatWords: (int n) => '$n words',
        ),
      );
      final Map<String, Object?> g = listOf(s['goals']).single;
      expect(g['label'], 'G:chars@en');
      expect(g['value'], '500 words');
      expect(g['target'], '2000 words');
      expect(g['frac'], 0.25);
      expect(mapOf(s['today'])['chars'], '5000 chars');
    });

    test('language with no counted content: numerator 0', () {
      final Map<String, Object?> s = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{today: day(60)},
          charsByDay: const <String, int>{today: 5000},
        ),
        goals: gi(<StudyGoal>[
          sg(StudyGoalId.chars, 1000, language: 'ko'),
          sg(StudyGoalId.reading, 30, language: 'ko'),
        ]),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals[0]['value'], '0 chars');
      expect(goals[1]['value'], '0m');
      expect(goals.every((Map<String, Object?> g) => g['frac'] == 0), isTrue);
    });

    test('weekly chars goal: numerator = natural week since Monday', () {
      // today = 2026-10-23（周五）→ 本周一 = 2026-10-19。上周日 10-18 不计入。
      final Map<String, Object?> s = build(
        immersion: const WidgetImmersionInput(
          charsByDay: <String, int>{
            '2026-10-18': 9000,
            '2026-10-19': 1000,
            '2026-10-21': 2000,
            today: 3000,
          },
        ),
        goals: gi(<StudyGoal>[
          sg(StudyGoalId.chars, 12000, period: StudyGoalPeriod.weekly),
        ]),
      );
      final Map<String, Object?> g = listOf(s['goals']).single;
      expect(g['id'], 'chars');
      expect(g['label'], 'G:chars_weekly');
      expect(g['value'], '6000 chars');
      expect(g['target'], '12000 chars');
      expect(g['frac'], 0.5);
      expect(g['done'], false);
    });

    test('monthly time goal: numerator = calendar month since the 1st', () {
      final Map<String, Object?> s = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            '2026-09-30': day(600),
            '2026-10-01': day(30),
            '2026-10-15': day(20, 10),
            today: day(0, 0, 60),
          },
        ),
        goals: gi(<StudyGoal>[
          sg(StudyGoalId.total, 240, period: StudyGoalPeriod.monthly),
          sg(
            StudyGoalId.watching,
            120,
            id: 'w',
            period: StudyGoalPeriod.monthly,
          ),
        ]),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals[0]['label'], 'G:total_monthly');
      expect(goals[0]['value'], '120m');
      expect(goals[0]['frac'], 0.5);
      expect(goals[1]['value'], '60m');
    });

    test('weekly reviews / mined goals sum the week', () {
      // 复习月表右对齐到今天：10-18(日)=1, 10-19=2, 10-20=3, 10-21=4, 10-22=5,
      // 今天以 reviewedToday 为准 = 40 → 本周 2+3+4+5+40 = 54。
      final Map<String, Object?> s = build(
        goals: gi(
          <StudyGoal>[
            sg(StudyGoalId.reviews, 100, period: StudyGoalPeriod.weekly),
            sg(StudyGoalId.mined, 20, period: StudyGoalPeriod.weekly),
          ],
          minedByDay: const <String, int>{
            '2026-10-18': 50,
            '2026-10-19': 3,
            today: 2,
          },
        ),
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.fushi,
          reviewedToday: 40,
          reviewsByDay: <int>[1, 2, 3, 4, 5, 6],
        ),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals[0]['value'], '#54');
      expect(goals[1]['value'], '#5');
      expect(goals[1]['frac'], 0.25);
    });

    test('rest day: label marks it, progress still shown', () {
      // 2026-10-23 是周五（5）：只在周一到周四生效的目标今天是休息日。
      final Map<String, Object?> s = build(
        immersion: const WidgetImmersionInput(
          charsByDay: <String, int>{today: 500},
        ),
        goals: gi(<StudyGoal>[
          sg(StudyGoalId.chars, 1000, days: const <int>{1, 2, 3, 4}),
          sg(StudyGoalId.mined, 5, id: 'm', days: const <int>{5}),
        ]),
      );
      final List<Map<String, Object?>> goals = listOf(s['goals']);
      expect(goals[0]['label'], 'G:chars (rest)');
      expect(goals[0]['frac'], 0.5);
      expect(goals[1]['label'], 'G:mined');
    });

    test('no goals set: empty list', () {
      expect(build(goals: gi(const <StudyGoal>[]))['goals'], isEmpty);
    });

    test('week goalDays counts days meeting the time goal', () {
      final Map<String, Object?> s = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            '2026-10-23': day(30),
            '2026-10-22': day(20, 10),
            '2026-10-21': day(29),
            '2026-10-20': day(0, 0, 45),
          },
        ),
        goals: gi(<StudyGoal>[sg(StudyGoalId.total, 30)]),
      );
      expect(mapOf(s['week'])['goalDays'], 3);
    });

    test('reviews goal only exists for Fushi SRS', () {
      final WidgetGoalsInput goals = gi(<StudyGoal>[
        sg(StudyGoalId.reviews, 100),
      ]);
      final Map<String, Object?> fushi = build(
        goals: goals,
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.fushi,
          reviewedToday: 40,
        ),
      );
      expect(listOf(fushi['goals']).single, containsPair('value', '#40'));
      expect(
        build(
          goals: goals,
          srs: const WidgetSrsInput(
            provider: WidgetSrsProvider.anki,
            reviewedToday: 40,
          ),
        )['goals'],
        isEmpty,
      );
    });
  });

  group('srs provider isolation', () {
    const WidgetSrsInput loaded = WidgetSrsInput(
      provider: WidgetSrsProvider.fushi,
      label: 'Fushi SRS',
      newCount: 20,
      learnCount: 18,
      reviewCount: 90,
      reviewedToday: 52,
      dueTomorrow: 75,
      streakCurrent: 5,
      streakLongest: 41,
      reviewsByDay: <int>[1, 2, 3],
    );

    test('fushi carries all counts, streaks and review series', () {
      final Map<String, Object?> s = build(srs: loaded);
      final Map<String, Object?> srs = mapOf(s['srs']);
      expect(srs['provider'], 'fushi');
      expect(srs['label'], 'Fushi SRS');
      expect(srs['enabled'], true);
      expect(srs['due'], 128);
      expect(srs['new'], 20);
      expect(srs['learn'], 18);
      expect(srs['review'], 90);
      expect(srs['reviewedToday'], 52);
      expect(srs['dueTomorrow'], 75);
      expect(srs.containsKey('ankiPackage'), isFalse);
      expect(mapOf(s['streak'])['srsCurrent'], 5);
      expect(mapOf(s['streak'])['srsLongest'], 41);
      final List<int> series = (mapOf(s['month'])['reviews']! as List<Object?>)
          .cast<int>();
      expect(series, hasLength(35));
      expect(series.sublist(32), <int>[1, 2, 3]);
      expect(mapOf(s['week'])['reviews'], 6);
    });

    test('anki never carries Fushi counts, even if given', () {
      for (final WidgetSrsProvider p in <WidgetSrsProvider>[
        WidgetSrsProvider.anki,
      ]) {
        final Map<String, Object?> s = build(
          srs: WidgetSrsInput(
            provider: p,
            label: p == WidgetSrsProvider.anki ? 'AnkiDroid' : '',
            newCount: 20,
            learnCount: 18,
            reviewCount: 90,
            reviewedToday: 52,
            dueTomorrow: 75,
            streakCurrent: 5,
            streakLongest: 41,
            reviewsByDay: const <int>[1, 2, 3],
          ),
        );
        final Map<String, Object?> srs = mapOf(s['srs']);
        expect(srs['provider'], p.wire);
        expect(srs['enabled'], false);
        expect(srs['due'], 0);
        for (final String key in <String>[
          'new',
          'learn',
          'review',
          'reviewedToday',
          'dueTomorrow',
        ]) {
          expect(srs.containsKey(key), isFalse, reason: '$p leaked $key');
        }
        expect(srs.containsKey('ankiPackage'), p == WidgetSrsProvider.anki);
        expect(mapOf(s['streak'])['srsCurrent'], isNull);
        expect(mapOf(s['streak'])['srsLongest'], isNull);
        expect(mapOf(s['month'])['reviews'], isNull);
        expect(mapOf(s['week'])['reviews'], isNull);
      }
    });

    test(
      'anki leaves the package empty so native follows the Anki-app choice',
      () {
        final Map<String, Object?> s = build(
          srs: const WidgetSrsInput(provider: WidgetSrsProvider.anki),
        );
        expect(mapOf(s['srs'])['ankiPackage'], '');
      },
    );

    test('negative counts are clamped to zero', () {
      final Map<String, Object?> s = build(
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.fushi,
          newCount: -1,
          learnCount: -2,
          reviewCount: 4,
          reviewsByDay: <int>[-5],
        ),
      );
      expect(mapOf(s['srs'])['due'], 4);
      expect(mapOf(s['srs'])['new'], 0);
      expect(mapOf(s['week'])['reviews'], 0);
    });
  });

  group('vocab', () {
    WidgetVocabInput word(
      String term,
      int at, {
      String origin = 'mined',
      String reading = '',
      String definition = '',
    }) => WidgetVocabInput(
      term: term,
      reading: reading,
      definition: definition,
      createdAt: at,
      origin: origin,
      source: ' Book ',
      sentence: '<b>Sentence</b>',
    );

    test('merged newest first, capped at 12, stable on ties', () {
      final List<WidgetVocabInput> input = <WidgetVocabInput>[
        for (int i = 0; i < 10; i++) word('m$i', i * 10),
        for (int i = 0; i < 10; i++)
          word('f$i', i * 10 + 5, origin: 'favorite'),
        word('tie-a', 1000),
        word('tie-b', 1000),
      ];
      final List<Map<String, Object?>> out = listOf(
        build(vocab: input)['vocab'],
      );
      expect(out, hasLength(kWidgetVocabLimit));
      expect(out.first['term'], 'tie-a');
      expect(out[1]['term'], 'tie-b');
      expect(out[2]['term'], 'f9');
      expect(out[2]['origin'], 'favorite');
      expect(out[3]['term'], 'm9');
      expect(out[3]['origin'], 'mined');
      expect(out.last['term'], 'm5');
    });

    test('fields are trimmed, markup stripped, text passes through', () {
      final List<Map<String, Object?>> out = listOf(
        build(
          vocab: <WidgetVocabInput>[
            word(
              '  食べる ',
              1,
              reading: ' たべる ',
              definition:
                  '<ol><li>to eat</li><li>to live&nbsp;on</li></ol>'
                  '<style>.x{color:red}</style>&amp; كلمة',
            ),
          ],
        )['vocab'],
      );
      expect(out.single, <String, Object?>{
        'term': '食べる',
        'reading': 'たべる',
        'definition': 'to eat to live on & كلمة',
        'sentence': 'Sentence',
        'source': 'Book',
        'origin': 'mined',
      });
    });

    test('content does not depend on privacy flags (native hides it)', () {
      final List<WidgetVocabInput> input = <WidgetVocabInput>[
        word('a', 1, definition: 'def'),
      ];
      final Map<String, Object?> shown = build(vocab: input);
      final Map<String, Object?> hidden = build(
        vocab: input,
        hideTitles: true,
        hideDefinitions: true,
        hideProfile: true,
      );
      expect(shown['vocab'], hidden['vocab']);
      expect(mapOf(hidden['privacy']), <String, bool>{
        'hideTitles': true,
        'hideDefinitions': true,
        'hideProfile': true,
      });
    });

    test(
      'same word mined and favorited shows once (the newest); empty terms drop',
      () {
        final List<Map<String, Object?>> out = listOf(
          build(
            vocab: <WidgetVocabInput>[
              word('犬', 5, reading: 'いぬ'),
              word('犬', 9, reading: 'いぬ', origin: 'favorite'),
              word('犬', 7, reading: 'けん'),
              word('   ', 99),
            ],
          )['vocab'],
        );
        expect(out.map((Map<String, Object?> e) => e['origin']), <String>[
          'favorite',
          'mined',
        ]);
        expect(out.map((Map<String, Object?> e) => e['reading']), <String>[
          'いぬ',
          'けん',
        ]);
      },
    );

    test('widgetPlainText truncates by code points with an ellipsis', () {
      expect(widgetPlainText(''), '');
      final String long = '😀' * 300;
      final String cut = widgetPlainText(long);
      expect(cut.runes.length, kWidgetDefinitionMaxChars + 1);
      expect(cut.endsWith('…'), isTrue);
      expect(widgetPlainText('a  b\n c'), 'a b c');
    });
  });

  group('privacy / profile / stale data', () {
    test('privacy and profile come straight from the inputs', () {
      final Map<String, Object?> s = build(
        hideProfile: true,
        profileName: 'Étudiant',
        multiProfile: true,
      );
      expect(mapOf(s['profile']), <String, Object?>{
        'id': null,
        'name': 'Étudiant',
        'multi': true,
      });
      expect(mapOf(s['privacy'])['hideProfile'], true);
    });

    group('per-profile blocks', () {
      const WidgetSrsInput fushiSrs = WidgetSrsInput(
        provider: WidgetSrsProvider.fushi,
        label: 'Fushi SRS',
        newCount: 3,
        reviewCount: 4,
        reviewedToday: 2,
        streakCurrent: 6,
      );
      const WidgetSrsInput ankiSrs = WidgetSrsInput(
        provider: WidgetSrsProvider.anki,
        label: 'AnkiDroid',
      );
      final WidgetImmersionInput immersion = WidgetImmersionInput(
        msByDay: <String, Map<WidgetImmersionCategory, int>>{
          today: day(30, 0, 30),
        },
      );

      Map<String, Object?> multi({int? nextDayAt}) => build(
        immersion: immersion,
        goals: gi(<StudyGoal>[sg(StudyGoalId.total, 120)]),
        srs: fushiSrs,
        profileName: 'Japanese',
        multiProfile: true,
        activeProfileId: 1,
        nextDayAt: nextDayAt,
        otherProfiles: <WidgetProfileInput>[
          WidgetProfileInput(
            id: 2,
            name: 'Chinese',
            day: today,
            nextDayAt: nextDayAt,
            goals: gi(<StudyGoal>[sg(StudyGoalId.reading, 15)]),
            srs: ankiSrs,
          ),
          WidgetProfileInput(
            id: 3,
            name: 'No goals',
            day: today,
            nextDayAt: nextDayAt,
            goals: gi(const <StudyGoal>[]),
            srs: fushiSrs,
          ),
        ],
      );

      test('lists every profile, active first and without blocks', () {
        final List<Map<String, Object?>> profiles = listOf(multi()['profiles']);
        expect(
          profiles.map((Map<String, Object?> p) => (p['id'], p['name'])),
          <(Object?, Object?)>[
            (1, 'Japanese'),
            (2, 'Chinese'),
            (3, 'No goals'),
          ],
        );
        expect(profiles.first.containsKey('blocks'), isFalse);
        expect(mapOf(multi()['profile'])['id'], 1);
      });

      test('blocks of another profile use its goals and SRS target', () {
        final Map<String, Object?> s = multi();
        final Map<String, Object?> chinese = mapOf(
          listOf(s['profiles'])[1]['blocks'],
        );
        expect(
          listOf(chinese['goals']).map((Map<String, Object?> g) => g['id']),
          <String>['reading'],
        );
        expect(mapOf(chinese['srs'])['provider'], 'anki');
        expect(mapOf(chinese['srs']).containsKey('new'), isFalse);
        expect(mapOf(chinese['streak'])['srsCurrent'], isNull);
        // The top level stays the active profile's.
        expect(
          listOf(s['goals']).map((Map<String, Object?> g) => g['id']),
          <String>['total'],
        );
        expect(mapOf(s['srs'])['provider'], 'fushi');
        expect(mapOf(s['streak'])['srsCurrent'], 6);
      });

      test('blocks hold exactly the profile-scoped keys', () {
        final Map<String, Object?> blocks = mapOf(
          listOf(multi(nextDayAt: 5000)['profiles'])[2]['blocks'],
        );
        expect(blocks.keys.toSet(), <String>{
          'today',
          'goals',
          'week',
          'month',
          'streak',
          'heatmap',
          'srs',
          'rollover',
        });
        expect(listOf(blocks['goals']), isEmpty);
        expect(mapOf(blocks['rollover'])['day'], '2026-10-24');
      });

      test('a profile with the same inputs gets the same blocks as the '
          'top level', () {
        final Map<String, Object?> s = build(
          immersion: immersion,
          goals: gi(<StudyGoal>[sg(StudyGoalId.total, 120)]),
          srs: fushiSrs,
          multiProfile: true,
          activeProfileId: 1,
          nextDayAt: 5000,
          otherProfiles: <WidgetProfileInput>[
            WidgetProfileInput(
              id: 2,
              name: 'Twin',
              day: today,
              nextDayAt: 5000,
              goals: gi(<StudyGoal>[sg(StudyGoalId.total, 120)]),
              srs: fushiSrs,
            ),
          ],
        );
        final Map<String, Object?> blocks = mapOf(
          listOf(s['profiles'])[1]['blocks'],
        );
        for (final String key in blocks.keys) {
          expect(blocks[key], s[key], reason: key);
        }
      });

      // 拍板 design-widget-profile-stat-window：钉在非激活配置上的小组件按那份配置自己的
      // 周起始日 / 日界算（此前周起始日读进程级镜像、今天与换日时刻借用激活配置的）。
      test('another profile computes with its own calendar: week start, '
          'today and rollover', () {
        const StatCalendar nightOwl = StatCalendar(
          dayResetHour: 4,
          weekStartDay: DateTime.sunday,
        );
        // 激活配置的今天是 10-23；夜猫子配置日界 4 点，此刻（10-23 凌晨）它还在 10-22。
        const String owlDay = '2026-10-22';
        final Map<String, Object?> s = build(
          immersion: immersion,
          goals: gi(<StudyGoal>[
            sg(StudyGoalId.total, 600, id: 'w', period: StudyGoalPeriod.weekly),
          ]),
          srs: fushiSrs,
          multiProfile: true,
          activeProfileId: 1,
          nextDayAt: 5000,
          otherProfiles: <WidgetProfileInput>[
            WidgetProfileInput(
              id: 2,
              name: 'Night owl',
              day: owlDay,
              nextDayAt: 7000,
              goals: gi(<StudyGoal>[
                sg(
                  StudyGoalId.total,
                  600,
                  id: 'w',
                  period: StudyGoalPeriod.weekly,
                ),
              ], calendar: nightOwl),
              srs: fushiSrs,
            ),
          ],
        );
        final Map<String, Object?> owl = mapOf(
          listOf(s['profiles'])[1]['blocks'],
        );
        expect(mapOf(s['month'])['weekStart'], DateTime.monday);
        expect(mapOf(s['heatmap'])['weekStart'], DateTime.monday);
        expect(mapOf(owl['month'])['weekStart'], DateTime.sunday);
        expect(mapOf(owl['heatmap'])['weekStart'], DateTime.sunday);
        expect(mapOf(s['rollover'])['at'], 5000);
        expect(mapOf(s['rollover'])['day'], '2026-10-24');
        expect(mapOf(owl['rollover'])['at'], 7000);
        expect(mapOf(owl['rollover'])['day'], '2026-10-23');
        expect(owl['today'], isNot(equals(s['today'])));
      });

      test('single profile: no profile list', () {
        expect(build(activeProfileId: 1)['profiles'], isEmpty);
        expect(
          build(
            activeProfileId: 1,
            otherProfiles: <WidgetProfileInput>[
              WidgetProfileInput(
                id: 2,
                name: 'x',
                day: today,
                goals: gi(const <StudyGoal>[]),
                srs: ankiSrs,
              ),
            ],
          )['profiles'],
          isEmpty,
          reason: 'multiProfile false wins',
        );
      });
    });

    test('generatedAt is passed through for the stale-age display', () {
      expect(build(generatedAt: 123456)['generatedAt'], 123456);
    });
  });

  group('nowPlaying', () {
    WidgetNowPlayingInput song({
      int position = 30000,
      int duration = 200000,
      bool playing = true,
      WidgetNowPlayingKind kind = WidgetNowPlayingKind.music,
      String title = ' Song ',
      String cover = '/cache/c.jpg',
    }) => WidgetNowPlayingInput(
      kind: kind,
      title: title,
      subtitle: ' Artist ',
      coverPath: cover,
      positionMs: position,
      durationMs: duration,
      playing: playing,
      updatedAt: 5000,
      link: kWidgetMusicPlayerLink,
      canSkipTrack: true,
    );

    test('is null when nothing was played', () {
      final Map<String, Object?> s = build();
      expect(s.containsKey('nowPlaying'), isTrue);
      expect(s['nowPlaying'], isNull);
    });

    test('has the documented shape', () {
      final Map<String, Object?> np = mapOf(
        build(nowPlaying: song())['nowPlaying'],
      );
      expect(np, <String, Object?>{
        'kind': 'music',
        'title': 'Song',
        'subtitle': 'Artist',
        'cover': '/cache/c.jpg',
        'positionMs': 30000,
        'durationMs': 200000,
        'playing': true,
        'updatedAt': 5000,
        'link': kWidgetMusicPlayerLink,
        'canSkipTrack': true,
        'skipSeconds': 0,
      });
    });

    test('audiobook carries kind and skip interval', () {
      final Map<String, Object?> np = mapOf(
        build(
          nowPlaying: WidgetNowPlayingInput(
            kind: WidgetNowPlayingKind.audiobook,
            title: 'Book',
            link: const WidgetContinueLink(
              kind: WidgetMediaKind.book,
              id: 'b1',
            ).toUri(),
            updatedAt: 1,
            canSkipTrack: true,
            skipSeconds: 30,
          ),
        )['nowPlaying'],
      );
      expect(np['kind'], 'audiobook');
      expect(np['skipSeconds'], 30);
      expect(
        WidgetLink.tryParse(np['link']! as String),
        const WidgetContinueLink(kind: WidgetMediaKind.book, id: 'b1'),
      );
    });

    test('position is clamped to 0..duration, negatives become 0', () {
      expect(
        mapOf(
          build(nowPlaying: song(position: 999999))['nowPlaying'],
        )['positionMs'],
        200000,
      );
      final Map<String, Object?> neg = mapOf(
        build(nowPlaying: song(position: -5, duration: -1))['nowPlaying'],
      );
      expect(neg['positionMs'], 0);
      expect(neg['durationMs'], 0);
      // Unknown duration: only non-negative is guaranteed.
      expect(
        mapOf(
          build(nowPlaying: song(position: 90000, duration: 0))['nowPlaying'],
        )['positionMs'],
        90000,
      );
    });

    test('privacy flags do not change the block (native side hides it)', () {
      final Map<String, Object?> shown = build(nowPlaying: song());
      final Map<String, Object?> hidden = build(
        nowPlaying: song(),
        hideTitles: true,
      );
      expect(hidden['nowPlaying'], shown['nowPlaying']);
      expect(mapOf(hidden['privacy'])['hideTitles'], true);
    });

    test('a blank title or a disabled module drops the block', () {
      expect(build(nowPlaying: song(title: '  '))['nowPlaying'], isNull);
      expect(
        build(
          nowPlaying: song(),
          modules: const WidgetModulesInput(music: false),
        )['nowPlaying'],
        isNull,
      );
      expect(
        build(
          nowPlaying: song(kind: WidgetNowPlayingKind.audiobook),
          modules: const WidgetModulesInput(books: false),
        )['nowPlaying'],
        isNull,
      );
    });

    test('signature ignores position and sample time but not play state', () {
      final Map<String, Object?> a = build(nowPlaying: song(position: 1000));
      final Map<String, Object?> later = build(
        nowPlaying: song(position: 90000),
      );
      final Map<String, Object?> paused = build(
        nowPlaying: song(playing: false),
      );
      expect(widgetSnapshotSignature(a), widgetSnapshotSignature(later));
      expect(
        widgetSnapshotSignature(a),
        isNot(widgetSnapshotSignature(paused)),
      );
    });
  });

  group('labels', () {
    test('every label key is present and non-empty (en)', () {
      final Map<String, String> values = buildWidgetLabels().values;
      expect(values.keys.toSet(), kWidgetLabelKeys.toSet());
      for (final MapEntry<String, String> e in values.entries) {
        expect(e.value, isNotEmpty, reason: e.key);
      }
    });

    test('templates keep their placeholders for the native side', () {
      final Map<String, String> v = buildWidgetLabels().values;
      expect(v['updatedAgo'], contains('{age}'));
      expect(v['agoMinutes'], contains('{n}'));
      expect(v['agoHours'], contains('{n}'));
      expect(v['agoDays'], contains('{n}'));
    });

    test('category labels cover every id', () {
      expect(
        buildWidgetCategoryLabels().keys.toSet(),
        WidgetImmersionCategory.values.toSet(),
      );
    });

    test('label keys are unique', () {
      expect(kWidgetLabelKeys.toSet().length, kWidgetLabelKeys.length);
    });
  });

  test('clampWidgetFraction', () {
    expect(clampWidgetFraction(0.5), 0.5);
    expect(clampWidgetFraction(-3), 0);
    expect(clampWidgetFraction(3), 1);
    expect(clampWidgetFraction(double.nan), 0);
    expect(clampWidgetFraction(double.infinity), 0);
  });

  group('shelf links and the single continue source', () {
    test('local items link to continue; explicit links pass through', () {
      final Map<String, Object?> s = build(
        media: <WidgetMediaInput>[
          item('v1', kind: WidgetMediaKind.video, recentAt: 3),
          const WidgetMediaInput(
            kind: WidgetMediaKind.video,
            id: 'server:mediaServer|s1|i1',
            title: 'Remote episode',
            recentAt: 2,
            link: 'fushi://widget/server?source=mediaServer&server=s1&item=i1',
          ),
          const WidgetMediaInput(
            kind: WidgetMediaKind.book,
            id: 'remote:epub:k1',
            title: 'Host book',
            recentAt: 1,
            link: 'fushi://widget/tab/books',
          ),
        ],
      );
      final List<Object?> links = <Object?>[
        for (final Map<String, Object?> e in shelfOf(s)) e['link'],
      ];
      expect(links, <String>[
        'fushi://widget/continue?kind=video&id=v1',
        'fushi://widget/server?source=mediaServer&server=s1&item=i1',
        'fushi://widget/tab/books',
      ]);
      for (final Object? link in links) {
        expect(
          WidgetLink.tryParse(link! as String),
          isNotNull,
          reason: '$link',
        );
      }
    });

    test('games join the shelf and follow the games module', () {
      final List<WidgetMediaInput> media = <WidgetMediaInput>[
        item('g1', kind: WidgetMediaKind.game, recentAt: 9, progress: 0),
        item('b1', recentAt: 1),
      ];
      final Map<String, Object?> on = build(media: media);
      expect(mapOf(on['continue'])['kind'], 'game');
      expect(
        mapOf(on['continue'])['link'],
        'fushi://widget/continue?kind=game&id=g1',
      );
      expect(mapOf(on['continue'])['position'], '');
      final Map<String, Object?> off = build(
        media: media,
        modules: const WidgetModulesInput(games: false),
      );
      expect(mapOf(off['continue'])['id'], 'b1');
    });
  });

  group('srs due timeline', () {
    const int minute = 60 * 1000;
    const int hour = 60 * minute;
    const int now = 1000 * hour;
    // 学习卡在到期前 20 分钟（内核的提前窗口 kSrsLearnAhead）进入计数。
    const int ahead = 20 * minute;
    // 下一个 SRS 日从 now 起 10 小时后开始。
    const int boundary = now + 10 * hour;

    test('learning cards enter one by one, same minute merged', () {
      final List<WidgetSrsDueStep> steps = buildWidgetSrsDueTimeline(
        nowMs: now,
        dueNow: 3,
        learningDueAts: <int>[
          now + ahead + 5 * minute + 10,
          now + ahead + 5 * minute + 20,
          now + ahead + 30 * minute,
          now + 10 * minute, // already inside the window: part of dueNow
          now - minute, // already due: part of dueNow
          now + 30 * hour, // beyond the horizon
        ],
      );
      expect(steps, <WidgetSrsDueStep>[
        (at: now, due: 3, etaMs: 0),
        (at: now + 6 * minute, due: 5, etaMs: 0),
        (at: now + 30 * minute, due: 6, etaMs: 0),
      ]);
    });

    test('the next SRS day start takes the kernel counts for that moment', () {
      final List<WidgetSrsDueStep> steps = buildWidgetSrsDueTimeline(
        nowMs: now,
        dueNow: 5,
        learningDueAts: <int>[
          now + 2 * hour, // enters today
          boundary + 10 * minute, // enters before the boundary: in nextDay
          now + 11 * hour, // enters after the boundary
        ],
        nextDayAt: boundary,
        nextDay: (due: 12, etaMs: 0),
      );
      expect(steps, <WidgetSrsDueStep>[
        (at: now, due: 5, etaMs: 0),
        (at: now + 2 * hour - ahead, due: 6, etaMs: 0),
        (at: boundary + 10 * minute - ahead, due: 7, etaMs: 0),
        // 换日：内核按那一刻算的数（上限、新卡额度、积压都在里面），不是今天的数加增量。
        (at: boundary, due: 12, etaMs: 0),
        (at: now + 11 * hour - ahead, due: 13, etaMs: 0),
      ]);

      // 明天的数可以比今天少（今天追加的上限明天失效）：照内核的数走。
      final List<WidgetSrsDueStep> fewer = buildWidgetSrsDueTimeline(
        nowMs: now,
        dueNow: 30,
        learningDueAts: const <int>[],
        nextDayAt: boundary,
        nextDay: (due: 20, etaMs: 0),
      );
      expect(fewer.last, (at: boundary, due: 20, etaMs: 0));
    });

    test('unknown next-day counts stop the timeline before the boundary', () {
      final List<WidgetSrsDueStep> steps = buildWidgetSrsDueTimeline(
        nowMs: now,
        dueNow: 1,
        learningDueAts: <int>[
          now + 3 * hour + ahead,
          boundary + ahead - 30 * 1000, // rounds up onto the boundary
          now + 11 * hour + ahead,
        ],
        nextDayAt: boundary,
      );
      expect(steps, <WidgetSrsDueStep>[
        (at: now, due: 1, etaMs: 0),
        (at: now + 3 * hour, due: 2, etaMs: 0),
      ]);
    });

    test('the next SRS day start does not drift with the sample time', () {
      // 印度时区（+5:30）、凌晨 4 点翻日：日边界在整分钟上，不随采集时刻变。
      const SrsDayContext day = SrsDayContext(
        utcOffsetMin: 330,
        rolloverHour: 4,
      );
      final int sample = day.dayStartMs(20000) + 7 * hour + 1234;
      final int expected = day.dayStartMs(20001);
      for (final int jitter in <int>[0, 3000, 10000, 47000, 300000, 59999]) {
        final int? at = widgetSrsNextDayStart(day, sample + jitter);
        expect(at, expected, reason: '$jitter');
        expect(at! % minute, 0);
      }
      // 正好在日界上：下一天的开始，不是此刻。
      expect(
        widgetSrsNextDayStart(day, day.dayStartMs(20000)),
        day.dayStartMs(20001),
      );
      // 跨度之外：没有日边界。
      expect(
        widgetSrsNextDayStart(day, sample, horizon: const Duration(hours: 1)),
        isNull,
      );
    });

    test('snapshots sampled seconds apart keep the same signature', () {
      String signatureAt(int sampleAt) {
        final List<WidgetSrsDueStep> timeline = buildWidgetSrsDueTimeline(
          nowMs: sampleAt,
          dueNow: 2,
          learningDueAts: <int>[now + 5 * hour + 123],
          nextDayAt: boundary,
          nextDay: (due: 20, etaMs: 0),
        );
        return widgetSnapshotSignature(
          build(
            generatedAt: sampleAt,
            srs: WidgetSrsInput(
              provider: WidgetSrsProvider.fushi,
              reviewCount: 2,
              timeline: timeline,
            ),
          ),
        );
      }

      final String base = signatureAt(now);
      for (final int jitter in <int>[3000, 10000, 47000, 300000]) {
        expect(signatureAt(now + jitter), base, reason: '$jitter');
      }
    });

    test('too many steps merge to the hour and keep the boundary', () {
      final List<WidgetSrsDueStep> steps = buildWidgetSrsDueTimeline(
        nowMs: now,
        dueNow: 0,
        learningDueAts: <int>[
          for (int i = 1; i <= 23 * 60; i += 7) now + ahead + i * minute,
        ],
        nextDayAt: boundary,
        nextDay: (due: 200, etaMs: 0),
        maxSteps: 10,
      );
      expect(steps.length, lessThanOrEqualTo(11));
      expect(steps.any((WidgetSrsDueStep s) => s.at == boundary), isTrue);
      expect(steps.any((WidgetSrsDueStep s) => s.due >= 200), isTrue);
      for (int i = 1; i < steps.length; i++) {
        expect(steps[i].at, greaterThan(steps[i - 1].at));
        expect(steps[i].due, greaterThan(steps[i - 1].due));
      }
    });

    test('snapshot keeps only future changes after due, fushi only', () {
      final Map<String, Object?> s = build(
        generatedAt: now,
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.fushi,
          newCount: 1,
          learnCount: 1,
          reviewCount: 1,
          timeline: <WidgetSrsDueStep>[
            (at: now - hour, due: 99, etaMs: 0), // stale step: dropped
            (at: now + hour, due: 3, etaMs: 0), // no change: dropped
            (at: now + 2 * hour, due: 5, etaMs: 0),
          ],
        ),
      );
      // 「现在」就是 due（3）；不含生成时刻，签名才不会每次采集都变。
      expect(mapOf(s['srs'])['due'], 3);
      expect(mapOf(s['srs'])['timeline'], <Map<String, int>>[
        <String, int>{'at': now + 2 * hour, 'due': 5},
      ]);
      final Map<String, Object?> anki = build(
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.anki,
          timeline: <WidgetSrsDueStep>[(at: 2000, due: 5, etaMs: 0)],
        ),
      );
      expect(mapOf(anki['srs']).containsKey('timeline'), isFalse);
    });

    test('the estimate follows the counts along the timeline', () {
      final List<WidgetSrsDueStep> steps = buildWidgetSrsDueTimeline(
        nowMs: now,
        dueNow: 2,
        learningDueAts: <int>[
          now + ahead + 5 * minute,
          now + ahead + 11 * hour,
        ],
        nextDayAt: boundary,
        nextDay: (due: 23, etaMs: 48 * minute),
        etaNowMs: 7 * minute,
        learnStepMs: minute,
      );
      expect(steps, <WidgetSrsDueStep>[
        (at: now, due: 2, etaMs: 7 * minute),
        // 一张学习卡进入计数：+ 每张学习卡用时。
        (at: now + 5 * minute, due: 3, etaMs: 8 * minute),
        // 换日：明天那一刻的数按每卡用时算好的用时（不是今天的用时加增量）。
        (at: boundary, due: 23, etaMs: 48 * minute),
        (at: now + 11 * hour, due: 24, etaMs: 49 * minute),
      ]);
      // 不估算：各节点都是 0。
      final List<WidgetSrsDueStep> off = buildWidgetSrsDueTimeline(
        nowMs: now,
        dueNow: 2,
        learningDueAts: <int>[now + ahead + 5 * minute],
        nextDayAt: boundary,
        nextDay: (due: 23, etaMs: 48 * minute),
        etaNowMs: 7 * minute,
      );
      expect(off.every((WidgetSrsDueStep s) => s.etaMs == 0), isTrue);
    });

    test('snapshot carries the estimate text only when cards are due', () {
      final Map<String, Object?> s = build(
        generatedAt: now,
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.fushi,
          reviewCount: 3,
          etaMs: 12 * minute,
          timeline: <WidgetSrsDueStep>[
            (at: now + hour, due: 5, etaMs: 20 * minute),
          ],
        ),
      );
      final Map<String, Object?> srs = mapOf(s['srs']);
      expect(srs['etaShort'], '12m');
      expect(srs['etaLong'], '~12 min');
      expect(srs['timeline'], <Map<String, Object?>>[
        <String, Object?>{
          'at': now + hour,
          'due': 5,
          'etaShort': '20m',
          'etaLong': '~20 min',
        },
      ]);

      // 没有待复习卡 / 设置关了（etaMs 为 null）/ AnkiDroid：不带。
      final Map<String, Object?> none = mapOf(
        build(
          srs: const WidgetSrsInput(
            provider: WidgetSrsProvider.fushi,
            etaMs: 0,
          ),
        )['srs'],
      );
      expect(none.containsKey('etaShort'), isFalse);
      final Map<String, Object?> off = mapOf(
        build(
          srs: const WidgetSrsInput(
            provider: WidgetSrsProvider.fushi,
            reviewCount: 3,
          ),
        )['srs'],
      );
      expect(off.containsKey('etaShort'), isFalse);
      final Map<String, Object?> anki = mapOf(
        build(
          srs: const WidgetSrsInput(
            provider: WidgetSrsProvider.anki,
            reviewCount: 3,
            etaMs: 60000,
          ),
        )['srs'],
      );
      expect(anki.containsKey('etaShort'), isFalse);
    });
  });

  group('heatmap (16 weeks)', () {
    test('112 fixed-threshold levels, oldest first, today last', () {
      final Map<String, Object?> s = build(
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            today: day(70),
            '2026-10-22': day(20),
            '2026-10-21': day(5),
            '2026-07-04': day(40), // 111 天前 = 第一格
            '2026-07-03': day(40), // 窗口外
          },
          activeDays: const <String>{'2026-10-20'}, // 只有字数，没计时
        ),
      );
      final Map<String, Object?> h = mapOf(s['heatmap']);
      final List<int> levels = (h['levels']! as List<Object?>).cast<int>();
      expect(levels, hasLength(kWidgetHeatmapDays));
      expect(levels.last, 4);
      expect(levels[levels.length - 2], 2);
      expect(levels[levels.length - 3], 1);
      expect(levels[levels.length - 4], 1);
      expect(levels.first, 3);
      expect(h['firstWeekday'], 6); // 2026-07-04 是周六
      expect(h['weekStart'], DateTime.monday);
      expect(h['activeDays'], 5);
      expect(h['time'], '${70 + 20 + 5 + 40}m');
    });

    test('widgetHeatLevel thresholds', () {
      expect(widgetHeatLevel(0), 0);
      expect(widgetHeatLevel(0, active: true), 1);
      expect(widgetHeatLevel(14 * 60000), 1);
      expect(widgetHeatLevel(15 * 60000), 2);
      expect(widgetHeatLevel(30 * 60000), 3);
      expect(widgetHeatLevel(60 * 60000), 4);
    });
  });

  group('midnight rollover', () {
    const int boundary = 5000;

    test('absent without a future boundary', () {
      expect(build()['rollover'], isNull);
      expect(build(nextDayAt: 1000)['rollover'], isNull);
    });

    test('next stat day: today zeroed, streak carried, arrays shifted', () {
      final Map<String, Object?> s = build(
        nextDayAt: boundary,
        immersion: WidgetImmersionInput(
          msByDay: <String, Map<WidgetImmersionCategory, int>>{
            today: day(30),
            '2026-10-22': day(10),
          },
          charsByDay: const <String, int>{today: 500},
          activeDays: const <String>{today, '2026-10-22'},
        ),
        goals: gi(
          <StudyGoal>[sg(StudyGoalId.mined, 5)],
          minedByDay: const <String, int>{today: 3},
        ),
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.fushi,
          reviewedToday: 4,
          streakCurrent: 6,
          reviewsByDay: <int>[1, 2, 3],
        ),
      );
      final Map<String, Object?> r = mapOf(s['rollover']);
      expect(r['at'], boundary);
      expect(r['day'], '2026-10-24');
      expect(mapOf(r['today'])['totalMs'], 0);
      expect(mapOf(r['today'])['chars'], '0 chars');
      // 今天学过：明天连续天数延续（明天还没学，不中断）。
      expect(mapOf(r['today'])['streak'], 2);
      expect(mapOf(r['streak'])['current'], 2);
      expect(mapOf(r['streak'])['srsCurrent'], 6);
      expect(mapOf(r['streak'])['week'], <bool>[
        false,
        false,
        false,
        false,
        true,
        true,
        false,
      ]);
      expect(mapOf(r['week'])['minutes'], <int>[0, 0, 0, 0, 10, 30, 0]);
      expect(
        (mapOf(r['month'])['reviews']! as List<Object?>).sublist(32),
        <int>[2, 3, 0],
      );
      final List<Object?> levels =
          mapOf(r['heatmap'])['levels']! as List<Object?>;
      expect(levels.sublist(levels.length - 3), <int>[1, 3, 0]);
      final Map<String, Object?> mined = listOf(
        r['goals'],
      ).firstWhere((Map<String, Object?> g) => g['id'] == 'mined');
      expect(mined['value'], '#0');
      // 顶层仍是今天。
      expect(mapOf(s['today'])['totalMs'], 30 * 60000);
    });

    test('a day without study breaks the streak at the boundary', () {
      final Map<String, Object?> s = build(
        nextDayAt: boundary,
        immersion: const WidgetImmersionInput(
          activeDays: <String>{'2026-10-22', '2026-10-21'},
        ),
        srs: const WidgetSrsInput(
          provider: WidgetSrsProvider.fushi,
          streakCurrent: 3,
        ),
      );
      expect(mapOf(s['streak'])['current'], 2);
      final Map<String, Object?> r = mapOf(s['rollover']);
      expect(mapOf(r['streak'])['current'], 0);
      expect(mapOf(r['streak'])['srsCurrent'], 0);
    });
  });

  group('WidgetSnapshotPublisher', () {
    final List<MethodCall> calls = <MethodCall>[];
    bool failNext = false;
    DateTime clock = DateTime(2026, 10, 23, 8);

    setUp(() {
      calls.clear();
      failNext = false;
      clock = DateTime(2026, 10, 23, 8);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(FushiChannels.widgets, (
            MethodCall call,
          ) async {
            calls.add(call);
            if (failNext) {
              failNext = false;
              throw PlatformException(code: 'boom');
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(FushiChannels.widgets, null);
    });

    WidgetSnapshotPublisher publisher({bool supported = true}) =>
        WidgetSnapshotPublisher(platformSupported: supported, now: () => clock);

    WidgetSrsInput srsDue(int n) =>
        WidgetSrsInput(provider: WidgetSrsProvider.fushi, reviewCount: n);

    test('uses the native channel name', () {
      expect(FushiChannels.widgets.name, 'app.fushi.reader/widgets');
    });

    test('sends one JSON string through updateSnapshot', () async {
      final Map<String, Object?> snapshot = build(srs: srsDue(3));
      await publisher().publish(snapshot);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'updateSnapshot');
      expect(calls.single.arguments, isA<String>());
      expect(
        jsonDecode(calls.single.arguments as String),
        jsonDecode(jsonEncode(snapshot)),
      );
    });

    test('identical snapshots are deduped, changed ones go through', () async {
      final WidgetSnapshotPublisher p = publisher();
      await p.publish(build(srs: srsDue(3)));
      await p.publish(build(srs: srsDue(3)));
      expect(calls, hasLength(1));
      await p.publish(build(srs: srsDue(4)));
      expect(calls, hasLength(2));
    });

    test('generatedAt alone does not defeat the dedup', () async {
      final WidgetSnapshotPublisher p = publisher();
      await p.publish(build(srs: srsDue(3), generatedAt: 1));
      clock = clock.add(const Duration(minutes: 1));
      await p.publish(build(srs: srsDue(3), generatedAt: 2));
      expect(calls, hasLength(1));
    });

    test(
      'an unchanged snapshot is re-sent after the refresh interval',
      () async {
        final WidgetSnapshotPublisher p = publisher();
        await p.publish(build(srs: srsDue(3), generatedAt: 1));
        clock = clock.add(const Duration(minutes: 11));
        await p.publish(build(srs: srsDue(3), generatedAt: 2));
        expect(calls, hasLength(2));
        expect(
          (jsonDecode(calls.last.arguments as String)
              as Map<String, dynamic>)['generatedAt'],
          2,
        );
      },
    );

    test('a failed send is retried by the next identical publish', () async {
      final WidgetSnapshotPublisher p = publisher();
      failNext = true;
      await p.publish(build(srs: srsDue(3)));
      expect(calls, hasLength(1));
      await p.publish(build(srs: srsDue(3)));
      expect(calls, hasLength(2), reason: 'signature cleared on failure');
    });

    test('is a no-op where there is no native side', () async {
      await publisher(supported: false).publish(build());
      expect(calls, isEmpty);
    });
  });

  group('time to finish', () {
    const String since = '2026-10-01';
    WidgetSpeedSample sample(
      String key,
      int ms,
      int chars, [
      String d = since,
    ]) => WidgetSpeedSample(mediaKey: key, dateKey: d, ms: ms, chars: chars);

    test('needs both enough time and enough characters', () {
      expect(widgetCharsPerMs(0, 0), isNull);
      expect(widgetCharsPerMs(kWidgetSpeedMinMs - 1, 5000), isNull);
      expect(
        widgetCharsPerMs(kWidgetSpeedMinMs, kWidgetSpeedMinChars - 1),
        isNull,
      );
      expect(widgetCharsPerMs(600000, 6000), closeTo(0.01, 1e-9));
    });

    test('absurd speed (skimming) gives no estimate', () {
      expect(widgetCharsPerMs(600000, 600000 ~/ 5), isNull);
    });

    test('book speed wins, overall speed is the fallback', () {
      final List<WidgetSpeedSample> samples = <WidgetSpeedSample>[
        sample('a', 600000, 6000), // 0.01 chars/ms
        sample('b', 600000, 12000), // 0.02 chars/ms
      ];
      final WidgetReadingSpeeds a = computeWidgetReadingSpeeds(
        samples,
        bookKey: 'a',
        sinceDateKey: since,
      );
      expect(a.book, closeTo(0.01, 1e-9));
      expect(a.overall, closeTo(18000 / 1200000, 1e-9));
      expect(a.best, a.book);
      final WidgetReadingSpeeds c = computeWidgetReadingSpeeds(
        samples,
        bookKey: 'unread',
        sinceDateKey: since,
      );
      expect(c.book, isNull);
      expect(c.best, c.overall);
    });

    test('days before the window and empty rows are ignored', () {
      final WidgetReadingSpeeds speeds = computeWidgetReadingSpeeds(
        <WidgetSpeedSample>[
          sample('a', 600000, 6000, '2026-09-30'),
          sample('a', 0, 5000),
          sample('a', 600000, 0),
        ],
        bookKey: 'a',
        sinceDateKey: since,
      );
      expect(speeds.best, isNull);
    });

    test('too little data in every window means no speed at all', () {
      final WidgetReadingSpeeds speeds = computeWidgetReadingSpeeds(
        <WidgetSpeedSample>[sample('a', 60000, 400)],
        bookKey: 'a',
        sinceDateKey: since,
      );
      expect(speeds.best, isNull);
    });

    test('remaining reading time', () {
      // 100k chars left at 0.01 chars/ms = 10,000,000 ms.
      expect(
        widgetRemainingReadingMs(
          totalChars: 150000,
          positionChars: 50000,
          charsPerMs: 0.01,
        ),
        10000000,
      );
    });

    test('no length / no speed / finished book are omitted', () {
      expect(
        widgetRemainingReadingMs(
          totalChars: 0,
          positionChars: 0,
          charsPerMs: 0.01,
        ),
        isNull,
      );
      expect(
        widgetRemainingReadingMs(
          totalChars: 1000,
          positionChars: 10,
          charsPerMs: null,
        ),
        isNull,
      );
      expect(
        widgetRemainingReadingMs(
          totalChars: 1000,
          positionChars: 1000,
          charsPerMs: 0.01,
        ),
        isNull,
      );
      expect(
        widgetRemainingReadingMs(
          totalChars: 1000,
          positionChars: 5000,
          charsPerMs: 0.01,
        ),
        isNull,
      );
    });

    test('never shows less than one minute left', () {
      expect(
        widgetRemainingReadingMs(
          totalChars: 1000,
          positionChars: 990,
          charsPerMs: 0.01,
        ),
        60000,
      );
      expect(
        widgetRemainingPlaybackMs(durationMs: 100000, positionMs: 99000),
        60000,
      );
    });

    test('playback: duration minus position, null without a duration', () {
      expect(
        widgetRemainingPlaybackMs(durationMs: 3600000, positionMs: 1200000),
        2400000,
      );
      expect(
        widgetRemainingPlaybackMs(durationMs: null, positionMs: 5),
        isNull,
      );
      expect(widgetRemainingPlaybackMs(durationMs: 0, positionMs: 5), isNull);
      expect(
        widgetRemainingPlaybackMs(durationMs: 1000, positionMs: 2000),
        isNull,
      );
    });

    test('snapshot carries the formatted remaining text, empty if unknown', () {
      final List<Map<String, Object?>> shelf = shelfOf(
        build(
          media: <WidgetMediaInput>[
            const WidgetMediaInput(
              kind: WidgetMediaKind.book,
              id: 'a',
              title: 'A',
              recentAt: 2,
              remainingMs: 7800000,
            ),
            const WidgetMediaInput(
              kind: WidgetMediaKind.video,
              id: 'b',
              title: 'B',
              recentAt: 1,
            ),
          ],
        ),
      );
      expect(shelf[0]['remaining'], '~130m left');
      expect(shelf[1]['remaining'], '');
    });
  });

  group('downloads block', () {
    WidgetDownloadTaskInput task(
      String id,
      WidgetDownloadState state, {
      double? progress,
      int rate = 0,
      int createdAt = 0,
    }) => WidgetDownloadTaskInput(
      id: id,
      title: 'Task $id',
      state: state,
      progress: progress,
      downRateBps: rate,
      createdAt: createdAt,
    );

    Map<String, Object?> block(List<WidgetDownloadTaskInput> tasks) => mapOf(
      build(downloads: WidgetDownloadsInput(tasks: tasks))['downloads'],
    );

    test('no tasks or disabled = empty block', () {
      expect(block(const <WidgetDownloadTaskInput>[])['count'], 0);
      final Map<String, Object?> off = mapOf(
        build(
          downloads: WidgetDownloadsInput(
            enabled: false,
            tasks: <WidgetDownloadTaskInput>[
              task('a', WidgetDownloadState.active, progress: 0.5),
            ],
          ),
        )['downloads'],
      );
      expect(off['count'], 0);
      expect(listOf(off['tasks']), isEmpty);
    });

    test('aggregates count, overall percent and speed', () {
      final Map<String, Object?> d = block(<WidgetDownloadTaskInput>[
        task('a', WidgetDownloadState.active, progress: 0.5, rate: 2097152),
        task('b', WidgetDownloadState.active, progress: 0.25, rate: 1048576),
        task('c', WidgetDownloadState.queued, progress: 0),
        task('d', WidgetDownloadState.failed, progress: 0.9),
        task('e', WidgetDownloadState.paused),
      ]);
      expect(d['count'], 5);
      expect(d['running'], 3);
      // mean of 50, 25, 0 (failed and unknown progress do not count) = 25
      expect(d['percent'], 25);
      expect(d['speed'], '3.0 MB/s');
    });

    test('lists the top three: active, queued, failed, then paused', () {
      final Map<String, Object?> d = block(<WidgetDownloadTaskInput>[
        task('p', WidgetDownloadState.paused, createdAt: 9),
        task('f', WidgetDownloadState.failed, createdAt: 8),
        task('q', WidgetDownloadState.queued, createdAt: 7),
        task('a1', WidgetDownloadState.active, createdAt: 1),
        task('a2', WidgetDownloadState.active, createdAt: 2),
      ]);
      expect(
        listOf(d['tasks']).map((Map<String, Object?> t) => t['id']),
        <Object?>['a2', 'a1', 'q'],
      );
    });

    test('per task: percent, state, speed only while active', () {
      final List<Map<String, Object?>> tasks = listOf(
        block(<WidgetDownloadTaskInput>[
          task('a', WidgetDownloadState.active, progress: 0.999, rate: 512),
          task('p', WidgetDownloadState.paused, progress: 0.4, rate: 999),
          task('u', WidgetDownloadState.queued),
        ])['tasks'],
      );
      expect(tasks[0]['percent'], 99);
      expect(tasks[0]['speed'], '512 B/s');
      // order: active, queued, paused
      expect(tasks[1]['state'], 'queued');
      expect(tasks[1]['percent'], isNull);
      expect(tasks[2]['state'], 'paused');
      expect(tasks[2]['percent'], 40);
      expect(tasks[2]['speed'], '');
    });

    test('unknown progress everywhere = percent null', () {
      expect(
        block(<WidgetDownloadTaskInput>[
          task('a', WidgetDownloadState.active),
        ])['percent'],
        isNull,
      );
    });

    test('job lifecycle / backend state mapping', () {
      expect(
        widgetDownloadStateForJob(lifecycle: 'active'),
        WidgetDownloadState.active,
      );
      expect(
        widgetDownloadStateForJob(
          lifecycle: 'active',
          live: WidgetDownloadLiveState(
            listed: widgetDownloadStateOfPhase(TorrentPhase.paused),
          ),
        ),
        WidgetDownloadState.paused,
      );
      expect(
        widgetDownloadStateForJob(
          lifecycle: 'active',
          live: WidgetDownloadLiveState(
            listed: widgetDownloadStateOfPhase(TorrentPhase.queued),
          ),
        ),
        WidgetDownloadState.queued,
      );
      expect(
        widgetDownloadStateForJob(
          lifecycle: 'active',
          live: WidgetDownloadLiveState(
            listed: widgetDownloadStateOfPhase(TorrentPhase.error),
          ),
        ),
        WidgetDownloadState.failed,
      );
      expect(
        widgetDownloadStateForJob(
          lifecycle: 'active',
          live: WidgetDownloadLiveState(
            listed: widgetDownloadStateOfPhase(TorrentPhase.seeding),
          ),
        ),
        isNull,
      );
      expect(widgetDownloadStateForJob(lifecycle: 'completed'), isNull);
      expect(
        widgetDownloadStateForJob(lifecycle: 'cancelled'),
        WidgetDownloadState.paused,
      );
      expect(
        widgetDownloadStateForJob(lifecycle: 'needsAttention'),
        WidgetDownloadState.failed,
      );
      expect(
        widgetDownloadStateForJob(lifecycle: 'failed'),
        WidgetDownloadState.failed,
      );
    });

    test('speed formatting', () {
      expect(formatWidgetSpeed(0), '');
      expect(formatWidgetSpeed(-5), '');
      expect(formatWidgetSpeed(900), '900 B/s');
      expect(formatWidgetSpeed(1536), '1.5 KB/s');
      expect(formatWidgetSpeed(150 * 1024), '150 KB/s');
      expect(formatWidgetSpeed(5 * 1048576), '5.0 MB/s');
    });

    test('running = active or queued only', () {
      expect(const WidgetDownloadsInput().hasActive, isFalse);
      expect(
        WidgetDownloadsInput(
          tasks: <WidgetDownloadTaskInput>[
            task('p', WidgetDownloadState.paused),
            task('f', WidgetDownloadState.failed),
          ],
        ).hasActive,
        isFalse,
      );
      expect(
        WidgetDownloadsInput(
          tasks: <WidgetDownloadTaskInput>[
            task('q', WidgetDownloadState.queued),
          ],
        ).hasActive,
        isTrue,
      );
    });

    test('publish throttle: at most one republish per interval', () {
      final DateTime t0 = DateTime(2026, 11, 2, 12);
      Duration? delay(DateTime? last, DateTime now) =>
          widgetDownloadsPublishDelay(lastPublishedAt: last, now: now);
      expect(delay(null, t0), isNull);
      expect(delay(t0, t0), const Duration(seconds: 5));
      expect(
        delay(t0, t0.add(const Duration(seconds: 2))),
        const Duration(seconds: 3),
      );
      expect(delay(t0, t0.add(const Duration(seconds: 5))), isNull);
      expect(delay(t0, t0.add(const Duration(minutes: 3))), isNull);
      // Clock moved backwards: wait a full interval rather than flood.
      expect(
        delay(t0, t0.subtract(const Duration(seconds: 30))),
        const Duration(seconds: 5),
      );
    });
  });

  group('on deck block', () {
    WidgetOnDeckItemInput item(
      String id, {
      int recent = 0,
      WidgetServerSource source = WidgetServerSource.mediaServer,
      String server = 's1',
      String title = 'Title',
      String? collection,
      double? progress,
      String cover = '',
    }) => WidgetOnDeckItemInput(
      source: source,
      serverId: server,
      serverName: 'Server $server',
      itemId: id,
      title: title,
      collectionName: collection,
      recentMs: recent,
      progress: progress,
      coverPath: cover,
    );

    Map<String, Object?> block(WidgetOnDeckInput input) =>
        mapOf(build(onDeck: input)['onDeck']);

    String linkOf(String id) => WidgetServerLink.build(
      source: WidgetServerSource.mediaServer,
      serverId: 's1',
      itemId: id,
    );

    test('default input = none with no items', () {
      final Map<String, Object?> d = mapOf(build()['onDeck']);
      expect(d['state'], 'none');
      expect(listOf(d['items']), isEmpty);
    });

    test('off state never lists items even if some are passed', () {
      final Map<String, Object?> d = block(
        WidgetOnDeckInput(
          state: WidgetOnDeckState.off,
          items: <WidgetOnDeckItemInput>[item('a')],
        ),
      );
      expect(d['state'], 'off');
      expect(listOf(d['items']), isEmpty);
    });

    test('ok with nothing in progress is an empty ok', () {
      final Map<String, Object?> d = block(
        const WidgetOnDeckInput(state: WidgetOnDeckState.ok),
      );
      expect(d['state'], 'ok');
      expect(listOf(d['items']), isEmpty);
    });

    test('newest first, de-duplicated, capped at four', () {
      final Map<String, Object?> d = block(
        WidgetOnDeckInput(
          state: WidgetOnDeckState.ok,
          items: <WidgetOnDeckItemInput>[
            item('a', recent: 1),
            item('b', recent: 5),
            item('a', recent: 9), // duplicate key, dropped
            item('c', recent: 4),
            item('d', recent: 3),
            item('e', recent: 2),
            item('', recent: 99), // no id, dropped
          ],
        ),
      );
      final List<Map<String, Object?>> items = listOf(d['items']);
      expect(items, hasLength(kWidgetOnDeckLimit));
      expect(items.map((Map<String, Object?> i) => i['link']), <String>[
        linkOf('b'),
        linkOf('c'),
        linkOf('d'),
        linkOf('e'),
      ]);
    });

    test('item shape: series is the headline, kind, progress, cover', () {
      final Map<String, Object?> i = listOf(
        block(
          WidgetOnDeckInput(
            state: WidgetOnDeckState.ok,
            items: <WidgetOnDeckItemInput>[
              item(
                'e1',
                title: 'S1E2 Ep',
                collection: 'Frieren',
                progress: 0.456,
                recent: 7,
                cover: '/c/a.png',
              ),
            ],
          ),
        )['items'],
      ).single;
      expect(i['kind'], 'video');
      expect(i['title'], 'Frieren');
      expect(i['subtitle'], 'S1E2 Ep');
      expect(i['server'], 'Server s1');
      expect(i['progress'], closeTo(0.456, 1e-9));
      expect(i['position'], '46%');
      expect(i['cover'], '/c/a.png');
      expect(i['lastActive'], 'age:7');
    });

    test('audiobookshelf items are audiobooks, unknown progress is empty', () {
      final Map<String, Object?> i = listOf(
        block(
          WidgetOnDeckInput(
            state: WidgetOnDeckState.ok,
            items: <WidgetOnDeckItemInput>[
              item('x', source: WidgetServerSource.audiobookshelf),
            ],
          ),
        )['items'],
      ).single;
      expect(i['kind'], 'audiobook');
      expect(i['progress'], 0);
      expect(i['position'], '');
      expect(i['subtitle'], '');
    });

    test('privacy: titles stay in the JSON, hiding is a flag for native', () {
      final Map<String, Object?> snap = build(
        hideTitles: true,
        onDeck: WidgetOnDeckInput(
          state: WidgetOnDeckState.ok,
          items: <WidgetOnDeckItemInput>[item('a', title: 'Secret')],
        ),
      );
      expect(mapOf(snap['privacy'])['hideTitles'], isTrue);
      expect(listOf(mapOf(snap['onDeck'])['items']).single['title'], 'Secret');
    });

    test('cover file names are stable, safe and prunable', () {
      expect(
        widgetCoverFileName('abs:srv:1'),
        widgetCoverFileName('abs:srv:1'),
      );
      expect(
        widgetCoverFileName('abs:srv:1'),
        isNot(widgetCoverFileName('abs:srv:2')),
      );
      expect(
        RegExp(
          r'^[0-9a-f]{16}\.png$',
        ).hasMatch(widgetCoverFileName('media-server:x/y?:*')),
        isTrue,
      );
      expect(
        widgetCoversToPrune(
          existing: <String>['a.png', 'b.png', 'c.png'],
          keep: <String>{'b.png'},
        ),
        <String>['a.png', 'c.png'],
      );
    });
  });

  test('WidgetMediaKind wire values match the native contract', () {
    expect(WidgetMediaKind.values.map((WidgetMediaKind k) => k.wire), <String>[
      'book',
      'manga',
      'video',
      'game',
    ]);
  });
}
